# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit, Sandbox/Powerbox, CLI, MCP & live Wayland tests for Personal Apps."""
from __future__ import annotations

import array
from copy import deepcopy
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
from urllib.request import urlopen

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import testenv
testenv.isolate(integration=len(sys.argv) >= 2 and sys.argv[1] == 'wayland')

import app_author
import app_builder_backend
import console_apps
import lumen_app_worker
import personal_apps
from protected_paths import _PROTECTED_REL_PREFIXES


class PersonalAppsUnitTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix='lumen-pa-test-')
        self.root = Path(self._tmp.name)
        self.apps_dir = self.root / 'Apps'
        self.state_dir = self.root / 'state'
        self._orig_env = {
            k: os.environ.get(k) for k in ('LUMEN_APPS_DIR', 'XDG_STATE_HOME', 'HOME', 'LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK')
        }
        os.environ['LUMEN_APPS_DIR'] = str(self.apps_dir)
        os.environ['XDG_STATE_HOME'] = str(self.state_dir)
        os.environ['HOME'] = str(self.root / 'home')
        os.environ['LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK'] = '1'
        (self.root / 'home').mkdir(parents=True, exist_ok=True)

    def tearDown(self):
        for k, v in self._orig_env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        self._tmp.cleanup()

    def test_all_five_starters_validate_fast_and_dry_run_init(self):
        tpls = personal_apps.starter_templates()
        self.assertEqual([t['id'] for t in tpls], ['crm', 'website_builder', 'tracker', 'csv_tool', 'field_slips'])
        for tpl in tpls:
            with self.subTest(tpl=tpl['id']):
                report = personal_apps.validate_personal_app(tpl['manifest'], tpl['app_py'], origin='local')
                self.assertTrue(report['ok'], report['errors'])
                self.assertLess(report['elapsed_ms'], 100.0)
                self.assertEqual(len(report['cells']), 4)
                for cell in report['cells']:
                    self.assertTrue(cell['ok'], cell)
                    self.assertGreaterEqual(cell['ink_contrast'], 4.5)
                    self.assertGreaterEqual(cell['secondary_contrast'], 4.5)
                created = personal_apps.create_personal_app(tpl['title'], template_id=tpl['id'])
                proc = subprocess.run(
                    [sys.executable, '-B', str(HERE / 'lumen_app_worker.py'), '--dry-run-init', created['path']],
                    capture_output=True, text=True, timeout=15, check=False,
                )
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                data = json.loads(proc.stdout)
                self.assertTrue(data['ok'], data)

    def test_compact_guide_fits_4096_token_local_model_budget(self):
        guide_tokens = app_author.estimate_tokens(app_author.COMPACT_GUIDE)
        self.assertLess(guide_tokens, 950, f'COMPACT_GUIDE too big: {guide_tokens} tokens')
        tracker = personal_apps.get_starter_template('tracker')
        app_text = json.dumps(tracker['manifest']) + '\n' + tracker['app_py']
        app_tokens = app_author.estimate_tokens(app_text)
        total_round_trip = guide_tokens + app_tokens + 180 + app_tokens
        self.assertLess(total_round_trip, 4096, f'4K budget exceeded: {total_round_trip}')

    def test_ai_author_1_turn_auto_repair(self):
        good = personal_apps.get_starter_template('tracker')
        broken_manifest = deepcopy(good['manifest'])
        broken_manifest['root']['detail']['children'][0]['children'][2]['action'] = 'missing_handler'
        replies = [
            json.dumps({'manifest': broken_manifest, 'app_py': good['app_py'], 'summary': 'Broken first try'}),
            json.dumps({'manifest': good['manifest'], 'app_py': good['app_py'], 'summary': 'Fixed action binding.'}),
        ]
        phases: list[str] = []
        outcome = app_author.generate_app_turn(
            'Build a fuel tracker',
            author={'provider_name': 'Local 4B', 'model_label': 'Qwen 3 4B', 'provider_id': 'local'},
            ask_fn=lambda _req, idx: replies[idx],
            on_phase=phases.append,
        )
        self.assertTrue(outcome['ok'], outcome)
        self.assertTrue(outcome['repaired'])
        self.assertEqual(outcome['attempts'], 2)
        self.assertIn('Fixing a problem…', phases)

    def test_lumenapp_export_strips_data_and_import_restricts_trust(self):
        created = personal_apps.create_personal_app('SecretCRM', template_id='crm')
        app_dir = Path(created['path'])
        # Populate private SQLite database & secret runtime file inside data/.
        (app_dir / 'data' / 'app.sqlite3').write_bytes(b'PRIVATE_USER_DATABASE_CONTENT')
        (app_dir / 'data' / 'api_key.txt').write_text('sk-secret-do-not-share', encoding='utf-8')
        # Add a harmless asset that SHOULD be shared.
        (app_dir / 'assets' / 'banner.txt').write_text('hello-asset', encoding='utf-8')
        # Add fake trust keys in manifest to confirm export strips them.
        m = json.loads((app_dir / 'app.json').read_text(encoding='utf-8'))
        m['origin'] = 'local'
        m['trust'] = {'allow_network': True}
        (app_dir / 'app.json').write_text(json.dumps(m), encoding='utf-8')

        bundle_path = self.root / 'shared' / 'SecretCRM.lumenapp'
        exp = personal_apps.export_lumenapp(app_dir, bundle_path)
        self.assertTrue(exp['ok'])
        raw = bundle_path.read_text(encoding='utf-8')
        self.assertNotIn('PRIVATE_USER_DATABASE_CONTENT', raw)
        self.assertNotIn('sk-secret-do-not-share', raw)
        self.assertNotIn('"trust"', raw)

        insp = personal_apps.inspect_lumenapp(bundle_path)
        self.assertTrue(insp['ok'], insp)
        self.assertTrue(insp['capabilities']['uses_database'])
        self.assertIn('banner.txt', insp['asset_names'])

        installed = personal_apps.install_lumenapp(bundle_path, target_root=self.root / 'FriendApps', allow_network=False)
        self.assertEqual(installed['origin'], 'imported')
        self.assertFalse(installed['allow_network'])
        friend_dir = Path(installed['path'])
        self.assertFalse((friend_dir / 'data' / 'app.sqlite3').exists())
        self.assertEqual((friend_dir / 'assets' / 'banner.txt').read_text(encoding='utf-8'), 'hello-asset')
        self.assertEqual(personal_apps.get_app_grants(friend_dir)['origin'], 'imported')

    def test_worker_scm_rights_powerbox_error_recovery_and_preview(self):
        app_dir = self.apps_dir / 'PowerboxTest'
        app_dir.mkdir(parents=True)
        (app_dir / 'data').mkdir()
        manifest = {
            'app': 1, 'name': 'PowerboxTest', 'icon': 'code',
            'window': {'kind': 'utility', 'width': 640, 'height': 420},
            'state': {'out': '', 'preview_url': ''},
            'root': {'id': 'r', 'type': 'stack', 'children': [
                {'id': 'b1', 'type': 'button', 'label': 'Read', 'action': 'read_it'},
                {'id': 'b2', 'type': 'button', 'label': 'Save', 'action': 'save_it'},
                {'id': 'b3', 'type': 'button', 'label': 'Boom', 'action': 'boom'},
                {'id': 'b4', 'type': 'button', 'label': 'Spin', 'action': 'spin'},
                {'id': 'b5', 'type': 'button', 'label': 'Preview', 'action': 'preview'},
            ]},
        }
        code = '''from lumen import App
app = App()

@app.action("read_it")
def read_it(ctx, args):
    with ctx.open_file(types=["txt"]) as f:
        ctx.state["out"] = f.read().decode("utf-8")

@app.action("save_it")
def save_it(ctx, args):
    ok = ctx.save_file("out.txt", "SAVED_VIA_FD")
    ctx.state["out"] = "saved" if ok else "failed"

@app.action("boom")
def boom(ctx, args):
    raise KeyError("missing_field_xyz")

@app.action("spin")
def spin(ctx, args):
    for i in range(10000):
        ctx.progress("Spinning", i, 10000)

@app.action("preview")
def preview(ctx, args):
    ctx.state["preview_url"] = ctx.serve_static_preview({"index.html": "<h1>Hello Site</h1>"})
'''
        (app_dir / 'app.json').write_text(json.dumps(manifest), encoding='utf-8')
        (app_dir / 'app.py').write_text(code, encoding='utf-8')
        personal_apps.mark_local_app(app_dir)

        s_parent, s_child = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
        proc = lumen_app_worker.spawn_worker_process(app_dir, s_child.fileno(), origin='local', allow_network=True)
        s_child.close()
        try:
            def send(obj, pass_fd=None):
                data = (json.dumps(obj) + '\n').encode('utf-8')
                if pass_fd is None:
                    s_parent.sendall(data)
                else:
                    s_parent.sendmsg([data], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array('i', [pass_fd]))])

            buf = bytearray()

            def recv():
                while True:
                    nl = buf.find(b'\n')
                    if nl >= 0:
                        line = bytes(buf[:nl])
                        del buf[:nl + 1]
                        if line.strip():
                            return json.loads(line.decode('utf-8'))
                    chunk = s_parent.recv(65536)
                    if not chunk:
                        raise EOFError('Worker exited')
                    buf.extend(chunk)

            send({'op': 'init', 'req': 1, 'rev': 1, 'state': manifest['state']})
            self.assertEqual(recv()['op'], 'commit')

            # 1. SCM_RIGHTS open_file
            sample_in = self.root / 'outside.txt'
            sample_in.write_text('HELLO_FROM_HOST_FD', encoding='utf-8')
            send({'op': 'event', 'req': 2, 'rev': 1, 'action': 'read_it'})
            req_msg = recv()
            self.assertEqual(req_msg['op'], 'panel')
            with open(sample_in, 'rb') as rf:
                send({'op': 'panel_reply', 'cancelled': False, 'name': 'outside.txt'}, pass_fd=rf.fileno())
            done = recv()
            self.assertEqual(done['op'], 'commit')
            self.assertEqual(done['state']['out'], 'HELLO_FROM_HOST_FD')

            # 2. SCM_RIGHTS save_file with atomic commit
            stage_out = self.root / 'stage.tmp'
            dest_out = self.root / 'final.txt'
            send({'op': 'event', 'req': 3, 'rev': 1, 'action': 'save_it'})
            self.assertEqual(recv()['kind'], 'save')
            wfd = os.open(stage_out, os.O_CREAT | os.O_RDWR | os.O_TRUNC, 0o600)
            try:
                send({'op': 'panel_reply', 'cancelled': False, 'call_id': 'c1'}, pass_fd=wfd)
            finally:
                os.close(wfd)
            commit_req = recv()
            self.assertEqual(commit_req['op'], 'panel_commit')
            os.replace(stage_out, dest_out)
            send({'op': 'panel_reply', 'ok': True})
            done = recv()
            self.assertEqual(done['state']['out'], 'saved')
            self.assertEqual(dest_out.read_text(encoding='utf-8'), 'SAVED_VIA_FD')

            # 3. Structured error keeps worker alive
            send({'op': 'event', 'req': 4, 'rev': 1, 'action': 'boom'})
            err = recv()
            self.assertEqual(err['op'], 'error')
            self.assertEqual(err['exc_type'], 'KeyError')
            self.assertEqual(err['file'], 'app.py')
            self.assertGreater(err['line'], 0)

            # 4. Cancellation unwinds loop immediately
            send({'op': 'event', 'req': 5, 'rev': 1, 'action': 'spin'})
            first_prog = recv()
            self.assertEqual(first_prog['op'], 'progress')
            send({'op': 'cancel', 'req': 5})
            for _ in range(50):
                m = recv()
                if m['op'] == 'cancelled':
                    break
            else:
                self.fail('Worker did not cancel')

            # 5. Ephemeral localhost Website Builder preview server
            send({'op': 'event', 'req': 6, 'rev': 1, 'action': 'preview'})
            p_res = recv()
            self.assertEqual(p_res['op'], 'commit')
            url = p_res['state']['preview_url']
            self.assertTrue(url.startswith('http://127.0.0.1:'))
            with urlopen(url, timeout=3) as resp:
                self.assertIn(b'Hello Site', resp.read())

            send({'op': 'shutdown'})
        finally:
            s_parent.close()
            proc.terminate()
            proc.wait(timeout=5)

    def test_bwrap_credential_shield_when_available(self):
        if not lumen_app_worker._bwrap_usable():
            self.skipTest('bwrap user namespaces unavailable inside this container')
        fake_home = self.root / 'home'
        ssh_dir = fake_home / '.ssh'
        ssh_dir.mkdir(parents=True, exist_ok=True)
        (ssh_dir / 'id_ed25519').write_text('TOP_SECRET_KEY', encoding='utf-8')
        app_dir = self.apps_dir / 'ProbeApp'
        app_dir.mkdir(parents=True)
        (app_dir / 'data').mkdir()
        manifest = {
            'app': 1, 'name': 'ProbeApp', 'icon': 'box',
            'window': {'kind': 'utility', 'width': 480, 'height': 320},
            'state': {'leaked': 0, 'net_ok': False},
            'root': {'id': 'r', 'type': 'stack', 'children': [{'id': 'b', 'type': 'button', 'label': 'Run', 'action': 'probe'}]},
        }
        code = f'''import os, socket
from pathlib import Path
from lumen import App
app = App()
@app.action("probe")
def probe(ctx, args):
    leaked = 0
    for rel in {list(_PROTECTED_REL_PREFIXES)!r}:
        p = Path({str(fake_home)!r}) / rel
        if p.exists():
            leaked += 1
    net_ok = False
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.settimeout(0.2)
        s.connect(("1.1.1.1", 80))
        net_ok = True
        s.close()
    except OSError:
        net_ok = False
    ctx.state["leaked"] = leaked
    ctx.state["net_ok"] = net_ok
'''
        (app_dir / 'app.json').write_text(json.dumps(manifest), encoding='utf-8')
        (app_dir / 'app.py').write_text(code, encoding='utf-8')
        s_parent, s_child = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
        proc = lumen_app_worker.spawn_worker_process(app_dir, s_child.fileno(), origin='imported', allow_network=False)
        s_child.close()
        try:
            s_parent.sendall((json.dumps({'op': 'event', 'req': 1, 'rev': 1, 'action': 'probe'}) + '\n').encode('utf-8'))
            data = json.loads(s_parent.recv(65536).decode('utf-8').splitlines()[0])
            self.assertEqual(data['state']['leaked'], 0)
            self.assertFalse(data['state']['net_ok'])
            s_parent.sendall((json.dumps({'op': 'shutdown'}) + '\n').encode('utf-8'))
        finally:
            s_parent.close()
            proc.wait(timeout=5)

    def test_cli_and_backend_end_to_end(self):
        created = console_apps.run(['create', 'ShopCRM', '--template', 'crm'])
        self.assertTrue(created['ok'])
        listed = console_apps.run(['list'])
        self.assertEqual([a['name'] for a in listed['apps']], ['ShopCRM'])
        val = console_apps.run(['validate', 'ShopCRM'])
        self.assertTrue(val['ok'])
        out_bundle = self.root / 'ShopCRM.lumenapp'
        exp = console_apps.run(['export', 'ShopCRM', str(out_bundle)])
        self.assertTrue(exp['ok'])
        self.assertTrue(out_bundle.is_file())
        loaded = app_builder_backend.handle_rpc({'op': 'load', 'path': created['path']})
        self.assertTrue(loaded['ok'])
        patched = app_builder_backend.handle_rpc({
            'op': 'patch_node',
            'path': created['path'],
            'id': 'new_btn',
            'patch': {'label': 'Add Opportunity'},
        })
        self.assertTrue(patched['ok'])
        self.assertIn('Add Opportunity', patched['manifest_text'])

    def test_mcp_personal_apps_tools(self):
        import lumen_mcp
        run_dir = self.root / 'mcp-run'
        run_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(run_dir, 0o700)
        home_dir = self.root / 'home'
        with patch.object(lumen_mcp, 'GLib', None):
            ctrl = lumen_mcp.MCPController(
                None,
                runtime_dir=run_dir,
                pref_path=home_dir / '.config' / 'lumenstep-mcp.json',
                home_dir=home_dir,
                personal=True,
            )
            try:
                ctrl.config.enabled = True
                tok = ctrl.register_session(thread_id='pa-test', mode_getter=lambda: 'full_access')
                created = ctrl.execute_tool('apps_create', {'name': 'McpCRM', 'template_id': 'crm'}, session_token=tok)
                self.assertTrue(created['ok'], created)
                listed = ctrl.execute_tool('apps_list', {}, session_token=tok)
                self.assertTrue(listed['ok'], listed)
                self.assertEqual([a['name'] for a in listed['apps']], ['McpCRM'])
                app_dir = Path(created['path'])
                manifest = json.loads((app_dir / 'app.json').read_text(encoding='utf-8'))
                app_py = (app_dir / 'app.py').read_text(encoding='utf-8')
                val = ctrl.execute_tool('apps_validate', {'manifest': manifest, 'app_py': app_py}, session_token=tok)
                self.assertTrue(val['ok'], val)
                manifest['description'] = 'Updated via MCP'
                upd = ctrl.execute_tool(
                    'apps_update',
                    {'name_or_path': 'McpCRM', 'manifest': manifest, 'app_py': app_py},
                    session_token=tok,
                )
                self.assertTrue(upd['ok'], upd)
                bundle = self.root / 'McpCRM.lumenapp'
                exp = ctrl.execute_tool(
                    'apps_export',
                    {'name_or_path': 'McpCRM', 'destination': str(bundle)},
                    session_token=tok,
                )
                self.assertTrue(exp['ok'], exp)
                self.assertTrue(bundle.is_file())
            finally:
                ctrl.shutdown()


