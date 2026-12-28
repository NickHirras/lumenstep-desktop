# SPDX-License-Identifier: GPL-2.0-or-later
"""No app asks with == whether a command is the one it means.

The runtime keeps a selector once for each set of argument types it was seen with. A menu item
made in another file, by the interface builder or from a name can carry another copy, and then
`[item action] == @selector(copy:)` is false: the command stays enabled when it should not be, or
does nothing. sel_isEqual compares the names. This reads the sources and runs none of them.
"""
import os
from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

ROOT = Path(__file__).resolve().parent.parent
SKIPPED = {'build', '.git', 'node_modules'}
SELECTOR = r'@selector\([\w:]+\)'
COMPARED = re.compile(rf'[=!]=\s*{SELECTOR}|{SELECTOR}\s*[=!]=')


def sources(root):
    for folder, folders, files in os.walk(root):
        folders[:] = [f for f in folders if f not in SKIPPED]
        yield from (Path(folder, f) for f in files if f.endswith(('.m', '.inc', '.h')))


def compared(text):
    return [text.count('\n', 0, m.start()) + 1 for m in COMPARED.finditer(text)]


class SelectorCompare(unittest.TestCase):
    def test_finds_both_ways_round(self):
        self.assertEqual(compared('if (a == @selector(b:))\nif (@selector(b:c:) != a)\nsel_isEqual(a, @selector(b:))'), [1, 2])

    def test_sources_compare_by_name(self):
        found, read = [], 0
        for path in sources(ROOT):
            read += 1
            found += [f'{path.relative_to(ROOT)}:{line}' for line in compared(path.read_text(errors='replace'))]
        self.assertGreater(read, 100)
        self.assertEqual(found, [], 'use sel_isEqual(action, @selector(name:))')


if __name__ == '__main__':
    unittest.main()
