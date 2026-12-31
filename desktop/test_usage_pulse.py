#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and loopback tests for opt-in weekly usage summaries (desktop/usage_pulse.py)."""
from __future__ import annotations

from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import motion
import usage_pulse


class _StandInPulseServer:
    """Local 127.0.0.1 HTTP stand-in that never touches external networks."""

    def __init__(self, status: int = 200, redirect_to: str = ''):
        self.received: list[dict] = []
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
                outer.received.append({
                    'path': self.path,
                    'headers': {k.lower(): v for k, v in self.headers.items()},
                    'payload': json.loads(raw),
                })
                self.send_response(outer.status)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(b'{"ok":true}')

            def log_message(self, *_):
                pass

        self.server = HTTPServer(('127.0.0.1', 0), Handler)
        self.port = self.server.server_port
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    @property
    def url(self) -> str:
        return f'http://127.0.0.1:{self.port}/v1/pulse'

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()


class UsagePulseTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='lumen-pulse-unit-')
        self.root = Path(self.tmp.name)
        self.cfg_dir = self.root / 'config'
        self.cfg = self.cfg_dir / 'lumenstep-usage-pulse.json'
        self.state = self.root / 'state' / 'usage-pulse'
        self.env_patch = patch.dict(os.environ, {
            'XDG_CONFIG_HOME': str(self.cfg_dir),
            'LUMEN_USAGE_PULSE_CONFIG': str(self.cfg),
            'LUMEN_USAGE_PULSE_STATE_DIR': str(self.state),
        }, clear=False)
        self.env_patch.start()

    def tearDown(self):
        self.env_patch.stop()
        self.tmp.cleanup()

    def test_off_by_default_zero_threads_and_isolated_by_testenv(self):
        before_threads = {t.ident for t in threading.enumerate()}
        self.assertFalse(usage_pulse.has_preference_file())
        self.assertFalse(usage_pulse.is_enabled())
        self.assertFalse(usage_pulse.may_send())

        # Recording while disabled writes zero files and returns False.
        self.assertFalse(usage_pulse.record_app_launch('Files'))
        self.assertFalse(usage_pulse.record_feature('assistant'))
        self.assertFalse(usage_pulse.record_input_kind('keyboard'))
        self.assertFalse(usage_pulse.record_unhandled_mime('application/x-blender'))
        self.assertFalse(self.state.exists())

        snap = usage_pulse.snapshot()
        self.assertFalse(snap['enabled'])
        self.assertIn('Example (no weekly summaries sent from this account yet)', snap['preview'])
        self.assertIn('Personal data: none', snap['preview'])
        after_threads = {t.ident for t in threading.enumerate()}
        self.assertEqual(before_threads, after_threads)

    def test_allowlists_reject_third_party_apps_filenames_paths_and_pii(self):
        self.assertTrue(usage_pulse.set_enabled(True))
        self.assertEqual(self.cfg.stat().st_mode & 0o777, 0o600)

        # Allowed bundled apps, features, input kinds, and standard MIMEs succeed.
        self.assertTrue(usage_pulse.record_app_launch('Files'))
        self.assertTrue(usage_pulse.record_app_launch('Files'))
        self.assertTrue(usage_pulse.record_app_launch('Terminal'))
        self.assertTrue(usage_pulse.record_feature('assistant'))
        self.assertTrue(usage_pulse.record_input_kind('touchpad'))
        self.assertTrue(usage_pulse.record_unhandled_mime('application/x-blender'))
        self.assertTrue(usage_pulse.record_unhandled_mime('VIDEO/X-Matroska'))

        # Disallowed third-party apps, paths, arguments, filenames, and bad MIMEs are rejected.
        for bad_app in ('firefox', '/usr/bin/vlc', 'Files --open /home/maya/tax.pdf', ''):
            self.assertFalse(usage_pulse.record_app_launch(bad_app), bad_app)
        for bad_feat in ('unknown_feature', '/home/maya', 'maya@example.org'):
            self.assertFalse(usage_pulse.record_feature(bad_feat), bad_feat)
        for bad_input in ('neural_link', 'usb:046d:c52b'):
            self.assertFalse(usage_pulse.record_input_kind(bad_input), bad_input)
        for bad_mime in (
            'TaxReturn2026.pdf',
            '/home/maya/Documents/secret.pdf',
            'maya@example.org',
            'text/plain; charset=utf-8',
            'custom/nonstandard',
            'application/bad\nline',
        ):
            self.assertFalse(usage_pulse.record_unhandled_mime(bad_mime), bad_mime)

        payload = usage_pulse.build_pulse_payload()
        self.assertEqual(payload['app_launches'], {'Files': 2, 'Terminal': 1})
        self.assertEqual(payload['features'], {'assistant': 1})
        self.assertEqual(payload['input_kinds'], {'touchpad': 1})
        self.assertEqual(payload['unhandled_mimes'], {
            'application/x-blender': 1,
            'video/x-matroska': 1,
        })

        # Turning off weekly summaries deletes unsent state and its ephemeral week_token.
        self.assertTrue(usage_pulse.state_path().is_file())
        self.assertTrue(usage_pulse.set_enabled(False))
        self.assertFalse(usage_pulse.state_path().exists())

    def test_ephemeral_week_token_rotates_and_discards_previous_token_on_new_iso_week(self):
        self.assertTrue(usage_pulse.set_enabled(True))
        week_a = datetime(2026, 5, 6, 12, 0, tzinfo=timezone.utc)   # 2026-W19
        week_b = datetime(2026, 5, 13, 12, 0, tzinfo=timezone.utc)  # 2026-W20

        self.assertTrue(usage_pulse.record_app_launch('Editor', now=week_a))
        first = usage_pulse.build_pulse_payload(now=week_a)
        token_a = first['week_token']
        self.assertEqual(first['week_bucket'], '2026-W19')
        self.assertEqual(len(token_a), 32)

        # Within the same ISO week, the deduplication token stays stable.
        self.assertTrue(usage_pulse.record_app_launch('Notes', now=week_a))
        same_week = usage_pulse.build_pulse_payload(now=week_a)
        self.assertEqual(same_week['week_token'], token_a)
        self.assertEqual(same_week['app_launches'], {'Editor': 1, 'Notes': 1})

        # When the ISO week advances, the old token and old counts are discarded completely.
        self.assertTrue(usage_pulse.record_app_launch('Calculator', now=week_b))
        rotated = usage_pulse.build_pulse_payload(now=week_b)
        self.assertEqual(rotated['week_bucket'], '2026-W20')
        self.assertNotEqual(rotated['week_token'], token_a)
        self.assertEqual(rotated['app_launches'], {'Calculator': 1})
        self.assertNotIn(token_a, usage_pulse.state_path().read_text(encoding='utf-8'))

    def test_coarse_install_age_buckets(self):
        marker = self.cfg_dir / 'lumenstep-initialized'
        self.cfg_dir.mkdir(parents=True, exist_ok=True)
        marker.write_text('', encoding='utf-8')
        base_ts = 1_800_000_000.0

        os.utime(marker, (base_ts - 2 * 86400, base_ts - 2 * 86400))
        self.assertEqual(usage_pulse.install_age_bucket(now_ts=base_ts, marker=marker), 'week_1')

        os.utime(marker, (base_ts - 21 * 86400, base_ts - 21 * 86400))
        self.assertEqual(usage_pulse.install_age_bucket(now_ts=base_ts, marker=marker), 'month_1')

        os.utime(marker, (base_ts - 120 * 86400, base_ts - 120 * 86400))
        self.assertEqual(usage_pulse.install_age_bucket(now_ts=base_ts, marker=marker), 'month_3+')

    def test_session_boundaries_https_requirement_and_redirect_blocking(self):
        usage_pulse.set_enabled(True)

        # Preview/non-personal and LUMEN_SESSION_TEST sessions never transmit.
        with patch.dict(os.environ, {'LUMEN_USAGE_PULSE_DISABLED': '0'}, clear=False):
            os.environ.pop('LUMEN_PERSONAL', None)
            os.environ.pop('LUMEN_USAGE_PULSE_ALLOW', None)
            self.assertFalse(usage_pulse.may_send())

        with patch.dict(os.environ, {
            'LUMEN_USAGE_PULSE_DISABLED': '0',
            'LUMEN_PERSONAL': '1',
            'LUMEN_SESSION_TEST': '1',
        }, clear=False):
            os.environ.pop('LUMEN_USAGE_PULSE_ALLOW', None)
            self.assertFalse(usage_pulse.may_send())

        # Only HTTPS or http://127.0.0.1 is permitted.
        for insecure in (
            'http://telemetry.lumenstep.org/v1/pulse',
            'http://localhost:8080/v1/pulse',
            'http://192.0.2.10/v1/pulse',
            'ftp://127.0.0.1/v1/pulse',
            'file:///etc/passwd',
        ):
            with patch.dict(os.environ, {'LUMEN_USAGE_PULSE_URL': insecure}):
                with self.assertRaises(ValueError, msg=insecure):
                    usage_pulse.pulse_url()

        redirecting = _StandInPulseServer(redirect_to='https://example.com/collect')
        self.addCleanup(redirecting.close)
        with patch.dict(os.environ, {
            'LUMEN_USAGE_PULSE_ALLOW': '1',
            'LUMEN_USAGE_PULSE_URL': redirecting.url,
        }):
            self.assertFalse(usage_pulse.maybe_send_weekly())

    def test_maybe_send_weekly_posts_once_per_week_saves_preview_and_resets_counters(self):
        stand_in = _StandInPulseServer(status=200)
        self.addCleanup(stand_in.close)

        week_1 = datetime(2026, 6, 3, 10, 0, tzinfo=timezone.utc)   # 2026-W23
        week_2 = datetime(2026, 6, 10, 10, 0, tzinfo=timezone.utc)  # 2026-W24

        usage_pulse.set_enabled(True)
        motion.follow(True)
        self.addCleanup(lambda: motion.follow(False))
        usage_pulse.record_app_launch('Files', now=week_1)
        usage_pulse.record_app_launch('Terminal', now=week_1)
        usage_pulse.record_feature('screenshot', now=week_1)
        usage_pulse.record_unhandled_mime('application/x-blender', now=week_1)

        with patch.dict(os.environ, {
            'LUMEN_USAGE_PULSE_ALLOW': '1',
            'LUMEN_USAGE_PULSE_URL': stand_in.url,
        }):
            sent = usage_pulse.maybe_send_weekly(
                {'display_scale': '150%', 'display_count': 2, 'dark_mode': True, 'input_kinds': ['keyboard']},
                now=week_1,
            )
            self.assertTrue(sent)
            self.assertEqual(len(stand_in.received), 1)
            body = stand_in.received[0]['payload']
            self.assertEqual(body['week_bucket'], '2026-W23')
            self.assertEqual(body['display_scale'], '150%')
            self.assertEqual(body['display_count_bucket'], '2')
            self.assertTrue(body['dark_mode'])
            self.assertTrue(body['reduce_motion'])
            self.assertEqual(body['app_launches'], {'Files': 1, 'Terminal': 1})
            self.assertEqual(body['features'], {'screenshot': 1})
            self.assertEqual(body['input_kinds'], {'keyboard': 1})
            self.assertEqual(body['unhandled_mimes'], {'application/x-blender': 1})

            # Saved last-pulse.txt is private (0600) and returned by preview_pulse_text().
            self.assertEqual(usage_pulse.last_pulse_path().stat().st_mode & 0o777, 0o600)
            preview = usage_pulse.preview_pulse_text()
            self.assertIn('Sent on 2026-06-03', preview)
            self.assertIn('Files (1)', preview)

            # Calling maybe_send_weekly again during the same ISO week sends nothing.
            usage_pulse.record_app_launch('Editor', now=week_1)
            self.assertFalse(usage_pulse.maybe_send_weekly(now=week_1))
            self.assertEqual(len(stand_in.received), 1)

            # Next ISO week sends once with a fresh unlinked week_token.
            usage_pulse.record_app_launch('Notes', now=week_2)
            self.assertTrue(usage_pulse.maybe_send_weekly(now=week_2))
            self.assertEqual(len(stand_in.received), 2)
            second_body = stand_in.received[1]['payload']
            self.assertEqual(second_body['week_bucket'], '2026-W24')
            self.assertNotEqual(second_body['week_token'], body['week_token'])
            self.assertEqual(second_body['app_launches'], {'Notes': 1})

    def test_failed_http_status_preserves_weekly_counters(self):
        failing = _StandInPulseServer(status=503)
        self.addCleanup(failing.close)
        week = datetime(2026, 7, 1, 9, 0, tzinfo=timezone.utc)

        usage_pulse.set_enabled(True)
        usage_pulse.record_app_launch('Mail', now=week)
        with patch.dict(os.environ, {
            'LUMEN_USAGE_PULSE_ALLOW': '1',
            'LUMEN_USAGE_PULSE_URL': failing.url,
        }):
            self.assertFalse(usage_pulse.maybe_send_weekly(now=week))

        kept = usage_pulse.build_pulse_payload(now=week)
        self.assertEqual(kept['app_launches'], {'Mail': 1})

    def test_lazy_import_stays_unread_at_rest_and_launcher_search_routes_to_privacy(self):
        import subprocess
        here = str(Path(__file__).resolve().parent)
        probe = subprocess.run(
            [
                sys.executable, '-B', '-c',
                f'import sys; sys.path.insert(0, {here!r})\n'
                'import testenv; testenv.isolate()\n'
                'import lazy; lazy.later("usage_pulse")\n'
                'import usage_pulse\n'
                'print(lazy.was_read("usage_pulse"))\n',
            ],
            capture_output=True,
            text=True,
            timeout=15,
        )
        self.assertEqual(probe.returncode, 0, probe.stderr)
        self.assertEqual(probe.stdout.strip(), 'False')

        import launcher_search
        hits = launcher_search.search_settings('weekly usage')
        self.assertTrue(hits)
        self.assertEqual(hits[0]['page'], 'privacy')
        self.assertEqual(hits[0]['key'], 'usagePulse.enabled')


if __name__ == '__main__':
    unittest.main()
