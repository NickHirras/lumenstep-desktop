#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and local-loopback verification for opt-in crash reporting and tracing."""
from __future__ import annotations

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
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import crash_reports


class _StandInIngest:
    """Loopback Sentry envelope collector that never touches the network."""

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
                    'auth': self.headers.get('X-Sentry-Auth', ''),
                    'header': parsed[0] if len(parsed) > 0 else {},
                    'item': parsed[1] if len(parsed) > 1 else {},
                    'payload': parsed[2] if len(parsed) > 2 else {},
                })
                self.send_response(outer.status)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(b'{"id":"ok"}')

            def log_message(self, *_):
                pass

        self.server = HTTPServer(('127.0.0.1', 0), Handler)
        self.port = self.server.server_port
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def dsn(self, project_id: str = '101') -> str:
        return f'http://testpublickey@127.0.0.1:{self.port}/{project_id}'

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()


class CrashReportsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='lumen-crash-unit-')
        self.root = Path(self.tmp.name)
        self.cfg = self.root / 'config' / 'lumenstep-crash-reports.json'
        self.state = self.root / 'state' / 'crash-reports'
        self.env_patch = patch.dict(os.environ, {
            'LUMEN_CRASH_REPORTS_CONFIG': str(self.cfg),
            'LUMEN_CRASH_REPORTS_STATE_DIR': str(self.state),
        }, clear=False)
        self.env_patch.start()
        crash_reports.configure()

    def tearDown(self):
        crash_reports._active = False
        crash_reports._sdk_initialized = False
        self.env_patch.stop()
        self.tmp.cleanup()

    def test_off_by_default_and_isolated_in_tests(self):
        self.assertFalse(crash_reports.has_preference_file())
        self.assertFalse(crash_reports.is_enabled())
        self.assertEqual(crash_reports.traces_sample_rate(), 0.0)
        # testenv.isolate() sets LUMEN_CRASH_REPORTS_DISABLED=1 by default.
        self.assertFalse(crash_reports.may_send())

        stand_in = _StandInIngest()
        self.addCleanup(stand_in.close)
        with patch.dict(os.environ, {
            'LUMEN_CRASH_REPORTS_ALLOW': '1',
            'LUMEN_SENTRY_SHELL_DSN': stand_in.dsn('11'),
            'LUMEN_SENTRY_NATIVE_DSN': stand_in.dsn('22'),
        }):
            # Still opted out: nothing may be sent.
            self.assertIsNone(crash_reports.capture_exception(RuntimeError('should not send')))
            with crash_reports.trace('desktop.app.launch', 'Files'):
                pass
            self.assertIsNone(crash_reports.report_native_exit('Files', -signal.SIGSEGV, log_text=''))
            self.assertEqual(stand_in.envelopes, [])

    def test_session_boundaries_block_preview_test_and_insecure_endpoints(self):
        crash_reports.set_enabled(True)
        self.assertTrue(crash_reports.is_enabled())
        self.assertEqual(self.cfg.stat().st_mode & 0o777, 0o600)

        # Without LUMEN_PERSONAL, Preview/demo sessions never transmit.
        with patch.dict(os.environ, {'LUMEN_CRASH_REPORTS_DISABLED': '0'}, clear=False):
            os.environ.pop('LUMEN_PERSONAL', None)
            os.environ.pop('LUMEN_CRASH_REPORTS_ALLOW', None)
            self.assertFalse(crash_reports.may_send())

        # LUMEN_SESSION_TEST always blocks transmission even in a personal profile.
        with patch.dict(os.environ, {
            'LUMEN_CRASH_REPORTS_DISABLED': '0',
            'LUMEN_PERSONAL': '1',
            'LUMEN_SESSION_TEST': '1',
        }, clear=False):
            os.environ.pop('LUMEN_CRASH_REPORTS_ALLOW', None)
            self.assertFalse(crash_reports.may_send())

        # Non-HTTPS remote DSNs are rejected; redirects are refused.
        with self.assertRaises(ValueError):
            crash_reports._parse_dsn('http://pubkey@example.com/42')

        redirecting = _StandInIngest(redirect_to='https://example.com/collect')
        self.addCleanup(redirecting.close)
        with patch.dict(os.environ, {
            'LUMEN_CRASH_REPORTS_ALLOW': '1',
            'LUMEN_SENTRY_SHELL_DSN': redirecting.dsn('99'),
        }):
            sent = crash_reports.send_envelope(
                redirecting.dsn('99'), 'event', {'message': 'redirect check'}
            )
            self.assertFalse(sent)

    def test_pii_and_path_scrubbing_removes_names_paths_vars_and_secrets(self):
        host = socket.gethostname()
        raw_event = {
            'server_name': host,
            'user': {'id': '1000', 'username': 'maya', 'email': 'maya@example.org', 'ip_address': '198.51.100.9'},
            'request': {
                'url': 'http://localhost/open',
                'cookies': 'session=topsecret',
                'headers': {'Authorization': 'Bearer super-secret-jwt'},
            },
            'contexts': {'device': {'name': host, 'arch': 'x86_64'}},
            'message': (
                f'Failed opening /home/maya/Documents/TaxReturn2026.pdf on {host} '
                'for maya@example.org with token=my-secret-token and '
                'sntryh_hFtYy6X_4qLuInPCYvOySRBMpjFqQY4fk35IXyeCQ8E '
                'in /run/user/1000/lumen-run'
            ),
            'exception': {
                'values': [{
                    'type': 'FileNotFoundError',
                    'value': '/home/maya/Private/diary.md missing',
                    'stacktrace': {
                        'frames': [{
                            'filename': '/usr/lib/lumenstep/desktop/shell.py',
                            'function': 'open',
                            'lineno': 905,
                            'vars': {'document': '/home/maya/Private/diary.md', 'password': 'hunter2'},
                        }]
                    },
                }]
            },
        }
        cleaned = crash_reports.scrub_event(raw_event)
        blob = json.dumps(cleaned)
        self.assertEqual(cleaned['server_name'], '')
        self.assertNotIn('user', cleaned)
        self.assertNotIn('maya', blob)
        self.assertNotIn('maya@example.org', blob)
        self.assertNotIn('198.51.100.9', blob)
        self.assertNotIn('topsecret', blob)
        self.assertNotIn('super-secret-jwt', blob)
        self.assertNotIn('my-secret-token', blob)
        self.assertNotIn('sntryh_', blob)
        self.assertNotIn('hunter2', blob)
        self.assertNotIn('/run/user/1000', blob)
        if len(host) >= 3 and host.lower() not in ('localhost', 'ubuntu', 'debian', 'lumenstep'):
            self.assertNotIn(host, blob)
        # Technical frame location remains intact.
        frame = cleaned['exception']['values'][0]['stacktrace']['frames'][0]
        self.assertEqual(frame['filename'], '/usr/lib/lumenstep/desktop/shell.py')
        self.assertEqual(frame['lineno'], 905)
        self.assertNotIn('vars', frame)

    def test_python_exception_and_sampled_trace_reach_stand_in_and_stop_when_disabled(self):
        stand_in = _StandInIngest()
        self.addCleanup(stand_in.close)
        with patch.dict(os.environ, {
            'LUMEN_CRASH_REPORTS_ALLOW': '1',
            'LUMEN_SENTRY_SHELL_DSN': stand_in.dsn('111'),
            'LUMEN_SENTRY_TRACES_SAMPLE_RATE': '1.0',
            'LUMEN_SESSION_VERSION': '26.04.1-3',
            'LUMEN_INSTALLED': '1',
        }):
            # Force fallback envelope path so we deterministically inspect the exact wire envelope.
            with patch.dict(sys.modules, {'sentry_sdk': None}):
                self.assertTrue(crash_reports.set_enabled(True))
                self.assertEqual(crash_reports.traces_sample_rate(), 1.0)
                try:
                    raise ValueError('Failed reading /home/alex/Notes/plan.md')
                except ValueError as err:
                    event_id = crash_reports.capture_exception(err, component='Editor')
                self.assertIsNotNone(event_id)

                with crash_reports.trace('desktop.app.launch', 'Editor'):
                    pass

                self.assertEqual(len(stand_in.envelopes), 2)
                err_env, trx_env = stand_in.envelopes
                self.assertEqual(err_env['path'], '/api/111/envelope/')
                self.assertEqual(err_env['item']['type'], 'event')
                self.assertEqual(err_env['payload']['release'], '26.04.1-3')
                self.assertEqual(err_env['payload']['environment'], 'installed')
                self.assertEqual(err_env['payload']['tags']['app'], 'Editor')
                self.assertNotIn('/home/alex', json.dumps(err_env['payload']))

                self.assertEqual(trx_env['item']['type'], 'transaction')
                self.assertEqual(trx_env['payload']['transaction'], 'Editor')
                self.assertEqual(trx_env['payload']['contexts']['trace']['op'], 'desktop.app.launch')

                # Preview text now reflects the scrubbed report saved privately on disk.
                preview = crash_reports.preview_report_text()
                self.assertIn('26.04.1-3', preview)
                self.assertEqual(crash_reports.last_report_path().stat().st_mode & 0o777, 0o600)

                # Turning off immediately halts any further reporting.
                self.assertTrue(crash_reports.set_enabled(False))
                self.assertIsNone(crash_reports.capture_exception(RuntimeError('after disable')))
                with crash_reports.trace('desktop.app.launch', 'Files'):
                    pass
                self.assertEqual(len(stand_in.envelopes), 2)

    def test_real_compiled_native_crash_resolves_dwarf_symbols_and_ignores_clean_exits(self):
        c_src = self.root / 'sample_native_app.c'
        c_bin = self.root / 'LumenSampleNative'
        c_src.write_text(
            '#include <execinfo.h>\n'
            '#include <signal.h>\n'
            '#include <string.h>\n'
            '#include <unistd.h>\n'
            'static void handler(int sig) {\n'
            '    void *frames[32];\n'
            '    const char *hdr = "\\n=== LUMEN_NATIVE_CRASH signal=11 ===\\n";\n'
            '    if (write(2, hdr, strlen(hdr)) < 0) _exit(139);\n'
            '    int n = backtrace(frames, 32);\n'
            '    backtrace_symbols_fd(frames, n, 2);\n'
            '    const char *ftr = "=== END_LUMEN_NATIVE_CRASH ===\\n";\n'
            '    if (write(2, ftr, strlen(ftr)) < 0) _exit(139);\n'
            '    signal(sig, SIG_DFL);\n'
            '    raise(sig);\n'
            '}\n'
            '__attribute__((noinline)) static void inner_fault_trigger(void) {\n'
            '    raise(SIGSEGV);\n'
            '}\n'
            '__attribute__((noinline)) static void open_folder_action(void) {\n'
            '    inner_fault_trigger();\n'
            '}\n'
            'int main(void) {\n'
            '    signal(SIGSEGV, handler);\n'
            '    open_folder_action();\n'
            '    return 0;\n'
            '}\n',
            encoding='utf-8',
        )
        subprocess.run(['gcc', '-g', '-O0', str(c_src), '-o', str(c_bin)], check=True)
        log_file = self.root / 'Files.log'
        with log_file.open('wb') as handle:
            proc = subprocess.run([str(c_bin)], stdout=handle, stderr=subprocess.STDOUT, check=False)
        self.assertLess(proc.returncode, 0)

        stand_in = _StandInIngest()
        self.addCleanup(stand_in.close)
        with patch.dict(os.environ, {
            'LUMEN_CRASH_REPORTS_ALLOW': '1',
            'LUMEN_SENTRY_NATIVE_DSN': stand_in.dsn('222'),
            'LUMEN_SESSION_VERSION': '26.04.1-3',
        }):
            crash_reports.set_enabled(True)
            # Normal exit (0) and SIGTERM (-15) without crash blocks send nothing.
            self.assertIsNone(crash_reports.report_native_exit('Files', 0, log_text='ok\n'))
            self.assertIsNone(crash_reports.report_native_exit('Files', -signal.SIGTERM, log_text='stopped\n'))
            self.assertEqual(stand_in.envelopes, [])

            # Real SIGSEGV exit sends symbolicated stack frames with function + file + line.
            eid = crash_reports.report_native_exit('Files', proc.returncode, log_path=log_file)
            self.assertIsNotNone(eid)
            self.assertEqual(len(stand_in.envelopes), 1)
            payload = stand_in.envelopes[0]['payload']
            self.assertEqual(stand_in.envelopes[0]['path'], '/api/222/envelope/')
            self.assertEqual(payload['tags']['app'], 'Files')
            self.assertEqual(payload['tags']['signal'], 'SIGSEGV')
            frames = payload['exception']['values'][0]['stacktrace']['frames']
            functions = [f['function'] for f in frames]
            self.assertIn('open_folder_action', functions)
            self.assertIn('inner_fault_trigger', functions)
            # Caller-to-callee order puts main before open_folder_action before inner_fault_trigger.
            self.assertLess(functions.index('open_folder_action'), functions.index('inner_fault_trigger'))
            fault_frame = next(f for f in frames if f['function'] == 'inner_fault_trigger')
            self.assertTrue(fault_frame['filename'].endswith('sample_native_app.c'))
            self.assertGreater(fault_frame.get('lineno', 0), 10)

    def test_gnustep_objc_demangling_and_in_app_tagging(self):
        self.assertEqual(
            crash_reports._demangle_objc_symbol('_i_LumenVerifyController__triggerSentryVerificationFault_'),
            '-[LumenVerifyController triggerSentryVerificationFault:]',
        )
        self.assertEqual(
            crash_reports._demangle_objc_symbol('_c_LMReview__presentIn_header_title_'),
            '+[LMReview presentIn:header:title:]',
        )
        self.assertEqual(
            crash_reports._demangle_objc_symbol('_i_SettingsView_Privacy__reviewCrashReports'),
            '-[SettingsView(Privacy) reviewCrashReports]',
        )
        scrubbed = crash_reports.scrub_event({
            'exception': {'values': [{'stacktrace': {'frames': [
                {'abs_path': '/desktop/shell.py', 'filename': 'shell.py', 'in_app': False},
                {'abs_path': '/usr/lib/python3/dist-packages/sentry_sdk/hub.py', 'filename': 'hub.py', 'in_app': False},
            ]}}]}
        })
        f0, f1 = scrubbed['exception']['values'][0]['stacktrace']['frames']
        self.assertTrue(f0['in_app'])
        self.assertFalse(f1['in_app'])


if __name__ == '__main__':
    unittest.main()
