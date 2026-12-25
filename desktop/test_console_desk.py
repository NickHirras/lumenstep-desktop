# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the real console panel with disposable local libraries and a fake desktop."""
import curses
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

import testenv
testenv.isolate()

import console_desk as desk
import console_desk_store as store
import console_tabs as tabs
from console_tui import Console
import console_workflows as workflows


class DeskTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(home)
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_STATE_HOME=home,
                                     NO_COLOR='1', LUMEN_REDUCED_MOTION='1', LUMEN_MCP_SESSION_TOKEN=''))
        self.state = dict(lines=['Desk'], personal=True, dnd=False, sharing=False)
        self.enterContext(patch('console_tui.execute', return_value=self.state))
        self.enterContext(patch('console_home.cache_summary'))
        self.rpc = self.enterContext(patch('console_cli.rpc', side_effect=self.fetch))
        self.chat = self.enterContext(patch('console_chat.rpc', side_effect=self.fetch))
        self.screen = Mock()
        self.screen.getmaxyx.return_value = 26, 96
        self.screen.getyx.return_value = 5, 4
        self.view = Console(self.screen)
        self.ws = tabs.Workspace(self.view)
        self.addCleanup(self.ws.stop)
        self.path = self.root/'lumenstep/console-desks/Studio.json'
        self.scenes = ['Studio']
        self.tid = 't-1234abcd'
        self.revision = 'r1'
        self.effects = []
        self.partial = False

    def fetch(self, argv):
        match argv:
            case ['scene']:
                return dict(scenes=self.scenes)
            case ['_chat', 'library', 'chats', '']:
                return dict(threads=[dict(id=self.tid, revision='r1', title='Secret topic')])
            case ['_chat', thread] if thread == self.tid:
                return dict(id=thread, running=False, messages=[dict(text='Private reply')])
            case ['_plan_scene', 'Studio', mask, '--dry-run']:
                return dict(lines=['Tile Editor and Terminal'], changes=['Tile'], revision=self.revision)
            case ['_plan', 'preview', kind, value]:
                return dict(lines=[kind + ' → ' + value], revision=self.revision, reversible=True)
            case ['_plan_scene', 'Studio', mask, '--revision', revision]:
                self.assertEqual(revision, self.revision)
                self.effects.append(('scene', mask))
                return dict(lines=['Window closed' if self.partial else 'Tiled'], skipped=self.partial, undo='undo1')
            case ['_plan', 'apply', revision, kind, value]:
                self.assertEqual(revision, self.revision)
                self.effects.append((kind, value))
                return dict(lines=['Updated'], undo='undo2')
        self.fail(argv)

    def open(self, *args):
        desk.open_desk(self.view, list(args))
        return self.view.panel

    def press(self, *keys):
        for key in keys:
            self.view.key(key)

    def draw(self, h=26, w=96):
        self.screen.getmaxyx.return_value = h, w
        self.screen.reset_mock()
        self.view.draw()
        return '\n'.join(c.args[2] for c in self.screen.addstr.call_args_list)

    def full(self):
        self.view.sessions.handle(['session', 'Work'])
        self.view.sessions.handle(['pin', 'theme', 'dark'])
        self.view.sessions.remember_local('/files private')
        self.view.sessions.remember_thread(self.tid)
        self.view.project_root = self.root/'Demo'
        (self.view.project_root/'.git').mkdir(parents=True)
        tabs.saved('save', 'Studio', [['prompt', 'prompt']])
        workflows.save('Morning', [['theme', 'dark']])
        panel = self.open('save', 'Studio')
        self.press(curses.KEY_END, ' ', curses.KEY_UP, ' ', '\n')
        self.assertEqual(panel.phase, 'review', panel.note)
        self.assertFalse(self.path.exists())
        self.press('y')
        self.assertTrue(self.path.exists(), panel.note)
        self.assertFalse(self.effects)
        self.press('\x1b')
        self.view.sessions.handle(['session', 'off'])
        self.view.project_root = None

    def finish(self, panel):
        end = time.monotonic()+3
        while panel.running and time.monotonic() < end:
            panel.refresh()
            time.sleep(.001)
        self.assertFalse(panel.running)

    def test_round_trip_and_review(self):
        self.full()
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.path.parent.stat().st_mode & 0o777, 0o700)
        data = self.path.read_text()
        for text in ('theme', 'dark', 'private', 'Secret topic', 'Tile Editor', 'messages', 'history'):
            self.assertNotIn(text, data)
        self.assertEqual(store.names(), ['Studio'])
        panel = self.open('list')
        self.press('\n')
        self.assertEqual(panel.selected, {'session', 'chat', 'tabs', 'project', 'scene'})
        self.assertIn('Restore session and pins', self.draw())
        self.press('y', '\n', '\n')
        self.assertIn('Tile Editor', self.draw())
        self.assertFalse(self.effects or self.view.chat or self.view.sessions.name)
        self.assertEqual(len(self.ws.tabs), 1)
        self.press('\x1b', '\n', 'y')
        self.state['lines'] = ['Restored']
        self.finish(panel)
        self.assertEqual(self.view.context, 'Restored')
        self.assertEqual(self.effects, [('scene', '')])
        self.assertEqual(len(self.ws.tabs[1].panes), 2)
        self.assertIs(self.ws.tab.current, self.view)
        self.assertEqual(self.view.project_root, self.root/'Demo')
        self.assertEqual(self.view.sessions.name, 'Work')
        self.assertEqual(self.view.sessions.pins, ['/theme dark'])
        self.assertEqual(self.view.chat.id, self.tid)
        self.chat.assert_called_once_with(['_chat', self.tid])
        self.assertFalse(self.view.line)
        self.assertEqual(self.view.plan_undo[0].token, 'undo1')
        self.assertEqual([row.title for row in self.view.activity], ['Apply scene', 'Restore desk'])
        self.assertNotIn('Studio', str(self.view.activity))

    def test_changed_targets_block_everything(self):
        self.full()
        panel = self.open('Studio')
        self.press(curses.KEY_END, ' ', curses.KEY_UP, ' ', '\n')
        self.revision = 'r2'
        self.press('y')
        self.assertIn('changed', panel.note)
        self.press('\n')
        workflows.save_edits('Morning', [['theme', 'light']], workflows.snapshot('Morning')[1])
        self.press('y')
        self.assertIn('changed', panel.note)
        self.press('\n')
        (self.root/'Demo').rename(self.root/'Elsewhere')
        (self.root/'Demo/.git').mkdir(parents=True)
        self.press('y')
        self.assertIn('Project changed', panel.note)
        self.assertFalse(self.view.sessions.name or self.effects or self.view.project_root)
        self.assertEqual(len(self.ws.tabs), 1)
        self.chat.assert_not_called()

    def test_partial_scene_stops_workflow_timer_and_chat(self):
        self.full()
        self.partial = True
        panel = self.open('Studio')
        self.press(curses.KEY_END, ' ', curses.KEY_UP, ' ', '\n', 'y')
        self.assertTrue(tabs.busy(self.view))
        self.ws.close()
        self.assertIn('Finish', self.ws.notice)
        self.finish(panel)
        self.assertEqual(self.effects, [('scene', 'quiet,theme')])
        self.assertIn('Partial · /scene apply Studio', panel.lines)
        self.assertIn('Skipped · /theme dark', panel.lines)
        self.assertIn('Skipped · /quiet 2h', panel.lines)
        self.assertIn('Skipped · Resume Assistant chat', panel.lines)
        self.assertEqual(self.view.sessions.name, 'Work')
        self.assertEqual(len(self.view.plan_undo), 1)
        self.chat.assert_not_called()

    def test_workflow_and_timer_require_opt_in_and_cancel_stops_dispatch(self):
        self.full()
        panel = self.open('Studio')
        self.press(curses.KEY_END, ' ', curses.KEY_UP, ' ', '\n')
        self.assertIn('/theme dark', '\n'.join(panel.lines))
        self.press('y', '\x1b')
        self.finish(panel)
        self.assertFalse(self.effects or self.view.chat)
        self.assertIn('Skipped · /quiet 2h', panel.lines)
        self.press('\x1b')
        panel = self.open('Studio')
        self.press(curses.KEY_END, ' ', curses.KEY_UP, ' ', '\n', 'y')
        self.finish(panel)
        self.assertEqual(self.effects, [('scene', 'quiet,theme'), ('theme', 'dark'), ('quiet', '2h')])

    def test_missing_scene_never_becomes_a_workflow(self):
        self.full()
        self.scenes = []
        workflows.save('Studio', [['theme', 'light']])
        panel = self.open('Studio')
        self.press('\n', 'y')
        self.assertEqual(panel.phase, 'choose')
        self.assertFalse(self.effects or self.view.sessions.name)
        self.press(curses.KEY_DOWN, curses.KEY_DOWN, ' ', '\n', 'y')
        self.assertIsNotNone(self.view.chat)
        self.assertEqual(self.view.sessions.name, 'Work')
        self.assertFalse(self.effects)

    def test_session_forgotten_or_replaced_is_never_created_or_opened(self):
        self.full()
        self.view.sessions.handle(['session', 'forget', 'Work'])['apply']()
        panel = self.open('Studio')
        self.press('\n')
        self.assertIn('missing', panel.note)
        self.assertEqual(self.view.sessions.names(), [])
        self.view.sessions.handle(['session', 'Work'])
        self.view.sessions.handle(['session', 'off'])
        self.press('\n')
        self.assertIn('replaced', panel.note)
        self.assertFalse(self.effects or self.view.sessions.name)

    def test_layout_replacement_and_no_room_leave_existing_work_alone(self):
        self.full()
        panel = self.open('Studio')
        self.press('\n')
        self.assertEqual(panel.phase, 'review')
        tabs.saved('remove', 'Studio', tabs.saved('identity', 'Studio'))
        tabs.saved('save', 'Studio', [['prompt', 'prompt']])
        self.press('y')
        self.assertIn('changed', panel.note)
        self.ws.insert([['prompt']] * (tabs.MAX_TABS - 1), background=True)
        self.ws.tabs[1].current.set_line('unsent draft')
        self.press('\n')
        self.assertIn('Close a tab', panel.note)
        self.assertEqual(self.ws.tabs[1].current.line, 'unsent draft')
        self.assertFalse(self.effects or self.view.sessions.name)

    def test_failed_local_step_reports_all_later_skips(self):
        self.full()
        panel = self.open('Studio')
        with patch.object(self.ws, 'insert', side_effect=ValueError('Tab failed')):
            self.press('\n', 'y')
        self.assertIn('Failed · Restore console tabs · Tab failed', panel.lines)
        self.assertIn('Skipped · Select project', panel.lines)
        self.assertIn('Skipped · Restore session and pins', panel.lines)
        self.assertIn('Skipped · /scene apply Studio', panel.lines)
        self.assertIn('Skipped · Resume Assistant chat', panel.lines)
        self.assertFalse(self.effects or self.view.sessions.name or self.view.project_root)

    def test_unsupported_workflow_cannot_bypass_plan_review(self):
        self.full()
        workflows.save_edits('Morning', [['settings', 'open', 'privacy']], workflows.snapshot('Morning')[1])
        panel = self.open('Studio')
        self.press(curses.KEY_END, curses.KEY_UP, ' ', '\n')
        self.assertIn('Unsupported', panel.note)
        self.assertEqual(panel.phase, 'choose')
        self.assertFalse(self.effects or self.view.sessions.name)

    def test_uncertain_acknowledgement_has_no_retry(self):
        self.full()
        panel = self.open('Studio')
        fetch = self.fetch

        def disconnect(argv):
            if '--revision' in argv:
                self.effects.append('attempt')
                raise RuntimeError('Connection lost. Check the desktop before retrying.')
            return fetch(argv)

        self.rpc.side_effect = disconnect
        self.press(curses.KEY_END, ' ', '\n', 'y')
        self.finish(panel)
        self.assertIn('Unknown · /scene apply Studio', panel.lines)
        self.assertIn('Skipped · /quiet 2h', panel.lines)
        self.assertFalse(self.view.chat)
        self.press('y')
        self.assertEqual(self.effects, ['attempt'])

    def test_storage_boundary_and_guarded_remove(self):
        for name in ('list', 'save', 'remove', '../bad', 'a\n', '', 'x'*49):
            with self.assertRaises(ValueError):
                self.open('save', name)
        self.assertFalse(self.path.parent.exists())
        for parts in ({'run': 'bad'}, {'quiet': 'on'}, {'chat': 'new'}, {'tabs': '../secret'},
                      {'project': '/tmp/.ssh'}, {'session': 'off'}, {'workflow': 'x\nopen'}):
            with self.assertRaises(ValueError):
                store.save('Studio', dict(version=1, parts=parts))
        self.full()
        with self.assertRaises(ValueError):
            self.open('save', 'Studio')
        panel = self.open('remove', 'Studio')
        self.press('\n')
        self.assertTrue(self.path.exists())
        self.path.write_text(json.dumps({'version': 99}))
        self.press('y')
        self.assertIn('changed', panel.note)
        with self.assertRaises(ValueError):
            store.load('Studio')
        self.assertTrue(self.path.exists())
        self.open('remove', 'Studio')
        self.press('y')
        self.assertFalse(self.path.exists())
        self.assertEqual(self.view.sessions.names(), ['Work'])
        self.assertEqual(tabs.names(), ['Studio'])
        self.assertEqual(workflows.names(), ['Morning'])
        self.path.symlink_to(self.root/'lumenstep/console-tabs/Studio.json')
        with self.assertRaises(ValueError):
            store.load('Studio')
        self.assertEqual(store.names(), [])

    def test_privacy_compact_pointer_and_paste(self):
        self.state['sharing'] = True
        with self.assertRaises(ValueError):
            self.open('save', 'Studio')
        self.state['sharing'] = False
        self.view.project_root = self.root/'.ssh'
        panel = self.open('save', 'Studio')
        self.assertNotIn('project', panel.values)
        self.assertIn('Space', self.draw(12, 24))
        self.draw()
        y = next(y for y, i in panel.cells.items() if panel.keys[i] == 'quiet')
        with patch('curses.getmouse', return_value=(0, 5, y, 0, curses.BUTTON1_CLICKED)):
            self.press(curses.KEY_MOUSE)
        self.press(' ', '\t', '\n')
        self.draw(12, 24)
        self.press(curses.KEY_NPAGE)
        self.assertIn('30m', self.draw(12, 24))
        self.screen.get_wch.side_effect = iter('[200~y\n\x1b[201~')
        self.assertTrue(self.view.read_paste())
        self.assertFalse(self.path.exists())
        self.state['sharing'] = True
        self.press('y')
        self.assertFalse(self.path.exists() or self.effects)
