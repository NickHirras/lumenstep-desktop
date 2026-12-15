# SPDX-License-Identifier: GPL-2.0-or-later
"""Session-scoped AppMenu registrar. One D-Bus owner may export many windows."""
from gi.repository import Gio, GLib

NAME = 'com.canonical.AppMenu.Registrar'
PATH = '/com/canonical/AppMenu/Registrar'
INTERFACE = Gio.DBusNodeInfo.new_for_xml('''
<node>
  <interface name="com.canonical.AppMenu.Registrar">
    <method name="RegisterWindow"><arg type="u" direction="in"/><arg type="o" direction="in"/></method>
    <method name="UnregisterWindow"><arg type="u" direction="in"/></method>
    <method name="GetMenuForWindow">
      <arg type="u" direction="in"/><arg type="s" direction="out"/><arg type="o" direction="out"/>
    </method>
    <method name="GetMenus"><arg type="a(uso)" direction="out"/></method>
    <signal name="WindowRegistered"><arg type="u"/><arg type="s"/><arg type="o"/></signal>
    <signal name="WindowUnregistered"><arg type="u"/></signal>
  </interface>
</node>''')


class Registrar:
    def __init__(self, bus, changed):
        self.bus = bus
        self.entries = {}
        self.changed = changed
        bus.register_object(PATH, INTERFACE.interfaces[0], self.call, None, None)
        bus.signal_subscribe('org.freedesktop.DBus', 'org.freedesktop.DBus',
            'NameOwnerChanged', '/org/freedesktop/DBus', None, Gio.DBusSignalFlags.NONE, self.owner)
        Gio.bus_own_name_on_connection(bus, NAME, Gio.BusNameOwnerFlags.NONE, None, None)

    def owner(self, bus, sender, path, interface, signal, args):
        name, previous, new = args.unpack()
        if name.startswith(':') and not new:
            for xid, (owner, _) in list(self.entries.items()):
                if owner == previous:
                    self.remove(xid)

    def remove(self, xid):
        del self.entries[xid]
        self.bus.emit_signal(None, PATH, NAME, 'WindowUnregistered', GLib.Variant('(u)', (xid,)))
        self.changed()

    def call(self, bus, sender, path, interface, method, args, invocation):
        values = args.unpack()
        result = None
        if method == 'RegisterWindow':
            xid, obj = values
            if self.entries.get(xid) != (sender, obj):
                self.entries[xid] = (sender, obj)
                bus.emit_signal(None, PATH, NAME, 'WindowRegistered',
                                GLib.Variant('(uso)', (xid, sender, obj)))
                self.changed()
        elif method == 'UnregisterWindow':
            xid, = values
            if self.entries.get(xid, (None,))[0] == sender:
                self.remove(xid)
        elif method == 'GetMenuForWindow':
            result = GLib.Variant('(so)', self.entries.get(values[0], ('', '/')))
        elif method == 'GetMenus':
            result = GLib.Variant('(a(uso))', ([(xid, *v) for xid, v in self.entries.items()],))
        invocation.return_value(result)
