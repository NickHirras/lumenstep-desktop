# SPDX-License-Identifier: GPL-2.0-or-later
"""StatusNotifierWatcher and panel host for the private session bus."""
from dataclasses import dataclass
import os

from gi.repository import Gio, GLib, Gtk, GdkPixbuf
from notifications import clean


@dataclass(frozen=True)
class Indicator:
    title: str
    icon: str
    pixbuf: GdkPixbuf.Pixbuf | None = None


WATCHER = 'org.kde.StatusNotifierWatcher'
ITEM = 'org.kde.StatusNotifierItem'
PATH = '/StatusNotifierWatcher'
SPEC = Gio.DBusNodeInfo.new_for_xml('''
<node><interface name="org.kde.StatusNotifierWatcher">
  <method name="RegisterStatusNotifierItem"><arg type="s" direction="in"/></method>
  <method name="RegisterStatusNotifierHost"><arg type="s" direction="in"/></method>
  <property name="RegisteredStatusNotifierItems" type="as" access="read"/>
  <property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
  <property name="ProtocolVersion" type="i" access="read"/>
  <signal name="StatusNotifierItemRegistered"><arg type="s"/></signal>
  <signal name="StatusNotifierItemUnregistered"><arg type="s"/></signal>
  <signal name="StatusNotifierHostRegistered"/>
</interface></node>''')


def network_symbol(icon):
    """Normalize NetworkManager's legacy Hicolor names to panel symbols."""
    name = (icon or '').removesuffix('-symbolic')
    levels = {'00':'none', '25':'weak', '50':'ok', '75':'good', '100':'excellent'}
    level = levels.get(name.removeprefix('nm-signal-'))
    if level and name.startswith('nm-signal-'):
        return 'network-wireless-signal-' + level
    if name.startswith('nm-stage'):
        return 'network-wireless-acquiring'
    if name.startswith('nm-vpn-connecting'):
        return 'network-vpn-acquiring'
    if name.startswith('network-'):
        return name
    return {'nm-device-wired':'network-wired', 'nm-device-wireless':'network-wireless-connected',
            'nm-device-wwan':'network-cellular-connected', 'nm-no-connection':'network-offline',
            'nm-vpn-active-lock':'network-vpn'}.get(name)


# Any program may register items and change them as often as it likes. Bound
# what one can take of the panel and of the shell's time.
MAX_ITEMS, MAX_PER_PROGRAM, TITLE_LENGTH, REFRESH_MS = 64, 16, 120, 100

# The one item that stands in for the panel's own Network menu, and the program
# that may offer it. Any program can choose the path, so the process decides.
NETWORK_PATH, NETWORK_PROGRAM = '/org/ayatana/NotificationItem/nm_applet', '/usr/bin/nm-applet'

OWNER_FLAGS = Gio.BusNameOwnerFlags.ALLOW_REPLACEMENT | Gio.BusNameOwnerFlags.REPLACE


class Tray:
    def __init__(self, settings):
        self.settings = settings
        self.items = {}
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.bus.register_object(PATH, SPEC.interfaces[0], self.register, self.prop, None)
        self._watcher_id = Gio.bus_own_name_on_connection(
            self.bus, WATCHER, OWNER_FLAGS, self._on_watcher_acquired, None)
        self._host_id = Gio.bus_own_name_on_connection(
            self.bus, 'org.kde.StatusNotifierHost.lumenstep', OWNER_FLAGS, None, None)

    def _on_watcher_acquired(self, bus, _name):
        try:
            bus.emit_signal(None, PATH, WATCHER, 'StatusNotifierHostRegistered', None)
        except GLib.Error:
            pass

    def prop(self, bus, sender, path, interface, name):
        if name == 'RegisteredStatusNotifierItems':
            return GLib.Variant('as', list(self.items))
        if name == 'ProtocolVersion':
            return GLib.Variant('i', 0)
        return GLib.Variant('b', True)

    def change(self, key, event):
        self.bus.emit_signal(None, PATH, WATCHER, 'StatusNotifierItem'+event,
                             GLib.Variant('(s)', (key,)))
        props = {'RegisteredStatusNotifierItems': GLib.Variant('as', list(self.items))}
        self.bus.emit_signal(None, PATH, 'org.freedesktop.DBus.Properties', 'PropertiesChanged',
                             GLib.Variant('(sa{sv}as)', (WATCHER, props, [])))

    def register(self, bus, sender, path, interface, method, params, reply):
        if method == 'RegisterStatusNotifierHost':
            reply.return_value(None)
            bus.emit_signal(None, PATH, WATCHER, 'StatusNotifierHostRegistered', None)
            return
        value, = params.unpack()
        name, obj = (sender, value) if value.startswith('/') else (value, '/StatusNotifierItem')
        if not Gio.dbus_is_name(name) or not GLib.Variant.is_object_path(obj):
            reply.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs', 'Invalid tray item')
            return
        key = name + obj
        if key not in self.items:
            if (len(self.items) >= MAX_ITEMS or
                    sum(item.sender == sender for item in self.items.values()) >= MAX_PER_PROGRAM):
                reply.return_dbus_error('org.freedesktop.DBus.Error.LimitsExceeded', 'Too many tray items')
                return
            self.items[key] = Item(self, name, obj, sender)
            self.change(key, 'Registered')
            print('Registered StatusNotifierItem', key)
        reply.return_value(None)

    def remove(self, item):
        key = item.name + item.path
        if self.items.get(key) is item:
            del self.items[key]
            Gio.bus_unwatch_name(item.watch)
            self.bus.signal_unsubscribe(item.sub)
            item.stop()
            if self.settings.network_applet is item:
                self.settings.set_network_applet(None)
            self.change(key, 'Unregistered')


