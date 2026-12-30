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


# Electron registers a number of its own for each Wayland window where the X11
# window would go, so only the process says whose menu it is. A command acts on
# whichever of its windows has the focus, not on the one the menu came from.
ELECTRON = '/com/canonical/menu/'
QT = '/MenuBar/'
# Where desktop/LumenMenus.m puts the menu of an app that has it.
LUMEN = '/org/lumenstep/MenuBar'

OWNER_FLAGS = Gio.BusNameOwnerFlags.ALLOW_REPLACEMENT | Gio.BusNameOwnerFlags.REPLACE


def look_again(bus, name, item):
    """Have a LumenStep app validate one of its menus, 0 for all. What changed comes as the menu's own signals.

    Not through Dbusmenu's client, which still sends it after the client is gone.
    """
    bus.call(name, LUMEN, 'com.canonical.dbusmenu', 'AboutToShow', GLib.Variant('(i)', (item,)), None,
             Gio.DBusCallFlags.NO_AUTO_START, 1000, None, None)


def shape(item):
    """What a menu offers, without what changes as it is used."""
    _, properties, children = item
    return (tuple(str(properties.get(name)) for name in ('label', 'type', 'visible', 'shortcut', 'toggle-type')),
            tuple(map(shape, children)))


class Registrar:
    def __init__(self, bus, changed):
        self.bus = bus
        self.entries = {}
        # Qt's GTK platform theme and Electron export process-local window
        # numbers on Wayland. Different clients can both register window 1.
        self.local_windows = {}
        self.compared = self.alike = None
        self.changed = changed
        bus.register_object(PATH, INTERFACE.interfaces[0], self.call, None, None)
        bus.signal_subscribe('org.freedesktop.DBus', 'org.freedesktop.DBus',
            'NameOwnerChanged', '/org/freedesktop/DBus', None, Gio.DBusSignalFlags.NONE, self.owner)
        self._name_id = Gio.bus_own_name_on_connection(bus, NAME, OWNER_FLAGS, None, None)

    def wayland_menu(self, pid, surface=None):
        """The one menu a process can mean. Electron gives each window a copy of the application's."""
        menus = sorted({(owner, path) for (owner, _), (process, path) in self.local_windows.items()
                        if process == pid})
        if len(menus) < 2:
            return menus[0] if menus else None
        if not all(path.startswith(ELECTRON) for _, path in menus):
            return None
        if self.compared != (surface, menus):
            # Again with each window that gets the focus: a window can take a menu of its own.
            self.compared = surface, menus
            self.compare(menus)
        return menus[0] if self.alike == menus else None

    def compare(self, menus):
        """Find out, without waiting, whether these menus offer the same commands."""
        run, shapes = self.compared, {}

        def ask(menu, method, args, reply, done):
            def answered(bus, result):
                if self.compared is not run:
                    return
                try:
                    value = bus.call_finish(result).unpack()
                except GLib.Error:
                    self.compared = None  # The next refresh asks again.
                    return
                done(menu, value)
            self.bus.call(*menu, 'com.canonical.dbusmenu', method, args, GLib.VariantType.new(reply),
                          Gio.DBusCallFlags.NONE, 2000, None, answered)

        def layout(menu, depth, done):
            ask(menu, 'GetLayout', GLib.Variant('(iias)', (0, depth, [])), '(u(ia{sv}av))', done)

        # Electron fills in a menu when it is about to show.
        def titles(menu, value):
            ask(menu, 'AboutToShowGroup', GLib.Variant('(ai)', ([item[0] for item in value[1][2]],)), '(aiai)',
                lambda menu, _: layout(menu, 2, commands))

        def commands(menu, value):
            shapes[menu] = shape(value[1])
            if len(shapes) == len(menus):
                self.alike = menus if len(set(shapes.values())) == 1 else None
                self.changed()

        for menu in menus:
            layout(menu, 1, titles)

    def identified(self, bus, result, key):
        try:
            pid, = bus.call_finish(result).unpack()
        except GLib.Error:
            self.local_windows.pop(key, None)
            return
        if key in self.local_windows:  # The window or its program can be gone by now.
            self.local_windows[key] = (pid, self.local_windows[key][1])
            self.changed()

    def owner(self, bus, sender, path, interface, signal, args):
        name, previous, new = args.unpack()
        if name.startswith(':') and not new:
            for key in list(self.local_windows):
                if key[0] == previous:
                    del self.local_windows[key]
                    self.changed()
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
            if obj.startswith((QT, ELECTRON)):
                self.local_windows[sender, xid] = (None, obj)
                bus.call('org.freedesktop.DBus', '/org/freedesktop/DBus',
                    'org.freedesktop.DBus', 'GetConnectionUnixProcessID',
                    GLib.Variant('(s)', (sender,)), GLib.VariantType.new('(u)'),
                    Gio.DBusCallFlags.NONE, 500, None, self.identified, (sender, xid))
            if self.entries.get(xid) != (sender, obj):
                self.entries[xid] = (sender, obj)
                bus.emit_signal(None, PATH, NAME, 'WindowRegistered',
                                GLib.Variant('(uso)', (xid, sender, obj)))
                self.changed()
        elif method == 'UnregisterWindow':
            xid, = values
            if self.local_windows.pop((sender, xid), None):
                self.changed()
            if self.entries.get(xid, (None,))[0] == sender:
                self.remove(xid)
        elif method == 'GetMenuForWindow':
            result = GLib.Variant('(so)', self.entries.get(values[0], ('', '/')))
        elif method == 'GetMenus':
            result = GLib.Variant('(a(uso))', ([(xid, *v) for xid, v in self.entries.items()],))
        invocation.return_value(result)
