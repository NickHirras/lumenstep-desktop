# SPDX-License-Identifier: GPL-2.0-or-later
"""The notice that updates need a restart or a new login, with planted files and no session."""
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from notifications import GLib, Store, UPDATES
from update_notice import UpdateNotice, WORDS, decide, needed


class Decision(unittest.TestCase):
    def test_a_restart_covers_a_new_login_and_an_unknown_session_is_never_told(self):
        self.assertIsNone(needed(False, '0.11.0-1', '0.11.0-1'))
        self.assertEqual(needed(False, '0.11.0-1', '0.12.0-1'), 'logout')
        self.assertEqual(needed(True, '0.11.0-1', '0.11.0-1'), 'restart')
        self.assertEqual(needed(True, '0.11.0-1', '0.12.0-1'), 'restart')
        # A session from before it carried its version, or a system without the file.
        self.assertIsNone(needed(False, '', '0.12.0-1'))
        self.assertIsNone(needed(False, '0.11.0-1', ''))

    def test_said_once_for_one_pending_restart(self):
        what, state = decide('restart', {}, 'boot-1', 'session-1')
        self.assertEqual(what, 'announce')
        # The same session looks again, and so does the next one before any restart.
        self.assertEqual(decide('restart', state, 'boot-1', 'session-1')[0], 'restore')
        what, state = decide('restart', state, 'boot-1', 'session-2')
        self.assertEqual(what, 'restore')
        # After the restart nothing is pending, and the next time is new.
        what, state = decide(None, state, 'boot-2', 'session-3')
        self.assertEqual((what, state), ('withdraw', {'boot': 'boot-2', 'session': 'session-3'}))
        self.assertEqual(decide('restart', state, 'boot-2', 'session-3')[0], 'announce')

    def test_a_new_login_is_owed_by_one_session_only(self):
        what, state = decide('logout', {}, 'boot-1', 'session-1')
        self.assertEqual(what, 'announce')
        self.assertEqual(decide('logout', state, 'boot-1', 'session-1')[0], 'restore')
        # Another update lands under the next session: that is news again.
        self.assertEqual(decide('logout', state, 'boot-1', 'session-2')[0], 'announce')

    def test_what_was_dismissed_stays_away_until_it_is_another_matter(self):
        state = {'boot': 'boot-1', 'session': 'session-1', 'restart': 'dismissed', 'logout': 'dismissed'}
        self.assertEqual(decide('restart', state, 'boot-1', 'session-2')[0], 'withdraw')
        self.assertEqual(decide('logout', state, 'boot-1', 'session-1')[0], 'withdraw')
        self.assertEqual(decide('logout', state, 'boot-1', 'session-2')[0], 'announce')
        self.assertEqual(decide('restart', state, 'boot-2', 'session-3')[0], 'announce')

    def test_unreadable_state_is_no_state(self):
        for state in (None, [], 'said', {'boot': 7}):
            self.assertEqual(decide('restart', state, 'boot-1', 'session-1')[0], 'announce')


