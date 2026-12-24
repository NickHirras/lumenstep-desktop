# SPDX-License-Identifier: GPL-2.0-or-later
"""Welcome opens once for a new account, and never for one already at home."""
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import testenv
testenv.isolate()

import first_sign_in  # noqa: E402

REAL = dict(available=True, installed=True, personal=True, live=False, restart=False, test=False)


class FirstSignIn(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        patch = mock.patch.dict('os.environ', clear=False)
        patch.start()
        self.addCleanup(patch.stop)
        first_sign_in.os.environ.pop('XDG_STATE_HOME', None)
        self.logs = self.home / '.local/state/lumenstep/logs'

    def session(self, name):
        path = self.logs / name
        path.mkdir(parents=True)
        (path / 'session.log').touch()
        return path

    def test_a_new_account_meets_it_once(self):
        current = self.session('20261224-090000.a1B2c3')
        (self.logs / 'latest').symlink_to(current.name)
        self.assertTrue(first_sign_in.due(self.home, current_logs=current, **REAL))
        self.assertEqual(first_sign_in.read(self.home), first_sign_in.PENDING)
        # A Welcome that never appeared is offered again at the next sign-in.
        later = self.session('20261225-090000.d4E5f6')
        self.assertTrue(first_sign_in.due(self.home, current_logs=later, **REAL))
        # Once its window has appeared it never returns.
        first_sign_in.write(self.home, first_sign_in.SEEN)
        self.assertFalse(first_sign_in.due(self.home, current_logs=later, **REAL))
        self.assertEqual(first_sign_in.read(self.home), first_sign_in.SEEN)

    def test_an_account_already_at_home_is_never_greeted(self):
        for marker in ('.config/lumenstep-desktop.json', '.lumenstep-imported-v1',
                       '.local/state/lumenstep/logs/20261201-080000.zzzzzz/session.log'):
            with self.subTest(marker):
                with tempfile.TemporaryDirectory() as folder:
                    home = Path(folder)
                    (home / marker).parent.mkdir(parents=True, exist_ok=True)
                    (home / marker).touch()
                    current = home / '.local/state/lumenstep/logs/20261224-090000.a1B2c3'
                    current.mkdir(parents=True)
                    self.assertFalse(first_sign_in.due(home, current_logs=current, **REAL))
                    self.assertEqual(first_sign_in.read(home), first_sign_in.SEEN)
                    self.assertFalse(first_sign_in.due(home, current_logs=current, **REAL))

    def test_only_a_real_first_sign_in_counts(self):
        for change in ('available', 'installed', 'personal'):
            self.assertFalse(first_sign_in.due(self.home, **dict(REAL, **{change: False})), change)
        for change in ('live', 'restart', 'test'):
            self.assertFalse(first_sign_in.due(self.home, **dict(REAL, **{change: True})), change)
        # None of those sessions decided anything for the account.
        self.assertIsNone(first_sign_in.read(self.home))
        self.assertFalse(first_sign_in.record_path(self.home).exists())

    def test_a_damaged_record_is_decided_again(self):
        path = first_sign_in.record_path(self.home)
        path.parent.mkdir(parents=True)
        for text in ('', 'not json', '[]', '{"state": "later"}'):
            path.write_text(text)
            self.assertIsNone(first_sign_in.read(self.home), text)
        self.assertTrue(first_sign_in.due(self.home, **REAL))

    def test_a_home_that_cannot_keep_the_record_is_left_alone(self):
        with mock.patch.object(first_sign_in, 'write', side_effect=OSError):
            self.assertFalse(first_sign_in.due(self.home, **REAL))

    def test_the_usb_session_is_recognized(self):
        cmdline = self.home / 'cmdline'
        cmdline.write_text('BOOT_IMAGE=/live/vmlinuz boot=live quiet splash\n')
        self.assertTrue(first_sign_in.is_live(cmdline))
        cmdline.write_text('BOOT_IMAGE=/vmlinuz root=UUID=1 quiet noboot=live\n')
        self.assertFalse(first_sign_in.is_live(cmdline))
        self.assertFalse(first_sign_in.is_live(self.home / 'missing'))


if __name__ == '__main__':
    unittest.main()
