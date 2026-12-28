# SPDX-License-Identifier: GPL-2.0-or-later
"""`./lumen help` describes every command of the launcher, and nothing else.

The commands are read from the source of ./lumen. Only its help is run here.
"""
from pathlib import Path
import re
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

ROOT = Path(__file__).resolve().parent.parent
NAMES = re.compile(r'[a-z-]+(?:, [a-z-]+)*')


def commands():
    """The names ./lumen acts on: its early checks and the arms of its two outer case blocks."""
    source = (ROOT / 'lumen').read_text(encoding='utf-8')
    names = re.findall(r'\$\{1:-\} == ([a-z-]+)', source)
    for arm in re.findall(r'^  ([a-z][a-z|-]*)\)', source, re.M):
        names += arm.split('|')
    return set(names)


def entries():
    """Each entry's names and its one-line summary."""
    lines = (ROOT / 'lumen.help').read_text(encoding='utf-8').splitlines()
    for line in lines:
        if line and not line.startswith(('#', '==', '--', ' ')):
            head, _, summary = line.partition(' :: ')
            yield NAMES.match(head)[0].split(', '), summary


def lumen(*args):
    return subprocess.run([ROOT / 'lumen', *args], capture_output=True, text=True, timeout=30)


class LauncherHelp(unittest.TestCase):
    def test_every_command_is_described_once(self):
        described = [name for names, _ in entries() for name in names]
        self.assertEqual(len(described), len(set(described)))
        self.assertIn('iso-test', commands())
        self.assertIn('suite-test', commands())
        self.assertEqual(set(described), commands())

    def test_list_has_every_command(self):
        for flag in ('help', '--help', '-h'):
            result = lumen(flag)
            self.assertEqual((result.returncode, result.stderr), (0, ''))
            self.assertLessEqual(max(map(len, result.stdout.splitlines())), 80)
            for names, _ in entries():
                self.assertRegex(result.stdout, rf'(?m)^  {re.escape(", ".join(names))}( |$)')

    def test_each_name_explains_its_own_command(self):
        for names, summary in entries():
            self.assertTrue(summary.endswith('.'), names)
            for name in names:
                with self.subTest(name):
                    result = lumen('help', name)
                    self.assertEqual((result.returncode, result.stderr), (0, ''))
                    self.assertTrue(result.stdout.startswith(f'./lumen {", ".join(names)}'))
                    self.assertIn(summary, ' '.join(result.stdout.split()))

    def test_parameters_are_explained(self):
        result = lumen('help', 'local-install').stdout
        for option in ('--apply', '--extra', '--packages-dir', '--rollback', '--version'):
            self.assertIn(option, result)

    def test_unknown_command(self):
        for name in ('no-such-command', 'store [', 'Section'):
            result = lumen('help', name)
            self.assertEqual((result.returncode, result.stdout), (1, ''))
            self.assertIn(f'Unknown command: {name}.', result.stderr)


if __name__ == '__main__':
    unittest.main()
