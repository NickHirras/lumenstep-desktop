# SPDX-License-Identifier: GPL-2.0-or-later
"""Translate the focused client's live menu models into AppKit panel rows."""
from datetime import datetime
import clock_format
import launch_origin
from status_controls import network_rows
from functools import partial
import os

import gi
gi.require_version('Dbusmenu', '0.4')
gi.require_version('Gtk', '3.0')
from gi.repository import Dbusmenu, Gio, GLib, Gtk

from registrar import ELECTRON, LUMEN, look_again


def label(text):
    # Preserve escaped underscores while stripping GTK mnemonics.
    return (text or '').replace('__', '\0').replace('_', '').replace('\0', '_')[:256]


def gtk_item_id(branch, action, target):
    # Actions and the panel import separate copies of the same GMenu. A row
    # can be replaced in place, or several rows can set different radio values.
    return f'{branch}:{hash((action, str(target)))}'


def gtk_shortcuts(groups):
    """Only an application with the GTK accelerator bridge can apply overrides."""
    group = groups.get('app')
    if group and group.has_action('lumen-shortcuts'):
        state = group.get_action_state('lumen-shortcuts')
        if state is not None and state.get_type_string() == '(sa{sas}a{sas})':
            return state.unpack()
    return None


def shortcut(keys):
    names = {
        'Control': 'Ctrl', 'Return': 'Enter', 'space': 'Space',
        'period': '.', 'slash': '/', 'BackSpace': 'Backspace',
        'Escape': 'Esc', 'Page_Up': 'PgUp', 'Page_Down': 'PgDn',
        # Electron names a key by the character it types.
        '\r': 'Enter', '\b': 'Backspace', '\t': 'Tab', '\x1b': 'Esc', '\x7f': 'Delete', ' ': 'Space',
    }
    return '+'.join(names.get(k, k.upper() if len(k) == 1 else k) for k in keys if isinstance(k, str))


