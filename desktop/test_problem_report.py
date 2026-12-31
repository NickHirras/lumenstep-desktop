#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline unit and loopback verification for interactive problem reports."""
from __future__ import annotations

from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import platform
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import crash_reports
import launcher_search
import problem_report

ROOT = Path(__file__).resolve().parent.parent

SAMPLE_HARDWARE = """LumenStep hardware report 2

Computer: Lenovo ThinkPad Z16 Gen 1
Processor: AMD Ryzen 9 PRO 6950H (8 cores, 16 threads)
Memory: 32 GB usable
Graphics: AMD Radeon RX 6500M [1002:743f], driver amdgpu, render device present
LumenStep: 26.04.1-1
Kernel: 6.12.22-amd64
"""


class _LoopbackFeedbackServer:
    """127.0.0.1 Sentry envelope stand-in that never touches any external network."""

    def __init__(self, status: int = 200, redirect_to: str = ''):
        self.envelopes: list[dict] = []
        self.status = status
        self.redirect_to = redirect_to
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                length = int(self.headers.get('Content-Length') or '0')
                raw = self.rfile.read(length).decode('utf-8', errors='replace')
                if outer.redirect_to:
                    self.send_response(302)
                    self.send_header('Location', outer.redirect_to)
                    self.end_headers()
                    return
                lines = [line for line in raw.splitlines() if line.strip()]
                parsed = [json.loads(line) for line in lines]
                outer.envelopes.append({
                    'path': self.path,
                    'content_type': self.headers.get('Content-Type', ''),
                    'auth': self.headers.get('X-Sentry-Auth', ''),
                    'header': parsed[0] if len(parsed) > 0 else {},
                    'item': parsed[1] if len(parsed) > 1 else {},
                    'payload': parsed[2] if len(parsed) > 2 else {},
                })
                self.send_response(outer.status)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(b'{"id":"accepted"}')

            def log_message(self, *_):
                pass

        self.server = HTTPServer(('127.0.0.1', 0), Handler)
        self.port = self.server.server_port
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def dsn(self, project_id: str = '404') -> str:
        return f'http://feedbackpubkey@127.0.0.1:{self.port}/{project_id}'

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()


class ProblemReportTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='lumen-problem-unit-')
        self.root = Path(self.tmp.name)
        self.logs = self.root / 'logs'
        self.logs.mkdir(parents=True)
        self.cfg = self.root / 'config' / 'lumenstep-crash-reports.json'
        self.state_dir = self.root / 'state' / 'crash-reports'
        self.env_patch = patch.dict(os.environ, {
            'LUMEN_CRASH_REPORTS_CONFIG': str(self.cfg),
            'LUMEN_CRASH_REPORTS_STATE_DIR': str(self.state_dir),
            'LUMEN_SESSION_VERSION': '26.04.1-2',
            'LUMEN_INSTALLED': '1',
        }, clear=False)
        self.env_patch.start()

    def tearDown(self):
        self.env_patch.stop()
        self.tmp.cleanup()

    def test_categories_lazy_loading_and_search_routes(self):
        self.assertEqual(
            problem_report.CATEGORIES,
            ('Apps', 'Desktop & Windows', 'Hardware, Display or Wi-Fi', 'Updates & Store', 'Other'),
        )
        shell_src = (ROOT / 'desktop/shell.py').read_text(encoding='utf-8')
        self.assertIn("'problem_report'", shell_src)

        for query in ('report a problem', 'problem', 'bug report', 'feedback'):
            hits = launcher_search.search_settings(query)
            self.assertTrue(hits, query)
            self.assertEqual((hits[0]['page'], hits[0]['key']), ('about', 'about.problem'), query)

        out = self.root / 'run' / 'out'
        out.mkdir(parents=True)
        subprocess.run(
            ['sh', str(ROOT / 'login/show-apps'), '--settings', 'problem'],
            env={'LUMEN_INSTALLED': '1', 'LUMEN_RUN': str(self.root / 'run'), 'PATH': os.defpath},
            check=True,
        )
        self.assertEqual((out / 'show-settings').read_text(encoding='utf-8').strip(), 'problem')

    def test_collect_recent_errors_scrubs_paths_host_emails_and_tokens(self):
        host = socket.gethostname()
        runtime = os.environ['XDG_RUNTIME_DIR']
        (self.logs / 'session.log').write_text(
            'Starting session cleanly\n'
            f'WARNING: token=topsecret999 failed for maya@example.org on {host} in {runtime}/bus\n'
            'Normal window focus change\n',
            encoding='utf-8',
        )
        (self.logs / 'Files-091500.log').write_text(
            'Opened folder\n'
            'Traceback (most recent call last):\n'
            '  File "/home/maya/Work/files_helper.py", line 42, in load\n'
            '    open_doc()\n'
            "FileNotFoundError: [Errno 2] No such file: '/home/maya/Documents/Tax2026.pdf'\n"
            'Bearer sntryh_hFtYy6X_4qLuInPCYvOySRBMpjFqQY4fk35IXyeCQ8E error in /run/user/1000/lumen\n'
            'Finished closing window\n',
            encoding='utf-8',
        )

        with patch.dict(os.environ, {'LUMEN_LOGS': str(self.logs)}):
            scrubbed = problem_report.collect_recent_errors()

        self.assertIn('WARNING:', scrubbed)
        self.assertIn('Traceback (most recent call last):', scrubbed)
        self.assertIn('FileNotFoundError:', scrubbed)
        self.assertNotIn('Starting session cleanly', scrubbed)
        self.assertNotIn('Finished closing window', scrubbed)
        self.assertNotIn('/home/maya', scrubbed)
        self.assertNotIn('maya@example.org', scrubbed)
        self.assertNotIn('topsecret999', scrubbed)
        self.assertNotIn('sntryh_', scrubbed)
        self.assertNotIn('/run/user/1000', scrubbed)
        self.assertNotIn(runtime, scrubbed)
        if len(host) >= 3 and host.lower() not in ('localhost', 'ubuntu', 'debian', 'lumenstep'):
            self.assertNotIn(host, scrubbed)

        # Verify XDG_STATE_HOME/lumenstep/logs/latest fallback and line/byte caps.
        xdg_state = self.root / 'xdg-state'
        latest_target = xdg_state / 'lumenstep' / 'logs' / '20261231-060000.abc123'
        latest_target.mkdir(parents=True)
        (latest_target / 'app.log').write_text(
            ''.join(f'ERROR line {idx} for /home/alex/project.txt\n' for idx in range(12)),
            encoding='utf-8',
        )
        (xdg_state / 'lumenstep' / 'logs' / 'latest').symlink_to(latest_target.name)
        env_without_lumen_logs = dict(os.environ, XDG_STATE_HOME=str(xdg_state))
        env_without_lumen_logs.pop('LUMEN_LOGS', None)
        with patch.dict(os.environ, env_without_lumen_logs, clear=True):
            capped = problem_report.collect_recent_errors(max_lines=3, max_bytes=200)
        lines = capped.splitlines()
        self.assertEqual(len(lines), 3)
        self.assertIn('ERROR line 11', lines[-1])
        self.assertNotIn('/home/alex', capped)
        self.assertLessEqual(len(capped.encode('utf-8')), 200)

    def test_prepare_report_validates_inputs_and_preserves_only_voluntary_contact(self):
        with self.assertRaises(ValueError):
            problem_report.prepare_report('Apps', '')
        with self.assertRaises(ValueError):
            problem_report.prepare_report('Apps', '   \n\t  ')
        with self.assertRaises(ValueError):
            problem_report.prepare_report('Apps', 'x' * 201)
        with self.assertRaises(ValueError):
            problem_report.prepare_report('Invalid Area', 'Files froze')

        (self.logs / 'Mail.log').write_text(
            'ERROR: sync failed for incidental@private.example in /home/maya/Mail with sk-abcdefgh1234567890\n',
            encoding='utf-8',
        )
        with patch.dict(os.environ, {'LUMEN_LOGS': str(self.logs)}):
            report = problem_report.prepare_report(
                'Apps',
                'Mail froze opening /home/maya/Documents/invoice.pdf for incidental@private.example',
                details='Clicked attachment in /home/maya/Downloads with password=secretpass',
                contact='voluntary-followup@example.org',
                include_hardware=True,
                include_logs=True,
                hardware_text=SAMPLE_HARDWARE,
            )

        self.assertTrue(report.startswith('LumenStep problem report 1\n'))
        self.assertIn(f'LumenStep: 26.04.1-2 ({platform.machine()}, installed)\n', report)
        self.assertIn('Area: Apps\n', report)
        self.assertIn('Summary: Mail froze opening ~/Documents/invoice.pdf for <email>\n', report)
        self.assertIn('Contact: voluntary-followup@example.org\n', report)
        self.assertIn('\nDetails:\nClicked attachment in ~/Downloads with password=<secret>\n', report)
        self.assertIn('\nHardware summary:\n', report)
        self.assertIn('Lenovo ThinkPad Z16 Gen 1', report)
        self.assertIn('\nRecent error lines:\n', report)
        self.assertNotIn('/home/maya', report)
        self.assertNotIn('incidental@private.example', report)
        self.assertNotIn('secretpass', report)
        self.assertNotIn('sk-abcdefgh1234567890', report)

        self.assertEqual(
            problem_report.parse_report_metadata(report),
            ('Apps', 'voluntary-followup@example.org'),
        )

        minimal = problem_report.prepare_report('Desktop & Windows', 'Panel clock stopped updating')
        self.assertNotIn('Contact:', minimal)
        self.assertNotIn('Hardware summary:', minimal)
        self.assertNotIn('Recent error lines:', minimal)
        self.assertIn('\nDetails:\n(none provided)\n', minimal)

        # Fallback to hardware_report.read() when hardware_text is omitted.
        with patch.object(problem_report.hardware_report, 'read', return_value={'text': SAMPLE_HARDWARE}):
            from_helper = problem_report.prepare_report(
                'Hardware, Display or Wi-Fi', 'External monitor flickers', include_hardware=True
            )
        self.assertIn('Lenovo ThinkPad Z16 Gen 1', from_helper)

    def test_session_isolation_blocks_preview_test_disabled_and_non_https(self):
        report = problem_report.prepare_report('Other', 'Dock hid unexpectedly')

        # Isolated by testenv.isolate() (LUMEN_PROBLEM_REPORT_DISABLED=1).
        self.assertFalse(problem_report.may_send())
        self.assertFalse(problem_report.send_report(report))

        # Preview session (no LUMEN_PERSONAL) is blocked.
        env_preview = dict(os.environ, LUMEN_PROBLEM_REPORT_DISABLED='0')
        env_preview.pop('LUMEN_PERSONAL', None)
        env_preview.pop('LUMEN_PROBLEM_REPORT_ALLOW', None)
        with patch.dict(os.environ, env_preview, clear=True):
            self.assertFalse(problem_report.may_send())
            self.assertFalse(problem_report.send_report(report))

        # LUMEN_SESSION_TEST always blocks personal sessions unless loopback stand-in allow is set.
        with patch.dict(os.environ, {
            'LUMEN_PROBLEM_REPORT_DISABLED': '0',
            'LUMEN_PERSONAL': '1',
            'LUMEN_SESSION_TEST': '1',
            'LUMEN_SENTRY_SHELL_DSN': 'https://pubkey@example.com/99',
        }, clear=False):
            os.environ.pop('LUMEN_PROBLEM_REPORT_ALLOW', None)
            self.assertFalse(problem_report.may_send())
            self.assertFalse(problem_report.send_report(report))

        # Personal session rejects non-HTTPS remote DSNs.
        env_http = dict(
            os.environ,
            LUMEN_PROBLEM_REPORT_DISABLED='0',
            LUMEN_PERSONAL='1',
            LUMEN_SENTRY_SHELL_DSN='http://pubkey@example.com/99',
        )
        env_http.pop('LUMEN_SESSION_TEST', None)
        env_http.pop('LUMEN_PROBLEM_REPORT_ALLOW', None)
        with patch.dict(os.environ, env_http, clear=True):
            with patch.object(crash_reports, '_is_live_boot', return_value=False):
                self.assertTrue(problem_report.may_send())
                self.assertFalse(problem_report.send_report(report))

        # LUMEN_PROBLEM_REPORT_ALLOW=1 refuses non-loopback targets when disabled.
        with patch.dict(os.environ, {
            'LUMEN_PROBLEM_REPORT_DISABLED': '1',
            'LUMEN_PROBLEM_REPORT_ALLOW': '1',
            'LUMEN_SENTRY_SHELL_DSN': 'https://pubkey@example.com/99',
        }, clear=False):
            self.assertFalse(problem_report.send_report(report))

    def test_send_report_posts_exact_sentry_feedback_envelope_even_when_crash_reports_off(self):
        # Automatic crash reports remain opted OUT.
        self.assertFalse(crash_reports.is_enabled())

        stand_in = _LoopbackFeedbackServer()
        self.addCleanup(stand_in.close)
        report = problem_report.prepare_report(
            'Updates & Store',
            'Store search spinner stayed visible',
            details='Opened Store offline and searched for Writer.',
            contact='maya@example.org',
        )
        assoc_id = 'a1b2c3d4e5f60718293a4b5c6d7e8f90'

        with patch.dict(os.environ, {
            'LUMEN_PROBLEM_REPORT_ALLOW': '1',
            'LUMEN_SENTRY_SHELL_DSN': stand_in.dsn('777'),
        }):
            # Invalid header or oversized payloads are rejected before network I/O.
            self.assertFalse(problem_report.send_report('Not a LumenStep report'))
            self.assertFalse(problem_report.send_report(report + ('x' * 33000)))
            self.assertEqual(stand_in.envelopes, [])

            ok = problem_report.send_report(
                report,
                contact='maya@example.org',
                category='Updates & Store',
                associated_event_id=assoc_id,
            )
            self.assertTrue(ok)

            # Anonymous report omits contact_email and associated_event_id.
            anon = problem_report.prepare_report('Apps', 'Calculator button alignment')
            self.assertTrue(problem_report.send_report(anon, category='Apps'))

        self.assertEqual(len(stand_in.envelopes), 2)
        first, second = stand_in.envelopes
        self.assertEqual(first['path'], '/api/777/envelope/')
        self.assertEqual(first['content_type'], 'application/x-sentry-envelope')
        self.assertIn('sentry_key=feedbackpubkey', first['auth'])

        self.assertEqual(first['header']['dsn'], stand_in.dsn('777'))
        event_id = first['header']['event_id']
        sent_at = first['header']['sent_at']
        self.assertEqual(len(event_id), 32)
        self.assertEqual(first['item'], {'type': 'feedback', 'content_type': 'application/json'})
        self.assertEqual(first['payload'], {
            'event_id': event_id,
            'timestamp': sent_at,
            'platform': 'python',
            'level': 'info',
            'release': '26.04.1-2',
            'environment': 'installed',
            'tags': {
                'arch': platform.machine(),
                'desktop': 'LumenStep',
                'area': 'Updates & Store',
            },
            'contexts': {
                'feedback': {
                    'message': report,
                    'contact_email': 'maya@example.org',
                    'associated_event_id': assoc_id,
                },
            },
        })

        self.assertEqual(second['payload']['contexts']['feedback'], {'message': anon})
        self.assertEqual(second['payload']['tags']['area'], 'Apps')

        # Redirects are never followed.
        redirecting = _LoopbackFeedbackServer(redirect_to='https://example.com/collect')
        self.addCleanup(redirecting.close)
        with patch.dict(os.environ, {
            'LUMEN_PROBLEM_REPORT_ALLOW': '1',
            'LUMEN_SENTRY_SHELL_DSN': redirecting.dsn('777'),
        }):
            self.assertFalse(problem_report.send_report(anon, category='Apps'))

    def test_settings_bridge_prepare_and_send(self):
        try:
            import gi
            gi.require_version('Gtk', '3.0')
            import settings
        except (ImportError, ValueError):
            self.skipTest('PyGObject / Cairo unavailable in this interpreter')

        stand_in = _LoopbackFeedbackServer()
        self.addCleanup(stand_in.close)
        view = settings.Settings.__new__(settings.Settings)
        view.hardware_report = {'text': SAMPLE_HARDWARE, 'sent': ''}
        view.problem_busy = False
        view.problem_draft = ''
        view.note = ''
        view.note_for = ''
        view.note_error = False
        view.note_page = 0
        view.last = None
        view.channel = object()
        published = []
        view.publish = lambda *args, **kw: published.append((args, kw, view.problem_report_state(), view.note, view.note_error))

        self.assertEqual(settings.PAGES['problem'], 14)
        self.assertEqual(view.problem_report_state(), {})

        with patch.dict(os.environ, {
            'LUMEN_PROBLEM_REPORT_ALLOW': '1',
            'LUMEN_SENTRY_SHELL_DSN': stand_in.dsn('888'),
        }):
            with patch.object(settings.GLib, 'idle_add', side_effect=lambda fn, *a: fn(*a)):
                with patch.object(settings.threading, 'Thread') as thread_cls:
                    thread_cls.side_effect = lambda target, daemon=True: type('Sync', (), {'start': staticmethod(target)})()
                    view.prepare_problem_report({
                        'category': 'Apps',
                        'summary': 'Editor cursor blinked twice in /home/maya/Notes.md',
                        'details': 'Typed fast',
                        'contact': 'maya@example.org',
                        'includeHardware': True,
                        'includeLogs': False,
                    })
                    self.assertIn('LumenStep problem report 1', view.problem_draft)
                    self.assertNotIn('/home/maya', view.problem_draft)
                    self.assertIn('Contact: maya@example.org', view.problem_draft)
                    self.assertIn('Lenovo ThinkPad Z16 Gen 1', view.problem_draft)

                    draft_to_send = view.problem_draft
                    view.send_problem_report(draft_to_send)
                    self.assertEqual(view.problem_draft, '')
                    self.assertEqual(view.note, 'Problem report sent. Thank you.')
                    self.assertFalse(view.note_error)
                    self.assertEqual(len(stand_in.envelopes), 1)
                    self.assertEqual(
                        stand_in.envelopes[0]['payload']['contexts']['feedback']['contact_email'],
                        'maya@example.org',
                    )
                    self.assertEqual(stand_in.envelopes[0]['payload']['tags']['area'], 'Apps')


if __name__ == '__main__':
    unittest.main()
