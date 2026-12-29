# SPDX-License-Identifier: GPL-2.0-or-later
"""Read a module when it is first used instead of when it is imported.

The shell runs all day and most of what it can do is not asked for on most days. A module that is missing still
fails at the import. One that another file takes a name from (`from x import y`) is read there and then.

Python's own importlib.util.LazyLoader reads a module at the second `import` of it anywhere, since that statement
looks at the module's `__spec__`. This one answers that without reading.
"""
from importlib.abc import Loader
from importlib.machinery import PathFinder
import sys
import threading
from types import ModuleType

_reading = threading.RLock()
_waiting = {}


class _Later(ModuleType):
    def __getattribute__(self, name):
        if name not in ('__spec__', '__class__'):
            _read(self)
        return ModuleType.__getattribute__(self, name)

    def __setattr__(self, name, value):
        _read(self)
        ModuleType.__setattr__(self, name, value)

    def __delattr__(self, name):
        _read(self)
        ModuleType.__delattr__(self, name)


def _read(module):
    with _reading:   # others wait for the whole module; the module itself may look at its own names
        spec = module.__spec__
        if type(module) is not _Later or spec.loader_state == 'reading':
            return
        spec.loader_state = 'reading'
        try:
            spec.loader.exec_module(module)
        except BaseException:
            spec.loader_state = None
            raise
        object.__setattr__(module, '__class__', ModuleType)
        spec.loader_state = None
    _tell(spec.name)


def _tell(name):
    then = _waiting.pop(name, None)
    if then is not None:
        then()


class _PutOff(Loader):
    def __init__(self, loader):
        self.loader = loader

    def create_module(self, spec):
        return self.loader.create_module(spec)

    def exec_module(self, module):
        module.__spec__.loader = module.__loader__ = self.loader
        module.__class__ = _Later


class _Finder:
    def __init__(self, names):
        self.names = frozenset(names)

    def find_spec(self, name, path=None, target=None):
        if name not in self.names:
            return None
        spec = PathFinder.find_spec(name, path, target)
        if spec is not None and spec.loader is not None:
            spec.loader = _PutOff(spec.loader)
        return spec


def was_read(name):
    """Whether the module did anything yet that has to be ended."""
    return name in sys.modules and type(sys.modules[name]) is not _Later


def when_read(name, then):
    """Call `then` once the module is read, which can be now. A later call takes the place of an earlier one."""
    _waiting[name] = then
    if was_read(name):
        _tell(name)


def later(*names):
    """Call before anything imports these."""
    sys.meta_path.insert(0, _Finder(names))
