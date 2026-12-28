#!/usr/bin/env python3
# SPDX-License-Identifier: LGPL-2.1-or-later
"""Nothing waits for a program with waitUntilExit away from the main thread.

There it can wait forever, and make another thread's program end unseen. See
kit/LumenTask.h.
"""
from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parent.parent
# Watch starts, asks after and ends its recorder on the main thread.
MAIN_THREAD = {'tv/LWEngine.m'}
TEST = re.compile(r'(^|/)tests?([_./-]|$)|[-_]test\.m$|(^|/)tests', re.I)


class Waits(unittest.TestCase):
    def test_programs_are_awaited_with_the_kit(self):
        names = subprocess.run(['git', 'ls-files', '-co', '--exclude-standard', '*.m', '*.inc'], cwd=ROOT,
                               capture_output=True, text=True, check=True).stdout.split('\n')
        waits = {name for name in names if name and not TEST.search(name) and (ROOT / name).is_file()
                 and re.search(r'waitUntilExit\s*\]', (ROOT / name).read_text())}
        self.assertEqual(waits - MAIN_THREAD, set(), 'use LMTaskEnded from kit/LumenTask.h')


if __name__ == '__main__':
    unittest.main()
