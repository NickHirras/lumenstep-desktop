# SPDX-License-Identifier: GPL-2.0-or-later
"""Manage disposable workflow files without starting a desktop or executing any steps."""
import fcntl
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import console_automation as automation
import console_workflows as workflows


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, XDG_CONFIG_HOME=str(self.root)))
        self.steps = [['quiet', '30m'], ['open', 'Activity Monitor']]

    def test_list_and_show_original_json(self):
        self.assertEqual(workflows.handle([])['workflows'], [])
        self.assertFalse(workflows.folder().exists())
        workflows.save('Création', self.steps)
        path = workflows.location('Afternoon break')
        path.write_text(json.dumps(self.steps, indent=2))
        self.assertEqual(workflows.handle(['list'])['workflows'], ['Afternoon break', 'Création'])
        result = workflows.handle(['show', 'Afternoon break'])
        self.assertEqual(result['steps'], self.steps)
        self.assertIn(" 2   /open 'Activity Monitor'", result['lines'])
        json.dumps(result)

    def test_rename_preserves_bytes_and_never_replaces(self):
        workflows.save('Morning', self.steps)
        workflows.save('Taken', [['quiet', 'off']])
        source = workflows.location('Morning')
        source.write_text(json.dumps(self.steps, indent=2))
        before = source.read_bytes()
        for target in ('Taken', 'Morning', '../Outside', 'hidden ', 'X'*49):
            with self.subTest(target=target), self.assertRaises(ValueError):
                workflows.handle(['rename', 'Morning', target])
            self.assertEqual(source.read_bytes(), before)
        self.assertEqual(workflows.load('Taken'), [['quiet', 'off']])
        result = workflows.handle(['rename', 'Morning', 'Work day'])
        self.assertEqual(result['name'], 'Work day')
        self.assertFalse(source.exists())
        moved = workflows.location('Work day')
        self.assertEqual(moved.read_bytes(), before)
        self.assertEqual(moved.stat().st_mode & 0o777, 0o600)

    def test_remove_freezes_name_contents_and_file_identity(self):
        workflows.save('First', self.steps)
        workflows.save('Second', self.steps)
        path = workflows.location('First')
        review = workflows.handle(['remove', 'First', '--dry-run'])
        self.assertEqual(review['steps'], self.steps)
        self.assertTrue(path.exists())
        revision = review['revision']
        with self.assertRaisesRegex(ValueError, 'changed'):
            workflows.handle(['remove', 'Second', '--revision', revision])
        original = path.read_bytes()
        path.write_text('[["open", "Mail"]]')
        with self.assertRaisesRegex(ValueError, 'changed'):
            workflows.handle(['remove', 'First', '--revision', revision])
        self.assertEqual(workflows.load('First'), [['open', 'Mail']])
        path.write_bytes(original)
        revision = workflows.handle(['remove', 'First', '--dry-run'])['revision']
        other = self.root/'other'
        other.write_bytes(original)
        other.replace(path)
        with self.assertRaisesRegex(ValueError, 'changed'):
            workflows.handle(['remove', 'First', '--revision', revision])
        self.assertEqual(path.read_bytes(), original)
        revision = workflows.handle(['remove', 'First', '--dry-run'])['revision']
        result = workflows.handle(['remove', 'First', '--revision', revision])
        self.assertEqual(result['removed'], 'First')
        self.assertFalse(path.exists())
        workflows.handle(['remove', 'Second'])
        self.assertEqual(workflows.names(), [])

    def test_preview_then_edit_by_final_step_number(self):
        workflows.save('Work day', self.steps)
        path = workflows.location('Work day')
        quiet, app = self.steps
        desk = ['workspace', 'switch', 'Desk Two']
        for command, expected in (
                (['insert', 'Work day', '2', *desk], [quiet, desk, app]),
                (['move', 'Work day', '1', '3'], [desk, app, quiet]),
                (['move', 'Work day', '3', '2'], [desk, quiet, app]),
                (['delete', 'Work day', '1'], [quiet, app]),
                (['insert', 'Work day', '3', *desk], [quiet, app, desk])):
            with self.subTest(command=command):
                before = path.read_bytes()
                plan = workflows.handle([*command, '--dry-run'])
                self.assertEqual(path.read_bytes(), before)
                self.assertEqual(plan['steps'], expected)
                self.assertEqual(plan['lines'][-len(expected):], workflows.preview(expected))
                if command[0] == 'delete':
                    self.assertIn("/workspace switch 'Desk Two'", plan['lines'][0])
                json.dumps(plan)
                result = workflows.handle([*command, '--revision', plan['revision']])
                self.assertEqual(result['steps'], expected)
                self.assertEqual(workflows.load('Work day'), expected)
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                with self.assertRaisesRegex(ValueError, 'changed'):
                    workflows.handle([*command, '--revision', plan['revision']])

    def test_edit_review_binds_arguments_and_replaced_file(self):
        workflows.save('Desk', self.steps)
        path = workflows.location('Desk')
        command = ['insert', 'Desk', '1', 'theme', 'dark']
        revision = workflows.handle([*command, '--dry-run'])['revision']
        for other in (['insert', 'Desk', '1', 'theme', 'light'], ['insert', 'Desk', '2', 'theme', 'dark'],
                      ['delete', 'Desk', '1'], ['remove', 'Desk']):
            with self.subTest(other=other), self.assertRaisesRegex(ValueError, 'changed'):
                workflows.handle([*other, '--revision', revision])
        replacement = self.root/'replacement'
        replacement.write_bytes(path.read_bytes())
        replacement.replace(path)
        with self.assertRaisesRegex(ValueError, 'changed'):
            workflows.handle([*command, '--revision', revision])
        self.assertEqual(workflows.load('Desk'), self.steps)

    def test_failed_edit_preserves_original_and_cleans_up(self):
        workflows.save('Desk', self.steps)
        path = workflows.location('Desk')
        with patch('console_workflows.os.replace', side_effect=OSError('disk full')):
            with self.assertRaisesRegex(OSError, 'disk full'):
                workflows.handle(['delete', 'Desk', '1'])
        self.assertEqual(workflows.load('Desk'), self.steps)
        self.assertEqual(list(workflows.folder().iterdir()), [path])

        def concurrent_write(*args, **kwargs):
            path.write_text('[["quiet", "on"]]')

        with patch('console_workflows.json.dump', side_effect=concurrent_write):
            with self.assertRaisesRegex(ValueError, 'changed'):
                workflows.handle(['delete', 'Desk', '1'])
        self.assertEqual(workflows.load('Desk'), [['quiet', 'on']])
        self.assertEqual(list(workflows.folder().iterdir()), [path])

    def test_reject_invalid_edits_without_mutation(self):
        workflows.save('Desk', self.steps)
        workflows.save('Full', self.steps * 16)
        workflows.save('Single', self.steps[:1])
        for command in (['move', 'Desk', '1', '1'], ['move', 'Desk', '2', '3'],
                        ['delete', 'Desk', '0'], ['delete', 'Desk', '-1'], ['delete', 'Desk', '2.0'],
                        ['delete', 'Single', '1'], ['insert', 'Full', '1', 'quiet', 'on'],
                        ['insert', 'Desk', '4', 'theme', 'dark'], ['insert', 'Desk', '1'],
                        ['insert', 'Desk', '1', 'run', 'Desk'], ['insert', 'Desk', '1', 'open', '--stdin'],
                        ['insert', 'Desk', '1', 'open', 'App', '--revision'],
                        ['delete', 'Desk', '1', '--revision', 'bad', '--dry-run']):
            with self.subTest(command=command), self.assertRaises(ValueError):
                workflows.handle(command)
        self.assertEqual(workflows.load('Desk'), self.steps)
        self.assertEqual(workflows.load('Full'), self.steps * 16)
        self.assertEqual(workflows.load('Single'), self.steps[:1])

    def test_refuse_unsafe_entries_and_invalid_commands(self):
        workflows.save('Safe', self.steps)
        link = workflows.location('Link')
        link.symlink_to(workflows.location('Safe'))
        os.mkfifo(workflows.location('Pipe'))
        (workflows.folder()/'name with trailing space .json').touch()
        self.assertEqual(workflows.names(), ['Safe'])
        workflows.location('Broken').write_text('[["dev", "upgrade-local"]]')
        workflows.location('Oversize').write_bytes(b' '*262144 + b'[]')
        for name in ('Link', 'Pipe', 'Broken', 'Oversize', '../Outside', 'Missing'):
            for args in (['show', name], ['remove', name], ['rename', name, 'Other'], ['delete', name, '1']):
                with self.subTest(args=args), self.assertRaises(ValueError):
                    workflows.handle(args)
        for args in (['rename', 'Safe', 'Link'], ['remove', 'Safe', '--revision'],
                     ['remove', 'Safe', 'extra'], ['remove', 'Safe', '--dry-run', 'revision']):
            with self.subTest(args=args), self.assertRaises(ValueError):
                workflows.handle(args)
        self.assertTrue(link.is_symlink())
        self.assertEqual(workflows.load('Safe'), self.steps)

    def test_refuse_linked_library_or_competing_writer(self):
        workflows.save('Focus', self.steps)
        directory = workflows.folder()
        fd = os.open(directory, os.O_DIRECTORY)
        self.addCleanup(os.close, fd)
        fcntl.flock(fd, fcntl.LOCK_EX)
        with self.assertRaisesRegex(ValueError, 'in progress'):
            workflows.handle(['remove', 'Focus'])
        fcntl.flock(fd, fcntl.LOCK_UN)
        directory.rename(self.root/'other')
        directory.symlink_to(self.root/'other', target_is_directory=True)
        with self.assertRaises(ValueError):
            workflows.handle(['remove', 'Focus'])
        self.assertTrue((self.root/'other'/'Focus.json').exists())


