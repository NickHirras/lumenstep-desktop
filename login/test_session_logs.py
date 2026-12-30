# SPDX-License-Identifier: GPL-2.0-or-later
"""Run with: PYTHONPATH=desktop python3 -B -m unittest login/test_session_logs.py"""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import app_logs

SCRIPT = Path(__file__).with_name('session-logs')


class SessionLogs(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state = Path(tmp.name) / 'state dir'
        self.base = self.state / 'lumenstep/logs'

    def start(self, mask='0022', state=None):
        return subprocess.run(
            ['bash', '-c', f'set -euo pipefail; umask {mask}; source "$1"; '
             'if open_session_logs; then printf "%s\\n%s\\n" "$LUMEN_LOGS" "$(umask)"; '
             'else printf "unavailable\\n%s\\n" "$(umask)"; fi', '-', str(SCRIPT)],
            env=dict(os.environ, XDG_STATE_HOME=str(self.state if state is None else state)),
            text=True, capture_output=True, check=True).stdout.splitlines()

    def test_private_directory(self):
        for mask in ('0002', '0022'):
            with self.subTest(mask=mask):
                state = self.state.parent / f'state {mask}'
                base = state / 'lumenstep/logs'
                out, after = self.start(mask, state=state)
                logs = Path(out)
                self.assertEqual(after, mask)
                self.assertEqual(logs.parent, base)
                self.assertEqual(base.stat().st_mode & 0o777, 0o700)
                self.assertEqual(logs.stat().st_mode & 0o777, 0o700)
                self.assertEqual((logs / 'session.log').stat().st_mode & 0o777, 0o600)
                self.assertEqual((base / 'latest').resolve(), logs.resolve())

    def test_prunes_only_old_sessions(self):
        for day in range(1, 8):
            (self.base / f'2020010{day}-120000.abcdef').mkdir(parents=True)
        (self.base / 'notes').mkdir()
        logs = Path(self.start()[0])
        left = {p.name for p in self.base.iterdir()}
        self.assertEqual(left, {logs.name, 'latest', 'notes', *(f'2020010{d}-120000.abcdef' for d in range(4, 8))})

    def test_unusable_location_does_not_fail_login(self):
        self.state.write_text('not a directory')
        self.assertEqual(self.start('0002'), ['unavailable', '0002'])


class AppLogs(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = Path(tmp.name) / 'out'
        self.logs = Path(tmp.name) / 'logs'
        self.out.mkdir()
        self.logs.mkdir()
        old_umask = os.umask(0o002)
        self.addCleanup(os.umask, old_umask)

    def write(self, text, stamp='120000'):
        with patch.object(app_logs.time, 'strftime', return_value=stamp), \
                app_logs.open_log(self.out, 'Files') as log:
            log.write(text)

    def test_relaunch_keeps_previous_output(self):
        with patch.dict(os.environ, LUMEN_LOGS=str(self.logs)):
            self.write('crash')
            self.write('again', '120001')
        self.assertEqual((self.logs / 'Files-120000.log').read_text(), 'crash')
        self.assertEqual((self.logs / 'Files-120000.log').stat().st_mode & 0o777, 0o600)
        self.assertEqual((self.out / 'Files.log').read_text(), 'again')

    def test_lost_directory_falls_back_without_truncating(self):
        with patch.dict(os.environ, LUMEN_LOGS=str(self.logs)):
            self.write('crash')
        with patch.dict(os.environ, LUMEN_LOGS=str(self.logs / 'missing')):
            self.write('again')
        self.assertEqual((self.logs / 'Files-120000.log').read_text(), 'crash')
        self.assertEqual((self.logs / 'Files-120000.log').stat().st_mode & 0o777, 0o600)
        self.assertEqual((self.out / 'Files.log').read_text(), 'again')

    def test_preview_uses_runtime_directory(self):
        with patch.dict(os.environ):
            os.environ.pop('LUMEN_LOGS', None)
            self.write('one')
            self.write('two')
        self.assertEqual((self.out / 'Files.log').read_text(), 'two')
        self.assertEqual((self.out / 'Files.log').stat().st_mode & 0o777, 0o600)
        self.assertFalse((self.out / 'Files.log').is_symlink())


if __name__ == '__main__':
    unittest.main()
