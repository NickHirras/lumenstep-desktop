# SPDX-License-Identifier: GPL-2.0-or-later
"""Focused, paused video fixture. Any transport call here is a test failure."""
import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, GLib, Gtk

player = 'org.mpris.MediaPlayer2.Player'
info = Gio.DBusNodeInfo.new_for_xml(f"""<node><interface name="{player}">
<method name="Pause"/><method name="PlayPause"/>
<property name="PlaybackStatus" type="s" access="read"/>
<property name="CanControl" type="b" access="read"/></interface></node>""")


def command(*args):
    open('/tmp/video-command', 'w').close()
    args[-1].return_value(None)


def prop(bus, sender, path, interface, name):
    return GLib.Variant('s', 'Paused') if name == 'PlaybackStatus' else GLib.Variant('b', True)


bus = Gio.bus_get_sync(Gio.BusType.SESSION)
bus.register_object('/org/mpris/MediaPlayer2', info.interfaces[0], command, prop, None)
Gio.bus_own_name_on_connection(bus, 'org.mpris.MediaPlayer2.AVideo', Gio.BusNameOwnerFlags.NONE, None, None)
window = Gtk.Window(title='Paused Video')
window.show_all()
Gtk.main()
