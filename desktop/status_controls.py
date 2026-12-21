# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared status and actions for the network and power indicators."""
import gi
gi.require_version('Gdk', '3.0')
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gdk, GLib, Gtk, GtkLayerShell as Layer
import power


def connection_detail(data):
    # Connectivity is NetworkManager's most recent assessment. Never initiate
    # a check or infer internet access from a local address.
    state = {'Full': 'Internet access', 'Portal': 'Sign-in required',
             'Limited': 'Limited connectivity', 'None': 'No internet access'}.get(data.get('internet'))
    return ' · '.join(filter(None, (state, data.get('ip'))))


NETWORK_SETTINGS = 'Network Settings…'


def network_rows(rows, data):
    result = list(rows)
    if result:
        result.append(dict(separator=True))
    detail = connection_detail(data)
    if detail:
        result.append(dict(title=detail, disabled=True, status=True))
    result.append(dict(id='network-settings', title=NETWORK_SETTINGS))
    return result


def open_network(settings, anchor):
    # Wait for keyboard enter before GtkMenu takes its grab. Otherwise Escape
    # and navigation go to the previously focused window on Wayland.
    applet = settings.network_applet
    menu = applet.menu
    panel = anchor.get_toplevel()
    mode = Layer.get_keyboard_mode(panel)
    event = Gtk.get_current_event()

    def restore(*_):
        if not menu.handler_is_connected(hidden):
            return
        menu.disconnect(hidden)
        if not panel.in_destruction():
            Layer.set_keyboard_mode(panel, mode)
            panel.queue_draw()

    def show(*signal):
        if panel.handler_is_connected(focused):
            panel.disconnect(focused)
        if signal:
            GLib.source_remove(timeout)
        try:
            if anchor.get_mapped() and settings.network_applet is applet and applet.menu is menu:
                network_footer(menu, settings)
                applet.activate(1, anchor, event)
        finally:
            if not menu.get_visible():
                restore()
        return False

    hidden = menu.connect('hide', restore)
    focused = panel.connect('focus-in-event', show)
    timeout = GLib.timeout_add(250, show)
    Layer.set_keyboard_mode(panel, Layer.KeyboardMode.EXCLUSIVE)
    panel.queue_draw()


def network_footer(menu, settings):
    # DbusmenuGtk owns the imported rows, including lazy submenus and toggles.
    # Keep our footer outside that tree and reuse it across openings.
    if not hasattr(menu, 'network_footer'):
        rule = Gtk.SeparatorMenuItem()
        info = Gtk.MenuItem()
        info.set_sensitive(False)
        action = Gtk.MenuItem(label=NETWORK_SETTINGS)
        action.connect('activate', lambda _: settings.show())

        def navigate(widget, event):
            # Preserve provider mnemonics and submenu routing.
            if event.keyval in (Gdk.KEY_Escape, Gdk.KEY_Up, Gdk.KEY_Down, Gdk.KEY_Home, Gdk.KEY_End,
                                Gdk.KEY_Return, Gdk.KEY_KP_Enter, Gdk.KEY_space):
                return settings.desktop.system_menu_key(widget, event)
            return False

        menu.connect('key-press-event', navigate)
        menu.network_footer = rule, info, action
    for widget in menu.network_footer:
        if not widget.get_parent():
            menu.append(widget)
        menu.reorder_child(widget, -1)
    update_network_detail(menu, settings.data)


def update_network_detail(menu, data):
    if not hasattr(menu, 'network_footer'):
        return
    rule, info, _ = menu.network_footer
    detail = connection_detail(data)
    info.set_label(detail)
    rule.set_no_show_all(True)
    rule.set_visible(len(menu.get_children()) > 3)
    info.set_no_show_all(True)
    info.set_visible(bool(detail))


