# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the Git panel against disposable local repositories only."""
import curses
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_git import Git
from console_git_repo import Repo
from console_lists import Browser
from console_rich import width


@unittest.skipUnless(Path('/usr/bin/git').is_file(), 'Optional Git client unavailable')
class GitTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), PATH='/usr/bin:/bin',
                                     LC_ALL='C.UTF-8', GIT_CONFIG_NOSYSTEM='1',
                                     GIT_CONFIG_GLOBAL='/dev/null', clear=True))
        self.root = self.home/'Studio archive'
        self.root.mkdir()
        self.git('init', '-b', 'main')
        self.git('config', 'user.name', 'Test')
        self.git('config', 'user.email', 'test@example.test')
        self.file = self.root/'-a *[1].py'
        self.file.write_text('old\n'+'same\n'*20+'end\n')
        self.git('add', '.')
        self.git('commit', '-m', 'First')
        self.file.write_text('new\n'+'same\n'*20+'last\n')
        self.view = Mock(project_root=self.root)

    def git(self, *args):
        return subprocess.check_output(['/usr/bin/git', *args], cwd=self.root, text=True, stderr=subprocess.PIPE)

    def panel(self, *args):
        self.p = Git(self.view, list(args))
        self.addCleanup(self.p.close)
        return self.p

    def key(self, *keys):
        for key in keys:
            result = self.p.key(self.view, key)
        return result

    def draw(self, h=25, w=100):
        rows = []

        def put(y, x, text, style):
            self.assertTrue(0 <= y < h and x >= 0 and x+width(text) < w, (y, x, text))
            self.assertTrue(text.isprintable(), repr(text))
            rows.append(text)

        self.p.draw(self.view, put, h, w)
        return '\n'.join(rows)

    def confirm(self):
        self.assertEqual(self.p.mode, 'review', self.p.note)
        self.draw()
        self.key(curses.KEY_END)
        self.assertIn('y ', self.draw())
        return self.key('y')

    def test_history_selection_and_literal_paths(self):
        self.git('branch', 'topic')
        p = self.panel()
        self.assertIn(self.file.name, self.draw())
        self.key('b')
        self.assertIn('topic', self.draw())
        picker = Browser(p.collection())
        picker.filter('topic')
        p.index = picker.positions[picker.selected]
        self.key('\n')
        self.assertIn('First', self.draw())
        self.key('\n')
        self.assertIn('+old', self.draw())
        self.key('\x1b', '\x1b')
        self.assertEqual(p.page.items[p.index].id[0], 'topic')
        self.key('\x1b')
        self.assertEqual(self.key('\x1b'), 'back')
        self.assertRaises(ValueError, self.panel, 'push')
        self.assertRaises(ValueError, self.panel, 'diff', '../escape')
        self.panel('diff', self.file.name)
        self.assertIn('│', self.draw())
        self.assertNotIn('│', self.draw(12, 24))
        self.assertIn('-old', self.draw())
        self.assertIn('+new', self.draw())

    def test_hunk_review_then_reverse(self):
        p = self.panel()
        self.key('\n')
        self.assertIn('Hunk 1/2', self.draw())
        self.key('n')
        self.assertIn('Hunk 2/2', self.draw())
        self.key('h')
        self.assertNotIn('+new', self.draw(12, 24))
        self.key('y', '\n')
        p.paste('y')
        self.assertFalse(self.git('diff', '--cached'))
        self.key('\x1b', 'h')
        self.confirm()
        staged = self.git('diff', '--cached')
        self.assertIn('+last', staged)
        self.assertNotIn('+new', staged)
        self.assertIn('+new', self.git('diff'))
        self.key(curses.KEY_END, '\n', 'h')
        self.confirm()
        self.assertFalse(self.git('diff', '--cached'))
        self.assertIn('last', self.file.read_text())

    def test_click_stage_new_and_delete(self):
        other = self.root/'new'
        other.mkdir()
        (other/':(glob)*').write_text('new file\n')
        (other/'sibling').write_text('only for later\n')
        p = self.panel()
        self.draw()
        with patch('curses.getmouse', return_value=(0, 3, 4, 0, curses.BUTTON3_CLICKED)):
            self.assertEqual(self.key(curses.KEY_MOUSE), 'actions')
        with patch('curses.getmouse', return_value=(0, 3, 4, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.key(curses.KEY_MOUSE)
        self.key('s')
        self.confirm()
        self.assertEqual(self.git('diff', '--cached', '--name-only'), 'new/:(glob)*\n')
        self.assertEqual(p.index, -1)
        self.key('\n')
        self.assertEqual(p.mode, 'status')
        self.file.unlink()
        self.panel('diff', self.file.name)
        self.key('s')
        self.confirm()
        self.assertIn(self.file.name, self.git('diff', '--cached', '--name-only'))

    def test_changed_patch_branch_and_checkout(self):
        p = self.panel('diff', self.file.name)
        self.key('s')
        self.file.write_text('different\n')
        self.confirm()
        self.assertIn('changed', p.note)
        self.assertFalse(self.git('diff', '--cached'))
        self.panel('diff', self.file.name)
        self.key('s')
        self.git('switch', '-c', 'other')
        self.confirm()
        self.assertIn('changed', self.p.note)
        self.panel('diff', self.file.name)
        self.key('s')
        self.root.rename(self.home/'old')
        self.root.mkdir()
        self.git('init', '-b', 'main')
        self.confirm()
        self.assertIn('changed', self.p.note)
        self.assertFalse(self.git('diff', '--cached'))

    def test_commit_and_draft_are_separate(self):
        self.git('add', '.')
        self.file.write_text('not staged\n')
        p = self.panel('commit')
        self.key('a')
        self.assertIn('Nothing sent', self.draw())
        action, prompt = self.confirm()
        self.assertEqual(action, 'chat')
        self.assertIn('> +new', prompt)
        self.assertNotIn('not staged', prompt)
        self.assertEqual(self.git('log', '--format=%s'), 'First\n')
        self.key('\x1b', 'm')
        p.paste('Fix typo')
        self.key(curses.KEY_LEFT, curses.KEY_BACKSPACE, 'p', '\n')
        self.assertIn('Test <test@example.test>', self.draw())
        self.key('\x1b')
        self.assertEqual(p.page.field, 'Fix typo')
        self.key('\n')
        self.confirm()
        self.assertIn('Committed', p.note)
        self.assertEqual(self.git('log', '-1', '--format=%s'), 'Fix typo\n')
        self.assertIn('not staged', self.git('diff'))

    def test_changed_index_and_sensitive_draft(self):
        self.git('add', '.')
        p = self.panel('commit')
        self.key('a')
        (self.root/'.env').write_text('secret\n')
        self.git('add', '.')
        self.assertIsNone(self.confirm())
        self.assertIn('changed', p.note)
        self.key('\x1b', 'm', 'X', '\n')
        self.confirm()
        self.assertIn('changed', p.note)
        self.assertEqual(self.git('log', '--format=%s'), 'First\n')
        self.panel('commit')
        self.key('a')
        self.assertIn('visible text', self.p.note)

    def test_no_helpers_global_settings_or_agent_changes(self):
        hook = self.root/'hook'
        hook.write_text('#!/bin/sh\ntouch "'+str(self.home/'ran')+'"\n')
        hook.chmod(0o755)
        (self.home/'.gitconfig').write_text('[filter "demo"]\n clean = ./hook\n')
        (self.root/'.gitattributes').write_text('*.py filter=demo diff=demo\n')
        for name in ('core.fsmonitor', 'diff.external', 'diff.demo.textconv', 'gpg.program'):
            self.git('config', name, './hook')
        self.git('config', 'core.hooksPath', '.')
        self.git('config', 'commit.gpgSign', 'true')
        self.git('config', 'log.showSignature', 'true')
        for name in ('post-checkout', 'pre-commit', 'reference-transaction', 'post-index-change'):
            (self.root/name).symlink_to(hook)
        p = self.panel('diff', self.file.name)
        self.key('s')
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='test'):
            self.confirm()
            self.assertIn('agent sessions', p.note)
        self.confirm()
        self.assertIn('Index updated', p.note)
        self.key('c', 'm', 'X', '\n')
        self.confirm()
        self.assertIn('Committed', p.note)
        self.panel('log')
        self.key('\n')
        self.assertFalse((self.home/'ran').exists())
        self.git('config', 'filter.demo.clean', './hook')
        self.assertRaisesRegex(ValueError, 'filters', self.panel)
        self.assertFalse((self.home/'ran').exists())

    def test_assistant_opens_worktree_panel_in_chosen_checkout(self):
        import console_tui as tui

        def verify():
            self.assertEqual(view.panel.mode, 'worktrees')
            self.assertEqual(view.panel.repo.root, self.root.resolve())
            self.assertIn(str(self.root.resolve()), [item.id.path for item in view.panel.page.items])

        view = Mock(workspace=None)
        view.loop.side_effect = verify
        with patch.object(tui.curses, 'wrapper', side_effect=lambda start: start(None)), \
                patch.object(tui.curses, 'set_escdelay'), patch.object(tui.curses, 'mousemask'), \
                patch.object(tui, 'paste'), patch.object(tui, 'Console', return_value=view):
            tui.run(worktrees=self.root)
        view.loop.assert_called_once()
        view.stop.assert_called_once()

    def test_worktree_add_lock_and_collision(self):
        p = self.panel('worktrees')
        self.key('a')
        p.paste('../bad')
        self.key('\n')
        self.assertEqual(p.mode, 'new')
        self.key('\x15')
        p.paste('followup')
        self.key('\n')
        path = self.home/'Studio archive-followup'
        self.assertIn(str(path), self.draw())
        path.mkdir()
        self.confirm()
        self.assertIn('already exists', p.note)
        path.rmdir()
        self.key('\x1b', '\n')
        self.confirm()
        self.assertEqual(Repo(path).revision()[0], 'followup')
        self.assertIn('old', (path/self.file.name).read_text())
        self.key(curses.KEY_END, '\n', 'k')
        self.confirm()
        self.assertIn('locked', self.git('worktree', 'list', '--porcelain'))
        self.key(curses.KEY_END, '\n', 'k')
        self.confirm()
        self.assertNotIn('locked', self.git('worktree', 'list', '--porcelain'))

    def test_root_change_and_nonstandard_checkouts(self):
        p = self.panel('diff', self.file.name)
        self.key('s')
        self.view.project_root = self.home
        self.confirm()
        self.assertIn('Project changed', p.note)
        self.assertFalse(self.git('diff', '--cached'))
        other = self.home/'shadow'
        other.mkdir()
        (other/'.git').write_text(f'gitdir: {self.root}/.git\n')
        self.assertRaises(ValueError, Repo, other)
        (other/'.git').unlink()
        (other/'.git').symlink_to(self.root/'.git')
        self.assertRaises(ValueError, Repo, other)
        self.git('config', 'core.worktree', str(other))
        self.assertRaises(ValueError, Repo, self.root)

    def test_directory_replacement_links_and_binary(self):
        self.file.unlink()
        self.file.mkdir()
        (self.file/'child').write_text('new file\n')
        self.git('add', '-A')
        self.assertRaises(ValueError, self.panel, 'diff', self.file.name)
        (self.root/'link').symlink_to(self.home)
        (self.root/'binary').write_bytes(b'abc\0xyz')
        self.assertRaisesRegex(ValueError, 'links', self.panel, 'diff', 'link')
        self.assertRaisesRegex(ValueError, 'binary', self.panel, 'diff', 'binary')

    def test_compact_cwd_unborn_and_visible_controls(self):
        self.root = self.home/'scratch'
        self.root.mkdir()
        self.git('init', '-b', 'main')
        (self.home/'.gitconfig').write_text('[user]\n name = Test\n email = test@example.test\n')
        (self.root/'筆記').write_text('a\x1b[2J\tb\n')
        self.view.project_root = None
        with patch('console_git.Path.cwd', return_value=self.root):
            p = self.panel()
            self.assertIn('筆記', self.draw(12, 24))
            self.key('\n')
            self.draw(12, 24)
            self.assertIn(r'\x1b[2J\t', self.draw())
            self.key('s')
            self.draw(12, 24)
            self.confirm()
            self.key('c', 'm')
            p.paste('筆記'*40)
            self.draw(12, 24)
            self.key('\n')
            self.confirm()
            self.assertIn('Committed', p.note)
            self.assertEqual(self.git('log', '--format=%an'), 'Test\n')

    def test_lock_review_tracks_exact_worktree(self):
        linked = self.home/'linked'
        self.git('worktree', 'add', '-b', 'topic', str(linked))
        p = self.panel('worktrees')
        self.key(curses.KEY_END, '\n', 'k')
        self.git('worktree', 'lock', '--reason', 'Keep this', str(linked))
        self.confirm()
        self.assertIn('changed', p.note)
        self.assertIn('locked Keep this', self.git('worktree', 'list', '--porcelain'))