class Menu:
    """One imported tree. Keep actions in the service, indexed by opaque IDs."""
    def __init__(self, panel, prefix):
        self.panel = panel
        self.prefix = prefix
        self.client = self.model = self.cache = None
        # Whether a command needs its window to have the focus back.
        self.waits = False
        self.bridged = None        # the bus name of an app that has the menu bridge
        self.groups = {}
        self.connections = []
        self.actions = {}
        self.grabbed = set()
        self.submenus = {}
        self.observed = set()
        self.showing = set()
        self.asking = 0

    def listen(self, obj, *signals):
        for name in signals:
            self.connections.append((obj, obj.connect(name, self.panel.changed)))

    def ask(self):
        """Have a LumenStep app look at the menus on screen again. It does not on its own."""
        self.rows()
        for key in self.showing:
            item = self.actions.get(key)
            if isinstance(item, Dbusmenu.Menuitem):
                look_again(self.panel.global_menu.bus, self.bridged, item.get_id())
        return True

    def show(self, key, shown):
        if shown and self.bridged:
            self.showing.add(key)
            self.asking = self.asking or GLib.timeout_add_seconds(1, self.ask)
        else:
            self.showing.discard(key)
            if not self.showing:
                self.hide()

    def hide(self):
        self.showing.clear()
        if self.asking:
            GLib.source_remove(self.asking)
            self.asking = 0

    def stop(self):
        self.hide()
        for obj, handler in self.connections:
            obj.disconnect(handler)
        self.connections.clear()
        self.actions.clear()
        self.submenus.clear()
        for obj in self.observed:
            obj.disconnect_by_func(self.panel.changed)
        self.observed.clear()
        self.client = self.model = self.cache = None
        self.groups.clear()

    def dbus(self, name, path):
        self.client = Dbusmenu.Client.new(name, path)
        self.waits = path.startswith(ELECTRON)
        self.bridged = name if path == LUMEN else None
        self.listen(self.client, 'root-changed', 'layout-updated')

    def gtk(self, name, path, app_menu, app, window):
        bus = self.panel.global_menu.bus
        self.model = Gio.Menu()
        self.waits = True
        if app_menu and GLib.Variant.is_object_path(app_menu):
            self.model.append_submenu('App', Gio.DBusMenuModel.get(bus, name, app_menu))
        if path and GLib.Variant.is_object_path(path):
            self.model.append_section(None, Gio.DBusMenuModel.get(bus, name, path))
        for key, obj in [('app', app), ('win', window)]:
            if obj and GLib.Variant.is_object_path(obj):
                group = Gio.DBusActionGroup.get(bus, name, obj)
                self.groups[key] = group
                self.listen(group, 'action-added', 'action-removed', 'action-state-changed',
                            'action-enabled-changed')

    def dbus_rows(self, root, depth=0):
        rows = []
        if root is None or depth > 10:
            return rows
        for item in root.get_children():
            if not self.budget:
                break
            self.budget -= 1
            self.watched.add(item)
            if item.property_exist('visible') and not item.property_get_bool('visible'):
                continue
            if item.property_get('type') == 'separator':
                if rows and not rows[-1].get('separator'):
                    rows.append(dict(separator=True))
                continue
            key = f'{self.prefix}:{item.get_id()}'
            row = dict(id=key, title=label(item.property_get('label')),
                       disabled=item.property_exist('enabled') and not item.property_get_bool('enabled'))
            if item.property_get('toggle-type'):
                row['toggle'] = item.property_get('toggle-type')
                row['checked'] = item.property_get_int('toggle-state')
            accel = item.property_get_variant('shortcut')
            if accel is not None and accel.get_type_string() == 'aas' and accel.n_children():
                row['shortcut'] = shortcut(accel.unpack()[0])
            if item.property_get('children-display') == 'submenu' or item.get_children():
                row['children'] = self.dbus_rows(item, depth+1)
            if not row['disabled']:
                self.actions[key] = item
            rows.append(row)
        if rows and rows[-1].get('separator'):
            rows.pop()
        return rows

    def gtk_rows(self, model, path='', depth=0, namespace='', accelerators=None):
        rows = []
        if depth > 10:
            return rows
        self.watched.add(model)
        if depth == 0:
            accelerators = gtk_shortcuts(self.groups)
        for i in range(model.get_n_items()):
            if not self.budget:
                break
            self.budget -= 1
            branch = f'{path}/{i}'

            def attr(name):
                value = model.get_item_attribute_value(i, name, GLib.VariantType('s'))
                return value.unpack() if value is not None else ''

            prefix = attr('action-namespace')
            nested = namespace + (prefix+'.' if prefix else '')
            section = model.get_item_link(i, 'section')
            if section:
                children = self.gtk_rows(section, branch, depth+1, nested, accelerators)
                if children:
                    if rows:
                        rows.append(dict(separator=True))
                    rows.extend(children)
                continue

            action = attr('action')
            target = model.get_item_attribute_value(i, 'target', None)
            key = self.prefix + gtk_item_id(branch, namespace + action, target)
            row = dict(id=key, title=label(attr('label')))
            sub = model.get_item_link(i, 'submenu')
            if sub:
                row['children'] = self.gtk_rows(sub, branch, depth+1, nested, accelerators)
                if attr('submenu-action'):
                    scope, _, name = (namespace + attr('submenu-action')).partition('.')
                    group = self.groups.get(scope)
                    if group and group.has_action(name):
                        self.submenus[key] = partial(group.change_action_state, name)
            if attr('accel'):
                row['shortcut'] = Gtk.accelerator_get_label(*Gtk.accelerator_parse(attr('accel')))
            if action and target is None and accelerators:
                _, defaults, current = accelerators
                keys = current.get(namespace + action, defaults.get(namespace + action))
                if keys is not None:
                    row['shortcut'] = keys[0] if keys else ''
            if action:
                scope, _, name = (namespace + action).partition('.')
                group = self.groups.get(scope)
                missing = not group or not group.has_action(name)
                row['disabled'] = missing or (not group.get_action_enabled(name) and key not in self.grabbed)
                hidden = attr('hidden-when')
                if (hidden == 'action-missing' and missing or hidden == 'action-disabled' and row['disabled']):
                    continue
                if not missing:
                    state = group.get_action_state(name)
                    if state is not None:
                        if target is not None:
                            row.update(toggle='radio', checked=int(state.equal(target)))
                        elif state.get_type_string() == 'b':
                            row.update(toggle='checkmark', checked=int(state.unpack()))
                    if not row['disabled']:
                        self.actions[key] = partial(group.activate_action, name, target)
            elif not sub:
                row['disabled'] = True
            rows.append(row)
        return rows

    def rows(self):
        if self.cache is not None:
            return self.cache
        self.actions.clear()
        self.submenus.clear()
        self.watched = set()
        self.budget = 2048
        if self.client:
            rows = self.dbus_rows(self.client.get_root())
            current = getattr(self.panel, 'current', None)
            if (current and current[-1] == LUMEN and self is self.panel.active
                    and self.panel.global_menu.window_items):
                menu = next((r for r in rows if r.get('title') == 'Window'), None)
                windows = self.panel.global_menu.window_items(current[1])
                if menu and windows:
                    children = menu.setdefault('children', [])
                    if children:
                        children.append(dict(separator=True))
                    for identity, title, action in windows:
                        key = f'{self.prefix}:{identity}'
                        children.append(dict(id=key, title=title))
                        self.actions[key] = action
        elif self.model:
            rows = self.gtk_rows(self.model)
        else:
            return []
        # DBusMenu sends property updates independently of layout updates.
        for obj in self.observed - self.watched:
            obj.disconnect_by_func(self.panel.changed)
        for obj in self.watched - self.observed:
            obj.connect('property-changed' if self.client else 'items-changed', self.panel.changed)
        self.observed = self.watched
        self.cache = rows
        return rows

    def dispatch(self, key, event):
        if self.cache is None:
            self.rows()
        action = self.actions.get(key)
        if isinstance(action, Dbusmenu.Menuitem):
            if event == 'opened':
                action.send_about_to_show(None, None)
            if event != 'clicked':
                self.show(key, event == 'opened')
            action.handle_event(event, GLib.Variant('i', 0), 0)
        elif action and event == 'clicked':
            action()
        elif key in self.submenus and event in ('opened', 'closed'):
            self.submenus[key](GLib.Variant('b', event == 'opened'))