def _wait_for_toplevel(app_id: str, timeout: float = 10.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        proc = subprocess.run(
            ['wlrctl', 'toplevel', 'find', f'app_id:{app_id}'],
            capture_output=True, check=False,
        )
        if proc.returncode == 0:
            return True
        time.sleep(0.15)
    return False


def _run_wayland_suite(shots_dir: Path) -> None:
    shots_dir.mkdir(parents=True, exist_ok=True)
    appearance = os.environ.get('LUMEN_TEST_APPEARANCE', 'light')
    runtime_dir = Path(os.environ['XDG_RUNTIME_DIR'])
    (runtime_dir / 'lumen-appearance').write_text(f'{appearance} 1766D8 0', encoding='utf-8')
    apps_dir = Path(os.environ['HOME']) / 'Apps'
    apps_dir.mkdir(parents=True, exist_ok=True)
    os.environ['LUMEN_APPS_DIR'] = str(apps_dir)
    os.environ['LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK'] = '1'

    # 1. Confirm zero personal app hosts running at boot.
    pg = subprocess.run(['pgrep', '-f', 'LumenAppHost|LumenAppBuilder'], capture_output=True, text=True, check=False)
    assert pg.returncode != 0, f'Unexpected app host/builder at boot: {pg.stdout}'

    # 2. Seed MiniCRM, PageStudio, and FillUp in ~/Apps/.
    crm = personal_apps.create_personal_app('MiniCRM', template_id='crm', root=apps_dir)
    page = personal_apps.create_personal_app('PageStudio', template_id='website_builder', root=apps_dir)
    fillup = personal_apps.create_personal_app('FillUp', template_id='tracker', root=apps_dir)

    host_bin = '/out/LumenAppHost.app/LumenAppHost'
    builder_bin = '/out/LumenAppBuilder.app/LumenAppBuilder'
    gs_args = ['-GSBackend', 'libgnustep-wayland', '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES']
    env = dict(os.environ)
    env['GNUSTEP_CONFIG_FILE'] = '/etc/GNUstep/GNUstep.conf'
    env['LUMEN_NATIVE'] = '1'
    env['LD_LIBRARY_PATH'] = '/opt/lumen'
    env['LUMEN_STALL_MS'] = '200'
    env['LUMEN_STALL_LOG'] = '/out/stalls.log'

    def _ipc(sock_name: str, payload: dict) -> dict:
        sock_path = runtime_dir / sock_name
        assert sock_path.exists(), f'Missing IPC socket {sock_path}'
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(2.0)
            s.connect(str(sock_path))
            s.sendall((json.dumps(payload) + '\n').encode('utf-8'))
            return json.loads(s.recv(4096).decode('utf-8'))

    procs = []
    try:
        if appearance == 'dark':
            env_fill = dict(env, LUMEN_USERAPP_DUMP_STATE='/tmp/dump-fillup-dark.json')
            p = subprocess.Popen(
                [host_bin, fillup['path'], *gs_args],
                env=env_fill,
                stdout=subprocess.DEVNULL,
                stderr=open('/out/fillup-dark.log', 'w'),
            )
            procs.append(p)
            assert _wait_for_toplevel(fillup['app_id'], timeout=12.0), f'Window did not appear: {fillup["app_id"]}'
            time.sleep(0.5)
            subprocess.run(['wlrctl', 'toplevel', 'focus', f'app_id:{fillup["app_id"]}'], check=False)
            time.sleep(0.4)
            subprocess.run(['grim', str(shots_dir / 'fillup-dark.png')], check=True)
            subprocess.run(['wlrctl', 'toplevel', 'minimize', f'app_id:{fillup["app_id"]}'], check=False)
            time.sleep(0.2)

            bp = subprocess.Popen(
                [builder_bin, crm['path'], *gs_args],
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=open('/out/app-builder-dark.log', 'w'),
            )
            procs.append(bp)
            assert _wait_for_toplevel('LumenAppBuilder', timeout=12.0), 'LumenAppBuilder window did not appear'
            time.sleep(1.2)
            subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenAppBuilder'], check=False)
            time.sleep(0.4)
            subprocess.run(['grim', str(shots_dir / 'app-builder-dark.png')], check=True)
            stall_log = Path('/out/stalls.log')
            stalls = [ln for ln in (stall_log.read_text(encoding='utf-8').splitlines() if stall_log.exists() else []) if ln.startswith('stall ')]
            assert not stalls, f'Main loop stall detected: {stalls}'
            print('WAYLAND_PERSONAL_APPS_DARK_PASS')
            return

        # Light mode: launch each app and verify independent Wayland app_ids!
        for info, shot in (
            (crm, 'minicrm-light.png'),
            (page, 'pagestudio-light.png'),
            (fillup, 'fillup-light.png'),
        ):
            dump_path = Path(f'/tmp/dump-{info["slug"]}.json')
            env_app = dict(env, LUMEN_USERAPP_DUMP_STATE=str(dump_path))
            p = subprocess.Popen(
                [host_bin, info['path'], *gs_args],
                env=env_app,
                stdout=subprocess.DEVNULL,
                stderr=open(f'/out/{info["slug"]}.log', 'w'),
            )
            procs.append(p)
            assert _wait_for_toplevel(info['app_id'], timeout=12.0), f'Window did not appear: {info["app_id"]}'
            time.sleep(0.5)
            subprocess.run(['wlrctl', 'toplevel', 'focus', f'app_id:{info["app_id"]}'], check=False)
            time.sleep(0.4)
            subprocess.run(['grim', str(shots_dir / shot)], check=True)
            subprocess.run(['wlrctl', 'toplevel', 'minimize', f'app_id:{info["app_id"]}'], check=False)
            time.sleep(0.2)

        # 4. Verify < 100 ms live hot-reload over per-app IPC socket!
        reply = _ipc('lumen-userapp-fillup.sock', {'op': 'reload'})
        assert reply.get('ok'), reply
        print(f"HOT_RELOAD_MS={reply.get('reload_ms', 0):.2f}")
        assert float(reply.get('reload_ms', 999)) < 100.0, f'Reload too slow: {reply}'

        # 4b. Verify uncommitted form field text + caret survive hot-reload!
        f_res = _ipc('lumen-userapp-minicrm.sock', {
            'op': 'test_focus',
            'id': 'deal_form::company',
            'text': 'Northwind Draft',
            'loc': 9,
        })
        assert f_res.get('ok'), f_res
        r_crm = _ipc('lumen-userapp-minicrm.sock', {'op': 'reload'})
        assert r_crm.get('ok'), r_crm
        print(f"MINICRM_HOT_RELOAD_MS={r_crm.get('reload_ms', 0):.2f}")
        assert float(r_crm.get('reload_ms', 999)) < 100.0, f'MiniCRM reload too slow: {r_crm}'
        dump_crm = json.loads(Path('/tmp/dump-minicrm.json').read_text(encoding='utf-8'))
        focus_crm = dump_crm.get('focus', {})
        print(f"FOCUS_AFTER_RELOAD={focus_crm}")
        assert focus_crm.get('id') == 'deal_form::company', f'Lost focus id after reload: {focus_crm}'
        assert focus_crm.get('text') == 'Northwind Draft', f'Lost uncommitted text after reload: {focus_crm}'
        assert int(focus_crm.get('loc', -1)) == 9, f'Lost caret loc after reload: {focus_crm}'

        # 5. Capture Compact (360x540) MiniCRM window check via labwc ResizeTo keybind (F10).
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:userapp-minicrm'], check=False)
        time.sleep(0.2)
        subprocess.run(['wtype', '-s', '200', '-k', 'F10', '-s', '100'], check=True)
        time.sleep(0.5)
        subprocess.run(['grim', str(shots_dir / 'minicrm-compact.png')], check=True)
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:userapp-minicrm'], check=False)

        # 6. Launch App Builder and capture screenshot.
        bp = subprocess.Popen(
            [builder_bin, crm['path'], *gs_args],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=open('/out/app-builder.log', 'w'),
        )
        procs.append(bp)
        assert _wait_for_toplevel('LumenAppBuilder', timeout=12.0), 'LumenAppBuilder window did not appear'
        time.sleep(1.2)
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenAppBuilder'], check=False)
        time.sleep(0.4)
        # An explicitly opened project is ready for a draft. Leave it unsent.
        subprocess.run(['wtype', 'Add a date field', '-s', '250'], check=True)
        subprocess.run(['grim', str(shots_dir / 'app-builder-light.png')], check=True)

        # 7. Verify all 3 apps still show distinct app_ids in compositor.
        tl = subprocess.run(['wlrctl', 'toplevel', 'list'], capture_output=True, text=True, check=True).stdout
        print('TOPLEVELS:\n' + tl)
        for aid in ('userapp-minicrm', 'userapp-pagestudio', 'userapp-fillup', 'LumenAppBuilder'):
            assert aid in tl, f'Missing {aid} in toplevel list: {tl}'

        stall_log = Path('/out/stalls.log')
        stalls = [ln for ln in (stall_log.read_text(encoding='utf-8').splitlines() if stall_log.exists() else []) if ln.startswith('stall ')]
        assert not stalls, f'Main loop stall detected: {stalls}'
        print('WAYLAND_PERSONAL_APPS_PASS')
    finally:
        for p in procs:
            p.terminate()
        for p in procs:
            try:
                p.wait(timeout=3)
            except subprocess.TimeoutExpired:
                p.kill()


if __name__ == '__main__':
    if len(sys.argv) >= 3 and sys.argv[1] == 'wayland':
        _run_wayland_suite(Path(sys.argv[2]))
    else:
        unittest.main(verbosity=2)
