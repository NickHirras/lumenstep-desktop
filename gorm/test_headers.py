#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The kit headers Interface Builder is compiled with.

Its image copies kit headers by name, so that a change elsewhere in the kit
does not rebuild it. A header that one of them starts to import has to be
named too, or the image stops building.
"""
from pathlib import Path
import re
import shlex
import unittest

ROOT = Path(__file__).resolve().parent.parent
QUOTED = re.compile(r'^\s*#\s*(?:import|include)\s+"([^"]+)"', re.M)


def copied():
    """Kit files named by COPY in the image recipe."""
    names = set()
    for line in (ROOT / 'gorm/Containerfile.desktop').read_text().splitlines():
        words = shlex.split(line)
        if words[:1] == ['COPY']:
            names.update(Path(word).name for word in words[1:-1] if word.startswith('kit/'))
    return names


def compiled():
    """Kit files the compile step puts beside Interface Builder's sources."""
    return set(re.findall(r'/kit/(\S+)', (ROOT / 'gorm/compile').read_text()))


def needed(names):
    """The given kit files and every kit file they import, directly or not."""
    seen, queue = set(), sorted(names)
    while queue:
        name = queue.pop()
        if name in seen or not (ROOT / 'kit' / name).is_file():
            continue
        seen.add(name)
        queue.extend(QUOTED.findall((ROOT / 'kit' / name).read_text()))
    return seen


class InterfaceBuilderHeaders(unittest.TestCase):
    def test_every_imported_kit_header_reaches_the_image(self):
        names = copied()
        self.assertIn('LumenKit.h', names)
        self.assertEqual(needed(names) - names, set())

    def test_the_compile_step_uses_what_the_image_copies(self):
        self.assertEqual(compiled(), copied())


if __name__ == '__main__':
    unittest.main()