class TriggerTests(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, XDG_CONFIG_HOME=root))
        workflows.save('Focus', [['quiet', '30m']])

    def arm(self, topic):
        return automation.Trigger(automation.prepare([topic, 'Focus']))

    def test_plan_reviews_frozen_actions_without_arming_or_persisting(self):
        plan = automation.prepare(['jobs', 'Focus'])
        json.dumps(plan)
        self.assertEqual(plan['topic'], 'jobs')
        self.assertIn(' 1   /quiet 30m', plan['lines'])
        workflows.handle(['insert', 'Focus', '1', 'open', 'Editor'])
        self.assertEqual(plan['steps'], [['quiet', '30m']])
        self.assertEqual(list(workflows.folder().iterdir()), [workflows.location('Focus')])
        for args in ([], ['jobs'], ['logs', 'Focus'], ['jobs', 'Focus', 'extra'], ['jobs', '../Focus']):
            with self.subTest(args=args), self.assertRaises(ValueError):
                automation.prepare(args)

    def test_reject_direct_feedback_before_arming(self):
        for topic, step in (('windows', ['open', 'Mail']), ('windows', ['settings', 'open', 'sound']),
                            ('workspace', ['workspace', 'switch', 'Two']), ('workspace', ['open', 'Mail'])):
            with self.subTest(topic=topic, step=step):
                workflows.handle(['insert', 'Focus', '2', *step])
                with self.assertRaisesRegex(ValueError, 'loop'):
                    self.arm(topic)
                workflows.handle(['delete', 'Focus', '2'])

    def test_job_and_window_membership_only(self):
        for topic, first, second in (('jobs', 'aa-1', 'aa-2'), ('windows', 1, 2)):
            with self.subTest(topic=topic):
                trigger = self.arm(topic)
                row = dict(id=first)
                self.assertFalse(trigger.feed({topic: [row]}))
                row.update(percent=75, title='New title', focused=True)
                self.assertFalse(trigger.feed({topic: [row]}))
                self.assertTrue(trigger.feed({topic: [row, dict(id=second)]}))
                self.assertFalse(trigger.feed({topic: [dict(id=second), row]}))
                self.assertTrue(trigger.feed({topic: [row]}))
                self.assertTrue(trigger.feed({topic: [dict(id=second)]}))
                self.assertTrue(trigger.feed({topic: []}))
                self.assertFalse(trigger.feed({topic: []}))

    def test_workspace_tracks_identity_through_reorder_and_rename(self):
        trigger = self.arm('workspace')
        a, b = dict(id=21), dict(id=22)
        self.assertFalse(trigger.feed(dict(workspaces=[a, b], active=1)))
        a.update(name='Desk', windows=1)
        self.assertFalse(trigger.feed(dict(workspaces=[b, a], active=2)))
        self.assertTrue(trigger.feed(dict(workspaces=[b, a], active=1)))
        self.assertFalse(trigger.feed(dict(workspaces=[b, a], active=1)))

    def test_notification_increases_only(self):
        trigger = self.arm('notifications')
        self.assertFalse(trigger.feed(dict(attention=1, new=2)))
        self.assertFalse(trigger.feed(dict(attention=1, new=2, dnd=True, remaining_seconds=90)))
        self.assertFalse(trigger.feed(dict(attention=0, new=0)))
        self.assertTrue(trigger.feed(dict(attention=0, new=1)))
        self.assertTrue(trigger.feed(dict(attention=1, new=0)))
        self.assertFalse(trigger.feed(dict(attention=1, new=0)))

    def test_hidden_or_broken_snapshot_resets_baseline(self):
        for invalid in (None, {}, dict(jobs=[{}]), dict(jobs=[], redacted=True),
                        dict(jobs=[], locked=True), dict(jobs=[], error='Disconnected')):
            with self.subTest(invalid=invalid):
                trigger = self.arm('jobs')
                self.assertFalse(trigger.feed(dict(jobs=[dict(id='a-1')])))
                self.assertFalse(trigger.feed(invalid))
                self.assertFalse(trigger.feed(dict(jobs=[dict(id='a-2')])))
                self.assertTrue(trigger.feed(dict(jobs=[])))

    @patch('console_automation.time.monotonic')
    def test_stop_burst_but_allow_spaced_changes(self, clock):
        trigger = self.arm('notifications')
        self.assertFalse(trigger.feed(dict(attention=0, new=0)))
        for i in range(1, 8):
            clock.return_value = i * 10
            self.assertTrue(trigger.feed(dict(attention=0, new=i)))
        for i in range(8, 12):
            self.assertTrue(trigger.feed(dict(attention=0, new=i)))
        with self.assertRaisesRegex(ValueError, 'loop'):
            trigger.feed(dict(attention=0, new=12))
        clock.return_value += 60
        self.assertFalse(trigger.feed(dict(attention=0, new=13)))


if __name__ == '__main__':
    unittest.main()
