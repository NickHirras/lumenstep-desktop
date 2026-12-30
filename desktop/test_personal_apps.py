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
import lumen_app_lan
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
        self.assertEqual([t['id'] for t in tpls], ['crm', 'website_builder', 'tracker', 'csv_tool', 'field_slips', 'blank'])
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
        self.assertTrue(any(p.startswith('Polishing details automatically') for p in phases), phases)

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
            for _ in range(250):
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

    def test_image_node_validation_rules(self):
        base = personal_apps.get_starter_template('blank')
        ok_m = deepcopy(base['manifest'])
        ok_m['state']['photo'] = ''
        ok_m['root']['children'].append({'id': 'img_ok', 'type': 'image', 'label': 'Photo', 'src': '$photo', 'height': 180})
        ok_m['root']['children'].append({'id': 'img_asset', 'type': 'image', 'label': 'Banner', 'src': 'assets/banner.png', 'height': 120})
        self.assertTrue(personal_apps.validate_personal_app(ok_m, base['app_py'])['ok'])

        bad_abs = deepcopy(base['manifest'])
        bad_abs['root']['children'].append({'id': 'img_abs', 'type': 'image', 'label': 'Bad', 'src': '/etc/passwd'})
        self.assertFalse(personal_apps.validate_personal_app(bad_abs, base['app_py'])['ok'])

        bad_trav = deepcopy(base['manifest'])
        bad_trav['root']['children'].append({'id': 'img_trav', 'type': 'image', 'label': 'Bad', 'src': '../secret.png'})
        self.assertFalse(personal_apps.validate_personal_app(bad_trav, base['app_py'])['ok'])

        bad_h = deepcopy(base['manifest'])
        bad_h['root']['children'].append({'id': 'img_h', 'type': 'image', 'label': 'Bad', 'src': 'assets/a.png', 'height': 999})
        self.assertFalse(personal_apps.validate_personal_app(bad_h, base['app_py'])['ok'])

    def test_sdk_attachments_and_ocr_path_safety(self):
        import lumen_app_sdk
        storage = self.root / 'data'
        storage.mkdir(parents=True)
        src_img = self.root / 'receipt.png'
        src_img.write_bytes(b'\x89PNGFAKE')

        seen_rpcs: list[dict] = []

        class _FakeTransport:
            def poll_cancel(self, _req_id):
                return False

            def rpc_with_fds(self, msg):
                seen_rpcs.append(msg)
                fd = os.open(src_img, os.O_RDONLY)
                return {'cancelled': False, 'name': 'receipt.png'}, [fd]

            def rpc(self, msg):
                seen_rpcs.append(msg)
                if msg.get('service') == 'ocr':
                    return {'ok': True, 'text': 'Total: $42.50'}
                return {'ok': True}

        ctx = lumen_app_sdk.AppContext(
            storage=storage,
            state={},
            transport=_FakeTransport(),
            origin='local',
            time_format='24h',
        )
        att = ctx.pick_attachment(subdir='receipts', types=['png'])
        self.assertIsNotNone(att)
        self.assertTrue(att['rel_path'].startswith('receipts/'))
        self.assertTrue((storage / att['rel_path']).is_file())
        self.assertEqual(ctx.ocr(att['rel_path']), 'Total: $42.50')
        with self.assertRaises(ValueError):
            ctx.ocr('../outside.png')
        self.assertTrue(ctx.open_attachment(att['rel_path']))
        self.assertEqual(seen_rpcs[-1]['service'], 'open_attachment')

        # SQLiteHelper ergonomics: RowDict supports key + positional indexing, named/scalar params & multi-stmt exec.
        ctx.db.exec('CREATE TABLE t1 (id INTEGER PRIMARY KEY, name TEXT); CREATE TABLE t2 (id INTEGER PRIMARY KEY, v INT);')
        ctx.db.execute('INSERT INTO t1 (name) VALUES (?)', 'Alpha')
        ctx.db.exec('INSERT INTO t2 (v) VALUES (:v)', {'v': 42})
        rows = ctx.db.query('SELECT COUNT(*) AS c FROM t1')
        self.assertIsInstance(rows[0], dict)
        self.assertEqual(rows[0]['c'], 1)
        self.assertEqual(rows[0][0], 1)
        self.assertEqual(json.loads(json.dumps(rows[0])), {'c': 1})
        self.assertEqual(ctx.db.query('SELECT v FROM t2 WHERE v = ?', 42)[0][0], 42)
        ctx.close()

    def test_author_think_strip_init_repair_and_local_discovery(self):
        good = personal_apps.get_starter_template('blank')
        broken_py = good['app_py'].replace('    pass', '    raise RuntimeError("boom at init")')
        replies = [
            '<think>planning carefully</think>\n' + json.dumps({
                'manifest': good['manifest'],
                'app_py': broken_py,
                'summary': 'Initial draft',
            }),
            json.dumps({
                'manifest': good['manifest'],
                'app_py': good['app_py'],
                'summary': 'Fixed init crash',
            }),
        ]
        outcome = app_author.generate_app_turn(
            'Make a blank app',
            author={'provider_name': 'Ollama', 'model_label': 'qwen3.5-9b', 'provider_id': 'ollama'},
            ask_fn=lambda _req, idx: replies[idx],
        )
        self.assertTrue(outcome['ok'], outcome)
        self.assertTrue(outcome['repaired'])
        self.assertEqual(outcome['attempts'], 2)

        with patch.object(app_author, 'discover_active_author', return_value={
            'provider_id': 'ollama', 'provider_name': 'Ollama', 'model': 'qwen3.5-9b', 'model_label': 'qwen3.5-9b',
            'spec': {'protocol': 'inference'},
        }), patch.object(app_author, 'default_ask_fn', return_value=lambda _req, _idx: replies[1]):
            c1 = app_builder_backend.handle_rpc({'op': 'ai_create', 'prompt': 'Build an app'})
            c2 = app_builder_backend.handle_rpc({'op': 'ai_create', 'prompt': 'Build another app'})
        self.assertTrue(c1['ok'] and c1['created'], c1)
        self.assertTrue(c2['ok'] and c2['created'], c2)
        self.assertNotEqual(c1['path'], c2['path'])

        fake_cfg = self.root / 'home' / '.config' / 'lumenstep-assistant.json'
        fake_cfg.parent.mkdir(parents=True, exist_ok=True)
        fake_cfg.write_text(json.dumps({'default_provider': 'ollama'}), encoding='utf-8')
        import local_models
        fake_providers = [
            {
                'id': 'ollama', 'name': 'Ollama', 'protocol': 'inference',
                'authState': 'signed_in', 'defaultModel': 'qwen3.5-9b', 'defaultModelLabel': 'qwen3.5-9b',
            },
        ]
        with patch.object(local_models, 'providers', return_value=fake_providers):
            found = app_author.discover_active_author()
        self.assertIsNotNone(found)
        self.assertEqual(found['provider_id'], 'ollama')
        self.assertEqual(found['model'], 'qwen3.5-9b')

    def test_author_fenced_blocks_and_repair_context(self):
        good = personal_apps.get_starter_template('blank')
        manifest_with_trailing_comma = json.dumps(good['manifest'], indent=2)[:-2] + ',\n}'
        py_with_quotes_and_regex = (
            'import re\n'
            'from lumen import App\n'
            'app = App()\n'
            '@app.init\n'
            'def init(ctx):\n'
            '    ctx.db.exec("""CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, body TEXT)""")\n'
            '    _ = re.search(r"total\\s*[:$]\\s*(\\d+\\.\\d{2})", "Total: $12.34")\n'
            '    ctx.state["status"] = "Ready with \\"quotes\\" and \\\\slashes\\\\"\n'
        )
        fenced_reply = (
            '<think>deciding layout</think>\n'
            'SUMMARY: Built notes app with regex and SQL.\n'
            f'```app.json\n{manifest_with_trailing_comma}\n```\n'
            f'```app.py\n{py_with_quotes_and_regex}\n```\n'
        )
        parsed = app_author.parse_author_reply(fenced_reply)
        self.assertEqual(parsed['summary'], 'Built notes app with regex and SQL.')
        self.assertIn('CREATE TABLE IF NOT EXISTS notes', parsed['app_py'])
        self.assertIn(r'r"total\s*[:$]\s*(\d+\.\d{2})"', parsed['app_py'])

        # Repair prompt includes the previous broken draft when SyntaxError happens or validation fails.
        broken_manifest = deepcopy(good['manifest'])
        broken_manifest['root']['children'].append({'id': 'bad_btn', 'type': 'button', 'label': 'Go', 'action': 'missing_fn'})
        seen_reqs: list[str] = []
        replies = [
            f'SUMMARY: Draft 1.\n```app.json\n{json.dumps(broken_manifest)}\n```\n```app.py\n{good["app_py"]}\n```',
            f'SUMMARY: Fixed button.\n```app.json\n{json.dumps(good["manifest"])}\n```\n```app.py\n{good["app_py"]}\n```',
        ]

        def _fake_ask(req: str, idx: int) -> str:
            seen_reqs.append(req)
            return replies[idx]

        out = app_author.generate_app_turn(
            'Build a blank note app',
            author={'provider_name': 'Ollama', 'model_label': 'qwen3.5-9b', 'provider_id': 'ollama'},
            ask_fn=_fake_ask,
        )
        self.assertTrue(out['ok'], out)
        self.assertTrue(out['repaired'])
        self.assertIn('Previous draft app.json:', seen_reqs[1])
        self.assertIn('missing_fn', seen_reqs[1])

        # Syntax error inside fenced app.py triggers clear line-numbered AuthorError.
        bad_syntax = f'SUMMARY: Bad.\n```app.json\n{json.dumps(good["manifest"])}\n```\n```app.py\ndef oops(:\n    pass\n```'
        with self.assertRaises(app_author.AuthorError) as ctx:
            app_author.parse_author_reply(bad_syntax)
        self.assertIn('syntax error on line 1', str(ctx.exception))

        # 2-child split is normalized to sidebar/detail and missing form keys are seeded in state.
        sloppy_manifest = {
            'app': 1, 'name': 'Normalized', 'icon': 'notes',
            'window': {'kind': 'document', 'width': 900, 'height': 600},
            'menus': [], 'state': {},
            'root': {
                'id': 's', 'type': 'split',
                'children': [
                    {'id': 'side', 'type': 'list', 'label': 'Items', 'items': []},
                    {'id': 'det', 'type': 'form', 'title': 'Edit', 'action': 'save',
                     'fields': [{'key': 'title', 'label': 'Title', 'remedy': 'Enter title.'}]},
                ],
            },
        }
        norm_py = 'from lumen import App\napp = App()\n@app.action("save")\ndef save(ctx, args): pass\n'
        norm_parsed = app_author.parse_author_reply(
            f'SUMMARY: Ok.\n```app.json\n{json.dumps(sloppy_manifest)}\n```\n```app.py\n{norm_py}\n```'
        )
        self.assertIn('sidebar', norm_parsed['manifest']['root'])
        self.assertIn('detail', norm_parsed['manifest']['root'])
        self.assertNotIn('children', norm_parsed['manifest']['root'])
        self.assertIn('title', norm_parsed['manifest']['state'])

        # Module-level app.storage access fails early with clear guidance.
        bad_storage = 'from lumen import App\napp = App()\nP = app.storage / "x.db"\n'
        with self.assertRaises(app_author.AuthorError) as ctx2:
            app_author.parse_author_reply(
                f'SUMMARY: Bad.\n```app.json\n{json.dumps(good["manifest"])}\n```\n```app.py\n{bad_storage}\n```'
            )
        self.assertIn('ctx.storage', str(ctx2.exception))

        # existing_db_path dry-run catches broken migrations against populated DB without mutating it.
        import sqlite3
        pop_db = self.root / 'existing.sqlite3'
        with sqlite3.connect(str(pop_db)) as conn:
            conn.execute('CREATE TABLE items (id INTEGER PRIMARY KEY, title TEXT)')
            conn.execute('INSERT INTO items (title) VALUES (?)', ('KeepMe',))
            conn.commit()
        broken_mig = (
            'from lumen import App\napp = App()\n'
            '@app.init\ndef init(ctx):\n'
            '    ctx.db.exec("CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY, title TEXT, extra TEXT)")\n'
            '    ctx.db.query("SELECT id, extra FROM items")\n'
        )
        fixed_mig = (
            'from lumen import App\napp = App()\n'
            '@app.init\ndef init(ctx):\n'
            '    ctx.db.exec("CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY, title TEXT)")\n'
            '    cols = {r["name"] for r in ctx.db.query("PRAGMA table_info(items)")}\n'
            '    if "extra" not in cols:\n'
            '        ctx.db.exec("ALTER TABLE items ADD COLUMN extra TEXT DEFAULT \'\'")\n'
            '    ctx.db.query("SELECT id, extra FROM items")\n'
        )
        mig_replies = [
            f'SUMMARY: Broken.\n```app.json\n{json.dumps(good["manifest"])}\n```\n```app.py\n{broken_mig}\n```',
            f'SUMMARY: Fixed.\n```app.json\n{json.dumps(good["manifest"])}\n```\n```app.py\n{fixed_mig}\n```',
        ]
        mig_seen: list[str] = []
        mig_out = app_author.generate_app_turn(
            'Add extra column',
            author={'provider_name': 'Ollama', 'model_label': 'qwen3.5-9b', 'provider_id': 'ollama'},
            existing_db_path=pop_db,
            ask_fn=lambda req, idx: (mig_seen.append(req), mig_replies[idx])[1],
        )
        self.assertTrue(mig_out['ok'], mig_out)
        self.assertTrue(mig_out['repaired'])
        self.assertIn('existing database copy', mig_seen[1])
        with sqlite3.connect(str(pop_db)) as conn:
            cols = [r[1] for r in conn.execute('PRAGMA table_info(items)').fetchall()]
            self.assertEqual(cols, ['id', 'title'])
            self.assertEqual(conn.execute('SELECT title FROM items').fetchone()[0], 'KeepMe')

    def test_author_catalog_default_provider_and_helium_selection(self):
        import assistant_drivers
        import local_models

        cfg_path = self.root / 'home' / '.config' / 'lumenstep-assistant.json'
        cfg_path.parent.mkdir(parents=True, exist_ok=True)
        cfg_path.write_text(json.dumps({'defaultProvider': 'antigravity'}), encoding='utf-8')

        fake_local = [
            {
                'id': 'ollama', 'name': 'Ollama', 'protocol': 'inference',
                'authState': 'signed_in', 'defaultModel': 'qwen3.5-9b',
                'defaultModelLabel': 'qwen3.5-9b',
                'models': [{'id': 'qwen3.5-9b', 'label': 'qwen3.5-9b'}],
            },
        ]
        agy_status = {
            'authState': 'signed_in',
            'defaultModel': 'gemini-4-neon',
            'defaultModelLabel': 'Gemini 4 Neon',
            'defaultEffort': 'high',
            'models': [
                {'id': 'gemini-4-neon', 'label': 'Gemini 4 Neon', 'defaultEffort': 'high'},
                {'id': 'gemini-helium', 'label': 'Gemini Helium', 'defaultEffort': 'medium'},
            ],
        }

        def _fake_probe(spec):
            if spec.get('id') == 'antigravity':
                return agy_status
            return {'authState': 'not_installed'}

        with patch.object(local_models, 'providers', return_value=fake_local), \
                patch.object(assistant_drivers, 'probe_provider_status', side_effect=_fake_probe):
            authors = app_author.list_available_authors()
            self.assertEqual(authors[0]['provider_id'], 'antigravity')
            self.assertEqual(authors[0]['model'], 'gemini-4-neon')
            keys = [a['key'] for a in authors]
            self.assertIn('antigravity:gemini-helium', keys)
            self.assertIn('ollama:qwen3.5-9b', keys)

            sel = app_builder_backend.handle_rpc({
                'op': 'select_author',
                'author_key': 'antigravity:gemini-helium',
                'effort': 'medium',
            })
            self.assertTrue(sel['ok'], sel)
            self.assertEqual(sel['author_key'], 'antigravity:gemini-helium')
            self.assertEqual(sel['effort'], 'medium')

            active = app_author.discover_active_author()
            self.assertIsNotNone(active)
            self.assertEqual(active['provider_id'], 'antigravity')
            self.assertEqual(active['model'], 'gemini-helium')
            self.assertEqual(active['effort'], 'medium')

            listed = app_builder_backend.handle_rpc({'op': 'list'})
            self.assertTrue(listed['ok'], listed)
            self.assertEqual(listed['author']['key'], 'antigravity:gemini-helium')
            self.assertEqual(listed['authors'][0]['key'], 'antigravity:gemini-helium')
            self.assertIn('provider_tree', listed)
            self.assertEqual(listed['provider_tree']['selected_provider'], 'antigravity')
            self.assertEqual(listed['provider_tree']['selected_model'], 'gemini-helium')
            self.assertEqual(listed['provider_tree']['selected_effort'], 'medium')

    def test_installed_wayland_env_and_theme_resolution(self):
        fake_theme = Path('/usr/lib/lumenstep/work/build/Lumen.theme')
        fake_conf = Path('/usr/lib/lumenstep/runtime.conf')
        real_is_dir = Path.is_dir
        real_is_file = Path.is_file

        def _is_dir(p):
            if p == fake_theme:
                return True
            return real_is_dir(p)

        def _is_file(p):
            if p == fake_conf:
                return True
            return real_is_file(p)

        with patch.object(Path, 'is_dir', _is_dir):
            self.assertEqual(app_builder_backend._resolve_theme_dir(), str(fake_theme))

        created = personal_apps.create_personal_app('EnvCheck', template_id='blank')
        captured: dict = {}

        def _fake_popen(cmd, **kwargs):
            captured['cmd'] = cmd
            captured['env'] = kwargs.get('env', {})
            return None

        clean_env = {'PATH': '/usr/bin:/bin', 'WAYLAND_DISPLAY': 'wayland-0'}
        with patch.dict(os.environ, clean_env, clear=True), \
                patch.object(app_builder_backend, 'ping_or_reload_running_app', return_value={'running': False}), \
                patch.object(app_builder_backend, 'resolve_host_binary', return_value='/usr/lib/lumenstep/opt/LumenAppHost.app/LumenAppHost'), \
                patch.object(os, 'access', return_value=True), \
                patch.object(Path, 'is_file', _is_file), \
                patch.object(Path, 'is_dir', _is_dir), \
                patch.object(subprocess, 'Popen', side_effect=_fake_popen):
            res = app_builder_backend.launch_or_reload_app(created['path'])
        self.assertTrue(res['ok'], res)
        self.assertEqual(captured['env'].get('GNUSTEP_CONFIG_FILE'), '/usr/lib/lumenstep/runtime.conf')
        self.assertEqual(captured['env'].get('LUMEN_INSTALLED'), '1')
        self.assertEqual(captured['env'].get('LUMEN_PERSONAL'), '1')
        self.assertEqual(captured['env'].get('LUMEN_NATIVE'), '1')
        self.assertEqual(captured['env'].get('LUMEN_DESKTOP'), '1')
        self.assertNotIn('LD_LIBRARY_PATH', captured['env'])
        self.assertIn('-GSBackend', captured['cmd'])
        self.assertIn('libgnustep-wayland', captured['cmd'])
        self.assertIn(str(fake_theme), captured['cmd'])

    def test_bwrap_ignores_home_python_shim(self):
        app_dir = self.apps_dir / 'ShimCheck'
        app_dir.mkdir(parents=True)
        (app_dir / 'data').mkdir()
        shim_dir = self.root / 'home' / '.local' / 'share' / 'mise' / 'shims'
        shim_dir.mkdir(parents=True)
        fake_py = shim_dir / 'python3'
        fake_py.write_text('#!/bin/sh\nexit 1\n', encoding='utf-8')
        os.chmod(fake_py, 0o755)
        s_parent, s_child = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            with patch.dict(os.environ, {'PATH': f'{shim_dir}:/usr/bin:/bin'}), \
                    patch.object(shutil, 'which', side_effect=lambda name: str(fake_py) if name == 'python3' else '/usr/bin/bwrap'):
                cmd = lumen_app_worker.build_bwrap_command(
                    app_dir,
                    child_fd=s_child.fileno(),
                    origin='local',
                    allow_network=True,
                    python_bin=str(fake_py),
                )
            self.assertIn('/usr/bin/python3', cmd)
            self.assertNotIn(str(fake_py), cmd)
            idx = cmd.index('--setenv')
            found_path_env = False
            for i in range(idx, len(cmd) - 2):
                if cmd[i] == '--setenv' and cmd[i + 1] == 'PATH':
                    self.assertEqual(cmd[i + 2], '/usr/bin:/bin')
                    found_path_env = True
            self.assertTrue(found_path_env, cmd)
        finally:
            s_parent.close()
            s_child.close()

    def test_provider_tree_grouped_and_fast_select_author(self):
        import assistant_drivers
        import local_models

        fake_claude_status = {
            'authState': 'signed_in',
            'defaultModel': 'claude-opus-5',
            'defaultModelLabel': 'Opus 5',
            'defaultEffort': 'high',
            'models': [
                {'id': 'claude-opus-5', 'label': 'Opus 5', 'group': 'Opus', 'efforts': ['medium', 'high', 'xhigh'], 'defaultEffort': 'high'},
                {'id': 'claude-sonnet-5', 'label': 'Sonnet 5', 'group': 'Sonnet', 'efforts': ['low', 'medium', 'high'], 'defaultEffort': 'medium'},
                {'id': 'claude-haiku-5', 'label': 'Haiku 5', 'group': 'Haiku', 'efforts': [], 'defaultEffort': ''},
            ],
        }
        fake_local = [
            {
                'id': 'ollama', 'name': 'Ollama', 'protocol': 'inference',
                'authState': 'signed_in', 'defaultModel': 'qwen3.5-9b',
                'defaultModelLabel': 'qwen3.5-9b',
                'models': [{'id': 'qwen3.5-9b', 'label': 'qwen3.5-9b', 'group': 'Local'}],
            },
        ]

        def _probe(spec):
            if spec.get('id') == 'claude':
                return fake_claude_status
            return {'authState': 'not_installed'}

        with patch.object(assistant_drivers, 'probe_provider_status', side_effect=_probe), \
                patch.object(local_models, 'providers', return_value=fake_local):
            listed = app_builder_backend.handle_rpc({'op': 'list'})
        self.assertTrue(listed['ok'], listed)
        tree = listed['provider_tree']
        self.assertEqual([p['id'] for p in tree['providers']], ['claude', 'ollama'])
        claude_models = tree['providers'][0]['models']
        self.assertEqual([m['group'] for m in claude_models], ['Opus', 'Sonnet', 'Haiku'])
        self.assertEqual(claude_models[0]['efforts'], ['medium', 'high', 'xhigh'])

        # Fast select_author must NOT re-probe providers or call discover_active_author.
        t0 = time.monotonic()
        with patch.object(app_author, 'discover_active_author', side_effect=AssertionError('should not probe!')), \
                patch.object(assistant_drivers, 'probe_provider_status', side_effect=AssertionError('should not probe!')):
            res = app_builder_backend.handle_rpc({
                'op': 'select_author',
                'author_key': 'claude:claude-sonnet-5',
                'effort': 'low',
            })
        elapsed_ms = (time.monotonic() - t0) * 1000.0
        self.assertTrue(res['ok'], res)
        self.assertLess(elapsed_ms, 50.0, f'select_author took {elapsed_ms:.1f}ms')
        cfg = json.loads((self.root / 'home' / '.config' / 'lumenstep-assistant.json').read_text(encoding='utf-8'))
        self.assertEqual(cfg['appBuilderProvider'], 'claude')
        self.assertEqual(cfg['appBuilderModel'], 'claude-sonnet-5')
        self.assertEqual(cfg['appBuilderEffort'], 'low')

    def test_stream_telemetry_and_artifact_diff(self):
        base = personal_apps.get_starter_template('blank')
        updated_m = deepcopy(base['manifest'])
        updated_m['name'] = 'Garage Log'
        updated_m['icon'] = 'gauge'
        updated_m['root']['children'].append({'id': 'tbl', 'type': 'table', 'label': 'Vehicles', 'columns': ['Name'], 'rows': []})
        updated_m['root']['children'].append({'id': 'btn', 'type': 'button', 'label': 'Add Vehicle', 'action': 'add_vehicle'})
        updated_py = (
            'from lumen import App\n'
            'app = App()\n'
            '@app.init\n'
            'def init(ctx):\n'
            '    ctx.db.exec("CREATE TABLE IF NOT EXISTS vehicles (id INTEGER PRIMARY KEY, name TEXT)")\n'
            '@app.action("add_vehicle")\n'
            'def add_vehicle(ctx, args):\n'
            '    ctx.state["status"] = "Added"\n'
        )
        reply = (
            'SUMMARY: Added vehicle table and Add Vehicle action.\n'
            f'```app.json\n{json.dumps(updated_m, indent=2)}\n```\n'
            f'```app.py\n{updated_py}\n```\n'
        )
        events: list[dict] = []
        tel = app_author._StreamTelemetry('Claude · Sonnet', events.append)
        tel.reset_attempt(1, 3, 'Thinking…')
        tel.feed_thinking('Planning schema\nCreate vehicles table')
        # Stream chunks spaced enough or force emit through stage transitions.
        tel.feed_text('SUMMARY: Added vehicle table.\n```app.json\n' + json.dumps(updated_m, indent=2) + '\n```\n')
        tel.emit(force=True)
        tel.feed_text('```app.py\n' + updated_py + '\n```\n')
        tel.emit(force=True)
        snap = tel.snapshot()
        self.assertEqual(snap['app_name'], 'Garage Log')
        self.assertEqual(snap['app_icon'], 'gauge')
        self.assertIn('vehicles', snap['tables'])
        self.assertIn('add_vehicle', snap['actions'])
        self.assertIn('table', snap['widget_kinds'])
        self.assertTrue(snap['code_tail'])
        stages_seen = {ev['stage_index'] for ev in events}
        self.assertTrue({0, 1, 2}.issubset(stages_seen), stages_seen)

        # Full generate_app_turn emits stages 0 -> 1 -> 2 -> 3 -> 4 across streamed chunks
        turn_events: list[dict] = []
        outcome = app_author.generate_app_turn(
            'Build garage tracker',
            author={'provider_name': 'Claude', 'model_label': 'Sonnet', 'provider_id': 'claude', 'effort': 'medium'},
            ask_fn=lambda _req, _idx: reply,
            on_event=turn_events.append,
        )
        self.assertTrue(outcome['ok'], outcome)
        self.assertEqual(outcome['effort'], 'medium')
        self.assertEqual(outcome['effort_label'], 'Medium')
        turn_stages = {ev['stage_index'] for ev in turn_events}
        # Single-shot reply contains both fences, so it advances 0 -> 2 -> 3 -> 4 immediately without throttling.
        self.assertTrue({0, 2, 3, 4}.issubset(turn_stages), turn_stages)

        # ai_turn returns artifact summary with unified_diff, added/removed counts, and next_suggestions.
        created = personal_apps.create_personal_app('Garage Log', template_id='blank')
        with patch.object(app_author, 'discover_active_author', return_value={
            'provider_id': 'claude', 'provider_name': 'Claude', 'model': 'sonnet', 'model_label': 'Sonnet',
            'effort': 'medium', 'effort_label': 'Medium', 'spec': {},
        }), patch.object(app_author, 'default_ask_fn', return_value=lambda _req, _idx: reply):
            upd = app_builder_backend.handle_rpc({
                'op': 'ai_turn',
                'path': created['path'],
                'prompt': 'Add vehicles table',
                'progress_file': str(Path(os.environ.get('XDG_RUNTIME_DIR') or '/tmp') / 'lumen-pa-unit-progress.json'),
            })
        self.assertTrue(upd['ok'], upd)
        art = upd['artifact']
        self.assertEqual(art['name'], 'Garage Log')
        self.assertGreater(art['added_lines'], 0)
        self.assertIn('add_vehicle', art['unified_diff'])
        self.assertIn('vehicles', art['tables'])
        self.assertTrue(art['next_suggestions'])
        self.assertLessEqual(len(art['next_suggestions']), 3)

        # DB-free creative app: capabilities reflect canvas/preview, headline stays DB-neutral,
        # and suggestions do not push receipt OCR.
        canvas_m = deepcopy(base['manifest'])
        canvas_m['name'] = 'Page Studio'
        canvas_m['icon'] = 'layers'
        canvas_m['root']['children'] = [
            {'id': 'cv', 'type': 'canvas', 'label': 'Artboard', 'width': 640, 'height': 400, 'items': []},
            {'id': 'hp', 'type': 'html_preview', 'label': 'Preview', 'html': '<p>Hi</p>', 'preview_url': ''},
            {'id': 'export_btn', 'type': 'button', 'label': 'Export HTML', 'action': 'export_html'},
        ]
        canvas_py = (
            'from lumen import App\n'
            'app = App()\n'
            '@app.init\n'
            'def init(ctx):\n'
            '    ctx.state["preview_url"] = ctx.serve_static_preview({"index.html": "<h1>Hello</h1>"})\n'
            '@app.action("export_html")\n'
            'def export_html(ctx, args):\n'
            '    ctx.save_file("index.html", "<h1>Hello</h1>")\n'
        )
        ctel = app_author._StreamTelemetry('Claude · Sonnet', None)
        ctel.feed_text('SUMMARY: Visual HTML layout builder.\n```app.json\n' + json.dumps(canvas_m, indent=2) + '\n```\n')
        ctel.feed_text('```app.py\n' + canvas_py + '\n```\n')
        csnap = ctel.snapshot()
        self.assertEqual(csnap['tables'], [])
        self.assertIn('2D Canvas', csnap['capabilities'])
        self.assertIn('Live Web Preview', csnap['capabilities'])
        self.assertIn('Rich Preview', csnap['capabilities'])
        self.assertIn('File Open/Save', csnap['capabilities'])
        self.assertNotIn('SQLite', csnap['headline'])
        csum = app_builder_backend._build_artifact_summary(canvas_m, canvas_py)
        self.assertEqual(csum['tables_count'], 0)
        self.assertNotIn('Add receipt photo OCR scanning', csum['next_suggestions'])
        self.assertLessEqual(len(csum['next_suggestions']), 3)

    def test_progress_callback_accepts_lumen_run_and_xdg_runtime_dir(self):
        xdg = self.root / 'xdg-run'
        lumen_run = xdg / 'lumenstep.abc123'
        lumen_run.mkdir(parents=True, exist_ok=True)
        with patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(xdg), 'LUMEN_RUN': str(lumen_run)}):
            p_lumen = lumen_run / 'prog-a.json'
            cb_lumen = app_builder_backend._progress_callback({'progress_file': str(p_lumen)})
            self.assertIsNotNone(cb_lumen)
            cb_lumen({'stage_index': 1, 'tokens': 120, 'headline': 'Designing UI'})
            self.assertEqual(json.loads(p_lumen.read_text(encoding='utf-8'))['tokens'], 120)

            p_xdg = xdg / 'prog-b.json'
            cb_xdg = app_builder_backend._progress_callback({'progress_file': str(p_xdg)})
            self.assertIsNotNone(cb_xdg)
            cb_xdg({'stage_index': 2, 'tokens': 340, 'headline': 'Writing logic'})
            self.assertEqual(json.loads(p_xdg.read_text(encoding='utf-8'))['stage_index'], 2)

            outside = Path('/etc/lumen-outside-prog.json')
            self.assertIsNone(app_builder_backend._progress_callback({'progress_file': str(outside)}))

    def test_scenarios_platform_enhancements(self):
        # 1. Manifest validator accepts progress, visible, dynamic $tone, large button, secret PIN field
        manifest = {
            'app': 1,
            'name': 'Timer & Goal Test',
            'icon': 'sparkles',
            'window': {'kind': 'utility', 'width': 560, 'height': 480},
            'menus': [],
            'grants': {},
            'state': {
                'alert_tone': 'danger',
                'show_admin': False,
                'goal_pct': 0.65,
                'goal_detail': '$78 / $120',
                'pin': '',
                'status': 'Ready',
            },
            'root': {
                'id': 'root_stack',
                'type': 'stack',
                'axis': 'vertical',
                'gap': 12,
                'children': [
                    {
                        'id': 'alert_box',
                        'type': 'group',
                        'title': 'Allergy Alert',
                        'tone': '$alert_tone',
                        'children': [
                            {'id': 'alert_txt', 'type': 'text', 'text': '$status', 'role': 'heading', 'tone': '$alert_tone'},
                        ],
                    },
                    {
                        'id': 'goal_bar',
                        'type': 'progress',
                        'label': 'Skateboard Goal',
                        'value': '$goal_pct',
                        'detail': '$goal_detail',
                        'tone': 'success',
                    },
                    {
                        'id': 'big_btn',
                        'type': 'button',
                        'label': 'Start Timer',
                        'role': 'primary',
                        'size': 'large',
                        'action': 'start_countdown',
                    },
                    {
                        'id': 'admin_panel',
                        'type': 'group',
                        'title': 'Parent Controls',
                        'visible': '$show_admin',
                        'children': [
                            {'id': 'pin_fld', 'type': 'field', 'label': 'PIN', 'value': '$pin', 'secret': True, 'change_action': 'pin_changed'},
                        ],
                    },
                ],
            },
        }
        app_py = (
            'from lumen import App\n'
            'app = App()\n'
            '@app.init\n'
            'def init(ctx):\n'
            '    ctx.state["status"] = "Peanut Allergy"\n'
            '@app.action("start_countdown")\n'
            'def start_countdown(ctx, args):\n'
            '    ctx.start_timer("tick", interval_ms=1000, repeat=True)\n'
            '    ctx.play_sound("chime")\n'
            '    ctx.copy_text("Timer started")\n'
            '    ctx.speak("Starting timer")\n'
            '@app.action("tick")\n'
            'def tick(ctx, args):\n'
            '    ctx.stop_timer("tick")\n'
            '@app.action("pin_changed")\n'
            'def pin_changed(ctx, args):\n'
            '    ctx.state["show_admin"] = (args.get("value") == "4821")\n'
        )
        rep = personal_apps.validate_personal_app(manifest, app_py, origin='local')
        self.assertTrue(rep['ok'], rep)

        # Invalid button size must fail cleanly
        bad_m = deepcopy(manifest)
        bad_m['root']['children'][2]['size'] = 'gigantic'
        bad_rep = personal_apps.validate_personal_app(bad_m, app_py, origin='local')
        self.assertFalse(bad_rep['ok'])

        # SDK timer ops & capability detection
        ctx = lumen_app_worker.lumen_app_sdk.AppContext(state={}, storage=self.root / 'sdk-timers', transport=None, origin='local')
        ctx.start_timer('tick', interval_ms=100, repeat=True)  # clamped to >= 250ms
        ctx.stop_timer('tick')
        self.assertEqual(ctx._timer_ops[0]['interval_ms'], 250)
        self.assertEqual(ctx._timer_ops[1], {'op': 'stop', 'action': 'tick'})
        ctx.close()
        caps = personal_apps.capabilities_for_app(manifest, app_py)
        self.assertTrue(caps['uses_timers'])
        self.assertTrue(caps['uses_audio'])
        self.assertTrue(caps['uses_clipboard'])

        # 2. CANNOT:, ANSWER:, and optional NOTE: parsing & generate_app_turn handling
        c_out = app_author.generate_app_turn(
            'Can we all use this from our own phones and see the same thing?',
            author={'provider_name': 'Claude', 'model_label': 'Sonnet', 'provider_id': 'claude'},
            ask_fn=lambda _req, _idx: 'CANNOT: Personal Apps run locally on this computer without a cloud server. You can share the .lumenapp file with family.',
        )
        self.assertFalse(c_out['ok'])
        self.assertTrue(c_out['info'])
        self.assertEqual(c_out['attempts'], 1)
        self.assertIn('locally', c_out['cannot'])

        a_out = app_author.generate_app_turn(
            'Where do I change my hourly rate?',
            author={'provider_name': 'Claude', 'model_label': 'Sonnet', 'provider_id': 'claude'},
            ask_fn=lambda _req, _idx: 'ANSWER: Open the Rates & Settings tab and update Hourly Rate — saved quotes keep their original rate.',
        )
        self.assertFalse(a_out['ok'])
        self.assertTrue(a_out['info'])
        self.assertEqual(a_out['attempts'], 1)
        self.assertIn('Rates & Settings', a_out['answer'])

        note_reply = (
            'SUMMARY: Built Timer & Goal Test.\n'
            'NOTE: Follows LumenStep system Light/Dark appearance.\n'
            f'```app.json\n{json.dumps(manifest, indent=2)}\n```\n'
            f'```app.py\n{app_py}\n```\n'
        )
        n_out = app_author.generate_app_turn(
            'Build timer app',
            author={'provider_name': 'Claude', 'model_label': 'Sonnet', 'provider_id': 'claude'},
            ask_fn=lambda _req, _idx: note_reply,
        )
        self.assertTrue(n_out['ok'], n_out)
        self.assertEqual(n_out['note'], 'Follows LumenStep system Light/Dark appearance.')

        tel = app_author._StreamTelemetry('Claude · Sonnet', None)
        tel.feed_text(note_reply)
        snap = tel.snapshot()
        self.assertIn('progress', snap['widget_kinds'])
        self.assertIn('Live Timers', snap['capabilities'])
        self.assertIn('Sound & Speech', snap['capabilities'])
        self.assertIn('Clipboard', snap['capabilities'])

    def test_selftest_suggestions_history_identity_pin_and_os_bridges(self):
        # 1. Click-through self-test catches a broken select_action handler (even though @app.init passes) and auto-repairs it!
        m = {
            'app': 1,
            'name': 'Meal Desk',
            'icon': 'notes',
            'accent': 'emerald',
            'window': {'kind': 'utility', 'width': 640, 'height': 480},
            'menus': [],
            'grants': {},
            'state': {'items': [], 'selected': '', 'detail': ''},
            'root': {
                'id': 'root_stack',
                'type': 'stack',
                'axis': 'vertical',
                'gap': 12,
                'children': [
                    {'id': 'meal_list', 'type': 'list', 'label': 'Meals', 'items': '$items', 'selected': '$selected', 'select_action': 'pick_meal'},
                    {'id': 'detail_txt', 'type': 'text', 'text': '$detail'},
                ],
            },
        }
        broken_py = (
            'from lumen import App\n'
            'app = App()\n'
            '@app.init\n'
            'def init(ctx):\n'
            '    ctx.state["items"] = [{"key": "1", "title": "Tacos", "detail": "Beef"}]\n'
            '@app.action("pick_meal")\n'
            'def pick_meal(ctx, args):\n'
            '    ctx.state["detail"] = args["missing_key_boom"]\n'
        )
        fixed_py = (
            'from lumen import App\n'
            'app = App()\n'
            '@app.init\n'
            'def init(ctx):\n'
            '    ctx.state["items"] = [{"key": "1", "title": "Tacos", "detail": "Beef"}]\n'
            '@app.action("pick_meal")\n'
            'def pick_meal(ctx, args):\n'
            '    ctx.state["detail"] = str(args.get("key") or "")\n'
            '    ctx.add_calendar_event("Taco Night", "2026-12-31")\n'
            '    ctx.pick_contact("Mom")\n'
            '    ctx.compose_mail("mom@example.com", "Dinner", "Tacos!")\n'
        )
        replies = [
            f'SUMMARY: Built Meal Desk.\n```app.json\n{json.dumps(m, indent=2)}\n```\n```app.py\n{broken_py}\n```\n',
            (
                'SUMMARY: Fixed meal selection.\n'
                'SUGGESTIONS: Add weekly meal plan | Track fridge expiry | Share grocery list\n'
                f'```app.json\n{json.dumps(m, indent=2)}\n```\n'
                f'```app.py\n{fixed_py}\n```\n'
            ),
        ]
        seen_reqs: list[str] = []

        def fake_ask(req: str, idx: int) -> str:
            seen_reqs.append(req)
            return replies[min(idx, len(replies) - 1)]

        out = app_author.generate_app_turn(
            'Build Meal Desk',
            author={'provider_name': 'Claude', 'model_label': 'Sonnet', 'provider_id': 'claude'},
            ask_fn=fake_ask,
        )
        self.assertTrue(out['ok'], out)
        self.assertTrue(out['repaired'])
        self.assertEqual(out['attempts'], 2)
        self.assertIn('missing_key_boom', seen_reqs[1])
        self.assertEqual(out['suggestions'], ['Add weekly meal plan', 'Track fridge expiry', 'Share grocery list'])

        # Telemetry detects Calendar, Contacts, Mail bridges
        tel = app_author._StreamTelemetry('Claude · Sonnet', None)
        tel.feed_text(replies[1])
        caps = tel.snapshot()['capabilities']
        self.assertIn('Calendar', caps)
        self.assertIn('Contacts', caps)
        self.assertIn('Mail', caps)

        # 2. Prompt memory persists across ai_create -> ai_turn & surfaces domain suggestions
        with patch.object(app_author, 'discover_active_author', return_value={
            'provider_id': 'claude', 'provider_name': 'Claude', 'model': 'sonnet', 'model_label': 'Sonnet',
            'effort': 'medium', 'effort_label': 'Medium', 'spec': {},
        }), patch.object(app_author, 'default_ask_fn', return_value=lambda _r, _i: replies[1]):
            created = app_builder_backend.handle_rpc({'op': 'ai_create', 'prompt': 'Build Meal Desk with tacos'})
        self.assertTrue(created['ok'], created)
        self.assertEqual(created['artifact']['next_suggestions'], ['Add weekly meal plan', 'Track fridge expiry', 'Share grocery list'])
        self.assertEqual(created['accent'], 'emerald')

        captured_prompt: list[str] = []
        with patch.object(app_author, 'discover_active_author', return_value={
            'provider_id': 'claude', 'provider_name': 'Claude', 'model': 'sonnet', 'model_label': 'Sonnet',
            'effort': 'medium', 'effort_label': 'Medium', 'spec': {},
        }), patch.object(app_author, 'default_ask_fn', return_value=lambda req, _i: (captured_prompt.append(req) or replies[1])):
            upd = app_builder_backend.handle_rpc({'op': 'ai_turn', 'path': created['path'], 'prompt': 'Add spice filter'})
        self.assertTrue(upd['ok'], upd)
        self.assertTrue(captured_prompt and 'Build Meal Desk with tacos' in captured_prompt[0])

        # 3. Identity update (icon + custom gradient accent) & Dock pinning + origin_kind labels
        svg_sunset = personal_apps.render_app_icon_svg('notes', 'Meal Desk', accent='sunset')
        self.assertIn('#ff9a5c', svg_sunset)
        id_res = app_builder_backend.handle_rpc({
            'op': 'update_identity', 'path': created['path'], 'icon': 'sparkles', 'accent': 'sunset',
        })
        self.assertTrue(id_res['ok'], id_res)
        self.assertEqual(id_res['icon'], 'sparkles')
        self.assertEqual(id_res['accent'], 'sunset')

        pin_on = app_builder_backend.handle_rpc({'op': 'toggle_pin', 'path': created['path'], 'pinned': True})
        self.assertTrue(pin_on['ok'] and pin_on['pinned'])
        self.assertTrue(personal_apps.is_app_pinned_to_dock(created['path']))
        pin_off = app_builder_backend.handle_rpc({'op': 'toggle_pin', 'path': created['path'], 'pinned': False})
        self.assertTrue(pin_off['ok'] and not pin_off['pinned'])
        self.assertFalse(personal_apps.is_app_pinned_to_dock(created['path']))

        # Unregistered folder shows origin_kind='folder' (distinct from 'local' and 'imported')
        manual = personal_apps.apps_root() / 'ManualFolder'
        manual.mkdir(parents=True, exist_ok=True)
        (manual / 'app.json').write_text(json.dumps(m), encoding='utf-8')
        (manual / 'app.py').write_text(fixed_py, encoding='utf-8')
        catalog = {a['folder']: a for a in personal_apps.list_personal_apps()}
        self.assertEqual(catalog['Meal Desk']['origin_kind'], 'local')
        self.assertEqual(catalog['ManualFolder']['origin_kind'], 'folder')

    def test_lan_companion_server_security_qr_and_live_sync(self):
        import http.client
        import re as _re
        from urllib.parse import urlparse

        # 1. Manifest companion + host_only validation & capabilities
        app_dir = self.apps_dir / 'CareLog'
        (app_dir / 'data' / 'photos').mkdir(parents=True, exist_ok=True)
        (app_dir / 'data' / 'photos' / 'dog.png').write_bytes(b'\x89PNG\r\n\x1a\nFAKEPNG')
        (app_dir / 'data' / 'photos' / 'shape.svg').write_text(
            '<svg xmlns="http://www.w3.org/2000/svg"><circle r="5"/></svg>')
        (app_dir / 'data' / 'photos' / 'alias.png').symlink_to('dog.png')
        (app_dir / 'data' / 'album').symlink_to('photos', target_is_directory=True)
        (app_dir / 'data' / 'app.sqlite3').write_bytes(b'SQLITE_PRIVATE')
        manifest = {
            'app': 1, 'name': 'CareLog', 'icon': 'check',
            'window': {'kind': 'utility', 'width': 640, 'height': 480},
            'companion': {'default_mode': 'interactive'},
            'state': {'count': '0', 'last_by': 'None', 'secret_key': 'Answer: 42'},
            'root': {'id': 'r', 'type': 'stack', 'axis': 'vertical', 'children': [
                {'id': 's1', 'type': 'stat', 'label': 'Logs', 'value': '$count'},
                {'id': 'b1', 'type': 'button', 'label': 'Fed Luna', 'size': 'large', 'role': 'primary', 'action': 'log_care'},
                {'id': 'host_box', 'type': 'group', 'title': 'Host Answer Key', 'host_only': True, 'children': [
                    {'id': 'sec_txt', 'type': 'text', 'text': '$secret_key'},
                    {'id': 'host_btn', 'type': 'button', 'label': 'Reset All', 'action': 'host_reset'},
                ]},
            ]},
        }
        app_py = (
            'from lumen import App\n'
            'app = App()\n'
            '@app.action("log_care")\n'
            'def log_care(ctx, args):\n'
            '    who = (args.get("_client") or {}).get("name", "Host")\n'
            '    ctx.state["count"] = str(int(ctx.state.get("count") or 0) + 1)\n'
            '    ctx.state["last_by"] = who\n'
            '@app.action("host_reset")\n'
            'def host_reset(ctx, args):\n'
            '    ctx.state["count"] = "0"\n'
        )
        (app_dir / 'app.json').write_text(json.dumps(manifest), encoding='utf-8')
        (app_dir / 'app.py').write_text(app_py, encoding='utf-8')
        rep = personal_apps.validate_personal_app(manifest, app_py, origin='local')
        self.assertTrue(rep['ok'], rep)
        self.assertTrue(personal_apps.capabilities_for_app(manifest, app_py)['supports_companion'])
        bad_m = deepcopy(manifest)
        bad_m['companion'] = {'default_mode': 'public'}
        self.assertFalse(personal_apps.validate_personal_app(bad_m, app_py, origin='local')['ok'])

        # 2. Private IP guard & host_only stripping
        self.assertTrue(lumen_app_lan.is_private_lan_ip('192.168.1.42'))
        self.assertTrue(lumen_app_lan.is_private_lan_ip('10.0.0.8'))
        self.assertFalse(lumen_app_lan.is_private_lan_ip('8.8.8.8'))
        self.assertFalse(lumen_app_lan.is_private_lan_ip('169.254.1.2'))
        filtered, allowed = lumen_app_lan.filter_manifest_for_companion(manifest)
        self.assertIn('log_care', allowed)
        self.assertNotIn('host_reset', allowed)
        self.assertNotIn('host_box', json.dumps(filtered))

        # 3. Imported app defaults strictly to read_only until explicitly approved
        imp_srv = lumen_app_lan.LanCompanionServer(
            app_dir=app_dir, manifest=manifest, state=manifest['state'],
            mode='interactive', bind_host='127.0.0.1',
        )
        try:
            imp_info = imp_srv.start()
            self.assertEqual(imp_info['origin'], 'imported')
            self.assertEqual(imp_info['mode'], 'read_only')
            self.assertEqual(imp_srv.set_mode('interactive', approved_imported=False)['mode'], 'read_only')
            self.assertEqual(imp_srv.set_mode('interactive', approved_imported=True)['mode'], 'interactive')
        finally:
            imp_srv.stop()

        # 4. Local app full HTTP/Auth/CSRF/SSE/Media/PIN-lockout lifecycle
        personal_apps.mark_local_app(app_dir)
        host_events: list[dict] = []
        srv = lumen_app_lan.LanCompanionServer(
            app_dir=app_dir, manifest=manifest, state=manifest['state'],
            mode='interactive', bind_host='127.0.0.1',
            on_host_message=host_events.append,
        )
        try:
            info = srv.start()
            self.assertEqual(info['origin'], 'local')
            self.assertEqual(info['mode'], 'interactive')
            self.assertGreaterEqual(info['qr']['size'], 25)
            self.assertEqual(len(info['qr']['rows']), info['qr']['size'])
            host_port = f"127.0.0.1:{info['port']}"

            def _req(method, path, body=None, headers=None):
                conn = http.client.HTTPConnection('127.0.0.1', info['port'], timeout=4)
                hdrs = dict(headers or {})
                raw = None
                if body is not None:
                    raw = json.dumps(body).encode('utf-8')
                    hdrs.setdefault('Content-Type', 'application/json')
                conn.request(method, path, body=raw, headers=hdrs)
                resp = conn.getresponse()
                data = resp.read()
                r_hdrs = dict(resp.getheaders())
                conn.close()
                return resp.status, r_hdrs, data

            # Unauthenticated checks
            st, _, body = _req('GET', '/')
            self.assertEqual(st, 200)
            self.assertIn(b'6-Digit Code', body)
            self.assertEqual(_req('GET', '/api/state')[0], 401)
            self.assertEqual(_req('GET', '/join?t=invalid-token')[0], 403)

            # Join via QR token -> HttpOnly SameSite=Strict cookie
            j_path = urlparse(info['join_url']).path + '?' + urlparse(info['join_url']).query
            st, hdrs, _ = _req('GET', j_path)
            self.assertEqual(st, 302)
            set_cookie = hdrs.get('Set-Cookie', '')
            self.assertIn('HttpOnly', set_cookie)
            self.assertIn('SameSite=Strict', set_cookie)
            cookie_val = set_cookie.split(';', 1)[0]

            # Load companion page and extract CSRF token
            st, _, page = _req('GET', '/', headers={'Cookie': cookie_val})
            self.assertEqual(st, 200)
            m = _re.search(rb'const CSRF = "([^"]+)"', page)
            self.assertIsNotNone(m, 'Missing CSRF token in companion page')
            csrf = m.group(1).decode('ascii')

            # CSRF & Origin & Host protections
            self.assertEqual(_req('POST', '/api/action', {'action': 'log_care'}, {'Cookie': cookie_val})[0], 403)
            self.assertEqual(_req('POST', '/api/action', {'action': 'log_care'}, {
                'Cookie': cookie_val, 'X-Lumen-CSRF': csrf, 'Origin': 'http://evil.example',
            })[0], 403)
            # Hidden host_only action blocked
            self.assertEqual(_req('POST', '/api/action', {'action': 'host_reset'}, {
                'Cookie': cookie_val, 'X-Lumen-CSRF': csrf, 'Origin': f'http://{host_port}',
            })[0], 403)

            # Valid interactive action forwards _client metadata to host
            st, _, _ = _req('POST', '/api/action', {'action': 'log_care', 'args': {'source_id': 'b1'}}, {
                'Cookie': cookie_val, 'X-Lumen-CSRF': csrf, 'Origin': f'http://{host_port}',
            })
            self.assertEqual(st, 200)
            lan_ev = next((e for e in host_events if e.get('op') == 'lan_event'), None)
            self.assertIsNotNone(lan_ev)
            self.assertEqual(lan_ev['action'], 'log_care')
            self.assertEqual(lan_ev['args']['_client']['via'], 'lan')

            # View-only mode rejects POST /api/action at HTTP layer
            srv.set_mode('read_only')
            self.assertEqual(_req('POST', '/api/action', {'action': 'log_care'}, {
                'Cookie': cookie_val, 'X-Lumen-CSRF': csrf, 'Origin': f'http://{host_port}',
            })[0], 403)
            srv.set_mode('interactive')

            # Media jail: allows photos/dog.png, blocks ../ and .sqlite3
            st, _, png_bytes = _req('GET', '/media/photos/dog.png', headers={'Cookie': cookie_val})
            self.assertEqual(st, 200)
            self.assertTrue(png_bytes.startswith(b'\x89PNG'))
            st, headers, svg_bytes = _req('GET', '/media/photos/shape.svg', headers={'Cookie': cookie_val})
            self.assertEqual(st, 200)
            self.assertEqual(headers['Content-Type'], 'image/svg+xml')
            self.assertEqual(headers['Content-Security-Policy'],
                             "sandbox; default-src 'none'; style-src 'unsafe-inline'")
            self.assertIn(b'<circle', svg_bytes)
            for alias in ('photos/alias.png', 'album/dog.png'):
                self.assertEqual(_req('GET', f'/media/{alias}', headers={'Cookie': cookie_val})[0], 404)
            self.assertEqual(_req('GET', '/media/app.sqlite3', headers={'Cookie': cookie_val})[0], 404)
            self.assertEqual(_req('GET', '/media/../app.py', headers={'Cookie': cookie_val})[0], 404)

            # SSE stream receives snapshot, live state push, confirm modal, and ended on reset_code
            sse_conn = http.client.HTTPConnection('127.0.0.1', info['port'], timeout=4)
            sse_conn.request('GET', '/api/events', headers={'Cookie': cookie_val})
            sse_resp = sse_conn.getresponse()
            self.assertEqual(sse_resp.status, 200)
            seen_events: list[tuple[str, dict]] = []

            def _read_sse():
                ev_type = ''
                while True:
                    line = sse_resp.fp.readline()
                    if not line:
                        break
                    txt = line.decode('utf-8', errors='replace').strip()
                    if txt.startswith('event:'):
                        ev_type = txt[6:].strip()
                    elif txt.startswith('data:'):
                        seen_events.append((ev_type, json.loads(txt[5:].strip())))
                        if ev_type == 'ended':
                            break

            t_sse = threading.Thread(target=_read_sse, daemon=True)
            t_sse.start()
            time.sleep(0.15)
            srv.push_state({'count': '1', 'last_by': 'Mom'}, rev=2, toast='Logged!')
            cid = lan_ev['client']['id']
            self.assertTrue(srv.push_confirm(cid, 'c-1', 'Delete?', 'Cannot undo.', 'Delete', True))
            time.sleep(0.15)
            new_info = srv.reset_code()
            t_sse.join(timeout=3.0)
            sse_conn.close()
            ev_names = [e[0] for e in seen_events]
            self.assertIn('snapshot', ev_names)
            self.assertIn('state', ev_names)
            self.assertIn('confirm', ev_names)
            self.assertIn('ended', ev_names)
            self.assertNotEqual(new_info['pin'], info['pin'])

            # PIN lockout after 5 wrong guesses
            for _ in range(5):
                self.assertEqual(_req('POST', '/api/pin', {'pin': '000000'}, {'Origin': f'http://{host_port}'})[0], 403)
            self.assertEqual(_req('POST', '/api/pin', {'pin': new_info['pin']}, {'Origin': f'http://{host_port}'})[0], 429)
        finally:
            srv.stop()

    def test_expressive_ui_schema_sdk_and_html_renderer(self):
        """Verify window mood/accent/kiosk, card_grid, enhanced image/canvas, celebrate & WeasyPrint HTML."""
        manifest = {
            'app': 1,
            'name': 'Plant & Date Studio',
            'icon': 'sparkles',
            'window': {
                'kind': 'document',
                'width': 920,
                'height': 640,
                'appearance': '$mood',
                'accent': 'rose',
                'tinted': True,
                'text_scale': 1.25,
                'chrome': 'minimal',
            },
            'menus': [],
            'state': {
                'mood': 'dark',
                'selected_card': 'p1',
                'cards': [
                    {'key': 'p1', 'title': 'Monstera', 'subtitle': 'Water in 2 days', 'emoji': '🪴', 'badge': 'Healthy',
                     'back_title': 'Care Notes', 'back_body': 'Bright indirect light, mist weekly.'},
                ],
                'wheel_items': [
                    {'id': 'w1', 'kind': 'wedge', 'x': 40, 'y': 20, 'w': 240, 'h': 240,
                     'start_angle': 0, 'sweep_angle': 120, 'fill': '#D63384', 'title': 'Sushi Night', 'rotation': 0},
                ],
                'photo': '',
                'caption': 'Sunday picnic with the grandkids',
                'report_html': '<html><body><h1>Doctor Summary</h1><p>BP: 118/76</p></body></html>',
            },
            'root': {
                'id': 'root', 'type': 'stack', 'axis': 'vertical', 'gap': 12,
                'children': [
                    {'id': 'deck', 'type': 'card_grid', 'label': 'Cards', 'layout': 'deck', 'columns': 'auto',
                     'items': '$cards', 'selected': '$selected_card', 'click_action': 'pick_card', 'flip_action': 'flip_card'},
                    {'id': 'wheel', 'type': 'canvas', 'label': 'Spinner', 'width': 320, 'height': 280,
                     'background': 'clean', 'draggable': False, 'items': '$wheel_items', 'click_action': 'spin'},
                    {'id': 'frame', 'type': 'image', 'label': 'Photo Frame', 'src': '$photo', 'fit': 'cover', 'fill': True, 'caption': '$caption'},
                    {'id': 'rep', 'type': 'html_preview', 'label': 'Report', 'html': '$report_html'},
                ],
            },
        }
        app_py = (
            'from lumen import App\n'
            'app = App()\n'
            '@app.action("pick_card")\n'
            'def pick_card(ctx, args):\n'
            '    ctx.state["selected_card"] = str(args.get("key") or "")\n'
            '@app.action("flip_card")\n'
            'def flip_card(ctx, args):\n'
            '    ctx.celebrate("confetti")\n'
            '@app.action("spin")\n'
            'def spin(ctx, args):\n'
            '    ctx.celebrate("stars")\n'
            '    ctx.print_html(ctx.state["report_html"], title="Doctor Summary")\n'
        )
        rep = personal_apps.validate_personal_app(manifest, app_py, origin='local')
        self.assertTrue(rep['ok'], rep)
        caps = personal_apps.capabilities_for_app(manifest, app_py)
        self.assertTrue(caps['uses_card_grid'])
        self.assertTrue(caps['uses_custom_mood'])
        self.assertTrue(caps['uses_print'])

        # Reject invalid window accent, appearance, chrome, text_scale, card_grid layout, and image fit.
        for mutate in (
            lambda m: m['window'].update({'accent': 'not-a-color'}),
            lambda m: m['window'].update({'appearance': 'sepia'}),
            lambda m: m['window'].update({'chrome': 'borderless'}),
            lambda m: m['window'].update({'text_scale': 3.5}),
            lambda m: m['root']['children'][0].update({'layout': 'carousel'}),
            lambda m: m['root']['children'][2].update({'fit': 'stretch'}),
        ):
            bad = deepcopy(manifest)
            mutate(bad)
            bad_rep = personal_apps.validate_personal_app(bad, app_py, origin='local')
            self.assertFalse(bad_rep['ok'], bad)

        # Verify SDK celebrate clamping.
        ctx = lumen_app_worker.lumen_app_sdk.AppContext(state={}, storage=self.root / 'sdk-cel', transport=None, origin='local')
        ctx.celebrate('stars')
        self.assertEqual(ctx.celebrate_style, 'stars')
        ctx.celebrate('unknown')
        self.assertEqual(ctx.celebrate_style, 'confetti')
        ctx.close()

        # Verify offline WeasyPrint HTML renderer when weasyprint is installed (in Linux container).
        try:
            import weasyprint  # noqa: F401
            has_weasy = True
        except ImportError:
            has_weasy = False
        if has_weasy:
            import lumen_app_html
            from xml.etree import ElementTree

            svg = lumen_app_html._sanitize_svg_bytes(
                b'<svg xmlns="http://www.w3.org/2000/svg"><metadata>Example</metadata>'
                b'<rect width="40" height="20" fill="#123456" data-note="Sample"/></svg>')
            rect, = ElementTree.fromstring(svg)
            self.assertTrue(rect.tag.endswith('}rect'))
            self.assertEqual(rect.attrib, {'width': '40', 'height': '20', 'fill': '#123456'})
            os.environ['LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK'] = '1'
            sample_dir = self.root / 'html-sample'
            sample_dir.mkdir(parents=True, exist_ok=True)
            html = (
                '<!doctype html><html><head><style>'
                'body{font-family:sans-serif;color:#202B43}'
                '.badge{background:#2F9E44;color:#fff;padding:4px 10px;border-radius:12px}'
                '</style></head><body>'
                '<h1>1-Page Doctor Summary</h1><span class="badge">Normal Vitals</span>'
                '<script>alert("xss")</script>'
                '<img src="https://evil.example/tracker.png" alt="blocked">'
                '<img src="../../etc/passwd" alt="traversal">'
                '<svg width="60" height="20"><rect width="60" height="20" fill="#4263EB"/></svg>'
                '</body></html>'
            )
            pdf_prev = lumen_app_html.render_html_to_pdf(html, app_dir=sample_dir, width=640, mode='preview', dark=False)
            self.assertTrue(pdf_prev.startswith(b'%PDF-'))
            pdf_print = lumen_app_html.render_html_to_pdf(html, app_dir=sample_dir, width=612, mode='print', dark=False)
            self.assertTrue(pdf_print.startswith(b'%PDF-'))

    def test_model_budget_assessment_and_cloud_nudge(self):
        """Cloud models stay unconstrained; on-device 4K models estimate room and nudge to cloud when ambitious."""
        providers = [
            {'id': 'local', 'name': 'On This Device', 'protocol': 'inference', 'defaultModel': 'qwen-local'},
            {'id': 'claude', 'name': 'Claude', 'protocol': 'claude', 'defaultModel': 'sonnet'},
        ]
        # Cloud model: unconstrained, no message.
        cloud_b = app_author.assess_model_budget('claude', 'claude', 'Build a huge multi-tab CRM dashboard with charts and OCR', providers=providers)
        self.assertFalse(cloud_b['constrained'])
        self.assertEqual(cloud_b['level'], 'unconstrained')

        # On-device model + short focused prompt: comfortable room.
        good_b = app_author.assess_model_budget('local', 'inference', 'Simple daily water counter with two buttons', providers=providers)
        self.assertTrue(good_b['constrained'])
        self.assertEqual(good_b['level'], 'good')
        self.assertGreater(good_b['room_percent'], 50)

        # On-device model + ambitious prompt: nudges to Claude.
        tight_b = app_author.assess_model_budget(
            'local', 'inference',
            'Build a multi-tab dashboard with animated 3D spinner wheel, confetti, SQLite database, charts, OCR receipts, and PDF print reports',
            providers=providers,
        )
        self.assertTrue(tight_b['constrained'])
        self.assertEqual(tight_b['level'], 'tight')
        self.assertEqual(tight_b['cloud_suggestion']['provider_id'], 'claude')
        self.assertIn('Claude', tight_b['message'])

        # On-device model + huge existing app: critical over-budget.
        big_src = 'x = 1\n' * 2000
        over_b = app_author.assess_model_budget('local', 'inference', 'Add another tab', app_py=big_src, providers=providers)
        self.assertEqual(over_b['level'], 'critical')
        self.assertEqual(over_b['room_percent'], 0)

    def test_form_inline_pickers_multiselect_and_audio_validation(self):
        manifest = {
            'app': 1,
            'name': 'MealCapsule',
            'icon': 'mic',
            'window': {'kind': 'document', 'width': 920, 'height': 620},
            'menus': [],
            'grants': {'reminders': True},
            'state': {
                'category': 'Dinner',
                'categories': ['Breakfast', 'Lunch', 'Dinner'],
                'due_date': '2026-12-31',
                'remind': True,
                'ingredients': [
                    {'key': 'eggs', 'title': 'Eggs', 'detail': '6 left'},
                    {'key': 'milk', 'title': 'Milk', 'detail': '1 carton'},
                ],
                'in_fridge': ['eggs'],
                'tags': ['Quick', 'Co-op', 'Family'],
                'active_tags': ['Quick'],
                'voice_path': '',
            },
            'root': {
                'id': 'root_stack',
                'type': 'stack',
                'axis': 'vertical',
                'gap': 12,
                'children': [
                    {
                        'id': 'entry_form',
                        'type': 'form',
                        'title': 'Log Entry',
                        'submit_label': 'Save',
                        'action': 'save_entry',
                        'fields': [
                            {'key': 'category', 'label': 'Category', 'kind': 'choice', 'options': '$categories', 'change_action': 'cat_changed'},
                            {'key': 'due_date', 'label': 'Due Date', 'kind': 'date', 'required': True, 'remedy': 'Pick a date.'},
                            {'key': 'remind', 'label': 'Remind me', 'kind': 'switch'},
                        ],
                        'pairs': [['category', 'due_date']],
                    },
                    {
                        'id': 'fridge_list',
                        'type': 'list',
                        'label': 'In My Fridge',
                        'items': '$ingredients',
                        'checked': '$in_fridge',
                        'change_action': 'toggle_item',
                        'style': 'rows',
                    },
                    {
                        'id': 'tag_chips',
                        'type': 'list',
                        'label': 'Tags',
                        'items': '$tags',
                        'checked': '$active_tags',
                        'change_action': 'toggle_tag',
                        'style': 'chips',
                    },
                    {
                        'id': 'voice_player',
                        'type': 'audio',
                        'label': 'Voice Greeting',
                        'src': '$voice_path',
                        'size': 'large',
                        'placeholder': 'No voice greeting yet',
                    },
                ],
            },
        }
        src = (
            'from lumen import App\n'
            'app = App()\n'
            '@app.action("save_entry")\n'
            'def save_entry(ctx, args):\n'
            '    ctx.schedule_reminder("r1", "Water plants", "Check fern", "2026-12-31T09:00", repeat="daily")\n'
            '    ctx.record_audio("Record Greeting", max_seconds=30)\n'
            '    ctx.print("# Summary", title="Quote", format="markdown")\n'
            '@app.action("cat_changed")\n'
            'def cat_changed(ctx, args): pass\n'
            '@app.action("toggle_item")\n'
            'def toggle_item(ctx, args): pass\n'
            '@app.action("toggle_tag")\n'
            'def toggle_tag(ctx, args): pass\n'
        )
        rep = personal_apps.validate_personal_app(manifest, src, origin='local')
        self.assertTrue(rep['ok'], rep['errors'])
        caps = personal_apps.capabilities_for_app(manifest, src)
        self.assertTrue(caps['uses_microphone'])
        self.assertTrue(caps['uses_reminders'])
        self.assertTrue(caps['uses_print'])
        self.assertTrue(caps['uses_audio'])

        bad = deepcopy(manifest)
        bad['root']['children'][0]['fields'][0]['kind'] = 'slider_bogus'
        bad['root']['children'][1]['style'] = 'grid_bogus'
        bad['root']['children'][3]['src'] = '/etc/passwd'
        bad_rep = personal_apps.validate_personal_app(bad, src, origin='local')
        self.assertFalse(bad_rep['ok'])
        paths = {e['path'] for e in bad_rep['errors']}
        self.assertTrue(any('fields[0].kind' in p for p in paths), paths)
        self.assertTrue(any('.style' in p for p in paths), paths)
        self.assertTrue(any('.src' in p for p in paths), paths)

    def test_background_reminders_schedule_recur_prune_and_guardrails(self):
        import personal_reminders
        from datetime import datetime
        created = personal_apps.create_personal_app('PlantCare', template_id='blank', root=self.apps_dir)
        app_dir = Path(created['path'])
        store_path = self.root / 'state' / 'lumenstep' / 'personal-app-reminders.json'
        base_now = datetime(2026, 1, 31, 8, 0, 0)

        # Schedule monthly (tests month-end clamping Jan 31 -> Feb 28) + daily + one-shot.
        rec = personal_reminders.upsert_reminder(
            app_dir, 'PlantCare', 'plantcare',
            reminder_id='filter', title='Change Furnace Filter', body='16x25x1 MERV 11',
            at='2026-01-31T09:00', repeat='monthly', store_path=store_path, now=base_now,
        )
        self.assertEqual(rec['next_at'], '2026-01-31T09:00:00')
        self.assertEqual(len(personal_reminders.list_reminders(app_dir, store_path=store_path)), 1)

        # Reject <15 min spam intervals.
        with self.assertRaises(ValueError):
            personal_reminders.upsert_reminder(
                app_dir, 'PlantCare', 'plantcare',
                reminder_id='spam', title='Too fast', body='',
                at='2026-01-31T09:00', repeat={'every_minutes': 5}, store_path=store_path, now=base_now,
            )

        # Enforce 32-per-app cap.
        for i in range(31):
            personal_reminders.upsert_reminder(
                app_dir, 'PlantCare', 'plantcare',
                reminder_id=f'item-{i}', title=f'Task {i}', body='',
                at='2026-02-05', repeat=None, store_path=store_path, now=base_now,
            )
        with self.assertRaises(ValueError):
            personal_reminders.upsert_reminder(
                app_dir, 'PlantCare', 'plantcare',
                reminder_id='overflow', title='Overflow', body='',
                at='2026-02-05', repeat=None, store_path=store_path, now=base_now,
            )
        self.assertEqual(personal_reminders.cancel_reminder(app_dir, 'item-0', store_path=store_path), 1)

        # Fire due reminder at 09:05 -> advances monthly to Feb 28 09:00!
        due, next_epoch = personal_reminders.collect_due_and_advance(
            store_path=store_path, now=datetime(2026, 1, 31, 9, 5, 0),
        )
        self.assertEqual([d['id'] for d in due], ['filter'])
        self.assertIsNotNone(next_epoch)
        remaining = {r['id']: r for r in personal_reminders.list_reminders(app_dir, store_path=store_path)}
        self.assertEqual(remaining['filter']['next_at'], '2026-02-28T09:00:00')

        # Missed > 24h ago does not flood; advances strictly past now.
        due_late, _ = personal_reminders.collect_due_and_advance(
            store_path=store_path, now=datetime(2026, 3, 5, 10, 0, 0),
        )
        self.assertEqual(due_late, [])
        remaining2 = {r['id']: r for r in personal_reminders.list_reminders(app_dir, store_path=store_path)}
        self.assertEqual(remaining2['filter']['next_at'], '2026-03-28T09:00:00')

        # Drag-to-Trash uninstall auto-prunes all reminders for deleted app.
        shutil.rmtree(app_dir)
        due_deleted, next_deleted = personal_reminders.collect_due_and_advance(
            store_path=store_path, now=datetime(2026, 3, 28, 9, 5, 0),
        )
        self.assertEqual(due_deleted, [])
        self.assertIsNone(next_deleted)
        self.assertEqual(personal_reminders.list_reminders(app_dir, store_path=store_path), [])

    def test_imported_lumenapp_reminders_default_off_and_privacy_resolver(self):
        import privacy
        created = personal_apps.create_personal_app('WaterAlert', template_id='blank', root=self.apps_dir)
        app_dir = Path(created['path'])
        (app_dir / 'app.py').write_text(
            'from lumen import App\napp = App()\n'
            '@app.init\ndef init(ctx):\n    ctx.schedule_reminder("w1", "Water", "Fern", "2026-06-01T09:00")\n',
            encoding='utf-8',
        )
        bundle = self.root / 'WaterAlert.lumenapp'
        personal_apps.export_lumenapp(app_dir, bundle)
        info = personal_apps.inspect_lumenapp(bundle)
        self.assertTrue(info['capabilities']['uses_reminders'])
        installed = personal_apps.install_lumenapp(bundle, target_root=self.root / 'FriendApps')
        self.assertFalse(installed['allow_reminders'])
        grants = personal_apps.get_app_grants(installed['path'])
        self.assertFalse(grants['allow_reminders'])
        self.assertTrue(personal_apps.get_app_grants(app_dir)['allow_reminders'])

        # Privacy resolver attributes userapp.<slug> mic streams with synthesized icon.
        run_dir = Path(os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR') or self.root)
        icon_dir = run_dir / 'lumen-userapp-icons'
        icon_dir.mkdir(parents=True, exist_ok=True)
        svg = icon_dir / 'userapp.grandma-capsule.svg'
        svg.write_text(personal_apps.render_app_icon_svg('mic', 'Grandma Capsule'), encoding='utf-8')
        old_run = os.environ.get('LUMEN_RUN')
        os.environ['LUMEN_RUN'] = str(run_dir)
        try:
            aid, aname, aicon = privacy.DesktopAppResolver([]).resolve(
                app_id='userapp.grandma-capsule', app_name='Grandma Capsule', binary='parec',
            )
            self.assertEqual(aid, 'userapp.grandma-capsule')
            self.assertEqual(aname, 'Grandma Capsule')
            self.assertEqual(aicon, str(svg))
        finally:
            if old_run is None:
                os.environ.pop('LUMEN_RUN', None)
            else:
                os.environ['LUMEN_RUN'] = old_run

    def test_sdk_print_audio_and_reminders_over_socketpair(self):
        import struct
        import wave
        created = personal_apps.create_personal_app('CapTest', template_id='blank', root=self.apps_dir)
        app_dir = Path(created['path'])
        (app_dir / 'app.py').write_text(
            'from lumen import App\n'
            'app = App()\n'
            '@app.action("run_all")\n'
            'def run_all(ctx, args):\n'
            '    rec = ctx.record_audio("Say Hi", max_seconds=15)\n'
            '    played = ctx.play_audio(rec["rel_path"]) if rec else False\n'
            '    stopped = ctx.stop_audio()\n'
            '    pr = ctx.print("# Quote\\nTotal: $120", title="Quote", format="markdown", pdf_only=True)\n'
            '    rem = ctx.schedule_reminder("oil", "Oil Change", "5000 mi", "2026-09-01T09:00", repeat="monthly")\n'
            '    listed = ctx.list_reminders()\n'
            '    removed = ctx.cancel_reminder("oil")\n'
            '    ctx.state.update(rec=rec, played=played, stopped=stopped, pr=pr, rem=rem, listed=listed, removed=removed)\n',
            encoding='utf-8',
        )
        # Seed a real tiny WAV inside data/audio/ so _safe_storage_file checks pass.
        wav_rel = 'audio/hi.wav'
        wav_abs = app_dir / 'data' / wav_rel
        wav_abs.parent.mkdir(parents=True, exist_ok=True)
        with wave.open(str(wav_abs), 'wb') as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(16000)
            wf.writeframes(struct.pack('<1600h', *([0] * 1600)))

        s_host, s_child = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
        old_fb = os.environ.get('LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK')
        os.environ['LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK'] = '1'
        proc = None
        try:
            proc = lumen_app_worker.spawn_worker_process(app_dir, s_child.fileno(), origin='local', allow_network=True)
            s_child.close()
            s_host.settimeout(10.0)
            buf = bytearray()

            def _recv():
                while b'\n' not in buf:
                    chunk = s_host.recv(65536)
                    if not chunk:
                        raise RuntimeError('Worker exited')
                    buf.extend(chunk)
                idx = buf.index(b'\n')
                line = bytes(buf[:idx])
                del buf[:idx + 1]
                return json.loads(line.decode('utf-8'))

            def _send(obj):
                s_host.sendall((json.dumps(obj) + '\n').encode('utf-8'))

            _send({'op': 'init', 'req': 1, 'rev': 1, 'state': {}})
            assert _recv()['op'] == 'commit'
            _send({'op': 'event', 'req': 2, 'rev': 1, 'action': 'run_all', 'args': {}, 'state_patch': {}})
            while True:
                msg = _recv()
                if msg['op'] == 'panel' and msg['kind'] == 'record_audio':
                    _send({'op': 'panel_reply', 'cancelled': False, 'rel_path': wav_rel, 'name': 'hi.wav', 'duration': 0.1, 'size': wav_abs.stat().st_size})
                elif msg['op'] == 'service' and msg['service'] in ('play_audio', 'stop_audio'):
                    _send({'op': 'service_reply', 'ok': True})
                elif msg['op'] == 'panel' and msg['kind'] == 'print':
                    self.assertTrue(msg['pdf_only'])
                    _send({'op': 'panel_reply', 'ok': True, 'outcome': 'saved_pdf', 'destination': 'Save as PDF', 'pages': 1})
                elif msg['op'] == 'service' and msg['service'] == 'schedule_reminder':
                    _send({'op': 'service_reply', 'ok': True, 'reminder': {'id': msg['id'], 'next_at': '2026-09-01T09:00:00', 'repeat': 'monthly'}})
                elif msg['op'] == 'service' and msg['service'] == 'list_reminders':
                    _send({'op': 'service_reply', 'ok': True, 'reminders': [{'id': 'oil'}]})
                elif msg['op'] == 'service' and msg['service'] == 'cancel_reminder':
                    _send({'op': 'service_reply', 'ok': True, 'removed': 1})
                elif msg['op'] == 'commit':
                    st = msg['state']
                    self.assertEqual(st['rec']['rel_path'], wav_rel)
                    self.assertTrue(st['played'] and st['stopped'])
                    self.assertEqual(st['pr']['outcome'], 'saved_pdf')
                    self.assertEqual(st['rem']['id'], 'oil')
                    self.assertEqual(st['removed'], 1)
                    break
                else:
                    self.fail(f'Unexpected worker message: {msg}')
            _send({'op': 'shutdown'})
        finally:
            s_host.close()
            if proc is not None:
                proc.wait(timeout=5)
            if old_fb is None:
                os.environ.pop('LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK', None)
            else:
                os.environ['LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK'] = old_fb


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
            # Capture Dark Mode Share on Wi-Fi QR sheet on FillUp.
            env_lan_dark = dict(env, LUMEN_LAN_BIND_HOST='127.0.0.1', LUMEN_USERAPP_DUMP_STATE='/tmp/dump-fillup-lan-dark.json')
            p_ld = subprocess.Popen(
                [host_bin, fillup['path'], *gs_args],
                env=env_lan_dark,
                stdout=subprocess.DEVNULL,
                stderr=open('/out/fillup-lan-dark.log', 'w'),
            )
            procs.append(p_ld)
            p.terminate()
            p.wait(timeout=3)
            assert _wait_for_toplevel(fillup['app_id'], timeout=12.0), 'FillUp dark LAN instance did not appear'
            time.sleep(0.4)
            assert _ipc('lumen-userapp-fillup.sock', {'op': 'test_lan_start', 'mode': 'interactive', 'show_sheet': True}).get('ok')
            time.sleep(0.6)
            subprocess.run(['wlrctl', 'toplevel', 'focus', f'app_id:{fillup["app_id"]}'], check=False)
            time.sleep(0.3)
            subprocess.run(['grim', str(shots_dir / 'lan-share-sheet-dark.png')], check=True)
            assert _ipc('lumen-userapp-fillup.sock', {'op': 'test_lan_stop'}).get('ok')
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

        # 5b. Verify hidden-tab ctx.focus() auto-switches tabs AND fake ~/.local/share/mise/shims/python3
        # ahead of /usr/bin does not crash the worker.
        garage_dir = apps_dir / 'GarageSmoke'
        (garage_dir / 'data').mkdir(parents=True, exist_ok=True)
        garage_manifest = {
            'app': 1, 'name': 'GarageSmoke', 'icon': 'gauge',
            'window': {'kind': 'document', 'width': 980, 'height': 640},
            'menus': [],
            'state': {
                'active_tab': 'tab_upcoming',
                'selected_vehicle': '1',
                'active_vin': 'J0F83EH0123456789',
                'veh_name': '',
                'status': 'Ready',
                'vehicles': [
                    {'key': '1', 'title': '1980 Jeep CJ7', 'detail': '38,450 mi'},
                    {'key': '2', 'title': '2014 Chevy Tahoe SSV', 'detail': '142,300 mi'},
                ],
            },
            'root': {
                'id': 'root', 'type': 'split',
                'sidebar': {
                    'id': 'sb', 'type': 'group', 'title': 'My Garage',
                    'children': [
                        {'id': 'veh_list', 'type': 'list', 'label': 'Vehicles in Garage', 'items': '$vehicles', 'selected': '$selected_vehicle', 'select_action': 'select_vehicle', 'activate_action': 'select_vehicle'},
                        {'id': 'add_veh_btn', 'type': 'button', 'label': '+ Add Vehicle', 'role': 'primary', 'action': 'start_add'},
                    ],
                },
                'detail': {
                    'id': 'main_tabs', 'type': 'tabs', 'selected': '$active_tab',
                    'pages': [
                        {'id': 'tab_upcoming', 'title': 'Upcoming', 'view': {'id': 'u_sc', 'type': 'scroll', 'child': {'id': 'u_grp', 'type': 'group', 'title': 'Upcoming Maintenance', 'children': [
                            {'id': 'vin_stat', 'type': 'stat', 'label': 'VIN', 'value': '$active_vin'},
                            {'id': 'u_tbl', 'type': 'table', 'label': 'Schedule', 'columns': [
                                {'key': 'status', 'label': 'Status'},
                                {'key': 'vehicle', 'label': 'Vehicle'},
                                {'key': 'item', 'label': 'Maintenance Item'},
                                {'key': 'sched', 'label': 'Schedule'},
                                {'key': 'next_mi', 'label': 'Next by Mileage'},
                                {'key': 'next_dt', 'label': 'Next by Date'},
                            ], 'rows': []},
                        ]}}},
                        {'id': 'tab_log', 'title': 'Log Service', 'view': {'id': 'l_lbl', 'type': 'text', 'value': 'Log Service'}},
                        {'id': 'tab_sched', 'title': 'Schedules', 'view': {'id': 's_lbl', 'type': 'text', 'value': 'Schedules'}},
                        {'id': 'tab_hist', 'title': 'History', 'view': {'id': 'h_lbl', 'type': 'text', 'value': 'History'}},
                        {'id': 'tab_veh', 'title': 'Vehicle Info', 'view': {'id': 'v_sc', 'type': 'scroll', 'child': {'id': 'v_form', 'type': 'form', 'title': 'Vehicle Details', 'action': 'save_vehicle', 'fields': [
                            {'key': 'veh_name', 'label': 'Year / Make / Model', 'remedy': 'Enter vehicle name.'},
                            {'key': 'veh_vin', 'label': 'VIN', 'remedy': 'Enter VIN.'},
                            {'key': 'veh_miles', 'label': 'Odometer', 'remedy': 'Enter odometer.'},
                        ]}}},
                    ],
                },
            },
        }
        garage_py = (
            'from lumen import App\n'
            'app = App()\n'
            'VINS = {"1": "J0F83EH0123456789", "2": "1GNLC2E09ER123456"}\n'
            '@app.action("select_vehicle")\n'
            'def select_vehicle(ctx, args):\n'
            '    vid = str(args.get("key") or args.get("id") or "1")\n'
            '    ctx.state["selected_vehicle"] = vid\n'
            '    ctx.state["active_vin"] = VINS.get(vid, "")\n'
            '    ctx.state["status"] = f"Selected {vid}"\n'
            '@app.action("start_add")\n'
            'def start_add(ctx, args):\n'
            '    ctx.focus("veh_name")\n'
            '    ctx.state["status"] = "Ready to add"\n'
            '@app.action("save_vehicle")\n'
            'def save_vehicle(ctx, args):\n'
            '    name = (args.get("veh_name") or "").strip() or "1980 Jeep CJ7"\n'
            '    ctx.state["vehicles"] = [{"key": "1", "title": name, "detail": args.get("veh_vin") or ""}]\n'
            '    ctx.state["status"] = f"Saved {name}"\n'
        )
        (garage_dir / 'app.json').write_text(json.dumps(garage_manifest, indent=2), encoding='utf-8')
        (garage_dir / 'app.py').write_text(garage_py, encoding='utf-8')
        personal_apps.mark_local_app(garage_dir)
        fake_shim = Path(os.environ['HOME']) / '.local' / 'share' / 'mise' / 'shims'
        fake_shim.mkdir(parents=True, exist_ok=True)
        bad_py = fake_shim / 'python3'
        bad_py.write_text('#!/bin/sh\necho BROKEN_SHIM >&2\nexit 1\n', encoding='utf-8')
        os.chmod(bad_py, 0o755)
        garage_dump = Path('/tmp/dump-garagesmoke.json')
        env_garage = dict(env, PATH=f'{fake_shim}:{env.get("PATH", "/usr/bin:/bin")}', LUMEN_USERAPP_DUMP_STATE=str(garage_dump))
        gp = subprocess.Popen(
            [host_bin, str(garage_dir), *gs_args],
            env=env_garage,
            stdout=subprocess.DEVNULL,
            stderr=open('/out/garagesmoke.log', 'w'),
        )
        procs.append(gp)
        assert _wait_for_toplevel('userapp-garagesmoke', timeout=12.0), 'GarageSmoke did not appear'
        time.sleep(0.5)
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:userapp-garagesmoke'], check=False)
        time.sleep(0.4)
        subprocess.run(['grim', str(shots_dir / 'garagesmoke-upcoming.png')], check=True)
        # Click the 2nd vehicle row ("2014 Chevy Tahoe SSV") with a real Wayland virtual pointer.
        ptr_ready = runtime_dir / 'pointer-ready'
        if ptr_ready.exists():
            ptr_ready.unlink()
        pointer = subprocess.Popen([sys.executable, '/desktop/pointer.py'], text=True, stdin=subprocess.PIPE)
        try:
            for _ in range(40):
                if ptr_ready.exists():
                    break
                time.sleep(0.05)
            # 980x688 centered on 1440x900 -> row 1 center (405, 318) scaled to pointer.py's 1600x1000 space.
            pointer.stdin.write('450 353\n')
            pointer.stdin.flush()
            time.sleep(0.15)
            pointer.stdin.write('down\nup\n')
            pointer.stdin.flush()
            time.sleep(0.5)
        finally:
            pointer.terminate()
            pointer.wait(timeout=3)
        g_click = json.loads(garage_dump.read_text(encoding='utf-8'))
        print(f'GARAGE_AFTER_CLICK={g_click}')
        assert g_click.get('state', {}).get('selected_vehicle') == '2', f'Pointer click did not switch vehicle: {g_click}'
        assert g_click.get('state', {}).get('active_vin') == '1GNLC2E09ER123456', f'VIN stat did not update: {g_click}'
        # Verify hot-reload clears error state and stays < 100 ms.
        gr = _ipc('lumen-userapp-garagesmoke.sock', {'op': 'reload'})
        assert gr.get('ok') and float(gr.get('reload_ms', 999)) < 100.0, f'Garage reload failed/slow: {gr}'
        time.sleep(0.3)
        subprocess.run(['grim', str(shots_dir / 'garagesmoke-clicked-and-reloaded.png')], check=True)
        act_res = _ipc('lumen-userapp-garagesmoke.sock', {'op': 'test_action', 'action': 'start_add'})
        assert act_res.get('ok'), act_res
        time.sleep(0.5)
        g_dump = json.loads(garage_dump.read_text(encoding='utf-8'))
        print(f'GARAGE_AFTER_ADD={g_dump}')
        assert int(g_dump.get('active_tabs', {}).get('main_tabs', -1)) == 4, f'Did not switch to Vehicle Info tab: {g_dump}'
        assert g_dump.get('state', {}).get('active_tab') == 'tab_veh', f'Did not sync $active_tab state: {g_dump}'
        assert g_dump.get('focus', {}).get('id') == 'v_form::veh_name', f'Did not focus v_form::veh_name: {g_dump}'
        subprocess.run(['grim', str(shots_dir / 'garagesmoke-vehicle-info.png')], check=True)
        save_res = _ipc('lumen-userapp-garagesmoke.sock', {'op': 'test_action', 'action': 'save_vehicle', 'args': {'veh_name': '1980 Jeep CJ7', 'veh_vin': 'J0M83AC123456'}})
        assert save_res.get('ok'), save_res
        time.sleep(0.4)
        g_dump2 = json.loads(garage_dump.read_text(encoding='utf-8'))
        assert g_dump2.get('state', {}).get('status') == 'Saved 1980 Jeep CJ7', g_dump2
        # The same split becomes a stack when narrow. Navigation must neither
        # replay start_add nor replace the selected tab with the first one.
        subprocess.run(['wtype', '-k', 'F10', '-s', '400'], check=True)
        def garage_move(key, detail):
            subprocess.run(['wtype', '-M', 'alt', '-k', key, '-m', 'alt', '-s', '250'], check=True)
            snapshot = json.loads(garage_dump.read_text(encoding='utf-8'))
            assert snapshot['split_details']['root'] is detail, snapshot
            assert snapshot['active_tabs']['main_tabs'] == 4, snapshot
            assert snapshot['state']['status'] == 'Saved 1980 Jeep CJ7', snapshot

        garage_move('Left', True)  # Still editing the vehicle name.
        assert _ipc('lumen-userapp-garagesmoke.sock', {'op': 'test_focus', 'id': 'root'})['ok']
        garage_move('Left', False)
        subprocess.run(['grim', str(shots_dir / 'garage-list.png')], check=True)
        garage_move('Right', True)
        subprocess.run(['grim', str(shots_dir / 'garage-restored.png')], check=True)
        garage_move('Left', False)
        assert _ipc('lumen-userapp-garagesmoke.sock', {'op': 'test_action', 'set_state': {'vehicles': []}})['ok']
        garage_move('Right', False)
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:userapp-garagesmoke'], check=False)

        # 5c. Live Local-LAN Companion Web View E2E inside real LumenAppHost (Light Mode):
        # QR sheet capture, real HTTP/SSE phone join, interactive action -> SQLite + SSE sync,
        # mobile ctx.confirm(), host-only open_file blocking, and auto-shutdown.
        import http.client as _hc
        import re as _re
        from urllib.parse import urlparse as _up
        care_dir = apps_dir / 'HouseholdCare'
        (care_dir / 'data').mkdir(parents=True, exist_ok=True)
        care_manifest = {
            'app': 1, 'name': 'HouseholdCare', 'icon': 'check',
            'window': {'kind': 'utility', 'width': 780, 'height': 560},
            'companion': {'default_mode': 'interactive'},
            'state': {'count': '0', 'last_entry': 'Waiting for first check-in', 'entries': [], 'host_secret': 'Admin PIN 9999'},
            'root': {
                'id': 'care_root', 'type': 'stack', 'axis': 'vertical', 'gap': 12,
                'children': [
                    {'id': 'care_stats', 'type': 'stack', 'axis': 'horizontal', 'gap': 12, 'children': [
                        {'id': 'st_cnt', 'type': 'stat', 'label': 'Check-Ins Today', 'value': '$count', 'tone': 'success'},
                        {'id': 'st_last', 'type': 'stat', 'label': 'Latest Update', 'value': '$last_entry'},
                    ]},
                    {'id': 'care_bar', 'type': 'stack', 'axis': 'horizontal', 'gap': 10, 'children': [
                        {'id': 'fed_btn', 'type': 'button', 'label': 'Fed Luna', 'role': 'primary', 'size': 'large', 'action': 'log_fed'},
                        {'id': 'clear_btn', 'type': 'button', 'label': 'Clear Day…', 'role': 'outlined', 'destructive': True, 'action': 'clear_day'},
                        {'id': 'import_btn', 'type': 'button', 'label': 'Import File…', 'role': 'outlined', 'action': 'host_open'},
                    ]},
                    {'id': 'care_list', 'type': 'list', 'label': 'Care Log', 'items': '$entries'},
                    {'id': 'host_admin', 'type': 'group', 'title': 'Host Only', 'host_only': True, 'children': [
                        {'id': 'sec_lbl', 'type': 'text', 'text': '$host_secret'},
                    ]},
                ],
            },
        }
        care_py = (
            'from lumen import App\n'
            'app = App()\n'
            '@app.init\n'
            'def init(ctx):\n'
            '    ctx.db.exec("CREATE TABLE IF NOT EXISTS logs (id INTEGER PRIMARY KEY AUTOINCREMENT, who TEXT, task TEXT)")\n'
            '    _refresh(ctx)\n'
            'def _refresh(ctx):\n'
            '    rows = ctx.db.query("SELECT id, who, task FROM logs ORDER BY id DESC")\n'
            '    ctx.state["count"] = str(len(rows))\n'
            '    ctx.state["entries"] = [{"key": str(r["id"]), "title": r["task"], "detail": "By " + r["who"]} for r in rows]\n'
            '    ctx.state["last_entry"] = (rows[0]["task"] + " (" + rows[0]["who"] + ")") if rows else "Waiting for first check-in"\n'
            '@app.action("log_fed")\n'
            'def log_fed(ctx, args):\n'
            '    who = (args.get("_client") or {}).get("name", "Desktop")\n'
            '    ctx.db.exec("INSERT INTO logs (who, task) VALUES (?, ?)", (who, "Fed Luna"))\n'
            '    _refresh(ctx)\n'
            '    ctx.toast("Logged by " + who)\n'
            '@app.action("clear_day")\n'
            'def clear_day(ctx, args):\n'
            '    if ctx.confirm("Clear today\\x27s log?", "All check-ins will be removed.", "Clear", destructive=True):\n'
            '        ctx.db.exec("DELETE FROM logs")\n'
            '        _refresh(ctx)\n'
            '        ctx.toast("Cleared")\n'
            '@app.action("host_open")\n'
            'def host_open(ctx, args):\n'
            '    f = ctx.open_file(types=["txt"])\n'
            '    ctx.state["last_entry"] = "OPENED" if f else "BLOCKED_ON_PHONE"\n'
        )
        (care_dir / 'app.json').write_text(json.dumps(care_manifest, indent=2), encoding='utf-8')
        (care_dir / 'app.py').write_text(care_py, encoding='utf-8')
        personal_apps.mark_local_app(care_dir)
        care_dump = Path('/tmp/dump-householdcare.json')
        env_care = dict(env, LUMEN_LAN_BIND_HOST='127.0.0.1', LUMEN_USERAPP_DUMP_STATE=str(care_dump))
        cp = subprocess.Popen(
            [host_bin, str(care_dir), *gs_args],
            env=env_care,
            stdout=subprocess.DEVNULL,
            stderr=open('/out/householdcare.log', 'w'),
        )
        procs.append(cp)
        assert _wait_for_toplevel('userapp-householdcare', timeout=12.0), 'HouseholdCare did not appear'
        time.sleep(0.5)
        assert _ipc('lumen-userapp-householdcare.sock', {'op': 'test_lan_start', 'mode': 'interactive', 'show_sheet': True}).get('ok')
        lan_meta = {}
        for _ in range(30):
            if care_dump.exists():
                d = json.loads(care_dump.read_text(encoding='utf-8'))
                if d.get('lan', {}).get('active'):
                    lan_meta = d['lan']
                    break
            time.sleep(0.1)
        assert lan_meta.get('active') and lan_meta.get('join_url'), f'LAN did not start: {lan_meta}'
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:userapp-householdcare'], check=False)
        time.sleep(0.4)
        subprocess.run(['grim', str(shots_dir / 'lan-share-sheet-light.png')], check=True)

        # Simulated phone joins via QR link, opens SSE, sets name, taps Fed Luna, tests open_file block & mobile confirm
        parsed_join = _up(lan_meta['join_url'])
        port = parsed_join.port
        host_hdr = f'127.0.0.1:{port}'
        c1 = _hc.HTTPConnection('127.0.0.1', port, timeout=4)
        c1.request('GET', parsed_join.path + '?' + parsed_join.query)
        r1 = c1.getresponse()
        r1.read()
        assert r1.status == 302
        phone_cookie = r1.getheader('Set-Cookie', '').split(';', 1)[0]
        c1.request('GET', '/', headers={'Cookie': phone_cookie})
        r2 = c1.getresponse()
        html_body = r2.read()
        m_csrf = _re.search(rb'const CSRF = "([^"]+)"', html_body)
        assert m_csrf, 'No CSRF in mobile page'
        phone_csrf = m_csrf.group(1).decode('ascii')
        c1.close()

        # Open SSE stream on background thread to capture live updates & mobile confirm
        sse_conn = _hc.HTTPConnection('127.0.0.1', port, timeout=8)
        sse_conn.request('GET', '/api/events', headers={'Cookie': phone_cookie})
        sse_resp = sse_conn.getresponse()
        assert sse_resp.status == 200
        phone_events: list[tuple[str, dict]] = []

        def _phone_sse_loop():
            ev_t = ''
            while True:
                ln = sse_resp.fp.readline()
                if not ln:
                    break
                s = ln.decode('utf-8', errors='replace').strip()
                if s.startswith('event:'):
                    ev_t = s[6:].strip()
                elif s.startswith('data:'):
                    data = json.loads(s[5:].strip())
                    phone_events.append((ev_t, data))
                    if ev_t == 'confirm':
                        # Phone taps Confirm!
                        cc = _hc.HTTPConnection('127.0.0.1', port, timeout=4)
                        cc.request(
                            'POST', '/api/confirm_reply',
                            body=json.dumps({'call_id': data['call_id'], 'confirmed': True}).encode('utf-8'),
                            headers={'Content-Type': 'application/json', 'Cookie': phone_cookie,
                                     'X-Lumen-CSRF': phone_csrf, 'Origin': f'http://{host_hdr}'},
                        )
                        cc.getresponse().read()
                        cc.close()
                    elif ev_t == 'ended':
                        break

        t_phone = threading.Thread(target=_phone_sse_loop, daemon=True)
        t_phone.start()
        time.sleep(0.3)

        def _phone_post(path, payload):
            cc = _hc.HTTPConnection('127.0.0.1', port, timeout=4)
            cc.request(
                'POST', path,
                body=json.dumps(payload).encode('utf-8'),
                headers={'Content-Type': 'application/json', 'Cookie': phone_cookie,
                         'X-Lumen-CSRF': phone_csrf, 'Origin': f'http://{host_hdr}'},
            )
            resp = cc.getresponse()
            body = resp.read()
            cc.close()
            return resp.status, body

        assert _phone_post('/api/client_name', {'name': 'Mom'})[0] == 200
        assert _phone_post('/api/action', {'action': 'log_fed', 'args': {'source_id': 'fed_btn'}})[0] == 200
        time.sleep(0.5)
        care_after_fed = json.loads(care_dump.read_text(encoding='utf-8'))
        assert care_after_fed['state']['count'] == '1', care_after_fed
        assert 'Mom' in care_after_fed['state']['last_entry'], care_after_fed
        assert care_after_fed['lan']['device_count'] >= 1, care_after_fed

        # Dismiss QR sheet via Escape to capture the live Shared on Wi-Fi top bar + updated desktop state!
        subprocess.run(['wtype', '-k', 'Escape', '-s', '300'], check=True)
        time.sleep(0.3)
        subprocess.run(['grim', str(shots_dir / 'lan-sharing-bar-light.png')], check=True)

        # Phone triggers host-only open_file -> must be blocked cleanly without popping host modal!
        assert _phone_post('/api/action', {'action': 'host_open', 'args': {'source_id': 'import_btn'}})[0] == 200
        time.sleep(0.5)
        care_after_open = json.loads(care_dump.read_text(encoding='utf-8'))
        assert care_after_open['state']['last_entry'] == 'BLOCKED_ON_PHONE', care_after_open

        # Phone triggers ctx.confirm() -> phone SSE loop confirms -> log clears to 0!
        assert _phone_post('/api/action', {'action': 'clear_day', 'args': {'source_id': 'clear_btn'}})[0] == 200
        time.sleep(0.6)
        care_after_clear = json.loads(care_dump.read_text(encoding='utf-8'))
        assert care_after_clear['state']['count'] == '0', care_after_clear
        assert any(ev[0] == 'confirm' for ev in phone_events), phone_events
        assert any(ev[0] == 'toast' and 'host computer only' in ev[1].get('message', '') for ev in phone_events), phone_events

        # Stop LAN sharing -> SSE receives ended and port closes
        assert _ipc('lumen-userapp-householdcare.sock', {'op': 'test_lan_stop'}).get('ok')
        t_phone.join(timeout=3.0)
        sse_conn.close()
        assert any(ev[0] == 'ended' for ev in phone_events), phone_events
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:userapp-householdcare'], check=False)

        # 5d. Verify expressive native primitives live under Wayland:
        #   - Botanical houseplant card_grid with custom botanical tinted mood
        #   - Dark pink/purple date-night spinner wheel (canvas wedge + smooth rotation + confetti)
        #   - Styled 1-page printable doctor report (WeasyPrint + Poppler + ctx.print_html)
        plant_dir = apps_dir / 'PlantDeck'
        (plant_dir / 'data').mkdir(parents=True, exist_ok=True)
        plant_manifest = {
            'app': 1, 'name': 'PlantDeck', 'icon': 'sparkles',
            'window': {'kind': 'document', 'width': 880, 'height': 600, 'appearance': 'light', 'accent': 'botanical', 'tinted': True},
            'menus': [],
            'state': {
                'selected': 'p1',
                'cards': [
                    {'key': 'p1', 'title': 'Monstera Deliciosa', 'subtitle': 'Water in 2 days · Living Room', 'emoji': '🪴', 'badge': 'Healthy', 'color': '#2F9E44',
                     'back_title': 'Monstera Care', 'back_body': 'Bright indirect light. Let top 2 inches dry before watering.'},
                    {'key': 'p2', 'title': 'String of Pearls', 'subtitle': 'Due Today · Sunny Sill', 'emoji': '🌿', 'badge': 'Water Today', 'tone': 'warning',
                     'back_title': 'Pearls Care', 'back_body': 'Bottom-water sparingly; loves bright southern exposure.'},
                    {'key': 'p3', 'title': 'Peace Lily', 'subtitle': 'Water in 4 days · Bedroom', 'emoji': '🕊️', 'badge': 'Thriving', 'color': '#12B886',
                     'back_title': 'Lily Care', 'back_body': 'Low-to-medium light. Mist leaves gently once a week.'},
                    {'key': 'p4', 'title': 'Fiddle Leaf Fig', 'subtitle': 'Water in 5 days · Studio', 'emoji': '🌱', 'badge': 'Happy', 'color': '#2B8A3E',
                     'back_title': 'Fig Care', 'back_body': 'Keep away from drafts; rotate pot monthly for even growth.'},
                ],
            },
            'root': {
                'id': 'p_root', 'type': 'stack', 'axis': 'vertical', 'gap': 12,
                'children': [
                    {'id': 'p_hdr', 'type': 'text', 'text': 'My Houseplant Collection', 'role': 'title'},
                    {'id': 'p_grid', 'type': 'card_grid', 'label': 'Tap any plant to flip care notes', 'layout': 'grid', 'columns': 2,
                     'items': '$cards', 'selected': '$selected', 'click_action': 'select_plant'},
                ],
            },
        }
        plant_py = (
            'from lumen import App\napp = App()\n'
            '@app.action("select_plant")\n'
            'def select_plant(ctx, args):\n'
            '    ctx.state["selected"] = str(args.get("key") or "p1")\n'
        )
        (plant_dir / 'app.json').write_text(json.dumps(plant_manifest, indent=2), encoding='utf-8')
        (plant_dir / 'app.py').write_text(plant_py, encoding='utf-8')
        personal_apps.mark_local_app(plant_dir)
        plant_dump = Path('/tmp/dump-plantdeck.json')
        pp = subprocess.Popen(
            [host_bin, str(plant_dir), *gs_args],
            env=dict(env, LUMEN_USERAPP_DUMP_STATE=str(plant_dump)),
            stdout=subprocess.DEVNULL, stderr=open('/out/plantdeck.log', 'w'),
        )
        procs.append(pp)
        assert _wait_for_toplevel('userapp-plantdeck', timeout=12.0), 'PlantDeck did not appear'
        time.sleep(0.5)
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:userapp-plantdeck'], check=False)
        time.sleep(0.4)
        subprocess.run(['grim', str(shots_dir / 'plant-deck-botanical.png')], check=True)
        pd = json.loads(plant_dump.read_text(encoding='utf-8'))
        assert pd.get('accent') == '#2F9E44', pd
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:userapp-plantdeck'], check=False)

        date_dir = apps_dir / 'DateNight'
        (date_dir / 'data').mkdir(parents=True, exist_ok=True)
        date_manifest = {
            'app': 1, 'name': 'DateNight', 'icon': 'sparkles',
            'window': {'kind': 'document', 'width': 880, 'height': 600, 'appearance': 'dark', 'accent': '#D63384', 'tinted': True},
            'menus': [],
            'state': {
                'angle': 0,
                'pick': 'Tap Spin to pick tonight\'s adventure!',
                'wheel': [
                    {'id': 'w1', 'kind': 'wedge', 'x': 30, 'y': 20, 'w': 260, 'h': 260, 'start_angle': 0, 'sweep_angle': 90, 'fill': '#D63384', 'title': 'Sushi', 'rotation': 0},
                    {'id': 'w2', 'kind': 'wedge', 'x': 30, 'y': 20, 'w': 260, 'h': 260, 'start_angle': 90, 'sweep_angle': 90, 'fill': '#7950F2', 'title': 'Stargaze', 'rotation': 0},
                    {'id': 'w3', 'kind': 'wedge', 'x': 30, 'y': 20, 'w': 260, 'h': 260, 'start_angle': 180, 'sweep_angle': 90, 'fill': '#AE3EC9', 'title': 'Jazz Bar', 'rotation': 0},
                    {'id': 'w4', 'kind': 'wedge', 'x': 30, 'y': 20, 'w': 260, 'h': 260, 'start_angle': 270, 'sweep_angle': 90, 'fill': '#F06595', 'title': 'Gelato', 'rotation': 0},
                    {'id': 'hub', 'kind': 'circle', 'x': 124, 'y': 114, 'w': 72, 'h': 72, 'fill': '#171A21', 'stroke': '#FFFFFF', 'title': 'SPIN'},
                ],
                'cards': [
                    {'key': 'c1', 'title': 'Tonight\'s Mystery Card', 'subtitle': 'Tap to flip and reveal!', 'emoji': '✨', 'badge': 'Date Night', 'color': '#7950F2',
                     'back_title': 'Stargazing & Hot Cocoa', 'back_body': 'Pack two blankets, drive to the overlook, and pick a playlist.', 'flipped': False},
                ],
                'report_html': '<!doctype html><html><head><style>body{font-family:sans-serif;padding:18px;color:#202B43}.hdr{display:flex;justify-content:space-between;border-bottom:2px solid #2847C7;padding-bottom:8px;margin-bottom:14px}.pill{background:#126944;color:#fff;padding:4px 10px;border-radius:12px;font-size:12px}table{width:100%;border-collapse:collapse;margin-top:12px}th,td{border:1px solid #CBD2E0;padding:8px;text-align:left}th{background:#EEF2F7}</style></head><body><div class="hdr"><div><h1 style="margin:0;font-size:20px">1-Page Doctor Visit Summary</h1><div style="color:#45526A;font-size:12px">Patient: Alex Rivera · Dec 30, 2026</div></div><span class="pill">BP Normal</span></div><table><tr><th>Metric</th><th>Latest</th><th>30-Day Avg</th></tr><tr><td>Blood Pressure</td><td>118 / 76 mmHg</td><td>120 / 78 mmHg</td></tr><tr><td>Resting HR</td><td>62 bpm</td><td>64 bpm</td></tr><tr><td>Medications</td><td>Lisinopril 10mg</td><td>100% adherence</td></tr></table></body></html>',
            },
            'root': {
                'id': 'dn_tabs', 'type': 'tabs',
                'pages': [
                    {'id': 'spin_pg', 'title': 'Spinner & Reveal', 'view': {
                        'id': 'dn_row', 'type': 'stack', 'axis': 'horizontal', 'gap': 16,
                        'children': [
                            {'id': 'dn_left', 'type': 'stack', 'axis': 'vertical', 'gap': 10, 'children': [
                                {'id': 'dn_wheel', 'type': 'canvas', 'label': 'Date Night Wheel', 'width': 320, 'height': 300, 'background': 'dark', 'draggable': False, 'items': '$wheel', 'click_action': 'spin_wheel'},
                                {'id': 'spin_btn', 'type': 'button', 'label': 'Spin the Wheel', 'role': 'primary', 'size': 'large', 'action': 'spin_wheel'},
                                {'id': 'pick_txt', 'type': 'text', 'text': '$pick', 'role': 'heading'},
                            ]},
                            {'id': 'dn_deck', 'type': 'card_grid', 'label': 'Reveal Card', 'layout': 'deck', 'items': '$cards', 'click_action': 'spin_wheel'},
                        ],
                    }},
                    {'id': 'rep_pg', 'title': 'Doctor Report', 'view': {
                        'id': 'rep_stack', 'type': 'stack', 'axis': 'vertical', 'gap': 10,
                        'children': [
                            {'id': 'print_btn', 'type': 'button', 'label': 'Print / Save PDF', 'role': 'primary', 'action': 'print_rep'},
                            {'id': 'rep_html', 'type': 'html_preview', 'label': 'Doctor Report Preview', 'html': '$report_html'},
                        ],
                    }},
                ],
            },
        }
        date_py = (
            'from lumen import App\napp = App()\n'
            '@app.action("spin_wheel")\n'
            'def spin_wheel(ctx, args):\n'
            '    ang = int(ctx.state.get("angle") or 0) + 765\n'
            '    ctx.state["angle"] = ang\n'
            '    w = [dict(it) for it in ctx.state["wheel"]]\n'
            '    for it in w:\n'
            '        if it.get("kind") == "wedge":\n'
            '            it["rotation"] = ang\n'
            '    ctx.state["wheel"] = w\n'
            '    c = [dict(it) for it in ctx.state["cards"]]\n'
            '    c[0]["flipped"] = True\n'
            '    ctx.state["cards"] = c\n'
            '    ctx.state["pick"] = "Winner: Stargazing & Hot Cocoa!"\n'
            '    ctx.celebrate("confetti")\n'
            '@app.action("print_rep")\n'
            'def print_rep(ctx, args):\n'
            '    ctx.print_html(ctx.state["report_html"], title="Doctor Visit Summary")\n'
        )
        (date_dir / 'app.json').write_text(json.dumps(date_manifest, indent=2), encoding='utf-8')
        (date_dir / 'app.py').write_text(date_py, encoding='utf-8')
        personal_apps.mark_local_app(date_dir)
        date_dump = Path('/tmp/dump-datenight.json')
        dp = subprocess.Popen(
            [host_bin, str(date_dir), *gs_args],
            env=dict(env, LUMEN_USERAPP_DUMP_STATE=str(date_dump)),
            stdout=subprocess.DEVNULL, stderr=open('/out/datenight.log', 'w'),
        )
        procs.append(dp)
        assert _wait_for_toplevel('userapp-datenight', timeout=12.0), 'DateNight did not appear'
        time.sleep(0.5)
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:userapp-datenight'], check=False)
        time.sleep(0.3)
        assert _ipc('lumen-userapp-datenight.sock', {'op': 'test_action', 'action': 'spin_wheel'}).get('ok')
        time.sleep(0.45)
        subprocess.run(['grim', str(shots_dir / 'datenight-spinner-dark.png')], check=True)
        dd = json.loads(date_dump.read_text(encoding='utf-8'))
        assert dd.get('appearance') == 'dark' and dd.get('accent') == '#D63384', dd
        assert dd.get('last_celebrate') == 'confetti', dd
        # Switch to Doctor Report tab and verify styled WeasyPrint preview + print_html PDF generation.
        assert _ipc('lumen-userapp-datenight.sock', {'op': 'test_tab', 'id': 'dn_tabs', 'index': 1}).get('ok')
        time.sleep(1.4)
        subprocess.run(['grim', str(shots_dir / 'doctor-report-html.png')], check=True)
        assert _ipc('lumen-userapp-datenight.sock', {'op': 'test_action', 'action': 'print_rep'}).get('ok')
        time.sleep(0.8)
        dd2 = json.loads(date_dump.read_text(encoding='utf-8'))
        assert int(dd2.get('last_print_pages') or 0) >= 1, dd2
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:userapp-datenight'], check=False)

        # 6. Launch App Builder WITHOUT explicit -GSBackend/-GSTheme args and with DISPLAY unset
        # to prove pure-Wayland self-configuration (no X11 fallback).
        no_x_env = {k: v for k, v in env.items() if k != 'DISPLAY'}
        probe_dir = apps_dir / '_no_display_probe'
        probe_dir.mkdir(exist_ok=True)
        (probe_dir / 'app.json').write_text(json.dumps({'app': 1, 'name': 'NoDisplayProbe'}), encoding='utf-8')
        for label, cmd in (
            ('builder', [builder_bin]),
            ('host', [host_bin, str(probe_dir)]),
        ):
            bare_env = {k: v for k, v in no_x_env.items() if k not in ('WAYLAND_DISPLAY', 'LUMEN_NATIVE')}
            probe = subprocess.run(cmd, env=bare_env, capture_output=True, text=True, timeout=5, check=False)
            assert probe.returncode == 1, f'{label} without display exited {probe.returncode}: {probe.stderr}'
            assert 'No Wayland session found' in probe.stderr, f'{label} bad stderr: {probe.stderr}'
            assert 'NSWindowServerCommunicationException' not in probe.stderr, f'{label} hit X11: {probe.stderr}'

        bp = subprocess.Popen(
            [builder_bin, crm['path']],
            env=no_x_env,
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

        # 7. Exercise all 4 new capabilities live in LumenAppHost (inline form pickers,
        # multi-select rows + chips, live mic recording fixture + inline audio player,
        # native LMPrintSheet vector PDF generation, and background scheduled reminders).
        import struct
        import wave
        sample_wav = Path('/tmp/sample-greeting.wav')
        with wave.open(str(sample_wav), 'wb') as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(16000)
            wf.writeframes(struct.pack('<8000h', *([0] * 8000)))
        cap_manifest = {
            'app': 1,
            'name': 'FamilyCapsule',
            'icon': 'mic',
            'window': {'kind': 'document', 'width': 900, 'height': 620},
            'menus': [],
            'grants': {'reminders': True},
            'state': {
                'person': 'Tommy',
                'people': ['Tommy', 'Maya', 'Grandpa'],
                'event_date': '2026-12-25',
                'remind_on': True,
                'items': [
                    {'key': 'eggs', 'title': 'Eggs', 'detail': 'In fridge'},
                    {'key': 'bread', 'title': 'Sourdough', 'detail': 'Counter'},
                ],
                'checked_items': ['eggs'],
                'tags': [
                    {'key': 'family', 'title': 'Family'},
                    {'key': 'holiday', 'title': 'Holiday'},
                    {'key': 'voice', 'title': 'Voice'},
                ],
                'active_tags': ['family', 'voice'],
                'audio_path': '',
                'status': 'Ready',
            },
            'root': {
                'id': 'cap_scroll',
                'type': 'scroll',
                'child': {
                    'id': 'cap_stack',
                    'type': 'stack',
                    'axis': 'vertical',
                    'gap': 12,
                    'children': [
                        {'id': 'cap_status', 'type': 'text', 'text': '$status', 'role': 'heading'},
                        {
                            'id': 'cap_audio',
                            'type': 'audio',
                            'label': 'Voice Greeting',
                            'src': '$audio_path',
                            'size': 'large',
                            'placeholder': 'Tap Record to capture a greeting',
                        },
                        {
                            'id': 'cap_bar',
                            'type': 'toolbar',
                            'children': [
                                {'id': 'rec_btn', 'type': 'button', 'label': 'Record Voice', 'icon': 'mic', 'role': 'primary', 'action': 'do_record'},
                                {'id': 'print_btn', 'type': 'button', 'label': 'Save PDF…', 'icon': 'notes', 'role': 'tonal', 'action': 'do_print'},
                                {'id': 'rem_btn', 'type': 'button', 'label': 'Remind Tomorrow', 'icon': 'calendar', 'role': 'outlined', 'action': 'do_remind'},
                            ],
                        },
                        {
                            'id': 'cap_form',
                            'type': 'form',
                            'title': 'Memory Details',
                            'submit_label': 'Save Details',
                            'action': 'save_details',
                            'fields': [
                                {'key': 'person', 'label': 'From', 'kind': 'choice', 'options': '$people'},
                                {'key': 'event_date', 'label': 'Date', 'kind': 'date'},
                                {'key': 'remind_on', 'label': 'Anniversary reminder', 'kind': 'switch'},
                            ],
                            'pairs': [['person', 'event_date']],
                        },
                        {
                            'id': 'cap_chips',
                            'type': 'list',
                            'label': 'Tags',
                            'items': '$tags',
                            'checked': '$active_tags',
                            'change_action': 'tags_changed',
                            'style': 'chips',
                        },
                        {
                            'id': 'cap_checks',
                            'type': 'list',
                            'label': 'Checklist',
                            'items': '$items',
                            'checked': '$checked_items',
                            'change_action': 'checks_changed',
                            'style': 'rows',
                        },
                    ],
                },
            },
        }
        cap_py = (
            'from lumen import App\n'
            'app = App()\n'
            '@app.action("do_record")\n'
            'def do_record(ctx, args):\n'
            '    att = ctx.record_audio("Voice Greeting", max_seconds=30)\n'
            '    if att:\n'
            '        ctx.state["audio_path"] = att["rel_path"]\n'
            '        ctx.state["status"] = f"Recorded {att[\'duration\']:.1f}s"\n'
            '@app.action("do_print")\n'
            'def do_print(ctx, args):\n'
            '    res = ctx.print("# Family Capsule\\n\\nVoice greeting from **Tommy**.", title="Family Capsule", format="markdown", pdf_only=True)\n'
            '    ctx.state["status"] = f"Print: {res[\'outcome\']} ({res[\'pages\']}p)"\n'
            '@app.action("do_remind")\n'
            'def do_remind(ctx, args):\n'
            '    r = ctx.schedule_reminder("anniv", "Family Capsule", "Listen to Tommy\'s greeting", "2026-12-26T09:00", repeat="yearly")\n'
            '    ctx.state["status"] = f"Scheduled {r[\'id\']}"\n'
            '@app.action("save_details")\n'
            'def save_details(ctx, args):\n'
            '    ctx.state["status"] = f"Saved {args.get(\'person\')} on {args.get(\'event_date\')} remind={args.get(\'remind_on\')}"\n'
            '@app.action("tags_changed")\n'
            'def tags_changed(ctx, args): pass\n'
            '@app.action("checks_changed")\n'
            'def checks_changed(ctx, args): pass\n'
        )
        cap_app = personal_apps.create_personal_app('FamilyCapsule', manifest=cap_manifest, source_py=cap_py, root=apps_dir)
        cap_dump = Path(f'/tmp/dump-familycapsule-{appearance}.json')
        env_cap = dict(env, LUMEN_USERAPP_DUMP_STATE=str(cap_dump))
        cp = subprocess.Popen(
            [host_bin, cap_app['path'], *gs_args],
            env=env_cap,
            stdout=subprocess.DEVNULL,
            stderr=open(f'/out/familycapsule-{appearance}.log', 'w'),
        )
        procs.append(cp)
        assert _wait_for_toplevel('userapp-familycapsule', timeout=10.0), 'FamilyCapsule window did not appear'
        time.sleep(0.8)
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:userapp-familycapsule'], check=False)
        time.sleep(0.3)

        # Record via fixture -> saves WAV into data/audio/ and updates audio player.
        assert _ipc('lumen-userapp-familycapsule.sock', {'op': 'queue_panel', 'path': f'record:{sample_wav}'})['ok']
        assert _ipc('lumen-userapp-familycapsule.sock', {'op': 'test_action', 'action': 'do_record'})['ok']
        time.sleep(0.5)
        cd1 = json.loads(cap_dump.read_text(encoding='utf-8'))
        assert cd1['state']['audio_path'].startswith('audio/') and cd1['state']['status'] == 'Recorded 0.5s', cd1

        # Print via LMPrintSheet -> writes real %PDF-1.7 vector PDF.
        pdf_out = Path(f'/out/familycapsule-{appearance}.pdf')
        assert _ipc('lumen-userapp-familycapsule.sock', {'op': 'queue_panel', 'path': f'print:pdf:{pdf_out}'})['ok']
        assert _ipc('lumen-userapp-familycapsule.sock', {'op': 'test_action', 'action': 'do_print'})['ok']
        time.sleep(0.6)
        cd2 = json.loads(cap_dump.read_text(encoding='utf-8'))
        assert cd2['state']['status'].startswith('Print: saved_pdf'), cd2
        assert pdf_out.is_file() and pdf_out.read_bytes().startswith(b'%PDF-'), f'Invalid PDF at {pdf_out}'

        # Schedule background reminder -> persists into personal-app-reminders.json.
        assert _ipc('lumen-userapp-familycapsule.sock', {'op': 'test_action', 'action': 'do_remind'})['ok']
        time.sleep(0.5)
        cd3 = json.loads(cap_dump.read_text(encoding='utf-8'))
        assert cd3['state']['status'] == 'Scheduled anniv', cd3
        rem_file = Path(os.environ['HOME']) / '.local/state/lumenstep/personal-app-reminders.json'
        assert rem_file.is_file() and 'Family Capsule' in rem_file.read_text(encoding='utf-8')
        subprocess.run(['grim', str(shots_dir / f'familycapsule-{appearance}.png')], check=True)
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:userapp-familycapsule'], check=False)

        # Typing a name in a list with check boxes goes to its row and changes no check, also past a space.
        pack_app = personal_apps.create_personal_app('PackingList', root=apps_dir, source_py='from lumen import App\napp = App()\n', manifest={
            'app': 1, 'name': 'PackingList', 'icon': 'notes', 'menus': [],
            'window': {'kind': 'document', 'width': 480, 'height': 360},
            'state': {'items': [{'key': k, 'title': t} for k, t in
                                (('eggs', 'Eggs'), ('jam', 'Red Jam'), ('tea', 'Red Tea'))], 'packed': ['eggs']},
            'root': {'id': 'pack', 'type': 'list', 'label': 'Packing', 'items': '$items', 'checked': '$packed'},
        })
        pack_dump = Path(f'/tmp/dump-packinglist-{appearance}.json')
        procs.append(subprocess.Popen(
            [host_bin, pack_app['path'], *gs_args], env=dict(env, LUMEN_USERAPP_DUMP_STATE=str(pack_dump)),
            stdout=subprocess.DEVNULL, stderr=open(f'/out/packinglist-{appearance}.log', 'w')))
        assert _wait_for_toplevel('userapp-packinglist', timeout=10.0), 'PackingList window did not appear'
        time.sleep(0.8)
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:userapp-packinglist'], check=True)

        def packed():
            # Giving the list the focus it has also writes its state anew.
            assert _ipc('lumen-userapp-packinglist.sock', {'op': 'test_focus', 'id': 'pack'})['ok']
            return json.loads(pack_dump.read_text(encoding='utf-8'))['state']['packed']

        time.sleep(0.3)
        assert packed() == ['eggs']
        subprocess.run(['wtype', 'red t', '-s', '400'], check=True)
        subprocess.run(['grim', str(shots_dir / f'packinglist-{appearance}.png')], check=True)
        assert packed() == ['eggs'], f'Typing a name changed a check: {packed()}'
        # After a pause the space is a command again, for the row the name went to.
        subprocess.run(['wtype', '-s', '1500', '-k', 'space', '-s', '500'], check=True)
        assert packed() == ['eggs', 'tea'], f'Space did not check the row that was typed: {packed()}'
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:userapp-packinglist'], check=False)

        # 8. Verify all apps still show distinct app_ids in compositor.
        tl = subprocess.run(['wlrctl', 'toplevel', 'list'], capture_output=True, text=True, check=True).stdout
        print('TOPLEVELS:\n' + tl)
        for aid in ('userapp-minicrm', 'userapp-pagestudio', 'userapp-fillup', 'userapp-familycapsule', 'LumenAppBuilder'):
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