class PowerControls:
    """One live battery snapshot and seat request path for both renderers."""
    def __init__(self, settings, can_edit):
        self.settings = settings
        self.can_edit = can_edit
        self.state = {}
        self.popup = None
        self.output = self.sent = None
        self.serial = 0
        self.timer = 0

    def _live_context(self):
        profiles = None
        getter = getattr(self.settings, 'power_profiles_snapshot', None)
        if callable(getter):
            candidate = getter()
            if isinstance(candidate, dict) and isinstance(candidate.get('profiles'), (list, tuple)):
                profiles = candidate
        saver = getattr(self.settings, 'battery_saver', None)
        saver_active = getattr(saver, 'saver_active', None) is True
        return profiles, saver_active

    def update(self, state, *, profiles=None, saver_active=None):
        if profiles is None or saver_active is None:
            live_profiles, live_saver = self._live_context()
            if profiles is None:
                profiles = live_profiles
            if saver_active is None:
                saver_active = live_saver
        battery = state['battery']
        light = state['backlight'] or {}
        adapter = battery.get('ac_online')
        source = 'Plugged in' if adapter else 'On battery' if adapter is False else 'Battery'
        if saver_active and not adapter and battery.get('status') not in ('Charging', 'Full'):
            source = f'{source} · Battery Saver'
        # Source is labeled separately here, unlike the one-line tooltip.
        summary = power.format_battery(dict(battery, ac_online=None))
        avail_profiles = list(profiles.get('profiles', ())) if isinstance(profiles, dict) and profiles.get('available') else []
        active_profile = profiles.get('active') if avail_profiles and profiles.get('active') in avail_profiles else ''
        editable = bool(self.can_edit())
        self.state = dict(
            present=battery['present'],
            source=source,
            summary=summary,
            capacity=battery.get('capacity'),
            charging=battery.get('status') in ('Charging', 'Full'),
            timeToEmpty=battery.get('time_to_empty'),
            timeToFull=battery.get('time_to_full'),
            saverActive=bool(saver_active),
            device=light.get('device', ''),
            brightness=light.get('percent', 0),
            editable=bool(light and editable),
            profiles=avail_profiles,
            profileLabels=[power.PROFILE_SHORT_LABELS.get(p, p) for p in avail_profiles],
            profile=active_profile,
            profileEditable=bool(len(avail_profiles) >= 2 and editable),
        )
        if self.popup:
            if battery['present']:
                self.popup.anchor.set_has_tooltip(False)
                self.popup.update(self.state)
            else:
                self.popup.close()
        if self.output:
            self.sync()

    def change(self, device, value):
        if not (self.state.get('editable') and self.state['present'] and device == self.state['device']
                and type(value) is int and 1 <= value <= 100):
            return
        if self.timer:
            GLib.source_remove(self.timer)
        self.timer = GLib.timeout_add(100, self.commit, device, value)

    def change_profile(self, profile):
        if not (self.state.get('profileEditable') and self.state.get('present')
                and isinstance(profile, str) and profile in self.state.get('profiles', ())):
            return
        setter = getattr(self.settings, 'set_power_mode', None)
        if callable(setter):
            setter(profile)

    def commit(self, device, value):
        self.timer = 0
        # Hotplug between press and release must never retarget a drag.
        current = power.read_power_state()
        light = current['backlight']
        if current['battery']['present'] and light and light['device'] == device and self.can_edit():
            saver = getattr(self.settings, 'battery_saver', None)
            note = getattr(saver, 'note_manual_brightness', None)
            if callable(note):
                note(value)
            self.settings.request(f'brightness {value}'.encode())
            # Publish actual hardware readback even if the request was denied
            # or rounded back to the previous setting on a coarse display.
            self.sent = None
            GLib.timeout_add(450, self.settings.refresh_once)
        else:
            self.update(current)
        return False

    def open(self, button):
        self.update(power.read_power_state())
        if self.state['present']:
            if self.popup:
                self.popup.close()
            self.popup = PowerPopover(self, button)
            self.popup.show()

    def native(self, layers, message):
        if message['kind'] == 'powerControls':
            if (not self.output or self.output not in layers.sizes or self.layers is not layers
                    or message.get('serial') != self.serial):
                return
            action = message.get('action')
            if action == 'brightness':
                self.change(message.get('device'), message.get('value'))
            elif action == 'profile':
                self.change_profile(message.get('profile'))
            elif action in ('dismiss', 'settings'):
                self.output = None
                if action == 'settings':
                    self.settings.show(6)
            return
        self.layers = layers
        self.output, self.anchor = message['output'], message['x']
        self.serial += 1
        self.sent = None
        self.update(power.read_power_state())

    def sync(self):
        if self.output not in self.layers.sizes or self.settings.desktop.layers is not self.layers:
            self.output = None
            return
        if self.sent != self.state:
            self.layers.send('powerControls', output=self.output, x=self.anchor, serial=self.serial, **self.state)
            self.sent = self.state
        if not self.state['present']:
            self.output = None


