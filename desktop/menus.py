# SPDX-License-Identifier: GPL-2.0-or-later
"""Import the focused Wayland or XWayland window's DBusMenu or GTK GMenuModel."""
import os
import gi
gi.require_version('DbusmenuGtk3', '0.4')
from gi.repository import DbusmenuGtk3, Gio, GLib, Gtk
from Xlib import X, display, error

from registrar import Registrar
from native_panel import is_application_menu


class GlobalMenu:
    borrowed_focus = None

    def __init__(self, names, resolver=None):
        self.views = []
        self.window_items = None
        self.names = names
        self.resolver = resolver
        self.x = None
        self.snapshot = os.path.join(os.environ['XDG_RUNTIME_DIR'], 'lumen-active')
        runtime = Gio.File.new_for_path(os.environ['XDG_RUNTIME_DIR'])
        try:
            self.monitor = runtime.monitor_directory(Gio.FileMonitorFlags.NONE, None)
            self.monitor.connect('changed', self.focus_changed)
        except GLib.Error as exc:
            # The per-user inotify quota can be exhausted by other sessions.
            # The periodic refresh below still picks up changes in focus.
            print('Using periodic menu refresh:', exc.message)
            self.monitor = None
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.current = None
        self.generation = 0
        self.listeners = []
        self.registrar = Registrar(self.bus, self.refresh)
        # The compositor atomically publishes Wayland focus and menu changes.
        # Keep a coalesced backstop for lost events and poll faster without a watch.
        if self.monitor:
            self._poll = GLib.timeout_add_seconds(1, self.refresh)
        else:
            self._poll = GLib.timeout_add(250, self.refresh)

    def add_listener(self, callback):
        if callback not in self.listeners:
            self.listeners.append(callback)

    def remove_listener(self, callback):
        if callback in self.listeners:
            self.listeners.remove(callback)

    def focus_changed(self, monitor, file, other, event):
        if file.get_path() == self.snapshot:
            self.refresh()

    def connect_x(self):
        self.x = display.Display()
        # X11 clients can publish menu properties after the first focus event.
        if self.monitor:
            GLib.source_remove(self._poll)
            self._poll = GLib.timeout_add(250, self.refresh)
        self.root = self.x.screen().root
        self.atom = self.x.intern_atom('_NET_ACTIVE_WINDOW')
        self.root.change_attributes(event_mask=X.PropertyChangeMask)
        GLib.io_add_watch(self.x.fileno(), GLib.IO_IN, self.events)

    def events(self, *_):
        while self.x.pending_events():
            self.x.next_event()
        return self.refresh()

    def active(self):
        try:
            with open(self.snapshot, 'rb') as f:
                fields = f.read().decode('utf-8', 'replace').split('\0')
        except FileNotFoundError:
            return None
        if fields[0] != 'x11':
            if len(fields) not in (3, 9) or not fields[0].startswith('wl-'):
                return None
            surface, identity = fields[:2]
            if identity == 'LumenActions':
                return ('LUMEN_ACTIONS_BORROW',)
            name = self.names.get(identity)
            if not name and self.resolver is not None:
                name = self.resolver.display_name(identity)
            if not name:
                name = identity.split('.')[-1][:32] or 'Application'
            if len(fields) == 9:
                kind, bus, path, menu, app, window = fields[2:8]
                if kind == 'DBusMenu' and Gio.dbus_is_name(bus) and GLib.Variant.is_object_path(path):
                    return (surface, name, kind, bus, path)
                if kind == 'GMenu' and Gio.dbus_is_unique_name(bus) and (path or menu):
                    return (surface, name, kind, bus, path, menu, app, window)
            # Prefer the compositor's surface binding. Only use a process
            # fallback when the D-Bus daemon confirms one unambiguous menu.
            pid = surface.split('-')[1]
            source = self.registrar.wayland_menu(int(pid)) if pid.isdecimal() else None
            if source:
                return (surface, name, 'DBusMenu', *source)
            return (surface, name, 'local')
        if self.x is None:
            self.connect_x()
        prop = self.root.get_full_property(self.atom, X.AnyPropertyType)
        if not prop or not prop.value[0]:
            return None
        xid = int(prop.value[0])
        win = self.x.create_resource_object('window', xid)
        identity = (win.get_wm_class() or ('', ''))[0]
        name = self.names.get(identity, identity.capitalize())
        if xid in self.registrar.entries:
            return (xid, name, 'DBusMenu', *self.registrar.entries[xid])

        def read(key):
            p = win.get_full_property(self.x.intern_atom('_GTK_'+key), X.AnyPropertyType)
            return p.value.decode('utf-8', 'replace').rstrip('\0') if p and p.format == 8 else ''

        bus = read('UNIQUE_BUS_NAME')
        if bus and Gio.dbus_is_unique_name(bus):
            path = read('MENUBAR_OBJECT_PATH')
            app_menu = read('APP_MENU_OBJECT_PATH')
            if path or app_menu:
                return (xid, name, 'GMenu', bus, path, app_menu,
                        read('APPLICATION_OBJECT_PATH'), read('WINDOW_OBJECT_PATH'))
        return (xid, name, 'local')

    def refresh(self):
        try:
            active = self.active()
        except error.BadWindow:
            active = None
        if active == ('LUMEN_ACTIONS_BORROW',) and self.current is not None:
            return True
        if active == ('LUMEN_ACTIONS_BORROW',):
            active = None
        # A keyboard-interactive panel layer temporarily clears toplevel
        # focus. Preserve the existing command owner until focus returns.
        if active is None and self.borrowed_focus and self.borrowed_focus():
            return True
        if active == self.current:
            return True
        self.generation += 1
        self.current = active
        for view in self.views:
            view.present(active)
        for listener in list(self.listeners):
            listener(active, self.generation)
        return True

    def attach(self, box):
        view = MenuView(box, self.bus)
        view.owner = self
        self.views.append(view)
        def detach(*_):
            self.views.remove(view)
            view.present(None)
        box.connect('destroy', detach)
        view.present(self.current)


