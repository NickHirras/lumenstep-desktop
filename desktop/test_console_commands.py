# SPDX-License-Identifier: GPL-2.0-or-later
"""Private command templates and draft-only parameter expansion."""
import os
from pathlib import Path
import shlex
import stat
import tempfile
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_cli as cli
import console_commands as commands


class Commands(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.config = self.root/'config'
        self.enterContext(patch.dict(os.environ, XDG_CONFIG_HOME=str(self.config), HOME=str(self.root)))
        self.folder = self.config/'lumenstep'/'commands'
        self.file = self.folder/'recap.json'

    def save(self, *words):
        commands.handle(['save', 'recap', *words])['apply']()

    def test_cli_is_read_only_and_tui_never_executes_the_expansion(self):
        from console_tui import Console
        for args in (['save', 'recap', '{topic}'], ['remove', 'recap']):
            with self.assertRaises(ValueError):
                cli.execute(['commands', *args])
        self.assertFalse(self.folder.exists())
        self.enterContext(patch.dict(os.environ, NO_COLOR='1'))
        execute = self.enterContext(patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=True)))
        chat = self.enterContext(patch('console_chat.rpc', return_value=dict(id='t-12345678', running=False)))
        view = Console(Mock())
        execute.reset_mock()
        view.set_line('/commands save my-desk /workspace switch {name}')
        view.submit()
        view.key('\x1b')
        self.assertEqual(cli.execute(['commands'])['commands'], [])
        commands.handle(['save', 'my-desk', '/workspace', 'switch', '{name}'])['apply']()
        view.set_line('/my-desk name="Writing Room"')
        view.submit()
        self.assertEqual(shlex.split(view.line), ['/workspace', 'switch', 'Writing Room'])
        self.assertIsNone(view.chat)
        self.save('{topic}')
        view.set_line('/recap topic="/quiet on"')
        view.submit()
        self.assertEqual(view.line, '/quiet on')
        self.assertTrue(view.message)
        self.assertEqual(view.history, [])
        execute.assert_not_called()
        chat.assert_called_once_with(['_chat', 'new'])

    def test_review_before_save_or_remove(self):
        self.assertEqual(commands.handle([])['commands'], [])
        args = ['save', 'recap', 'Summarize', '{topic}', 'for', '{audience}.']
        preview = commands.handle(args)
        self.assertEqual(preview['confirm'], 'Save command')
        self.assertEqual(preview['parameters'], ['topic', 'audience'])
        self.assertIn('Summarize {topic} for {audience}.', preview['lines'])
        self.assertFalse(self.config.exists())
        args[2] = 'Changed'
        self.assertEqual(preview['apply']()['actions'][0][0], '/recap')
        self.assertEqual(stat.S_IMODE(self.folder.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(self.file.stat().st_mode), 0o600)
        self.assertEqual(commands.handle(['list'])['actions'][0][0], '/commands show recap')
        self.assertEqual(commands.handle(['show', 'recap'])['template'], preview['template'])
        remove = commands.handle(['remove', 'recap'])
        self.assertEqual(remove['confirm'], 'Remove command')
        self.assertIn(preview['template'], remove['lines'])
        self.assertTrue(self.file.exists())
        remove['apply']()
        self.assertFalse(self.file.exists())
        self.assertRaises(ValueError, commands.expand, 'recap', [])

    def test_named_prompt_fields_are_bound_once_only(self):
        self.save('{topic}', 'for', '{team_name}', 'about', '{topic}')
        before = self.file.read_bytes()
        text = '/open {team_name} $(not-a-command) \\1 = 9'
        data = commands.expand('recap', ['team_name=R&D', 'topic=' + text])
        self.assertEqual(data, dict(chat=True, draft=text + ' for R&D about ' + text))
        self.assertEqual(self.file.read_bytes(), before)
        for args in ([], ['topic=abc'], ['topic=\x1b', 'team_name=x'], ['topic=a\nb', 'team_name=x'],
                     ['topic= ', 'team_name=x'], ['topic=' + 'x'*2100, 'team_name=x'],
                     ['topic=a', 'topic=b', 'team_name=c'], ['topic=a', 'team_name=c', 'other=y']):
            with self.subTest(args=args):
                self.assertRaises(ValueError, commands.expand, 'recap', args)

    def test_desktop_draft_round_trip_never_splits_target(self):
        self.save('/workspace', 'switch', '{name}')
        target = "O'Neill & Brown"
        data = commands.expand('recap', ['name=' + target])
        self.assertFalse(data['chat'])
        self.assertEqual(shlex.split(data['draft']), ['/workspace', 'switch', target])
        for value in ('/other', 'A; /theme dark', '$(pwd)', '--help', '{workspace}'):
            self.assertRaises(ValueError, commands.expand, 'recap', ['name=' + value])
        commands.handle(['save', 'my-desk', '/status'])['apply']()
        self.assertEqual(commands.expand('my-desk', []), dict(chat=False, draft='/status'))

    def test_recipe_drafts_validate_parameters_without_loading_a_plan(self):
        self.save("/recipe run 'Quiet hours' duration={when} app={editor}")
        data = commands.expand('recap', ['when=30m', 'editor=Text Editor'])
        self.assertEqual(shlex.split(data['draft']),
                         ['/recipe', 'run', 'Quiet hours', 'duration=30m', 'app=Text Editor'])
        for value in ('off', 'potato', '--dry-run'):
            self.assertRaises(ValueError, commands.expand, 'recap', ['when=' + value, 'editor=Text'])

    def test_bad_templates_and_names(self):
        for name in ('status', 'commands', 'exit', 'quit', 'recipe', 'history', 'complete',
                     '../outside', 'MyCmd', '-flag', '', 'a'*33):
            self.assertRaises(ValueError, commands.handle, ['save', name, 'test'])
        for template in ([], [''], ['  /status'], ['a\nb'], ['{a.b}'], ['{0}'], ['{{x}}'],
                         ['x'*4097], ['{a'+str(i)+'}' for i in range(13)], ['/dev', 'build'],
                         ['/open', '/tmp'], ['/{action}', 'dark'], ['/commands', 'list'],
                         ['/recipe', 'run', '{name}'], ['/recipe', 'run', 'abc', '--dry-run'],
                         ['/recipe', 'run', 'abc', 'app=A', 'app=B'], ['/theme', '{name}x'],
                         ['/workspace', '{verb}', 'Home'], ['/run', 'Other'], ['/open', '--stdin']):
            with self.subTest(template=template):
                self.assertRaises(ValueError, commands.handle, ['save', 'recap', *template])
        self.assertFalse(self.config.exists())

    def test_completion_and_new_builtin_precedence(self):
        self.save('Secret {topic} {style} {topic}')
        self.assertNotIn('recap', commands.candidates([]))
        self.assertEqual(commands.candidates(['commands']), ('list', 'show'))
        self.assertEqual(commands.candidates(['commands', 'show']), ['recap'])
        self.assertIn('recap', commands.candidates([], True))
        self.assertNotIn('Secret', str(commands.candidates([], True)))
        self.assertEqual(commands.candidates(['recap'], True), ['topic=', 'style='])
        self.assertEqual(commands.candidates(['recap', 'style=plain'], True), ['topic='])
        with patch.dict(cli.HELP, recap=('', 'A new built-in')):
            self.assertNotIn('recap', commands.candidates([], True))
            self.assertIsNone(commands.candidates(['recap'], True))
            self.assertRaises(ValueError, commands.expand, 'recap', [])

    def test_save_race_and_replaced_file_before_remove(self):
        pending = commands.handle(['save', 'recap', 'First'])
        self.save('Second')
        self.assertRaises(ValueError, pending['apply'])
        self.assertEqual(commands.expand('recap', [])['draft'], 'Second')
        pending = commands.handle(['remove', 'recap'])
        replacement = self.folder/'new'
        replacement.write_bytes(self.file.read_bytes())
        replacement.chmod(0o600)
        replacement.replace(self.file)
        self.assertRaises(ValueError, pending['apply'])
        self.assertTrue(self.file.exists())

    def test_corrupt_or_nonprivate_storage(self):
        self.save('Hello')
        for data in (b'{', b'{}', b'[null]', b'["/dev","build"]', b'x'*33000):
            self.file.write_bytes(data)
            self.assertRaises(ValueError, commands.expand, 'recap', [])
        self.file.write_bytes(b'["Hello"]')
        self.file.chmod(0o644)
        self.assertRaises(ValueError, commands.expand, 'recap', [])
        self.file.chmod(0o600)
        other = self.root/'other'
        other.hardlink_to(self.file)
        self.assertRaises(ValueError, commands.expand, 'recap', [])
        self.file.unlink()
        self.file.symlink_to(other)
        self.assertRaises(ValueError, commands.expand, 'recap', [])
        self.assertRaises(ValueError, self.save, 'Overwrite')
        self.assertEqual(other.read_bytes(), b'["Hello"]')
        self.file.unlink()
        os.mkfifo(self.file, 0o600)
        self.assertRaises(ValueError, commands.expand, 'recap', [])
        self.folder.chmod(0o755)
        self.assertRaises(ValueError, commands.names)
        self.assertEqual(commands.candidates([], True), {})
        self.folder.rename(self.root/'moved')
        self.folder.symlink_to(self.root/'moved')
        self.assertRaises(ValueError, commands.names)


if __name__ == '__main__':
    unittest.main()
