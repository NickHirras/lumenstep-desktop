# SPDX-License-Identifier: GPL-2.0-or-later
"""Private bookmark storage and read-only recovery from disposable Assistant history."""
import curses
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from assistant_broker import AssistantBroker
import console_comparisons as saved
from console_team import ROLES


class ComparisonBookmarks(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.state = self.home/'state'
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), XDG_STATE_HOME=str(self.state),
                                     XDG_RUNTIME_DIR=str(self.home), LUMEN_ASSISTANT_TEST='1'))
        self.folder = self.state/'lumenstep'/'comparisons'
        self.file = self.folder/'Morning walk.json'
        self.refs = [['t-00000001', 'm-10000001'], ['t-00000002', 'm-10000002']]

    def test_review_is_pure_and_freezes_only_original_refs(self):
        save = saved.prepare('Morning walk', 'compare', self.refs)
        self.refs[1][0] = 't-00000003'
        self.assertEqual(saved.names(), [])
        self.assertFalse(self.state.exists())
        save()
        self.assertEqual(self.folder.stat().st_mode & 0o777, 0o700)
        self.assertEqual(self.file.stat().st_mode & 0o777, 0o600)
        expected = dict(kind='compare', refs=[['t-00000001', 'm-10000001'], ['t-00000002', 'm-10000002']])
        self.assertEqual(json.loads(self.file.read_bytes()), expected)
        self.assertEqual(saved.load('Morning walk'), expected)
        remove = saved.remove('Morning walk')
        self.assertEqual(saved.names(), ['Morning walk'])
        remove()
        self.assertEqual(saved.names(), [])

    def test_save_collision_and_remove_race(self):
        first = saved.prepare('Morning walk', 'compare', self.refs)
        second = saved.prepare('Morning walk', 'team', self.refs)
        first()
        with self.assertRaises(ValueError):
            second()
        with self.assertRaises(ValueError):
            saved.prepare('Morning walk', 'team', self.refs)
        remove = saved.remove('Morning walk')
        self.file.rename(self.file.with_suffix('.old'))
        first()
        with self.assertRaisesRegex(ValueError, 'changed'):
            remove()
        self.assertEqual(saved.load('Morning walk')['kind'], 'compare')

    def test_bad_names_refs_and_capacity(self):
        for name in ('', '../report', ' name', 'hidden\n', 'x'*49, 'x/y'):
            for operation in (saved.load, saved.remove, lambda n: saved.prepare(n, 'compare', self.refs)):
                with self.assertRaises(ValueError):
                    operation(name)
        for refs in (None, [], self.refs[:1], [self.refs[0]]*2, self.refs*2,
                     [None, self.refs[1]], [self.refs[0], ['t-anything', 'm-12345678']]):
            with self.assertRaises(ValueError):
                saved.prepare('Report', 'team', refs)
        with self.assertRaises(ValueError):
            saved.prepare('Report', 'send', self.refs)
        with patch.object(saved, '_LIMIT', 1):
            saved.prepare('One', 'team', self.refs)()
            with self.assertRaises(ValueError):
                saved.prepare('Two', 'team', self.refs)()
            self.assertEqual(saved.names(), ['One'])

    def test_damaged_nonprivate_and_linked_bookmarks(self):
        saved.prepare('Morning walk', 'team', self.refs)()
        for raw in (b'bad', b'[]', b'0'*513,
                    json.dumps(dict(kind='compare', refs=self.refs, prompt='private')).encode()):
            self.file.write_bytes(raw)
            with self.assertRaises(ValueError):
                saved.load('Morning walk')
        self.file.chmod(0o644)
        with self.assertRaises(ValueError):
            saved.remove('Morning walk')
        self.file.chmod(0o600)
        os.link(self.file, self.home/'link')
        with self.assertRaises(ValueError):
            saved.remove('Morning walk')
        (self.home/'link').unlink()
        saved.remove('Morning walk')()
        self.file.symlink_to(self.home/'elsewhere')
        with self.assertRaises(ValueError):
            saved.load('Morning walk')
        with self.assertRaises(ValueError):
            saved.prepare('Morning walk', 'team', self.refs)()
        self.folder.chmod(0o755)
        with self.assertRaises(ValueError):
            saved.names()
        self.state.rename(self.home/'backup')
        self.state.symlink_to(self.home/'backup')
        with self.assertRaises(ValueError):
            saved.names()

    def broker(self):
        desktop = Mock()
        desktop.mcp.config.enabled = False
        desktop.notifications.private.return_value = False
        b = AssistantBroker(desktop, runtime_dir=self.home, out_dir=self.home, home_dir=self.home,
                            pref_path=self.home/'settings', threads_path=self.home/'threads', personal=True)
        self.addCleanup(lambda: b.shutdown() if not b._stopped else None)
        self.submit = self.enterContext(patch.object(b._pool, 'submit'))
        return b

    def start(self, b, kind='compare', count=2):
        self.question = 'Which trail?\n\nPick one: 🥾 or 🚲.'
        choices = b.console_request([kind, 'choices'])
        self.options = choices['options'][:count]
        args = [self.question, *map(str, range(count))]
        token = b.console_request([kind, 'review', choices['revision'], *args])['token']
        return b.console_request([kind, 'send', token, *args])['refs']

    def restore(self, b, kind, refs):
        return b.console_request(['comparisons', 'restore', kind, *(v for pair in refs for v in pair)])

    def test_reopen_after_broker_restart_without_resending(self):
        b = self.broker()
        refs = self.start(b, 'team', 3)
        saved.prepare('Morning walk', 'team', refs)()
        self.assertEqual(json.loads(self.file.read_bytes()), dict(kind='team', refs=refs))
        self.assertEqual(self.submit.call_count, 3)
        b.shutdown()
        after = self.broker()
        restored = self.restore(after, **saved.load('Morning walk'))
        self.assertEqual(restored['question'], self.question)
        self.assertEqual(restored['roles'], list(ROLES))
        self.assertEqual(restored['refs'], refs)
        self.assertEqual(restored['kind'], 'team')
        for expected, actual in zip(self.options, restored['options']):
            self.assertEqual(actual, {key: expected[key] for key in ('provider', 'name', 'model', 'label', 'effort')})
        self.submit.assert_not_called()
        saved.remove('Morning walk')()
        self.assertTrue(all(after._find_thread_locked(tid) for tid, _ in refs))

    def test_followup_and_provider_changes_keep_original_read_only_reply(self):
        b = self.broker()
        refs = self.start(b)
        original = self.restore(b, 'compare', refs)
        first = b._find_thread_locked(refs[0][0])
        self.assertTrue(saved.destination(b, first))
        status = b._provider_status_locked(first['provider'])
        with patch.dict(status, binaryPath='/other'):
            self.assertFalse(saved.destination(b, first))
        first['messages'][1]['text'] = 'Original answer'
        first['messages'].extend([dict(id='m-aaaabbbb', role='user', text='Private follow-up'),
                                  dict(id='m-ccccdddd', role='assistant', text='Different answer')])
        first.update(model='new', title='Private title', provider='other', running=False)
        self.assertEqual(self.restore(b, 'compare', refs), original)
        replies = b.console_request(['compare', 'results', *(v for pair in refs for v in pair)])['replies']
        self.assertEqual(replies[0]['text'], 'Original answer')
        self.assertEqual(self.submit.call_count, 2)

    def test_original_group_is_ordered_complete_and_bound_to_first_turn(self):
        b = self.broker()
        refs = self.start(b, count=3)
        other = self.start(b, count=3)
        for bad in (refs[:2], refs[:1], refs[::-1], [refs[0], *other[1:]], [*refs, refs[0]]):
            with self.assertRaises(ValueError):
                self.restore(b, 'compare', bad)
        with self.assertRaises(ValueError):
            self.restore(b, 'team', refs)
        thread = b._find_thread_locked(refs[0][0])
        user, reply = thread['messages']
        for field, value in ((thread, dict(mode='full_access')), (thread, dict(comparison=None)),
                             (user, dict(id='m-ccddaaaa')), (user, dict(text='Changed')),
                             (reply, dict(id='m-ccddbbbb')), (reply, dict(copied=True)),
                             (reply, dict(provider='other')), (reply, dict(effort='changed'))):
            with patch.dict(field, value), self.assertRaises(ValueError):
                self.restore(b, 'compare', refs)
        b.threads.remove(thread)
        with self.assertRaises(ValueError):
            self.restore(b, 'compare', refs)
        self.assertEqual(self.submit.call_count, 6)

    def test_lock_and_sharing_hide_group(self):
        b = self.broker()
        refs = self.start(b)
        b.desktop.notifications.private.return_value = True
        with self.assertRaisesRegex(ValueError, 'sharing'):
            self.restore(b, 'compare', refs)
        b.lock_path.touch()
        with self.assertRaisesRegex(RuntimeError, 'locked'):
            self.restore(b, 'compare', refs)

    def test_tui_save_cancel_resume_and_forget(self):
        from console_cli import candidates, execute
        from console_tui import Console

        b = self.broker()
        self.enterContext(patch.dict(os.environ, NO_COLOR='1'))
        self.enterContext(patch('console_tui.rpc', side_effect=lambda argv: b.console_request(argv[1:])))
        self.enterContext(patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=True)))
        screen = Mock()
        screen.getmaxyx.return_value = (20, 92)
        view = Console(screen)
        view.set_line('/compare Where should I hike?')
        view.submit()
        for key in (' ', curses.KEY_DOWN, ' ', '\n', 'y', 's', *'Morning walk', '\n'):
            view.key(key)
        self.assertEqual(view.compare.phase, 'save')
        for dimensions in ((12, 24), (20, 92)):
            screen.getmaxyx.return_value = dimensions
            view.draw()
        screen.get_wch.side_effect = iter('[200~y\n\x1b[201~')
        view.read_paste()
        self.assertFalse(self.file.exists())
        view.key('\x1b')
        view.key('\n')
        self.assertFalse(self.file.exists())
        view.key('y')
        refs = view.compare.refs
        self.assertEqual(saved.load('Morning walk')['refs'], refs)
        view.key('\x1b')
        self.assertIsNone(view.compare)
        self.assertEqual(execute(['comparisons'])['comparisons'], ['Morning walk'])
        self.assertEqual(candidates(['comparisons', 'open'], interactive=True), ['Morning walk'])
        for command in ('remove', 'open'):
            with self.assertRaises(ValueError):
                execute(['comparisons', command, 'Morning walk'])
        view.set_line('/comparisons open "Morning walk"')
        view.submit()
        self.assertEqual(view.compare.refs, refs)
        self.assertEqual(view.compare.phase, 'results')
        view.draw()
        self.assertEqual(view.compare.bookmark, 'Morning walk')
        view.key('\x1b')
        for confirm in ('\x1b', 'y'):
            view.set_line('/comparisons remove "Morning walk"')
            view.submit()
            self.assertTrue(self.file.exists())
            view.key(confirm)
        self.assertFalse(self.file.exists())
        self.assertEqual(self.submit.call_count, 2)
        self.assertFalse(view.history)

    def test_closed_conversation_prevents_saving_a_stale_team(self):
        from console_compare import Compare

        b = self.broker()
        panel = Compare('A trail for children?', lambda argv: b.console_request(argv[1:]), kind='team')
        for key in (' ', curses.KEY_DOWN, ' ', '\n', 'y', 's', *'Morning walk', '\n'):
            panel.key(key)
        self.assertEqual(panel.phase, 'save')
        b.threads.remove(b._find_thread_locked(panel.refs[0][0]))
        panel.key('y')
        self.assertFalse(self.file.exists())
        self.assertFalse(panel.bookmark)
        self.assertTrue(panel.note)
        self.assertEqual(self.submit.call_count, 2)
