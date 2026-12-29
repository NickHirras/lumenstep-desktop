# SPDX-License-Identifier: GPL-2.0-or-later
"""How the desktop asks a service through login/as-root, with a stand-in for it.

login/as-root-test runs the real program with the real sudo and services.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import as_root


class AsRootTest(unittest.TestCase):
    def call(self, script, *arguments, **options):
        with tempfile.TemporaryDirectory() as folder:
            program = Path(folder, 'as-root')
            program.write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" >"{folder}/asked"\n{script}\n')
            program.chmod(0o755)
            with patch.dict(os.environ, LUMEN_AS_ROOT=str(program)):
                try:
                    return as_root.call('a.B', '/c', 'Do', *arguments, **options)
                finally:
                    self.asked = Path(folder, 'asked').read_text().splitlines()

    def test_an_answer_a_refusal_and_a_failure_are_told_apart(self):
        data = ['', {'key': 'value'}]
        self.assertEqual(self.call(f"echo '{json.dumps(dict(type='sa{ss}', data=data))}'"), data)
        self.assertEqual(self.call('exit 0'), [])
        self.assertIsNone(self.call('exit 125'))
        with self.assertRaises(subprocess.CalledProcessError):
            self.call('exit 1')

    def test_arguments_reach_busctl_as_it_reads_them(self):
        self.call('exit 0', 'sbiasas', '-n', True, -3, ['x', 'y'], [], seconds=7)
        self.assertEqual(self.asked, ['--unasked', '/usr/bin/busctl', '--system', '--json=short', '--timeout=7', '--',
                                      'call', 'a.B', '/c', 'a.B', 'Do', 'sbiasas', '-n', 'true', '-3', '2', 'x', 'y', '0'])

    def test_tests_and_computers_without_it_ask_nobody(self):
        self.assertEqual(as_root.program(), '/nonexistent')
        self.assertIsNone(as_root.call('a.B', '/c', 'Do'))


if __name__ == '__main__':
    unittest.main()
