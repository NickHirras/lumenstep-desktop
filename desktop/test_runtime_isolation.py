# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests run from a LumenStep login must never reach that login's sockets."""
from __future__ import annotations

import ast
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

DESKTOP = Path(__file__).resolve().parent
SOCKETS = ('lumen-mcp.sock', 'lumen-assistant.sock', 'lumen-widgets.sock', 'lumen-activities.sock',
           'lumen-dictation.sock', 'lumen-captions.sock', 'media-keys.sock', 'lumen-switcher.sock', 'library.sock')

# Start the servers with their default paths, as a test that forgot to pass one would.
CHILD = '''
import json, os, sys
sys.path.insert(0, sys.argv[1])
import testenv
testenv.isolate()

import activities, assistant_broker, lumen_mcp
desk = type('Desktop', (), {})()
out = os.environ['XDG_RUNTIME_DIR']
servers = [lumen_mcp.MCPController(None),
           assistant_broker.AssistantBroker(desk, out_dir=assistant_broker.Path(out)),
           activities.ActivitiesController(desk, enable_mpris=False)]
print(json.dumps({'runtime': out, 'run': os.environ.get('LUMEN_RUN'),
                  'bound': [str(s.socket_path) for s in servers if s.socket_path.is_socket()]}))
sys.stdout.flush()
os._exit(0)
'''


