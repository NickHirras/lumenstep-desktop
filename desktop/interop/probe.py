# SPDX-License-Identifier: GPL-2.0-or-later
import sys
if sys.argv[1] == 'qt':
    from PyQt6.QtWidgets import QApplication, QWidget
    from PyQt6.QtCore import QTimer
    app = QApplication([])
    w = QWidget()
    def report():
        c = app.palette().window().color()
        w.setWindowTitle(f'Qt {app.styleHints().colorScheme().name} {c.name()}')
    timer = QTimer()
    timer.timeout.connect(report)
    timer.start(200)
    w.show()
    sys.exit(app.exec())
import gi
adw = sys.argv[1] == 'adw'
version = '3.0' if sys.argv[1] == 'gtk' else '4.0'
gi.require_version('Gtk', version)
from gi.repository import Gtk, GLib
if adw:
    gi.require_version('Adw','1')
    from gi.repository import Adw
    Adw.init()
w = Gtk.Window()
if version == '3.0':
    widgets = (Gtk.TreeView(), Gtk.Button(label='Add'))
    box = Gtk.Box()
    w.add(box)
    for widget in widgets:
        box.add(widget)
    w.show_all()


def background(widget):
    c = widget.get_style_context().get_background_color(Gtk.StateFlags.NORMAL)
    return '#%02x%02x%02x' % tuple(round(v*255) for v in (c.red, c.green, c.blue))


def report():
    if adw:
        w.set_title('Adw ' + str(Adw.StyleManager.get_default().get_dark()))
    else:
        theme = Gtk.Settings.get_default().get_property('gtk-theme-name')
        colors = ' '.join(map(background, widgets)) if version == '3.0' else ''
        w.set_title(f'GTK{version[0]} {theme} {colors}')
    return True
GLib.timeout_add(250,report)
w.present()
GLib.MainLoop().run()
