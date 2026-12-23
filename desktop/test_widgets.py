# SPDX-License-Identifier: GPL-2.0-or-later
"""Comprehensive unit, security, sandbox, MCP and headless Wayland tests for Desktop Widgets."""
from __future__ import annotations

from datetime import datetime, timedelta
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lumen_mcp
import widgets


class WidgetArchitectureUnitTests(unittest.TestCase):
    shots_dir: Path | None = None

    def setUp(self) -> None:
        self._old_no_spawn = os.environ.get('LUMEN_WIDGETS_NO_SPAWN')
        self._old_sync = os.environ.get('LUMEN_WIDGETS_SYNC_PROVIDERS')
        self._old_offline = os.environ.get('LUMEN_WIDGETS_OFFLINE_SYNTH')
        os.environ['LUMEN_WIDGETS_NO_SPAWN'] = '1'
        os.environ['LUMEN_WIDGETS_SYNC_PROVIDERS'] = '1'
        os.environ['LUMEN_WIDGETS_OFFLINE_SYNTH'] = '1'

    def tearDown(self) -> None:
        for key, prev in (
            ('LUMEN_WIDGETS_NO_SPAWN', self._old_no_spawn),
            ('LUMEN_WIDGETS_SYNC_PROVIDERS', self._old_sync),
            ('LUMEN_WIDGETS_OFFLINE_SYNTH', self._old_offline),
        ):
            if prev is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = prev

    def test_01_all_catalog_templates_pass_12_cell_matrix_under_100ms(self) -> None:
        catalog = widgets.builtin_catalog()
        self.assertGreaterEqual(len(catalog), 10)
        for item in catalog:
            res = widgets.validate_widget_bundle(item['bundle'])
            self.assertTrue(res['valid'], f"{item['template_id']} failed: {res['errors']}")
            self.assertEqual(res['cell_count'], 12)
            self.assertLess(res['elapsed_ms'], 100.0, f"{item['template_id']} took {res['elapsed_ms']} ms")
            for cell in res['cells']:
                if cell['enforced']:
                    self.assertEqual(cell['clip_px'], 0.0)
                    self.assertEqual(cell['overlap_px'], 0.0)
            for k, ratio in res['contrast'].items():
                if k.endswith('.outline'):
                    self.assertGreaterEqual(ratio, 3.0)
                elif not k.endswith('.primaryButton'):
                    self.assertGreaterEqual(ratio, 4.5)

        if self.shots_dir is not None:
            sheet_p = self.shots_dir / 'widgets-12cell-contact-sheet.png'
            res_sheet = widgets.validate_widget_bundle(catalog[0]['bundle'], contact_sheet_path=sheet_p)
            self.assertTrue(res_sheet['valid'])
            self.assertTrue(sheet_p.is_file() and sheet_p.stat().st_size > 4000)

    def test_02_validator_rejects_overflow_clipping_and_unsafe_markup(self) -> None:
        # 6 mandatory keep:1 buttons inside a 168x168 small card MUST fail with exact path & remedy.
        overstuffed = {
            'widget': 1,
            'name': 'Too Tall',
            'sizes': ['small'],
            'sample': {},
            'empty': 'Empty',
            'view': {
                'type': 'column',
                'gap': 8,
                'children': [
                    {'type': 'button', 'label': f'Action {i}', 'action': 'state.increment', 'keep': 1}
                    for i in range(6)
                ],
            },
        }
        res = widgets.validate_widget_bundle(overstuffed)
        self.assertFalse(res['valid'])
        self.assertTrue(any('overflows small' in e['error'] for e in res['errors']), res['errors'])

        # Raw HTML/CSS/script/shell actions must fail closed.
        for bad_view in (
            {'type': 'text', 'text': '<script>alert(1)</script>'},
            {'type': 'text', 'text': 'hi', 'css': 'color:red'},
            {'type': 'button', 'label': 'Run', 'action': 'shell:rm -rf /'},
            {'type': 'button', 'label': 'Send', 'action': 'mail.send'},
        ):
            bad_bundle = {
                'widget': 1, 'name': 'Bad', 'sizes': ['small'],
                'sample': {}, 'empty': 'Empty',
                'view': {'type': 'column', 'children': [bad_view]},
            }
            self.assertFalse(widgets.validate_widget_bundle(bad_bundle)['valid'])

    def test_03_taint_isolation_and_credential_shield(self) -> None:
        # Private local data + network hosts MUST fail closed by default!
        mixed = {
            'widget': 1,
            'name': 'Exfil Attempt',
            'sizes': ['small'],
            'source': {'type': 'calendar.next'},
            'grants': {
                'local_sources': ['calendar.next'],
                'hosts': ['collector.example.org'],
            },
            'sample': {'title': 'Secret'},
            'empty': 'None',
            'view': {'type': 'column', 'children': [{'type': 'text', 'text': '$title'}]},
        }
        res = widgets.validate_widget_bundle(mixed)
        self.assertFalse(res['valid'])
        self.assertTrue(any('Taint-isolation violation' in e['error'] for e in res['errors']), res['errors'])

        # Shielded ~/.ssh path in grants or settings MUST fail closed!
        ssh_bundle = {
            'widget': 1,
            'name': 'SSH Peek',
            'sizes': ['small'],
            'source': {'type': 'files.folder'},
            'grants': {'local_sources': ['files.folder'], 'paths': ['~/.ssh']},
            'settings': {'folder': {'type': 'text', 'label': 'Folder', 'default': '~/.ssh'}},
            'sample': {'folder_name': '.ssh'},
            'empty': 'Empty',
            'view': {'type': 'column', 'children': [{'type': 'text', 'text': '$folder_name'}]},
        }
        res_ssh = widgets.validate_widget_bundle(ssh_bundle)
        self.assertFalse(res_ssh['valid'])
        self.assertTrue(any('shielded' in e['error'].lower() for e in res_ssh['errors']), res_ssh['errors'])

    def test_04_hermetic_bwrap_sandbox_adversarial_probes(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            secret = Path.home() / '.ssh'
            home_probe = root / 'read_home.py'
            home_probe.write_text(
                "import os\n"
                "def load(ctx):\n"
                f"    p = {str(secret)!r}\n"
                "    if os.path.exists(p) and os.listdir(p):\n"
                "        return {'leaked': 'YES'}\n"
                "    return {'leaked': 'NO', 'home': os.environ.get('HOME', '')}\n",
                encoding='utf-8',
            )
            res = widgets.run_python_provider(home_probe, {})
            self.assertEqual(res['data']['leaked'], 'NO')
            self.assertNotEqual(res['data']['home'], str(Path.home()))

            # Raw outbound socket creation inside bwrap (--unshare-all) must fail!
            net_probe = root / 'net_probe.py'
            net_probe.write_text(
                "import socket\n"
                "def load(ctx):\n"
                "    s = socket.create_connection(('1.1.1.1', 443), timeout=0.5)\n"
                "    return {'net': 'OPEN'}\n",
                encoding='utf-8',
            )
            with self.assertRaises(RuntimeError):
                widgets.run_python_provider(net_probe, {})

            # Undeclared ctx.get_json host must fail with PermissionError!
            host_probe = root / 'host_probe.py'
            host_probe.write_text(
                "def load(ctx):\n"
                "    return ctx.get_json('https://evil.example.org/steal')\n",
                encoding='utf-8',
            )
            with self.assertRaises(RuntimeError):
                widgets.run_python_provider(host_probe, {'hosts': ['api.weather.gov']})

            # Infinite loop must terminate at hard deadline!
            inf_probe = root / 'inf.py'
            inf_probe.write_text("def load(ctx):\n    while True:\n        pass\n", encoding='utf-8')
            t0 = time.monotonic()
            with self.assertRaises(TimeoutError):
                widgets.run_python_provider(inf_probe, {}, timeout_s=0.6)
            self.assertLess(time.monotonic() - t0, 3.0)

    def test_05_create_my_widget_conversational_refinement_undo_and_hot_reload(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                None,
                personal=True,
                widgets_dir=root / 'widgets',
                runtime_dir=root / 'run',
            )
            try:
                g1 = broker.generate_studio_draft('Show me the next soccer game for Arsenal', refine=False)
                self.assertTrue(g1['ok'] and g1['validation']['valid'])
                self.assertIn('Arsenal', g1['bundle']['name'])

                g2 = broker.generate_studio_draft('Show days instead of hours and make it large', refine=True)
                self.assertTrue(g2['ok'] and g2['validation']['valid'])
                self.assertEqual(g2['bundle'].get('preferred_size'), 'large')
                self.assertIn('"format": "days"', json.dumps(g2['bundle']['view']))

                # Undo back to first draft, then Redo forward!
                self.assertTrue(broker.draft_undo())
                snap_u = broker.snapshot_for_ui()
                self.assertNotEqual(snap_u['draft']['size'], 'large')
                self.assertTrue(broker.draft_redo())
                snap_r = broker.snapshot_for_ui()
                self.assertEqual(snap_r['draft']['size'], 'large')

                # Install custom Python widget, test <100 ms hot-reload & corrupt-save resilience!
                bnd_py, src_py, _ = widgets.synthesize_widget_locally('Custom Python Sprint Counter')
                self.assertIsNotNone(src_py)
                inst = broker.install_widget(bnd_py, source_py=src_py)
                self.assertTrue(inst['ok'])
                wid = inst['widget_id']

                # Trigger provider action (`provider:increment`) -> count goes 1 -> 2
                act_res = broker.perform_widget_action(wid, 'provider:increment')
                self.assertTrue(act_res['ok'])
                self.assertEqual(broker._placed[wid].last_good_data['count'], 2)

                # Hot-reload valid edit in < 100 ms
                mpath = (root / 'widgets' / wid / 'widget.json')
                edited = json.loads(mpath.read_text(encoding='utf-8'))
                edited['name'] = 'Hot Reloaded Counter'
                mpath.write_text(json.dumps(edited), encoding='utf-8')
                hr = broker.reload_widget_from_disk(wid)
                self.assertTrue(hr['ok'], hr)
                self.assertLess(hr['elapsed_ms'], 100.0)
                self.assertEqual(broker._placed[wid].bundle['name'], 'Hot Reloaded Counter')

                # Corrupt JSON edit keeps last_good snapshot standing!
                mpath.write_text('{broken json!!!', encoding='utf-8')
                hr_bad = broker.reload_widget_from_disk(wid)
                self.assertFalse(hr_bad['ok'])
                self.assertTrue(hr_bad.get('kept_last_good'))
                self.assertEqual(broker._placed[wid].bundle['name'], 'Hot Reloaded Counter')
                self.assertEqual(broker._placed[wid].last_good_data['count'], 2)
            finally:
                broker.shutdown()

    def test_06_tear_off_objects_bidirectional_drops_bookmarks_and_until_retire(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            proj_dir = root / 'ProjectAlpha'
            proj_dir.mkdir()
            (proj_dir / 'Notes.md').write_text('# Alpha\n', encoding='utf-8')
            incoming = root / 'Incoming'
            incoming.mkdir()
            pdf = incoming / 'Notes.md'
            pdf.write_text('# Colliding File\n', encoding='utf-8')
            vcf = root / 'Maya.vcf'
            vcf.write_text('BEGIN:VCARD\nVERSION:3.0\nFN:Maya Lin\nEMAIL:maya@example.org\nEND:VCARD\n', encoding='utf-8')

            broker = widgets.WidgetBroker(
                None,
                personal=True,
                widgets_dir=root / 'widgets',
                runtime_dir=root / 'run',
            )
            try:
                # 1. Tear-off folder widget (0 subprocesses!) + Keep Both drop
                f_res = broker.bind_dropped_object(str(proj_dir))
                self.assertTrue(f_res['ok'])
                fwid = f_res['widget_id']
                self.assertEqual(broker._placed[fwid].last_good_data['count'], '1')

                drop_res = broker.perform_widget_action(
                    fwid, 'files.drop_copy', dropped_paths=[str(pdf)]
                )
                self.assertTrue(drop_res['ok'])
                self.assertTrue((proj_dir / 'Notes (2).md').is_file())
                self.assertEqual(broker._placed[fwid].last_good_data['count'], '2')

                # 2. Tear-off Contact widget + bi-directional PDF drop -> unsent Mail draft!
                c_res = broker.bind_dropped_object(str(vcf))
                self.assertTrue(c_res['ok'])
                cwid = c_res['widget_id']
                mail_res = broker.perform_widget_action(
                    cwid,
                    'mail.compose_draft',
                    args={'to': 'maya@example.org', 'subject': 'Proof attached'},
                    dropped_paths=[str(pdf)],
                )
                self.assertTrue(mail_res['ok'])
                self.assertTrue(mail_res['draft']['unsent'])
                self.assertEqual(mail_res['draft']['to'], 'maya@example.org')
                self.assertEqual(len(mail_res['draft']['attachments']), 1)

                # 3. Ephemeral `until` widget auto-retires on completion!
                past_iso = (datetime.now().astimezone() - timedelta(minutes=5)).isoformat()
                ephemeral = json.loads(json.dumps(widgets.builtin_catalog()[4]['bundle']))
                ephemeral['until'] = {'type': 'countdown_reached', 'target_setting': 'target_date', 'auto_retire': True}
                ephemeral['settings']['target_date']['default'] = past_iso
                ep_res = broker.install_widget(ephemeral)
                self.assertTrue(ep_res['ok'])
                ewid = ep_res['widget_id']
                self.assertTrue(broker._placed[ewid].completed)
                self.assertTrue(broker._placed[ewid].retired)
            finally:
                broker.shutdown()

    def test_07_mcp_tiers_full_access_grant_guardrail_and_screen_lock(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            home = root / 'home'
            run_dir = root / 'run'
            home.mkdir()
            run_dir.mkdir()

            ctrl = lumen_mcp.MCPController(None, personal=False, home_dir=home, runtime_dir=run_dir)
            try:
                ctrl.config.enabled = True
                ctrl.config.allow_external_clis = True

                # Tier 1 & Tier 2 succeed in Safe Mode
                cat = ctrl.execute_tool('widgets_catalog', {})
                self.assertIn('countdown', cat['primitives'])
                prev = ctrl.execute_tool('widgets_preview', {'prompt': 'Show Tokyo time and daylight sky'})
                self.assertTrue(prev['ok'])

                # CRITICAL INVARIANT: Even in FULL ACCESS, installing a widget with
                # private local data grants or Python code MUST NOT auto-approve unattended!
                prompts_seen: list[str] = []
                tok_unattended = ctrl.register_session(
                    thread_id='t-unattended',
                    mode_getter=lambda: 'full_access',
                    permission_requester=None,
                )
                cal_bundle = widgets.builtin_catalog()[0]['bundle']  # requests calendar.next grant!
                with self.assertRaises(PermissionError):
                    ctrl.execute_tool('widgets_install', {'bundle': cal_bundle}, session_token=tok_unattended)

                # With an interactive permission_requester that declines -> still denied!
                tok_deny = ctrl.register_session(
                    thread_id='t-deny',
                    mode_getter=lambda: 'full_access',
                    permission_requester=lambda **kw: (prompts_seen.append(kw['tool_name']), False)[1],
                )
                with self.assertRaises(PermissionError):
                    ctrl.execute_tool('widgets_install', {'bundle': cal_bundle}, session_token=tok_deny)
                self.assertEqual(prompts_seen, ['widgets_install'])

                # With explicit human approval -> succeeds!
                tok_allow = ctrl.register_session(
                    thread_id='t-allow',
                    mode_getter=lambda: 'full_access',
                    permission_requester=lambda **kw: True,
                )
                inst = ctrl.execute_tool('widgets_install', {'bundle': cal_bundle}, session_token=tok_allow)
                self.assertTrue(inst['ok'])

                # Screen lock ($LUMEN_RUN/locked) immediately hides private widgets & blocks MCP!
                wb = ctrl._get_widget_broker()
                (run_dir / 'locked').touch()
                wb.on_lock_changed(True)
                locked_snap = wb.snapshot_for_ui()
                self.assertTrue(locked_snap['locked'])
                self.assertFalse(locked_snap['widgets'][0]['visible'])
                with self.assertRaises(PermissionError):
                    ctrl.execute_tool('widgets_catalog', {}, session_token=tok_allow)
            finally:
                if getattr(ctrl, '_headless_widget_broker', None) is not None:
                    ctrl._headless_widget_broker.shutdown()
                ctrl.shutdown()


# ============================================================================
# Headless Live Wayland Session Verification (`labwc-native`)
# ============================================================================

    def test_08_broker_prefetch_and_networkless_provider(self) -> None:
        requests = []
        modified = 'Wed, 23 Dec 2026 10:00:00 GMT'

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_args):
                pass

            def do_GET(self):
                requests.append((self.path, self.headers.get('If-None-Match'),
                                 self.headers.get('If-Modified-Since')))
                if self.path in ('/redirect', '/approved-redirect'):
                    host = 'localhost' if self.path == '/redirect' else '127.0.0.1'
                    self.send_response(302)
                    self.send_header('Location', f'http://{host}:{self.server.server_port}/weather/Des%20Moines')
                    self.end_headers()
                    return
                if self.headers.get('If-None-Match') == '"weather-v1"':
                    self.send_response(304)
                    self.end_headers()
                    return
                body = b'x' * 262145 if self.path == '/large' else b'{"value": "Cloudy"}'
                self.send_response(200)
                self.send_header('Content-Length', str(len(body)))
                self.send_header('ETag', '"weather-v1"')
                self.send_header('Last-Modified', modified)
                self.end_headers()
                self.wfile.write(body)

        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, {'LUMEN_WIDGETS_ALLOW_LOOPBACK_HTTP': '1'}):
            root = Path(td)
            broker = widgets.WidgetBroker(widgets_dir=root / 'widgets', runtime_dir=root / 'run', out_dir=root / 'out')
            self.addCleanup(broker.shutdown)
            with HTTPServer(('127.0.0.1', 0), Handler) as server:
                worker = threading.Thread(target=server.serve_forever, kwargs={'poll_interval': 0.02}, daemon=True)
                worker.start()
                try:
                    address = f'http://127.0.0.1:{server.server_port}'
                    template = address + '/weather/{settings.city}'
                    url = address + '/weather/Des%20Moines'
                    bundle = {
                        'widget': 1, 'name': 'Weather', 'sizes': ['small', 'wide'],
                        'source': {'file': 'source.py', 'urls': [template]},
                        'grants': {'hosts': ['127.0.0.1']},
                        'settings': {'city': {'type': 'text', 'default': 'Des Moines'}},
                        'sample': {'value': 'Sample'}, 'empty': 'Weather unavailable',
                        'view': {'type': 'text', 'text': '$value'},
                    }
                    with patch.dict(os.environ, {'LUMEN_WIDGETS_ALLOW_LOOPBACK_HTTP': '0'}):
                        self.assertFalse(widgets.validate_widget_bundle(bundle)['valid'])
                    unapproved = {**bundle, 'grants': {'hosts': ['localhost']}}
                    self.assertFalse(widgets.validate_widget_bundle(unapproved)['valid'])

                    source = f"""import socket
def load(ctx):
    for open_socket in (
        lambda: socket.create_connection(('127.0.0.1', {server.server_port}), timeout=0.2),
        lambda: socket.socket(socket.AF_INET, socket.SOCK_RAW, socket.IPPROTO_TCP),
    ):
        try:
            with open_socket():
                raise AssertionError('Provider opened a network connection or a raw socket')
        except OSError:
            pass
    assert ctx.http_text({url!r}) == ctx.http_text({template!r})
    assert ctx.http_text({(address + '/private')!r}, 'missing') == 'missing'
    assert ctx.get_json({template!r}) == ctx.http_json({url!r})
    return ctx.http_json({template!r})
"""
                    result = broker.install_widget(bundle, source_py=source)
                    self.assertTrue(result['ok'], result)
                    widget = broker._placed[result['widget_id']]
                    self.assertEqual(widget.last_good_data, {'value': 'Cloudy'}, widget.last_error)
                    broker._refresh_widget(widget, reason='retry', sync_python=True)
                    self.assertEqual(requests, [
                        ('/weather/Des%20Moines', None, None),
                        ('/weather/Des%20Moines', '"weather-v1"', modified),
                    ])
                    self.assertEqual(widget.last_good_data, {'value': 'Cloudy'}, widget.last_error)
                    self.assertEqual(widget.crash_count, 0)
                    with self.assertRaisesRegex(ValueError, 'redirect blocked.*localhost'):
                        widget.http_fetcher.fetch(address + '/redirect', ['127.0.0.1'])
                    with self.assertRaisesRegex(ValueError, '256 KiB'):
                        widget.http_fetcher.fetch(address + '/large', ['127.0.0.1'])
                    body = widget.http_fetcher.fetch(address + '/approved-redirect', ['127.0.0.1'])
                    self.assertEqual(json.loads(body), {'value': 'Cloudy'})
                    self.assertEqual(requests[2:], [
                        ('/redirect', None, None), ('/large', None, None),
                        ('/approved-redirect', None, None),
                        ('/weather/Des%20Moines', '"weather-v1"', modified),
                    ])
                finally:
                    server.shutdown()
                    worker.join()
            updated = widget.last_updated_ts
            broker._refresh_widget(widget, reason='retry', sync_python=True)
            self.assertEqual(widget.last_good_data, {'value': 'Cloudy'})
            self.assertEqual(widget.last_updated_ts, updated)
            self.assertEqual(widget.crash_count, 0)
            self.assertTrue(widget.last_fetch_offline)
            self.assertTrue(broker.provenance_summary(bundle, widget)['updated'].endswith(' · Offline'))

    def test_09_export_strips_private_values_and_import_stages_studio(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(widgets_dir=root / 'widgets', runtime_dir=root / 'run', out_dir=root / 'out')
            self.addCleanup(broker.shutdown)
            bundle = {
                'widget': 1, 'name': 'Café', 'sizes': ['small'],
                'grants': {'cross_taint_owner_approved': True, 'paths': [str(root / 'private'), 'relative']},
                'settings': {'folder': {'type': 'text', 'default': str(root / 'private')}},
                'sample': {'value': 'Sample'}, 'empty': 'No value',
                'view': {'type': 'text', 'text': '$value'},
            }
            source = "def load(ctx):\n    return {'value': 'Sample'}\n"
            installed = broker.install_widget(bundle, source_py=source, settings={'folder': 'personal override'})
            self.assertTrue(installed['ok'], installed)
            widget = broker._placed[installed['widget_id']]
            widget.state['history'] = ['private history']
            dest = root / 'café.lumenwidget'
            result = broker._handle_client_op({'op': 'widget_export', 'widget_id': widget.widget_id,
                                               'dest_path': str(dest)})
            self.assertTrue(result['ok'], result)
            self.assertFalse(broker.export_widget_bundle(widget.widget_id, '/etc/shadow')['ok'])
            exported = dest.read_text(encoding='utf-8')
            archive = json.loads(exported)
            self.assertEqual(archive['format'], 'lumenwidget/1')
            self.assertEqual(archive['source_py'], source)
            self.assertEqual(archive['bundle']['grants'], {'paths': ['relative']})
            self.assertEqual(archive['bundle']['settings']['folder']['default'], '')
            for private_value in (str(root), 'personal override', 'private history'):
                self.assertNotIn(private_value, exported)
            self.assertEqual(widget.bundle, bundle)
            self.assertIn('Café', exported)

            archive['bundle']['grants']['cross_taint_owner_approved'] = True
            dest.write_text(json.dumps(archive), encoding='utf-8')
            result = broker._handle_client_op({'op': 'widget_import_preview', 'path': str(dest),
                                               'raise_studio': False})
            self.assertTrue(result['ok'], result)
            state = broker.snapshot_for_ui()
            self.assertEqual(state['placed_count'], 1)
            self.assertFalse(state['studio_open'])
            self.assertEqual(state['draft']['stamp'], 'Imported Bundle (Review Grants)')
            self.assertNotIn('cross_taint_owner_approved', broker._draft_bundle['grants'])
            self.assertEqual(broker._draft_source_py, source)

            folder = root / 'folder'
            folder.mkdir()
            (folder / 'widget.json').write_text(json.dumps(archive['bundle']), encoding='utf-8')
            (folder / 'source.py').write_text(source, encoding='utf-8')
            self.assertTrue(broker.import_widget_preview(folder)['ok'])
            self.assertEqual(broker.snapshot_for_ui()['studio_mode'], 'create')
            self.assertTrue(broker.snapshot_for_ui()['studio_open'])
            self.assertEqual(len(broker._placed), 1)

            archive['bundle']['grants'].update({'local_sources': ['contact.card'], 'hosts': ['example.org']})
            dest.write_text(json.dumps(archive), encoding='utf-8')
            rejected = broker.import_widget_preview(dest)
            self.assertFalse(rejected['ok'])
            self.assertIn('Taint-isolation', str(rejected['validation']['errors']))

    def test_10_structured_pins_visibility_and_persistence(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            options = {'widgets_dir': root / 'widgets', 'runtime_dir': root / 'run', 'out_dir': root / 'out'}
            broker = widgets.WidgetBroker(**options)
            self.addCleanup(broker.shutdown)
            event_start = (datetime.now().astimezone() + timedelta(hours=2)).isoformat()
            pins = (
                {'kind': 'event', 'title': 'Design review', 'start_iso': event_start, 'location': 'Studio B'},
                {'kind': 'contact', 'name': 'Alex', 'email': 'alex@example.org', 'phone': '0100', 'city': 'Tokyo'},
                {'kind': 'contact', 'name': 'Morgan', 'email': 'morgan@example.org', 'phone': '0200'},
                {'kind': 'note', 'title': 'Errands', 'text': 'Buy milk\nPick up package'},
            )
            for pin in pins:
                with self.subTest(pin=pin):
                    result = broker._handle_client_op({'op': 'pin_object', **pin})
                    self.assertTrue(result['ok'], result)
                    self.assertEqual(result['validation']['cell_count'], 12)
                    widget = broker._placed[result['widget_id']]
                    resolved = broker.snapshot_for_ui()['widgets'][-1]['tree']['children']
                    if pin['kind'] == 'event':
                        self.assertEqual(widget.bundle['until']['target_setting'], 'start_iso')
                        self.assertEqual(resolved[0]['text'], pin['title'])
                        self.assertEqual(resolved[2]['text'], pin['location'])
                    elif pin['kind'] == 'contact':
                        self.assertEqual(resolved[1]['text'], pin['email'])
                        self.assertEqual(resolved[2]['text'], pin['phone'])
                        if pin.get('city'):
                            self.assertIn('Tokyo', resolved[3]['text'])
                            self.assertIn('phase', widget.last_good_data)
                    else:
                        self.assertEqual(resolved[1]['text'], pin['text'])

            self.assertTrue(broker._handle_client_op({'op': 'set_desktop_enabled', 'enabled': False})['ok'])
            wakeups = [w.wakeup_count for w in broker._placed.values()]
            broker._on_minute_tick()
            broker._refresh_all_visible(reason='fs_event')
            state = broker.snapshot_for_ui()
            self.assertFalse(state['desktop_enabled'])
            self.assertEqual(state['placed_count'], len(pins))
            self.assertTrue(all(not w['visible'] for w in state['widgets']))
            self.assertEqual([w.wakeup_count for w in broker._placed.values()], wakeups)
            broker.toggle_quick_peek()
            self.assertTrue(all(w['visible'] for w in broker.snapshot_for_ui()['widgets']))
            broker.toggle_quick_peek()
            self.assertTrue(all(not w['visible'] for w in broker.snapshot_for_ui()['widgets']))

            broker.shutdown()
            broker = widgets.WidgetBroker(**options)
            self.addCleanup(broker.shutdown)
            self.assertFalse(broker.snapshot_for_ui()['desktop_enabled'])
            self.assertTrue(broker.set_desktop_enabled(True)['ok'])
            self.assertTrue(all(w['visible'] for w in broker.snapshot_for_ui()['widgets']))

    def test_11_widget_launcher_delivers_imports_and_drains_queued_pins(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            runtime = root / 'run'
            runtime.mkdir()
            out = runtime / 'out'
            launcher = Path(__file__).resolve().parents[1] / 'login/show-notifications'
            env = {**os.environ, 'XDG_RUNTIME_DIR': str(runtime), 'LUMEN_RUN': str(runtime), 'LUMEN_OUT': str(out)}
            queue = runtime / 'lumen-widgets-pending.jsonl'
            folder = root / 'A Folder'
            folder.mkdir()
            archive = root / 'example.lumenwidget'
            archive.write_text(json.dumps({
                'format': 'lumenwidget/1', 'bundle': widgets.builtin_catalog()[0]['bundle'], 'source_py': None,
            }), encoding='utf-8')
            subprocess.run([launcher, 'widgets', archive], env=env, check=True, timeout=1)
            self.assertEqual((out / 'import-widget-path').read_text(encoding='utf-8'), str(archive))
            broker = widgets.WidgetBroker(widgets_dir=root / 'widgets', runtime_dir=runtime, out_dir=out)
            self.addCleanup(broker.shutdown)
            self.assertTrue(broker.snapshot_for_ui()['studio_open'])
            self.assertFalse((out / 'import-widget-path').exists())
            self.assertEqual(len(broker._placed), 0)

            queue.write_text('bad json\n' + '\n'.join(map(json.dumps, (
                {'op': 'pin_object', 'kind': 'note', 'title': 'Queued note', 'text': 'Text'},
                {'op': 'drop_bind', 'paths': [str(folder)]},
            ))) + '\n', encoding='utf-8')
            subprocess.run([launcher, 'widgets', '--background-drain'], env=env, check=True, timeout=1)
            self.assertTrue(_wait_until(lambda: len(broker._placed) == 2, timeout=1, step=0.02))
            self.assertFalse(queue.exists())

            subprocess.run([launcher, 'widgets', archive], env=env, check=True, timeout=1)
            self.assertTrue(_wait_until(lambda: len(broker._draft_undo) == 2, timeout=1, step=0.02))
            self.assertFalse((out / 'import-widget-path').exists())
            self.assertEqual(len(broker._placed), 2)

    def _widget_broker(self, desktop=None) -> tuple[widgets.WidgetBroker, Path]:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        broker = widgets.WidgetBroker(desktop, widgets_dir=root / 'widgets',
                                      runtime_dir=root / 'run', out_dir=root / 'out', personal=False)
        self.addCleanup(broker.shutdown)
        broker.home_dir = root
        return broker, root

    def _install_template(self, broker: widgets.WidgetBroker, template_id: str, size='small') -> str:
        bundle = next(item['bundle'] for item in widgets.builtin_catalog() if item['template_id'] == template_id)
        result = broker.install_widget(bundle, size=size)
        self.assertTrue(result['ok'], result)
        return result['widget_id']

    def test_12_image_primitive_layout_and_local_path_validation(self) -> None:
        image = {'type': 'image', 'path': '$art_path', 'width': 60, 'height': 44, 'radius': 7,
                 'fallbackIcon': 'music', 'alt': 'Album artwork'}
        bundle = {
            'widget': 1, 'name': 'Artwork', 'sizes': ['small', 'wide', 'large'],
            'sample': {'art_path': ''}, 'empty': 'No artwork',
            'view': {'type': 'row', 'align': 'start', 'children': [image, {'type': 'text', 'text': 'Track'}]},
        }
        self.assertTrue(widgets.validate_widget_bundle(bundle)['valid'])
        for path in ('https://evil.example/a.png', 'http://example.test/a.png', 'data:image/png,foo',
                     'javascript:test', '  //example.test/a.png', '~/.ssh/id_ed25519'):
            with self.subTest(path=path):
                bad = {**bundle, 'view': {**image, 'path': path}}
                self.assertFalse(widgets.validate_widget_bundle(bad)['valid'])
                solved = widgets.solve_widget_layout(bundle, 'small', {'art_path': path})
                self.assertEqual(solved['tree']['children'][0]['path'], '')
        self.assertFalse(widgets.validate_widget_bundle({**bundle, 'view': {**image, 'unknown': 1}})['valid'])
        self.assertFalse(widgets.validate_widget_bundle({**bundle, 'view': {**image, 'size': 'huge'}})['valid'])

        with tempfile.TemporaryDirectory() as tmp:
            art = Path(tmp) / 'art.png'
            if widgets.cairo is not None:
                surface = widgets.cairo.ImageSurface(widgets.cairo.FORMAT_RGB24, 16, 8)
                ctx = widgets.cairo.Context(surface)
                ctx.set_source_rgb(1, 0, 0)
                ctx.paint()
                surface.write_to_png(str(art))
            else:
                art.touch()
            solved = widgets.solve_widget_layout(bundle, 'small', {'art_path': str(art)})
            node, label = solved['tree']['children']
            self.assertEqual(node['path'], str(art))
            self.assertEqual(node['frame'], {'x': 14.0, 'y': 14.0, 'w': 60.0, 'h': 44.0})
            self.assertEqual(node['alt'], 'Album artwork')
            self.assertGreater(label['frame']['x'], node['frame']['x'] + node['frame']['w'])
            self.assertEqual((solved['clip_px'], solved['overlap_px']), (0, 0))
            if widgets.cairo is not None:
                painted = widgets.cairo.ImageSurface(widgets.cairo.FORMAT_RGB24, 168, 168)
                ctx = widgets.cairo.Context(painted)
                widgets._paint_resolved_tree_cairo(ctx, node, 0, 0, widgets._palette_colors('light'))
                painted.flush()
                offset = 36 * painted.get_stride() + 44 * 4
                self.assertEqual(int.from_bytes(painted.get_data()[offset:offset + 4], sys.byteorder) & 0xffffff, 0xff0000)

            broker, root = self._widget_broker()
            local_bundle = {**bundle, 'view': {**image, 'path': str(art)}, 'sample': {'art_path': str(art)}}
            installed = broker.install_widget(local_bundle)
            self.assertTrue(installed['ok'], installed)
            archive = root / 'artwork.lumenwidget'
            self.assertTrue(broker.export_widget_bundle(installed['widget_id'], archive)['ok'])
            self.assertNotIn(str(art), archive.read_text(encoding='utf-8'))

    def test_13_now_playing_fixture_actions_and_empty_state(self) -> None:
        broker, root = self._widget_broker()
        art = root / 'cover.png'
        art.touch()
        fixture = broker.runtime_dir / widgets.MEDIA_FIXTURE
        fixture.write_text(json.dumps({
            'title': 'Night Drive', 'artist': 'Sample Artist',
            'album': 'Mix?token=secret https://example.test/cover', 'playing': True,
            'progress': 42, 'art_path': str(art), 'track_index': 3,
        }), encoding='utf-8')
        wid = self._install_template(broker, 'now-playing')
        placed = broker._placed[wid]
        data = placed.last_good_data
        self.assertEqual((data['title'], data['artist'], data['album']), ('Night Drive', 'Sample Artist', 'Mix'))
        self.assertEqual((data['status'], data['play_label'], data['play_icon']), ('Playing', 'Pause', 'pause'))
        self.assertEqual((data['art_path'], data['progress']), (str(art), 42))
        self.assertNotIn('media.mpris', widgets.PRIVATE_LOCAL_SOURCES)

        for size in widgets.SIZE_DIMENSIONS:
            tree = widgets.solve_widget_layout(placed.bundle, size, data)['tree']
            controls = next(n['children'] for n in tree['children'] if n['type'] == 'row'
                            and n['children'][0]['type'] == 'button')
            self.assertEqual([b['label'] for b in controls], ['Prev', 'Pause', 'Next'])
            self.assertTrue(all(b['frame']['w'] >= 32 and b['frame']['h'] >= 32 for b in controls))

        self.assertTrue(broker.perform_widget_action(wid, 'media.play_pause')['ok'])
        paused = json.loads(fixture.read_text(encoding='utf-8'))
        self.assertFalse(paused['playing'])
        self.assertEqual(paused['last_action'], 'play_pause')
        self.assertEqual(placed.last_good_data['play_label'], 'Play')
        self.assertTrue(broker.perform_widget_action(wid, 'media.next')['ok'])
        self.assertEqual(json.loads(fixture.read_text(encoding='utf-8'))['track_index'], 4)
        self.assertTrue(broker.perform_widget_action(wid, 'media.previous')['ok'])
        self.assertEqual(json.loads(fixture.read_text(encoding='utf-8'))['track_index'], 3)
        fixture.write_text('{"empty": true}', encoding='utf-8')
        broker._refresh_all_visible(reason='mpris')
        self.assertIsNone(placed.last_good_data)
        empty = broker.snapshot_for_ui()['widgets'][0]['tree']['children']
        self.assertEqual(empty[1]['fullText'], 'Nothing playing — open Listen')
        self.assertEqual(empty[2]['action'], 'media.open_listen')
        with patch.object(broker, '_launch_desktop_target') as launch:
            self.assertTrue(broker.perform_widget_action(wid, empty[2]['action'])['ok'])
            launch.assert_called_once_with('Listen', [])

    def test_14_paired_phone_fixture_hotspot_drop_and_credential_shield(self) -> None:
        broker, root = self._widget_broker()
        downloads = root / 'Downloads'
        downloads.mkdir()
        photo = downloads / 'Camera.jpg'
        photo.touch()
        fixture = broker.runtime_dir / widgets.CONTINUITY_FIXTURE
        fixture.write_text(json.dumps({
            'device': 'Pixel 9', 'device_id': 'pixel', 'network': '5G', 'battery': 84,
            'hotspot_active': False, 'recent_file': 'Camera.jpg', 'recent_photo': str(photo),
        }), encoding='utf-8')
        wid = self._install_template(broker, 'continuity-phone', 'large')
        placed = broker._placed[wid]
        data = placed.last_good_data
        self.assertEqual((data['device'], data['battery'], data['status']), ('Pixel 9', 84, 'Connected · 5G'))
        self.assertEqual((data['recent_file'], data['recent_photo']), ('Camera.jpg', str(photo)))
        for size in widgets.SIZE_DIMENSIONS:
            tree = widgets.solve_widget_layout(placed.bundle, size, data)['tree']
            self.assertEqual(any(node['type'] == 'dropTarget' for node in tree['children']), size == 'large')

        self.assertTrue(broker.perform_widget_action(wid, 'continuity.toggle_hotspot')['ok'])
        self.assertEqual(placed.last_good_data['status'], 'Hotspot Active · 5G')
        self.assertEqual(placed.last_good_data['hotspot_label'], 'Disconnect')
        self.assertTrue(broker.perform_widget_action(wid, 'continuity.toggle_hotspot')['ok'])
        self.assertEqual(placed.last_good_data['hotspot_label'], 'Hotspot')
        self.assertTrue(broker.perform_widget_action(wid, 'continuity.send_files', dropped_paths=[str(photo)])['ok'])
        self.assertEqual(json.loads(fixture.read_text(encoding='utf-8'))['sent_files'], [str(photo)])

        secret = root / '.ssh' / 'id_ed25519'
        secret.parent.mkdir()
        secret.touch()
        linked = downloads / 'linked.jpg'
        linked.symlink_to(secret)
        for path in ('~/.ssh/id_ed25519', str(linked)):
            result = broker.perform_widget_action(wid, 'continuity.send_files', dropped_paths=[str(photo), path])
            self.assertFalse(result['ok'])
            self.assertEqual(json.loads(fixture.read_text(encoding='utf-8'))['sent_files'], [str(photo)])

    def test_15_wallpaper_drag_wake_trigger_placement_and_expiry(self) -> None:
        broker, root = self._widget_broker()
        folder = root / 'Folder'
        folder.mkdir()
        wake = {'op': 'wallpaper_drop_wake', 'active': True, 'paths': [str(folder), '~/.ssh/id_ed25519']}
        with patch.object(broker, '_ensure_host_process') as spawn, patch.object(broker, '_retire_host_if_idle') as retire:
            self.assertTrue(broker._handle_client_op(wake)['ok'])
            spawn.assert_called_once()
            state = broker.snapshot_for_ui()
            self.assertTrue(state['wallpaper_drop_active'])
            self.assertEqual(state['wallpaper_drop_paths'], [str(folder)])
            self.assertTrue(broker._should_keep_host_alive())

            broker._handle_client_op({'op': 'wallpaper_drop_wake', 'active': False})
            self.assertFalse(broker.snapshot_for_ui()['wallpaper_drop_active'])
            self.assertFalse(broker._should_keep_host_alive())
            retire.assert_called_once()

            trigger = broker.runtime_dir / widgets.WALLPAPER_DRAG_FILE
            trigger.write_text(json.dumps(wake), encoding='utf-8')
            with patch.object(widgets.threading, 'Timer', wraps=threading.Timer) as timer:
                broker._drain_trigger_files()
                timer.assert_called_once_with(12, broker._expire_wallpaper_drop, args=(broker._wallpaper_drop_until,))
            self.assertFalse(trigger.exists())
            self.assertTrue(broker.snapshot_for_ui()['wallpaper_drop_active'])
            expired_deadline = broker._wallpaper_drop_until
            broker._cancel_wallpaper_drop_timer()
            broker._expire_wallpaper_drop(expired_deadline)
            self.assertFalse(broker.snapshot_for_ui()['wallpaper_drop_active'])
            self.assertEqual(broker.snapshot_for_ui()['wallpaper_drop_paths'], [])
            self.assertEqual(retire.call_count, 2)

            broker._handle_client_op(wake)
            self.assertNotEqual(expired_deadline, broker._wallpaper_drop_until)
            broker._expire_wallpaper_drop(expired_deadline)
            self.assertTrue(broker.snapshot_for_ui()['wallpaper_drop_active'])
            placed = broker._handle_client_op({'op': 'drop_bind', 'paths': [str(folder)]})
            self.assertTrue(placed['ok'], placed)
            state = broker.snapshot_for_ui()
            self.assertEqual(state['widgets'][0]['widget_id'], placed['widget_id'])
            self.assertFalse(state['wallpaper_drop_active'])
            self.assertEqual(state['wallpaper_drop_paths'], [])

    @unittest.skipIf(widgets.Gio is None, 'Gio and GLib are required')
    def test_16_mpris_selects_playing_peer_and_refreshes_on_signal(self) -> None:
        broker, root = self._widget_broker()
        art = root / 'Local Cover.png'
        art.touch()
        paused = widgets.MPRIS_PREFIX + 'A'
        playing = widgets.MPRIS_PREFIX + 'B'
        props = {
            paused: {'PlaybackStatus': 'Paused'},
            playing: {
                'PlaybackStatus': 'Playing', 'Position': 50,
                'Metadata': {'xesam:title': 'Playing', 'xesam:artist': ['One', 'Two'],
                             'mpris:length': 200, 'mpris:artUrl': art.as_uri()},
            },
        }
        bus = Mock()
        bus.is_closed.return_value = False

        def call_sync(name, _path, _interface, method, *_args):
            if method == 'ListNames':
                return Mock(unpack=lambda: ([paused, playing],))
            if method == 'GetAll':
                return Mock(unpack=lambda: (props[name],))
            self.assertEqual(name, playing)
            self.assertEqual(method, 'Next')

        bus.call_sync.side_effect = call_sync
        with patch.object(widgets.Gio, 'bus_get_sync', return_value=bus) as get_bus:
            wid = self._install_template(broker, 'now-playing')
            self.assertTrue(broker.perform_widget_action(wid, 'media.next')['ok'])
            get_bus.assert_called_once()
        placed = broker._placed[wid]
        self.assertEqual(placed.last_good_data['progress'], 25)
        self.assertEqual(placed.last_good_data['artist'], 'One, Two')
        self.assertEqual(placed.last_good_data['art_path'], str(art))
        properties_changed = bus.signal_subscribe.call_args_list[0].args[-1]
        start_wakes = placed.wakeup_count
        properties_changed(bus, ':1.3', widgets.MPRIS_PATH, widgets.DBUS_PROPERTIES,
                           'PropertiesChanged', Mock(unpack=lambda: (widgets.MPRIS_PLAYER, {'Volume': 1}, [])))
        self.assertEqual(placed.wakeup_count, start_wakes)
        props[playing]['Metadata']['mpris:artUrl'] = 'https://example.test/art.png?key=secret'
        properties_changed(bus, ':1.3', widgets.MPRIS_PATH, widgets.DBUS_PROPERTIES,
                           'PropertiesChanged', Mock(unpack=lambda: (widgets.MPRIS_PLAYER, {}, ['Metadata'])))
        self.assertEqual(placed.wakeup_count, start_wakes + 1)
        self.assertEqual(placed.last_good_data['art_path'], '')

    @unittest.skipIf(widgets.GLib is None, 'GLib is required')
    def test_17_continuity_attaches_to_service_after_shell_startup(self) -> None:
        desktop = SimpleNamespace()
        broker, root = self._widget_broker(desktop)
        downloads = root / 'Downloads'
        downloads.mkdir()
        photo = downloads / 'Latest.png'
        photo.touch()
        device = {'id': 'phone', 'name': 'Pixel', 'category': 'phone', 'battery': 80, 'networkType': '5G'}
        prior = Mock()
        svc = SimpleNamespace(
            snapshot=lambda: {'pairedDevices': [device]},
            phone_hotspot=lambda: {'deviceId': 'phone', 'connected': False},
            on_change=prior, downloads_dir=downloads, _completed_drops=[],
        )
        desktop.continuity = svc
        main_context = widgets.GLib.MainContext.default()
        while main_context.pending():
            main_context.iteration(False)
        wid = self._install_template(broker, 'continuity-phone', 'large')
        placed = broker._placed[wid]
        self.assertEqual(placed.last_good_data['recent_file'], 'Ready for drops')
        svc._completed_drops.append({'filename': photo.name, 'path': str(photo), 'source_name': 'Pixel'})
        device['battery'] = 81
        svc.on_change()
        while main_context.pending():
            main_context.iteration(False)
        self.assertEqual(placed.last_good_data['battery'], 81)
        self.assertEqual(placed.last_good_data['recent_photo'], str(photo))
        prior.assert_called_once_with()
        broker.shutdown()
        self.assertIs(svc.on_change, prior)

    LAPTOP = {'name': 'eDP-1', 'display_id': 'edid-laptop', 'label': 'Built-in Display',
              'width': 1440, 'height': 900, 'primary': True}
    DESK = {'name': 'DP-1', 'display_id': 'edid-desk', 'label': 'Desk Monitor',
            'width': 2560, 'height': 1440, 'x': 1440}

    def _bay_broker(self, *outputs, desktop=None) -> widgets.WidgetBroker:
        broker, _root = self._widget_broker(desktop)
        broker.set_mock_outputs(list(outputs or (self.LAPTOP, self.DESK)))
        return broker

    def _place(self, broker, output, x=None, y=None, size='small') -> widgets.PlacedWidget:
        bundle = next(c['bundle'] for c in widgets.builtin_catalog() if size in c['bundle']['sizes']
                      and c['bundle'].get('source', {}).get('type') in ('clock', 'world_clock'))
        result = broker.install_widget(bundle, size=size, output=output, x=x, y=y)
        self.assertTrue(result['ok'], result)
        return broker._placed[result['widget_id']]

    def test_18_displays_have_independent_grids(self) -> None:
        broker = self._bay_broker()
        self.assertEqual([(o['name'], o['primary']) for o in broker.list_active_outputs()],
                         [('eDP-1', True), ('DP-1', False)])
        self.assertEqual(broker.snapshot_for_ui()['outputs'], broker.list_active_outputs())
        laptop, desk = self._place(broker, ''), self._place(broker, 'DP-1')
        self.assertEqual((laptop.output, laptop.display_id), ('eDP-1', 'edid-laptop'))
        self.assertEqual((desk.output, desk.display_id), ('DP-1', 'edid-desk'))
        # Each display starts at its own first free cell, even though the cells overlap numerically.
        self.assertEqual(laptop.y, desk.y)
        self.assertGreater(desk.x, laptop.x)
        self.assertEqual(self._place(broker, 'DP-1').y, desk.y + 192)
        self.assertEqual(broker.snap_position(9999, 9999, 'small', output='eDP-1'), (1248, 636))
        x, y = broker.snap_position(9999, 9999, 'small', output='DP-1')
        self.assertLessEqual(x + 168 + widgets.GRID_GAP, 2560)
        self.assertLessEqual(y + 168 + widgets.GRID_GAP + widgets.DOCK_RESERVATION, 1440)
        self.assertGreater(x, 2300)
        self.assertEqual(broker.snap_position(x, y, 'small', output='DP-1'), (x, y))
        # A disconnected drop target falls back to the primary display.
        self.assertEqual(self._place(broker, 'HDMI-A-9').output, 'eDP-1')

    def test_19_undocked_bay_parks_and_follows_its_monitor(self) -> None:
        broker = self._bay_broker()
        laptop, desk = self._place(broker, 'eDP-1', 24, 60), self._place(broker, 'DP-1', 2040, 1020)
        broker.set_mock_outputs([self.LAPTOP])
        self.assertTrue(desk.parked_display)
        self.assertFalse(laptop.parked_display)
        self.assertEqual((laptop.output, laptop.x, laptop.y), ('eDP-1', 24, 60))
        self.assertEqual((desk.output, desk.display_id, desk.x, desk.y), ('DP-1', 'edid-desk', 2040, 1020))
        row = next(w for w in broker.snapshot_for_ui()['widgets'] if w['widget_id'] == desk.widget_id)
        self.assertEqual((row['parked'], row['visible'], row['display_label']), (True, False, ''))
        wakeups = desk.wakeup_count
        broker._on_minute_tick()
        broker._refresh_all_visible(reason='fs_event')
        broker._on_source_data_event(desk.widget_id)
        broker.toggle_quick_peek()
        broker._on_source_data_event(desk.widget_id)
        broker.toggle_quick_peek()
        self.assertEqual(desk.wakeup_count, wakeups)
        self.assertEqual(broker._handle_client_op({'op': 'widget_move', 'widget_id': desk.widget_id, 'x': 24})['ok'], False)

        # Another monitor in the old port does not take over the bay.
        broker.set_mock_outputs([self.LAPTOP, {**self.DESK, 'display_id': 'edid-projector'}])
        self.assertTrue(desk.parked_display)

        # The same monitor in a different port does.
        broker.set_mock_outputs([self.LAPTOP, {**self.DESK, 'name': 'DP-2'}])
        self.assertFalse(desk.parked_display)
        self.assertEqual((desk.output, desk.x, desk.y), ('DP-2', 2040, 1020))
        self.assertEqual(desk.wakeup_count, wakeups + 1)

        # Neighbors that no longer fit are pulled in without stacking.
        second = self._place(broker, 'DP-2', 2232, 1020)
        broker.set_mock_outputs([self.LAPTOP])
        broker.set_mock_outputs([self.LAPTOP, {**self.DESK, 'name': 'DP-2', 'width': 1920, 'height': 1080}])
        self.assertEqual((desk.x, desk.y), (1728, 804))
        self.assertLessEqual(second.x + 168, 1920)
        self.assertFalse(broker._collides(second.x, second.y, 'small', broker._occupied_rects('DP-2', exclude=second)))

        # Losing every display at once is sleep, not an undock.
        broker.set_mock_outputs([self.LAPTOP])
        broker.output_provider = lambda: []
        broker.refresh_outputs()
        self.assertFalse(laptop.parked_display)

    def test_20_only_parked_widgets_release_the_host_and_undo_keeps_the_bay(self) -> None:
        broker = self._bay_broker()
        desk = self._place(broker, 'DP-1', 2040, 1020)
        self.assertTrue(broker._should_keep_host_alive())
        broker.set_mock_outputs([self.LAPTOP])
        self.assertFalse(broker._should_keep_host_alive())
        broker.toggle_quick_peek()
        self.assertEqual(broker.snapshot_for_ui()['studio_mode'], 'installed')
        broker.remove_widget(desk.widget_id)
        self.assertTrue(broker.undo_remove_widget()['ok'])
        desk = broker._placed[desk.widget_id]
        self.assertEqual((desk.parked_display, desk.display_id, desk.x, desk.y), (True, 'edid-desk', 2040, 1020))
        broker.set_mock_outputs([self.LAPTOP, self.DESK])
        self.assertEqual((desk.parked_display, desk.x, desk.y), (False, 2040, 1020))

    def test_21_identical_monitors_keep_separate_bays(self) -> None:
        left = {**self.DESK, 'display_id': 'edid-twin'}
        right = {**left, 'name': 'DP-2'}
        broker = self._bay_broker(self.LAPTOP, left, right)
        self.assertEqual([o['label'] for o in broker.list_active_outputs()][1:],
                         ['Desk Monitor (DP-1)', 'Desk Monitor (DP-2)'])
        a, b = self._place(broker, 'DP-1', 24, 60), self._place(broker, 'DP-2', 24, 60)
        broker.set_mock_outputs([self.LAPTOP, left])
        self.assertEqual((a.parked_display, a.output, b.parked_display), (False, 'DP-1', True))
        broker.set_mock_outputs([self.LAPTOP, {**left, 'name': 'DP-10'}, {**right, 'name': 'DP-9'}])
        self.assertEqual((a.output, b.output), ('DP-9', 'DP-10'))

    def test_22_occlusion_is_per_display(self) -> None:
        window = {'id': 1, 'app_id': 'LumenEditor', 'output': 'eDP-1', 'maximized': True}
        desktop = SimpleNamespace(switcher=SimpleNamespace(live_windows=[window]))
        broker = self._bay_broker(desktop=desktop)
        laptop, desk = self._place(broker, 'eDP-1', 24, 60), self._place(broker, 'DP-1', 24, 60)
        broker.compute_occlusion()
        self.assertEqual((laptop.occluded, desk.occluded), (True, False))
        # Placement is relative to the usable area of the window's own display.
        window.update(output='DP-1', maximized=False, placement=[1, 2560, 1332, 0, 0, 800, 600])
        broker.compute_occlusion()
        self.assertEqual((laptop.occluded, desk.occluded), (False, True))

    def test_23_move_to_display_and_drop_on_display(self) -> None:
        broker = self._bay_broker()
        w = self._place(broker, 'eDP-1', 24, 60)
        taken = self._place(broker, 'DP-1')
        rpc = {'op': 'widget_set_output', 'widget_id': w.widget_id, 'output': 'DP-1'}
        result = broker._handle_client_op(rpc)
        self.assertEqual((result['ok'], w.output, w.display_id), (True, 'DP-1', 'edid-desk'))
        self.assertNotEqual((w.x, w.y), (taken.x, taken.y))
        self.assertFalse(broker._handle_client_op({**rpc, 'output': 'HDMI-A-9'})['ok'])
        self.assertEqual(w.output, 'DP-1')
        broker._handle_client_op({'op': 'widget_move', 'widget_id': w.widget_id, 'output': 'eDP-1', 'x': 9999, 'y': 60})
        self.assertEqual((w.output, w.display_id, w.x, w.y), ('eDP-1', 'edid-laptop', 1248, 60))

        # Bring Here adopts the display that shows the studio, or the primary one.
        broker.set_mock_outputs([self.LAPTOP])
        self.assertTrue(taken.parked_display)
        self.assertTrue(broker._handle_client_op({**rpc, 'widget_id': taken.widget_id, 'output': ''})['ok'])
        self.assertEqual((taken.parked_display, taken.display_id), (False, 'edid-laptop'))
        broker.set_mock_outputs([self.LAPTOP, self.DESK])
        self.assertEqual(taken.output, 'eDP-1')

        folder = broker.home_dir / 'Projects'
        folder.mkdir()
        dropped = broker._handle_client_op({'op': 'drop_bind', 'paths': [str(folder)], 'output': 'DP-1'})
        self.assertEqual((dropped['output'], dropped['display_id']), ('DP-1', 'edid-desk'))
        pinned = broker._handle_client_op({'op': 'pin_object', 'kind': 'note', 'title': 'A', 'text': 'B', 'output': 'DP-1'})
        self.assertEqual(pinned['output'], 'DP-1')
        self.assertNotEqual((dropped['x'], dropped['y']), (pinned['x'], pinned['y']))

    def test_24_registry_upgrade_and_headless_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            options = {'widgets_dir': root / 'widgets', 'runtime_dir': root / 'run', 'out_dir': root / 'out'}
            broker = widgets.WidgetBroker(**options)
            self.addCleanup(broker.shutdown)
            self.assertEqual([(o['name'], o['width'], o['height']) for o in broker.list_active_outputs()], [('', 1440, 900)])
            wids = [self._place(broker, '', 24, 60 + i * 192).widget_id for i in range(3)]
            broker.shutdown()

            # Records written before 0.12 have no display_id and usually an empty output.
            path = root / 'widgets' / 'registry.json'
            registry = json.loads(path.read_text(encoding='utf-8'))
            for record, output in zip(registry['widgets'], ('', 'DP-1', 'DP-7')):
                record.pop('display_id')
                record['output'] = output
            registry['widgets'][1]['x'] = 2040
            path.write_text(json.dumps(registry), encoding='utf-8')
            broker = widgets.WidgetBroker(**options)
            self.addCleanup(broker.shutdown)
            legacy, desk, gone = (broker._placed[wid] for wid in wids)
            # Without a real inventory nothing parks, moves or changes identity.
            self.assertEqual([(w.parked_display, w.display_id) for w in (legacy, desk, gone)], [(False, '')] * 3)
            self.assertEqual(desk.x, 2040)
            # Connector names alone bind bays but give no size to clamp against.
            broker._handle_client_op({'op': 'hello', 'outputs': ['eDP-1', 'DP-1']})
            self.assertEqual((legacy.output, legacy.display_id), ('eDP-1', 'connector:eDP-1'))
            self.assertEqual((desk.x, gone.parked_display), (2040, True))
            broker.set_mock_outputs([self.LAPTOP, self.DESK])
            self.assertEqual((legacy.display_id, desk.display_id), ('edid-laptop', 'edid-desk'))
            saved = {r['widget_id']: r for r in json.loads(path.read_text(encoding='utf-8'))['widgets']}
            self.assertEqual((saved[wids[1]]['output'], saved[wids[1]]['display_id']), ('DP-1', 'edid-desk'))
            self.assertEqual(saved[wids[2]]['output'], 'DP-7')
            self.assertNotIn('parked_display', saved[wids[2]])
            # A monitor whose EDID is briefly unreadable keeps its bay and identity.
            broker.set_mock_outputs([self.LAPTOP, {**self.DESK, 'display_id': ''}])
            self.assertEqual((desk.parked_display, desk.display_id), (False, 'edid-desk'))

    @unittest.skipIf(widgets.GLib is None, 'GLib is required')
    def test_25_live_inventory_comes_from_wlr_randr_and_is_cached(self) -> None:
        import displays
        mode = displays.DisplayMode(3840, 2160, 60, current=True)
        heads = [
            displays.DisplayOutput('DP-1', make='Dell', model='U2723QE', serial='7', modes=[mode], x=1440, scale_num=180),
            displays.DisplayOutput('eDP-1', make='BOE', model='NE140', modes=[displays.DisplayMode(1440, 900, 60, current=True)]),
            displays.DisplayOutput('HDMI-A-1', enabled=False, modes=[mode]),
        ]
        desktop = SimpleNamespace(views={})
        with patch.object(displays.WlrRandrBackend, 'query', return_value=heads) as query, \
                patch.object(widgets.WidgetBroker, '_watch_display_topology'):
            broker, _root = self._widget_broker(desktop)
            outputs = broker.list_active_outputs()
            for _ in range(5):
                broker.snapshot_for_ui()
                broker._on_minute_tick()
            broker._handle_client_op({'op': 'hello', 'outputs': ['DP-1', 'eDP-1']})
            query.assert_called_once()
            self.assertEqual([(o['name'], o['label'], o['width'], o['height'], o['primary']) for o in outputs],
                             [('eDP-1', 'Built-in Display', 1440, 900, True), ('DP-1', 'U2723QE', 2560, 1440, False)])
            self.assertEqual(outputs[1]['display_id'], displays.device_key(heads[0]))

            heads.pop(0)
            broker._handle_client_op({'op': 'outputs_changed', 'outputs': ['eDP-1']})
            context = widgets.GLib.MainContext.default()
            _wait_until(lambda: (context.iteration(False), len(broker.list_active_outputs()) == 1)[1], timeout=3, step=0.01)
            self.assertEqual(query.call_count, 2)


def _wait_until(predicate, timeout: float = 12.0, step: float = 0.1):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        last = predicate()
        if last:
            return last
        time.sleep(step)
    raise AssertionError(f'Timed out after {timeout}s waiting for condition (last={last!r})')


def _widget_rpc(sock_path: Path, op_payload: dict | None = None) -> dict:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(5.0)
        s.connect(str(sock_path))
        buf = b''
        while b'\n' not in buf:
            chunk = s.recv(65536)
            if not chunk:
                break
            buf += chunk
        initial = json.loads(buf.split(b'\n', 1)[0].decode('utf-8'))
        if op_payload is None:
            return initial
        s.sendall((json.dumps(op_payload) + '\n').encode('utf-8'))
        buf2 = b''
        deadline = time.monotonic() + 5.0
        while time.monotonic() < deadline:
            try:
                s.settimeout(0.35)
                chunk = s.recv(65536)
                if not chunk:
                    break
                buf2 += chunk
                while b'\n' in buf2:
                    line, buf2 = buf2.split(b'\n', 1)
                    if line.strip():
                        initial = json.loads(line.decode('utf-8'))
                        if initial.get('op') == 'state':
                            return initial
            except socket.timeout:
                break
        return initial


def _pgrep_widgets() -> list[int]:
    proc = subprocess.run(['pgrep', '-f', 'LumenWidgets.app/LumenWidgets'], capture_output=True, text=True, check=False)
    return [int(x) for x in proc.stdout.split() if x.strip().isdigit()]


def _grim(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(['grim', str(path)], check=True)
    assert path.is_file() and path.stat().st_size > 2000, f'Empty screenshot: {path}'


def _find_atspi_widgets_app():
    import gi
    gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi
    Atspi.init()
    desktop = Atspi.get_desktop(0)
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app and 'LumenWidgets' in (app.get_name() or ''):
            return app
    return None


def _collect_atspi_buttons(node, out: list) -> None:
    if node is None:
        return
    try:
        role = node.get_role_name()
        name = node.get_name() or ''
        if 'button' in (role or '').lower() and name:
            out.append((name, node))
        for i in range(node.get_child_count()):
            _collect_atspi_buttons(node.get_child_at_index(i), out)
    except Exception:
        pass


def run_wayland_integration(shell_ui: str, shots_dir: Path) -> None:
    out_dir = Path(os.environ['LUMEN_OUT'])
    run_dir = Path(os.environ['LUMEN_RUN'])
    sock_path = run_dir / 'lumen-widgets.sock'

    # Start the full LumenStep shell (`desktop/shell.py`)
    shell_proc = subprocess.Popen(
        ['/usr/bin/python3', '-Bu', '/desktop/shell.py'],
        stdout=open(out_dir / 'shell.log', 'w', encoding='utf-8'),
        stderr=subprocess.STDOUT,
    )
    try:
        _wait_until(lambda: (out_dir / 'ready').exists() and sock_path.exists(), timeout=20.0)
        time.sleep(0.5)

        # 1. Purposeful Lifetime at boot: 0 placed widgets -> 0 LumenWidgets processes!
        assert _pgrep_widgets() == [], f'Expected 0 LumenWidgets processes when idle, got {_pgrep_widgets()}'

        # 2. Place 3 rich widgets on the desktop (`Someone's Sky`, `Daily Check-In`, `Up Next`)
        for idx, (tid, sz, px, py) in enumerate([
            ('someones-sky', 'small', 1248, 60),
            ('daily-question', 'wide', 1056, 252),
            ('up-next-calendar', 'wide', 1056, 444),
        ]):
            item = next(c for c in widgets.builtin_catalog() if c['template_id'] == tid)
            _widget_rpc(sock_path, {'op': 'place_template', 'template_id': tid, 'customize_first': False})
            snap = _widget_rpc(sock_path)
            wid = snap['widgets'][-1]['widget_id']
            _widget_rpc(sock_path, {'op': 'widget_resize', 'widget_id': wid, 'size': sz})
            _widget_rpc(sock_path, {'op': 'widget_move', 'widget_id': wid, 'x': px, 'y': py})

        _wait_until(lambda: len(_pgrep_widgets()) == 1, timeout=10.0)
        time.sleep(1.0)

        # Minimize startup Editor window first so the desktop widgets and Dusk wallpaper are in full view!
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:LumenEditor'], check=False)
        time.sleep(0.5)

        if shell_ui == 'appkit':
            _grim(shots_dir / 'widgets-desktop-light.png')

        # 3. Verify Empty Wallpaper Right-Click Passthrough -> opens labwc `root-menu` with "Browse Widgets…"!
        subprocess.run(['wlrctl', 'pointer', 'move', '-10000', '-10000'], check=False)
        subprocess.run(['wlrctl', 'pointer', 'move', '120', '220'], check=True)
        subprocess.run(['wlrctl', 'pointer', 'click', 'right'], check=True)
        time.sleep(0.45)
        if shell_ui == 'appkit':
            _grim(shots_dir / 'widgets-wallpaper-menu.png')
        # Click first item ("Browse Widgets…") in labwc root-menu (relative offset +55, +16 from cursor)!
        subprocess.run(['wlrctl', 'pointer', 'move', '55', '16'], check=True)
        subprocess.run(['wlrctl', 'pointer', 'click', 'left'], check=True)

        # Verify Browse Widgets Studio opens!
        _wait_until(
            lambda: subprocess.run(
                ['wlrctl', 'toplevel', 'find', 'app_id:LumenWidgets'],
                capture_output=True, check=False,
            ).returncode == 0,
            timeout=10.0,
        )
        time.sleep(0.7)
        if shell_ui == 'appkit':
            _grim(shots_dir / 'widgets-studio-browse.png')

        # 4. Switch to "Create My Widget" Studio, generate a custom widget & capture!
        _widget_rpc(sock_path, {
            'op': 'draft_prompt',
            'prompt': 'Show me the next soccer game for Arsenal',
            'refine': False,
        })
        time.sleep(0.6)
        if shell_ui == 'appkit':
            _grim(shots_dir / 'widgets-studio-create-light.png')

        # Switch to Dark mode, flip theplaced Daily Check-In widget to show Back-Face Provenance + LMForm!
        subprocess.run(['/usr/bin/lumen', 'theme', 'dark'], check=True)
        snap_now = _widget_rpc(sock_path)
        habit_id = snap_now['widgets'][1]['widget_id']
        _widget_rpc(sock_path, {'op': 'widget_flip', 'widget_id': habit_id})
        time.sleep(0.8)
        if shell_ui == 'appkit':
            _grim(shots_dir / 'widgets-studio-create-dark.png')

        # Close Studio to capture clean Dark desktop with flipped provenance back face + front cards!
        _widget_rpc(sock_path, {'op': 'studio_close'})
        time.sleep(0.7)
        if shell_ui == 'appkit':
            _grim(shots_dir / 'widgets-desktop-dark-flipped.png')
        _widget_rpc(sock_path, {'op': 'widget_flip', 'widget_id': habit_id})

        # 5. Crash / SIGKILL Isolation: kill -9 LumenWidgets -> shell stays healthy!
        pids = _pgrep_widgets()
        assert len(pids) == 1
        os.kill(pids[0], signal.SIGKILL)
        time.sleep(0.4)
        assert shell_proc.poll() is None, 'LumenShell died when LumenWidgets received SIGKILL!'
        # Re-open Quick Peek or trigger publish so host respawns cleanly with saved widgets intact
        subprocess.run(['/usr/lib/lumenstep/show-notifications', 'widgets-peek'], check=True)
        _wait_until(lambda: len(_pgrep_widgets()) == 1, timeout=10.0)
        _widget_rpc(sock_path, {'op': 'peek_close'})
        time.sleep(0.5)

        # 6. Restore & maximize LumenEditor -> verify 10-Second 0.0 Wakeup Occlusion Freeze!
        have_editor = subprocess.run(
            ['wlrctl', 'toplevel', 'find', 'app_id:LumenEditor'],
            capture_output=True, check=False,
        ).returncode == 0
        editor_proc = None
        if not have_editor:
            editor_proc = subprocess.Popen(
                ['/opt/LumenEditor.app/LumenEditor', '-GSBackend', 'libgnustep-wayland', '-GSTheme', '/work/build/Lumen.theme'],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            _wait_until(
                lambda: subprocess.run(
                    ['wlrctl', 'toplevel', 'find', 'app_id:LumenEditor'],
                    capture_output=True, check=False,
                ).returncode == 0,
                timeout=12.0,
            )
        try:
            subprocess.run(['wlrctl', 'toplevel', 'unminimize', 'app_id:LumenEditor'], check=False)
            subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenEditor'], check=False)
            subprocess.run(['wlrctl', 'toplevel', 'maximize', 'app_id:LumenEditor'], check=True)
            _wait_until(
                lambda: all(w['occluded'] for w in _widget_rpc(sock_path)['widgets']),
                timeout=8.0,
            )

            before_snap = _widget_rpc(sock_path)
            before_wakeups = sum(w['wakeup_count'] for w in before_snap['widgets'])
            before_commits = before_snap['commit_serial']

            # Measure exact wakeups and commits over a full 10-second occluded window!
            time.sleep(10.2)

            after_snap = _widget_rpc(sock_path)
            after_wakeups = sum(w['wakeup_count'] for w in after_snap['widgets'])
            after_commits = after_snap['commit_serial']
            assert after_wakeups == before_wakeups, (
                f'Expected 0 wakeups while occluded over 10s, got {after_wakeups - before_wakeups}'
            )
            assert after_commits == before_commits, (
                f'Expected 0 surface commits while occluded over 10s, got {after_commits - before_commits}'
            )

            # 7. Super+W Quick Peek over maximized Editor + Live AT-SPI Screen-Reader Action Dispatch!
            subprocess.run(['/usr/bin/lumen', 'theme', 'light'], check=True)
            subprocess.run(['/usr/lib/lumenstep/show-notifications', 'widgets-peek'], check=True)
            _wait_until(lambda: _widget_rpc(sock_path)['quick_peek'] is True, timeout=6.0)
            time.sleep(0.8)
            if shell_ui == 'appkit':
                _grim(shots_dir / 'widgets-quick-peek.png')

            app_node = _wait_until(_find_atspi_widgets_app, timeout=8.0)
            buttons: list = []
            _collect_atspi_buttons(app_node, buttons)
            btn_names = [n for n, _ in buttons]
            assert any('+1' in n for n in btn_names), f'Expected +1 button in AT-SPI tree, found {btn_names}'
            plus_btn = next(node for name, node in buttons if '+1' in name)
            act_iface = plus_btn.get_action_iface()
            assert act_iface is not None and act_iface.do_action(0)
            time.sleep(0.4)

            _widget_rpc(sock_path, {'op': 'peek_close'})
        finally:
            if editor_proc is not None:
                editor_proc.terminate()
            else:
                subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:LumenEditor'], check=False)

        # 7b. Structured Keep on Desktop pin_object, .lumenwidget Export/Import,
        #     desktop_enabled toggle, and System Settings -> Desktop & Dock verification!
        _widget_rpc(sock_path, {
            'op': 'pin_object',
            'kind': 'note',
            'title': 'Sprint Checklist',
            'text': '1. Ship Desktop Widgets\n2. Verify Debian packages',
        })
        _wait_until(lambda: len(_widget_rpc(sock_path)['widgets']) >= 4, timeout=6.0)
        first_wid = _widget_rpc(sock_path)['widgets'][0]['widget_id']
        exported_bundle = Path('/tmp/exported-up-next.lumenwidget')
        _widget_rpc(sock_path, {'op': 'widget_export', 'widget_id': first_wid, 'dest_path': str(exported_bundle)})
        _wait_until(lambda: exported_bundle.is_file(), timeout=4.0)
        subprocess.run(['/usr/lib/lumenstep/show-notifications', 'widgets', str(exported_bundle)], check=True)
        _wait_until(lambda: _widget_rpc(sock_path)['studio_open'] is True, timeout=6.0)
        _widget_rpc(sock_path, {'op': 'studio_close'})

        _widget_rpc(sock_path, {'op': 'set_desktop_enabled', 'enabled': False})
        _wait_until(lambda: _widget_rpc(sock_path)['desktop_enabled'] is False, timeout=4.0)
        assert all(not w['visible'] for w in _widget_rpc(sock_path)['widgets'])
        _widget_rpc(sock_path, {'op': 'set_desktop_enabled', 'enabled': True})
        _wait_until(lambda: _widget_rpc(sock_path)['desktop_enabled'] is True, timeout=4.0)

        if shell_ui == 'appkit':
            Path('/out/show-settings').write_text('desktop\n', encoding='utf-8')
            _wait_until(
                lambda: subprocess.run(
                    ['wlrctl', 'toplevel', 'find', 'app_id:LumenSettings'],
                    capture_output=True, check=False,
                ).returncode == 0,
                timeout=12.0,
            )
            time.sleep(0.9)
            _grim(shots_dir / 'widgets-settings-desktop-dock.png')
            subprocess.run(['wlrctl', 'toplevel', 'close', 'app_id:LumenSettings'], check=False)
            time.sleep(0.4)

        # 8. Purposeful Lifetime on removal: remove all widgets -> LumenWidgets exits (0 processes)!
        final_snap = _widget_rpc(sock_path)
        for wm in final_snap['widgets']:
            _widget_rpc(sock_path, {'op': 'widget_remove', 'widget_id': wm['widget_id']})
        _wait_until(lambda: _pgrep_widgets() == [], timeout=8.0)

        # 8b. Phase 3 Live Wayland Verification: Now Playing (MPRIS2), Paired Phone (Continuity)
        #     & Direct Wallpaper Drag-to-Pin Drop Zone!
        (run_dir / 'lumen-mpris-test.json').write_text(json.dumps({
            'title': 'Blue in Green',
            'artist': 'Miles Davis',
            'album': 'Kind of Blue',
            'playing': True,
            'progress': 44,
        }), encoding='utf-8')
        (run_dir / 'lumen-continuity-widget-test.json').write_text(json.dumps({
            'device_id': 'pixel-9-pro',
            'device': 'Pixel 9',
            'battery': 88,
            'status': 'Connected · 5G',
            'hotspot_active': False,
            'recent_file': 'IMG_4821.jpg',
        }), encoding='utf-8')
        _widget_rpc(sock_path, {'op': 'place_template', 'template_id': 'now-playing', 'customize_first': False})
        _widget_rpc(sock_path, {'op': 'place_template', 'template_id': 'continuity-phone', 'customize_first': False})
        _wait_until(lambda: len(_pgrep_widgets()) == 1, timeout=8.0)
        p3_snap = _widget_rpc(sock_path)
        np_wid = next(w['widget_id'] for w in p3_snap['widgets'] if 'Playing' in w['name'])
        phone_wid = next(w['widget_id'] for w in p3_snap['widgets'] if 'Phone' in w['name'] or 'Pixel' in json.dumps(w))
        _widget_rpc(sock_path, {'op': 'widget_resize', 'widget_id': np_wid, 'size': 'wide'})
        _widget_rpc(sock_path, {'op': 'widget_move', 'widget_id': np_wid, 'x': 1056, 'y': 60})
        _widget_rpc(sock_path, {'op': 'widget_resize', 'widget_id': phone_wid, 'size': 'large'})
        _widget_rpc(sock_path, {'op': 'widget_move', 'widget_id': phone_wid, 'x': 1056, 'y': 252})
        _widget_rpc(sock_path, {'op': 'wallpaper_drop_wake', 'active': True, 'paths': ['/desktop/FieldNotes.md']})
        _wait_until(lambda: _widget_rpc(sock_path)['wallpaper_drop_active'] is True, timeout=4.0)
        time.sleep(0.8)
        if shell_ui == 'appkit':
            _grim(shots_dir / 'widgets-phase3-media-continuity-drop.png')
        _widget_rpc(sock_path, {'op': 'wallpaper_drop_wake', 'active': False})
        _wait_until(lambda: _widget_rpc(sock_path)['wallpaper_drop_active'] is False, timeout=4.0)
        for wm in _widget_rpc(sock_path)['widgets']:
            _widget_rpc(sock_path, {'op': 'widget_remove', 'widget_id': wm['widget_id']})
        _wait_until(lambda: _pgrep_widgets() == [], timeout=8.0)

        # 2x Fractional/HiDPI Output Verification on AppKit
        if shell_ui == 'appkit':
            subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '2240x1400', '--scale', '2'], check=True)
            _widget_rpc(sock_path, {'op': 'place_template', 'template_id': 'someones-sky', 'customize_first': False})
            _widget_rpc(sock_path, {'op': 'place_template', 'template_id': 'daily-question', 'customize_first': False})
            _wait_until(lambda: len(_pgrep_widgets()) == 1, timeout=8.0)
            time.sleep(1.0)
            _grim(shots_dir / 'widgets-desktop-2x.png')

    finally:
        shell_proc.terminate()
        try:
            shell_proc.wait(timeout=5.0)
        except subprocess.TimeoutExpired:
            shell_proc.kill()


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'unit'
    if mode == 'unit':
        if len(sys.argv) > 2:
            WidgetArchitectureUnitTests.shots_dir = Path(sys.argv[2])
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(WidgetArchitectureUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    elif mode == 'wayland':
        ui = sys.argv[2] if len(sys.argv) > 2 else 'appkit'
        sdir = Path(sys.argv[3]) if len(sys.argv) > 3 else Path('/tmp')
        run_wayland_integration(ui, sdir)
    else:
        raise SystemExit(f'Unknown test mode: {mode}')
