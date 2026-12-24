# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise plan composition, explicit review, stale targets and partial recovery."""
import curses
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_tui as tui
import console_plans as plans
import console_requests


class Planning(unittest.TestCase):
    def setUp(self):
        self.home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=self.home, XDG_RUNTIME_DIR=self.home,
                                     WAYLAND_DISPLAY='fixture', XDG_CONFIG_HOME=self.home, NO_COLOR='1'))
        self.enterContext(patch('console_tui.execute', return_value=dict(lines=['Desk'], personal=True, dnd=False, sharing=False)))
        self.enterContext(patch('console_tui.rpc', side_effect=self.rpc))
        self.screen = Mock()
        self.screen.getmaxyx.return_value = (22, 76)
        self.view = tui.Console(self.screen)
        self.changes = []
        self.version = {}
        self.fail_target = None

    def rpc(self, args):
        if args == ['scene']:
            return dict(scenes=['Writing'])
        if args[0] == '_plan_scene':
            if args[-1] == '--dry-run':
                return dict(revision='layout', changes=['tile'], lines=['Writing'])
            self.changes.append(args)
            return dict(lines=['Applied'], undo='scene-123')
        if args[:2] == ['_plan','preview']:
            return dict(lines=[' · '.join(args[2:])], reversible=True, revision=self.version.get(args[2], 'a'))
        if args[:2] == ['_plan','apply']:
            self.changes.append(args)
            if args[3] == self.fail_target:
                raise RuntimeError('Target unavailable')
            return dict(lines=['Applied'], undo='restore-' + args[3])
        if args[:2] == ['_plan','undo']:
            self.changes.append(args)
            if args[-1] == self.fail_target:
                raise ValueError('Already changed')
            return dict(lines=['Undone'])
        raise AssertionError(args)

    def submit(self, text):
        self.view.set_line(text)
        self.view.submit()
        self.view.draw()
        return self.view.planner

    def finish(self, planner):
        deadline = time.monotonic() + 3
        while planner.running:
            self.assertLess(time.monotonic(), deadline)
            if planner.future:
                planner.future.exception(timeout=2)
            planner.tick(self.view)
            self.view.draw()

    def test_save_recipe_from_plan_requires_a_separate_run(self):
        v = self.view
        p = self.submit('Switch to dark mode and silence notifications for 30 minutes')
        v.key('s')
        v.set_line('Night')
        v.key('\n')
        self.assertEqual(p.phase, 'save')
        v.draw()
        self.assertEqual(tui.recipes.names(), [])
        v.key('y')
        self.assertEqual(tui.recipes.names(), ['Night'])
        self.assertEqual(p.phase, 'draft')
        v.key('\x1b')
        p = self.submit('/recipe run Night')
        v.key('\n')
        self.assertEqual(p.phase, 'review')
        self.assertEqual(self.changes, [])
        v.key('y')
        self.finish(p)
        self.assertEqual([step[3] for step in self.changes], ['theme', 'quiet'])

    def test_plain_request_routing_and_explicit_local_draft(self):
        view = self.view
        for text in ('/find type:pdf', 'find receipt', '/ask send this', 'quiet off', 'status', '/custom'):
            self.assertFalse(console_requests.route(view, text))
        self.assertTrue(console_requests.route(view, 'quiet until 4pm'))
        self.assertEqual(view.planner.plan.steps[0].argv[:2], ('quiet', 'until'))
        view.key('\n')
        self.assertEqual(view.planner.phase, 'review')
        self.assertFalse(self.changes)
        view.key('\x1b')
        view.key('\x1b')
        self.assertTrue(console_requests.route(view, 'Mute audio and write a song'))
        self.assertFalse(view.planner.plan.ready)
        self.assertIsNone(view.pending)
        view.key('\x1b')
        request = 'What can you tell me about "Blue" and /dev upgrade-local?'
        with patch('console_tui.execute', return_value=dict(lines=['Desk'], sharing=False,
                                                           personal=True, dnd=False)) as execute:
            for key in ('\x1b', 'y'):
                view.set_line(request)
                self.assertTrue(console_requests.route(view, request))
                view.draw()
                self.assertIsNotNone(view.panel)
                self.assertNotIn('Blue', str(view.rows))
                self.assertFalse(view.history)
                self.assertFalse(view.line)
                view.key(key)
                self.assertIsNone(view.panel)
                self.assertEqual(view.line, '/ask ' + request if key == 'y' else '')
            self.assertTrue(all(c.args[0] == ['status'] for c in execute.call_args_list))
        self.assertEqual(tui.parse(view.line), ['ask', request])
        self.assertFalse(self.changes)

    def test_unsupported_request_private_and_redacted(self):
        view = self.view
        self.assertTrue(console_requests.route(view, 'What is token=secret42?'))
        self.assertIsNone(view.panel)
        self.assertNotIn('secret42', str(view.rows))
        self.assertTrue(console_requests.route(view, 'Describe this document'))
        with patch.object(view, 'private_desktop', return_value=False), self.assertRaisesRegex(ValueError, 'sharing'):
            view.key('y')
        self.assertFalse(view.line)

    def test_recipe_preserves_first_quoted_target_and_checks_removal(self):
        v = self.view
        self.submit('/recipe save Studio /open "System Settings"\n/theme {theme}')
        v.key('y')
        self.assertEqual(tui.recipes.handle(['run', 'Studio', 'theme=dark'])['commands'],
                         [['open', 'System Settings'], ['theme', 'dark']])
        self.submit('/recipe remove Studio')
        v.key('\x1b')
        self.assertEqual(tui.recipes.names(), ['Studio'])
        self.submit('/recipe remove Studio')
        v.key('y')
        self.assertFalse(tui.recipes.names())
        self.assertFalse(self.changes)

    def test_edit_reorder_review_paste_apply_undo(self):
        v = self.view
        p = self.submit('Set up my writing environment, mute audio and clean the entire house.')
        self.assertFalse(p.plan.ready)
        v.key('\n')
        self.assertEqual(p.index, 2)
        v.key('e')
        v.key('\x15')
        for ch in 'silence notifications for two hours':
            v.key(ch)
        v.key('\n')
        self.assertTrue(p.plan.ready)
        v.key('[')
        v.key(curses.KEY_DOWN)
        v.key('d')
        v.key(curses.KEY_UP)
        v.key('a')
        v.set_line('/theme dark')
        v.key('\n')
        self.assertEqual([s.argv[0] for s in p.plan.steps], ['scene', 'theme', 'quiet'])
        self.assertEqual(p.plan.mask, 'quiet,theme')
        v.key('y')
        v.key('\n')
        self.screen.get_wch.side_effect = iter('[200~y\r\x1b[201~')
        self.assertTrue(v.read_paste())
        v.key('\n')
        self.assertFalse(self.changes)
        v.key('y')
        v.key('y')
        self.finish(p)
        self.assertEqual(self.changes[0], ['_plan_scene', 'Writing', 'quiet,theme', '--revision', 'layout'])
        self.assertEqual([a[3] for a in self.changes[1:]], ['theme','quiet'])
        v.key('u')
        self.screen.addstr.reset_mock()
        v.draw()
        rendered = ' '.join(call.args[2] for call in self.screen.addstr.call_args_list)
        self.assertIn('Review undo', rendered)
        self.assertNotIn('Applied', rendered)
        self.assertNotIn('Done', rendered)
        v.key('\x1b')
        self.assertEqual(len(p.outcomes), 3)
        v.key('\x1b')
        self.assertFalse(v.history or v.rows)
        p = self.submit('/undo plan')
        v.key('y')
        self.fail_target = 'restore-theme'
        self.finish(p)
        self.assertEqual([a[2] for a in self.changes[3:]], ['restore-quiet','restore-theme','scene-123'])
        self.assertEqual(p.outcomes[1][0], 'Failed')
        self.assertFalse(v.plan_undo)

    def test_stale_last_target_prevents_first_effect(self):
        p = self.submit('Switch to dark mode and pause notifications for an hour.')
        self.view.key('\n')
        self.version['quiet'] = 'b'
        self.view.key('y')
        self.finish(p)
        self.assertEqual(p.phase, 'draft')
        self.assertIn('Step 2', p.note)
        self.assertFalse(self.changes)
        self.view.key('\x1b')
        self.assertIsNone(self.view.planner)

    def test_stop_or_failure_never_queues_next_step(self):
        for cancel in (False, True):
            self.changes.clear()
            self.fail_target = None if cancel else 'quiet'
            p = self.submit('Switch to dark mode, pause notifications for one hour, then mute sound.')
            self.view.key('\n')
            self.view.key('y')
            p.future.result(timeout=2)
            p.tick(self.view)
            if cancel:
                self.view.key('\x1b')
            self.finish(p)
            self.assertEqual(len(self.changes), 1 if cancel else 2)
            self.assertEqual(len(self.view.plan_undo), 1)
            self.view.key('\x1b')

    def test_reject_conflicts_unrecognized_and_nested_commands(self):
        for text in ('Switch to dark mode and switch to light mode', 'Restart my desktop',
                     'If it rains, switch to light mode'):
            self.assertFalse(plans.prepare(plans.parse(text), self.rpc).ready)
        for text, error in (('Set brightness to 40% and set brightness to 60%', 'one brightness'),
                            ('Turn on battery saver and switch to performance mode', 'one power mode'),
                            ('Keep awake and allow sleep', 'one awake')):
            plan = plans.prepare(plans.parse(text), self.rpc)
            self.assertFalse(plan.ready)
            self.assertIn(error, plan.steps[0].error)
        for text in ('/power keep-unlocked 1h', '/dev upgrade-local', '/_plan apply TOKEN theme dark', '/trigger jobs Home'):
            self.assertFalse(plans.prepare(plans.edit(text), self.rpc).ready)
        for text in ('/?', '/ "?"', '/', '/theme "dark'):
            with self.assertRaises(ValueError):
                plans.edit(text)
        self.assertFalse(self.changes)

    def test_independent_power_steps_and_scene_override(self):
        plan = plans.prepare(plans.parse('Set up my writing environment, keep awake for an hour, turn on battery '
                                         'saver and set brightness to 40 percent'), self.rpc)
        self.assertTrue(plan.ready, plan.report())
        self.assertEqual(plan.mask, 'awake')
        self.assertIn('Set separately · Keep Awake', plan.steps[0].lines)

    def test_import_only_a_complete_marked_proposal(self):
        def convert(text, **kw):
            state = dict(mode='safe', running=False, messages=[
                dict(role='assistant', text=text, chars=len(text))])
            return plans.suggestion(state | kw)
        block = '```lumen\n/theme dark\n/quiet 2h\n```'
        self.assertEqual(convert(block), [['theme','dark'], ['quiet','2h']])
        for text in ('/theme dark', 'hello\n' + block, block + '\n' + block, block[:-1],
                     block.replace('2h', '2h\x1b'), '```lumen\n/?\n```'):
            with self.assertRaises(ValueError):
                convert(text)
        for bad in (dict(running=True), dict(mode='full_access'),
                    dict(messages=[dict(role='assistant', text=block, chars=500)])):
            with self.assertRaises(ValueError):
                convert(block, **bad)
        self.assertFalse(self.changes)

    def test_same_proposal_from_local_model_and_assistant_needs_review(self):
        request = 'Keep awake for 30 minutes and set brightness to 75%.\nHush notifications until 4pm.'
        state = dict(mode='safe', name='Test', running=False, messages=[], id='test', problem='', revision='r')
        with patch('console_chat.rpc', return_value=state) as rpc:
            self.view.open_chat('new')
            self.view.set_line(request)
            self.view.key('\x19')
            chat = self.view.chat
            prompt = chat.review[1][-1]
            self.assertTrue(prompt.endswith(request))
            self.assertTrue(prompt.startswith(plans.instructions()))
            self.assertNotIn('```', plans.instructions())
            self.assertNotIn(request, plans.instructions())
            self.assertIn('/quiet until HH:MM', prompt)
            self.assertIn('/windows tile', prompt)
            self.assertIn('Never use tools', prompt)
            rendered = '\n'.join(line for _, line in chat._review_rows())
            self.assertIn(prompt, rendered)
            self.assertIsNone(self.view.planner)
            self.view.key('\x1b')
            self.assertEqual(self.view.line, request)
            self.assertIsNone(chat.review)
            self.assertTrue(all(c.args[0][1] in ('new', 'test') for c in rpc.call_args_list))
        reply = '```lumen\n/power awake 30m\n/power brightness 75\n/quiet until 16:00\n```'
        state = dict(mode='safe', name='Test', running=False, messages=[
            dict(role='assistant', text=reply, chars=len(reply))])
        self.view.chat.state = state
        expected = [['power', 'awake', '30m'], ['power', 'brightness', '75'], ['quiet', 'until', '16:00']]
        self.assertEqual(plans.decode_proposal(reply), expected)
        self.assertEqual(plans.suggestion(state), expected)
        self.view.set_line('')
        self.view.key('\x19')
        planner = self.view.planner
        self.assertTrue(planner.plan.ready)
        self.assertEqual(planner.phase, 'draft')
        self.assertTrue(planner.plan.steps[-1].argv[-1].endswith('T16:00'))
        self.view.key('y')
        self.assertEqual(planner.phase, 'draft')
        self.view.key('\n')
        self.assertEqual(planner.phase, 'review')
        self.assertFalse(self.changes)

    def test_decode_only_one_bounded_block_of_slash_commands(self):
        def block(rows):
            return '```lumen\n' + '\n'.join(rows) + '\n```'
        pair = block(['/windows tile "System Settings" right Editor left'])
        self.assertEqual(plans.decode_proposal(pair.replace('\n', '\r\n')),
                         [['windows', 'tile', 'System Settings', 'right', 'Editor', 'left']])
        self.assertEqual(len(plans.decode_proposal(block(['/theme dark'] * plans.MAX_STEPS))), plans.MAX_STEPS)
        for line in ('', 'rm notes', '/bin/sh -c cmd', '/theme light; /quiet on', '/open $(date)',
                     '/quiet 1h && /open Editor', '/theme dark | ls', '/open "Editor', '/open \x00',
                     '/open \u202eEditor', '/theme light\r/open Editor', '/ "theme" light', '/?', '//open Editor'):
            with self.subTest(line=line), self.assertRaises(ValueError):
                plans.decode_proposal(block(['/theme dark', line]))
        for bad in (None, 42, b'bytes', '', pair + pair, pair + '\x1c', block(['/notes ' + 'a'*4096]),
                    block(['/theme dark'] * (plans.MAX_STEPS + 1))):
            with self.assertRaises(ValueError):
                plans.decode_proposal(bad)
        self.assertFalse(self.changes)

    def test_model_cannot_bypass_local_limits_or_drop_unsupported_steps(self):
        for action in ('/power keep-unlocked 1h', '/power awake 4h', '/power brightness 0', '/quiet 25h',
                       '/quiet until 24:05', '/dev upgrade-local', '/windows close Editor'):
            steps = plans.decode_proposal('```lumen\n/theme light\n' + action + '\n```')
            plan = plans.prepare(steps, self.rpc)
            self.assertEqual(len(plan.steps), 2)
            self.assertTrue(plan.steps[-1].error)
            with self.assertRaises(ValueError):
                plans.apply_step(plan, 0, self.rpc)
        self.assertFalse(self.changes)

    def test_latest_reply_must_be_an_original_complete_assistant_message(self):
        text = '```lumen\n/theme dark\n```'
        original = dict(role='assistant', text=text, chars=len(text))
        for invalid in (dict(copied=True), dict(failed=True), dict(role='user'), dict(text=None), dict(chars=0)):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                plans.suggestion(dict(mode='safe', running=False, messages=[original, original | invalid]))
        self.assertFalse(self.changes)

    def test_compact_keyboard_mouse_and_approval_boundary(self):
        v = self.view
        self.screen.getmaxyx.return_value = (15, 40)
        p = self.submit('Quiet for 30 minutes and switch to dark mode')
        with patch('curses.getmouse', return_value=(0, 9, max(p.cells), 0, curses.BUTTON1_CLICKED)):
            v.key(curses.KEY_MOUSE)
        self.assertEqual(p.index, 1)
        v.key('e')
        v.key('z')
        v.key('\x1b')
        self.assertEqual(p.plan.steps[1].argv, ('theme', 'dark'))
        v.key('\n')
        self.screen.getmaxyx.return_value = (6, 20)
        v.draw()
        v.key('y')
        self.assertFalse(p.running or self.changes)
        self.screen.getmaxyx.return_value = (15, 40)
        v.draw()
        v.key('\x1b')
        self.assertEqual(p.phase, 'draft')
        v.key('\x1b')
        self.assertIsNone(v.planner)

    def test_assistant_import_keeps_unsupported_step_blocked(self):
        text = '```lumen\n/theme light\n/dev upgrade-local\n```'
        state = dict(name='Test', mode='safe', running=False, messages=[
            dict(role='assistant', text=text, chars=len(text))])
        self.view.chat = Mock(review=None, state=state, path_draft=None, attachment=None)
        self.view.key('\x19')
        self.view.key('\n')
        self.view.key('y')
        self.assertFalse(self.view.planner.plan.ready)
        self.assertFalse(self.changes)
        self.view.key('\x1b')
        self.assertIsNotNone(self.view.chat)

    def test_offline_cli_reports_unresolved_without_dispatch(self):
        result = subprocess.run([Path(__file__).with_name('lumen'), 'plan', 'Open Editor and reboot.', '--json'],
                                timeout=4, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        data = json.loads(result.stdout)
        self.assertFalse(data['ready'])
        self.assertTrue(data['preview'])
        self.assertEqual(len(data['steps']), 2)
        self.assertTrue(all(s['error'] for s in data['steps']))