class RuntimeIsolationTests(unittest.TestCase):
    def test_servers_stay_out_of_an_inherited_login(self):
        with tempfile.TemporaryDirectory() as tmp:
            xdg = Path(tmp) / 'xdg'
            run = xdg / 'lumenstep.fake'
            run.mkdir(parents=True, mode=0o700)
            live = {}
            for path in [directory / name for directory in (xdg, run) for name in SOCKETS]:
                server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                self.addCleanup(server.close)
                server.bind(str(path))
                server.listen()
                server.setblocking(False)
                live[path] = (server, path.stat().st_ino)
            before = sorted(xdg.rglob('*'))
            env = dict(os.environ, HOME=str(Path(tmp) / 'home'), XDG_RUNTIME_DIR=str(xdg), LUMEN_RUN=str(run),
                       LUMEN_OUT=str(run / 'out'), LUMEN_PERSONAL='1')
            for name in testenv.HARNESS:
                env.pop(name, None)
            result = subprocess.run([sys.executable, '-B', '-c', CHILD, str(DESKTOP)], env=env,
                                    capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)
            child = json.loads(result.stdout.splitlines()[-1])
            self.assertIsNone(child['run'])
            self.assertNotIn(tmp, child['runtime'])
            self.assertEqual({Path(p).name for p in child['bound']},
                             {'lumen-mcp.sock', 'lumen-assistant.sock', 'lumen-activities.sock'})
            self.assertEqual({str(Path(p).parent) for p in child['bound']}, {child['runtime']})
            self.assertEqual(sorted(xdg.rglob('*')), before)
            for path, (server, inode) in live.items():
                self.assertEqual(path.stat().st_ino, inode, path)
                with self.assertRaises(BlockingIOError, msg=f'something connected to {path}'):
                    server.accept()

    def test_casting_service_stays_out_of_an_inherited_login(self):
        child_src = '''
import json, os, sys
sys.path.insert(0, sys.argv[1])
import testenv
testenv.isolate()
import casting
svc = casting.CastingService(enabled=True)
try:
    print(json.dumps({
        'runtime': os.environ['XDG_RUNTIME_DIR'],
        'socket': str(svc.socket_path),
        'exists': svc.socket_path.is_socket(),
    }))
finally:
    svc.shutdown()
'''
        with tempfile.TemporaryDirectory() as tmp:
            xdg = Path(tmp) / 'xdg'
            run = xdg / 'lumenstep.fake'
            live = {}
            for base in (xdg, run):
                cast_dir = base / 'lumenstep-casting'
                cast_dir.mkdir(parents=True, mode=0o700)
                sock_path = cast_dir / 'control.sock'
                server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                self.addCleanup(server.close)
                server.bind(str(sock_path))
                server.listen()
                server.setblocking(False)
                live[sock_path] = (server, sock_path.stat().st_ino)
            env = dict(os.environ, HOME=str(Path(tmp) / 'home'), XDG_RUNTIME_DIR=str(xdg),
                       LUMEN_RUN=str(run), LUMEN_OUT=str(run / 'out'), LUMEN_PERSONAL='1')
            for name in testenv.HARNESS:
                env.pop(name, None)
            result = subprocess.run([sys.executable, '-B', '-c', child_src, str(DESKTOP)], env=env,
                                    capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)
            child = json.loads(result.stdout.splitlines()[-1])
            self.assertNotIn(tmp, child['runtime'])
            self.assertTrue(child['exists'])
            self.assertEqual(child['socket'], str(Path(child['runtime']) / 'lumenstep-casting' / 'control.sock'))
            for sock_path, (server, inode) in live.items():
                self.assertEqual(sock_path.stat().st_ino, inode, sock_path)
                with self.assertRaises(BlockingIOError, msg=f'something connected to {sock_path}'):
                    server.accept()

    def test_every_module_isolates_before_importing_desktop_code_or_gi(self):
        # gi counts: GLib caches XDG_RUNTIME_DIR the first time it is asked.
        local = {path.stem for path in DESKTOP.rglob('*.py')} - {'testenv'} | {'gi'}
        for path in sorted(DESKTOP.rglob('test_*.py')):
            with self.subTest(path.name):
                body = ast.parse(path.read_text(encoding='utf-8')).body
                isolate = [node.lineno for node in body if isinstance(node, ast.Expr)
                           and ast.unparse(node.value).startswith('testenv.isolate(')]
                self.assertEqual(len(isolate), 1, 'call testenv.isolate() once, at module level')
                # Anything at module level that runs on import, not just plain import statements.
                early = [name.name if isinstance(node, ast.Import) else node.module
                         for top in body if not isinstance(top, (ast.FunctionDef, ast.ClassDef))
                         for node in ast.walk(top) if isinstance(node, (ast.Import, ast.ImportFrom))
                         and node.lineno < isolate[0]
                         for name in node.names]
                self.assertEqual([name for name in early if (name or '').split('.')[0] in local], [])

    def test_integration_modes_refuse_a_real_login(self):
        env = dict(os.environ, XDG_RUNTIME_DIR='/run/user/4242', LUMEN_RUN='/run/user/4242/lumenstep.x')
        code = 'import sys; sys.path.insert(0, sys.argv[1]); import testenv; testenv.isolate(integration=True)'
        result = subprocess.run([sys.executable, '-B', '-c', code, str(DESKTOP)], env=env,
                                capture_output=True, text=True, timeout=60)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Refusing', result.stderr)

    def test_headless_touch_uses_only_the_fixture_orientation(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, XDG_RUNTIME_DIR=tmp, WLR_BACKENDS='headless')
            env.pop('LUMEN_AUTOROTATE_TEST', None)
            script = 'source "$1" && exec "$2" -B -c "$3"'
            code = """
from unittest.mock import patch
import autorotate as ar
with patch.object(ar, 'find_iio_accelerometer', side_effect=AssertionError('host sensor')):
    ctrl = ar.AutoRotateController(None)
    assert not ctrl.available and ctrl.transform == 'normal'
    ctrl.shutdown()
"""
            subprocess.run(['bash', '-c', script, 'test', str(DESKTOP / 'headless-runtime'),
                            sys.executable, code], cwd=DESKTOP, env=env, check=True, timeout=10)

    def test_nested_session_harness_keeps_its_runtime(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, XDG_RUNTIME_DIR=tmp, LUMEN_RUN=tmp, LUMEN_PODMAN_INTEGRATION='1')
            code = ('import os, sys; sys.path.insert(0, sys.argv[1]); import testenv; testenv.isolate(); '
                    'print(os.environ["XDG_RUNTIME_DIR"], os.environ["LUMEN_RUN"])')
            result = subprocess.run([sys.executable, '-B', '-c', code, str(DESKTOP)], env=env,
                                    capture_output=True, text=True, timeout=60)
            self.assertEqual(result.stdout.split(), [tmp, tmp], result.stderr)


if __name__ == '__main__':
    unittest.main()
