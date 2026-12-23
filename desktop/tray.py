# SPDX-License-Identifier: GPL-2.0-or-later
"""StatusNotifierWatcher and panel host for the private session bus."""
import gi
gi.require_version('DbusmenuGtk3', '0.4')
from gi.repository import Gio, GLib, Gtk, GdkPixbuf, Gdk, DbusmenuGtk3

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


OWNER_FLAGS = Gio.BusNameOwnerFlags.ALLOW_REPLACEMENT | Gio.BusNameOwnerFlags.REPLACE


class Tray:
    def __init__(self, settings):
        self.settings = settings
        self.boxes = []
        self.items = {}
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.bus.register_object(PATH, SPEC.interfaces[0], self.register, self.prop, None)
        self._watcher_id = Gio.bus_own_name_on_connection(
            self.bus, WATCHER, OWNER_FLAGS, self._on_watcher_acquired, None)
        self._host_id = Gio.bus_own_name_on_connection(
            self.bus, 'org.kde.StatusNotifierHost.lumenstep', OWNER_FLAGS, None, None)

    def attach(self, bar):
        box = Gtk.Box()
        self.boxes.append(box)
        box.connect('destroy', lambda b: self.boxes.remove(b))
        bar.pack_end(box, False, False, 0)
        for item in self.items.values():
            item.attach(box)
            item.refresh()
        return box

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
            self.items[key] = Item(self, name, obj)
            self.change(key, 'Registered')
            print('Registered StatusNotifierItem', key)
        reply.return_value(None)

    def remove(self, item):
        key = item.name + item.path
        if self.items.get(key) is item:
            del self.items[key]
            Gio.bus_unwatch_name(item.watch)
            self.bus.signal_unsubscribe(item.sub)
            if self.settings.network_applet is item:
                self.settings.set_network_applet(None)
            if item.menu and item.menu.get_attach_widget():
                item.menu.detach()
            for button in list(item.buttons):
                button.destroy()
            self.change(key, 'Unregistered')


class Item:
    def __init__(self, tray, name, path):
        self.tray, self.name, self.path = tray, name, path
        self.buttons = []
        for box in tray.boxes:
            self.attach(box)
        self.menu = None
        self.only_menu = False
        self.watch = Gio.bus_watch_name_on_connection(tray.bus, name, Gio.BusNameWatcherFlags.NONE,
                        self.refresh, lambda *_: tray.remove(self))
        self.sub = tray.bus.signal_subscribe(name, None, None, path, None,
                        Gio.DBusSignalFlags.NONE, self.refresh)

    def attach(self, box):
        button = Gtk.Button()
        button.set_no_show_all(True)
        button.connect('clicked', lambda b: self.activate(1, b))
        button.connect('button-press-event', self.press)
        button.connect('scroll-event', self.scroll)
        button.add_events(Gdk.EventMask.SCROLL_MASK)
        box.pack_start(button, False, False, 0)
        self.buttons.append(button)
        button.connect('destroy', lambda b: self.buttons.remove(b))

    def refresh(self, *_):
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
        if menu != getattr(self, 'menu_path', None):
            self.menu_path = menu
            self.menu = DbusmenuGtk3.Menu.new(self.name, menu) if menu and menu != '/' else None
        prefix = 'AttentionIcon' if status == 'NeedsAttention' else 'Icon'
        icon = props.get(prefix+'Name') or props.get('IconName')
        if self.path == '/org/ayatana/NotificationItem/nm_applet':
            # Keep one stable button and its address tooltip as the applet
            # starts, changes connections or disappears.
            if status != 'Passive' and self.menu:
                self.tray.settings.set_network_applet(self, network_symbol(icon))
                for button in self.buttons:
                    button.hide()
                return
            if self.tray.settings.network_applet is self:
                self.tray.settings.set_network_applet(None)
            if status == 'Passive':
                for button in self.buttons:
                    button.hide()
                return
        for button in self.buttons:
            self.update_button(button, icon, props, prefix, status)

    def update_button(self, button, icon, props, prefix, status):
        image = Gtk.Image()
        if icon and Gtk.IconTheme.get_default().has_icon(icon):
            image.set_from_icon_name(icon, Gtk.IconSize.MENU)
            image.set_pixel_size(18)
        else:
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
                image.set_from_pixbuf(pix.scale_simple(18, 18, GdkPixbuf.InterpType.BILINEAR))
            else:
                image.set_from_icon_name('application-x-executable-symbolic', Gtk.IconSize.MENU)
        button.set_image(image)
        image.show()
        button.set_tooltip_text(props.get('Title') or props.get('Id') or self.name)
        button.set_visible(status != 'Passive')

    def send(self, method, args):
        self.tray.bus.call(self.name, self.path, ITEM, method, args, None,
                           Gio.DBusCallFlags.NO_AUTO_START, 2000, None, None)

    def activate(self, button, anchor=None, event=None):
        if self.menu and (self.tray.settings.network_applet is self or self.only_menu or button == 3):
            if self.menu.get_attach_widget() != anchor:
                if self.menu.get_attach_widget():
                    self.menu.detach()
                self.menu.attach_to_widget(anchor, None)
            self.menu.show_all()
            self.menu.popup_at_widget(anchor, Gdk.Gravity.SOUTH_EAST, Gdk.Gravity.NORTH_EAST, event)
        else:
            self.send({1:'Activate', 2:'SecondaryActivate', 3:'ContextMenu'}[button],
                      GLib.Variant('(ii)', (0, 0)))

    def press(self, widget, event):
        if event.button in (2, 3):
            self.activate(event.button, widget)
            return True
        return False

    def scroll(self, widget, event):
        up = event.direction == Gdk.ScrollDirection.UP
        self.send('Scroll', GLib.Variant('(is)', (120 if up else -120, 'vertical')))
        return True
