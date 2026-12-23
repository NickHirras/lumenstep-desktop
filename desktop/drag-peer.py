# SPDX-License-Identifier: GPL-2.0-or-later
"""Independent GTK Wayland client for the headless drag and drop test."""
import gi
import sys
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gtk, Gdk, GtkLayerShell as Layer

win = Gtk.Window()
Layer.init_for_window(win)
Layer.set_layer(win, Layer.Layer.TOP)
Layer.set_anchor(win, Layer.Edge.LEFT, True)
Layer.set_margin(win, Layer.Edge.LEFT, 12)
box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
win.add(box)
targets = [Gtk.TargetEntry.new(mime, 0, i) for i,mime in enumerate(
    ['text/uri-list', 'text/plain;charset=utf-8', 'application/x-test-unsupported'])]
cases = [
    (0, '# files\r\nfile:///tmp/Caf%C3%A9%20Kit.deb\r\nfile:///tmp/FieldNotes.rtf\r\n'),
    (1, 'Blue hour — été'),
    (0, 'file://other.invalid/tmp/untrusted.deb\r\n'),
    (2, 'unknown')
]
if len(sys.argv) == 2:
    cases[0] = (0, sys.argv[1] + '\r\n')

def send(widget, context, data, info, time, payload):
    data.set(data.get_target(), 8, payload.encode())

def receive(widget, context, x, y, data, info, time):
    print('GTK received', data.get_data().decode().strip(), flush=True)
    Gtk.drag_finish(context, True, False, time)

for i,(kind, payload) in enumerate(cases):
    item = Gtk.EventBox()
    item.add(Gtk.Label(label=['Files', 'Text', 'Remote URI', 'Unsupported'][i]))
    item.set_size_request(200, 80)
    item.drag_source_set(Gdk.ModifierType.BUTTON1_MASK, [targets[kind]], Gdk.DragAction.COPY)
    item.connect('drag-data-get', send, payload)
    box.pack_start(item, True, True, 0)
dest = Gtk.Label(label='GTK Drop')
dest.set_size_request(200, 80)
dest.drag_dest_set(Gtk.DestDefaults.ALL, targets[:2], Gdk.DragAction.COPY)
dest.connect('drag-data-received', receive)
box.pack_start(dest, True, True, 0)
win.show_all()
Gtk.main()