def is_application_menu(name, title):
    return title in (name, 'Lumen '+name, 'LumenContacts', 'LumenCalendar', 'LumenFiles',
                     'LumenMail', 'LumenAssistant', 'LumenWidgets', 'InterfaceBuilder', 'Interface Builder',
                     'AddressManager', 'SimpleAgenda', 'GNUMail',
                     'GWorkspace', 'Gallery', 'Lumen Store', 'Info', 'App')


def panel_items(system, name, rows):
    """Keep the star available and give the bar a single application title."""
    star = dict(title=name or 'LumenStep', id='system', bold=True, children=system)
    if not name:
        return [star]
    rows = [row for row in rows if not row.get('separator')]
    # AppKit can prepend a disabled process label before the real app
    # menu (Gallery → Controls) or before File (LumenMail).
    while rows and is_application_menu(name, rows[0].get('title')):
        if not rows[0].get('disabled'):
            star['title'] = ''
            rows[0] = dict(rows[0], title=name, bold=True)
            break
        rows.pop(0)
    return [star, *rows]


class NativePanel:
    def __init__(self, layers):
        self.layers = layers
        self.desktop = layers.desktop
        self.global_menu = self.desktop.global_menu
        self.current = self.signature = self.tray_key = None
        self.active = Menu(self, 'app')
        self.tray = Menu(self, 'tray')
        self.pending = self.epoch = self.unfocus = 0
        self.popup = False
        self.output = ''
        self.global_menu.views.append(self)
        self.present(self.global_menu.current)

    def stop(self):
        self.global_menu.views.remove(self)
        self.active.stop()
        self.tray.stop()
        if self.pending:
            GLib.source_remove(self.pending)
        self.cancel_unfocus()

    def present(self, active):
        # A layer-shell keyboard grab temporarily clears the focused toplevel.
        # The compositor and helper sockets can become readable in either order.
        if active is None and self.current:
            if not self.popup and not self.unfocus:
                self.unfocus = GLib.timeout_add(100, self.check_focus)
            return
        self.cancel_unfocus()
        self.set_focus(active)

    def cancel_unfocus(self):
        if self.unfocus:
            GLib.source_remove(self.unfocus)
            self.unfocus = 0

    def check_focus(self):
        self.unfocus = 0
        clock_open = bool(getattr(getattr(self.desktop, 'clock_popover', None), 'native_output', None))
        ws_open = bool(getattr(getattr(self.desktop, 'workspaces', None), 'native_output', None))
        priv_open = bool(getattr(getattr(self.desktop, 'privacy', None), 'native_output', None))
        cast_ctrl = getattr(getattr(self.desktop, 'settings', None), 'casting_controls', None)
        cast_open = bool(getattr(cast_ctrl, '_is_casting_controls', False) is True and cast_ctrl.native_output)
        bt_open = bool(getattr(getattr(getattr(self.desktop, 'settings', None), 'bluetooth_controls', None), 'native_output', None))
        net_open = bool(getattr(getattr(getattr(self.desktop, 'settings', None), 'network_controls', None), 'native_output', None))
        qs_ctrl = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
        qs_open = bool(getattr(qs_ctrl, '_is_quick_settings', False) is True and qs_ctrl.native_output)
        if (not self.popup and not self.layers.controls.output
                and not self.desktop.settings.power_controls.output and not clock_open and not ws_open
                and not priv_open and not cast_open and not bt_open and not net_open and not qs_open):
            self.set_focus(self.global_menu.current)

    def set_focus(self, active):
        if active == self.current:
            return
        self.current = active
        self.epoch += 1
        self.active.stop()
        self.active = Menu(self, str(self.epoch))
        if active:
            xid, name, kind, *source = active
            if 'LUMEN_SESSION_TEST' in os.environ:
                print('Active menu', name, kind, xid)
            if kind == 'DBusMenu':
                self.active.dbus(*source)
            elif kind == 'GMenu':
                self.active.gtk(*source)
        self.changed()

    def changed(self, *_):
        self.active.cache = self.tray.cache = None
        self.redraw()

    def redraw(self):
        if not self.pending:
            self.pending = GLib.idle_add(self.refresh)

    def system_rows(self, dark):
        self.system = {}
        rows = []
        for i, (title, action) in enumerate(self.desktop.build_system_menu()):
            if action is None:
                rows.append(dict(separator=True) if title is None else dict(title=title, disabled=True))
                continue
            title = title or ('Switch to Light Mode' if dark else 'Switch to Dark Mode')
            title, _, accel = title.partition('     ')
            key = f'system:{i}'
            row = dict(id=key, title=title, shortcut=accel)
            self.system[key] = action
            rows.append(row)
        return rows

    def tick(self):
        clock_open = bool(getattr(getattr(self.desktop, 'clock_popover', None), 'native_output', None))
        ws_open = bool(getattr(getattr(self.desktop, 'workspaces', None), 'native_output', None))
        priv_open = bool(getattr(getattr(self.desktop, 'privacy', None), 'native_output', None))
        cast_ctrl = getattr(getattr(self.desktop, 'settings', None), 'casting_controls', None)
        cast_open = bool(getattr(cast_ctrl, '_is_casting_controls', False) is True and cast_ctrl.native_output)
        bt_open = bool(getattr(getattr(getattr(self.desktop, 'settings', None), 'bluetooth_controls', None), 'native_output', None))
        net_open = bool(getattr(getattr(getattr(self.desktop, 'settings', None), 'network_controls', None), 'native_output', None))
        qs_ctrl = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
        qs_open = bool(getattr(qs_ctrl, '_is_quick_settings', False) is True and qs_ctrl.native_output)
        if (self.global_menu.current != self.current and not self.popup
                and not self.desktop.settings.power_controls.output and not clock_open and not ws_open
                and not priv_open and not cast_open and not bt_open and not net_open and not qs_open):
            self.present(self.global_menu.current)
        if not self.pending:
            self.refresh()

    def refresh(self):
        self.pending = 0
        palette = self.desktop.settings.appearance.effective_palette()
        colors = {name: (*palette[name], 1) for name in (
            'panel_fg', 'menu_bg', 'menu_border', 'menu_fg', 'menu_accel',
            'fg_disabled', 'accent', 'accent_fg')}
        colors['panel'] = palette['panel_fill']
        items = panel_items(self.system_rows(palette['scheme'] == 'dark'),
                            self.current[1] if self.current else None, self.active.rows())
        clock, short_clock = clock_format.format_panel_clock(datetime.now())
        clock_open = bool(getattr(getattr(self.desktop, 'clock_popover', None), 'native_output', None))
        ws_ctrl = getattr(self.desktop, 'workspaces', None)
        ws_model = ws_ctrl.panel_model() if ws_ctrl is not None else dict(visible=False)
        ws_open = bool(ws_ctrl is not None and ws_ctrl.native_output)
        priv_ctrl = getattr(self.desktop, 'privacy', None)
        priv_model = priv_ctrl.panel_model() if priv_ctrl is not None else dict(visible=False)
        priv_open = bool(priv_ctrl is not None and priv_ctrl.native_output)
        act_ctrl = getattr(self.desktop, 'activities', None)
        if getattr(act_ctrl, '_is_activities_controller', False) is True:
            act_model = act_ctrl.panel_model()
        else:
            act_model = dict(visible=False)
        act_open = bool(getattr(getattr(self.desktop, 'notifications', None), 'history', None))
        cast_ctrl = getattr(getattr(self.desktop, 'settings', None), 'casting_controls', None)
        cast_open_out = cast_ctrl.native_output if getattr(cast_ctrl, '_is_casting_controls', False) is True else None
        bt_ctrl = getattr(getattr(self.desktop, 'settings', None), 'bluetooth_controls', None)
        net_ctrl = getattr(getattr(self.desktop, 'settings', None), 'network_controls', None)
        qs_ctrl = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
        qs_is_real = getattr(qs_ctrl, '_is_quick_settings', False) is True
        qs_model = qs_ctrl.panel_model() if qs_is_real else dict(visible=False)
        qs_open_out = qs_ctrl.native_output if qs_is_real else None
        osk_ctrl = getattr(self.desktop, 'osk', None)
        osk_btn = dict(
            visible=bool(osk_ctrl is not None and osk_ctrl.panel_button_visible()),
            active=bool(osk_ctrl is not None and osk_ctrl.visible),
        )
        open_outputs = {
            'cast': cast_open_out,
            'bluetooth': bt_ctrl and bt_ctrl.native_output,
            'network': net_ctrl and net_ctrl.native_output,
            'battery': self.desktop.settings.power_controls.output,
            'sound': self.layers.controls.output,
            'quickSettings': qs_open_out,
        }
        indicators = self.layers.controls.indicators()
        state = dict(items=items, colors=colors, epoch=self.epoch,
                     clock=clock, shortClock=short_clock,
                     calendarOpen=clock_open,
                     workspaces=ws_model,
                     workspacesOpen=ws_open,
                     privacy=priv_model,
                     privacyOpen=priv_open,
                     activity=act_model,
                     activityOpen=act_open,
                     quickSettings=qs_model,
                     quickSettingsOpen=bool(qs_open_out),
                     oskButton=osk_btn,
                     openOutputs={key: output for key, output in open_outputs.items() if output},
                     indicators=indicators)
        from native_controls import artwork
        alerts = self.desktop.notifications
        if hasattr(alerts, 'image'):
            state['indicators'].append(dict(key='notifications', title=alerts.label, size=20,
                                            width=32, image=artwork(alerts.image)))
        if alerts.cue:
            _, _, width, image, output = alerts.cue
            state.update(cue=artwork(image), cueWidth=width, cueOutput=output,
                         cueAlpha=alerts.alpha, cueText=alerts.cue_text)
        if self.tray_key:
            rows = self.tray.rows()
            if self.tray_key == 'network':
                rows = network_rows(rows, self.desktop.settings.data)
            state.update(tray=rows, trayKey=self.tray_key)
        if self.signature != state:
            self.signature = state
            self.layers.send('panel', **state)

    def reveal(self, entry, item_id, title, output):
        """Resolve an exported leaf in this owner's live tree. Never dispatch it."""
        if not entry or self.current != entry or self.popup or not output:
            return False
        if self.pending:
            GLib.source_remove(self.pending)
            self.refresh()
        key = self.active.prefix + item_id

        def locate(rows):
            for row in rows:
                if row.get('disabled') or 'id' not in row:
                    continue
                if 'children' in row:
                    branch = locate(row['children'])
                    if branch:
                        return [row['id'], *branch]
                elif row['id'] == key and row['title'] == title:
                    return [key]

        path = locate(self.active.rows())
        if not path or key not in self.active.actions:
            return False
        self.layers.send('panelReveal', output=output, epoch=self.epoch, path=path)
        return True

    def dispatch(self, message):
        kind = message['kind']
        if kind == 'panelPull':
            # One snapshot per gesture. Tracking, cancellation and stale
            # replies stay in the renderer, off the service's event queue.
            output = message['output']
            if output not in self.layers.sizes:
                return
            width, height = self.layers.sizes[output]
            target = dict(output=output, request=message['request'], screenWidth=width)
            if message['key'] == 'quickSettings':
                qs = self.desktop.settings.quick_settings
                if not qs.is_open():
                    model = qs.popover_state()
                    model.update(reducedMotion=True, x=message['x'], screenHeight=height)
                    self.layers.send('panelPull', **target, **model)
            elif message['key'] == 'clock':
                popover = self.desktop.clock_popover
                if not popover.is_open():
                    self.layers.send('panelPull', key='clock', screenHeight=height,
                                     **target, **popover.pull_state())
            elif message['key'] == 'notifications':
                monitor = self.desktop.monitor_for_output(output)
                if monitor and not self.desktop.notifications.history:
                    data, w, h = self.desktop.notifications.pull_header(monitor)
                    self.layers.send('panelPull', data, width=w, height=h, **target)
        elif kind == 'panelGap':
            monitor = self.desktop.switcher._resolve_monitor(message['output'])[0]
            if monitor:
                self.desktop.notifications.gaps[monitor] = message['width']
        elif kind == 'panelIndicator' and message['key'] == 'quickSettings':
            qs_ctrl = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
            if message['button'] == 1 and getattr(qs_ctrl, '_is_quick_settings', False) is True:
                qs_ctrl.toggle_native(self.layers, message['output'], message['x'],
                                      pull_height=message.get('pullHeight', 0))
            elif message['button'] == 3:
                if getattr(qs_ctrl, '_is_quick_settings', False) is True:
                    qs_ctrl.hide()
                self.desktop.settings.show()
            elif message['button'] in (4, 5):
                self.desktop.settings.step_output_volume(5 if message['button'] == 4 else -5)
        elif kind == 'panelIndicator' and message['key'] in ('activity', 'notifications', 'notificationCue'):
            for attr in ('casting_controls', 'bluetooth_controls', 'network_controls', 'quick_settings'):
                ctrl = getattr(getattr(self.desktop, 'settings', None), attr, None)
                if ctrl is not None:
                    ctrl.hide()
            if message['button'] == 1:
                monitor = self.desktop.switcher._resolve_monitor(message['output'])[0]
                if message['key'] == 'activity':
                    self.desktop.notifications.toggle(monitor, focus_activities=True)
                elif message['key'] == 'notificationCue':
                    self.desktop.notifications.open_cue(monitor)
                else:
                    self.desktop.notifications.toggle(monitor, pulled=bool(message.get('pullHeight')))
        elif kind == 'panelIndicator' and message['key'] == 'osk':
            osk_ctrl = getattr(self.desktop, 'osk', None)
            if osk_ctrl is not None and message['button'] == 1:
                osk_ctrl.toggle()
        elif kind == 'panelIndicator' and message['key'] == 'clock':
            for attr in ('casting_controls', 'bluetooth_controls', 'network_controls', 'quick_settings'):
                ctrl = getattr(getattr(self.desktop, 'settings', None), attr, None)
                if ctrl is not None:
                    ctrl.hide()
            popover = getattr(self.desktop, 'clock_popover', None)
            if message['button'] == 1 and popover is not None:
                popover.toggle_native(self.layers, message['output'], message['x'])
            elif message['button'] == 3:
                if popover is not None:
                    popover.hide()
                self.desktop.open('Calendar')
        elif kind == 'panelIndicator' and message['key'] == 'privacy':
            for attr in ('casting_controls', 'bluetooth_controls', 'network_controls', 'quick_settings'):
                ctrl = getattr(getattr(self.desktop, 'settings', None), attr, None)
                if ctrl is not None:
                    ctrl.hide()
            priv_ctrl = getattr(self.desktop, 'privacy', None)
            if priv_ctrl is not None:
                if message['button'] == 1:
                    priv_ctrl.toggle_native(self.layers, message['output'], message['x'])
                elif message['button'] == 3:
                    priv_ctrl.open_sound_settings()
        elif kind == 'panelIndicator' and message['key'] == 'workspaces':
            for attr in ('casting_controls', 'bluetooth_controls', 'network_controls', 'quick_settings'):
                ctrl = getattr(getattr(self.desktop, 'settings', None), attr, None)
                if ctrl is not None:
                    ctrl.hide()
            ws_ctrl = getattr(self.desktop, 'workspaces', None)
            if ws_ctrl is not None:
                if message['button'] == 1:
                    ws_ctrl.toggle_native(self.layers, message['output'], message['x'])
                elif message['button'] == 4:
                    ws_ctrl.switch_relative(-1)
                elif message['button'] == 5:
                    ws_ctrl.switch_relative(1)
        elif kind == 'panelIndicator' and message['key'] == 'cast':
            qs_ctrl = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
            if getattr(qs_ctrl, '_is_quick_settings', False) is True:
                qs_ctrl.hide()
            cast_ctrl = getattr(getattr(self.desktop, 'settings', None), 'casting_controls', None)
            if message['button'] == 1 and getattr(cast_ctrl, '_is_casting_controls', False) is True:
                cast_ctrl.toggle_native(self.layers, message['output'], message['x'])
            elif message['button'] in (1, 3):
                if getattr(cast_ctrl, '_is_casting_controls', False) is True:
                    cast_ctrl.hide()
                self.desktop.settings.show('casting')
        elif kind == 'panelIndicator' and message['key'] == 'bluetooth':
            qs_ctrl = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
            if getattr(qs_ctrl, '_is_quick_settings', False) is True:
                qs_ctrl.hide()
            bt_ctrl = getattr(getattr(self.desktop, 'settings', None), 'bluetooth_controls', None)
            if message['button'] == 1 and bt_ctrl is not None:
                bt_ctrl.toggle_native(self.layers, message['output'], message['x'])
            elif message['button'] in (1, 3):
                if bt_ctrl is not None:
                    bt_ctrl.hide()
                self.desktop.settings.show('bluetooth')
        elif kind == 'panelIndicator' and message['key'] == 'network':
            qs_ctrl = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
            if getattr(qs_ctrl, '_is_quick_settings', False) is True:
                qs_ctrl.hide()
            net_ctrl = getattr(getattr(self.desktop, 'settings', None), 'network_controls', None)
            if message['button'] == 1 and net_ctrl is not None:
                net_ctrl.toggle_native(self.layers, message['output'], message['x'])
            elif message['button'] in (1, 3):
                if net_ctrl is not None:
                    net_ctrl.hide()
                self.desktop.settings.show(0)
        elif kind == 'panelIndicator':
            for attr in ('casting_controls', 'bluetooth_controls', 'network_controls', 'quick_settings'):
                ctrl = getattr(getattr(self.desktop, 'settings', None), attr, None)
                if ctrl is not None:
                    ctrl.hide()
            source = self.layers.controls.dispatch(message)
            if source:
                self.tray.stop()
                self.tray_key = message['key']
                self.tray = Menu(self, 'tray:'+self.tray_key)
                self.tray.dbus(*source)
                if self.pending:
                    GLib.source_remove(self.pending)
                self.refresh()
                self.layers.send('panelTray', output=message['output'], key=self.tray_key)
        elif kind == 'panelPopup':
            self.popup = message['active']
            # The chosen command can arrive after its menu has closed.
            self.output = message.get('output') or self.output
            # A focus check started before we knew about the grab can expire
            # just as Escape releases it. Give the window the full handoff
            # interval from dismissal, even if the menu is reopened at once.
            self.cancel_unfocus()
            if not self.popup and self.global_menu.current is None:
                self.present(None)
            # GTK editors revoke selection/clipboard actions while another
            # surface holds keyboard focus. Keep their pre-grab presentation.
            self.active.grabbed = set(self.active.actions) if self.popup else set()
            if not self.popup:
                self.active.hide()
                self.changed()
                self.tray.stop()
                self.tray_key = None
        elif kind == 'panelAction':
            key, event = message['id'], message['event']
            if event not in ('opened', 'closed', 'clicked'):
                return
            if key in self.system and event == 'clicked':
                self.system[key]()
            elif self.tray_key == 'network' and key == 'network-settings' and event == 'clicked':
                self.desktop.settings.show()
            elif self.tray_key and key.startswith('tray:'):
                self.tray.dispatch(key, event)
            elif self.global_menu.current in (None, self.current):
                if self.popup and self.active.waits and event == 'clicked':
                    GLib.timeout_add(25, self.activate_after_grab, self.active, key,
                                     GLib.get_monotonic_time() + 300000)
                else:
                    self.active.dispatch(key, event)

    def activate_after_grab(self, menu, key, deadline):
        if (menu is not self.active or self not in self.global_menu.views
                or GLib.get_monotonic_time() >= deadline):
            return False
        if not self.popup and self.current == self.global_menu.current:
            menu.rows()
            if key in menu.actions:
                with launch_origin.at(self.output):
                    menu.dispatch(key, 'clicked')
                return False
        return True
