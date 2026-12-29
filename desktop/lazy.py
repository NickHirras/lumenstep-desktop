# SPDX-License-Identifier: GPL-2.0-or-later
"""Read a module when it is first used instead of when it is imported.

The shell runs all day and most of what it can do is not asked for on most days. A module that is missing still
fails at the import. One that another file takes a name from (`from x import y`) is read there and then.
"""
from importlib.machinery import PathFinder, SourceFileLoader
from importlib.util import LazyLoader
import sys


class Later:
    def __init__(self, names):
        self.names = frozenset(names)

    def find_spec(self, name, path=None, target=None):
        if name not in self.names:
            return None
        spec = PathFinder.find_spec(name, path, target)
        if spec is not None and isinstance(spec.loader, SourceFileLoader):
            spec.loader = LazyLoader(spec.loader)
        return spec


def later(*names):
    """Call before anything imports these."""
    sys.meta_path.insert(0, Later(names))
