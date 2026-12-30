# SPDX-License-Identifier: GPL-2.0-or-later
"""Comprehensive unit, security, sandbox, MCP and headless Wayland tests for Desktop Widgets."""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
import io
import json
import math
import os
from pathlib import Path
import plistlib
import resource
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError, URLError
from urllib.parse import urlparse

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit']))

import clock_format
import lumen_mcp
import my_place
import widget_author
import widget_producers
import widget_registry
import widget_secrets
import widget_weather
import widgets


class WidgetArchitectureUnitTests(unittest.TestCase):
    shots_dir: Path | None = None

    def setUp(self) -> None:
        self._old_no_spawn = os.environ.get('LUMEN_WIDGETS_NO_SPAWN')
        self._old_sync = os.environ.get('LUMEN_WIDGETS_SYNC_PROVIDERS')
        os.environ['LUMEN_WIDGETS_NO_SPAWN'] = '1'
        os.environ['LUMEN_WIDGETS_SYNC_PROVIDERS'] = '1'
        self.enterContext(patch.object(clock_format, '_session_mode', '24h'))
        # My place lives in memory here. No test reads or writes the place of whoever runs it.
        self.enterContext(patch.object(my_place, '_session_place', None))

    def tearDown(self) -> None:
        for key, prev in (
            ('LUMEN_WIDGETS_NO_SPAWN', self._old_no_spawn),
            ('LUMEN_WIDGETS_SYNC_PROVIDERS', self._old_sync),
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
            self.assertEqual(res['cell_count'], 16)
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

    def test_04_hermetic_bwrap_hides_disposable_home(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            marker = root / 'fixture-home' / '.ssh' / 'sample'
            marker.parent.mkdir(parents=True)
            marker.write_text('sandbox fixture', encoding='utf-8')
            home_probe = root / 'read_home.py'
            home_probe.write_text(
                "import os\n"
                "def load(ctx):\n"
                f"    return {{'visible': os.path.exists({str(marker)!r}), 'home': os.environ.get('HOME')}}\n",
                encoding='utf-8',
            )
            res = widgets.run_python_provider(home_probe, {})
            self.assertEqual(res['data'], {'visible': False, 'home': '/home/sandbox'})

    def test_04_hermetic_bwrap_sandbox_adversarial_probes(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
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
                bnd_py, src_py = _counter_widget()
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
                ephemeral = json.loads(json.dumps(next(c for c in widgets.builtin_catalog() if c['template_id'] == 'milestone-countdown')['bundle']))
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
                cal_bundle = next(c for c in widgets.builtin_catalog() if c['template_id'] == 'up-next-calendar')['bundle']  # requests calendar.next grant!
                with self.assertRaises(PermissionError):
                    ctrl.execute_tool('widgets_install', {'bundle': cal_bundle}, session_token=tok_unattended)

                # With an interactive permission_requester that declines -> still denied!
                tok_deny = ctrl.register_session(
                    thread_id='t-deny',
                    mode_getter=lambda: 'full_access',
                    permission_requester=lambda **kw: (prompts_seen.append(kw['tool_name'].split()[0]), False)[1],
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
                    self.assertEqual(result['validation']['cell_count'], 16)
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
            self.assertTrue(_wait_until(lambda: len(broker._draft_undo) == 1, timeout=1, step=0.02))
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
        self.assertEqual(res['cell_count'], 16)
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
        surface = cairo.ImageSurface(cairo.FORMAT_RGB24, 560, 360)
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
        for width in range(44, 201, 4):
            for unit in ('', 'used'):
                for fraction, digits in ((1.0, 3), (0.78, 2), (0.05, 1)):
                    node = widgets._resolve_gauge({'fraction': fraction, 'unit': unit},
                                                  {'x': 0, 'y': 0, 'w': width, 'h': 232}, {})
                    self.assertEqual(node['value'], node['fullValue'], width)
                    ctx.select_font_face(widgets.optical_family(node['valueFontSize']), cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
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
            for left, width in ((24, 168), (216, 360), (600, 360), (984, 552)):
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
                ctx.select_font_face(widgets.optical_family(size), cairo.FONT_SLANT_NORMAL, weight)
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
                ('Savings line chart', 'sparkline', 'line', 'none'),
                ('Track my portfolio trend', 'sparkline', 'area', 'none'),
                ('Daily habit bar chart', 'sparkline', 'bars', 'habit.checkin'),
            ):
                res = broker.generate_studio_draft(prompt)
                self.assertTrue(res['ok'] and res['validation']['valid'], (prompt, res))
                self.assertEqual(res['validation']['cell_count'], 16)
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
        self.assertEqual(widgets.synthesize_widget_locally('Daylight in Chicago')[0]['name'], 'Chicago Sky')
        self.assertEqual(widgets.local_topics('Tide times for my city'), [])
        self.assertEqual(widgets.local_topics('Stripe payouts this week'), [])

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
                self.assertEqual(row['provenance']['network'], 'Does not use the internet.')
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
            snapshot = {'windows': [{'app_id': 'LumenEditor'}], 'workspace_name': 'Workspace 2', 'saved_label': 'Saved 09:12'}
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
            self.assertIn('Workspace 2', broker._placed[saved].last_good_data['summary'])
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

        first = next(c['bundle'] for c in widgets.builtin_catalog())
        broker.load_into_studio_draft(first, None)
        editor['output'] = 'eDP-1'
        self.assertEqual(commit().output, 'eDP-1')
        self.assertTrue(broker.snapshot_for_ui()['draft']['empty'], 'an added draft leaves Create empty')
        broker.load_into_studio_draft(first, None)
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
        self.assertEqual(result['validation']['cell_count'], 16)
        self.assertEqual(result['size'], 'wide')
        return result['widget_id'], broker._placed[result['widget_id']]

    def test_38_producer_bundles_validate_and_need_an_explicit_grant(self) -> None:
        for kind, source in widget_producers.KIND_SOURCES.items():
            with self.subTest(kind=kind):
                bundle = widget_producers.build_bundle(kind)
                result = widgets.validate_widget_bundle(bundle)
                self.assertTrue(result['valid'], result['errors'])
                self.assertEqual(result['cell_count'], 16)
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

    def test_48a_a_small_card_drops_the_unit_before_it_cuts_a_word(self) -> None:
        habit = next(i['bundle'] for i in widgets.builtin_catalog() if i['template_id'] == 'daily-question')
        def number(size, count):
            tree = widgets.solve_widget_layout(habit, size, {**habit['sample'], 'count': count})['tree']
            return next(n for row in tree['children'] if row['type'] == 'row' for n in row['children'] if n['type'] == 'number')
        self.assertEqual((number('small', 0)['text'], number('small', 0)['fullText']), ('0', '0 blocks'))
        self.assertEqual(number('medium', 3)['text'], '3 blocks')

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
        bundle, source = _counter_widget()
        script = broker.install_widget(bundle, source_py=source)['widget_id']
        broker.load_into_studio_draft(next(c for c in widgets.builtin_catalog() if c['template_id'] == 'up-next-calendar')['bundle'], None)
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
        _wait_until(lambda: broker._placed[wid].last_good_data, timeout=5, step=0.01)
        self.assertEqual(broker._placed[wid].last_good_data['title'], 'Planning')
        broker.desktop = None

    def test_45b_nothing_a_widget_waits_for_holds_up_the_shell(self) -> None:
        """The keyring waits for a person, a player can hang, and Mail or Calendar can sit on a slow disk."""
        class Locked(widget_secrets.MemoryStore):
            may_wait = True

            def put(self, *args, **options):
                threads.append(threading.current_thread())
                release.wait(5)
                if refuse:
                    raise widget_secrets.SecretError(widget_secrets.LOCKED)
                super().put(*args, **options)

            def drop(self, widget_id):
                threads.append(threading.current_thread())
                super().drop(widget_id)

        bundle = {'widget': 1, 'name': 'Sky', 'private': False, 'sizes': ['small'], 'empty': 'None', 'sample': {'t': '1'},
                  'source': {'type': 'python', 'file': 'source.py', 'hosts': ['api.sky.example']},
                  'grants': {'hosts': ['api.sky.example']},
                  'settings': {'api_key': {'type': 'secret', 'label': 'API key', 'host': 'api.sky.example'}},
                  'view': {'type': 'column', 'children': [{'type': 'text', 'text': '$t'}]}}
        release, threads, idle, refuse = threading.Event(), [], [], False
        broker, _root = self._widget_broker()
        broker.secrets = Locked()
        placed = broker.install_widget(bundle, source_py='def render(ctx):\n    return {"t": "1"}\n')
        self.assertTrue(placed['ok'], placed)
        wid = placed['widget_id']
        others = [self._install_template(broker, name) for name in ('up-next-calendar', 'mail-peek', 'now-playing')]

        def settle():
            _wait_until(lambda: idle, timeout=5, step=0.01)
            while idle:
                call, args = idle.pop(0)
                call(*args)

        def slow(*_args, **_kwargs):
            threads.append(threading.current_thread())
            release.wait(5)

        broker.desktop = SimpleNamespace(settings=None)
        try:
            with patch.dict(os.environ, {'LUMEN_WIDGETS_SYNC_PROVIDERS': '0'}), \
                    patch.object(widgets.GLib, 'idle_add', lambda call, *args: idle.append((call, args))), \
                    patch.object(widgets.clock_calendar, 'read_local_events_in_range', side_effect=slow, return_value=[]), \
                    patch.object(widgets.clock_calendar, 'fetch_online_events_in_range', return_value=[]), \
                    patch.object(broker, 'read_local_mail_peek', side_effect=slow), \
                    patch.object(broker, '_perform_mpris_action', side_effect=slow), \
                    patch.object(broker, '_resolve_media_mpris', side_effect=slow), \
                    patch.object(broker, '_run_live_source_async'), patch.object(broker, 'publish_state'):
                began = time.monotonic()
                broker._handle_client_op({'op': 'widget_setting', 'widget_id': wid, 'key': 'api_key', 'value': 'k3y'})
                for other in others:
                    broker._refresh_widget(broker._placed[other], reason='install')
                broker.perform_widget_action(others[-1], 'media.next')
                self.assertFalse(broker.secrets.known(wid, 'api_key', 'api.sky.example'))
                self.assertLess(time.monotonic() - began, 1.0)
                release.set()
                _wait_until(lambda: len(threads) >= 5 and broker.secrets.known(wid, 'api_key', 'api.sky.example'),
                            timeout=5, step=0.01)
                settle()
                self.assertNotIn(threading.main_thread(), threads)
                self.assertEqual(broker.secrets.get(wid, 'api_key', 'api.sky.example'), 'k3y')

                # Removed, the key goes too. Undo in a hurry still brings back both.
                broker.remove_widget(wid)
                broker.undo_remove_widget()
                _wait_until(lambda: broker.secrets.known(wid, 'api_key', 'api.sky.example') and len(idle) > 1,
                            timeout=5, step=0.01)
                settle()
                self.assertIn(wid, broker._placed)

                # A keyring that stays locked costs the key, not the widget.
                broker.remove_widget(wid)
                _wait_until(lambda: idle, timeout=5, step=0.01)
                refuse = True
                broker.undo_remove_widget()
                _wait_until(lambda: len(idle) > 1, timeout=5, step=0.01)
                settle()
                self.assertEqual(broker._placed[wid].last_error, widget_secrets.LOCKED)
        finally:
            broker.desktop = None
            release.set()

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
                _wait_until(lambda: not context.iteration(False) and event.called, timeout=5, step=0.01)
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

    # ---- weather, live sources and Create My Widget ------------------------

    @staticmethod
    def _weather_service(calls: list[str], failure: list[Exception] | None = None):
        """Canned Open-Meteo answers: two towns called Springfield, as the real service returns."""
        def fetch(_fetcher, url, hosts):
            calls.append(url)
            if failure:
                raise failure[0]
            host = urlparse(url).hostname
            assert host in hosts, (host, hosts)
            if host == widget_weather.GEOCODING_HOST:
                return json.dumps({} if 'name=Nowhere' in url else _SPRINGFIELDS)
            return json.dumps(_FORECAST)
        return fetch

    def test_52_weather_reads_the_place_the_owner_names(self) -> None:
        calls: list[str] = []
        failure: list[Exception] = []
        self.enterContext(patch.object(widgets.WidgetHttpFetcher, 'fetch', self._weather_service(calls, failure)))
        broker, _root = self._widget_broker()
        bundle = widget_weather.bundle('Springfield, IL', 'fahrenheit')
        self.assertTrue(widgets.validate_widget_bundle(bundle)['valid'])
        wid = broker.install_widget(bundle, size='wide')['widget_id']
        w = broker._placed[wid]
        data = w.last_good_data
        self.assertEqual((data['location'], data['region']), ('Springfield', 'Illinois, United States'))
        self.assertEqual((data['temp'], data['condition'], data['icon']), ('72°', 'Partly cloudy', 'cloud-sun'))
        self.assertEqual(data['later'][0], {'title': 'Thu', 'detail': '70° 58°', 'icon': 'rain', 'summary': 'Light rain'})
        self.assertIn('latitude=39.8', calls[-1])
        self.assertIn('temperature_unit=fahrenheit', calls[-1])
        self.assertEqual(len(calls), 2)

        # The place is looked up once. A later refresh reads only the forecast.
        broker._refresh_widget(w, reason='retry')
        self.assertEqual([urlparse(url).hostname for url in calls[2:]], [widget_weather.FORECAST_HOST])

        # Nothing passive reads again until the interval has passed.
        for reason in ('minute_tick', 'revealed', 'quick_peek'):
            broker._refresh_widget(w, reason=reason)
        self.assertEqual(len(calls), 3)
        w.last_attempt_ts -= widget_weather.REFRESH_SECONDS + 1
        self.assertTrue(broker._widget_uses_clock(w))
        broker._refresh_widget(w, reason='minute_tick')
        self.assertEqual(len(calls), 4)

        # Offline keeps the last reading and tries again sooner.
        failure.append(URLError('no route'))
        w.last_attempt_ts -= widget_weather.REFRESH_SECONDS + 1
        broker._refresh_widget(w, reason='minute_tick')
        self.assertTrue(w.last_fetch_offline)
        self.assertEqual(w.last_good_data['temp'], '72°')
        w.last_attempt_ts -= widgets.REFRESH_RETRY_SECONDS + 1
        self.assertTrue(broker._refresh_due(w))
        failure.clear()

        def face(widget_id: str) -> str:
            row = next(r for r in broker.snapshot_for_ui()['widgets'] if r['widget_id'] == widget_id)
            return json.dumps(row['tree'], ensure_ascii=False)

        # A place nobody can find is said on the card. Sample readings never stand in for live ones.
        broker._handle_client_op({'op': 'widget_setting', 'widget_id': wid, 'key': 'location', 'value': 'Nowhere'})
        self.assertIsNone(w.last_good_data)
        self.assertIn('Couldn’t find “Nowhere”', face(wid))
        failure.append(URLError('no route'))
        fresh = broker.install_widget(widget_weather.bundle('Springfield'), size='small')['widget_id']
        self.assertIn('Waiting for a connection.', face(fresh))
        self.assertNotIn(widget_weather.sample()['temp'], face(fresh))
        failure.clear()
        unset = broker.install_widget(widget_weather.bundle(), size='small')['widget_id']
        self.assertIn(widget_weather.EMPTY, face(unset))

        origin = broker.snapshot_for_ui()['widgets'][0]['provenance']
        self.assertIn('Open-Meteo', origin['reads'])
        self.assertIn('every 30 min', origin['wakes'])
        self.assertIn(widget_weather.FORECAST_HOST, origin['network'])

        # A forecast names the owner's town, so a presentation hides the card.
        broker.set_presentation_hidden(True)
        self.assertFalse(any(w['visible'] for w in broker.snapshot_for_ui()['widgets']))
        broker.set_presentation_hidden(False)
        self.assertTrue(all(w['visible'] for w in broker.snapshot_for_ui()['widgets']))

        # Its two hosts are part of the review, so a bundle cannot leave them out.
        hidden = widget_weather.bundle('Springfield')
        hidden['grants'] = {}
        self.assertFalse(widgets.validate_widget_bundle(hidden)['valid'])

    def test_53_weather_places_units_and_request_wording(self) -> None:
        for prompt, place in (
            ('weather and forecast for Cedar Falls, IA', 'Cedar Falls, IA'),
            ('Show the current weather and a five-day forecast for my city', ''),
            ("a weather widget for my location, I'm in Cedar Falls, Iowa", 'Cedar Falls, Iowa'),
            ('Lisbon weather', 'Lisbon'),
            ('What is the weather in St. Louis, MO this week', 'St. Louis, MO'),
            ('I would like a weather widget that shows me the current weather and forecast for an area', ''),
            ('Make me a weather widget', ''),
            ('New York weather with wind', 'New York'),
            ('A weather widget with the forecast', ''),
            ('the weather', ''),
            ("Today's forecast", ''),
            ('A 5-day forecast for the week', ''),
            ('The Hague weather', 'The Hague'),
            ('weather for the weekend in Lisbon', 'Lisbon'),
            ('weather in the UK', 'the UK'),
        ):
            self.assertEqual(widget_weather.place_from_prompt(prompt), place, prompt)
        for reply, place in (('Cedar Falls, IA', 'Cedar Falls, IA'), ('chicago', 'Chicago'), ('set it to Lisbon', 'Lisbon'),
                             ('The Hague', 'The Hague'), ('change the font', ''), ('make it blue', ''), ('no', ''), ('the', ''),
                             ('a new one', '')):
            self.assertEqual(widget_weather.bare_place(reply), place, reply)
        self.assertEqual(widget_weather.split_place('Cedar Falls, IA'), ('Cedar Falls', ['ia']))
        iowa = {'name': 'Cedar Falls', 'admin1': 'Iowa', 'country_code': 'US', 'latitude': 42.5, 'longitude': -92.4}
        other = {'name': 'Cedar Falls', 'admin1': 'Wisconsin', 'country_code': 'US', 'latitude': 44.9, 'longitude': -91.9}
        self.assertIs(widget_weather.pick_place([other, iowa], ['ia']), iowa)
        self.assertIs(widget_weather.pick_place([other, iowa], []), other)
        self.assertIsNone(widget_weather.pick_place([other], ['fl']))
        self.assertEqual(widget_weather.default_units({'LANG': 'en_US.UTF-8'}), 'fahrenheit')
        self.assertEqual(widget_weather.default_units({'LANG': 'pt_PT.UTF-8'}), 'celsius')
        self.assertEqual(widget_weather.units_from_prompt('weather in Oslo in celsius'), 'celsius')
        self.assertEqual(widget_weather.condition(95, True), ('Thunderstorm', 'storm'))
        self.assertEqual(widget_weather.condition(0, False)[1], 'moon')
        # Every condition has a drawing, and the host falls back for a name it does not know.
        self.assertLessEqual(widget_weather.SYMBOLS, set(widget_weather.GLYPHS))
        self.assertLessEqual(widget_weather.SYMBOLS, widgets.ALLOWED_SYMBOLS)

    def test_54_nodes_for_some_sizes_bound_symbols_and_row_icons(self) -> None:
        bundle = widget_weather.bundle('Lisbon')
        data = widget_weather.sample('Lisbon')

        def kinds(size: str, node: dict | None = None) -> list[str]:
            node = node or widgets.solve_widget_layout(bundle, size, data)['tree']
            return [node['type']] + [kind for child in node.get('children', []) for kind in kinds(size, child)]

        self.assertNotIn('list', kinds('small'))
        self.assertEqual(kinds('wide').count('list'), 1)
        self.assertEqual(kinds('large').count('list'), 1)

        def find(node: dict, kind: str) -> dict | None:
            if node['type'] == kind:
                return node
            return next((hit for child in node.get('children', []) if (hit := find(child, kind))), None)

        tree = widgets.solve_widget_layout(bundle, 'large', data)['tree']
        symbol = find(tree, 'symbol')
        self.assertEqual(symbol['name'], data['icon'])
        self.assertEqual(symbol['glyph'], widget_weather.GLYPHS[data['icon']])
        rows = find(tree, 'list')['rows']
        self.assertEqual(len(rows), 5)
        self.assertTrue(all(row['glyph'] for row in rows))
        # A name the data did not supply draws the fallback, never nothing.
        tree = widgets.solve_widget_layout(bundle, 'small', {**data, 'icon': 'volcano'})['tree']
        self.assertEqual(find(tree, 'symbol')['name'], widgets.FALLBACK_SYMBOL)
        bad = widget_weather.bundle('Lisbon')
        bad['view']['children'][1]['sizes'] = ['huge']
        self.assertFalse(widgets.validate_widget_bundle(bad)['valid'])
        bad['view']['children'][1]['sizes'] = ['large']
        bad['source']['refresh_seconds'] = 5
        self.assertFalse(widgets.validate_widget_bundle(bad)['valid'])

    def _draft(self, broker: widgets.WidgetBroker) -> dict:
        return broker.snapshot_for_ui()['draft']

    def test_55_create_starts_empty_and_never_invents_a_widget(self) -> None:
        calls: list[str] = []
        self.enterContext(patch.object(widgets.WidgetHttpFetcher, 'fetch', self._weather_service(calls)))
        broker, _root = self._widget_broker()
        broker.show_studio('create')
        draft = self._draft(broker)
        self.assertTrue(draft['empty'])
        self.assertNotIn('tree', draft)
        self.assertEqual((draft['agent'], draft['working'], draft['messages']), ('', False, []))
        self.assertEqual([idea['label'] for idea in draft['ideas']], ['Weather', 'Countdown', 'Water tracker', 'This computer'])
        for idea in draft['ideas']:     # every idea offered without an assistant is one this desktop can make
            self.assertEqual(len(widgets.local_topics(idea['prompt'])), 1, idea)
        self.assertFalse(broker._handle_client_op({'op': 'draft_commit'})['ok'])
        self.assertFalse(broker.draft_undo())

        # A request the ready-made set cannot meet is refused in plain words. Nothing is made up.
        result = broker.start_studio_draft('Tide times for the harbour near me')
        self.assertEqual(result, {'ok': False, 'error': widgets.NO_ASSISTANT})
        draft = self._draft(broker)
        self.assertTrue(draft['empty'])
        self.assertEqual([(m['role'], m['text']) for m in draft['messages']],
                         [('user', 'Tide times for the harbour near me'), ('error', widgets.NO_ASSISTANT)])

        # The request from the first usability test: a weather widget with no place named.
        asked = 'I would like a weather widget that shows me the current weather and forecast for an area'
        result = broker.start_studio_draft(asked)
        self.assertTrue(result['ok'] and result['validation']['valid'])
        draft = self._draft(broker)
        self.assertEqual((draft['name'], draft['stamp'], draft['live'], draft['empty']), ('Weather', 'Ready-made', False, False))
        self.assertIn('Which place should it show?', draft['messages'][-1]['text'])
        self.assertIn('This preview shows example values.', draft['facts'])
        self.assertEqual(calls, [], 'a preview with no place asks nobody')

        # The reply is only a place. It changes the same draft and the preview turns live.
        broker.start_studio_draft('Springfield, IL')
        self.assertEqual(self._draft(broker)['settings_values']['location'], 'Springfield, IL')
        _wait_until(lambda: self._draft(broker)['live'], timeout=5, step=0.02)
        draft = self._draft(broker)
        self.assertIn('72°', json.dumps(draft['tree'], ensure_ascii=False))
        self.assertEqual(draft['messages'][-1]['text'], 'Now showing Springfield, IL.')
        self.assertIn(f'Gets its data from {widget_weather.GEOCODING_HOST} and {widget_weather.FORECAST_HOST}.', draft['facts'])
        self.assertIn('Checks again every 30 minutes while you can see it.', draft['facts'])
        self.assertNotIn('This preview shows example values.', draft['facts'])
        self.assertIn('"weather.forecast"', draft['code']['manifest'])
        self.assertTrue(draft['can_undo'])

        # A change the ready-made set cannot make is refused, and the draft stays as it was.
        before = draft['code']['manifest']
        self.assertEqual(broker.start_studio_draft('Add the pollen count')['error'], widgets.NO_ASSISTANT_CHANGE)
        self.assertEqual(self._draft(broker)['code']['manifest'], before)

        self.assertTrue(broker.draft_undo())
        self.assertEqual(self._draft(broker)['settings_values']['location'], '')
        self.assertTrue(broker.draft_redo())
        _wait_until(lambda: self._draft(broker)['live'], timeout=5, step=0.02)   # the restored draft reads again
        placed = broker._handle_client_op({'op': 'draft_commit'})
        self.assertTrue(placed['ok'])
        self.assertEqual(broker._placed[placed['widget_id']].last_good_data['location'], 'Springfield')
        self.assertTrue(self._draft(broker)['empty'])
        self.assertEqual(self._draft(broker)['messages'], [])

        # Start Over forgets the draft and its conversation.
        broker._handle_client_op({'op': 'place_template', 'template_id': 'weather', 'customize_first': True})
        self.assertEqual(self._draft(broker)['messages'][-1]['role'], 'note')
        broker._handle_client_op({'op': 'draft_reset'})
        self.assertTrue(self._draft(broker)['empty'])

        # An imported bundle is shown, but its addresses are not read before the owner adds it.
        calls.clear()
        broker.load_into_studio_draft(widget_weather.bundle('Springfield'), None, stamp='Imported Bundle (Review Grants)')
        time.sleep(0.1)
        self.assertEqual((calls, self._draft(broker)['live']), ([], False))

    def _assistant_desktop(self, broker: widgets.WidgetBroker, **fixture) -> None:
        """Connect the fixture assistant that `LUMEN_ASSISTANT_TEST` drives. No provider CLI runs."""
        self.enterContext(patch.dict(os.environ, {'LUMEN_ASSISTANT_TEST': '1'}))
        broker.runtime_dir.mkdir(parents=True, exist_ok=True)
        (broker.runtime_dir / 'lumen-assistant-test.json').write_text(json.dumps(fixture), encoding='utf-8')
        broker.desktop = SimpleNamespace(settings=None, assistant=SimpleNamespace(
            provider_id='claude', provider_name='Claude Code', model='claude-test', model_label='Test Model', effort=''))
        self.addCleanup(setattr, broker, 'desktop', None)
        self.enterContext(patch.object(widgets, 'GLib', None))   # no main loop here: publish from the worker
        broker._studio_open = True

    @staticmethod
    def _rates_service(calls: list[str]):
        def fetch(_fetcher, url, hosts):
            calls.append(url)
            assert urlparse(url).hostname in hosts
            return json.dumps(_RATES)
        return fetch

    def test_56_the_connected_assistant_writes_a_widget_in_the_background(self) -> None:
        answer = {'bundle': widget_author.EXAMPLE_BUNDLE, 'source_py': widget_author.EXAMPLE_SOURCE,
                  'summary': 'Shows what one US dollar is worth in euros.'}
        self.assertTrue(widgets.validate_widget_bundle(answer['bundle'], source_code=answer['source_py'])['valid'])
        calls: list[str] = []
        self.enterContext(patch.object(widgets.WidgetHttpFetcher, 'fetch', self._rates_service(calls)))
        broker, _root = self._widget_broker()
        self._assistant_desktop(broker, reply='Here you go:\n```json\n' + json.dumps(answer) + '\n```', hold_ms=400)
        draft = self._draft(broker)
        self.assertEqual(draft['agent'], 'Claude Code · Test Model')
        self.assertIn('Exchange rate', [idea['label'] for idea in draft['ideas']])

        began = time.monotonic()
        started = broker.start_studio_draft('What one US dollar is worth in euros today')
        self.assertLess(time.monotonic() - began, 0.3, 'the request returns before the assistant answers')
        self.assertEqual(started, {'ok': True, 'working': True, 'agent': 'Claude Code · Test Model'})
        draft = self._draft(broker)
        self.assertEqual((draft['working'], draft['phase'], draft['empty']), (True, 'Asking Claude Code…', True))
        self.assertEqual(draft['messages'], [{'role': 'user', 'text': 'What one US dollar is worth in euros today'}])
        self.assertEqual(broker.start_studio_draft('And another')['error'], 'Still working on your last request.')
        self.assertFalse(broker._handle_client_op({'op': 'draft_commit'})['ok'])

        _wait_until(lambda: not self._draft(broker)['working'], timeout=10, step=0.02)
        draft = self._draft(broker)
        self.assertEqual((draft['name'], draft['stamp'], draft['live']), ('USD to EUR', 'Claude Code · Test Model', True))
        self.assertIn('0.9365', json.dumps(draft['tree']))
        self.assertIn('ECB rate · Dec 23', json.dumps(draft['tree'], ensure_ascii=False))
        self.assertEqual(draft['messages'][-1], {'role': 'assistant', 'text': answer['summary'],
                                                 'stamp': 'Claude Code · Test Model'})
        self.assertEqual(calls, ['https://api.frankfurter.dev/v1/latest?base=USD&symbols=EUR'])
        self.assertIn('Gets its data from api.frankfurter.dev.', draft['facts'])
        self.assertIn('Runs a small script in a sandbox that cannot see your files.', draft['facts'])
        self.assertIn('Checks again every hour while you can see it.', draft['facts'])
        self.assertIn('def load(ctx):', draft['code']['source'])

        # Stop ends the turn and leaves the draft alone.
        broker.start_studio_draft('Make it about pounds')
        self.assertTrue(self._draft(broker)['working'])
        broker._handle_client_op({'op': 'draft_cancel'})
        draft = self._draft(broker)
        self.assertEqual((draft['working'], draft['name']), (False, 'USD to EUR'))
        self.assertEqual(draft['messages'][-1], {'role': 'note', 'text': 'Stopped. Nothing was changed.'})
        time.sleep(0.6)
        self.assertEqual(self._draft(broker)['name'], 'USD to EUR', 'a stopped turn that still answers changes nothing')

        # Placed, it refreshes on its own interval and reads the address again.
        placed = broker._handle_client_op({'op': 'draft_commit'})
        w = broker._placed[placed['widget_id']]
        self.assertEqual(w.last_good_data['rate'], '0.9365')
        self.assertEqual(broker._refresh_interval(w.bundle), 3600)

    def test_56_local_model_gets_a_short_guide_and_the_same_widget_checks(self) -> None:
        assistant = SimpleNamespace(
            config=SimpleNamespace(default_provider='local'),
            providers_snapshot=lambda: [dict(id='local', name='On this device', authState='signed_in',
                                             defaultModel='qwen', defaultModelLabel='Qwen', protocol='inference')])
        broker, _root = self._widget_broker(SimpleNamespace(settings=None, assistant=assistant))
        self.enterContext(patch.object(widgets, 'GLib', None))
        broker._studio_open = True
        prompt = 'Make a small reminder that says Take a walk'
        bundle = {'widget': 1, 'name': 'Walk', 'sizes': ['small'], 'source': {'type': 'none'},
                  'grants': {'cross_taint_owner_approved': True}, 'sample': {}, 'empty': 'No reminder',
                  'view': {'type': 'text', 'text': 'Take a walk'}}
        bad = dict(bundle, view={'type': 'marquee'})
        replies = [json.dumps(dict(bundle=item, source_py=None, summary='A reminder.')) for item in (bad, bundle)]
        with patch('local_models.generate', side_effect=replies) as generate:
            self.assertTrue(broker.start_studio_draft(prompt)['working'])
            _wait_until(lambda: not self._draft(broker)['working'], timeout=5, step=0.02)
        self.assertEqual(generate.call_count, 2)
        for call in generate.call_args_list:
            self.assertEqual(call.args[:2], ('local', 'qwen'))
            message, = call.args[2]
            self.assertEqual(message['role'], 'user')
            self.assertLess(len(message['content'].encode()), 3072)  # leave space for a 1024-token answer
            self.assertIn(widgets.TIME_FORMAT_HINT, message['content'])
            self.assertTrue(message['content'].endswith(prompt))
        correction = generate.call_args.args[2][0]['content']
        self.assertIn('marquee', correction.partition('Problems:')[2])
        draft = self._draft(broker)
        self.assertEqual((draft['name'], draft['stamp']), ('Walk', 'On this device · Qwen'))
        self.assertNotIn('cross_taint_owner_approved', broker._draft_bundle['grants'])
        self.assertFalse(broker._placed)

    def test_57_a_bad_answer_is_sent_back_once_then_reported(self) -> None:
        good = {'bundle': widget_author.EXAMPLE_BUNDLE, 'source_py': widget_author.EXAMPLE_SOURCE, 'summary': 'Rates.'}
        marquee = json.loads(json.dumps(good))
        marquee['bundle']['view']['children'][0]['type'] = 'marquee'
        crashing = {**good, 'source_py': 'def load(ctx):\n    return {"rate": ctx.http_json("https://api.frankfurter.dev/nope")["x"]}\n'}
        calls: list[str] = []
        self.enterContext(patch.object(widgets.WidgetHttpFetcher, 'fetch', self._rates_service(calls)))
        broker, _root = self._widget_broker()
        self._assistant_desktop(broker)

        def ask(*replies):
            asked: list[str] = []
            queue = [reply if isinstance(reply, str) else json.dumps(reply) for reply in replies]
            with patch.object(broker, '_ask_assistant', lambda _author, request, _handle: (asked.append(request), queue.pop(0))[1]):
                broker.start_studio_draft('Dollar to euro')
                _wait_until(lambda: not self._draft(broker)['working'], timeout=10, step=0.02)
            return asked, self._draft(broker)

        # A part the desktop does not have: the checker's words go back, and the correction is accepted.
        asked, draft = ask(marquee, good)
        self.assertEqual(len(asked), 2)
        self.assertIn('Your previous answer had problems', asked[1])
        self.assertIn('marquee', asked[1].split('Problems:')[1])
        self.assertEqual((draft['name'], draft['live']), ('USD to EUR', True))
        broker.reset_studio_draft()

        # A script that fails when run is caught by trying it, not by the person who adds it.
        asked, draft = ask(crashing, good)
        self.assertIn('Running it failed', asked[1])
        self.assertEqual(draft['name'], 'USD to EUR')
        broker.reset_studio_draft()

        # Two bad answers: an honest report, the details for the curious, and no draft.
        asked, draft = ask(marquee, marquee)
        self.assertEqual(len(asked), 2)
        self.assertTrue(draft['empty'])
        report = draft['messages'][-1]
        self.assertEqual(report['role'], 'error')
        self.assertIn('did not pass the desktop’s checks', report['text'])
        self.assertIn('marquee', report['detail'])

        # "I can't" is passed on as the assistant said it.
        _asked, draft = ask({'cannot': 'Live scores need a paid data service.'})
        self.assertTrue(draft['empty'])
        self.assertEqual(draft['messages'][-1], {'role': 'assistant', 'text': 'Live scores need a paid data service.',
                                                 'stamp': 'Claude Code · Test Model'})
        _asked, draft = ask('I am not sure what you mean.')
        self.assertIn('not with a widget', draft['messages'][-1]['text'])

        # The network being down is nobody's mistake: the draft is kept and says its values are examples.
        def offline(_fetcher, _url, _hosts):
            raise URLError('no route')
        with patch.object(widgets.WidgetHttpFetcher, 'fetch', offline):
            asked, draft = ask(good)
        self.assertEqual((len(asked), draft['name'], draft['live']), (1, 'USD to EUR', False))
        self.assertIn('Could not reach its data just now, so this preview shows example values.', draft['facts'])
        self.assertIn('0.9365', json.dumps(draft['tree']))

        # A change sends the current widget along, and the ready-made rules step aside.
        asked, draft = ask({**good, 'bundle': {**good['bundle'], 'name': 'Dollar in Euros'}})
        self.assertIn('The person is changing this widget.', asked[0])
        self.assertIn('Current source.py:', asked[0])
        self.assertEqual(draft['name'], 'Dollar in Euros')

        # A provider that fails says so.
        def broken(*_args):
            raise RuntimeError('Claude Code CLI (`claude`) is not installed.')
        with patch.object(broker, '_ask_assistant', broken):
            broker.start_studio_draft('Add the pound')
            _wait_until(lambda: not self._draft(broker)['working'], timeout=5, step=0.02)
        report = self._draft(broker)['messages'][-1]
        self.assertEqual((report['role'], report['detail']), ('error', 'Claude Code CLI (`claude`) is not installed.'))
        self.assertEqual(self._draft(broker)['name'], 'Dollar in Euros')

    def _shell_broker(self, root, **kwargs):
        """A broker as under the shell, whose main loop this test runs itself."""
        desktop = SimpleNamespace()
        with patch.dict(os.environ, {'LUMEN_WIDGETS_NO_SPAWN': '1'}):
            broker = widgets.WidgetBroker(desktop, personal=True, widgets_dir=root / 'widgets',
                                          runtime_dir=root / 'run', **kwargs)
        self.addCleanup(broker.shutdown)
        return broker

    def _loop_until(self, done, seconds=5):
        deadline = time.monotonic() + seconds
        while not done():
            self.assertLess(time.monotonic(), deadline)
            widgets.GLib.MainContext.default().iteration(False)
            time.sleep(.002)

    def test_80_a_widget_id_cannot_name_another_folder(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            keep = root / 'keep.txt'
            keep.write_text('mine')
            broker = widgets.WidgetBroker(None, personal=True, widgets_dir=root / 'widgets', runtime_dir=root / 'run')
            self.addCleanup(broker.shutdown)
            bundle = next(t['bundle'] for t in widgets.builtin_catalog() if not t.get('source_py'))
            for bad in ('..', '.', '.hidden', 'a/b', '../keep', 'x' * 65, 'registry.json'):
                self.assertFalse(broker.install_widget(bundle, widget_id=bad)['ok'], bad)
            placed = broker.install_widget(bundle, widget_id='mine-1')
            self.assertTrue(broker.remove_widget('mine-1')['ok'], placed)
            # Nor can one written into the registry by hand.
            (root / 'widgets/registry.json').write_text(json.dumps(
                {'version': 1, 'widgets': [{'widget_id': '..', 'size': 'small'}]}))
            again = widgets.WidgetBroker(None, personal=True, widgets_dir=root / 'widgets', runtime_dir=root / 'run2')
            self.addCleanup(again.shutdown)
            self.assertNotIn('..', again._placed)
            self.assertEqual(keep.read_text(), 'mine')

    def test_80b_a_widget_saved_under_an_older_name_stays(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bundle = next(t['bundle'] for t in widgets.builtin_catalog() if not t.get('source_py'))
            for folder in ('weather.berlin', 'My_Widget'):
                (root / 'widgets' / folder).mkdir(parents=True)
                (root / 'widgets' / folder / 'widget.json').write_text(json.dumps(bundle))
            (root / 'widgets/registry.json').write_text(json.dumps({'version': 1, 'widgets': [
                {'widget_id': 'weather.berlin', 'size': 'small'}, {'widget_id': 'My Widget', 'size': 'small'}]}))
            for run in ('run', 'run2'):
                broker = widgets.WidgetBroker(None, personal=True, widgets_dir=root / 'widgets', runtime_dir=root / run)
                self.addCleanup(broker.shutdown)
                self.assertEqual(set(broker._placed), {'weather_berlin', 'My_Widget'})
                broker._save_persisted()

    def test_81_saving_never_wakes_the_widget_it_saved(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            broker = widgets.WidgetBroker(None, personal=True, widgets_dir=root / 'widgets', runtime_dir=root / 'run')
            self.addCleanup(broker.shutdown)
            bundle = next(t['bundle'] for t in widgets.builtin_catalog() if not t.get('source_py'))
            wid = broker.install_widget(bundle)['widget_id']
            manifest = root / 'widgets' / wid / 'widget.json'
            before = manifest.stat()
            broker._save_persisted()
            self.assertEqual((manifest.stat().st_ino, manifest.stat().st_mtime_ns), (before.st_ino, before.st_mtime_ns))
            w = broker._placed[wid]
            with patch.object(broker, '_refresh_widget') as refresh:
                self.assertTrue(broker.reload_widget_from_disk(wid)['ok'])
                refresh.assert_not_called()
                # An edit that is not finished survives whatever else is saved meanwhile.
                manifest.write_text('{"name": "Half')
                self.assertFalse(broker.reload_widget_from_disk(wid)['ok'])
                broker._save_persisted()
                self.assertEqual(manifest.read_text(), '{"name": "Half')
                manifest.write_text(json.dumps({**w.bundle, 'name': 'Renamed'}))
                self.assertTrue(broker.reload_widget_from_disk(wid)['ok'])
                refresh.assert_called_once()
            self.assertEqual((w.bundle['name'], w.last_error), ('Renamed', ''))

    def test_82_a_folder_that_answers_late_never_holds_up_the_shell(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            broker = self._shell_broker(root)
            shared = root / 'Shared'
            shared.mkdir()
            (shared / 'Plan.txt').write_text('sample')
            asked, answer = [], threading.Event()
            real = broker._resolve_files_folder

            def late(*args):
                asked.append(1)
                answer.wait(5)
                return real(*args)

            with patch.object(broker, '_resolve_files_folder', side_effect=late), \
                    patch.dict(os.environ, {'LUMEN_WIDGETS_SYNC_PROVIDERS': '0'}):
                started = time.monotonic()
                wid = broker.bind_dropped_object(str(shared))['widget_id']
                w = broker._placed[wid]
                for _ in range(5):
                    broker._refresh_widget(w, reason='action')
                self.assertLess(time.monotonic() - started, 1)
                self._loop_until(lambda: asked)
                self.assertEqual(len(asked), 1)
                answer.set()
                self._loop_until(lambda: not w.refresh_queued)
            # Everything asked meanwhile needed one more reading, not five.
            self.assertEqual(len(asked), 2)
            self.assertEqual(w.last_good_data['count'], '1')

    def test_83_a_card_process_that_hangs_is_let_go(self):
        with tempfile.TemporaryDirectory() as tmp:
            broker = self._shell_broker(Path(tmp))
            hung = socket.socket(socket.AF_UNIX)
            self.addCleanup(hung.close)
            hung.connect(str(broker.socket_path))
            self._loop_until(lambda: broker._clients)
            started = time.monotonic()
            for _ in range(200):
                broker._broadcast({'op': 'state', 'filler': 'x' * 100_000})
            self.assertLess(time.monotonic() - started, 4)
            self.assertEqual(broker._clients, [])

    def test_84_cards_come_back_after_a_crash(self):
        with tempfile.TemporaryDirectory() as tmp:
            broker = self._shell_broker(Path(tmp))
            proc = SimpleNamespace(returncode=-11)
            with patch.object(widgets.GLib, 'timeout_add_seconds') as later, \
                    patch.object(broker, '_ensure_host_process') as spawn:
                for expected in (1, 2, 4):
                    broker._host_proc = proc
                    broker._host_exited(proc)
                    self.assertEqual(later.call_args.args[0], expected)
                    later.call_args.args[1]()
                self.assertEqual(spawn.call_count, 3)
                # One that was told to quit stays away.
                later.reset_mock()
                broker._host_exited(proc)
                later.assert_not_called()

    def test_85_a_server_that_drips_is_given_up_on(self):
        class Drip:
            headers = {}

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

            def read1(self, _size):
                clock[0] += 3
                return b'x'

            def geturl(self):
                return 'https://example.org/a'

        clock = [0.0]
        with patch.object(widgets, 'build_opener', return_value=SimpleNamespace(open=lambda *a, **k: Drip())), \
                patch.object(widgets.time, 'monotonic', side_effect=lambda: clock[0]), \
                self.assertRaises(TimeoutError):
            widgets.WidgetHttpFetcher().fetch('https://example.org/a', ['example.org'])
        self.assertLess(clock[0], 20)

    def test_86_a_script_that_prints_without_end_is_stopped(self):
        with tempfile.TemporaryDirectory() as tmp:
            script = Path(tmp, 'source.py')
            script.write_text('import sys\nwhile True:\n    sys.stdout.write("x" * 65536)\n')
            with self.assertRaises((RuntimeError, ValueError, TimeoutError)):
                widgets.run_python_provider(script, {})
        self.assertLess(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss, 1024 * 1024)

    def test_87_files_are_never_dropped_into_settings_folders(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            autostart = home / '.config/autostart'
            autostart.mkdir(parents=True)
            dropped = home / 'Tool.desktop'
            dropped.write_text('sample')
            (home / 'Documents').mkdir()
            broker = widgets.WidgetBroker(None, personal=True, widgets_dir=home / 'widgets', runtime_dir=home / 'run')
            self.addCleanup(broker.shutdown)
            broker.home_dir = home
            wid = broker.bind_dropped_object(str(home / 'Documents'))['widget_id']
            refused = broker.perform_widget_action(wid, 'files.drop_copy', args={'path': str(autostart)},
                                                   dropped_paths=[str(dropped)])
            self.assertFalse(refused['ok'])
            self.assertEqual(list(autostart.iterdir()), [])
            self.assertTrue(broker.perform_widget_action(wid, 'files.drop_copy', dropped_paths=[str(dropped)])['ok'])
            self.assertTrue((home / 'Documents/Tool.desktop').exists())

    def test_58_a_script_can_use_what_it_saved_to_choose_the_next_address(self) -> None:
        source = (
            'FIND = "https://tides.example/stations?near={settings.town}"\n'
            'TIDES = "https://tides.example/predictions?station={state.station}"\n'
            'def load(ctx):\n'
            '    if not ctx.fetched(TIDES):\n'
            '        return {"state": {"station": ctx.http_json(FIND)["id"]}, "data": None}\n'
            '    return {"state": dict(ctx.state), "data": {"next": ctx.http_json(TIDES)["next"]}}\n'
        )
        bundle = {
            'widget': 1, 'name': 'Tides', 'description': 'Next high tide.', 'sizes': ['small'],
            'source': {'type': 'python', 'file': 'source.py', 'refresh_seconds': 900,
                       'urls': ['https://tides.example/stations?near={settings.town}',
                                'https://tides.example/predictions?station={state.station}']},
            'grants': {'hosts': ['tides.example']},
            'settings': {'town': {'type': 'text', 'label': 'Town', 'default': 'Port Town'}},
            'sample': {'next': 'High 14:12'}, 'empty': 'No tides yet',
            'view': {'type': 'text', 'text': '$next', 'role': 'heading', 'keep': 1},
        }
        self.assertTrue(widgets.validate_widget_bundle(bundle, source_code=source)['valid'])
        self.assertIsNone(widgets._resolve_widget_url(bundle['source']['urls'][1], {}, {}))
        self.assertEqual(widgets._resolve_widget_url(bundle['source']['urls'][1], {}, {'station': 'A/7'}),
                         'https://tides.example/predictions?station=A%2F7')
        moved = dict(bundle, source={**bundle['source'], 'urls': ['https://{state.host}/x']})
        self.assertFalse(widgets.validate_widget_bundle(moved, source_code=source)['valid'], 'a saved value never picks the host')

        calls: list[str] = []

        def fetch(_fetcher, url, hosts):
            calls.append(url)
            assert hosts == ['tides.example']
            return json.dumps({'id': 'S-42'} if '/stations' in url else {'next': 'High 14:12'})

        self.enterContext(patch.object(widgets.WidgetHttpFetcher, 'fetch', fetch))
        broker, _root = self._widget_broker()
        w = broker._placed[broker.install_widget(bundle, source_py=source)['widget_id']]
        self.assertEqual((w.last_good_data, w.state), ({'next': 'High 14:12'}, {'station': 'S-42'}))
        self.assertEqual(calls, ['https://tides.example/stations?near=Port%20Town',
                                 'https://tides.example/stations?near=Port%20Town',
                                 'https://tides.example/predictions?station=S-42'])
        calls.clear()
        broker._refresh_widget(w, reason='retry')
        self.assertEqual(len(calls), 2, 'once the station is known, one pass reads both')

    def test_59_the_assistant_is_told_what_the_desktop_can_draw_and_read(self) -> None:
        catalog = {item['template_id']: item['bundle'] for item in widgets.builtin_catalog()}
        guide = widget_author.guide(catalog, sorted(widgets.ALLOWED_SYMBOLS), widgets.TIME_FORMAT_HINT)
        for word in (*sorted(widgets.PRIMITIVE_TYPES - {'dropTarget', 'image', 'switch'}), *widgets.TEXT_ROLES,
                     *widgets.TONE_ROLES, 'weather.forecast', '{state.key}', 'refresh_seconds', '"cannot"',
                     'Never invent', '"place": true', *(f'{{place.{name}}}' for name in my_place.FIELDS), 'ctx.place',
                     '"type": "secret"', '{secret.api_key}', 'Never ask for a password', *catalog):
            self.assertIn(word, guide, word)
        self.assertLess(len(guide), 60_000)
        request = widget_author.build_request('Tide times', guide)
        self.assertTrue(request.endswith('The widget they asked for:\nTide times'))

        self.assertEqual(widget_author.parse_reply('{"cannot": " No  free source. "}'), {'cannot': 'No free source.'})
        nested = widget_author.parse_reply('Sure. {"note": 1} then {"bundle": {"widget": 1}, "source_py": "", "summary": 3}')
        self.assertEqual(nested, {'bundle': {'widget': 1}, 'source_py': None, 'summary': ''})
        for reply in ('', 'no json here', '{"bundle": "text"}', '{"bundle": {}, "source_py": "' + 'x' * 50_000 + '"}'):
            with self.assertRaises(widget_author.AuthorError, msg=reply[:40]):
                widget_author.parse_reply(reply)

    # ---- My place and keys ---------------------------------------------------

    def _home(self, place: dict | None = None) -> None:
        """Set My place for the rest of a test, in memory."""
        self.enterContext(patch.object(my_place, '_session_place', dict(place or _HOME)))

    def test_60_my_place_is_set_once_and_shown_by_weather(self) -> None:
        # Kept privately as a town, to about a kilometre. A damaged file means no place.
        with tempfile.TemporaryDirectory() as td:
            config = Path(td)
            self.assertIsNone(my_place.read_place(config))
            found = my_place.lookup('Springfield, IL', lambda url: json.dumps(_SPRINGFIELDS))
            self.assertEqual((found['name'], found['region'], found['latitude']), ('Springfield', 'Illinois', 39.8))
            saved = my_place.write_place({**found, 'latitude': 39.78173, 'longitude': -89.65015,
                                          'street': '1 Main St'}, config_home=config)
            self.assertEqual(saved, my_place.read_place(config))
            self.assertEqual((saved['latitude'], saved['longitude']), (39.78, -89.65))
            self.assertEqual(sorted(saved), sorted(my_place.FIELDS))
            path = config / my_place.PREFERENCE_FILE
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            self.assertEqual(my_place.label(saved), 'Springfield, Illinois, United States')
            path.write_text('{"name": "x"', encoding='utf-8')
            self.assertIsNone(my_place.read_place(config))
            my_place.write_place(None, config_home=config)
            self.assertFalse(path.exists())
        with self.assertRaises(my_place.PlaceError):
            my_place.lookup('Nowhere', lambda url: '{}')
        with self.assertRaises(my_place.PlaceError):
            my_place.lookup('  ', lambda url: self.fail('there is nothing to look up'))
        for words, here in (('local weather', True), ('the weather where I live', True), ('weather near me', True),
                            ('Weather for Lisbon', False), ('There is a sphere', False)):
            self.assertEqual(widget_weather.means_here(words), here, words)

        calls: list[str] = []
        self.enterContext(patch.object(widgets.WidgetHttpFetcher, 'fetch', self._weather_service(calls)))
        broker, _root = self._widget_broker()

        # With no place set, a request for "here" is told where to set one, and nothing is fetched.
        made = broker.generate_studio_draft('Local weather please')
        self.assertIn('Which place should it show?', made['summary'])
        self.assertIn('set My place in System Settings → Clock & Region', made['summary'])
        self.assertNotIn('My place', broker.generate_studio_draft('A weather widget')['summary'])
        self.assertEqual(self._draft(broker)['settings_hints'], {'location': 'Town or city'})
        self.assertEqual(calls, [])
        broker.reset_studio_draft()

        # With one, the same request is live at once and needs no lookup: only the forecast host is read.
        self._home()
        made = broker.generate_studio_draft('A weather widget')
        self.assertIn('Springfield, your place in System Settings', made['summary'])
        _wait_until(lambda: self._draft(broker)['live'], timeout=10, step=0.02)
        draft = self._draft(broker)
        self.assertEqual([urlparse(url).hostname for url in calls], [widget_weather.FORECAST_HOST])
        self.assertIn('latitude=39.8', calls[0])
        self.assertIn('Springfield', json.dumps(draft['tree']))
        self.assertIn('Shows My place, Springfield, because no other place is set.', draft['facts'])
        self.assertEqual(draft['settings_hints'], {'location': 'My place · Springfield'})

        # A named town wins, and "my location" returns to My place.
        self.assertEqual(broker.generate_studio_draft('Chicago', refine=True)['summary'], 'Now showing Chicago.')
        self.assertNotIn('Shows My place', ' '.join(self._draft(broker)['facts']))
        back = broker.generate_studio_draft('Use my location', refine=True)
        self.assertEqual(back['summary'], 'Now showing Springfield, your place in System Settings.')
        self.assertEqual(back['bundle']['settings']['location']['default'], '')

        w = broker._placed[broker._handle_client_op({'op': 'draft_commit'})['widget_id']]
        self.assertEqual(w.last_good_data['location'], 'Springfield')
        self.assertNotIn('place', w.state)

        # Changing My place in Settings reads again. Removing it leaves the empty message, not old weather.
        calls.clear()
        with patch.object(my_place, '_session_place', dict(_HOME, name='Dubuque', region='Iowa', latitude=42.5)):
            broker.on_place_changed()
            self.assertEqual(w.last_good_data['location'], 'Dubuque')
            self.assertIn('latitude=42.5', calls[-1])
        with patch.object(my_place, '_session_place', None):
            broker._handle_client_op({'op': 'place_changed'})
            self.assertIsNone(w.last_good_data)
            face = next(r for r in broker.snapshot_for_ui()['widgets'] if r['widget_id'] == w.widget_id)
            self.assertIn(widget_weather.EMPTY, json.dumps(face['tree']))

    def test_61_a_scripted_widget_gets_my_place_only_when_granted(self) -> None:
        address = 'https://air.example/v1/now?lat={place.latitude}&lon={place.longitude}'
        source = (
            f'URL = "{address}"\n'
            'def load(ctx):\n'
            '    if ctx.place is None or not ctx.fetched(URL):\n'
            '        return None\n'
            '    return {"town": ctx.place["name"], "aqi": str(ctx.http_json(URL)["aqi"])}\n'
        )
        bundle = {
            'widget': 1, 'name': 'Air Here', 'description': 'Air quality where you are.', 'sizes': ['small'],
            'source': {'type': 'python', 'file': 'source.py', 'urls': [address]},
            'grants': {'hosts': ['air.example'], 'place': True},
            'sample': {'town': 'Lisbon', 'aqi': '42'}, 'empty': 'No reading',
            'view': {'type': 'column', 'gap': 4, 'children': [
                {'type': 'text', 'text': '$town', 'role': 'medium', 'tone': 'secondary', 'keep': 1},
                {'type': 'number', 'value': '$aqi', 'role': 'display', 'keep': 1}]},
        }

        def problems(changed: dict) -> str:
            return json.dumps(widgets.validate_widget_bundle(changed, source_code=source)['errors'])

        self.assertEqual(problems(bundle), '[]')
        self.assertIn('without asking for it', problems(dict(bundle, grants={'hosts': ['air.example']})))
        self.assertIn('must be true or false', problems(dict(bundle, grants={'hosts': ['air.example'], 'place': 'yes'})))
        for bad in ('https://air.example/v1?street={place.street}', 'https://{place.name}/v1'):
            self.assertNotEqual(problems(dict(bundle, source={**bundle['source'], 'urls': [bad]})), '[]', bad)

        calls: list[str] = []

        def fetch(_fetcher, url, hosts):
            calls.append(url)
            return json.dumps({'aqi': 17})

        self.enterContext(patch.object(widgets.WidgetHttpFetcher, 'fetch', fetch))
        broker, _root = self._widget_broker()
        w = broker._placed[broker.install_widget(bundle, source_py=source)['widget_id']]

        # No place set: nothing is sent, and the card says where to set one.
        self.assertEqual((calls, w.last_good_data), ([], None))
        self.assertEqual(w.notice, 'Set My place in System Settings → Clock & Region to use this widget.')
        self._home()
        broker.on_place_changed()
        self.assertEqual(calls, ['https://air.example/v1/now?lat=39.8&lon=-89.65'])
        self.assertEqual((w.last_good_data, w.notice), ({'town': 'Springfield', 'aqi': '17'}, ''))
        self.assertEqual(broker.provenance_summary(w.bundle, w)['network'],
                         'Connects to air.example and sends My place.')

        broker.load_into_studio_draft(bundle, source, trusted=True)
        self.assertIn('Sends My place, Springfield, to air.example. It is a town, to about a kilometre, never an address.',
                      self._draft(broker)['facts'])

        # A widget that was not granted the place gets none, whatever its script asks for.
        nosy = 'def load(ctx):\n    return {"town": str(ctx.place), "aqi": "0"}\n'
        plain = dict(bundle, source={'type': 'python', 'file': 'source.py'}, grants={})
        other = broker._placed[broker.install_widget(plain, source_py=nosy)['widget_id']]
        self.assertEqual(other.last_good_data['town'], 'None')

    def test_62_a_key_goes_to_its_own_host_and_nowhere_else(self) -> None:
        address = 'https://api.sky.example/v2/now?q={settings.city}&appid={secret.api_key}'
        source = (
            f'URL = "{address}"\n'
            'def load(ctx):\n'
            '    if not ctx.fetched(URL):\n'
            '        return None\n'
            '    return {"state": {"seen": sorted(ctx.settings)}, "data": {"temp": str(ctx.http_json(URL)["temp"])}}\n'
        )
        bundle = {
            'widget': 1, 'name': 'Sky Temp', 'description': 'The temperature, from a service that needs a key.',
            'sizes': ['small'],
            'source': {'type': 'python', 'file': 'source.py', 'urls': [address],
                       'headers': {'api.sky.example': {'X-Client': 'lumen', 'Authorization': 'Bearer {secret.api_key}'}}},
            'grants': {'hosts': ['api.sky.example', 'cdn.sky.example']},
            'settings': {'city': {'type': 'text', 'label': 'City', 'default': 'Lisbon'},
                         'api_key': {'type': 'secret', 'label': 'API key', 'host': 'api.sky.example',
                                     'help': 'Free key from sky.example'}},
            'sample': {'temp': '21'}, 'empty': 'No reading',
            'view': {'type': 'number', 'value': '$temp', 'role': 'display', 'keep': 1},
        }

        def problems(**changed) -> str:
            trial = json.loads(json.dumps(bundle))
            for path, value in changed.items():
                node = trial
                *parents, leaf = path.split('__')
                for name in parents:
                    node = node[name]
                node[leaf] = value
            return json.dumps(widgets.validate_widget_bundle(trial, source_code=source)['errors'])

        self.assertEqual(problems(), '[]')
        self.assertIn('never written into a widget', problems(settings__api_key__default='abc'))
        self.assertIn('exactly one host', problems(settings__api_key__host='elsewhere.example'))
        self.assertIn('only be sent to its own host',
                      problems(source__urls=['https://cdn.sky.example/x?k={secret.api_key}']))
        self.assertIn('only be sent to its own host',
                      problems(source__headers={'cdn.sky.example': {'X-Key': '{secret.api_key}'}}))
        self.assertIn('names no key setting', problems(source__urls=['https://api.sky.example/x?k={secret.other}']))
        self.assertIn('not in declared grants.hosts', problems(source__headers={'evil.example': {'X-Key': 'a'}}))
        for name in ('Cookie', 'Host', 'User-Agent', 'Bad Name'):
            self.assertIn('may not set', problems(source__headers={'api.sky.example': {name: 'a'}}), name)
        self.assertIn('one short line', problems(source__headers={'api.sky.example': {'X-Key': 'a\r\nHost: b'}}))

        seen: list[tuple[str, dict, bool]] = []

        def fetch(_fetcher, url, hosts, headers=None, pinned=False):
            seen.append((url, dict(headers or {}), pinned))
            if 'wrong' in url:
                raise HTTPError(url, 401, 'Unauthorized', {}, None)
            return json.dumps({'temp': 19})

        handed: list[str] = []
        run = widgets.run_python_provider

        def watched(script, payload, **options):
            handed.append(json.dumps([payload, options.get('http_cache')]))
            return run(script, payload, **options)

        self.enterContext(patch.object(widgets.WidgetHttpFetcher, 'fetch', fetch))
        self.enterContext(patch.object(widgets, 'run_python_provider', watched))
        broker, root = self._widget_broker()
        self.assertIsInstance(broker.secrets, widget_secrets.MemoryStore, 'a test never opens a real keyring')
        wid = broker.install_widget(bundle, source_py=source)['widget_id']
        w = broker._placed[wid]

        def row(widget_id: str = wid) -> dict:
            return next(r for r in broker.snapshot_for_ui()['widgets'] if r['widget_id'] == widget_id)

        # A value passed as an ordinary setting under the key's name is not used and never reaches the registry.
        stray = broker.install_widget(bundle, source_py=source, settings={'city': 'Porto', 'api_key': 'str4y-value'})
        self.assertEqual(broker._placed[stray['widget_id']].to_record()['settings'], {'city': 'Porto'})
        broker.remove_widget(stray['widget_id'])

        # Before the key is entered nothing is sent, and the card asks for it.
        self.assertEqual(seen, [])
        self.assertEqual(w.notice, 'Flip this card and add your API key.')
        self.assertEqual(row()['settings_values'], {'city': 'Lisbon', 'api_key': False})
        self.assertEqual(row()['settings_hints'], {'api_key': 'Free key from sky.example'})
        self.assertEqual(row()['provenance']['network'],
                         'Connects to api.sky.example, cdn.sky.example and sends your API key.')

        # Entered, it fills the address and the header for its host, on a request that may not leave that host.
        broker._handle_client_op({'op': 'widget_setting', 'widget_id': wid, 'key': 'api_key', 'value': ' s3cr3t/key '})
        self.assertEqual(seen, [('https://api.sky.example/v2/now?q=Lisbon&appid=s3cr3t%2Fkey',
                                 {'X-Client': 'lumen', 'Authorization': 'Bearer s3cr3t/key'}, True)])
        self.assertEqual((w.last_good_data, w.notice), ({'temp': '19'}, ''))
        self.assertEqual(w.state, {'seen': ['city']}, 'the script is given no key among its settings')
        self.assertEqual(row()['settings_values'], {'city': 'Lisbon', 'api_key': True})

        # The key is in the keyring only: not in the sandbox, the snapshot, the registry or an export.
        broker.export_widget_bundle(wid, root / 'sky.lumenwidget')
        written = ''.join(path.read_text(encoding='utf-8', errors='replace')
                          for path in root.rglob('*') if path.is_file())
        self.assertIn('Sky Temp', written)
        for text in (*handed, json.dumps(broker.snapshot_for_ui()), written, json.dumps(w.to_record())):
            self.assertNotIn('s3cr3t', text)
        self.assertTrue(handed)

        # An empty field keeps the key. A refused key is reported without repeating it or the address.
        broker._handle_client_op({'op': 'widget_setting', 'widget_id': wid, 'key': 'api_key', 'value': ''})
        self.assertEqual(broker.secrets.get(wid, 'api_key', 'api.sky.example'), 's3cr3t/key')
        broker._handle_client_op({'op': 'widget_setting', 'widget_id': wid, 'key': 'api_key', 'value': 'wrong-key'})
        self.assertEqual(w.last_error,
                         'api.sky.example did not accept the key (HTTP 401). Check it on the back of the card.')
        self.assertEqual(w.last_good_data, {'temp': '19'})
        broker._handle_client_op({'op': 'widget_setting', 'widget_id': wid, 'key': 'api_key', 'value': 'line\none'})
        self.assertIn('one line', w.last_error)
        broker._handle_client_op({'op': 'widget_setting', 'widget_id': wid, 'key': 'api_key', 'value': 's3cr3t/key'})
        self.assertEqual(w.last_error, '')

        # A widget whose files now name another host for the key gets no key.
        moved = json.loads(json.dumps(bundle))
        moved['settings']['api_key']['host'] = 'cdn.sky.example'
        self.assertEqual(broker._source_inputs(moved, wid).secrets, {'api_key': ''})
        self.assertEqual(broker._source_inputs(bundle, wid).secrets, {'api_key': 's3cr3t/key'})

        # A copy reads the same service with the same key. Removing a widget removes its key; Undo restores it.
        broker._handle_client_op({'op': 'widget_duplicate', 'widget_id': wid})
        copy_id = next(other for other in broker._placed if other != wid)
        self.assertTrue(row(copy_id)['settings_values']['api_key'])
        broker.remove_widget(wid)
        self.assertEqual(broker.secrets.get(wid, 'api_key', 'api.sky.example'), '')
        self.assertTrue(broker.undo_remove_widget()['ok'])
        self.assertEqual(broker.secrets.get(wid, 'api_key', 'api.sky.example'), 's3cr3t/key')
        self.assertEqual(broker._placed[wid].last_good_data, {'temp': '19'})

        # In Create the key is typed on Settings, tried against its host, and reaches the keyring when added.
        seen.clear()
        broker.load_into_studio_draft(bundle, source, trusted=True)
        facts = self._draft(broker)['facts']
        self.assertIn('Sends your API key to api.sky.example and nowhere else. '
                      'It is kept with your saved passwords, not in the widget.', facts)
        self.assertIn('Add your API key under Settings to see real data.', facts)
        broker._handle_client_op({'op': 'draft_setting', 'key': 'api_key', 'value': 'dr4ft-key'})
        _wait_until(lambda: self._draft(broker)['live'], timeout=10, step=0.02)
        draft = self._draft(broker)
        self.assertEqual(seen[-1][0], 'https://api.sky.example/v2/now?q=Lisbon&appid=dr4ft-key')
        self.assertNotIn('dr4ft', json.dumps(draft))
        self.assertTrue(draft['settings_values']['api_key'])
        self.assertNotIn('Add your API key under Settings to see real data.', draft['facts'])
        placed = broker._handle_client_op({'op': 'draft_commit'})
        self.assertEqual(broker.secrets.get(placed['widget_id'], 'api_key', 'api.sky.example'), 'dr4ft-key')
        self.assertEqual(broker._placed[placed['widget_id']].last_good_data, {'temp': '19'})

        # A bundle from elsewhere is shown, not run: a key typed for it is not sent before it is added.
        seen.clear()
        broker.load_into_studio_draft(bundle, source, stamp='Imported Bundle (Review Grants)')
        broker._handle_client_op({'op': 'draft_setting', 'key': 'api_key', 'value': 'imp0rted'})
        time.sleep(0.2)
        self.assertEqual(seen, [])

    def test_63_a_request_that_carries_a_key_stays_on_its_host(self) -> None:
        got: list[tuple[str, str | None]] = []

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                got.append((self.path, self.headers.get('Authorization')))
                if self.path == '/go':
                    self.send_response(302)
                    self.send_header('Location', f'http://localhost:{self.server.server_port}/data')
                    self.end_headers()
                    return
                body = b'{"ok": true}'
                self.send_response(200)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_args):
                pass

        with patch.dict(os.environ, {'LUMEN_WIDGETS_ALLOW_LOOPBACK_HTTP': '1'}), \
                HTTPServer(('127.0.0.1', 0), Handler) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                url, hosts = f'http://127.0.0.1:{server.server_port}/go', ['127.0.0.1', 'localhost']
                key = {'Authorization': 'Bearer k'}
                fetcher = widgets.WidgetHttpFetcher()
                # An ordinary request may follow a redirect to another approved host, headers and all.
                self.assertEqual(fetcher.fetch(url, hosts, headers=key), '{"ok": true}')
                self.assertEqual(got, [('/go', 'Bearer k'), ('/data', 'Bearer k')])
                got.clear()
                with self.assertRaisesRegex(ValueError, 'redirect blocked'):
                    fetcher.fetch(url, hosts, headers=key, pinned=True)
                self.assertEqual(got, [('/go', 'Bearer k')], 'the key never reaches the second host')
            finally:
                server.shutdown()

        # The keyring stand-ins give a key out only for the host it was saved for.
        with tempfile.TemporaryDirectory() as td:
            store = widget_secrets.FileStore(Path(td) / 'keys.json')
            store.put('w-1', 'api_key', ' abc ', 'api.sky.example')
            again = widget_secrets.FileStore(Path(td) / 'keys.json')
            self.assertEqual(again.get('w-1', 'api_key', 'api.sky.example'), 'abc')
            self.assertEqual((again.get('w-1', 'api_key', 'cdn.sky.example'), again.get('w-2', 'api_key', 'api.sky.example')),
                             ('', ''))
            self.assertTrue(again.known('w-1', 'api_key', 'api.sky.example'))
            self.assertEqual(stat.S_IMODE((Path(td) / 'keys.json').stat().st_mode), 0o600)
            again.drop('w-1')
            self.assertFalse(widget_secrets.FileStore(Path(td) / 'keys.json').known('w-1', 'api_key', 'api.sky.example'))
            for bad in ('', 'two\nlines', 'x' * 600):
                with self.assertRaises(widget_secrets.SecretError):
                    store.put('w-1', 'api_key', bad, 'api.sky.example')
            with self.assertRaises(widget_secrets.SecretError):
                store.put('w-1', 'api_key', 'abc', '')


    def test_phase1_size_classes_and_16_cell_validation(self) -> None:
        self.assertEqual(widgets.SIZE_DIMENSIONS, {
            'small': (168, 168),
            'medium': (360, 168),
            'large': (360, 360),
            'wide': (552, 168),
        })
        item = next(c for c in widgets.builtin_catalog() if c['template_id'] == 'clock-world')
        res = widgets.validate_widget_bundle(item['bundle'])
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        self.assertEqual([cid for cid, _ in widgets.CATEGORIES],
                         ['all', 'time_weather', 'productivity', 'system_media', 'utilities_ai'])

    def test_phase1_interactive_primitives(self) -> None:
        bundle = {
            'widget': 1,
            'name': 'Primitives Demo',
            'description': 'Tests toggle, textInput, and carousel step-down.',
            'sizes': ['small', 'medium', 'large', 'wide'],
            'source': {'type': 'none'},
            'grants': {},
            'sample': {'enabled': False, 'note': '', 'items': []},
            'empty': 'Empty',
            'view': {
                'type': 'carousel',
                'stateKey': 'tab',
                'controls': 'auto',
                'pages': [
                    {'title': 'Controls', 'view': {
                        'type': 'column',
                        'gap': 6,
                        'children': [
                            {'type': 'toggle', 'label': 'Sync', 'checked': '$enabled', 'style': 'switch', 'action': 'state.toggle', 'args': {'key': 'enabled'}, 'keep': 1},
                            {'type': 'toggle', 'label': 'Flag', 'checked': '$enabled', 'style': 'pill', 'action': 'state.toggle', 'args': {'key': 'enabled'}, 'sizes': ['medium', 'large', 'wide'], 'keep': 2},
                        ],
                    }},
                    {'title': 'Notes', 'view': {
                        'type': 'column',
                        'gap': 6,
                        'children': [
                            {'type': 'textInput', 'stateKey': 'note', 'placeholder': 'Add note', 'submitLabel': 'Save', 'action': 'state.set_text', 'maxLength': 40, 'clearOnSubmit': True, 'sizes': ['medium', 'large', 'wide'], 'keep': 1},
                            {'type': 'text', 'text': 'Notes ready', 'role': 'caption', 'sizes': ['small'], 'keep': 1},
                        ],
                    }},
                    {'title': 'History', 'view': {
                        'type': 'column',
                        'gap': 6,
                        'children': [
                            {'type': 'text', 'text': 'Recent changes', 'role': 'caption', 'keep': 1},
                        ],
                    }},
                ],
            },
        }
        val = widgets.validate_widget_bundle(bundle)
        self.assertTrue(val['valid'], val.get('errors'))
        self.assertEqual(val['cell_count'], 16)
        small_tree = widgets.solve_widget_layout(bundle, 'small', bundle['sample'])['tree']
        med_tree = widgets.solve_widget_layout(bundle, 'medium', bundle['sample'])['tree']
        self.assertEqual(small_tree['controls'], 'arrows')
        self.assertEqual(med_tree['controls'], 'tabs')

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False)
            try:
                inst = broker.install_widget(bundle, size='medium')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                self.assertEqual(broker.perform_widget_action(wid, 'state.page', {'key': 'tab', 'count': 2, 'delta': 1})['tab'], 1)
                self.assertEqual(broker.perform_widget_action(wid, 'state.page', {'key': 'tab', 'count': 2, 'delta': 1})['tab'], 0)
                self.assertEqual(broker.perform_widget_action(wid, 'state.set_text', {'key': 'note', 'text': 'Hello world', 'maxLength': 5})['note'], 'Hello')
                items = broker.perform_widget_action(wid, 'state.append_item', {'key': 'items', 'text': 'First item'})['items']
                self.assertEqual(items[-1]['title'], 'First item')
            finally:
                broker.shutdown()

    def test_phase1_adaptive_refresh_coalescing_and_zero_wakeups(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            run_dir = root / 'run'
            run_dir.mkdir()
            fake_desktop = SimpleNamespace(workspaces=SimpleNamespace(active=0), switcher=None, views=())
            broker = widgets.WidgetBroker(desktop=fake_desktop, widgets_dir=root / 'widgets', runtime_dir=run_dir, personal=False)
            try:
                clock_item = next(c for c in widgets.builtin_catalog() if c['template_id'] == 'clock-world')
                inst = broker.install_widget(clock_item['bundle'], size='medium')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                pw = broker._placed[wid]
                self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'minute')
                broker.perform_widget_action(wid, 'clock.toggle_seconds', {})
                self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'second')

                polled_a = {
                    'widget': 1, 'name': 'Poll A', 'description': 'A', 'sizes': ['small'],
                    'source': {'type': 'none'}, 'refresh': {'mode': 'polled', 'interval_seconds': 30, 'coalesce_seconds': 15},
                    'sample': {'v': '1'}, 'empty': 'Empty', 'view': {'type': 'text', 'text': '$v'},
                }
                polled_b = {**polled_a, 'name': 'Poll B', 'refresh': {'mode': 'polled', 'interval_seconds': 36, 'coalesce_seconds': 15}}
                ia = broker.install_widget(polled_a, size='small')
                ib = broker.install_widget(polled_b, size='small')
                self.assertTrue(ia['ok'] and ib['ok'])
                scheduled: list[tuple[int, str]] = []
                fake_glib = SimpleNamespace(
                    timeout_add_seconds=lambda secs, cb: (scheduled.append((secs, getattr(cb, '__name__', ''))), len(scheduled))[1],
                    source_remove=lambda _tid: True,
                )
                with patch.object(widgets, 'GLib', fake_glib):
                    now_m = time.monotonic()
                    broker._polled_next_due[ia['widget_id']] = now_m + 30.0
                    broker._polled_next_due[ib['widget_id']] = now_m + 36.0
                    broker._schedule_refresh_timers()
                    polled_calls = [c for c in scheduled if c[1] == '_on_polled_tick']
                    self.assertEqual(len(polled_calls), 1)
                    self.assertGreaterEqual(polled_calls[0][0], 35)

                    scheduled.clear()
                    for w in broker._placed.values():
                        w.occluded = True
                    broker._schedule_refresh_timers()
                    self.assertEqual(scheduled, [])

                    for w in broker._placed.values():
                        w.occluded = False
                    (run_dir / 'locked').write_text('1', encoding='utf-8')
                    broker._schedule_refresh_timers()
                    self.assertEqual(scheduled, [])
            finally:
                broker.shutdown()

    def test_phase1_visibility_scopes_lock_screen_and_privacy(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            run_dir = root / 'run'
            run_dir.mkdir()
            broker = widgets.WidgetBroker(widgets_dir=root / 'widgets', runtime_dir=run_dir, personal=False)
            try:
                clock_item = next(c for c in widgets.builtin_catalog() if c['template_id'] == 'clock-world')
                inst = broker.install_widget(clock_item['bundle'], size='small', visibility='lock_screen')
                self.assertTrue(inst['ok'], inst)
                cid = inst['widget_id']
                snap = broker.snapshot_for_ui()
                cw_ui = next(w for w in snap['widgets'] if w['widget_id'] == cid)
                self.assertFalse(cw_ui['visible'])
                self.assertEqual([w['widget_id'] for w in snap['lock_screen_widgets']], [cid])

                (run_dir / 'locked').write_text('1', encoding='utf-8')
                broker.on_lock_changed(True)
                lock_file = run_dir / widgets.LOCK_WIDGETS_FILENAME
                self.assertTrue(lock_file.is_file())
                self.assertEqual(stat.S_IMODE(lock_file.stat().st_mode), 0o600)
                lock_data = json.loads(lock_file.read_text(encoding='utf-8'))
                self.assertEqual([w['widget_id'] for w in lock_data['widgets']], [cid])
                (run_dir / 'locked').unlink()
                broker.on_lock_changed(False)
                self.assertFalse(lock_file.exists())

                cal_item = next(c for c in widgets.builtin_catalog() if c['template_id'] == 'up-next-calendar')
                self.assertFalse(broker.install_widget(cal_item['bundle'], visibility='lock_screen')['ok'])
                cal_ok = broker.install_widget(cal_item['bundle'], visibility='desktop')
                self.assertTrue(cal_ok['ok'])
                scope_res = broker._handle_client_op({'op': 'widget_scope', 'widget_id': cal_ok['widget_id'], 'visibility': 'both'})
                self.assertFalse(scope_res['ok'])

                mail_bundle = widget_producers.build_bundle('mail_thread')
                self.assertFalse(broker.install_widget(mail_bundle, visibility='both')['ok'])
                keyed_bundle, _ = _keyed_widget()
                self.assertFalse(broker.install_widget(keyed_bundle, visibility='lock_screen')['ok'])
                self.assertFalse(widgets.validate_widget_bundle({**keyed_bundle, 'visibility': 'lock_screen'})['valid'])
            finally:
                broker.shutdown()

    def test_phase1_plugin_registry_and_preview_isolation(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            user_bundles = root / 'user_bundles'
            bdir = user_bundles / 'custom-user-note'
            bdir.mkdir(parents=True)
            (bdir / 'widget.json').write_text(json.dumps({
                'widget': 1, 'id': 'custom-user-note', 'name': 'User Note',
                'description': 'Declarative user bundle', 'category': 'productivity',
                'sizes': ['small', 'medium'], 'source': {'type': 'none'},
                'sample': {'text': 'Hello'}, 'empty': 'Empty',
                'view': {'type': 'text', 'text': '$text'},
            }), encoding='utf-8')
            marker = root / 'should_not_exist'
            (bdir / 'plugin.py').write_text(f'open({str(marker)!r}, "w").write("bad")\nSOURCE_TYPES = ("evil.src",)\n', encoding='utf-8')
            reg = widget_registry.WidgetRegistry(extra_roots=(user_bundles,))
            reg.reload()
            entry = reg.get('custom-user-note')
            self.assertIsNotNone(entry)
            self.assertFalse(entry.trusted)
            self.assertIsNone(entry.module)
            self.assertFalse(marker.exists())
            self.assertNotIn('evil.src', reg.source_types())

            broker = widgets.WidgetBroker(widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False)
            try:
                clock_item = next(c for c in widgets.builtin_catalog() if c['template_id'] == 'clock-world')
                inst = broker.install_widget(clock_item['bundle'], size='medium')
                wid = inst['widget_id']
                res_p = broker.perform_widget_action('__preview__:clock-world', 'state.page', {'key': 'page', 'count': 4, 'index': 3})
                self.assertTrue(res_p['ok'])
                self.assertEqual(res_p['page'], 3)
                self.assertEqual(broker._placed[wid].state.get('page', 0), 0)
                ui = broker.snapshot_for_ui()
                cat_cw = next(c for c in ui['catalog'] if c['template_id'] == 'clock-world')
                self.assertEqual(set(cat_cw['previews'].keys()), {'small', 'medium', 'large', 'wide'})
                self.assertEqual(cat_cw['previews']['wide']['width'], 552)
                self.assertEqual(cat_cw['previews']['medium']['tree']['pageIndex'], 3)
                ui_compact = broker.snapshot_for_ui(include_catalog=False)
                self.assertEqual(ui_compact['catalog'], [])
                self.assertIn('clock-world', broker._catalog_preview_cache)
                cached_entry = broker._catalog_preview_cache['clock-world'][1]
                self.assertIs(next(c for c in broker.snapshot_for_ui()['catalog'] if c['template_id'] == 'clock-world'), cached_entry)
                broker.perform_widget_action('__preview__:clock-world', 'state.page', {'key': 'page', 'count': 4, 'index': 1})
                ui_p1 = broker.snapshot_for_ui()
                cat_cw1 = next(c for c in ui_p1['catalog'] if c['template_id'] == 'clock-world')
                self.assertEqual(cat_cw1['previews']['medium']['tree']['pageIndex'], 1)
            finally:
                broker.shutdown()

    def test_builtin_catalog_cache_hit_and_registry_revision_invalidation(self) -> None:
        from widget_registry import WidgetPluginEntry

        reg = widgets.PLUGIN_REGISTRY
        temp_id = 'tmp-cache-test-widget'
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False)
            try:
                cat1 = widgets.builtin_catalog()
                cat2 = widgets.builtin_catalog()
                self.assertIs(cat1[0], cat2[0])

                ui1 = broker.snapshot_for_ui(include_catalog=True)
                self.assertIn('clock-world', broker._catalog_preview_cache)
                cached_cw = broker._catalog_preview_cache['clock-world'][1]
                ui2 = broker.snapshot_for_ui(include_catalog=True)
                self.assertIs(
                    next(c for c in ui2['catalog'] if c['template_id'] == 'clock-world'),
                    cached_cw,
                )
                self.assertEqual(len(ui1['catalog']), len(ui2['catalog']))

                rev0 = reg.revision
                entry = WidgetPluginEntry(
                    template_id=temp_id,
                    bundle_dir=root / temp_id,
                    manifest={
                        'widget': 1,
                        'id': temp_id,
                        'name': 'Cache Probe',
                        'description': 'Temporary widget for cache invalidation test.',
                        'sizes': ['small', 'medium'],
                        'source': {'type': 'none'},
                        'grants': {},
                        'sample': {'label': 'Ready'},
                        'empty': 'Empty',
                        'view': {'type': 'text', 'text': '$label', 'role': 'heading', 'tone': 'ink', 'keep': 1},
                    },
                    category='utilities_ai',
                    prompt_card='Cache probe widget',
                    keywords=['cache', 'probe'],
                    order=200,
                )
                try:
                    rev1 = reg.register(entry)
                    self.assertGreater(rev1, rev0)
                    cat3 = widgets.builtin_catalog()
                    self.assertIsNot(cat3[0], cat1[0])
                    self.assertIn(temp_id, [c['template_id'] for c in cat3])

                    ui3 = broker.snapshot_for_ui(include_catalog=True)
                    self.assertIn(temp_id, [c['template_id'] for c in ui3['catalog']])
                    self.assertIsNot(broker._catalog_preview_cache['clock-world'][1], cached_cw)
                finally:
                    removed = reg.unregister(temp_id)
                    self.assertTrue(removed)

                rev2 = reg.revision
                self.assertGreater(rev2, rev1)
                cat4 = widgets.builtin_catalog()
                self.assertNotIn(temp_id, [c['template_id'] for c in cat4])
                ui4 = broker.snapshot_for_ui(include_catalog=True)
                self.assertNotIn(temp_id, [c['template_id'] for c in ui4['catalog']])
                self.assertNotIn(temp_id, broker._catalog_preview_cache)

                cached_after_unreg = broker._catalog_preview_cache['clock-world'][1]
                reg.reload()
                self.assertGreater(reg.revision, rev2)
                cat5 = widgets.builtin_catalog()
                self.assertIsNot(cat5[0], cat4[0])
                broker.snapshot_for_ui(include_catalog=True)
                self.assertIsNot(broker._catalog_preview_cache['clock-world'][1], cached_after_unreg)
            finally:
                broker.shutdown()

    def test_broker_shutdown_joins_socket_accept_thread(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False)
            accept_thread = broker._accept_thread
            self.assertIsNotNone(accept_thread)
            self.assertEqual(accept_thread.name, 'lumen-widgets-sock')
            self.assertTrue(accept_thread.is_alive())
            broker.shutdown()
            self.assertFalse(accept_thread.is_alive())

    def test_upower_dbus_signals_refresh_batteries_and_fallback(self) -> None:
        import shutil

        batteries_plugin = widgets.PLUGIN_REGISTRY.get('batteries')
        self.assertIsNotNone(batteries_plugin)
        self.assertIsNotNone(batteries_plugin.module)
        bat_mod = batteries_plugin.module
        bat_manifest = json.loads((batteries_plugin.bundle_dir / 'widget.json').read_text(encoding='utf-8'))

        class _FakeVariant:
            def __init__(self, value: object) -> None:
                self._value = value

            def unpack(self) -> object:
                return self._value

        class _FakeBus:
            def __init__(self) -> None:
                self.closed = False
                self.next_id = 1
                self.subscriptions: list[dict[str, object]] = []
                self.unsubscribed: list[int] = []

            def is_closed(self) -> bool:
                return self.closed

            def signal_subscribe(
                self, sender: object, iface: object, member: object, path: object,
                arg0: object, flags: object, cb: object,
            ) -> int:
                sid = self.next_id
                self.next_id += 1
                self.subscriptions.append({
                    'id': sid,
                    'sender': sender,
                    'iface': iface,
                    'member': member,
                    'path': path,
                    'arg0': arg0,
                    'flags': flags,
                    'cb': cb,
                })
                return sid

            def signal_unsubscribe(self, sid: int) -> None:
                self.unsubscribed.append(sid)

            def emit(self, member: str, path: str, iface: str, params: object = None) -> None:
                for sub in self.subscriptions:
                    if sub['member'] != member:
                        continue
                    if sub['path'] is not None and sub['path'] != path:
                        continue
                    if sub['iface'] != iface:
                        continue
                    sub['cb'](self, 'org.freedesktop.UPower', path, iface, member, params)

        class _FakeGio:
            class BusType:
                SYSTEM = 'system'

            class DBusSignalFlags:
                NONE = 0

            def __init__(self, bus: _FakeBus | None, exc: Exception | None = None) -> None:
                self._bus = bus
                self._exc = exc

            def bus_get_sync(self, bus_type: object, _cancellable: object) -> _FakeBus:
                if self._exc is not None:
                    raise self._exc
                assert bus_type == 'system'
                return self._bus  # type: ignore[return-value]

        def _write_bat(sup: Path, name: str, cap: int, *, scope: str, model: str = '') -> Path:
            d = sup / name
            d.mkdir(parents=True, exist_ok=True)
            (d / 'type').write_text('Battery\n', encoding='utf-8')
            (d / 'status').write_text('Discharging\n', encoding='utf-8')
            (d / 'capacity').write_text(f'{cap}\n', encoding='utf-8')
            (d / 'scope').write_text(f'{scope}\n', encoding='utf-8')
            if model:
                (d / 'model_name').write_text(f'{model}\n', encoding='utf-8')
            return d

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            sup = root / 'power_supply'
            bat0 = _write_bat(sup, 'BAT0', 85, scope='System')
            fake_bus = _FakeBus()
            fake_gio = _FakeGio(fake_bus)
            with patch.object(widgets, 'Gio', fake_gio), patch.object(bat_mod, 'POWER_SUPPLY_DIR', sup):
                broker = widgets.WidgetBroker(widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False)
                try:
                    inst = broker.install_widget(bat_manifest, size='medium')
                    self.assertTrue(inst['ok'], inst)
                    wid = inst['widget_id']
                    pw = broker._placed[wid]

                    self.assertEqual(len(fake_bus.subscriptions), 3)
                    self.assertEqual(
                        {(s['member'], s['iface'], s['path'], s['arg0']) for s in fake_bus.subscriptions},
                        {
                            ('DeviceAdded', widgets.UPOWER_IFACE, widgets.UPOWER_PATH, None),
                            ('DeviceRemoved', widgets.UPOWER_IFACE, widgets.UPOWER_PATH, None),
                            ('PropertiesChanged', widgets.DBUS_PROPERTIES, None, widgets.UPOWER_DEVICE_IFACE),
                        },
                    )
                    self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')
                    self.assertEqual((broker._minute_timer_id, broker._second_timer_id, broker._polled_timer_id), (0, 0, 0))
                    self.assertEqual(pw.last_good_data['dev1_pct'], 85)

                    wakeups0 = pw.wakeup_count
                    # Noisy property update outside watched set must be ignored.
                    fake_bus.emit(
                        'PropertiesChanged',
                        '/org/freedesktop/UPower/devices/battery_BAT0',
                        widgets.DBUS_PROPERTIES,
                        _FakeVariant((widgets.UPOWER_DEVICE_IFACE, {'UpdateTime': 1234}, [])),
                    )
                    self.assertEqual(pw.wakeup_count, wakeups0)

                    # Percentage change pushes an immediate refresh while staying event-driven.
                    (bat0 / 'capacity').write_text('72\n', encoding='utf-8')
                    with patch.object(broker, '_broadcast') as broadcast:
                        fake_bus.emit(
                            'PropertiesChanged',
                            '/org/freedesktop/UPower/devices/battery_BAT0',
                            widgets.DBUS_PROPERTIES,
                            _FakeVariant((widgets.UPOWER_DEVICE_IFACE, {'Percentage': 72.0}, [])),
                        )
                    self.assertEqual(pw.last_good_data['dev1_pct'], 72)
                    self.assertEqual(pw.wakeup_count, wakeups0 + 1)
                    broadcast.assert_called_once()
                    self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')

                    # DeviceAdded and DeviceRemoved update connected peripherals immediately.
                    periph = _write_bat(sup, 'hidpp_battery_0', 64, scope='Device', model='MX Mouse')
                    fake_bus.emit('DeviceAdded', widgets.UPOWER_PATH, widgets.UPOWER_IFACE)
                    self.assertEqual(pw.last_good_data['dev2_name'], 'MX Mouse')
                    self.assertEqual(pw.last_good_data['dev2_pct'], 64)

                    shutil.rmtree(periph)
                    fake_bus.emit('DeviceRemoved', widgets.UPOWER_PATH, widgets.UPOWER_IFACE)
                    self.assertFalse(pw.last_good_data['dev2_visible'])
                finally:
                    broker.shutdown()
            self.assertEqual(len(fake_bus.unsubscribed), 3)
            self.assertEqual(set(fake_bus.unsubscribed), {s['id'] for s in fake_bus.subscriptions})

        # Fallback when system D-Bus / UPower is unavailable.
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            empty_sup = root / 'empty_power_supply'
            empty_sup.mkdir()
            unavailable_gio = _FakeGio(None, RuntimeError('no system bus'))
            with patch.object(widgets, 'Gio', unavailable_gio), patch.object(bat_mod, 'POWER_SUPPLY_DIR', empty_sup):
                broker = widgets.WidgetBroker(widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False)
                try:
                    inst = broker.install_widget(bat_manifest, size='medium')
                    self.assertTrue(inst['ok'], inst)
                    wid = inst['widget_id']
                    pw = broker._placed[wid]
                    self.assertIsNone(broker._upower_bus)
                    self.assertTrue(broker._upower_unavailable)
                    pol_alert = broker.effective_refresh_policy(pw)
                    self.assertEqual(pol_alert['effective_mode'], 'polled')
                    self.assertEqual(pol_alert['interval_seconds'], 30)
                    self.assertEqual(pol_alert['coalesce_seconds'], 15)
                    res_off = broker.perform_widget_action(wid, 'batteries.toggle_alerts', {})
                    self.assertTrue(res_off['ok'])
                    self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')
                finally:
                    broker.shutdown()

    def test_screen_time_compositor_tracker_rollover_privacy_and_fallback(self) -> None:
        from types import SimpleNamespace

        plugin = widgets.PLUGIN_REGISTRY.get('screen-time')
        self.assertIsNotNone(plugin)
        self.assertIsNotNone(plugin.module)
        st_manifest = json.loads((plugin.bundle_dir / 'widget.json').read_text(encoding='utf-8'))

        class _FakeSwitcher:
            def __init__(self) -> None:
                self.listeners: list = []

            def add_windows_listener(self, cb) -> None:
                self.listeners.append(cb)

            def remove_windows_listener(self, cb) -> None:
                if cb in self.listeners:
                    self.listeners.remove(cb)

            def emit(self, wins: list[dict]) -> None:
                for cb in list(self.listeners):
                    cb(list(wins))

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fake_switcher = _FakeSwitcher()
            fake_desktop = SimpleNamespace(switcher=fake_switcher)
            fake_clock = [datetime(2026, 12, 25, 23, 40, 0).astimezone().timestamp()]
            broker = widgets.WidgetBroker(
                desktop=fake_desktop,
                widgets_dir=root / 'widgets',
                runtime_dir=root / 'run',
                out_dir=root / 'out',
                home_dir=root,
                personal=False,
            )
            broker._screen_time_tracker._clock = lambda: fake_clock[0]
            try:
                denied = broker.install_widget(st_manifest, size='medium', visibility='lock_screen')
                self.assertFalse(denied['ok'])
                inst = broker.install_widget(st_manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                pw = broker._placed[wid]
                self.assertEqual(broker.snapshot_for_lock_screen()['widgets'], [])
                self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')
                self.assertEqual((broker._minute_timer_id, broker._second_timer_id, broker._polled_timer_id), (0, 0, 0))

                # Focus Editor at 23:40.
                fake_switcher.emit([{'id': 1, 'app_id': 'LumenEditor', 'title': 'main.py', 'focused': True}])
                self.assertEqual(broker._screen_time_tracker.active_app, 'Editor')
                pol_active = broker.effective_refresh_policy(pw)
                self.assertEqual(pol_active['effective_mode'], 'polled')
                self.assertEqual(pol_active['interval_seconds'], 300)
                self.assertEqual(pol_active['coalesce_seconds'], 120)

                # Switch to Terminal at 23:55 -> credits 15m to Editor on 2026-12-25.
                fake_clock[0] = datetime(2026, 12, 25, 23, 55, 0).astimezone().timestamp()
                fake_switcher.emit([{'id': 2, 'app_id': 'LumenTerminal', 'title': 'bash', 'focused': True}])
                store_file = root / '.local' / 'state' / 'lumenstep' / 'widgets' / 'screen-time.json'
                self.assertTrue(store_file.is_file())
                disk = json.loads(store_file.read_text(encoding='utf-8'))
                self.assertIn('2026-12-25', disk['days'])
                self.assertEqual(disk['days']['2026-12-25']['apps_seconds']['Editor'], 900.0)
                self.assertEqual(pw.last_good_data['active_minutes'], 15)
                self.assertEqual(pw.last_good_data['top_apps_rows_compact'][0]['title'], 'Editor')

                # Cross midnight to 00:20 on 2026-12-26 -> +5m to 2026-12-25, +20m to 2026-12-26.
                fake_clock[0] = datetime(2026, 12, 26, 0, 20, 0).astimezone().timestamp()
                fake_switcher.emit([{'id': 3, 'app_id': 'firefox', 'title': 'Docs', 'focused': True}])
                self.assertEqual(pw.last_good_data['range_label'], 'Today')
                self.assertEqual(pw.last_good_data['active_minutes'], 20)
                self.assertEqual(pw.last_good_data['active_time_text'], '20m')
                self.assertEqual(pw.last_good_data['top_apps_rows_compact'][0]['title'], 'Terminal')
                self.assertEqual(pw.last_good_data['focus_feedback'], 'Live compositor tracker · Desktop only')

                # Yesterday range shows Editor (15m) + Terminal (5m) = 20m.
                broker.perform_widget_action(wid, 'screentime.cycle_range', {})
                self.assertEqual(pw.last_good_data['range_label'], 'Yesterday')
                self.assertEqual(pw.last_good_data['active_minutes'], 20)
                self.assertEqual(
                    [(r['title'], r['detail']) for r in pw.last_good_data['top_apps_rows_compact']],
                    [('Editor', '15m'), ('Terminal', '5m')],
                )

                # 7-Day range shows real 2-day average across 2026-12-25 and 2026-12-26.
                broker.perform_widget_action(wid, 'screentime.cycle_range', {})
                self.assertEqual(pw.last_good_data['range_label'], '7-Day')
                self.assertEqual(pw.last_good_data['active_minutes'], 20)
                self.assertEqual(
                    [(r['title'], r['detail']) for r in pw.last_good_data['top_apps_rows_compact']],
                    [('Terminal', '12m'), ('Editor', '8m')],
                )

                # No focused app returns widget to event-driven rest (0 idle timers).
                fake_switcher.emit([])
                self.assertIsNone(broker._screen_time_tracker.active_app)
                self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')
                self.assertEqual((broker._minute_timer_id, broker._second_timer_id, broker._polled_timer_id), (0, 0, 0))
            finally:
                broker.shutdown()
            self.assertEqual(fake_switcher.listeners, [])

        # Fallback when compositor IPC is absent.
        with tempfile.TemporaryDirectory() as td:
            empty_root = Path(td)
            broker = widgets.WidgetBroker(
                desktop=None,
                widgets_dir=empty_root / 'widgets',
                runtime_dir=empty_root / 'run',
                home_dir=empty_root,
                personal=False,
            )
            try:
                inst = broker.install_widget(st_manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                pw = broker._placed[inst['widget_id']]
                self.assertTrue(widgets._widget_is_private(pw.bundle))
                self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')
                self.assertEqual((broker._minute_timer_id, broker._second_timer_id, broker._polled_timer_id), (0, 0, 0))
                self.assertEqual(pw.last_good_data['active_time_text'], '4h 18m')
            finally:
                broker.shutdown()

    def test_mail_peek_local_store_events_privacy_and_fallback(self) -> None:
        import plistlib
        import sqlite3

        plugin = widgets.PLUGIN_REGISTRY.get('mail-peek')
        self.assertIsNotNone(plugin)
        self.assertIsNotNone(plugin.module)
        mp_manifest = json.loads((plugin.bundle_dir / 'widget.json').read_text(encoding='utf-8'))

        mbox_initial = (
            b'From sender1@example.com Mon Dec 21 09:00:00 2026\n'
            b'From: Alice Carter <alice@example.com>\n'
            b'Subject: Budget follow-up\n'
            b'Date: Mon, 21 Dec 2026 09:00:00 +0000\n'
            b'Message-ID: <m1@example.com>\n'
            b'Status: RO\n'
            b'\n'
            b'Already read notes from Monday.\n\n'
            b'From sender2@example.com Tue Dec 22 10:00:00 2026\n'
            b'From: Ben Rivera <ben@example.com>\n'
            b'Subject: Launch checklist\n'
            b'Date: Tue, 22 Dec 2026 10:00:00 +0000\n'
            b'Message-ID: <m2@example.com>\n'
            b'\n'
            b'Everything is queued for review.\n\n'
            b'From sender3@example.com Tue Dec 22 11:00:00 2026\n'
            b'From: Cara Cho <cara@example.com>\n'
            b'Subject: Flagged read note\n'
            b'Date: Tue, 22 Dec 2026 11:00:00 +0000\n'
            b'Message-ID: <m3@example.com>\n'
            b'\n'
            b'Marked read via .lumen-flags.plist.\n\n'
        )
        mbox_new = (
            b'From sender4@example.com Wed Dec 23 11:00:00 2026\n'
            b'From: Dana Patel <dana@example.com>\n'
            b'Subject: Urgent sign-off\n'
            b'Date: Wed, 23 Dec 2026 11:00:00 +0000\n'
            b'Message-ID: <m4@example.com>\n'
            b'\n'
            b'Please take a quick look at the final draft.\n\n'
        )

        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, {'LUMEN_MAIL_LOCAL_DIR': ''}):
            root = Path(td)
            mail_dir = root / 'Mailboxes'
            mail_dir.mkdir(parents=True)
            inbox = mail_dir / 'Inbox'
            inbox.write_bytes(mbox_initial)
            (mail_dir / '.lumen-flags.plist').write_bytes(
                plistlib.dumps({'Inbox': {'<m3@example.com>': {'unread': False}}}),
            )
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets',
                runtime_dir=root / 'run',
                home_dir=root,
                personal=False,
            )
            try:
                denied = broker.install_widget(mp_manifest, size='medium', visibility='lock_screen')
                self.assertFalse(denied['ok'])
                inst = broker.install_widget(mp_manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                pw = broker._placed[wid]
                self.assertEqual(broker.snapshot_for_lock_screen()['widgets'], [])
                self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')
                self.assertEqual((broker._minute_timer_id, broker._second_timer_id, broker._polled_timer_id), (0, 0, 0))

                self.assertEqual(pw.last_good_data['unread_count'], 1)
                self.assertEqual(pw.last_good_data['refresh_label'], 'Event-driven · Local Mail')
                self.assertEqual(pw.last_good_data['selected_sender'], 'Cara Cho')
                self.assertEqual(pw.last_good_data['messages_rows'][1]['title'], 'Ben Rivera · Launch checklist')

                # Click-to-open hook preserves target message id and leaves mbox bytes untouched.
                res_open = broker.perform_widget_action(
                    wid, 'mail_peek.open_message', {'message_id': 'mbox:Inbox:1'},
                )
                self.assertTrue(res_open['ok'], res_open)
                self.assertEqual(res_open['message_id'], 'mbox:Inbox:1')
                self.assertEqual(inbox.read_bytes(), mbox_initial)

                # New mail arrival triggers immediate event-driven refresh with zero idle timers.
                inbox.write_bytes(mbox_initial + mbox_new)
                with patch.object(broker, '_broadcast') as broadcast:
                    broker._on_mail_store_changed()
                broadcast.assert_called_once()
                self.assertEqual(pw.last_good_data['unread_count'], 2)
                self.assertEqual(pw.last_good_data['selected_sender'], 'Dana Patel')
                self.assertEqual(pw.last_good_data['selected_subject'], 'Urgent sign-off')
                self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')
                self.assertEqual((broker._minute_timer_id, broker._second_timer_id, broker._polled_timer_id), (0, 0, 0))
            finally:
                broker.shutdown()

        # Read-only SQLite library.sqlite bridge.
        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, {'LUMEN_MAIL_LOCAL_DIR': ''}):
            root2 = Path(td)
            db_dir = root2 / '.local' / 'share' / 'lumenstep' / 'library' / 'acct1'
            db_dir.mkdir(parents=True)
            db_path = db_dir / 'library.sqlite'
            conn = sqlite3.connect(str(db_path))
            try:
                conn.execute('CREATE TABLE pages (source TEXT, reply TEXT)')
                conn.execute(
                    'INSERT INTO pages VALUES (?, ?)',
                    ('mail:inbox', json.dumps({
                        'rows': [
                            {
                                'id': 'r1',
                                'title': 'Invoice ready',
                                'subtitle': 'Billing Team',
                                'detail': 'Statement for December is attached.',
                                'date': 'Thu, 24 Dec 2026 08:30:00 +0000',
                                'unread': True,
                            },
                            {
                                'id': 'r2',
                                'title': 'Secret row',
                                'subtitle': 'Hidden',
                                'restricted': True,
                                'unread': True,
                            },
                        ],
                    })),
                )
                conn.execute(
                    'INSERT INTO pages VALUES (?, ?)',
                    ('calendar:primary', json.dumps({'rows': [{'id': 'c1', 'title': 'Ignore me', 'unread': True}]})),
                )
                conn.commit()
            finally:
                conn.close()
            broker = widgets.WidgetBroker(
                widgets_dir=root2 / 'widgets',
                runtime_dir=root2 / 'run',
                home_dir=root2,
                personal=False,
            )
            try:
                inst = broker.install_widget(mp_manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                pw = broker._placed[inst['widget_id']]
                self.assertEqual(pw.last_good_data['unread_count'], 1)
                self.assertEqual(pw.last_good_data['selected_sender'], 'Billing Team')
                self.assertEqual(pw.last_good_data['selected_subject'], 'Invoice ready')
                self.assertEqual(pw.last_good_data['refresh_label'], 'Event-driven · Local Mail')
            finally:
                broker.shutdown()

        # Fallback when local Mail store is missing.
        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, {'LUMEN_MAIL_LOCAL_DIR': ''}):
            empty_root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=empty_root / 'widgets',
                runtime_dir=empty_root / 'run',
                home_dir=empty_root,
                personal=False,
            )
            try:
                inst = broker.install_widget(mp_manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                pw = broker._placed[inst['widget_id']]
                self.assertTrue(widgets._widget_is_private(pw.bundle))
                self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')
                self.assertEqual((broker._minute_timer_id, broker._second_timer_id, broker._polled_timer_id), (0, 0, 0))
                self.assertEqual(pw.last_good_data['unread_count'], 3)
                self.assertEqual(pw.last_good_data['selected_sender'], 'Maya Lin')
                self.assertEqual(pw.last_good_data['refresh_label'], 'Event-driven · Desktop only')
            finally:
                broker.shutdown()

    def test_news_rss_live_fetch_cache_backoff_and_offline_fallback(self) -> None:
        plugin = widgets.PLUGIN_REGISTRY.get('news-rss')
        self.assertIsNotNone(plugin)
        manifest = json.loads((plugin.bundle_dir / 'widget.json').read_text(encoding='utf-8'))

        rss_xml = (
            b'<?xml version="1.0" encoding="UTF-8"?>'
            b'<rss version="2.0"><channel><title>Tech Feed</title>'
            b'<item><title>Kernel &amp; Wayland Pacing</title>'
            b'<link>https://news.example.org/post-1</link>'
            b'<description>&lt;b&gt;Fast&lt;/b&gt; desktop frames.</description>'
            b'<pubDate>Sat, 26 Dec 2026 05:30:00 +0000</pubDate></item>'
            b'<item><title>Unsafe Link</title>'
            b'<link>javascript:alert(1)</link>'
            b'<description>Should be dropped.</description></item>'
            b'</channel></rss>'
        )
        atom_xml = (
            b'<?xml version="1.0" encoding="UTF-8"?>'
            b'<feed xmlns="http://www.w3.org/2005/Atom"><title>Science Feed</title>'
            b'<entry><title>Duplicate Link Item</title>'
            b'<link rel="alternate" href="https://news.example.org/post-1/"/>'
            b'<summary>Older duplicate should dedupe.</summary>'
            b'<updated>2026-12-26T04:00:00Z</updated></entry>'
            b'<entry><title>Exoplanet Spectrum Map</title>'
            b'<link rel="alternate" href="https://science.example.org/exo"/>'
            b'<summary>Infrared carbon signatures.</summary>'
            b'<updated>2026-12-26T05:45:00Z</updated></entry>'
            b'</feed>'
        )

        # Opt-in default stays strictly offline with mock stories.
        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, {'LUMEN_WIDGETS_LIVE_NETWORK': '', 'LUMEN_WIDGET_NEWS_LIVE': '', 'LUMEN_WIDGETS_OFFLINE': ''}):
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', home_dir=root, personal=False,
            )
            try:
                inst = broker.install_widget(manifest, size='large', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                pw = broker._placed[inst['widget_id']]
                self.assertEqual(pw.last_good_data['refresh_label'], 'Polled every 15 min · Coalesced 5 min')
                self.assertEqual(pw.last_good_data['selected_title'], 'Wayland cuts frame lag across laptops')
            finally:
                broker.shutdown()

        # Live RSS + Atom fetch, deduplication, cache persistence, and HTTP 503 exponential backoff.
        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, {'LUMEN_WIDGETS_LIVE_NETWORK': '', 'LUMEN_WIDGET_NEWS_LIVE': '', 'LUMEN_WIDGETS_OFFLINE': ''}):
            root = Path(td)
            now_box = [datetime(2026, 12, 26, 6, 0, 0, tzinfo=timezone.utc).timestamp()]
            calls: list[str] = []
            mode_box = ['ok']

            def transport(url: str, _headers: dict, _timeout: float):
                calls.append(url)
                if mode_box[0] == 'fail':
                    return (503, {}, b'Unavailable')
                if 'tech' in url:
                    return (200, {}, rss_xml)
                return (200, {}, atom_xml)

            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', home_dir=root, personal=False,
            )
            try:
                broker.configure_news_rss(enabled=True, transport=transport, clock=lambda: now_box[0])
                inst = broker.install_widget(manifest, size='large', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                pw = broker._placed[wid]
                init_fut = broker._network_futures.get(wid)
                if init_fut is not None:
                    init_fut.result(timeout=5.0)
                calls.clear()
                pw.state['feeds'] = [
                    {'id': 'f-tech', 'name': 'Tech Wire', 'category': 'Tech', 'url': 'https://tech.example.org/rss.xml', 'enabled': True},
                    {'id': 'f-sci', 'name': 'Sci Wire', 'category': 'Science', 'url': 'https://science.example.org/atom.xml', 'enabled': True},
                ]
                broker._refresh_widget(pw, reason='action')
                fut = broker._network_futures.get(wid)
                self.assertIsNotNone(fut)
                fut.result(timeout=5.0)
                self.assertEqual(len(calls), 2)
                self.assertEqual(pw.last_good_data['refresh_label'], 'Live RSS · 15 min')
                self.assertEqual(pw.last_good_data['story_count_label'], '2 stories')
                self.assertEqual(pw.last_good_data['selected_title'], 'Exoplanet Spectrum Map')
                cache_file = root / '.local' / 'state' / 'lumenstep' / 'widgets' / 'news-rss-cache.json'
                self.assertTrue(cache_file.is_file())

                # Category filter and click-through open hook work on live stories.
                broker.perform_widget_action(wid, 'newsrss.set_category', {'category': 'Tech'})
                self.assertEqual(pw.last_good_data['selected_title'], 'Kernel & Wayland Pacing')
                res_open = broker.perform_widget_action(wid, 'newsrss.open_article', {})
                self.assertTrue(res_open['ok'])
                self.assertEqual(res_open['url'], 'https://news.example.org/post-1')

                # HTTP 503 failure triggers exponential backoff and serves stale cache.
                mode_box[0] = 'fail'
                now_box[0] += 901.0
                calls.clear()
                broker._fetch_news_rss_async(wid, pw.state['feeds'])
                self.assertEqual(len(calls), 2)
                self.assertEqual(pw.last_good_data['refresh_label'], 'Cached RSS · Offline')
                st1 = broker._net_guard.status_for('rss:https://tech.example.org/rss.xml')
                self.assertEqual(st1['failures'], 1)
                self.assertAlmostEqual(st1['next_allowed_ts'] - now_box[0], 30.0, delta=0.1)

                # Immediate retry inside cooldown must not hit transport.
                calls.clear()
                broker._fetch_news_rss_async(wid, pw.state['feeds'])
                self.assertEqual(calls, [])

                # Second failure after 30s doubles backoff to 60s.
                now_box[0] += 31.0
                broker._fetch_news_rss_async(wid, pw.state['feeds'])
                st2 = broker._net_guard.status_for('rss:https://tech.example.org/rss.xml')
                self.assertEqual(st2['failures'], 2)
                self.assertAlmostEqual(st2['next_allowed_ts'] - now_box[0], 60.0, delta=0.1)
            finally:
                broker.shutdown()

    def test_stocks_finance_live_quotes_rate_limit_throttle_and_fallback(self) -> None:
        from urllib.error import HTTPError

        plugin = widgets.PLUGIN_REGISTRY.get('stocks-finance')
        self.assertIsNotNone(plugin)
        manifest = json.loads((plugin.bundle_dir / 'widget.json').read_text(encoding='utf-8'))

        # Unconfigured broker falls back cleanly to offline mock feed.
        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, {'LUMEN_WIDGETS_LIVE_NETWORK': '', 'LUMEN_WIDGET_STOCKS_LIVE': '', 'LUMEN_WIDGET_STOCKS_ENDPOINT': '', 'LUMEN_WIDGETS_OFFLINE': ''}):
            empty_root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=empty_root / 'widgets', runtime_dir=empty_root / 'run', home_dir=empty_root, personal=False,
            )
            try:
                inst = broker.install_widget(manifest, size='large', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                pw = broker._placed[inst['widget_id']]
                self.assertEqual(pw.last_good_data['focus_price'], '$192.42')
                self.assertEqual(pw.last_good_data['offline_caption'], 'Offline mock feed · Refreshes every 5 min')
            finally:
                broker.shutdown()

        # Live pluggable provider, market-hours throttling, coalescing, HTTP 429 Retry-After, and disk cache reload.
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            wed_open = datetime(2026, 12, 23, 16, 0, 0, tzinfo=timezone.utc).timestamp()  # 11:00 EST
            sat_closed = datetime(2026, 12, 26, 16, 0, 0, tzinfo=timezone.utc).timestamp()  # Sat 11:00 EST
            now_box = [wed_open]
            call_count = [0]
            mode_box = ['ok']

            class _FakeQuoteProvider:
                def fetch_quotes(self, symbols: list[str]) -> dict:
                    call_count[0] += 1
                    if mode_box[0] == '429':
                        raise HTTPError(
                            'https://quotes.example.org/v1', 429, 'Too Many Requests',
                            {'Retry-After': '180'}, None,
                        )
                    return {
                        'AAPL': {'name': 'Apple Inc.', 'price': 210.50, 'series': {
                            '1D': [205.0, 208.0, 210.5],
                            '1W': [200.0, 206.0, 210.5],
                            '1M': [195.0, 204.0, 210.5],
                        }},
                    }

            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', home_dir=root, personal=False,
            )
            try:
                broker.configure_stocks_feed(
                    provider=_FakeQuoteProvider(), enabled=True, clock=lambda: now_box[0],
                )
                inst = broker.install_widget(manifest, size='large', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                pw = broker._placed[wid]
                fut = broker._network_futures.get(wid)
                self.assertIsNotNone(fut)
                fut.result(timeout=5.0)

                self.assertEqual(call_count[0], 1)
                self.assertEqual(pw.last_good_data['focus_price'], '$210.50')
                self.assertEqual(pw.last_good_data['offline_caption'], 'Live quotes · Market hours')
                cache_file = root / '.local' / 'state' / 'lumenstep' / 'widgets' / 'stocks-finance-cache.json'
                self.assertTrue(cache_file.is_file())

                # Market-hours throttling: 300s open vs 900s closed.
                self.assertEqual(broker.effective_refresh_policy(pw)['interval_seconds'], 300)
                now_box[0] = sat_closed
                pol_closed = broker.effective_refresh_policy(pw)
                self.assertEqual(pol_closed['interval_seconds'], 900)
                self.assertEqual(pol_closed['coalesce_seconds'], 300)

                # Coalescing guard skips duplicate fetch inside min_interval.
                now_box[0] = wed_open + 120.0
                broker._fetch_stocks_async(wid, ['AAPL'])
                self.assertEqual(call_count[0], 1)

                # HTTP 429 honors Retry-After and keeps cached quote visible.
                now_box[0] = wed_open + 305.0
                mode_box[0] = '429'
                broker._fetch_stocks_async(wid, ['AAPL'])
                self.assertEqual(call_count[0], 2)
                st = broker._net_guard.status_for('stocks:quotes')
                self.assertEqual(st['last_status'], 429)
                self.assertAlmostEqual(st['next_allowed_ts'] - now_box[0], 180.0, delta=0.1)
                self.assertEqual(pw.last_good_data['focus_price'], '$210.50')
                self.assertEqual(pw.last_good_data['offline_caption'], 'Cached quotes · Offline')
            finally:
                broker.shutdown()

            # Fresh offline broker reloads persisted disk cache.
            offline_broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', home_dir=root, personal=False,
            )
            try:
                inst2 = offline_broker.install_widget(manifest, size='large', visibility='desktop')
                pw2 = offline_broker._placed[inst2['widget_id']]
                self.assertEqual(pw2.last_good_data['focus_price'], '$210.50')
                self.assertEqual(pw2.last_good_data['offline_caption'], 'Cached quotes · Offline')
            finally:
                offline_broker.shutdown()

    def test_ask_gemini_async_bridge_event_mode_privacy_and_fallback(self) -> None:
        from types import SimpleNamespace

        plugin = widgets.PLUGIN_REGISTRY.get('ask-gemini')
        self.assertIsNotNone(plugin)
        # It only gives examples so far. It is not offered, though one on a desktop still works.
        self.assertFalse(plugin.available)
        self.assertNotIn('ask-gemini', {item['template_id'] for item in widgets.builtin_catalog()})
        manifest = json.loads((plugin.bundle_dir / 'widget.json').read_text(encoding='utf-8'))

        # Unconfigured broker falls back to offline stub synchronously with 0 idle timers.
        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, {'LUMEN_WIDGETS_LIVE_NETWORK': '', 'LUMEN_WIDGET_GEMINI_LIVE': '', 'LUMEN_GEMINI_API_KEY': ''}):
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', home_dir=root, personal=False,
            )
            try:
                denied = broker.install_widget(manifest, size='wide', visibility='lock_screen')
                self.assertFalse(denied['ok'])
                inst = broker.install_widget(manifest, size='wide', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                pw = broker._placed[wid]
                self.assertEqual(broker.snapshot_for_lock_screen()['widgets'], [])
                self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')
                self.assertEqual((broker._minute_timer_id, broker._second_timer_id, broker._polled_timer_id), (0, 0, 0))

                res_stub = broker.perform_widget_action(wid, 'gemini.submit', {'text': 'Hello offline'})
                self.assertTrue(res_stub['ok'])
                self.assertEqual(pw.last_good_data['status_line'], 'Gemini Stub · Offline')
                self.assertIn('Hello offline', pw.last_good_data['response_preview'])
            finally:
                broker.shutdown()

        # Gated async GeminiProvider returns immediately, then publishes result on completion.
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            gate = threading.Event()
            mode_box = ['ok']

            class _AsyncGeminiProvider:
                model_name = 'Gemini Live'

                def query(self, prompt: str, *, mode: str = 'ask', context: dict | None = None) -> dict:
                    gate.wait(timeout=3.0)
                    if mode_box[0] == 'fail':
                        raise ConnectionError('network down')
                    return {
                        'text': f'Live[{mode}]: {prompt}',
                        'model': self.model_name,
                        'status': 'Online',
                        'mode': mode,
                    }

            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', home_dir=root, personal=False,
            )
            try:
                broker.set_gemini_provider(_AsyncGeminiProvider(), enabled=True)
                inst = broker.install_widget(manifest, size='wide', visibility='desktop')
                wid = inst['widget_id']
                pw = broker._placed[wid]
                with patch.object(broker, '_publish_soon') as pub:
                    res = broker.perform_widget_action(wid, 'gemini.submit', {'text': 'Summarize build'})
                    self.assertTrue(res['ok'])
                    self.assertTrue(res['pending'])
                    self.assertEqual(pw.last_good_data['status_line'], 'Gemini Stub · Thinking…')
                    gate.set()
                    broker._network_futures[wid].result(timeout=5.0)
                pub.assert_called()
                self.assertEqual(pw.last_good_data['response_preview'], 'Live[ask]: Summarize build')
                self.assertEqual(pw.last_good_data['status_line'], 'Gemini Live · Online')
                self.assertEqual(broker.effective_refresh_policy(pw)['effective_mode'], 'event')
                self.assertEqual((broker._minute_timer_id, broker._second_timer_id, broker._polled_timer_id), (0, 0, 0))

                # Failing live provider falls back cleanly to stub preview with offline error.
                mode_box[0] = 'fail'
                broker.perform_widget_action(wid, 'gemini.submit', {'text': 'Offline fallback'})
                broker._network_futures[wid].result(timeout=5.0)
                self.assertEqual(pw.last_good_data['provider_status'], 'Offline')
                self.assertTrue(pw.last_good_data['has_error'])
                self.assertIn('Offline fallback', pw.last_good_data['response_preview'])
            finally:
                gate.set()
                broker.shutdown()

        # Connected local LumenAssistant bridge routes prompts through assistant_drivers.
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fake_assistant = SimpleNamespace(
                provider_id='local',
                provider_name='Local Agent',
                model='gemma-3',
                model_label='Gemma 3',
                effort='',
                provider_spec={'id': 'local', 'name': 'Local Agent', 'binary': 'local', 'protocol': 'local'},
            )
            fake_desktop = SimpleNamespace(assistant=fake_assistant)
            import assistant_drivers

            broker = widgets.WidgetBroker(
                desktop=fake_desktop,
                widgets_dir=root / 'widgets',
                runtime_dir=root / 'run',
                home_dir=root,
                personal=False,
            )
            try:
                inst = broker.install_widget(manifest, size='wide', visibility='desktop')
                wid = inst['widget_id']
                pw = broker._placed[wid]
                with patch.object(assistant_drivers, 'execute_provider_turn', return_value={'text': 'Assistant answer'}) as exec_turn:
                    res = broker.perform_widget_action(wid, 'gemini.quick_action', {'mode': 'explain', 'text': 'Layer shell'})
                    self.assertTrue(res['ok'])
                    self.assertTrue(res['pending'])
                    broker._network_futures[wid].result(timeout=5.0)
                exec_turn.assert_called_once()
                self.assertEqual(pw.last_good_data['response_preview'], 'Assistant answer')
                self.assertEqual(pw.last_good_data['provider_status'], 'Assistant')
            finally:
                broker.shutdown()


def _counter_widget(title: str = 'Sprint Counter') -> tuple[dict, str]:
    """A scripted widget with state, two actions and a wall time."""
    source = f'''from datetime import datetime
from lumen_widget import Widget

w = Widget()


def shown(ctx, count, updated):
    return {{'headline': str(ctx.settings.get('headline', {title!r})), 'count': count,
            'goal': max(1, int(ctx.settings.get('goal', 5))), 'updated': updated}}


@w.refresh
def refresh(ctx):
    return shown(ctx, int(ctx.state.get('count', 1)), 'Updated ' + ctx.format_time(datetime.now()))


@w.action('increment')
def increment(ctx, args):
    count = int(ctx.state.get('count', 1)) + 1
    return {{'state': {{'count': count}}, 'data': shown(ctx, count, 'Updated just now')}}


@w.action('reset')
def reset(ctx, args):
    return {{'state': {{'count': 0}}, 'data': shown(ctx, 0, 'Reset just now')}}
'''
    bundle = {
        'widget': 1, 'name': title, 'description': 'Counts sprints.', 'sizes': ['small', 'wide', 'large'],
        'source': {'type': 'python', 'file': 'source.py'}, 'grants': {},
        'settings': {'headline': {'type': 'text', 'label': 'Title', 'default': title},
                     'goal': {'type': 'number', 'label': 'Target', 'default': 5}},
        'sample': {'headline': title, 'count': 2, 'goal': 5, 'updated': 'Updated 12:00'},
        'empty': 'Ready',
        'view': {'type': 'column', 'gap': 6, 'children': [
            {'type': 'text', 'text': '$headline', 'role': 'action', 'tone': 'ink', 'icon': 'sparkle', 'keep': 1},
            {'type': 'row', 'gap': 8, 'keep': 1, 'children': [
                {'type': 'number', 'value': '$count', 'role': 'title', 'tone': 'accent', 'keep': 1},
                {'type': 'button', 'label': '+1', 'icon': 'plus', 'style': 'primary',
                 'action': 'provider:increment', 'keep': 1},
                {'type': 'button', 'label': 'Reset', 'style': 'subtle', 'action': 'provider:reset', 'keep': 3},
            ]},
            {'type': 'progress', 'value': '$count', 'max': '$goal', 'label': '$updated', 'style': 'linear',
             'tone': 'accent', 'keep': 2},
        ]},
    }
    return bundle, source




# Canned answers in the shape the real services return. No test reaches a network.
_SPRINGFIELDS = {'results': [
    {'name': 'Springfield', 'admin1': 'Missouri', 'country': 'United States', 'country_code': 'US',
     'latitude': 37.2, 'longitude': -93.3},
    {'name': 'Springfield', 'admin1': 'Illinois', 'country': 'United States', 'country_code': 'US',
     'latitude': 39.8, 'longitude': -89.6},
]}
_FORECAST = {
    'current': {'time': '2026-12-23T14:00', 'temperature_2m': 71.6, 'apparent_temperature': 73.2,
                'relative_humidity_2m': 60, 'weather_code': 2, 'wind_speed_10m': 8.4, 'is_day': 1},
    'daily': {'time': [f'2026-12-{day}' for day in range(23, 29)],
              'temperature_2m_max': [75, 70, 68, 72, 77, 64], 'temperature_2m_min': [60, 58, 51, 55, 62, 48],
              'weather_code': [2, 61, 0, 3, 95, 71],
              'precipitation_probability_max': [20, 80, 0, 10, 70, 40]},
}
_HOME = {'name': 'Springfield', 'region': 'Illinois', 'country': 'United States', 'country_code': 'US',
         'latitude': 39.8, 'longitude': -89.65, 'timezone': 'America/Chicago'}
_RATES = {'amount': 1.0, 'base': 'USD', 'date': '2026-12-23', 'rates': {'EUR': 0.9365}}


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


def _find_atspi_app(part: str):
    import gi
    gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi
    Atspi.init()
    desktop = Atspi.get_desktop(0)
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app and part in (app.get_name() or ''):
            return app
    return None


def _atspi_nodes(node, depth: int = 0):
    if node is None or depth > 40:
        return
    yield node
    try:
        count = node.get_child_count()
    except Exception:
        return
    for i in range(count):
        try:
            child = node.get_child_at_index(i)
        except Exception:
            continue
        yield from _atspi_nodes(child, depth + 1)


def _atspi_find(app, role: str, name: str = ''):
    """The first accessible whose role and name contain these words, read fresh."""
    try:
        app.clear_cache()
    except Exception:
        pass
    for node in _atspi_nodes(app):
        try:
            if role in (node.get_role_name() or '').lower() and name in (node.get_name() or ''):
                return node
        except Exception:
            continue
    return None


def _atspi_focused(app) -> list[str] | None:
    """Role and name of the control that has keyboard focus."""
    from gi.repository import Atspi
    try:
        app.clear_cache()
    except Exception:
        pass
    for node in _atspi_nodes(app):
        try:
            if node.get_state_set().contains(Atspi.StateType.FOCUSED):
                return [node.get_role_name() or '', node.get_name() or '']
        except Exception:
            continue
    return None


def _atspi_text(app) -> str:
    """What the app's text views hold, as assistive tools read it."""
    from gi.repository import Atspi
    try:
        app.clear_cache()
    except Exception:
        pass
    found = []
    for node in _atspi_nodes(app):
        try:
            if node.get_role_name() == 'text' and node.get_text_iface() is not None:
                found.append(Atspi.Text.get_text(node, 0, 2000))
        except Exception:
            continue
    return '\n'.join(found)


def _changed_width(first: Path, second: Path) -> int:
    """Width in pixels of the widest thing that moved between two captures, below the panel."""
    from PIL import Image, ImageChops
    with Image.open(first) as a, Image.open(second) as b:
        top = 48 * a.height // 900
        box = ImageChops.difference(a.convert('RGB'), b.convert('RGB')).crop((0, top, a.width, a.height)).getbbox()
    return 0 if box is None else box[2] - box[0]


def _keyed_widget() -> tuple[dict, str]:
    """A widget whose service wants a key the owner has to supply."""
    address = 'https://api.acme.example/v1/reading?unit={settings.unit}&key={secret.api_key}'
    source = (f'URL = "{address}"\n'
              'def load(ctx):\n'
              '    if not ctx.fetched(URL):\n'
              '        return None\n'
              '    return {"reading": str(ctx.http_json(URL)["value"]), "unit": str(ctx.settings.get("unit", ""))}\n')
    bundle = {
        'widget': 1, 'name': 'Acme Reading', 'description': 'The latest reading from an Acme account.',
        'sizes': ['small', 'wide'], 'preferred_size': 'wide',
        'source': {'type': 'python', 'file': 'source.py', 'urls': [address], 'refresh_seconds': 900},
        'grants': {'hosts': ['api.acme.example']},
        'settings': {'unit': {'type': 'text', 'label': 'Unit', 'default': 'kWh'},
                     'api_key': {'type': 'secret', 'label': 'API key', 'help': 'From acme.example'}},
        'sample': {'reading': '412', 'unit': 'kWh'}, 'empty': 'No reading yet',
        'view': {'type': 'column', 'gap': 4, 'children': [
            {'type': 'text', 'text': 'Acme', 'role': 'medium', 'tone': 'secondary', 'icon': 'chart', 'keep': 1},
            {'type': 'number', 'value': '$reading', 'unit': '$unit', 'role': 'display', 'keep': 1}]},
    }
    return bundle, source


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
            ('daily-question', 'wide', 864, 252),
            ('up-next-calendar', 'medium', 1056, 444),
        ]):
            _widget_rpc(sock_path, {'op': 'place_template', 'template_id': tid, 'customize_first': False})
            snap = _wait_until(
                lambda: (lambda s: s if len(s['widgets']) == idx + 1 else None)(_widget_rpc(sock_path)),
                timeout=4.0,
            )
            wid = snap['widgets'][-1]['widget_id']
            _widget_rpc(sock_path, {'op': 'widget_resize', 'widget_id': wid, 'size': sz})
            _widget_rpc(sock_path, {'op': 'widget_move', 'widget_id': wid, 'x': px, 'y': py})

        _wait_until(lambda: len(_pgrep_widgets()) == 1, timeout=10.0)
        time.sleep(1.0)

        # Minimize startup Editor window first so the desktop widgets and Dusk wallpaper are in full view!
        # It would open over the cards later if it was not there yet.
        _wait_until(lambda: subprocess.run(['wlrctl', 'toplevel', 'find', 'app_id:LumenEditor'],
                                           check=False).returncode == 0, timeout=20.0)
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:LumenEditor'], check=True)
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

        # 3b. Start typing on entry to Browse Widgets, then check persistent focus,
        #     live size preview switch (Wide 3x1), and live carousel tab click (Alarms).
        studio_b = _wait_until(_find_atspi_widgets_app, timeout=8.0)
        assert studio_b is not None
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenWidgets'], check=False)
        time.sleep(0.2)
        focused_after = _wait_until(
            lambda: (lambda f: f if f and f[0] == 'entry' else None)(_atspi_focused(studio_b)),
            timeout=4.0,
        )
        assert focused_after is not None, f'Search failed to focus: {_atspi_focused(studio_b)}'
        subprocess.run(['wtype', '-s', '120', 'clock'], check=True)
        time.sleep(0.5)
        focused_typing = _atspi_focused(studio_b)
        assert focused_typing is not None and focused_typing[0] == 'entry', f'Search lost focus: {focused_typing}'
        assert _atspi_find(studio_b, 'button', 'Add Clock & World Clocks') is not None
        assert _atspi_find(studio_b, 'button', 'Add Folder Watch') is None
        wide_seg = _atspi_find(studio_b, 'button', 'Wide')
        assert wide_seg is not None, 'Wide size segment missing in Browse preview'
        assert wide_seg.get_action_iface().do_action(0)
        time.sleep(0.4)
        alarms_tab = _atspi_find(studio_b, 'button', 'Alarms')
        assert alarms_tab is not None, 'Alarms carousel tab missing in live preview'
        assert alarms_tab.get_action_iface().do_action(0)
        time.sleep(0.5)
        _grim(shots_dir / 'widgets-studio-browse-clock-preview.png')

        # A temporary compact page must not overwrite an intentional fold or reset the preview.
        from gi.repository import Atspi

        def catalog_button(name: str):
            return _wait_until(lambda: _atspi_find(studio_b, 'button', name), timeout=5.0)

        assert catalog_button('Hide Widget List').get_action_iface().do_action(0)
        catalog_button('Show Widget List')
        subprocess.run(['wtype', '-k', 'F10'], check=True)
        back = catalog_button('Back to Widgets')
        _grim(shots_dir / 'widgets-studio-browse-compact-preview.png')
        assert back.get_component_iface().grab_focus()
        subprocess.run(['wtype', '-M', 'alt', '-k', 'Left', '-m', 'alt'], check=True)
        assert catalog_button('Preview Widget')
        assert _atspi_find(studio_b, 'button', 'Customize Clock & World Clocks') is None
        _grim(shots_dir / 'widgets-studio-browse-compact-list.png')
        subprocess.run(['wtype', '-M', 'alt', '-k', 'Right', '-m', 'alt'], check=True)
        assert catalog_button('Back to Widgets')
        assert catalog_button('Customize Clock & World Clocks')
        # Using the visible button after a search must also leave Forward usable.
        subprocess.run(['wtype', '-M', 'ctrl', '-k', 'f', '-m', 'ctrl'], check=True)
        assert catalog_button('Back to Widgets').get_action_iface().do_action(0)
        catalog_button('Preview Widget')
        subprocess.run(['wtype', '-M', 'alt', '-k', 'Right', '-m', 'alt'], check=True)
        assert catalog_button('Back to Widgets').get_action_iface().do_action(0)
        subprocess.run(['wtype', '-M', 'ctrl', '-k', 'f', '-m', 'ctrl', '-s', '150', '-k', 'Return'], check=True)
        catalog_button('Back to Widgets')
        catalog_button('Customize Clock & World Clocks')
        subprocess.run(['wtype', '-k', 'F9'], check=True)
        catalog_button('Show Widget List')
        subprocess.run(['wtype', '-M', 'ctrl', '-k', 'b', '-m', 'ctrl'], check=True)
        catalog_button('Hide Widget List')
        assert catalog_button('Wide').get_state_set().contains(Atspi.StateType.SELECTED)
        catalog_button('Alarms')
        clear_btn = _atspi_find(studio_b, 'button', 'Clear Search')
        if clear_btn is not None:
            clear_btn.get_action_iface().do_action(0)
        else:
            subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenWidgets'], check=False)
            subprocess.run(['wtype', '-s', '120', '-k', 'Escape', '-s', '200'], check=True)
        time.sleep(0.2)

        # 4. Create My Widget. It starts empty, the assistant writes a widget while its progress shows,
        #    the code behind the draft can be read, and a reply typed in the field names the weather place.
        def draft(ready=None) -> dict:
            if ready is None:
                return _widget_rpc(sock_path)['draft']
            return _wait_until(lambda: (lambda d: d if ready(d) else None)(draft()), timeout=20.0)

        answer = {'bundle': widget_author.EXAMPLE_BUNDLE, 'source_py': widget_author.EXAMPLE_SOURCE,
                  'summary': 'Shows what one US dollar is worth in euros.'}
        (run_dir / 'lumen-assistant-test.json').write_text(
            json.dumps({'reply': json.dumps(answer), 'hold_ms': 2500, 'delay_ms': 1}), encoding='utf-8')
        Path(os.environ[widgets.HTTP_FIXTURE_ENV]).write_text(json.dumps({
            widget_weather.GEOCODING_HOST: _SPRINGFIELDS, widget_weather.FORECAST_HOST: _FORECAST,
            'api.frankfurter.dev': _RATES}), encoding='utf-8')

        _widget_rpc(sock_path, {'op': 'studio_mode', 'mode': 'create'})
        empty = draft(lambda d: d['agent'])
        assert empty['empty'] and not empty['messages'] and len(empty['ideas']) == 6, empty
        time.sleep(0.7)
        _grim(shots_dir / 'widgets-studio-create-empty.png')

        asked = 'Show what one US dollar is worth in euros'
        _widget_rpc(sock_path, {'op': 'draft_prompt', 'prompt': asked})
        working = draft(lambda d: d['working'] and d['phase'])
        assert working['messages'][0] == {'role': 'user', 'text': asked}, working['messages']
        assert working['phase'].startswith('Asking ') and working['working_agent'] == working['agent'], working
        time.sleep(1.0)     # the progress bar is revealed after a short delay
        _grim(shots_dir / 'widgets-studio-create-working.png')
        time.sleep(0.25)
        _grim(out_dir / 'working-later.png')
        moving = _changed_width(shots_dir / 'widgets-studio-create-working.png', out_dir / 'working-later.png')
        assert moving > 40, f'The progress bar should move while the assistant works (changed {moving} px)'
        written = draft(lambda d: not d['working'] and not d['empty'] and d.get('live'))
        assert (written['name'], written['has_python']) == ('USD to EUR', True), written
        assert '0.9365' in json.dumps(written['tree']), written['tree']
        time.sleep(0.7)
        _grim(shots_dir / 'widgets-studio-create-light.png')

        studio = _wait_until(_find_atspi_widgets_app, timeout=8.0)

        def press(match: str) -> None:
            found: list = []
            _collect_atspi_buttons(studio, found)
            node = next((node for name, node in found if match in name), None)
            assert node is not None, f'{match!r} not in {[name for name, _ in found]}'
            assert node.get_action_iface().do_action(0)
            time.sleep(0.6)

        press('View Code')
        _grim(shots_dir / 'widgets-studio-create-code.png')
        press('Preview')
        press('Start Over')
        assert draft(lambda d: d['empty'])['messages'] == []

        _widget_rpc(sock_path, {'op': 'draft_prompt', 'prompt': 'A weather widget with the forecast'})
        weather = draft(lambda d: not d['empty'])
        assert (weather['name'], weather['stamp'], weather['live']) == ('Weather', 'Ready-made', False), weather
        assert 'Which place should it show?' in weather['messages'][-1]['text']
        # The answer is typed into the field and sent with Return, as the owner would.
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenWidgets'], check=False)
        subprocess.run(['wtype', '-s', '400', 'Springfield, IL', '-s', '150', '-k', 'Return', '-s', '100'], check=True)
        weather = draft(lambda d: d.get('live') and d['settings_values'].get('location') == 'Springfield, IL')
        assert '72°' in json.dumps(weather['tree'], ensure_ascii=False), weather['tree']
        # A setting changed on the back reads the forecast again.
        _widget_rpc(sock_path, {'op': 'draft_setting', 'key': 'units', 'value': 'fahrenheit'})
        _widget_rpc(sock_path, {'op': 'draft_size', 'size': 'large'})
        weather = draft(lambda d: d.get('live') and 'mph' in json.dumps(d['tree']))
        assert weather['size'] == 'large'
        time.sleep(0.8)
        _grim(shots_dir / 'widgets-studio-create-weather.png')

        # 4a. The same Large draft in the smallest window the studio allows, then back.
        host_before_resize = _pgrep_widgets()
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenWidgets'], check=False)
        subprocess.run(['wtype', '-s', '200', '-k', 'F10', '-s', '100'], check=True)
        time.sleep(0.9)
        _grim(shots_dir / 'widgets-studio-create-compact.png')
        compact: list = []
        _collect_atspi_buttons(studio, compact)
        for wanted in ('Update from Description', 'Start Over', 'Add to Desktop', 'View Code', 'Settings for This Widget'):
            assert any(wanted in name for name, _ in compact), f'{wanted!r} missing at 760 x 520: {[n for n, _ in compact]}'
        subprocess.run(['wtype', '-k', 'F9', '-s', '100'], check=True)
        time.sleep(0.6)
        assert _pgrep_widgets() == host_before_resize, 'The widget host should survive its window being resized'

        # 4a-2. A service that needs a key. The assistant declares it, the back of the draft asks for it in a
        #       hidden field, and what is typed there reaches the keyring stand-in and nothing else.
        press('Start Over')
        key_bundle, key_source = _keyed_widget()
        (run_dir / 'lumen-assistant-test.json').write_text(json.dumps({'reply': json.dumps({
            'bundle': key_bundle, 'source_py': key_source,
            'summary': 'Shows the latest reading from your Acme account. Add your key from acme.example under Settings.',
        }), 'delay_ms': 1}), encoding='utf-8')
        fixture = Path(os.environ[widgets.HTTP_FIXTURE_ENV])
        fixture.write_text(json.dumps({**json.loads(fixture.read_text(encoding='utf-8')),
                                       'api.acme.example': {'value': 388}}), encoding='utf-8')
        _widget_rpc(sock_path, {'op': 'draft_prompt', 'prompt': 'Show the reading from my Acme account, which needs my key'})
        keyed = draft(lambda d: not d['working'] and not d['empty'])
        assert (keyed['name'], keyed['live'], keyed['settings_values']['api_key']) == ('Acme Reading', False, False), keyed
        assert 'Add your API key under Settings to see real data.' in keyed['facts'], keyed['facts']
        assert any('Sends your API key to api.acme.example and nowhere else.' in fact for fact in keyed['facts'])
        press('Settings for This Widget')
        secret_field = _wait_until(lambda: _atspi_find(studio, 'password'), timeout=6.0)
        assert secret_field.get_component_iface().grab_focus()
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenWidgets'], check=False)
        subprocess.run(['wtype', '-s', '300', 'k3y-fixture-91', '-s', '150', '-k', 'Return', '-s', '100'], check=True)
        keyed = draft(lambda d: d.get('live') and d['settings_values'].get('api_key') is True)
        assert 'k3y-fixture' not in json.dumps(_widget_rpc(sock_path)), 'the key must never be published'
        assert not any('Add your API key' in fact for fact in keyed['facts']), keyed['facts']
        time.sleep(0.6)
        _grim(shots_dir / 'widgets-studio-create-key.png')

        # 4a-3. Tab walks Create in reading order and comes back round: the request and its buttons, the
        #       draft from its sizes to the form on its back, Add to Desktop, then the tabs and the title bar.
        #       Undo and Redo are dimmed for a first draft, so Tab passes them.
        cycle = ['Describe a change…', 'Update from Description', 'Start Over with an Empty Draft', 'Small', 'Medium',
                 'Large', 'Wide', 'Front of This Widget', 'Show Widget Front', 'Password', 'Unit', 'View Code for This Widget',
                 'Add to Desktop', 'Browse Widgets', 'Create My Widget', 'On My Desktop', 'Widgets Menu', 'Minimize',
                 'Maximize', 'Close']
        order = []
        for _ in range(len(cycle) * 2):
            subprocess.run(['wtype', '-k', 'Tab', '-s', '120'], check=True)
            order.append(_atspi_focused(studio))
        (out_dir / 'tab-order.json').write_text(json.dumps(order, ensure_ascii=False, indent=1), encoding='utf-8')
        names = [item[1] if item else None for item in order]
        assert cycle[0] in names, f'Tab never reached the request field: {names}'
        start = names.index(cycle[0])
        assert names[start:start + len(cycle)] == cycle, f'Tab order in Create: {names}'
        press('Front of This Widget')
        assert '388' in json.dumps(draft(lambda d: not d['flipped'])['tree'])
        press('Start Over')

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

        def screen():
            from PIL import Image
            shot = subprocess.run(['grim', '-t', 'ppm', '-'], check=True, capture_output=True).stdout
            return Image.open(io.BytesIO(shot)).convert('RGB')

        def changed(before, pixels, box=None):
            """Wait until that much of the screen, or of a box in it, looks different, and return it."""
            from PIL import ImageChops

            def look():
                red, green, blue = ImageChops.difference(before.crop(box), screen().crop(box)).split()
                most = ImageChops.lighter(ImageChops.lighter(red, green), blue)
                return sum(most.histogram()[4:]) > pixels
            try:
                _wait_until(look, timeout=10.0)
            except AssertionError:
                _grim(shots_dir / 'widgets-card-menu.png')
                raise
            time.sleep(0.2)
            return screen()

        bare = screen()
        for x, y in ((up_next['x'] + 60, up_next['y'] + 120),
                     (habit['x'] + plus['x'] + plus['w'] / 2, habit['y'] + plus['y'] + plus['h'] / 2)):
            subprocess.run(['wlrctl', 'pointer', 'move', '-10000', '-10000'], check=True)
            subprocess.run(['wlrctl', 'pointer', 'move', str(int(x)), str(int(y))], check=True)
            subprocess.run(['wlrctl', 'pointer', 'click', 'right'], check=True)
            # A menu that opened here covers what is below the pointer. The other card's does not.
            opened = changed(bare, 800, (int(x) - 20, int(y) + 24, int(x) + 20, int(y) + 84))
        _grim(shots_dir / 'widgets-card-menu.png')
        # The headless seat has no keyboard until wtype attaches one, so let it settle first.
        subprocess.run(['wtype', '-s', '300', 'rem', '-s', '100'], check=True)
        changed(opened, 1000)
        subprocess.run(['wtype', '-s', '300', '-k', 'Return', '-s', '100'], check=True)
        left = _wait_until(lambda: (lambda ids: ids if habit_id not in ids else None)(
            [w['widget_id'] for w in _widget_rpc(sock_path)['widgets']]), timeout=5.0)
        assert len(left) == 2, f'Remove from the card menu took the wrong card: {left}'
        assert _widget_rpc(sock_path)['studio_open'] is False
        _widget_rpc(sock_path, {'op': 'undo_remove'})
        _wait_until(lambda: len(_widget_rpc(sock_path)['widgets']) == 3, timeout=4.0)

        # 4c. A card on the desktop is typed into, with a window in use beside it. Typing stays in the
        #     window until a field on the card's back is clicked, every way of leaving the field keeps
        #     what was typed, and the window has the keyboard again afterwards.
        cal_id = up_next['widget_id']

        def calendar_card() -> dict:
            return next(w for w in _widget_rpc(sock_path)['widgets'] if w['widget_id'] == cal_id)

        def click_at(x: int, y: int) -> None:
            subprocess.run(['wlrctl', 'pointer', 'move', '-10000', '-10000'], check=True)
            subprocess.run(['wlrctl', 'pointer', 'move', str(x), str(y)], check=True)
            subprocess.run(['wlrctl', 'pointer', 'click', 'left'], check=True)

        def click_card(dx: int, dy: int) -> None:
            card = calendar_card()
            click_at(card['x'] + dx, card['y'] + dy)

        def card_filter() -> str:
            return calendar_card()['settings_values'].get('calendar_filter', '')

        def typed(*keys: str) -> None:
            subprocess.run(['wtype', '-s', '300', *keys, '-s', '200'], check=True)

        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenEditor'], check=True)
        editor_app = _wait_until(lambda: _find_atspi_app('Editor'), timeout=8.0)

        def in_editor(words: str):
            return _wait_until(lambda: words in _atspi_text(editor_app), timeout=5.0)

        widgets_app = _wait_until(_find_atspi_widgets_app, timeout=8.0)
        typed('one ')
        in_editor('one')
        _widget_rpc(sock_path, {'op': 'widget_flip', 'widget_id': cal_id})
        _wait_until(lambda: calendar_card()['flipped'], timeout=4.0)
        time.sleep(0.6)
        typed('two ')
        in_editor('one two')            # turning a card over does not take the keyboard
        assert card_filter() == '', f'A card that was not clicked took typing: {card_filter()!r}'
        click_card(237, 87)             # the one field on the back of a Wide card
        # This seat has a keyboard only while wtype runs, so the card hears of its focus with the first key.
        typed('standup')
        field = _wait_until(lambda: _atspi_focused(widgets_app), timeout=4.0)
        assert field == ['entry', 'Filter keyword (optional)'], f'The clicked field does not have the keyboard: {field}'
        assert card_filter() == '', 'A field saved before it was left'
        typed('-k', 'Return')
        _wait_until(lambda: card_filter() == 'standup', timeout=5.0)
        assert 'standup' not in _atspi_text(editor_app), 'Typing on the card also reached the window'
        _grim(shots_dir / 'widgets-card-typed.png')
        click_card(237, 87)
        typed('-M', 'ctrl', '-k', 'a', '-m', 'ctrl', '-s', '100', 'retro')
        click_card(321, 24)             # Done, without Return
        _wait_until(lambda: not calendar_card()['flipped'] and card_filter() == 'retro', timeout=5.0)
        typed('three ')
        in_editor('one two three')      # the window has the keyboard back with no click
        _widget_rpc(sock_path, {'op': 'widget_flip', 'widget_id': cal_id})
        _wait_until(lambda: calendar_card()['flipped'], timeout=4.0)
        time.sleep(0.6)
        click_card(237, 87)
        typed('-M', 'ctrl', '-k', 'a', '-m', 'ctrl', '-s', '100', 'planning')
        click_at(300, 400)              # back to the window, again without Return
        _wait_until(lambda: card_filter() == 'planning', timeout=5.0)
        typed('four ')
        in_editor('one two three four')
        assert card_filter() == 'planning', f'A card kept the keyboard after its window was clicked: {card_filter()!r}'
        typed('-M', 'ctrl', '-k', 'a', '-m', 'ctrl', '-s', '100', '-k', 'BackSpace')
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:LumenEditor'], check=False)
        _widget_rpc(sock_path, {'op': 'widget_setting', 'widget_id': cal_id, 'key': 'calendar_filter', 'value': ''})
        _widget_rpc(sock_path, {'op': 'widget_flip', 'widget_id': cal_id})
        _wait_until(lambda: not calendar_card()['flipped'] and card_filter() == '', timeout=4.0)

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
            before_wakeups = before_snap['wakeups']
            before_commits = before_snap['commit_serial']

            # Measure exact wakeups and commits over a full 10-second occluded window!
            time.sleep(10.2)

            after_snap = _widget_rpc(sock_path)
            after_wakeups = after_snap['wakeups']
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

        # 7c. My place is typed once in System Settings. A weather widget asked for afterwards shows it
        #     without asking, and reads only the forecast.
        settings_app = _wait_until(lambda: _find_atspi_app('LumenSettings'), timeout=8.0)
        assert _atspi_find(settings_app, 'entry', 'Town or city') is None
        # Found the way the owner finds it: search for it, and the field is brought into view with the caret.
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenSettings'], check=False)
        subprocess.run(['wtype', '-s', '300', '-M', 'ctrl', '-k', 'f', '-m', 'ctrl', '-s', '200', 'My place',
                        '-s', '300', '-k', 'Return', '-s', '300'], check=True)
        _wait_until(lambda: _atspi_find(settings_app, 'entry', 'Town or city'), timeout=20.0)
        assert _wait_until(lambda: _atspi_focused(settings_app), timeout=4.0) == ['entry', 'Town or city'], \
            _atspi_focused(settings_app)
        subprocess.run(['wtype', 'Springfield, IL', '-s', '150', '-k', 'Return', '-s', '100'], check=True)
        _wait_until(lambda: _atspi_find(settings_app, 'label', 'Springfield, Illinois, United States'), timeout=10.0)
        time.sleep(0.6)
        _grim(shots_dir / 'widgets-settings-my-place.png')
        subprocess.run(['wlrctl', 'toplevel', 'close', 'app_id:LumenSettings'], check=False)
        time.sleep(0.4)
        _widget_rpc(sock_path, {'op': 'draft_reset'})
        _widget_rpc(sock_path, {'op': 'studio_open', 'mode': 'create'})
        _widget_rpc(sock_path, {'op': 'draft_prompt', 'prompt': 'A weather widget'})
        here = draft(lambda d: d.get('live'))
        assert 'Springfield, your place in System Settings' in here['messages'][-1]['text'], here['messages']
        assert here['settings_hints'] == {'location': 'My place · Springfield'}, here['settings_hints']
        assert here['settings_values']['location'] == '' and '72°' in json.dumps(here['tree'], ensure_ascii=False)
        _widget_rpc(sock_path, {'op': 'draft_size', 'size': 'large'})
        _widget_rpc(sock_path, {'op': 'draft_flip'})
        draft(lambda d: d['flipped'] and d['size'] == 'large')
        time.sleep(0.8)
        _grim(shots_dir / 'widgets-studio-create-my-place.png')
        _widget_rpc(sock_path, {'op': 'draft_reset'})
        _widget_rpc(sock_path, {'op': 'studio_close'})

        # 8. Purposeful Lifetime on removal: remove all widgets -> LumenWidgets exits (0 processes)!
        final_snap = _widget_rpc(sock_path)
        for wm in final_snap['widgets']:
            _widget_rpc(sock_path, {'op': 'widget_remove', 'widget_id': wm['widget_id']})
        _wait_until(lambda: _pgrep_widgets() == [], timeout=8.0)

        # 8a. Reduce motion: with the host started under it, the progress bar holds still while the
        #     assistant works. Only the text caret may blink.
        subprocess.run(['defaults', 'write', 'NSGlobalDomain', 'LumenReducedMotion', 'YES'], check=True)
        (run_dir / 'lumen-assistant-test.json').write_text(
            json.dumps({'reply': json.dumps(answer), 'hold_ms': 2500, 'delay_ms': 1}), encoding='utf-8')
        _widget_rpc(sock_path, {'op': 'studio_open', 'mode': 'create'})
        _wait_until(lambda: len(_pgrep_widgets()) == 1, timeout=10.0)
        _widget_rpc(sock_path, {'op': 'draft_prompt', 'prompt': asked})
        draft(lambda d: d['working'] and d['phase'])
        time.sleep(1.0)
        _grim(shots_dir / 'widgets-studio-create-reduced-motion.png')
        time.sleep(0.25)
        _grim(out_dir / 'reduced-later.png')
        still = _changed_width(shots_dir / 'widgets-studio-create-reduced-motion.png', out_dir / 'reduced-later.png')
        assert still <= 8, f'Under Reduce motion the progress bar must hold still (changed {still} px)'
        _widget_rpc(sock_path, {'op': 'draft_cancel'})
        _widget_rpc(sock_path, {'op': 'draft_reset'})
        _widget_rpc(sock_path, {'op': 'studio_close'})
        subprocess.run(['defaults', 'write', 'NSGlobalDomain', 'LumenReducedMotion', 'NO'], check=True)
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
        _widget_rpc(sock_path, {'op': 'widget_move', 'widget_id': np_wid, 'x': 864, 'y': 60})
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

        # 8c. Home Screen launchers, named & unnamed app groups, new clock/calendar widgets,
        #     permanent Dock Trash & Super Launcher universal search (Light + Dark captures).
        subprocess.run(['/usr/bin/lumen', 'theme', 'light'], check=True)
        (Path.home() / 'Documents' / 'Budget2026.md').write_text('# 2026 Budget Plan\n', encoding='utf-8')
        trash_sample = Path(os.environ['LUMEN_TRASH']) / 'OldDraft.txt'
        trash_sample.parent.mkdir(parents=True, exist_ok=True)
        trash_sample.write_text('sample trashed note\n', encoding='utf-8')
        _widget_rpc(sock_path, {'op': 'place_app', 'desktop_id': 'org.lumenstep.files.desktop', 'x': 24, 'y': 60})
        _widget_rpc(sock_path, {'op': 'place_app', 'desktop_id': 'org.lumenstep.terminal.desktop', 'x': 24, 'y': 156})
        # Unnamed 4-app group
        for did in ('org.lumenstep.mail.desktop', 'org.lumenstep.calendar.desktop',
                    'org.lumenstep.contacts.desktop', 'org.lumenstep.editor.desktop'):
            _widget_rpc(sock_path, {'op': 'place_app', 'desktop_id': did, 'x': 24, 'y': 252})
        # Named 3-app group
        g_res = None
        for did in ('org.lumenstep.notes.desktop', 'org.lumenstep.calculator.desktop',
                    'org.lumenstep.settings.desktop'):
            g_res = _widget_rpc(sock_path, {'op': 'place_app', 'desktop_id': did, 'x': 24, 'y': 348})
        hs_snap = _widget_rpc(sock_path)
        named_gid = next(w['widget_id'] for w in hs_snap['widgets']
                         if w.get('kind') == 'group' and 'org.lumenstep.notes.desktop' in (w.get('group_apps') or []))
        _widget_rpc(sock_path, {'op': 'group_rename', 'widget_id': named_gid, 'name': 'Daily Tools'})
        unnamed_gid = next(w['widget_id'] for w in hs_snap['widgets']
                           if w.get('kind') == 'group' and w['widget_id'] != named_gid)
        assert hs_snap['widgets'] and unnamed_gid != named_gid
        for tpl in ('scallop-clock', 'stacked-digital-clock', 'month-calendar', 'day-year-progress'):
            _widget_rpc(sock_path, {'op': 'place_template', 'template_id': tpl, 'customize_first': False})
        _wait_until(lambda: len(_pgrep_widgets()) == 1, timeout=8.0)
        time.sleep(0.9)
        hs_placed = _widget_rpc(sock_path)['widgets']
        # Confirm strictly zero overlap across all Home Screen launchers, groups and widgets.
        for i in range(len(hs_placed)):
            for j in range(i + 1, len(hs_placed)):
                a, b = hs_placed[i], hs_placed[j]
                if a.get('output') != b.get('output') or not a.get('visible') or not b.get('visible'):
                    continue
                assert not (a['x'] < b['x'] + b['width'] and b['x'] < a['x'] + a['width']
                            and a['y'] < b['y'] + b['height'] and b['y'] < a['y'] + a['height']), (a, b)
        _grim(shots_dir / 'home-screen-light.png')
        # Expand named group popover & capture
        _widget_rpc(sock_path, {'op': 'activate_item', 'widget_id': named_gid})
        _wait_until(lambda: _widget_rpc(sock_path).get('expanded_group_id') == named_gid, timeout=4.0)
        time.sleep(0.6)
        _grim(shots_dir / 'home-screen-group-popover-light.png')
        _widget_rpc(sock_path, {'op': 'group_close'})
        _wait_until(lambda: _widget_rpc(sock_path).get('expanded_group_id') == '', timeout=4.0)
        # Extract one app back to the desktop ungrouped
        _widget_rpc(sock_path, {'op': 'group_extract_app', 'widget_id': unnamed_gid, 'index': 0, 'place': True})
        time.sleep(0.5)
        # Dark Home Screen capture
        subprocess.run(['/usr/bin/lumen', 'theme', 'dark'], check=True)
        time.sleep(0.7)
        _grim(shots_dir / 'home-screen-dark.png')
        # Super Launcher Universal Search capture (Settings + local file + web suggestions + Search in Apps)
        (out_dir / 'show-apps').touch()
        time.sleep(0.7)
        subprocess.run(['wtype', 'budget'], check=True)
        time.sleep(0.9)
        _grim(shots_dir / 'home-screen-universal-search-dark.png')
        subprocess.run(['wtype', '-k', 'Escape'], check=True)
        time.sleep(0.4)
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
        wid = _wait_until(lambda: _widget_rpc(sock_path)['widgets'], timeout=8.0)[0]['widget_id']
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
