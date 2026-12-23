# SPDX-License-Identifier: GPL-2.0-or-later
"""Planning resolves concrete targets without launching anything or reading documents."""
from contextlib import chdir
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_workflows as workflows
from console_plan_targets import resolve


class Targets(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), XDG_CONFIG_HOME=str(self.home)))
        self.docs = self.home / 'Documents'
        self.docs.mkdir()
        self.here = self.home / 'Project'
        self.here.mkdir()
        self.enterContext(chdir(self.here))
        self.catalogs = {
            'apps': dict(apps=[dict(id='lumen.editor', name='Editor'), dict(id='lumen.mail', name='Mail')]),
            'scene': dict(scenes=['Writing']),
            'workspace': dict(workspaces=[dict(name='My Desk', number=1), dict(name='Studio', number=2)]),
            'bluetooth': dict(devices=[dict(target='@bt-1234', name='Studio Headphones')]),
            'audio': dict(outputs=[dict(id='snd.123', label='Desk Speakers', target='@sink-abcd')])
        }

    def fetch(self, argv):
        self.assertEqual(len(argv), 1)
        return self.catalogs[argv[0]]

    def test_named_actions_use_exact_live_ids(self):
        for proposal, result in [
                (['open', 'EDITOR'], ['open', '@lumen.editor']),
                (['open', '@LUMEN.MAIL'], ['open', '@lumen.mail']),
                (['workspace', 'switch', 'my desk'], ['workspace', 'switch', 'My Desk']),
                (['workspace', 'switch', '2'], ['workspace', 'switch', 'Studio']),
                (['scene', 'apply', 'writing'], ['scene', 'apply', 'Writing']),
                (['audio', 'use', 'Desk Speakers'], ['audio', 'use', '@sink-abcd']),
                (['audio', 'use', 'snd.123'], ['audio', 'use', '@sink-abcd']),
                (['audio', 'use', '@sink-abcd'], ['audio', 'use', '@sink-abcd']),
                (['bluetooth', 'connect', 'headphones'], ['bluetooth', 'connect', '@bt-1234']),
                (['bluetooth', 'disconnect', '@bt-1234'], ['bluetooth', 'disconnect', '@bt-1234'])]:
            with self.subTest(proposal=proposal):
                self.assertEqual(resolve(proposal, self.fetch), [result])

    def test_ambiguity_is_explicit(self):
        self.catalogs['apps']['apps'].append(dict(name='EDITOR', id='thirdparty.editor'))
        self.catalogs['bluetooth']['devices'].append(dict(name='Travel Headphones', target='@bt-2345'))
        with self.assertRaisesRegex(ValueError, '@lumen.editor.*@thirdparty.editor'):
            resolve(['open', 'editor'], self.fetch)
        with self.assertRaisesRegex(ValueError, 'Studio Headphones.*Travel Headphones'):
            resolve(['bluetooth', 'connect', 'headphones'], self.fetch)
        self.assertEqual(resolve(['open', '@lumen.editor'], self.fetch), [['open', '@lumen.editor']])
        self.assertEqual(resolve(['bluetooth', 'connect', 'Travel Headphones'], self.fetch),
                         [['bluetooth', 'connect', '@bt-2345']])
        for proposal in [['open', 'ditor'], ['open', '@missing'], ['audio', 'use', 'Speakers'],
                         ['bluetooth', 'connect', '@bt-2'], ['workspace', 'switch', 'Stud']]:
            with self.subTest(proposal=proposal), self.assertRaises(ValueError):
                resolve(proposal, self.fetch)

    def test_document_lookup_uses_names_only(self):
        note = self.docs / 'NOTES.MD'
        note.write_text('ignored')
        (self.home / '.notes.md').touch()
        (self.here / 'Notes.txt').symlink_to(note)
        with patch.object(Path, 'read_text', side_effect=AssertionError), \
                patch.object(Path, 'open', side_effect=AssertionError):
            for query in ['notes', 'Notes.md', '~/Documents/NOTES.MD', str(note)]:
                self.assertEqual(resolve(['notes', query], self.fetch), [['notes', str(note)]])
        (self.home / 'notes.txt').touch()
        with self.assertRaisesRegex(ValueError, 'Multiple matches'):
            resolve(['notes', 'notes'], self.fetch)
        for query in ['nonexistent', '~/foo.pdf', './dir/../notes.md']:
            with self.assertRaisesRegex(ValueError, 'path'):
                resolve(['notes', query], self.fetch)
        # Leave the path intact for the server's file identity and symlink checks.
        self.assertEqual(resolve(['notes', './Notes.txt'], self.fetch), [['notes', str(self.here / 'Notes.txt')]])

    def test_workflow_expansion_and_scene_precedence(self):
        workflows.save('Writing', [['open', 'Mail', 'Editor'], ['quiet', '30m']])
        self.assertEqual(resolve(['scene', 'apply', 'writing'], self.fetch), [['scene', 'apply', 'Writing']])
        frozen = resolve(['run', 'WRITING'], self.fetch)
        self.assertEqual(frozen, [['open', '@lumen.mail'], ['open', '@lumen.editor'], ['quiet', '30m']])
        self.catalogs['scene']['scenes'] = []
        self.assertEqual(resolve(['scene', 'apply', 'writing'], self.fetch), frozen)
        workflows.handle(['delete', 'Writing', '2'])
        self.assertEqual(frozen[-1], ['quiet', '30m'])
        self.catalogs['scene']['scenes'] = ['Writing', 'writing']
        with self.assertRaisesRegex(ValueError, 'Multiple matches'):
            resolve(['scene', 'apply', 'writing'], self.fetch)

    def test_unsupported_workflow_steps_block_expansion(self):
        workflows.save('Test', [['theme', 'auto'], ['settings', 'set', 'dock.size', 'large']])
        with self.assertRaisesRegex(ValueError, 'Unsupported'):
            resolve(['run', 'Test'], self.fetch)
        with patch.object(workflows, 'load', return_value=[['run', 'Test']]) as load:
            with self.assertRaisesRegex(ValueError, 'Unsupported'):
                resolve(['run', 'Test'], self.fetch)
            load.assert_called_once()

    def test_only_bounded_actions_and_arguments(self):
        for row in [['theme', 'dark'], ['theme', 'light'], ['theme', 'auto'], ['quiet', 'on'], ['quiet', 'off'],
                    ['quiet', '24h'], ['quiet', '1440m'], ['audio', 'volume', '0'], ['audio', 'volume', '100'],
                    ['audio', 'mute'], ['audio', 'unmute'], ['power', 'awake', '2h'], ['power', 'awake', 'agents'],
                    ['power', 'profile', 'power-saver'], ['power', 'brightness', '1'], ['power', 'brightness', '100'],
                    ['power', 'saver', 'off']]:
            self.assertEqual(resolve(row, self.fetch), [row])
        for row in [None, [], 'open Mail', [['dev']], ['quiet', 10], ['open', 'Mail', 'Editor'],
                    ['_plan', 'apply'], ['_chat', 'send'], ['dev', 'build'], ['theme', 'blue'],
                    ['audio', 'input', 'mute'], ['audio', 'volume', '101'], ['audio', 'volume', '-1'],
                    ['quiet', '25h'], ['quiet', '1441m'], ['quiet', '0m'], ['open', '--stdin'],
                    ['run', '--revision'], ['open', 'Mail\n/dev'], ['open', '   '], ['notes', '--help'],
                    ['power', 'awake', '45m'], ['power', 'profile', 'turbo'], ['power', 'brightness', '0'],
                    ['power', 'brightness', '101'], ['power', 'saver', 'auto'], ['power', 'open'],
                    ['power', 'keep-unlocked', '1h'], ['power', 'keep-unlocked', 'off'],
                    ['open', 'Mail; touch anything'], ['scene', 'remove', 'Writing'], ['?', 'unknown']]:
            with self.subTest(row=row), self.assertRaises(ValueError):
                resolve(row, self.fetch)
