# SPDX-License-Identifier: GPL-2.0-or-later
"""Manage disposable workflow files without starting a desktop or executing any steps."""
import fcntl
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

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
            for args in (['show', name], ['remove', name], ['rename', name, 'Other']):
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


if __name__ == '__main__':
    unittest.main()
