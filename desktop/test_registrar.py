# SPDX-License-Identifier: GPL-2.0-or-later
"""Whose menu a Wayland window's is, when its program only registers numbers of its own."""
import os
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from gi.repository import GLib

import registrar


def item(number, label, *children, **state):
    return number, dict(label=label, **state), list(children)


def menu(*titles, base=0, **state):
    return item(0, 'Root', *(item(base + i, title, item(base + i + 50, title + ' it', **state))
                             for i, title in enumerate(titles, 1)))


class Bus:
    """Answers as the bus and as the programs on it, when told to."""
    def __init__(self):
        self.pids, self.menus, self.waiting, self.shown = {}, {}, [], []

    def register_object(self, *_):
        pass

    signal_subscribe = emit_signal = register_object

    def call(self, name, path, interface, method, args, reply, flags, timeout, cancel, done, *data):
        def answer():
            if method == 'GetConnectionUnixProcessID':
                return (self.pids[args.unpack()[0]],)
            root = self.menus[name, path]
            if root is None:
                raise GLib.Error('gone')
            if method == 'AboutToShowGroup':
                self.shown.append((name, path, args.unpack()[0]))
                return [], []
            number, properties, children = root
            # Until its titles were about to show, Electron has nothing under them.
            full = args.unpack()[1] == 2 and any(shown[:2] == (name, path) for shown in self.shown)
            return 1, (number, properties, [child if full else (*child[:2], []) for child in children])
        self.waiting.append((done, answer, data))

    def call_finish(self, answer):
        value = answer()
        return SimpleNamespace(unpack=lambda: value)

    def settle(self):
        while self.waiting:
            done, answer, data = self.waiting.pop(0)
            done(self, answer, *data)


class LocalWindows(unittest.TestCase):
    def setUp(self):
        self.bus, self.changes = Bus(), []
        with patch.object(registrar.Gio, 'bus_own_name_on_connection', return_value=1):
            self.registrar = registrar.Registrar(self.bus, lambda: self.changes.append(True))

    def register(self, sender, pid, number, path, root=None):
        self.bus.pids[sender] = pid
        self.bus.menus[sender, path] = root
        self.registrar.call(self.bus, sender, '', '', 'RegisterWindow', GLib.Variant('(uo)', (number, path)),
                            SimpleNamespace(return_value=lambda *_: None))
        self.bus.settle()

    def electron(self, number, root, sender=':1.9', pid=49):
        self.register(sender, pid, number, f'/com/canonical/menu/{number:X}', root)

    def shown(self, surface='wl-49-3', pid=49):
        self.registrar.wayland_menu(pid, surface)
        self.bus.settle()
        return self.registrar.wayland_menu(pid, surface)

    def test_programs_that_both_register_window_one(self):
        self.electron(1, menu('File'))
        self.electron(1, menu('Edit'), sender=':1.12', pid=70)
        self.assertEqual(self.registrar.wayland_menu(49), (':1.9', '/com/canonical/menu/1'))
        self.assertEqual(self.registrar.wayland_menu(70), (':1.12', '/com/canonical/menu/1'))
        self.assertIsNone(self.registrar.wayland_menu(71))
        self.assertFalse(self.bus.shown)

    def test_windows_that_share_the_application_menu(self):
        self.electron(1, menu('File', 'Edit', enabled=True))
        self.electron(12, menu('File', 'Edit', base=200, enabled=False))
        before = len(self.changes)
        self.assertIsNone(self.registrar.wayland_menu(49, 'wl-49-3'))
        self.bus.settle()
        self.assertGreater(len(self.changes), before)
        self.assertEqual(self.registrar.wayland_menu(49, 'wl-49-3'), (':1.9', '/com/canonical/menu/1'))
        self.assertFalse(self.bus.waiting, 'Asked again with nothing new')
        self.assertEqual(sorted(shown[2] for shown in self.bus.shown), [[1, 2], [201, 202]])
        # The other window has the menu at once, while it is looked at again.
        self.assertIsNotNone(self.registrar.wayland_menu(49, 'wl-49-9'))
        self.assertTrue(self.bus.waiting)

    def test_a_window_with_a_menu_of_its_own(self):
        self.electron(1, menu('File'))
        self.electron(2, menu('File'))
        self.assertIsNotNone(self.shown())
        self.bus.menus[':1.9', '/com/canonical/menu/2'] = item(0, 'Root', item(1, 'File', item(51, 'Another')))
        self.assertIsNone(self.shown('wl-49-9'))

    def test_a_menu_that_does_not_answer_is_asked_again(self):
        self.electron(1, menu('File'))
        self.electron(2, None)
        self.assertIsNone(self.registrar.wayland_menu(49, 'wl-49-3'))
        self.bus.settle()
        self.bus.menus[':1.9', '/com/canonical/menu/2'] = menu('File')
        self.assertIsNotNone(self.shown())

    def test_two_qt_windows_stay_ambiguous(self):
        self.register(':1.5', 30, 1, '/MenuBar/1')
        self.assertEqual(self.registrar.wayland_menu(30), (':1.5', '/MenuBar/1'))
        self.register(':1.5', 30, 2, '/MenuBar/2')
        self.assertIsNone(self.registrar.wayland_menu(30, 'wl-30-1'))
        self.assertFalse(self.bus.waiting)


if __name__ == '__main__':
    unittest.main()