class Item:
    def __init__(self, tray, name, path, sender=None):
        self.tray, self.name, self.path, self.sender = tray, name, path, sender
        self.timer, self.again = 0, False
        self.indicator = None
        self.menu_path = None
        self.only_menu = False
        self.network = None if path == NETWORK_PATH and name.startswith(':') else False
        self.watch = Gio.bus_watch_name_on_connection(tray.bus, name, Gio.BusNameWatcherFlags.NONE,
                        self.refresh, lambda *_: tray.remove(self))
        self.sub = tray.bus.signal_subscribe(name, None, None, path, None,
                        Gio.DBusSignalFlags.NONE, self.refresh)
        if self.network is None:
            tray.bus.call('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
                          'GetConnectionUnixProcessID', GLib.Variant('(s)', (name,)), None,
                          Gio.DBusCallFlags.NONE, 2000, None, self.identified)

    def identified(self, bus, result):
        """Compare the files, not their names: a sandbox can give its own program any path."""
        try:
            pid, = bus.call_finish(result).unpack()
            self.network = os.path.samefile(f'/proc/{pid}/exe', NETWORK_PROGRAM)
        except (GLib.Error, OSError):
            self.network = False
        if self.tray.items.get(self.name + self.path) is self:
            self.refresh()

    def refresh(self, *_):
        """Read it now, and then at most once in every REFRESH_MS however often it changes."""
        if self.timer:
            self.again = True
            return
        self.timer = GLib.timeout_add(REFRESH_MS, self.settled)
        self.read()

    def settled(self):
        self.timer = 0
        if self.again:
            self.again = False
            self.refresh()
        return False

    def stop(self):
        if self.timer:
            GLib.source_remove(self.timer)
            self.timer = 0

    def read(self):
        self.tray.bus.call(self.name, self.path, 'org.freedesktop.DBus.Properties', 'GetAll',
            GLib.Variant('(s)', (ITEM,)), None, Gio.DBusCallFlags.NO_AUTO_START, 2000, None, self.update)

    def update(self, bus, result):
        try:
            props, = bus.call_finish(result).unpack()
        except GLib.Error:
            return
        if self.tray.items.get(self.name + self.path) is not self:
            return
        status = props.get('Status')
        self.only_menu = props.get('ItemIsMenu', False) or self.path.startswith('/org/ayatana/')
        menu = props.get('Menu')
        self.menu_path = menu if menu and menu != '/' else None
        prefix = 'AttentionIcon' if status == 'NeedsAttention' else 'Icon'
        icon = props.get(prefix+'Name') or props.get('IconName')
        self.indicator = None
        if self.network is None:
            return  # Read again as soon as the program is known.
        if self.network:
            if status != 'Passive' and self.menu_path:
                self.tray.settings.set_network_applet(self, network_symbol(icon))
                return
            if self.tray.settings.network_applet is self:
                self.tray.settings.set_network_applet(None)
        if status == 'Passive':
            return
        pixbuf = None
        if not icon or not Gtk.IconTheme.get_default().has_icon(icon):
            icon = 'application-x-executable-symbolic'
            # StatusNotifier pixmaps are network-order ARGB, GdkPixbuf expects RGBA.
            choices = [p for p in props.get(prefix+'Pixmap') or props.get('IconPixmap', [])
                       if 0 < p[0] <= 512 and 0 < p[1] <= 512 and len(p[2]) == 4*p[0]*p[1]]
            if choices:
                w, h, data = min(choices, key=lambda p: abs(p[0]-18))
                rgba = bytearray(data)
                rgba[0::4], rgba[1::4], rgba[2::4], rgba[3::4] = (
                    rgba[1::4], rgba[2::4], rgba[3::4], rgba[0::4])
                pix = GdkPixbuf.Pixbuf.new_from_bytes(GLib.Bytes.new(bytes(rgba)),
                    GdkPixbuf.Colorspace.RGB, True, 8, w, h, w*4)
                pixbuf = pix.scale_simple(18, 18, GdkPixbuf.InterpType.BILINEAR)
        title = clean(str(props.get('Title') or props.get('Id') or self.name), TITLE_LENGTH)
        self.indicator = Indicator(title, icon, pixbuf)

    def send(self, method, args):
        self.tray.bus.call(self.name, self.path, ITEM, method, args, None,
                           Gio.DBusCallFlags.NO_AUTO_START, 2000, None, None)

    def activate(self, button):
        self.send({1: 'Activate', 2: 'SecondaryActivate', 3: 'ContextMenu'}[button],
                  GLib.Variant('(ii)', (0, 0)))
