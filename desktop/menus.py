# SPDX-License-Identifier: GPL-2.0-or-later
"""Import the focused Wayland or XWayland window's DBusMenu or GTK GMenuModel."""
import os
from gi.repository import Gio, GLib

from registrar import Registrar
import rest


class GlobalMenu:
    borrowed_focus = None

    def __init__(self, names, resolver=None):
        self.views = []
        self.window_items = None
        self.names = names
        self.resolver = resolver
        self.x = self.watched = None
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
            rest.every_second(self.refresh)
        else:
            GLib.timeout_add(250, self.refresh)

    def add_listener(self, callback):
        if callback not in self.listeners:
            self.listeners.append(callback)

    def remove_listener(self, callback):
        if callback in self.listeners:
            self.listeners.remove(callback)

    def focus_changed(self, monitor, file, other, event):
        if file.get_path() == self.snapshot:
            rest.stir()
            self.refresh()

    def connect_x(self):
        from Xlib import X, display
        self.x = display.Display()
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
            source = self.registrar.wayland_menu(int(pid), surface) if pid.isdecimal() else None
            if source:
                return (surface, name, 'DBusMenu', *source)
            return (surface, name, 'local')
        return self._active_x()

    def _active_x(self):
        # Many sessions never have an XWayland window in front, and this library is read for one.
        from Xlib import X, error
        if self.x is None:
            self.connect_x()
        try:
            return self._read_x(X, error)
        except error.BadWindow:
            return None

    def _read_x(self, X, error):
        prop = self.root.get_full_property(self.atom, X.AnyPropertyType)
        if not prop or not prop.value[0]:
            return None
        xid = int(prop.value[0])
        win = self.x.create_resource_object('window', xid)
        if xid != self.watched:
            # A program can publish its menu some time after its window has the focus.
            self.watched = xid
            win.change_attributes(event_mask=X.PropertyChangeMask, onerror=error.CatchError())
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
        active = self.active()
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
