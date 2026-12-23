# SPDX-License-Identifier: GPL-2.0-or-later
"""GTK system menu star rendering. Run with a disposable display."""
import unittest

import cairo
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import shell
from shell import Gtk, Gdk


@unittest.skipUnless(Gdk.Screen.get_default(), 'requires a GTK display')
class PanelStarTests(unittest.TestCase):
    def test_star_uses_panel_text_even_when_label_hidden(self):
        shell._install_css()
        window = Gtk.OffscreenWindow()
        self.addCleanup(window.destroy)
        bar = Gtk.Box()
        bar.set_name('bar')
        window.add(bar)
        button = shell.LogoButton()
        button.set_name('logo')
        bar.add(button)
        theme = Gtk.CssProvider()
        theme.load_from_data(b'button { color: #1766d8; }')
        button.get_style_context().add_provider(theme, Gtk.STYLE_PROVIDER_PRIORITY_THEME)
        window.show_all()
        for title in ('✦  LumenStep', '✦'):
            with self.subTest(title=title):
                button.set_label(title)
                window.check_resize()
                star = button.star_area
                width, height = star.get_allocated_width(), star.get_allocated_height()
                surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, width, height)
                star.draw(cairo.Context(surface))
                offset = (height // 2) * surface.get_stride() + (width // 2) * 4
                self.assertEqual(bytes(surface.get_data()[offset:offset + 4]), b'\xff' * 4)


if __name__ == "__main__":
    unittest.main()
