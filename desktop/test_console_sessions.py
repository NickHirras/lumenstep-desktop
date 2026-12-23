# SPDX-License-Identifier: GPL-2.0-or-later
"""Opt-in console session storage, recall and reviewed changes."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shlex
import stat
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_sessions as sessions
import console_workflows as workflows


class SessionTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(TemporaryDirectory()))
        self.state = root/'state'
        self.enterContext(patch.dict(os.environ, HOME=str(root), XDG_STATE_HOME=str(self.state),
                                     XDG_CONFIG_HOME=str(root/'config')))
        self.folder = self.state/'lumenstep'/'console-sessions'
        self.path = self.folder/'Work.json'
        self.console = sessions.Sessions()

    def open(self):
        return self.console.handle(['session', 'Work'])

    def test_private_default_and_pause(self):
        s = self.console
        self.assertEqual(s.remember(['status']), '/status')
        self.assertEqual(s.history, ['/status'])
        s.remember_thread('t-10000000')
        self.assertFalse(s.thread)
        for cmd in (['pin', '/status'], ['bookmark'], ['session', 'forget', 'Work']):
            with self.assertRaises(ValueError):
                s.handle(cmd)
        self.assertFalse(s.handle(['session'])['actions'])
        self.assertFalse(self.state.exists())
        self.assertFalse(self.open()['actions'])
        self.assertFalse(s.history)
        self.assertEqual(stat.S_IMODE(self.folder.stat().st_mode), 0o700)
        s.remember(['theme', 'dark'])
        s.remember(['theme', 'dark'])
        s.remember_thread('t-ef123456')
        s.remember_thread('t-ef123456\nprivate')
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)
        initial = self.path.read_bytes()
        s.handle(['session', 'off'])
        self.assertFalse(s.name or s.history or s.thread)
        s.remember(['apps'])
        s.remember_thread('t-aaaaaaaa')
        self.assertEqual(self.path.read_bytes(), initial)
        restored = self.open()
        self.assertIn(('/chat t-ef123456', 'Resume conversation'), restored['actions'])
        self.assertEqual(s.history, ['/theme dark'])
        fresh = sessions.Sessions()
        self.assertFalse(fresh.name or fresh.history or fresh.thread)
        self.assertEqual(fresh.names(), ['Work'])

    def test_state_root_and_fallback(self):
        with patch.dict(os.environ, XDG_STATE_HOME='relative'):
            with self.assertRaises(ValueError):
                self.open()
        with patch.dict(os.environ, XDG_STATE_HOME=''):
            self.open()
            self.assertTrue((self.state.parent/'.local/state/lumenstep/console-sessions/Work.json').is_file())
        self.state.mkdir(mode=0o300)
        try:
            self.open()
            self.assertEqual(self.console.names(), ['Work'])
        finally:
            self.state.chmod(0o700)

    def test_strict_allowlist_and_no_transcript(self):
        self.open()
        s = self.console
        safe = (['theme', 'light'], ['audio', 'input'], ['windows'], ['settings', 'get', 'dock.size'],
                ['doctor', 'storage'], ['quiet', '30m'], ['watch', 'jobs'])
        for argv in safe:
            self.assertEqual(s.remember(argv), '/' + shlex.join(argv))
        before = self.path.read_bytes()
        for argv in (['files', '/tmp/private'], ['logs', '--find', 'private'], ['notify', 'private'],
                     ['assistant', 'read', 't-c0ffee42'], ['chat', 'new'], ['ask', 'private'],
                     ['plan', 'private'], ['run', 'private'], ['apps', 'private'], ['open', 'private'],
                     ['windows', 'focus', '@123'], ['settings', 'get', 'private'], ['workspace', 'switch', 'private'],
                     ['network', 'vpn', 'connect', 'private'], ['bluetooth', 'connect', 'private'],
                     ['audio', 'mute', '@private'], ['audio', 'use', 'private'], ['power', 'profile', 'private'],
                     ['capture', 'outputs', 'private'], ['dev', 'build'], ['scene', 'edit', 'A', 'document', 'private'],
                     ['watch', 'logs'], ['doctor', 'unknown'], ['theme', 'light\nprivate'],
                     *[argv + ['private'] for argv in safe]):
            self.assertEqual(s.remember(argv), '', argv)
            with self.assertRaises(ValueError, msg=argv):
                s.handle(['pin', *argv])
            with self.assertRaises(ValueError, msg=argv):
                s.handle(['bookmark'], last=argv, result={'lines': ['private']})
        self.assertEqual(self.path.read_bytes(), before)

    def test_bookmarks_keep_only_bounded_counts(self):
        self.open()
        s = self.console
        private = dict(lines=['private'], workspace='private', arbitrary='private')
        status = dict(private, window_count=6, job_count=1)
        summary = sessions.snapshot(['status'], status)
        self.assertEqual(summary, {'windows': 6, 'activities': 1})
        s.handle(['bookmark'], last=['status'], result=summary)
        s.handle(['bookmark'], last=['status'], result=dict(status, window_count=5))
        s.handle(['bookmark'], last=['doctor'], result=dict(private, checks={
            'private': {'unavailable': True}, 'storage': {'path': 'private'}}))
        s.handle(['bookmark'], last=['windows', 'list'], result=dict(private, windows=[private, private]))
        s.handle(['bookmark'], last=['apps'], result=dict(private, apps=[private]))
        s.handle(['bookmark'], last=['power'], result=private)
        self.assertNotIn('private', self.path.read_text())
        self.assertEqual(sessions.snapshot(['status'], dict(window_count=True, job_count=10**9)), {})
        self.assertEqual(sessions.snapshot(['status'], dict(window_count=-3, job_count='private')), {})
        self.assertEqual(sessions.snapshot(['apps', 'private'], dict(apps=[private])), {})
        self.open()
        lines = s.handle(['bookmark', 'list'])['lines']
        self.assertEqual(len(lines), 5)
        self.assertIn('Windows 5 · Activities 1', lines[0])
        self.assertIn('Checks 2 · Unavailable 1', lines[1])
        self.assertIn('Windows 2', lines[2])
        self.assertIn('Apps 1', lines[3])
        self.assertIn('Run for current results', lines[4])
        review = s.handle(['bookmark', 'remove', '2'])
        self.assertIn('/doctor', review['lines'][0])
        self.assertIn('/doctor', s.bookmarks)
        review['apply']()
        self.assertNotIn('/doctor', s.bookmarks)

    def test_pins_and_reopen_never_run_actions(self):
        workflows.save('New focus', [['open', 'private']])
        self.open()
        s = self.console
        s.handle(['pin', '/status'])
        s.handle(['pin', '/status'])
        s.handle(['pin', '/run', 'New focus'])
        self.assertNotIn('private', self.path.read_text())
        s.handle(['session', 'Other work'])
        self.assertFalse(s.pins)
        self.assertIn(("/session 'Other work'", 'Resume session'), s.handle(['session', 'list'])['actions'])
        with patch.object(workflows, 'load', side_effect=AssertionError), patch.object(workflows, 'apply', side_effect=AssertionError):
            reopened = self.open()
            self.assertEqual(s.pins, ['/status', "/run 'New focus'"])
            self.assertIn(("/run 'New focus'", 'Pinned'), reopened['actions'])
        self.assertEqual(s.handle(['pin'])['actions'], reopened['actions'])
        for bad in ('0', '01', '-1', '3', 'x'):
            with self.assertRaises(ValueError):
                s.handle(['pin', 'remove', bad])
        s.handle(['pin', 'remove', '1'])['apply']()
        self.assertEqual(s.pins, ["/run 'New focus'"])

    def test_stale_reviews_and_forgotten_sessions(self):
        self.open()
        s = self.console
        s.handle(['pin', '/apps'])
        other = sessions.Sessions()
        other.handle(['session', 'Work'])
        reviews = [s.handle(['session', 'forget', 'Work']), s.handle(['pin', 'remove', '1'])]
        self.assertTrue(self.path.exists())
        other.remember(['status'])
        for review in reviews:
            with self.assertRaisesRegex(ValueError, 'changed'):
                review['apply']()
        self.assertTrue(self.path.exists())
        self.open()
        self.assertEqual(s.history, ['/status'])
        self.assertEqual(s.pins, ['/apps'])
        review = s.handle(['session', 'forget', 'Work'])
        review['apply']()
        self.assertFalse(s.name or s.history or s.pins or self.path.exists())
        with self.assertRaises(ValueError):
            review['apply']()
        self.open()
        with self.assertRaisesRegex(ValueError, 'changed'):
            other.remember(['windows'])
        self.assertFalse(other.name)
        self.open()
        self.assertFalse(s.history)

    def test_competing_writers_preserve_each_others_changes(self):
        def save(verb):
            s = sessions.Sessions()
            s.handle(['session', 'Work'])
            s.handle(['pin', '/' + verb])
            s.remember([verb])

        commands = ['status', 'apps', 'workspace', 'doctor', 'audio', 'power', 'jobs', 'displays']
        with ThreadPoolExecutor(max_workers=3) as pool:
            list(pool.map(save, commands))
        self.open()
        self.assertCountEqual(self.console.pins, ['/' + verb for verb in commands])
        self.assertCountEqual(self.console.history, self.console.pins)
        self.assertEqual(list(self.folder.iterdir()), [self.path])

    def test_reject_untrusted_state(self):
        self.open()
        original = json.loads(self.path.read_text())
        for changes in (dict(history=['/ask private']), dict(history=['/status '] * 100),
                        dict(pins=['/run ../private']), dict(pins=['/theme dark\n/quit']),
                        dict(pins=['/run "unfinished']), dict(history=['/status'] * 101),
                        dict(bookmarks={'/status': {'windows': True}}), dict(bookmarks={'/audio': {'private': 1}}),
                        dict(bookmarks={'/theme dark': {}}), dict(bookmarks={'/apps': {'apps': -5}}),
                        dict(thread='t-deadbeef private'), dict(identity=None), dict(extra='private')):
            bad = json.dumps(dict(original, **changes))
            self.path.write_text(bad)
            with self.assertRaises(ValueError, msg=changes):
                self.open()
            self.assertEqual(self.path.read_text(), bad)
        for bad in (b'x' * 65537, b'[', b'\xff', b'[' * 4000, b'null'):
            self.path.write_bytes(bad)
            with self.assertRaises(ValueError):
                self.open()

    def test_symlink_permissions_and_special_files(self):
        self.state.symlink_to(self.state.parent, target_is_directory=True)
        with self.assertRaises(ValueError):
            self.open()
        self.assertFalse((self.state.parent/'lumenstep').exists())
        self.state.unlink()
        self.open()
        self.folder.chmod(0o755)
        with self.assertRaises(ValueError):
            self.open()
        self.folder.chmod(0o700)
        self.path.chmod(0o640)
        with self.assertRaises(ValueError):
            self.open()
        self.path.chmod(0o600)
        victim = self.path.rename(self.state/'victim')
        before = victim.read_bytes()
        self.path.symlink_to(victim)
        self.assertFalse(self.console.names())
        with self.assertRaises(ValueError):
            self.open()
        self.path.unlink()
        os.link(victim, self.path)
        with self.assertRaises(ValueError):
            self.console.remember(['status'])
        self.path.unlink()
        os.mkfifo(self.path, 0o600)
        with self.assertRaises(ValueError):
            self.open()
        self.assertEqual(victim.read_bytes(), before)

    def test_failed_publication_does_not_change_session(self):
        self.open()
        before = self.path.read_bytes()
        with patch.object(os, 'replace', side_effect=OSError), self.assertRaises(ValueError):
            self.console.remember(['apps'])
        self.assertFalse(self.console.history)
        self.assertEqual(self.path.read_bytes(), before)
        self.assertEqual(list(self.folder.iterdir()), [self.path])

    def test_names_and_bounds(self):
        for name in ('..', '../private', '/tmp/private', '', 'forget', 'x' * 49, 'abc\n'):
            with self.assertRaises(ValueError):
                self.console.handle(['session', name])
        self.assertFalse(self.state.exists())
        self.open()
        s = self.console
        for i in range(105):
            s.remember(['status' if i % 2 else 'jobs'])
        for cmd in sorted(sessions._QUERIES)[:16]:
            s.handle(['pin', *cmd])
            s.handle(['bookmark'], last=cmd)
        with self.assertRaises(ValueError):
            s.handle(['pin', *sorted(sessions._QUERIES)[16]])
        with self.assertRaises(ValueError):
            s.handle(['bookmark'], last=sorted(sessions._QUERIES)[16])
        self.open()
        self.assertEqual(len(s.history), 100)
        self.assertEqual(s.history[0], '/status')
        for i in range(31):
            s.handle(['session', str(i)])
        with self.assertRaises(ValueError):
            s.handle(['session', 'Overflow'])
        self.open()
        self.assertEqual(len(s.names()), 32)
