# SPDX-License-Identifier: GPL-2.0-or-later
"""Disposable recipe storage, parameter binding and reviewed plan handoff."""
import json
import os
from pathlib import Path
import stat
import tempfile
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_plans as plans
import console_recipes as recipes


class Recipes(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.config = self.root/'config'
        self.enterContext(patch.dict(os.environ, XDG_CONFIG_HOME=str(self.config), HOME=str(self.root)))
        self.folder = self.config/'lumenstep'/'recipes'
        self.file = self.folder/'Focus.json'
        self.request = 'Switch to dark mode and silence notifications for {duration}'

    def preview(self, text=None, name='Focus'):
        return recipes.handle(['save', name, self.request if text is None else text])

    def run_recipe(self, *values):
        return recipes.handle(['run', 'Focus', *values])['commands']

    def test_review_save_and_handoff_to_planner(self):
        self.assertEqual(recipes.handle([])['recipes'], [])
        preview = self.preview()
        self.assertIn('{duration}', '\n'.join(preview['lines']))
        self.assertEqual(preview['confirm'], 'Save recipe')
        self.assertFalse(self.config.exists())
        self.assertEqual(preview['apply']()['actions'][0][0], '/recipe run Focus')
        self.assertEqual(stat.S_IMODE(self.folder.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(self.file.stat().st_mode), 0o600)
        self.assertEqual(json.loads(self.file.read_bytes()), [['theme', 'dark'], ['quiet', '{duration}']])
        self.assertEqual(recipes.parameters('Focus'), ['duration'])
        self.assertEqual(recipes.handle(['list'])['actions'][0][0], '/recipe show Focus')
        self.assertNotIn('commands', recipes.handle(['show', 'Focus']))
        before = self.file.read_bytes()
        commands = self.run_recipe('duration=30m')
        self.assertEqual(commands, [['theme', 'dark'], ['quiet', '30m']])

        def fetch(argv):
            self.assertEqual(argv[:2], ['_plan', 'preview'])
            return dict(lines=['Preview'], revision='v1')

        plan = plans.prepare(commands, fetch)
        self.assertTrue(plan.ready)
        self.assertEqual(plan.steps[1].argv, ('quiet', '30m'))
        self.assertEqual(self.run_recipe('duration=24h')[1], ['quiet', '24h'])
        self.assertEqual(self.file.read_bytes(), before)

    def test_english_targets_are_distinct_from_literals(self):
        self.preview('Open {app} and switch to workspace {workspace} and set volume to {volume}% '
                     'and switch to {theme} mode and pause notifications for 30 minutes')['apply']()
        self.assertEqual(recipes.parameters('Focus'), ['app', 'workspace', 'volume', 'theme'])
        self.assertEqual(self.run_recipe('app=Text Editor', 'workspace=Read and write',
                                        'theme=dark', 'volume=42'),
                         [['open', 'Text Editor'], ['workspace', 'switch', 'Read and write'],
                          ['audio', 'volume', '42'], ['theme', 'dark'], ['quiet', '30m']])
        self.assertNotIn('Text Editor', self.file.read_text())

    def test_explicit_steps_are_bound_as_values(self):
        self.preview('/scene apply {scene}\n/audio use {output}\n/bluetooth connect {device}\n'
                     '/open "Activity Monitor"\n/open {app}')['apply']()
        self.assertEqual(self.run_recipe('app=Mail and mute audio', 'device=Travel Buds',
                                        'scene=Writing', 'output=USB speakers'),
                         [['scene', 'apply', 'Writing'], ['audio', 'use', 'USB speakers'],
                          ['bluetooth', 'connect', 'Travel Buds'], ['open', 'Activity Monitor'],
                          ['open', 'Mail and mute audio']])
        for bad in ('../file', 'A\nB', '-app', '{device}', '$(command)', 'A; B', '/quit', 'x'*129):
            with self.assertRaises(ValueError, msg=bad):
                self.run_recipe('app=' + bad, 'device=Buds', 'scene=Writing', 'output=Speaker')
        self.assertEqual(recipes.handle(['save', 'Other', '/open', 'Text Editor'])['parameters'], [])

    def test_power_parameters(self):
        self.preview('Keep awake for {duration}, set brightness to {brightness}% and switch to {profile} mode')['apply']()
        self.assertEqual(recipes.parameters('Focus'), ['duration', 'brightness', 'profile'])
        self.assertEqual(self.run_recipe('duration=2h', 'brightness=35', 'profile=power-saver'),
                         [['power', 'awake', '2h'], ['power', 'brightness', '35'], ['power', 'profile', 'power-saver']])
        for args in (('duration=3h', 'brightness=35', 'profile=balanced'),
                     ('duration=1h', 'brightness=0', 'profile=balanced'),
                     ('duration=1h', 'brightness=35', 'profile=turbo')):
            with self.assertRaises(ValueError):
                self.run_recipe(*args)
        self.assertEqual(self.preview('/power saver on\n/power awake agents', 'Trip')['parameters'], [])
        for text in ('/power keep-unlocked 1h', '/power keep-unlocked {duration}', '/power saver {duration}', '/power open'):
            with self.assertRaises(ValueError, msg=text):
                self.preview(text, 'Bad')

    def test_no_malformed_values_or_extra_fields(self):
        self.preview()['apply']()
        for args in ([], ['duration='], ['duration=on'], ['duration=off'], ['duration=25h'],
                     ['duration=0m'], ['duration=1441m'], ['duration=1h', 'duration=30m'],
                     ['duration'], ['duration=1h', 'app=Mail'], ['duration={duration}'],
                     ['duration=30m and launch Mail'], ['duration=1h\n/quiet off']):
            with self.assertRaises(ValueError, msg=args):
                self.run_recipe(*args)

    def test_untrusted_steps_never_reach_planner_or_disk(self):
        for text in ('', 'make everything quiet if a window opens', 'open {workspace}',
                     'open prefix{app}', 'switch to {duration}', 'open {theme}', 'mute audio\n/quit',
                     '/run Focus', '/recipe run Focus', '/ask hidden', '/notes /tmp/private.md',
                     '/dev build', '/quiet 48h', '/audio volume 101', '/theme {theme.mode}',
                     '/{app} Editor', '/open {}', '/open @app\x00bad', '/bluetooth connect @bt-name',
                     '/audio use @sink-private', '/open /private', '/open A\n' * 33, 'X' * 4097):
            with self.assertRaises(ValueError, msg=text):
                self.preview(text)
        for name in ('', '.hidden', '../outside', 'A'*49, 'broken\nname'):
            with self.assertRaises(ValueError):
                self.preview(name=name)
        self.assertFalse(self.config.exists())
        self.preview()['apply']()
        for raw in (b'[["run","Focus"]]', b'[["?","unresolved"]]', b'[["audio","volume","{app}"]]',
                    b'[["quiet","{duration}"],["dev","build"]]', b'[[]]', b'[[{}]]',
                    b'[["open",[]]]', b'null', b'['*3000, b'x'*65537, b'\xff'):
            self.file.write_bytes(raw)
            with self.assertRaises(ValueError, msg=raw[:30]):
                self.run_recipe()
            self.assertEqual(self.file.read_bytes(), raw)

    def test_draft_is_frozen_and_existing_recipe_is_preserved(self):
        rows = [('open', '@org.editor'), ['quiet', 'on']]
        review = recipes.save_draft('Focus', rows)
        rows[-1][-1] = 'off'
        other = self.preview()
        review['apply']()
        before = self.file.read_bytes()
        self.assertEqual(self.run_recipe(), [['open', '@org.editor'], ['quiet', 'on']])
        for apply in (other['apply'], review['apply'], self.preview):
            with self.assertRaisesRegex(ValueError, 'already'):
                apply()
        self.assertEqual(self.file.read_bytes(), before)
        self.assertEqual(list(self.folder.iterdir()), [self.file])
        self.preview(name='Office day')['apply']()
        self.assertEqual(recipes.names(), ['Focus', 'Office day'])
        self.assertEqual(recipes.handle(['show', 'Office day'])['actions'][0][0],
                         "/recipe run 'Office day'")

    def test_remove_rechecks_identity_even_after_identical_replacement(self):
        self.preview()['apply']()
        review = recipes.handle(['remove', 'Focus'])
        self.assertEqual(review['confirm'], 'Remove recipe')
        self.assertTrue(self.file.exists())
        replacement = self.file.with_suffix('.new')
        replacement.write_bytes(self.file.read_bytes())
        replacement.chmod(0o600)
        replacement.replace(self.file)
        with self.assertRaisesRegex(ValueError, 'changed'):
            review['apply']()
        self.assertTrue(self.file.exists())
        review = recipes.handle(['remove', 'Focus'])
        self.file.write_text('[["quiet","off"]]')
        with self.assertRaisesRegex(ValueError, 'changed'):
            review['apply']()
        self.assertEqual(self.run_recipe(), [['quiet', 'off']])
        recipes.handle(['remove', 'Focus'])['apply']()
        self.assertFalse(self.file.exists())

    def test_storage_refuses_symlinks_public_files_and_special_files(self):
        self.config.symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(ValueError):
            self.preview()
        self.assertFalse((self.root/'lumenstep').exists())
        self.config.unlink()
        self.preview()['apply']()
        self.file.chmod(0o640)
        with self.assertRaises(ValueError):
            self.run_recipe('duration=30m')
        victim = self.file.rename(self.root/'victim')
        self.file.symlink_to(victim)
        self.assertFalse(recipes.names())
        with self.assertRaises(ValueError):
            self.preview()['apply']()
        self.file.unlink()
        os.mkfifo(self.file, 0o600)
        with self.assertRaises(ValueError):
            self.run_recipe('duration=30m')
        self.assertTrue(victim.is_file())

    def test_portable_file_round_trip_and_read_only_shell(self):
        from console_cli import execute
        self.preview()['apply']()
        path = self.root/'Shared plan.lumenrecipe'
        export = ['export', 'Focus', str(path)]
        review = recipes.handle(export)
        self.assertIn('{duration}', '\n'.join(review['lines']))
        json.dumps(execute(['recipe', *export]))
        self.assertFalse(path.exists())
        review['apply']()
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        data = json.loads(path.read_bytes())
        self.assertEqual(set(data), {'format', 'name', 'steps'})
        self.assertEqual(data['steps'], json.loads(self.file.read_bytes()))
        args = ['import', str(path), 'Copy']
        json.dumps(execute(['recipe', *args]))
        review = recipes.handle(args)
        self.assertEqual(review['confirm'], 'Import recipe')
        self.assertEqual(recipes.names(), ['Focus'])
        review['apply']()
        self.assertEqual(recipes.handle(['run', 'Copy', 'duration=20m'])['commands'][-1], ['quiet', '20m'])
        with self.assertRaisesRegex(ValueError, 'already'):
            recipes.handle(['import', str(path)])

    def test_portable_file_rechecks_source_and_destination(self):
        self.preview()['apply']()
        folder = self.root/'Exports'
        folder.mkdir()
        path = folder/'Focus.lumenrecipe'
        args = ['export', 'Focus', str(path)]
        review = recipes.handle(args)
        folder.rename(self.root/'Changed')
        folder.mkdir()
        with self.assertRaisesRegex(ValueError, 'changed'):
            review['apply']()
        review = recipes.handle(args)
        path.write_bytes(b'keep')
        with self.assertRaisesRegex(ValueError, 'already'):
            review['apply']()
        self.assertEqual(path.read_bytes(), b'keep')
        path.unlink()
        review = recipes.handle(args)
        self.file.write_text('[["theme", "auto"]]')
        with self.assertRaisesRegex(ValueError, 'changed'):
            review['apply']()
        recipes.handle(args)['apply']()
        review = recipes.handle(['import', str(path), 'Copy'])
        replacement = path.with_suffix('.tmp')
        replacement.write_bytes(path.read_bytes())
        replacement.replace(path)
        with self.assertRaisesRegex(ValueError, 'changed'):
            review['apply']()
        self.assertEqual(recipes.names(), ['Focus'])

    def test_portable_file_rejects_untrusted_data_before_preview(self):
        path = self.root/'Test.lumenrecipe'
        data = dict(format='lumen-recipe-1', name='Test', steps=[['quiet', '30m']])
        for invalid in (dict(data, steps=[['dev', 'build']]), dict(data, steps=[['open', '/tmp/app']]),
                        dict(data, steps=[['quiet', '25h']]), dict(data, arms=True),
                        dict(data, name='../escape'), dict(data, format='future')):
            path.write_text(json.dumps(invalid))
            with self.assertRaises(ValueError):
                recipes.handle(['import', str(path)])
        for raw in (b'['*5000, b'\xff', b'x'*65537, b'{}', b'{"name":"a",' + json.dumps(data).encode()[1:]):
            path.write_bytes(raw)
            with self.assertRaises(ValueError):
                recipes.handle(['import', str(path)])
        path.write_text(json.dumps(data))
        link = self.root/'Link.lumenrecipe'
        link.symlink_to(path)
        parent = self.root/'Link'
        parent.symlink_to(self.root, target_is_directory=True)
        fifo = self.root/'Pipe.lumenrecipe'
        os.mkfifo(fifo)
        for bad in (link, parent/path.name, fifo, 'https://example.org/file.lumenrecipe', 'file:///x', '../x'):
            with self.assertRaises(ValueError):
                recipes.handle(['import', str(bad)])
        self.assertFalse(self.config.exists())
