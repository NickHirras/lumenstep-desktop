#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Every module that the packaged desktop imports is in the package.

login/package names the files one by one. A module that is missing there works in every preview
and test, and then keeps the installed desktop from starting. This reads the sources only.
"""
import ast
from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

ROOT = Path(__file__).resolve().parent.parent


def packaged():
    """The Python files that login/package puts in the desktop folder."""
    found = set()
    for line in (ROOT / 'login/package').read_text(encoding='utf-8').splitlines():
        if not re.match(r'\s*(cp|install) ', line) or '"$root/desktop' not in line:
            continue
        for word in re.findall(r'(?:^|\s)(desktop/\S+)', line):
            braces = re.fullmatch(r'(.*)\{(.*)\}(.*)', word)
            names = [braces[1] + name + braces[3] for name in braces[2].split(',')] if braces else [word]
            for name in names:
                found.update(path.name for path in ROOT.glob(name) if path.suffix == '.py')
    return found


def imported(path):
    for node in ast.walk(ast.parse(path.read_text(encoding='utf-8'))):
        if isinstance(node, ast.Import):
            yield from (alias.name.split('.')[0] for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and not node.level and node.module:
            yield node.module.split('.')[0]


class PackagedModules(unittest.TestCase):
    def test_every_import_is_packaged(self):
        files = packaged()
        self.assertIn('shell.py', files)
        self.assertGreater(len(files), 100)
        missing = {f'{name} imports {module}' for name in files for module in imported(ROOT / 'desktop' / name)
                   if (ROOT / 'desktop' / f'{module}.py').exists() and f'{module}.py' not in files}
        self.assertEqual(sorted(missing), [])


if __name__ == '__main__':
    unittest.main()
