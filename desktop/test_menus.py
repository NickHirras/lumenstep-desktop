# SPDX-License-Identifier: GPL-2.0-or-later
"""The panel's menu follows an X11 program that publishes it late. Needs a display such as Xvfb and a session bus."""
import os
from pathlib import Path
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from gi.repository import GLib
from Xlib import X, Xatom, display

import menus
import rest


@unittest.skipUnless(os.environ.get('DISPLAY') and os.environ.get('DBUS_SESSION_BUS_ADDRESS'), 'needs a display and a bus')
class LateMenu(unittest.TestCase):
    def test_a_menu_published_after_the_window_is_focused_shows_at_once(self):
        Path(os.environ['XDG_RUNTIME_DIR'], 'lumen-active').write_bytes(b'x11\0')
        x = display.Display()
        self.addCleanup(x.close)
        window = x.screen().root.create_window(0, 0, 50, 50, 0, X.CopyFromParent)
        window.set_wm_class('paint', 'Paint')
        x.screen().root.change_property(x.intern_atom('_NET_ACTIVE_WINDOW'), Xatom.WINDOW, 32, [window.id])
        x.sync()
        shown = []
        menu = menus.GlobalMenu({})
        self.assertIsNotNone(menu.monitor)
        rest._seconds.checks.clear()  # Only what X says may bring it here.
        self.addCleanup(menu.x.close) if menu.x else None
        menu.add_listener(lambda active, _generation: shown.append(active))
        menu.refresh()
        self.assertEqual(shown[-1][1:], ('Paint', 'local'))
        for name, value in (('UNIQUE_BUS_NAME', b':1.7'), ('MENUBAR_OBJECT_PATH', b'/org/paint/menu')):
            window.change_property(x.intern_atom('_GTK_' + name), x.intern_atom('UTF8_STRING'), 8, value)
        x.sync()
        until = time.monotonic() + 5
        while shown[-1][2] == 'local' and time.monotonic() < until:
            GLib.MainContext.default().iteration(False)
            time.sleep(.005)
        self.assertEqual(shown[-1][2:5], ('GMenu', ':1.7', '/org/paint/menu'))


if __name__ == '__main__':
    unittest.main()