class Notice(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.restart, self.version = self.root / 'reboot-required', self.root / 'version'
        self.version.write_text('0.11.0-1\n')
        self.state = self.root / 'state/lumenstep/update-notice.json'
        self.notices = []
        self.addCleanup(lambda: [notice.shutdown() for notice in self.notices])

    def session(self, name='session-1', boot='boot-1', started='0.11.0-1'):
        """A sign-in: a shell with an empty history, as every session starts."""
        store = Store()
        store.present = Mock(return_value=True)
        store.signal = Mock()
        leave = Mock()
        notice = UpdateNotice(store, leave, state=self.state, started=started, session=name, boot=boot,
                              restart_file=self.restart, version_file=self.version, settle_ms=20)
        self.notices.append(notice)
        return store, leave, notice

    def wait(self, done, what):
        context, deadline = GLib.MainContext.default(), time.monotonic() + 5
        while not done():
            self.assertLess(time.monotonic(), deadline, f'Timed out waiting for {what}')
            context.iteration(False)
            time.sleep(0.01)

    def only(self, store):
        self.assertEqual(len(store.entries), 1, store.entries)
        return next(iter(store.entries.values()))

    def test_nothing_pending_says_nothing_and_writes_no_history(self):
        store, _, _ = self.session()
        self.assertFalse(store.entries)
        store.present.assert_not_called()

    def test_a_pending_restart_is_one_calm_entry_whose_action_asks_to_restart(self):
        self.restart.touch()
        store, leave, _ = self.session()
        entry = self.only(store)
        self.assertEqual((entry.source, entry.name, entry.summary, entry.actions),
                         (UPDATES, 'Updates', 'Restart to finish updating', {'default': 'Restart…'}))
        self.assertEqual(entry.body, WORDS['restart']['body'])
        # Ordinary news, not an alarm: one cue, the dot, and no warning mark on the bell.
        self.assertEqual((entry.section, store.counts()), ('New', (0, 1)))
        store.present.assert_called_once()
        # The action asks, and the answer may be Cancel: the entry stays.
        self.assertTrue(store.activate(entry, 'default'))
        leave.assert_called_once_with('restart')
        self.assertTrue(store.live(entry))
        self.assertEqual((entry.section, store.counts()), ('Earlier', (0, 0)))
        # Two hundred later notifications do not push it out of the history.
        for number in range(250):
            store.notify(':1.9', 'Sample', 0, '', f'News {number}', '', [], {}, -1)
        self.assertTrue(store.live(entry))

    def test_the_next_sign_in_puts_it_back_without_a_word(self):
        self.restart.touch()
        self.session('session-1')
        store, _, _ = self.session('session-2')
        entry = self.only(store)
        self.assertEqual((entry.summary, entry.section, store.counts()),
                         ('Restart to finish updating', 'Earlier', (0, 0)))
        store.present.assert_not_called()
        # A shell that starts again inside one session is no different.
        store, _, _ = self.session('session-2')
        self.assertEqual(self.only(store).section, 'Earlier')
        store.present.assert_not_called()

    def test_dismissing_it_is_remembered_until_the_restart(self):
        self.restart.touch()
        store, _, _ = self.session('session-1')
        store.close(self.only(store))
        self.assertEqual(json.loads(self.state.read_text())['restart'], 'dismissed')
        store, _, _ = self.session('session-2')
        self.assertFalse(store.entries)
        # The computer restarts, and a later update needs another restart.
        self.restart.unlink()
        store, _, _ = self.session('session-3', boot='boot-2')
        self.assertFalse(store.entries)
        self.restart.touch()
        store, _, _ = self.session('session-4', boot='boot-2')
        self.assertEqual(self.only(store).section, 'New')
        store.present.assert_called_once()

    def test_it_appears_when_the_system_says_so_while_the_session_runs(self):
        store, _, _ = self.session()
        self.restart.touch()
        self.wait(lambda: store.entries, 'the restart notice')
        self.assertEqual(self.only(store).summary, 'Restart to finish updating')
        store.present.assert_called_once()
        # A second package saying the same thing changes nothing.
        self.restart.write_text('again\n')
        self.wait(lambda: not self.notices[-1].timer, 'the second look')
        self.only(store)
        store.present.assert_called_once()

    def test_an_update_of_the_desktop_under_a_session_asks_for_a_new_login(self):
        store, leave, _ = self.session(started='0.11.0-1')
        # dpkg writes the new file beside the old one and renames it into place.
        new = self.root / 'version.dpkg-new'
        new.write_text('0.12.0-1\n')
        os.replace(new, self.version)
        self.wait(lambda: store.entries, 'the notice after the version changed')
        entry = self.only(store)
        self.assertEqual((entry.summary, entry.actions, entry.section),
                         ('Log out to finish updating', {'default': 'Log Out…'}, 'New'))
        self.assertTrue(store.activate(entry, 'default'))
        leave.assert_called_once_with('logout')
        # A shell that starts again in that session still runs under the old desktop.
        store, _, _ = self.session(started='0.11.0-1')
        self.assertEqual(self.only(store).section, 'Earlier')
        store.present.assert_not_called()
        # Logging in again is the end of it.
        store, _, _ = self.session('session-2', started='0.12.0-1')
        self.assertFalse(store.entries)

    def test_a_restart_takes_the_place_of_a_new_login(self):
        self.version.write_text('0.12.0-1\n')
        store, _, _ = self.session(started='0.11.0-1')
        self.assertEqual(self.only(store).summary, 'Log out to finish updating')
        self.restart.touch()
        self.wait(lambda: self.only(store).summary == 'Restart to finish updating', 'the restart notice')
        self.assertEqual(self.only(store).section, 'New')

    def test_a_session_that_does_not_know_its_version_is_not_told_to_log_out(self):
        self.version.write_text('0.12.0-1\n')
        store, _, _ = self.session(started='')
        self.assertFalse(store.entries)

    def test_turned_off_in_settings_it_stays_off(self):
        self.restart.touch()
        store = Store()
        store.modes[UPDATES] = 'off'
        store.present = Mock(return_value=True)
        self.notices.append(UpdateNotice(store, Mock(), state=self.state, started='', session='s', boot='b',
                                         restart_file=self.restart, version_file=self.version))
        self.assertFalse(store.entries)

    def test_the_end_of_a_session_is_not_a_dismissal(self):
        self.restart.touch()
        store, _, notice = self.session('session-1')
        notice.shutdown()
        store.clear_all()
        self.assertEqual(json.loads(self.state.read_text())['restart'], 'said')


if __name__ == '__main__':
    unittest.main()
