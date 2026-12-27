# SPDX-License-Identifier: GPL-2.0-or-later
"""Every app the shell is asked for by name is one it knows, letter for letter.

The shell keeps its apps under the names people see: 'Files', 'Activity Monitor'. A caller that
writes 'files' gets nothing until someone clicks, and then an error, which is how Trash on the
Dock once stopped opening. This reads the sources and runs none of them.
"""
import ast
import os
from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

DESKTOP = Path(__file__).resolve().parent
FILE_MODE = re.compile(r'[rwxa][bt+]*\Z')


def text(node):
    return node.value if isinstance(node, ast.Constant) and isinstance(node.value, str) else None


def is_table(node):
    """PROGRAMS itself, or the copy a part of the shell was handed: self.programs, bridge.programs."""
    name = node.id if isinstance(node, ast.Name) else node.attr if isinstance(node, ast.Attribute) else ''
    return name in ('PROGRAMS', 'programs')


def known_programs():
    """The names shell.py can put in PROGRAMS: its table, what it adds by name, and the menu's list."""
    names = set((DESKTOP / 'applications').read_text(encoding='utf-8').split('\n')) - {''}
    for node in ast.walk(ast.parse((DESKTOP / 'shell.py').read_text(encoding='utf-8'))):
        if not isinstance(node, ast.Assign):
            continue
        for target in node.targets:
            if isinstance(target, ast.Name) and target.id == 'PROGRAMS' and isinstance(node.value, ast.Dict):
                names.update(filter(None, map(text, node.value.keys)))
            elif isinstance(target, ast.Subscript) and is_table(target.value) and text(target.slice):
                names.add(text(target.slice))
    return names


def asked_for(tree):
    """(line, name) for each app a source names: open('Files'), PROGRAMS['Files'], 'Files' in programs."""
    for node in ast.walk(tree):
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr == 'open':
            # A file is opened the same way: os.open('/', …), path.open('rb').
            on_os = isinstance(node.func.value, ast.Name) and node.func.value.id == 'os'
            name = text(node.args[0]) if node.args else None
            if name and not on_os and not FILE_MODE.match(name):
                yield node.lineno, name
        elif isinstance(node, ast.Subscript) and is_table(node.value) and text(node.slice):
            yield node.lineno, text(node.slice)
        elif (isinstance(node, ast.Compare) and text(node.left) and len(node.ops) == 1
              and isinstance(node.ops[0], (ast.In, ast.NotIn)) and is_table(node.comparators[0])):
            yield node.lineno, text(node.left)


class ProgramNames(unittest.TestCase):
    def test_the_table_is_read(self):
        known = known_programs()
        for name in ('Files', 'Editor', 'Activity Monitor', 'Interface Builder', 'Welcome'):
            self.assertIn(name, known)

    def test_every_app_asked_for_is_known(self):
        known = known_programs()
        found, checked = [], 0
        for path in sorted(DESKTOP.glob('*.py')):
            if path.name.startswith('test_'):
                continue
            for line, name in asked_for(ast.parse(path.read_text(encoding='utf-8'))):
                checked += 1
                if name not in known:
                    found.append(f'{path.name}:{line}: {name!r}')
        self.assertGreater(checked, 40, 'the callers were not found')
        self.assertEqual(found, [], 'The shell has no app by this name. Its names are in shell.py and '
                                    'desktop/applications, capitals included.')

    def test_a_wrong_name_is_found(self):
        source = ("desktop.open('files', args=[path])\n"
                  "if 'terminal' in self.programs: pass\n"
                  "PROGRAMS['Activity monitor']\n"
                  "desktop.open('Files')\nlog.open('a')\nos.open('/', flags)\n")
        self.assertEqual([name for _, name in asked_for(ast.parse(source))],
                         ['files', 'terminal', 'Activity monitor', 'Files'])


if __name__ == '__main__':
    unittest.main()