class MenuView:
    """GTK menu items belong to one parent. Share focus tracking and registration."""
    def __init__(self, box, bus):
        self.box, self.bus = box, bus
        self.client = self.menu_root = None

    def present(self, active):
        self.current = active
        self.label(active[1] if active else 'LumenStep')
        if self.client:
            self.client.disconnect_by_func(self.changed)
        if self.menu_root:
            self.menu_root.disconnect_by_func(self.structure_changed)
        for child in self.box.get_children():
            self.box.remove(child)
        # The root's signal handlers refer to the D-Bus client during teardown.
        # Release it while the client is still alive, including on rapid app switches.
        self.menu_root = None
        self.client = None
        if not active:
            return True
        xid, name, kind, *source = active
        if 'LUMEN_SESSION_TEST' in os.environ:
            print('Active menu', name, kind, xid)
        self.bar = Gtk.MenuBar()
        self.box.pack_start(self.bar, False, False, 0)
        self.bar.show()
        if kind == 'DBusMenu':
            self.client = DbusmenuGtk3.Client.new(*source)
            self.client.set_accel_group(Gtk.AccelGroup())
            self.client.connect('root-changed', self.changed)
            self.changed(self.client)
        else:
            if kind == 'GMenu':
                self.gtk_model(*source)
        return True

    def label(self, name):
        # While a client is connecting, its name is part of the system
        # button. Split it out only when the app exports a usable menu.
        button = self.box.system_button
        button.set_label('✦  ' + name if name else '✦')
        description = 'LumenStep system menu'
        if name and name != 'LumenStep':
            description += ', ' + name
        button.get_accessible().set_name(description)

    def changed(self, client, *_):
        if client == self.client:
            GLib.idle_add(self.populate, client)

    def structure_changed(self, root, *_):
        if root == self.menu_root:
            self.changed(self.client)

    def populate(self, client):
        if client != self.client:
            return False
        root = client.get_root()
        if root is None:
            return False
        if self.menu_root != root:
            self.menu_root = root
            for signal in ('child-added', 'child-removed', 'child-moved'):
                root.connect(signal, self.structure_changed)
        children = root.get_children()
        if not children:
            for old in self.bar.get_children():
                self.bar.remove(old)
            self.label(self.current[1])
            return False
        items = [client.menuitem_get(child) for child in children]
        if not all(items):
            GLib.timeout_add(80, self.populate, client)
            return False
        for old in self.bar.get_children():
            self.bar.remove(old)
        name = self.current[1]
        self.label(name)
        first = True
        for item in items:
            if first and is_application_menu(name, (item.get_label() or '').replace('_','')):
                if not item.get_sensitive():
                    continue
                item.set_label(name)
                item.set_name('active-app')
                self.label('')
            first = False
            submenu = item.get_submenu()
            if (self.current[-1] == '/org/lumenstep/MenuBar' and submenu
                    and (item.get_label() or '').replace('_', '') == 'Window'
                    and not hasattr(submenu, 'lumen_rows')):
                submenu.lumen_rows = []
                submenu.connect('show', self.append_windows)
            item.set_reserve_indicator(False)
            self.bar.append(item)
            item.show()
        if 'LUMEN_SESSION_TEST' in os.environ:
            print('Menu items', name, [child.get_label() for child in self.bar.get_children()])
        return False

    def append_windows(self, menu):
        for row in menu.lumen_rows:
            row.destroy()
        menu.lumen_rows = []
        if self.current and self.owner.window_items:
            choices = self.owner.window_items(self.current[1])
            if choices:
                menu.lumen_rows.append(Gtk.SeparatorMenuItem())
            for _, title, action in choices:
                row = Gtk.MenuItem(label=title)
                row.connect('activate', lambda _, fn=action: fn())
                menu.lumen_rows.append(row)
            for row in menu.lumen_rows:
                menu.append(row)
                row.show()

    def gtk_model(self, bus, path, app_menu, app, window):
        model = Gio.Menu()
        if app_menu and GLib.Variant.is_object_path(app_menu):
            self.label('')
            model.append_submenu(self.current[1].replace('_', '__'), Gio.DBusMenuModel.get(self.bus, bus, app_menu))
        if path and GLib.Variant.is_object_path(path):
            model.append_section(None, Gio.DBusMenuModel.get(self.bus, bus, path))
        for prefix, obj in [('app', app), ('win', window)]:
            if obj and GLib.Variant.is_object_path(obj):
                self.bar.insert_action_group(prefix, Gio.DBusActionGroup.get(self.bus, bus, obj))
        self.bar.bind_model(model, None, False)
        if app_menu and self.bar.get_children():
            self.bar.get_children()[0].set_name('active-app')