class PowerPopover:
    """The GTK panel's copy is anchored to the invoking output."""
    def __init__(self, owner, anchor):
        self.owner, self.anchor = owner, anchor
        self.panel = anchor.get_toplevel()
        self.mode = Layer.get_keyboard_mode(self.panel)
        self.view = Gtk.Popover.new(anchor)
        self.view.set_position(Gtk.PositionType.BOTTOM)
        self.view.set_constrain_to(Gtk.PopoverConstraint.NONE)
        self.view.connect('closed', self.close)
        self.view.connect('key-press-event', self.key)
        self.detach = anchor.connect('destroy', self.close)
        self.source = Gtk.Label(xalign=0)
        self.source.get_style_context().add_class('note')
        self.summary = Gtk.Label(xalign=0)
        self.summary.set_line_wrap(True)
        self.summary.set_max_width_chars(32)
        self.mode_section = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        self.mode_section.set_no_show_all(True)
        self.mode_label = Gtk.Label(label='Power mode', xalign=0)
        self.mode_box = Gtk.Box(spacing=4)
        self.mode_box.set_homogeneous(True)
        self.mode_section.pack_start(self.mode_label, False, False, 0)
        self.mode_section.pack_start(self.mode_box, False, False, 0)
        self.mode_buttons = {}
        self._syncing_modes = False
        self.label = Gtk.Label(label='Display brightness (%)', xalign=0)
        self.scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 1, 100, 1)
        self.scale.set_draw_value(False)
        self.exact = Gtk.SpinButton.new_with_range(1, 100, 1)
        self.exact.set_numeric(True)
        self.exact.set_update_policy(Gtk.SpinButtonUpdatePolicy.IF_VALID)
        self.exact.set_width_chars(3)
        self.exact.set_adjustment(self.scale.get_adjustment())
        self.line = Gtk.Box(spacing=8)
        self.line.pack_start(self.scale, True, True, 0)
        self.line.pack_end(self.exact, False, False, 0)
        self.button = Gtk.Button(label='Power Settings…')
        self.button.connect('clicked', self.settings)
        for widget in (self.scale, self.exact):
            widget.get_accessible().set_name('Display brightness, percent')
            widget.set_size_request(-1, 32)
        self.button.set_size_request(-1, 32)
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        box.set_border_width(12)
        box.set_size_request(min(280, self.panel.get_allocated_width()-48), -1)
        for widget in (self.source, self.summary, Gtk.Separator(), self.mode_section, self.label, self.line, self.button):
            box.pack_start(widget, False, False, 0)
        self.view.add(box)
        self.changed = self.scale.connect('value-changed', self.edit)
        self.device = None
        self.tracking = False
        self.scale.connect('button-press-event', self.track)
        self.scale.connect('button-release-event', self.release)

    def track(self, *_):
        self.tracking = True

    def release(self, *_):
        self.tracking = False
        self.update(self.owner.state)

    def edit(self, scale):
        self.owner.change(self.device, round(scale.get_value()))

    def _select_mode(self, btn, profile):
        if self._syncing_modes:
            return
        if not btn.get_active():
            if self.owner.state.get('profile') == profile:
                self._syncing_modes = True
                btn.set_active(True)
                self._syncing_modes = False
            return
        self.owner.change_profile(profile)

    def _sync_modes(self, state):
        profiles = state.get('profiles') or []
        labels = state.get('profileLabels') or []
        editable = bool(state.get('profileEditable'))
        if len(profiles) < 2:
            self.mode_section.set_visible(False)
            return
        if list(self.mode_buttons) != list(profiles):
            for child in list(self.mode_box.get_children()):
                self.mode_box.remove(child)
            self.mode_buttons.clear()
            for prof, title in zip(profiles, labels):
                btn = Gtk.ToggleButton(label=title)
                btn.set_size_request(-1, 32)
                btn.get_accessible().set_name(f'Power mode: {power.PROFILE_LABELS.get(prof, title)}')
                btn.connect('toggled', self._select_mode, prof)
                btn.show()
                self.mode_box.pack_start(btn, True, True, 0)
                self.mode_buttons[prof] = btn
        active = state.get('profile')
        self._syncing_modes = True
        for prof, btn in self.mode_buttons.items():
            btn.set_active(prof == active)
            btn.set_sensitive(editable)
        self._syncing_modes = False
        self.mode_label.show()
        self.mode_box.show()
        self.mode_section.show()

    def update(self, state):
        self.summary.set_markup('<b>' + GLib.markup_escape_text(state['summary']) + '</b>')
        self.source.set_text(state['source'])
        self._sync_modes(state)
        self.line.set_visible(state['editable'])
        value = state['brightness']
        self.label.set_text('Display brightness (%)' if state['editable'] else
                            f'Display brightness · {value}%' if value else 'Display brightness unavailable')
        if not state['editable'] and self.panel.get_focus() in (self.scale, self.exact):
            self.button.grab_focus()
        if self.tracking or self.owner.timer or self.exact.has_focus():
            return
        self.device = state['device']
        with self.scale.handler_block(self.changed):
            self.scale.set_value(value)

    def show(self):
        self.anchor.set_has_tooltip(False)
        display = self.anchor.get_display()
        if display is not None:
            Gtk.Tooltip.trigger_tooltip_query(display)
        Layer.set_keyboard_mode(self.panel, Layer.KeyboardMode.EXCLUSIVE)
        self.panel.queue_draw()
        self.view.show_all()
        self.update(self.owner.state)
        self.view.popup()
        (self.scale if self.owner.state['editable'] else self.button).grab_focus()

    def key(self, _, event):
        if event.keyval == Gdk.KEY_Escape:
            self.close()
            return True
        focus = self.panel.get_focus()
        if event.keyval in (Gdk.KEY_Tab, Gdk.KEY_ISO_Left_Tab):
            modes = [btn for btn in self.mode_buttons.values()
                     if self.mode_section.get_visible() and btn.get_sensitive()]
            order = [*modes, *([self.scale, self.exact] if self.line.get_visible() else []), self.button]
            step = -1 if event.state & Gdk.ModifierType.SHIFT_MASK else 1
            index = order.index(focus) if focus in order else -1
            order[(index + step) % len(order)].grab_focus()
            return True
        # Layer-shell sends key presses to the popup grab, before its child.
        if focus == self.scale:
            values = {Gdk.KEY_Home: 1, Gdk.KEY_End: 100, Gdk.KEY_Left: self.scale.get_value()-1,
                      Gdk.KEY_Right: self.scale.get_value()+1}
            if event.keyval in values:
                self.scale.set_value(values[event.keyval])
                return True
        if focus == self.button and event.keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter, Gdk.KEY_space):
            self.settings()
            return True
        if focus == self.exact:
            return focus.event(event)
        return False

    def settings(self, *_):
        self.close()
        self.owner.settings.show(6)

    def close(self, *_):
        if self.owner.popup is not self:
            return
        self.owner.popup = None
        self.anchor.disconnect(self.detach)
        self.anchor.set_has_tooltip(True)
        self.view.destroy()
        if not self.panel.in_destruction():
            Layer.set_keyboard_mode(self.panel, self.mode)
            self.panel.queue_draw()
