# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared status and actions for the network and power indicators."""
import math
import os
import json
from pathlib import Path
import gi
gi.require_version('Atk', '1.0')
gi.require_version('Gdk', '3.0')
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Atk, Gdk, GLib, Gtk, GtkLayerShell as Layer, Pango
import power
import wifi
import bluetooth
from notification_ui import SPATIAL_FAST, Spring, reduced_motion

POPOVER_WIDTH = 320
NETWORK_FIXTURE_NAME = 'lumen-network-test.json'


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


# What the panel shows until the power manager has observed the hardware.
IDLE_POWER = dict(
    manualSaver=False, autoSaver=True, autoSaverPercent=power.LOW_BATTERY_PERCENT,
    stayAwakeMode='off', stayAwakeDuration='1h', stayAwakeRemaining=None,
    effectiveKeepAwake=False, effectiveKeepUnlocked=False, autoAwakeReasons=[],
    agentKeepAwake=True, sshKeepAwakeAc=True, activeRuleSource='ac',
    displayOffSeconds=0, lockDelaySeconds=0, sleepDelaySeconds=0, lidAction='suspend',
)


class PowerControls:
    """One live power snapshot and request path for both renderers and the console."""
    def __init__(self, settings, can_edit):
        self.settings = settings
        self.can_edit = can_edit
        self.state = {}
        self.popup = None
        self.output = self.sent = None
        self.serial = 0
        self.timer = self.kbd_timer = 0
        self.notice = ''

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

    def _manager_state(self):
        snapshot = getattr(getattr(self.settings, 'power_manager', None), 'snapshot', None)
        live = snapshot() if callable(snapshot) else None
        return dict(IDLE_POWER, **live) if isinstance(live, dict) else dict(IDLE_POWER)

    def update(self, state, *, profiles=None, saver_active=None):
        if profiles is None or saver_active is None:
            live_profiles, live_saver = self._live_context()
            if profiles is None:
                profiles = live_profiles
            if saver_active is None:
                saver_active = live_saver
        battery = state['battery']
        light = state.get('backlight') or {}
        keyboard = state.get('kbd_backlight') or {}
        manager = self._manager_state()
        has_battery = bool(battery['present'])
        adapter = battery.get('ac_online')
        discharging = power.is_discharging(battery)
        if not has_battery:
            source, summary = 'AC power', 'Desktop power · Plugged in'
        else:
            source = 'Plugged in' if adapter else 'On battery' if adapter is False else 'Battery'
            # Source is labeled separately here, unlike the one-line tooltip.
            summary = power.format_battery(dict(battery, ac_online=None))
        if manager['effectiveKeepUnlocked']:
            source += ' · Keep Unlocked'
        elif saver_active and discharging:
            source += ' · Battery Saver'
        elif manager['effectiveKeepAwake']:
            source += ' · Keep Awake'
        available = isinstance(profiles, dict) and profiles.get('available')
        avail_profiles = list(profiles.get('profiles', ())) if available else []
        active_profile = profiles.get('active') if avail_profiles and profiles.get('active') in avail_profiles else ''
        editable = bool(self.can_edit())
        self.state = dict(
            manager,
            # Every computer has power controls. False still dismisses the native popover.
            present=True,
            hasBattery=has_battery,
            source=source,
            summary=summary,
            capacity=battery.get('capacity'),
            charging=battery.get('status') in ('Charging', 'Full'),
            acOnline=power.on_external_power(battery),
            powerWatts=battery.get('power_watts') if battery.get('status') in ('Charging', 'Discharging') else None,
            healthPercent=battery.get('health_percent'),
            cycleCount=battery.get('cycle_count'),
            chargeLimitSupported=bool(battery.get('charge_limit_supported')),
            chargeLimit=battery.get('charge_limit'),
            timeToEmpty=battery.get('time_to_empty'),
            timeToFull=battery.get('time_to_full'),
            saverActive=bool(saver_active),
            device=light.get('device', ''),
            brightness=light.get('percent', 0),
            editable=bool(light and editable),
            kbdDevice=keyboard.get('device', ''),
            kbdBrightness=keyboard.get('percent', 0),
            kbdEditable=bool(keyboard and editable),
            profiles=avail_profiles,
            profileLabels=[power.PROFILE_SHORT_LABELS.get(p, p) for p in avail_profiles],
            profile=active_profile,
            profileEditable=bool(len(avail_profiles) >= 2 and editable),
            tlpActive=bool(profiles.get('tlp_active')) if isinstance(profiles, dict) else False,
            sessionEditable=editable,
            stayAwakeDetail=self.notice or power.stay_awake_detail(manager),
        )
        if self.popup:
            self.popup.anchor.set_has_tooltip(False)
            self.popup.update(self.state)
        if self.output:
            self.sync()

    def refresh(self):
        state = power.read_power_state()
        self.update(state)
        self.settings.sync_power_indicator(state['battery'])

    def change(self, device, value):
        if not (self.state.get('editable') and device == self.state['device']
                and type(value) is int and 1 <= value <= 100):
            return
        if self.timer:
            GLib.source_remove(self.timer)
        self.timer = GLib.timeout_add(100, self.commit, device, value)

    def change_kbd_brightness(self, value):
        if not (self.state.get('kbdEditable') and type(value) is int and 0 <= value <= 100):
            return
        if self.kbd_timer:
            GLib.source_remove(self.kbd_timer)
        self.kbd_timer = GLib.timeout_add(100, self.commit_kbd, self.state['kbdDevice'], value)

    def change_profile(self, profile):
        if not (self.state.get('profileEditable')
                and isinstance(profile, str) and profile in self.state.get('profiles', ())):
            return
        self.settings.set_power_mode(profile)

    def set_battery_saver(self, enabled):
        if type(enabled) is not bool or not self.state.get('hasBattery') or not self.can_edit():
            return
        profiles, _ = self._live_context()
        try:
            self.settings.power_manager.set_manual_saver(enabled, profiles=profiles)
        except OSError as error:
            self.settings.error(f'Battery Saver could not be saved. {error}')
        self.settings.power_changed()

    def set_stay_awake(self, mode, duration=None):
        if (mode not in power.STAY_AWAKE_MODES or duration not in (None, *power.STAY_AWAKE_DURATIONS)
                or not self.can_edit()):
            return
        accepted = self.settings.power_manager.set_stay_awake(mode, duration)
        self.notice = '' if accepted else 'The battery is too low. Connect a power source first.'
        self.settings.power_changed()

    def commit(self, device, value):
        self.timer = 0
        # Hotplug between press and release must never retarget a drag.
        current = power.read_power_state()
        light = current['backlight']
        if light and light['device'] == device and self.can_edit():
            self.settings.power_manager.note_brightness(value)
            self._request(f'brightness {value}')
        else:
            self.update(current)
        return False

    def commit_kbd(self, device, value):
        self.kbd_timer = 0
        current = power.read_power_state()
        keyboard = current.get('kbd_backlight')
        if keyboard and keyboard['device'] == device and self.can_edit():
            self.settings.battery_saver.note_manual_kbd_brightness(value)
            self._request(f'kbd-brightness {value}')
        else:
            self.update(current)
        return False

    def _request(self, command):
        self.settings.request(command.encode('ascii'))
        # Publish actual hardware readback even if the request was denied
        # or rounded back to the previous setting on a coarse display.
        self.sent = None
        GLib.timeout_add(450, self.settings.refresh_once)

    def open(self, button):
        self.notice = ''
        self.update(power.read_power_state())
        bt = getattr(self.settings, 'bluetooth_controls', None)
        if bt is not None:
            bt.hide()
        net = getattr(self.settings, 'network_controls', None)
        if net is not None:
            net.hide()
        if self.popup:
            self.popup.close()
        self.popup = PowerPopover(self, button)
        self.popup.show()

    def sync_appearance(self):
        if self.popup is not None:
            self.popup.sync_appearance()

    def native(self, layers, message):
        if message['kind'] == 'powerControls':
            if (not self.output or self.output not in layers.sizes or self.layers is not layers
                    or message.get('serial') != self.serial):
                return
            action = message.get('action')
            if action == 'brightness':
                self.change(message.get('device'), message.get('value'))
            elif action == 'kbdBrightness':
                self.change_kbd_brightness(message.get('value'))
            elif action == 'profile':
                self.change_profile(message.get('profile'))
            elif action == 'batterySaver':
                # Property lists carry numbers, so accept 0 and 1 as well.
                if message.get('enabled') in (0, 1):
                    self.set_battery_saver(bool(message['enabled']))
            elif action == 'stayAwake':
                self.set_stay_awake(message.get('mode'), message.get('duration'))
            elif action in ('dismiss', 'settings'):
                self.output = None
                if action == 'settings':
                    self.settings.show(6)
            return
        self.layers = layers
        self.output, self.anchor = message['output'], message['x']
        self.serial += 1
        self.sent = None
        self.notice = ''
        self.update(power.read_power_state())

    def sync(self):
        if self.output not in self.layers.sizes or self.settings.desktop.layers is not self.layers:
            self.output = None
            return
        if self.sent != self.state:
            self.layers.send('powerControls', output=self.output, x=self.anchor, serial=self.serial, **self.state)
            self.sent = self.state


def _choice_css(pal):
    accent, focus = _hex(pal['accent']), _hex(pal['fg_primary'])
    ink = _hex(pal.get('accent_fg', (255, 255, 255)))
    return f"""
      popover button.power-choice {{ border: 2px solid transparent; padding: 4px 6px; }}
      popover button.power-choice label {{ font-size: 12px; }}
      popover button.power-choice:checked {{ background: {accent}; }}
      popover button.power-choice:checked label {{ color: {ink}; font-weight: 600; }}
      popover button.power-choice:focus {{ border-color: {focus}; }}
    """.encode()


class ChoiceRow(Gtk.Box):
    """Joined choices with one Tab stop, matching the native segments."""
    def __init__(self, group, choose):
        super().__init__(spacing=4)
        self.set_homogeneous(True)
        self.group, self.choose = group, choose
        self.buttons = {}
        self.active = None
        self.syncing = False

    def update(self, values, titles, names, active, sensitive=True):
        if list(self.buttons) != list(values):
            for child in self.get_children():
                child.destroy()
            self.buttons = {}
            for value, title, name in zip(values, titles, names):
                button = Gtk.ToggleButton(label=title)
                button.set_size_request(-1, 32)
                button.get_style_context().add_class('power-choice')
                button.get_accessible().set_name(f'{self.group}: {name}')
                if title != name:
                    button.set_tooltip_text(name)
                button.connect('toggled', self._toggled, value)
                button.show()
                self.pack_start(button, True, True, 0)
                self.buttons[value] = button
        self.active = active
        self.syncing = True
        for value, button in self.buttons.items():
            button.set_active(value == active)
            button.set_sensitive(sensitive)
        self.syncing = False

    def _toggled(self, button, value):
        if self.syncing:
            return
        focused = button.has_focus() or self.stop.has_focus()
        changed, self.active = value != self.active, value
        self.syncing = True
        for other, choice in self.buttons.items():
            choice.set_active(other == value)
        self.syncing = False
        if focused:
            button.grab_focus()
        if changed:
            self.choose(value)

    @property
    def stop(self):
        return self.buttons.get(self.active) or next(iter(self.buttons.values()))

    def step(self, focus, delta):
        order = list(self.buttons.values())
        target = order[(order.index(focus) + delta) % len(order)]
        target.grab_focus()
        target.clicked()


class PowerPopover:
    """The GTK panel's copy is anchored to the invoking output."""
    def __init__(self, owner, anchor):
        self.owner, self.anchor = owner, anchor
        self.panel = anchor.get_toplevel()
        self.mode = Layer.get_keyboard_mode(self.panel)
        from appearance import panel_popover
        self.view = panel_popover(anchor)
        self.view.connect('closed', self.close)
        self.view.connect('key-press-event', self.key)
        self.detach = anchor.connect('destroy', self.close)
        self.source = Gtk.Label(xalign=0)
        self.source.get_style_context().add_class('note')
        self.summary = Gtk.Label(xalign=0)
        self.summary.set_line_wrap(True)
        self.summary.set_max_width_chars(32)
        self.gauge = Gtk.DrawingArea()
        self.gauge.set_size_request(-1, 8)
        self.gauge.connect('draw', self.draw_gauge)

        self.stay_label = Gtk.Label(xalign=0)
        self.stay = ChoiceRow('Stay awake', self.choose_stay)
        self.duration = ChoiceRow('Stay awake duration', self.choose_duration)
        self.detail = Gtk.Label(xalign=0)
        self.detail.set_ellipsize(Pango.EllipsizeMode.END)
        self.detail.get_style_context().add_class('note')

        self.mode_label = Gtk.Label(label='Power mode', xalign=0)
        self.modes = ChoiceRow('Power mode', owner.change_profile)
        self.saver = Gtk.ToggleButton(label='Battery Saver')
        self.saver.set_size_request(-1, 32)
        self.saver.get_style_context().add_class('power-choice')
        self.saver.get_accessible().set_name('Battery Saver')
        self.saver_changed = self.saver.connect('toggled', lambda b: owner.set_battery_saver(b.get_active()))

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
        box.set_size_request(min(POPOVER_WIDTH, self.panel.get_allocated_width()-48), -1)
        for widget in (self.source, self.summary, self.gauge, Gtk.Separator(),
                       self.stay_label, self.stay, self.duration, self.detail,
                       self.mode_label, self.modes, self.saver,
                       self.label, self.line, self.button):
            box.pack_start(widget, False, False, 0)
        self.view.add(box)
        self.css = Gtk.CssProvider()
        self.css.load_from_data(_choice_css(_conn_palette(owner.settings)))
        self.screen = anchor.get_screen()
        Gtk.StyleContext.add_provider_for_screen(self.screen, self.css, 950)
        self.changed = self.scale.connect('value-changed', self.edit)
        self.device = None
        self.tracking = False
        self.scale.connect('button-press-event', self.track)
        self.scale.connect('button-release-event', self.release)

    def draw_gauge(self, area, ctx):
        state = self.owner.state
        if state.get('capacity') is not None:
            power.draw_battery_gauge(area, ctx, state['capacity'], state['charging'])
        return True

    def track(self, *_):
        self.tracking = True

    def release(self, *_):
        self.tracking = False
        self.update(self.owner.state)

    def edit(self, scale):
        self.owner.change(self.device, round(scale.get_value()))

    def choose_stay(self, mode):
        self.owner.set_stay_awake(mode, self.owner.state['stayAwakeDuration'])

    def choose_duration(self, duration):
        self.owner.set_stay_awake(self.owner.state['stayAwakeMode'], duration)

    def update_stay(self, state):
        editable, mode = state['sessionEditable'], state['stayAwakeMode']
        name = power.STAY_AWAKE_NAMES[power.STAY_AWAKE_MODES.index(mode)]
        self.stay_label.set_text('Stay awake' if editable else f'Stay awake · {name}')
        self.stay.update(power.STAY_AWAKE_MODES, power.STAY_AWAKE_TITLES, power.STAY_AWAKE_NAMES, mode)
        self.duration.update(power.STAY_AWAKE_DURATIONS, power.STAY_AWAKE_DURATION_TITLES,
                             power.STAY_AWAKE_DURATION_NAMES, state['stayAwakeDuration'])
        self.stay.set_visible(editable)
        self.duration.set_visible(editable and mode != 'off')
        self.detail.set_text(state['stayAwakeDetail'])
        self.detail.set_tooltip_text(', '.join(state['autoAwakeReasons']) or None)
        self.detail.set_visible(bool(state['stayAwakeDetail']))

    def sync_appearance(self):
        self.css.load_from_data(_choice_css(_conn_palette(self.owner.settings)))

    def update(self, state):
        self.sync_appearance()
        self.summary.set_markup('<b>' + GLib.markup_escape_text(state['summary']) + '</b>')
        self.source.set_text(power.power_caption(state))
        self.gauge.set_visible(state['hasBattery'] and state['capacity'] is not None)
        self.gauge.queue_draw()
        self.update_stay(state)

        modes = len(state['profiles']) >= 2
        if modes:
            names = [power.PROFILE_LABELS.get(p, p) for p in state['profiles']]
            self.modes.update(state['profiles'], state['profileLabels'], names,
                              state['profile'], state['profileEditable'])
        self.mode_label.set_visible(modes)
        self.modes.set_visible(modes)
        with self.saver.handler_block(self.saver_changed):
            self.saver.set_active(state['saverActive'] or state['manualSaver'])
        self.saver.set_sensitive(state['sessionEditable'])
        self.saver.set_visible(state['hasBattery'] and not modes)

        value = state['brightness']
        self.line.set_visible(state['editable'])
        self.label.set_visible(bool(state['hasBattery'] or state['editable'] or value))
        self.label.set_text('Display brightness (%)' if state['editable'] else
                            f'Display brightness · {value}%' if value else 'Display brightness unavailable')
        focus = self.panel.get_focus()
        if focus is not None and focus not in self.order() and self.view.get_visible():
            if not any(focus in row.buttons.values() for row in self.rows()):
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
        self.order()[0].grab_focus()

    def rows(self):
        """Choice rows that accept input now."""
        return [row for row in (self.stay, self.duration, self.modes)
                if row.get_visible() and row.buttons and row.stop.get_sensitive()]

    def order(self):
        stops = [row.stop for row in self.rows()]
        if self.saver.get_visible() and self.saver.get_sensitive():
            stops.append(self.saver)
        if self.line.get_visible():
            stops += [self.scale, self.exact]
        return [*stops, self.button]

    def key(self, _, event):
        if event.keyval == Gdk.KEY_Escape:
            self.close()
            return True
        focus = self.panel.get_focus()
        row = next((row for row in self.rows() if focus in row.buttons.values()), None)
        if event.keyval in (Gdk.KEY_Tab, Gdk.KEY_ISO_Left_Tab):
            order = self.order()
            back = event.keyval == Gdk.KEY_ISO_Left_Tab or event.state & Gdk.ModifierType.SHIFT_MASK
            current = row.stop if row else focus
            index = order.index(current) if current in order else -1
            order[(index + (-1 if back else 1)) % len(order)].grab_focus()
            return True
        # Layer-shell sends key presses to the popup grab, before its child.
        if row:
            step = {Gdk.KEY_Left: -1, Gdk.KEY_Up: -1, Gdk.KEY_Right: 1, Gdk.KEY_Down: 1}.get(event.keyval)
            if step:
                if event.keyval in (Gdk.KEY_Left, Gdk.KEY_Right) and row.get_direction() == Gtk.TextDirection.RTL:
                    step = -step
                row.step(focus, step)
                return True
        if focus == self.scale:
            values = {Gdk.KEY_Home: 1, Gdk.KEY_End: 100, Gdk.KEY_Left: self.scale.get_value()-1,
                      Gdk.KEY_Right: self.scale.get_value()+1}
            if event.keyval in values:
                self.scale.set_value(values[event.keyval])
                return True
        if event.keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter, Gdk.KEY_space):
            if focus == self.button:
                self.settings()
                return True
            if focus == self.saver or row:
                focus.clicked()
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
        Gtk.StyleContext.remove_provider_for_screen(self.screen, self.css)
        self.view.destroy()
        if not self.panel.in_destruction():
            Layer.set_keyboard_mode(self.panel, self.mode)
            self.panel.queue_draw()


# ---------------------------------------------------------------------------
# Vector glyphs & Temporary-plane helpers for Bluetooth & Network popovers
# ---------------------------------------------------------------------------

def _connectivity_label(code):
    return {
        'Full': 'Internet access',
        'Portal': 'Sign-in required',
        'Limited': 'Limited connectivity',
        'None': 'No internet access',
    }.get(code or '', '')


def _rounded_rect(ctx, x, y, w, h, r):
    r = max(0.0, min(r, w * 0.5, h * 0.5))
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi * 0.5, 0.0)
    ctx.arc(x + w - r, y + h - r, r, 0.0, math.pi * 0.5)
    ctx.arc(x + r, y + h - r, r, math.pi * 0.5, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, math.pi * 1.5)
    ctx.close_path()


def _draw_bt_rune(ctx, cx, cy, s, rgba):
    ctx.save()
    ctx.set_source_rgba(*rgba)
    ctx.set_line_width(max(1.2, 1.5 * s))
    ctx.set_line_cap(1)   # ROUND
    ctx.set_line_join(1)  # ROUND
    ctx.move_to(cx - 3.6 * s, cy - 3.0 * s)
    ctx.line_to(cx + 3.6 * s, cy + 3.0 * s)
    ctx.line_to(cx, cy + 6.0 * s)
    ctx.line_to(cx, cy - 6.0 * s)
    ctx.line_to(cx + 3.6 * s, cy - 3.0 * s)
    ctx.line_to(cx - 3.6 * s, cy + 3.0 * s)
    ctx.stroke()
    ctx.restore()


def _draw_bt_category_icon(ctx, category, cx, cy, size, rgba):
    s = size / 16.0
    ctx.save()
    ctx.set_source_rgba(*rgba)
    ctx.set_line_width(max(1.2, 1.5 * s))
    ctx.set_line_cap(1)
    ctx.set_line_join(1)
    if category == 'headphones':
        ctx.arc(cx, cy - 0.5 * s, 5.2 * s, math.pi, 0.0)
        ctx.stroke()
        _rounded_rect(ctx, cx - 6.3 * s, cy - 0.5 * s, 2.8 * s, 5.8 * s, 1.3 * s)
        ctx.fill()
        _rounded_rect(ctx, cx + 3.5 * s, cy - 0.5 * s, 2.8 * s, 5.8 * s, 1.3 * s)
        ctx.fill()
    elif category == 'speaker':
        _rounded_rect(ctx, cx - 4.8 * s, cy - 6.2 * s, 9.6 * s, 12.4 * s, 2.0 * s)
        ctx.stroke()
        ctx.arc(cx, cy - 2.7 * s, 1.3 * s, 0.0, math.tau)
        ctx.fill()
        ctx.arc(cx, cy + 2.3 * s, 2.6 * s, 0.0, math.tau)
        ctx.stroke()
    elif category == 'keyboard':
        _rounded_rect(ctx, cx - 6.5 * s, cy - 4.2 * s, 13.0 * s, 8.4 * s, 1.6 * s)
        ctx.stroke()
        for kx in (-3.8, -1.2, 1.4, 4.0):
            ctx.arc(cx + kx * s, cy - 1.3 * s, 0.7 * s, 0.0, math.tau)
            ctx.fill()
        ctx.move_to(cx - 3.6 * s, cy + 1.8 * s)
        ctx.line_to(cx + 3.6 * s, cy + 1.8 * s)
        ctx.stroke()
    elif category == 'mouse':
        _rounded_rect(ctx, cx - 4.0 * s, cy - 6.0 * s, 8.0 * s, 12.0 * s, 4.0 * s)
        ctx.stroke()
        ctx.move_to(cx, cy - 3.6 * s)
        ctx.line_to(cx, cy - 0.8 * s)
        ctx.stroke()
    elif category == 'phone':
        _rounded_rect(ctx, cx - 3.8 * s, cy - 6.2 * s, 7.6 * s, 12.4 * s, 1.5 * s)
        ctx.stroke()
        ctx.move_to(cx - 1.2 * s, cy + 3.8 * s)
        ctx.line_to(cx + 1.2 * s, cy + 3.8 * s)
        ctx.stroke()
    elif category == 'computer':
        _rounded_rect(ctx, cx - 6.0 * s, cy - 4.8 * s, 12.0 * s, 7.8 * s, 1.4 * s)
        ctx.stroke()
        ctx.move_to(cx - 7.0 * s, cy + 5.0 * s)
        ctx.line_to(cx + 7.0 * s, cy + 5.0 * s)
        ctx.stroke()
    else:
        _draw_bt_rune(ctx, cx, cy, s, rgba)
    ctx.restore()


def _draw_wifi_signal_icon(ctx, bars, secured, cx, cy, size, rgba, muted_rgba):
    s = size / 16.0
    ctx.save()
    ctx.set_line_cap(1)
    ctx.set_line_width(max(1.3, 1.6 * s))
    dot_y = cy + 4.4 * s
    active_bars = max(0, min(4, int(bars)))
    for idx, radius in enumerate((3.6, 6.4, 9.2), start=2):
        # bars 1 -> dot only; 2 -> inner arc; 3 -> middle; 4 -> outer
        ctx.set_source_rgba(*(rgba if active_bars >= idx else muted_rgba))
        ctx.arc(cx, dot_y, radius * s, -math.pi * 0.78, -math.pi * 0.22)
        ctx.stroke()
    ctx.set_source_rgba(*(rgba if active_bars >= 1 else muted_rgba))
    ctx.arc(cx, dot_y, 1.3 * s, 0.0, math.tau)
    ctx.fill()
    if secured:
        lx, ly = cx + 5.0 * s, cy + 2.4 * s
        ctx.set_source_rgba(*rgba)
        ctx.set_line_width(max(1.0, 1.1 * s))
        ctx.arc(lx, ly - 1.2 * s, 1.6 * s, math.pi, 0.0)
        ctx.stroke()
        _rounded_rect(ctx, lx - 2.3 * s, ly - 1.2 * s, 4.6 * s, 3.8 * s, 0.8 * s)
        ctx.fill()
    ctx.restore()


def _draw_ethernet_icon(ctx, cx, cy, size, rgba):
    s = size / 16.0
    ctx.save()
    ctx.set_source_rgba(*rgba)
    ctx.set_line_width(max(1.2, 1.45 * s))
    ctx.set_line_cap(1)
    ctx.set_line_join(1)
    _rounded_rect(ctx, cx - 5.8 * s, cy - 4.8 * s, 11.6 * s, 8.6 * s, 1.6 * s)
    ctx.stroke()
    for px in (-2.5, 0.0, 2.5):
        ctx.move_to(cx + px * s, cy - 2.4 * s)
        ctx.line_to(cx + px * s, cy - 0.5 * s)
        ctx.stroke()
    ctx.move_to(cx - 2.4 * s, cy + 3.8 * s)
    ctx.line_to(cx - 2.4 * s, cy + 5.6 * s)
    ctx.move_to(cx + 2.4 * s, cy + 3.8 * s)
    ctx.line_to(cx + 2.4 * s, cy + 5.6 * s)
    ctx.move_to(cx - 4.8 * s, cy + 5.6 * s)
    ctx.line_to(cx + 4.8 * s, cy + 5.6 * s)
    ctx.stroke()
    ctx.restore()


def _draw_vpn_icon(ctx, cx, cy, size, rgba):
    s = size / 16.0
    ctx.save()
    ctx.set_source_rgba(*rgba)
    ctx.set_line_width(max(1.2, 1.5 * s))
    ctx.set_line_join(1)
    ctx.move_to(cx, cy - 6.0 * s)
    ctx.line_to(cx + 5.0 * s, cy - 3.9 * s)
    ctx.line_to(cx + 4.5 * s, cy + 1.2 * s)
    ctx.curve_to(cx + 3.9 * s, cy + 4.0 * s, cx + 1.8 * s, cy + 5.4 * s, cx, cy + 6.2 * s)
    ctx.curve_to(cx - 1.8 * s, cy + 5.4 * s, cx - 3.9 * s, cy + 4.0 * s, cx - 4.5 * s, cy + 1.2 * s)
    ctx.line_to(cx - 5.0 * s, cy - 3.9 * s)
    ctx.close_path()
    ctx.stroke()
    ctx.move_to(cx - 2.1 * s, cy + 0.1 * s)
    ctx.line_to(cx - 0.5 * s, cy + 1.7 * s)
    ctx.line_to(cx + 2.4 * s, cy - 1.5 * s)
    ctx.stroke()
    ctx.restore()


def _draw_clover_spinner(ctx, cx, cy, size, phase, reduced, rgba):
    r = size * 0.25
    offset = size * 0.16
    ctx.save()
    ctx.translate(cx, cy)
    if not reduced:
        ctx.rotate(phase)
    ctx.set_source_rgba(*rgba)
    for angle in (0.0, math.pi * 0.5, math.pi, math.pi * 1.5):
        lx = math.cos(angle) * offset
        ly = math.sin(angle) * offset
        ctx.new_sub_path()
        ctx.arc(lx, ly, r, 0.0, math.tau)
        ctx.fill()
    ctx.restore()


def _conn_palette(settings):
    appearance = getattr(settings, 'appearance', None)
    if appearance is not None:
        return appearance.effective_palette()
    return {
        'scheme': 'dark',
        'card_bg': (36, 41, 53),
        'card_border': (55, 63, 82),
        'fg_primary': (232, 237, 246),
        'fg_secondary': (184, 197, 219),
        'accent': (66, 99, 235),
        'accent_outline': (181, 197, 255),
    }


def _hex(rgb):
    return '#%02x%02x%02x' % rgb[:3]


def _rgb01(rgb, alpha=1.0):
    return (rgb[0] / 255.0, rgb[1] / 255.0, rgb[2] / 255.0, alpha)


def _connectivity_css(name, pal):
    dark = pal.get('scheme') == 'dark'
    bg = _hex(pal['card_bg'])
    border = _hex(pal['card_border'])
    ink = _hex(pal['fg_primary'])
    muted = _hex(pal['fg_secondary'])
    accent = _hex(pal['accent'])
    focus = _hex(pal['accent_outline'])
    hover = 'rgba(255,255,255,0.09)' if dark else 'rgba(15,23,42,0.06)'
    soft = 'rgba(115,153,255,0.20)' if dark else 'rgba(66,99,235,0.12)'
    pill_bg = 'rgba(255,255,255,0.10)' if dark else 'rgba(15,23,42,0.06)'
    warn = '#ffcb80' if dark else '#854600'
    warn_bg = 'rgba(255,203,128,0.16)' if dark else 'rgba(133,70,0,0.10)'
    err = '#ff9ba9' if dark else '#ac2039'
    return f"""
      #{name}-overlay {{ background: transparent; }}
      #{name}-card {{
        background: {bg};
        color: {ink};
        border: 1px solid {border};
        border-radius: 14px;
        box-shadow: 0 12px 32px rgba(0,0,0,{0.42 if dark else 0.22});
      }}
      #{name}-card .conn-title {{ font-size: 14px; font-weight: 700; color: {ink}; }}
      #{name}-card .conn-section {{ font-size: 11px; font-weight: 600; color: {muted}; }}
      #{name}-card .conn-name {{ font-size: 13px; font-weight: 600; color: {ink}; }}
      #{name}-card .conn-meta {{ font-size: 11.5px; color: {muted}; font-feature-settings: "tnum"; }}
      #{name}-card .conn-tnum {{ font-feature-settings: "tnum"; }}
      #{name}-card .conn-error {{ font-size: 11.5px; color: {err}; }}
      #{name}-card .conn-divider {{ background: {border}; min-height: 1px; }}
      #{name}-card .conn-battery {{
        background: {pill_bg};
        color: {muted};
        border-radius: 999px;
        padding: 1px 7px;
        font-size: 11px;
        font-weight: 600;
        font-feature-settings: "tnum";
      }}
      #{name}-card .conn-battery-low {{
        background: {warn_bg};
        color: {warn};
      }}
      #{name}-card .conn-chip {{
        background: {soft};
        color: {focus};
        border-radius: 6px;
        padding: 1px 6px;
        font-size: 11px;
        font-weight: 600;
      }}
      #{name}-card .conn-row {{
        border-radius: 8px;
        padding: 5px 6px;
      }}
      #{name}-card .conn-row:hover {{ background: {hover}; }}
      #{name}-card button.conn-btn {{
        background: transparent;
        color: {ink};
        border: 1px solid {border};
        border-radius: 8px;
        padding: 4px 10px;
        min-height: 28px;
        font-size: 12px;
        font-weight: 600;
        box-shadow: none;
      }}
      #{name}-card button.conn-btn:hover {{ background: {hover}; }}
      #{name}-card button.conn-btn:focus {{
        border-color: {focus};
        box-shadow: inset 0 0 0 1px {focus};
      }}
      #{name}-card button.conn-row-btn {{
        background: transparent;
        color: {ink};
        border: none;
        border-radius: 8px;
        padding: 5px 6px;
        min-height: 36px;
        box-shadow: none;
      }}
      #{name}-card button.conn-row-btn:hover {{ background: {hover}; }}
      #{name}-card button.conn-row-btn:focus {{
        box-shadow: inset 0 0 0 2px {focus};
      }}
      #{name}-card button.conn-footer {{
        background: transparent;
        color: {ink};
        border: 1px solid {border};
        border-radius: 8px;
        padding: 6px 10px;
        min-height: 32px;
        font-size: 13px;
        font-weight: 600;
        box-shadow: none;
      }}
      #{name}-card button.conn-footer:hover {{ background: {hover}; }}
      #{name}-card button.conn-footer:focus {{
        border-color: {focus};
        box-shadow: inset 0 0 0 1px {focus};
      }}
      #{name}-card button.conn-primary {{
        background: {accent};
        color: #ffffff;
        border: 1px solid {accent};
      }}
      #{name}-card entry.conn-entry {{
        background: {'rgba(255,255,255,0.06)' if dark else '#ffffff'};
        color: {ink};
        border: 1px solid {border};
        border-radius: 8px;
        min-height: 30px;
        padding: 2px 8px;
      }}
      #{name}-card entry.conn-entry:focus {{ border-color: {focus}; }}
      #{name}-card switch {{
        min-width: 38px;
        min-height: 22px;
        border-radius: 999px;
      }}
      #{name}-card switch:checked {{
        background: {accent};
        border-color: {accent};
      }}
    """.encode('utf-8')


def _find_anchor_x(settings, attr_name, monitor):
    desktop = getattr(settings, 'desktop', None)
    views = getattr(desktop, 'views', None) or {}
    view = views.get(monitor)
    if view is None:
        return None
    mon_w = monitor.get_geometry().width
    panel = getattr(view, 'panel', None)
    if panel is None:
        return mon_w - 160
    # Match the cloned button inside this monitor's panel.
    target_name = attr_name.capitalize()
    for child in panel.get_children():
        if isinstance(child, Gtk.Box):
            for btn in child.get_children():
                if isinstance(btn, Gtk.Button):
                    acc = btn.get_accessible().get_name() or ''
                    if acc.startswith(target_name):
                        coords = btn.translate_coordinates(panel, 0, 0)
                        if coords is not None:
                            return coords[0] + max(1, btn.get_allocated_width()) // 2
    return mon_w - 160


def _network_fixture_path():
    runtime = os.getenv('LUMEN_RUN') or os.getenv('XDG_RUNTIME_DIR')
    if not runtime:
        return None
    return Path(runtime) / NETWORK_FIXTURE_NAME


def load_network_fixture():
    if os.getenv('LUMEN_CONNECTIVITY_TEST') != '1':
        return None
    path = _network_fixture_path()
    if path is None or not path.is_file():
        return None
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
        return raw if isinstance(raw, dict) else None
    except (OSError, ValueError):
        return None


def _save_network_fixture(data):
    path = _network_fixture_path()
    if path is None or os.getenv('LUMEN_CONNECTIVITY_TEST') != '1':
        return
    try:
        tmp = path.with_suffix('.tmp')
        tmp.write_text(json.dumps(data), encoding='utf-8')
        os.replace(tmp, path)
    except OSError:
        pass


class _ConnectivityPopoverBase:
    """Shared LayerShell overlay card lifecycle for Bluetooth & Network popovers."""
    _name = 'conn'

    def __init__(self, settings):
        self.settings = settings
        self.window = None
        self.card = None
        self.content = None
        self._monitor = None
        self._anchor = None
        self._css = None
        self._focusables = []
        self._pop_spring = None
        self._pop_timer = 0
        self._spin_timer = 0
        self._spin_phase = 0.0
        self._spinner_areas = []
        self._top_row = None
        self.native_output = None
        self.native_anchor = 0
        self.serial = 0

    def is_open(self):
        return self.window is not None or self.native_output is not None

    def _is_reduced(self):
        return reduced_motion()

    def _close_competing(self):
        desktop = getattr(self.settings, 'desktop', None)
        if desktop is not None:
            if getattr(desktop, 'menu', None) and desktop.menu.get_visible():
                desktop.menu.cancel()
            if getattr(desktop, 'notifications', None) and desktop.notifications.history:
                desktop.notifications.hide()
            if getattr(desktop, 'clock_popover', None) and desktop.clock_popover.is_open():
                desktop.clock_popover.hide()
            if getattr(desktop, 'workspaces', None) and desktop.workspaces.is_open():
                desktop.workspaces.hide()
            if getattr(desktop, 'privacy', None) and desktop.privacy.is_open():
                desktop.privacy.hide()
        if getattr(self.settings, 'popover', None) and self.settings.popover.get_visible():
            self.settings.popover.popdown()
        pc = getattr(self.settings, 'power_controls', None)
        if pc is not None:
            if pc.popup is not None:
                pc.popup.close()
            if pc.output is not None:
                layers = getattr(desktop, 'layers', None)
                pc.output = None
                if layers is not None:
                    layers.send('powerControls', present=False, serial=pc.serial)
        for attr in ('bluetooth_controls', 'network_controls'):
            other = getattr(self.settings, attr, None)
            if other is not None and other is not self and other.is_open():
                other.hide()

    def _stop_timers(self):
        for attr in ('_pop_timer', '_spin_timer'):
            tid = getattr(self, attr, 0)
            if tid:
                GLib.source_remove(tid)
                setattr(self, attr, 0)

    def _restore_tooltip(self):
        if self._anchor is not None:
            try:
                if not self._anchor.in_destruction():
                    self._anchor.set_has_tooltip(True)
            except Exception:
                pass
            self._anchor = None

    def hide(self):
        self._stop_timers()
        self._restore_tooltip()
        if self.window is not None:
            self.window.destroy()
            self.window = None
            self.card = None
            self.content = None
            self._focusables = []
        if self.native_output is not None:
            layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
            self.native_output = None
            if layers is not None:
                layers.send(self._native_kind(), present=False, serial=self.serial)
                layers.panel.redraw()

    def _style_gtk(self):
        pal = _conn_palette(self.settings)
        if self._css is None:
            self._css = Gtk.CssProvider()
        self._css.load_from_data(_connectivity_css(self._name, pal))

    def _build_gtk(self, monitor, anchor=None, title=''):
        win = self.window = Gtk.Window()
        win.set_title(title)
        win.set_name(f'{self._name}-overlay')
        win.set_can_focus(True)
        win.get_accessible().set_name(title)
        win.get_accessible().set_role(Atk.Role.PANEL)
        visual = win.get_screen().get_rgba_visual()
        if visual:
            win.set_visual(visual)
        Layer.init_for_window(win)
        Layer.set_namespace(win, f'lumenstep-{self._name}')
        Layer.set_monitor(win, monitor)
        Layer.set_layer(win, Layer.Layer.OVERLAY)
        Layer.set_keyboard_mode(win, Layer.KeyboardMode.EXCLUSIVE)
        Layer.set_exclusive_zone(win, -1)
        for edge in (Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT):
            Layer.set_anchor(win, edge, True)

        self._style_gtk()
        priority = 860 if self._name == 'bt' else 862
        Gtk.StyleContext.add_provider_for_screen(win.get_screen(), self._css, priority)
        win.connect('destroy', lambda *_: Gtk.StyleContext.remove_provider_for_screen(win.get_screen(), self._css))
        win.connect('key-press-event', self._on_key)

        backdrop = Gtk.EventBox()
        backdrop.set_visible_window(False)
        backdrop.connect('button-press-event', lambda *_: (self.hide(), True)[1])
        win.add(backdrop)

        layout = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        backdrop.add(layout)
        top_row = self._top_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL)
        mon_w = max(280, monitor.get_geometry().width)
        card_w = min(POPOVER_WIDTH, max(240, mon_w - 24))
        center_x = None
        if anchor is not None:
            self._anchor = anchor
            anchor.set_has_tooltip(False)
            display = anchor.get_display()
            if display is not None:
                Gtk.Tooltip.trigger_tooltip_query(display)
            toplevel = anchor.get_toplevel()
            coords = anchor.translate_coordinates(toplevel, 0, 0)
            if coords is not None:
                center_x = coords[0] + max(1, anchor.get_allocated_width()) // 2
        if center_x is None:
            center_x = _find_anchor_x(self.settings, self._indicator_attr(), monitor) or (mon_w - card_w // 2 - 12)
        left = max(12, min(mon_w - card_w - 12, center_x - card_w // 2))
        margin_end = max(12, mon_w - left - card_w)
        top_row.set_margin_top(42)
        top_row.set_margin_end(margin_end)
        top_row.set_margin_start(12)
        layout.pack_start(top_row, False, False, 0)

        self.card = Gtk.EventBox()
        self.card.set_name(f'{self._name}-card')
        self.card.set_size_request(card_w, -1)
        self.card.connect('button-press-event', lambda *_: True)
        top_row.pack_end(self.card, False, False, 0)

        self.content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        self.content.set_margin_top(12)
        self.content.set_margin_bottom(12)
        self.content.set_margin_start(12)
        self.content.set_margin_end(12)
        self.card.add(self.content)
        self._render_gtk()

        if self._is_reduced():
            self._pop_spring = None
            self.card.set_opacity(1.0)
            top_row.set_margin_top(42)
        else:
            self._pop_spring = Spring(0.0, SPATIAL_FAST, quantum=0.004)
            self._pop_spring.target(1.0, spec=SPATIAL_FAST, reduced=False)
            self.card.set_opacity(0.0)
            top_row.set_margin_top(34)
            self._pop_timer = GLib.timeout_add(16, self._tick_pop)
        from appearance import highlight_panel_anchor
        highlight_panel_anchor(win, anchor)
        win.show_all()
        if self._focusables:
            self._focusables[0].grab_focus()

    def _tick_pop(self):
        if self.window is None or self.card is None or self._pop_spring is None:
            self._pop_timer = 0
            return False
        if self._is_reduced():
            self._pop_spring.target(1.0, reduced=True)
            self.card.set_opacity(1.0)
            if self._top_row is not None:
                self._top_row.set_margin_top(42)
            self._pop_timer = 0
            return False
        moving = self._pop_spring.advance()
        self.card.set_opacity(max(0.0, min(1.0, self._pop_spring.value)))
        if self._top_row is not None:
            self._top_row.set_margin_top(int(round(34 + 8 * self._pop_spring.value)))
        if not moving:
            self._pop_timer = 0
            return False
        return True

    def _on_key(self, _widget, event):
        key = event.keyval
        if key == Gdk.KEY_Escape:
            if self._handle_escape():
                return True
            self.hide()
            return True
        if key in (Gdk.KEY_Down, Gdk.KEY_Up, Gdk.KEY_Tab, Gdk.KEY_ISO_Left_Tab) and self._focusables:
            alive = [w for w in self._focusables if w.get_visible() and w.get_sensitive()]
            if not alive:
                return False
            focused = next((i for i, w in enumerate(alive) if w.has_focus()), -1)
            back = key in (Gdk.KEY_Up, Gdk.KEY_ISO_Left_Tab) or (
                key == Gdk.KEY_Tab and bool(event.state & Gdk.ModifierType.SHIFT_MASK)
            )
            step = -1 if back else 1
            if focused < 0:
                target = len(alive) - 1 if back else 0
            else:
                target = (focused + step) % len(alive)
            alive[target].grab_focus()
            return True
        if key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter, Gdk.KEY_space):
            cur = self.window.get_focus() if self.window is not None else None
            if isinstance(cur, Gtk.Switch) and key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter, Gdk.KEY_space):
                cur.set_active(not cur.get_active())
                return True
            if isinstance(cur, Gtk.Button) and key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter, Gdk.KEY_space):
                cur.clicked()
                return True
        return False

    def _handle_escape(self):
        return False

    def toggle(self, monitor, anchor=None):
        if self.window is not None:
            same = self._monitor == monitor
            self.hide()
            if same:
                return
        self._close_competing()
        self._monitor = monitor
        self._on_open()
        self._build_gtk(monitor, anchor=anchor, title=self._title())

    def toggle_native(self, layers, output, anchor_x):
        if self.native_output == output:
            self.hide()
            return
        self._close_competing()
        self.serial += 1
        self.native_output = output
        self.native_anchor = int(anchor_x)
        self._on_open()
        self._send_native(present=True)
        layers.panel.redraw()

    def _send_native(self, present=True):
        layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
        if layers is None:
            return
        if not present:
            layers.send(self._native_kind(), present=False, serial=self.serial)
            return
        payload = dict(self.popover_state())
        payload['present'] = bool(payload.get('present', True))
        layers.send(
            self._native_kind(),
            serial=self.serial,
            output=self.native_output,
            x=self.native_anchor,
            **payload,
        )

    def sync_appearance(self):
        if self.window is not None:
            self._style_gtk()
            self._render_gtk()
        layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
        if layers is not None:
            layers.panel.redraw()
            if self.native_output is not None:
                self._send_native(present=True)

    def _on_open(self):
        pass

    def _tick_spinner(self):
        if self.window is None or not self._spinner_areas:
            self._spin_timer = 0
            return False
        if self._is_reduced():
            for area in self._spinner_areas:
                area.queue_draw()
            self._spin_timer = 0
            return False
        self._spin_phase = (self._spin_phase + 0.18) % math.tau
        for area in self._spinner_areas:
            area.queue_draw()
        return True


class BluetoothControls(_ConnectivityPopoverBase):
    """Shared controller and GTK Temporary-plane popover for BlueZ devices."""
    _name = 'bt'

    def __init__(self, settings):
        super().__init__(settings)
        self._syncing_switch = False

    def _native_kind(self):
        return 'bluetoothControls'

    def _indicator_attr(self):
        return 'bluetooth'

    def _title(self):
        return 'Bluetooth'

    def _service(self):
        return getattr(self.settings, 'bluetooth_service', None)

    def popover_state(self):
        svc = self._service()
        bt = svc.snapshot() if svc is not None else bluetooth.parse_managed_objects({})
        return dict(
            present=bool(bt.get('present')),
            powered=bool(bt.get('powered')),
            adapterName=str(bt.get('name') or 'Bluetooth'),
            discoverable=bool(bt.get('discoverable')),
            discovering=bool(bt.get('discovering')),
            connected=list(bt.get('connected') or ()),
            paired=list(bt.get('paired') or ()),
            error=str(bt.get('error') or ''),
            reducedMotion=self._is_reduced(),
        )

    def _on_open(self):
        svc = self._service()
        if svc is not None:
            svc.refresh()

    def on_state_changed(self, _state=None):
        st = self.popover_state()
        if not st['present'] and self.is_open():
            self.hide()
            return
        if self.window is not None:
            self._render_gtk()
        if self.native_output is not None:
            self._send_native(present=True)

    def set_powered(self, enabled):
        svc = self._service()
        if svc is not None:
            svc.set_powered(bool(enabled))

    def connect_device(self, path):
        svc = self._service()
        if svc is not None and isinstance(path, str):
            svc.connect_device(path)

    def disconnect_device(self, path):
        svc = self._service()
        if svc is not None and isinstance(path, str):
            svc.disconnect_device(path)

    def open_settings(self):
        self.hide()
        self.settings.show('bluetooth')

    def dispatch_native(self, message):
        if message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            if self.native_output is not None:
                self.native_output = None
                layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
                if layers is not None:
                    layers.panel.redraw()
            return
        if action == 'power':
            self.set_powered(bool(message.get('enabled')))
        elif action == 'connect':
            self.connect_device(message.get('path'))
        elif action == 'disconnect':
            self.disconnect_device(message.get('path'))
        elif action == 'openSettings':
            self.open_settings()

    def _build_device_row(self, device, *, connected, pal):
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        row.get_style_context().add_class('conn-row')
        icon_area = Gtk.DrawingArea()
        icon_area.set_size_request(24, 24)
        icon_area.set_valign(Gtk.Align.CENTER)
        cat = device.get('category', 'bluetooth')
        fg = _rgb01(pal['accent_outline'] if connected else pal['fg_secondary'], 1.0)
        def draw_icon(_area, ctx, _c=cat, _fg=fg):
            _draw_bt_category_icon(ctx, _c, 12.0, 12.0, 16.0, _fg)
            return True
        icon_area.connect('draw', draw_icon)
        row.pack_start(icon_area, False, False, 0)

        info = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
        info.set_valign(Gtk.Align.CENTER)
        name_lbl = Gtk.Label(label=device.get('name') or 'Bluetooth Device', xalign=0)
        name_lbl.set_ellipsize(Pango.EllipsizeMode.END)
        name_lbl.get_style_context().add_class('conn-name')
        info.pack_start(name_lbl, False, False, 0)
        meta_parts = []
        if device.get('connecting'):
            meta_parts.append('Disconnecting…' if device.get('operation') == 'disconnect' else 'Connecting…')
        else:
            meta_parts.append('Connected' if connected else 'Not connected')
        meta_lbl = Gtk.Label(label=' · '.join(meta_parts), xalign=0)
        meta_lbl.get_style_context().add_class('conn-meta')
        info.pack_start(meta_lbl, False, False, 0)
        row.pack_start(info, True, True, 0)

        battery = device.get('battery')
        if battery is not None:
            bat_lbl = Gtk.Label(label=f'{battery}%')
            bat_lbl.set_valign(Gtk.Align.CENTER)
            ctx_bat = bat_lbl.get_style_context()
            ctx_bat.add_class('conn-battery')
            if battery <= 20:
                ctx_bat.add_class('conn-battery-low')
            bat_lbl.get_accessible().set_name(f'Battery {battery} percent')
            row.pack_start(bat_lbl, False, False, 0)

        if device.get('connecting'):
            spin = Gtk.DrawingArea()
            spin.set_size_request(18, 18)
            spin.set_valign(Gtk.Align.CENTER)
            s_fg = _rgb01(pal['accent_outline'], 1.0)
            spin.connect('draw', lambda _a, ctx, _fg=s_fg: (
                _draw_clover_spinner(ctx, 9.0, 9.0, 14.0, self._spin_phase, self._is_reduced(), _fg), True)[1])
            self._spinner_areas.append(spin)
            row.pack_end(spin, False, False, 2)
        else:
            verb = 'Disconnect' if connected else 'Connect'
            btn = Gtk.Button(label=verb)
            btn.set_valign(Gtk.Align.CENTER)
            btn.get_style_context().add_class('conn-btn')
            dev_name = device.get('name') or 'device'
            btn.get_accessible().set_name(f'{verb} {dev_name}')
            path = device.get('path') or ''
            if connected:
                btn.connect('clicked', lambda *_b, p=path: self.disconnect_device(p))
            else:
                btn.connect('clicked', lambda *_b, p=path: self.connect_device(p))
            row.pack_end(btn, False, False, 0)
            self._focusables.append(btn)
        return row

    def _render_gtk(self):
        if self.window is None or self.content is None:
            return
        self._style_gtk()
        for child in self.content.get_children():
            self.content.remove(child)
        self._focusables = []
        self._spinner_areas = []
        if self._spin_timer:
            GLib.source_remove(self._spin_timer)
            self._spin_timer = 0

        pal = _conn_palette(self.settings)
        st = self.popover_state()

        head = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        title = Gtk.Label(label='Bluetooth', xalign=0)
        title.get_style_context().add_class('conn-title')
        head.pack_start(title, True, True, 0)

        sw = Gtk.Switch()
        sw.set_valign(Gtk.Align.CENTER)
        sw.get_accessible().set_name('Enable Bluetooth')
        self._syncing_switch = True
        sw.set_active(bool(st['powered']))
        self._syncing_switch = False
        sw.connect('state-set', self._on_switch_toggled)
        head.pack_end(sw, False, False, 0)
        self._focusables.append(sw)
        self.content.pack_start(head, False, False, 0)

        div1 = Gtk.Box()
        div1.get_style_context().add_class('conn-divider')
        self.content.pack_start(div1, False, False, 1)

        if not st['powered']:
            off_lbl = Gtk.Label(label='Bluetooth is turned off.', xalign=0)
            off_lbl.get_style_context().add_class('conn-meta')
            self.content.pack_start(off_lbl, False, False, 2)
        else:
            connected = st['connected']
            paired = st['paired']
            if connected:
                sec = Gtk.Label(label='CONNECTED', xalign=0)
                sec.get_style_context().add_class('conn-section')
                self.content.pack_start(sec, False, False, 0)
                for dev in connected:
                    self.content.pack_start(self._build_device_row(dev, connected=True, pal=pal), False, False, 0)
            if paired:
                sec = Gtk.Label(label='PAIRED', xalign=0)
                sec.get_style_context().add_class('conn-section')
                self.content.pack_start(sec, False, False, 0)
                for dev in paired:
                    self.content.pack_start(self._build_device_row(dev, connected=False, pal=pal), False, False, 0)
            if not connected and not paired:
                empty = Gtk.Label(label='No paired devices. Open Settings to pair a device.', xalign=0)
                empty.set_line_wrap(True)
                empty.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
                empty.set_max_width_chars(36)
                empty.get_style_context().add_class('conn-meta')
                self.content.pack_start(empty, False, False, 2)

        if st['error']:
            err_lbl = Gtk.Label(label=st['error'], xalign=0)
            err_lbl.set_line_wrap(True)
            err_lbl.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
            err_lbl.set_max_width_chars(36)
            err_lbl.get_style_context().add_class('conn-error')
            self.content.pack_start(err_lbl, False, False, 0)

        div2 = Gtk.Box()
        div2.get_style_context().add_class('conn-divider')
        self.content.pack_start(div2, False, False, 1)

        footer = Gtk.Button(label='Bluetooth Settings…')
        footer.get_style_context().add_class('conn-footer')
        footer.get_accessible().set_name('Bluetooth Settings')
        footer.connect('clicked', lambda *_: self.open_settings())
        self.content.pack_start(footer, False, False, 0)
        self._focusables.append(footer)

        if self._spinner_areas and not self._is_reduced():
            self._spin_timer = GLib.timeout_add(40, self._tick_spinner)
        self.content.show_all()

    def _on_switch_toggled(self, _switch, state):
        if self._syncing_switch:
            return False
        self.set_powered(bool(state))
        return False


class NetworkControls(_ConnectivityPopoverBase):
    """Shared controller and GTK Temporary-plane popover replacing nm-applet menu."""
    _name = 'net'

    def __init__(self, settings):
        super().__init__(settings)
        self._syncing_wifi = False
        self._syncing_vpns = False
        self._networks = []
        self._vpns = []
        self._busy = False
        self._connecting_ssid = ''
        self._error = ''
        self._prompt_entry = None
        self._password_widget = None
        self._refresh_gen = 0

    def _native_kind(self):
        return 'networkControls'

    def _indicator_attr(self):
        return 'network'

    def _title(self):
        return 'Network'

    def _handle_escape(self):
        if self._prompt_entry is not None:
            self._clear_prompt()
            self._render_gtk()
            return True
        return False

    def _clear_prompt(self):
        if self._password_widget is not None:
            try:
                self._password_widget.set_text('')
            except Exception:
                pass
            self._password_widget = None
        self._prompt_entry = None

    def hide(self):
        self._clear_prompt()
        super().hide()

    def _sync_fixture_if_present(self):
        fix = load_network_fixture()
        if fix is None:
            return False
        self.settings.data.update(
            manager=bool(fix.get('manager', True)),
            device=fix.get('device', ''),
            deviceType=fix.get('deviceType', 'wifi'),
            connection=fix.get('connection', ''),
            ip=fix.get('ip', ''),
            gateway=fix.get('gateway', ''),
            internet=fix.get('internet', 'Full'),
            wifiHardware=bool(fix.get('wifiHardware', True)),
            wireless=bool(fix.get('wireless', True)),
            wifiAllowed=bool(fix.get('wifiAllowed', True)),
            vpns=[dict(v) for v in fix.get('vpns') or ()],
        )
        self._networks = [dict(n) for n in fix.get('networks') or ()]
        self._vpns = [dict(v) for v in fix.get('vpns') or ()]
        return True

    def _continuity_service(self):
        svc = getattr(self.settings, 'continuity_service', None)
        if getattr(svc, '_is_continuity_service', False) is True:
            return svc
        desktop = getattr(self.settings, 'desktop', None)
        svc = getattr(desktop, 'continuity', None) if desktop is not None else None
        return svc if getattr(svc, '_is_continuity_service', False) is True else None

    def _phone_hotspot_state(self):
        svc = self._continuity_service()
        if svc is not None:
            hs = svc.phone_hotspot()
            if isinstance(hs, dict) and hs.get('available'):
                return dict(hs)
        fix = load_network_fixture()
        if isinstance(fix, dict) and isinstance(fix.get('phoneHotspot'), dict):
            hs = fix['phoneHotspot']
            if hs.get('available'):
                return dict(hs)
        return None

    def popover_state(self):
        data = getattr(self.settings, 'data', {}) or {}
        if load_network_fixture() is not None and not self._networks and not self._vpns:
            self._sync_fixture_if_present()
        vpns = list(self._vpns or data.get('vpns') or ())
        wireless_hw = bool(data.get('wifiHardware')) or data.get('wireless') is not None
        wireless_on = bool(data.get('wireless'))
        networks = list(self._networks) if wireless_on else []
        conn_name = data.get('connection') or (
            'Ethernet' if data.get('deviceType') == 'ethernet' and data.get('device') else
            (data.get('device') or 'Not connected')
        )
        return dict(
            present=True,
            device=str(data.get('device') or ''),
            deviceType=str(data.get('deviceType') or ''),
            connection=str(conn_name),
            connectivityLabel=_connectivity_label(data.get('internet')),
            ip=str(data.get('ip') or ''),
            manager=bool(data.get('manager')),
            wifiHardware=wireless_hw,
            wireless=wireless_on,
            wifiAllowed=bool(data.get('wifiAllowed', True)),
            busy=bool(self._busy),
            connectingSsid=str(self._connecting_ssid or ''),
            networks=networks[:6],
            phoneHotspot=self._phone_hotspot_state(),
            vpns=vpns,
            error=str(self._error or ''),
            reducedMotion=self._is_reduced(),
        )

    def _on_open(self):
        self._error = ''
        self._clear_prompt()
        self.refresh_popover()

    def on_status_updated(self):
        if os.getenv('LUMEN_CONNECTIVITY_TEST') == '1' and load_network_fixture() is not None:
            self._sync_fixture_if_present()
        elif not self._vpns and isinstance(self.settings.data.get('vpns'), list):
            self._vpns = list(self.settings.data['vpns'])
        if self.window is not None:
            self._render_gtk()
        if self.native_output is not None:
            self._send_native(present=True)

    def refresh_popover(self):
        if self._sync_fixture_if_present():
            self._busy = False
            self._push_update()
            return
        data = self.settings.data or {}
        if not data.get('manager'):
            self._networks = []
            self._vpns = []
            self._busy = False
            self._push_update()
            return
        pool = getattr(self.settings, 'pool', None)
        if pool is None:
            return
        self._refresh_gen += 1
        gen = self._refresh_gen
        want_wifi = bool(wifi.can_scan(data))
        self._busy = True
        self._push_update()

        def probe():
            nets = []
            if want_wifi:
                try:
                    nets = wifi.quick_wifi_networks(rescan=False)
                except Exception:
                    nets = []
            vpns = wifi.vpn_profiles()
            return nets, vpns

        def finish(task):
            if gen != self._refresh_gen:
                return False
            self._busy = False
            try:
                nets, vpns = task.result()
                self._networks = nets
                self._vpns = vpns
            except Exception as err:
                self._error = wifi.redact_error(err)
            self._push_update()
            return False

        pool.submit(probe).add_done_callback(lambda task: GLib.idle_add(finish, task))

    def _push_update(self):
        if self.window is not None:
            self._render_gtk()
        if self.native_output is not None:
            self._send_native(present=True)

    def set_wifi_powered(self, enabled):
        want = bool(enabled)
        self._error = ''
        self._clear_prompt()
        fix = load_network_fixture()
        if fix is not None:
            fix['wireless'] = want
            if not want:
                fix['connection'] = ''
                fix['ip'] = ''
                fix['internet'] = 'None'
                for n in fix.get('networks') or ():
                    n['connected'] = False
            _save_network_fixture(fix)
            self._sync_fixture_if_present()
            self._push_update()
            self.settings.refresh_once()
            return
        data = self.settings.data or {}
        if not (data.get('manager') and data.get('wifiHardware') and data.get('wifiAllowed')):
            self._error = 'Wi-Fi switching is unavailable.'
            self._push_update()
            return
        self._busy = True
        self._push_update()

        def run():
            wifi.nm('radio', 'wifi', 'on' if want else 'off')

        def finish(task):
            self._busy = False
            if task.exception():
                self._error = wifi.redact_error(task.exception())
            self.settings.refresh_once()
            self.refresh_popover()
            return False

        self.settings.pool.submit(run).add_done_callback(lambda task: GLib.idle_add(finish, task))

    def connect_wifi(self, entry, password=None):
        if not isinstance(entry, dict):
            return
        if self._busy and self._connecting_ssid:
            return
        ssid = str(entry.get('ssid') or '')
        mode = entry.get('joinMode') or wifi.join_mode(entry.get('security', ''), bool(entry.get('connected')))
        if mode == 'editor':
            self.open_settings()
            return
        self._error = ''
        if mode == 'password' and not entry.get('saved'):
            if not isinstance(password, str) or not password or any(c in password for c in '\r\n\0'):
                self._error = 'Enter a valid Wi-Fi password.'
                self._push_update()
                if self._password_widget is not None:
                    self._password_widget.grab_focus()
                return
        fix = load_network_fixture()
        if fix is not None:
            for n in fix.get('networks') or ():
                is_target = n.get('ssid') == ssid
                n['connected'] = is_target
                if is_target:
                    n['saved'] = True
                    n['joinMode'] = 'connected'
                elif n.get('joinMode') == 'connected':
                    n['joinMode'] = 'open' if n.get('security') == 'Open' else 'password'
            fix['connection'] = ssid
            fix['deviceType'] = 'wifi'
            fix['wireless'] = True
            fix['internet'] = 'Full'
            fix['ip'] = fix.get('ip') or '192.168.1.42'
            _save_network_fixture(fix)
            self._clear_prompt()
            self._sync_fixture_if_present()
            self._push_update()
            self.settings.refresh_once()
            return

        retry_prompt = dict(entry) if (mode == 'password' and not entry.get('saved')) else None
        self._clear_prompt()
        self._busy = True
        self._connecting_ssid = ssid
        self._push_update()

        def run():
            wifi.connect_quick(entry, password=password)

        def finish(task):
            self._busy = False
            self._connecting_ssid = ''
            if task.exception():
                self._error = wifi.redact_error(task.exception(), secret=password)
                if retry_prompt is not None and self._prompt_entry is None and self.is_open():
                    self._prompt_entry = retry_prompt
            else:
                self._clear_prompt()
            self.settings.refresh_once()
            self.refresh_popover()
            if self._error and self._password_widget is not None:
                self._password_widget.grab_focus()
            return False

        self.settings.pool.submit(run).add_done_callback(lambda task: GLib.idle_add(finish, task))

    def toggle_phone_hotspot(self, device_id, connect):
        want = bool(connect)
        self._error = ''
        svc = self._continuity_service()
        if svc is not None and svc.phone_hotspot() is not None:
            if not svc.toggle_phone_hotspot(device_id, want):
                self._error = 'Could not update Phone Hotspot.'
            self._push_update()
            return
        fix = load_network_fixture()
        if isinstance(fix, dict) and isinstance(fix.get('phoneHotspot'), dict):
            fix['phoneHotspot']['connected'] = want
            _save_network_fixture(fix)
            self._push_update()

    def toggle_vpn(self, uuid, active):
        want = bool(active)
        self._error = ''
        fix = load_network_fixture()
        if fix is not None:
            for v in fix.get('vpns') or ():
                if v.get('uuid') == uuid:
                    v['active'] = want
            _save_network_fixture(fix)
            self._sync_fixture_if_present()
            self._push_update()
            self.settings.refresh_once()
            return

        self._busy = True
        self._push_update()

        def run():
            wifi.toggle_vpn(uuid, want)

        def finish(task):
            self._busy = False
            if task.exception():
                self._error = wifi.redact_error(task.exception())
            self.settings.refresh_once()
            self.refresh_popover()
            return False

        self.settings.pool.submit(run).add_done_callback(lambda task: GLib.idle_add(finish, task))

    def open_settings(self):
        self.hide()
        self.settings.show(0)

    def dispatch_native(self, message):
        if message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            if self.native_output is not None:
                self.native_output = None
                layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
                if layers is not None:
                    layers.panel.redraw()
            return
        if action == 'wifiPower':
            self.set_wifi_powered(bool(message.get('enabled')))
        elif action == 'connectWifi':
            ssid = message.get('ssid') or ''
            bssid = message.get('bssid') or ''
            entry = next(
                (n for n in self._networks if (bssid and n.get('bssid') == bssid) or n.get('ssid') == ssid),
                None,
            )
            if entry is not None:
                pw = message.get('password')
                self.connect_wifi(entry, password=pw if isinstance(pw, str) and pw else None)
        elif action == 'toggleHotspot':
            self.toggle_phone_hotspot(message.get('deviceId'), bool(message.get('connect')))
        elif action == 'toggleVpn':
            self.toggle_vpn(message.get('uuid'), bool(message.get('active')))
        elif action == 'openSettings':
            self.open_settings()

    def _on_wifi_switch(self, _switch, state):
        if self._syncing_wifi:
            return False
        self.set_wifi_powered(bool(state))
        return False

    def _on_vpn_switch(self, _switch, state, uuid):
        if self._syncing_vpns:
            return False
        self.toggle_vpn(uuid, bool(state))
        return False

    def _on_network_clicked(self, entry):
        if entry.get('connected') or (self._busy and self._connecting_ssid):
            return
        mode = entry.get('joinMode') or wifi.join_mode(entry.get('security', ''), False)
        if entry.get('saved') or mode == 'open':
            self.connect_wifi(entry, password=None)
        elif mode == 'password':
            self._prompt_entry = entry
            self._error = ''
            self._render_gtk()
            if self._password_widget is not None:
                self._password_widget.grab_focus()
        else:
            self.open_settings()

    def _submit_prompt(self):
        if self._prompt_entry is None or self._password_widget is None:
            return
        pw = self._password_widget.get_text()
        self._password_widget.set_text('')
        entry = self._prompt_entry
        self.connect_wifi(entry, password=pw)

    def _build_wifi_row(self, entry, pal):
        btn = Gtk.Button()
        btn.get_style_context().add_class('conn-row-btn')
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        btn.add(row)

        icon_area = Gtk.DrawingArea()
        icon_area.set_size_request(22, 22)
        icon_area.set_valign(Gtk.Align.CENTER)
        connected = bool(entry.get('connected'))
        fg = _rgb01(pal['accent_outline'] if connected else pal['fg_primary'], 1.0)
        muted = _rgb01(pal['fg_secondary'], 0.35)
        bars = int(entry.get('bars', 0))
        secured = bool(entry.get('secured'))
        icon_area.connect('draw', lambda _a, ctx, _b=bars, _s=secured, _f=fg, _m=muted: (
            _draw_wifi_signal_icon(ctx, _b, _s, 11.0, 11.0, 15.0, _f, _m), True)[1])
        row.pack_start(icon_area, False, False, 0)

        info = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
        info.set_valign(Gtk.Align.CENTER)
        ssid = str(entry.get('ssid') or '')
        name_lbl = Gtk.Label(label=ssid, xalign=0)
        name_lbl.set_ellipsize(Pango.EllipsizeMode.END)
        name_lbl.get_style_context().add_class('conn-name')
        info.pack_start(name_lbl, False, False, 0)
        is_connecting = not connected and bool(ssid) and self._connecting_ssid == ssid
        sub_txt = (
            'Connected' if connected else
            ('Connecting…' if is_connecting else ('Saved' if entry.get('saved') else str(entry.get('security') or 'Open')))
        )
        sub_lbl = Gtk.Label(label=sub_txt, xalign=0)
        sub_lbl.get_style_context().add_class('conn-meta')
        info.pack_start(sub_lbl, False, False, 0)
        row.pack_start(info, True, True, 0)

        if connected:
            badge = Gtk.Label(label='✓')
            badge.get_style_context().add_class('conn-chip')
            row.pack_end(badge, False, False, 0)
        elif is_connecting:
            spin = Gtk.DrawingArea()
            spin.set_size_request(18, 18)
            spin.set_valign(Gtk.Align.CENTER)
            s_fg = _rgb01(pal['accent_outline'], 1.0)
            spin.connect('draw', lambda _a, ctx, _fg=s_fg: (
                _draw_clover_spinner(ctx, 9.0, 9.0, 14.0, self._spin_phase, self._is_reduced(), _fg), True)[1])
            self._spinner_areas.append(spin)
            row.pack_end(spin, False, False, 2)

        btn.get_accessible().set_name(f'{ssid}, {sub_txt}')
        btn.connect('clicked', lambda *_b, e=entry: self._on_network_clicked(e))
        self._focusables.append(btn)
        return btn

    def _render_gtk(self):
        if self.window is None or self.content is None:
            return
        self._style_gtk()
        for child in self.content.get_children():
            self.content.remove(child)
        self._focusables = []
        self._spinner_areas = []
        if self._spin_timer:
            GLib.source_remove(self._spin_timer)
            self._spin_timer = 0
        self._password_widget = None

        pal = _conn_palette(self.settings)
        st = self.popover_state()

        # Header summary row
        head = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        icon_area = Gtk.DrawingArea()
        icon_area.set_size_request(28, 28)
        icon_area.set_valign(Gtk.Align.CENTER)
        is_wired = st['deviceType'] == 'ethernet'
        is_conn = bool(st['device'])
        fg = _rgb01(pal['accent_outline'] if is_conn else pal['fg_secondary'], 1.0)
        muted = _rgb01(pal['fg_secondary'], 0.35)
        def draw_head(_a, ctx, _w=is_wired, _c=is_conn, _fg=fg, _m=muted):
            if _w:
                _draw_ethernet_icon(ctx, 14.0, 14.0, 18.0, _fg)
            else:
                _draw_wifi_signal_icon(ctx, 4 if _c else 0, False, 14.0, 14.0, 18.0, _fg, _m)
            return True
        icon_area.connect('draw', draw_head)
        head.pack_start(icon_area, False, False, 0)

        summary = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
        summary.set_valign(Gtk.Align.CENTER)
        conn_lbl = Gtk.Label(label=st['connection'], xalign=0)
        conn_lbl.set_ellipsize(Pango.EllipsizeMode.END)
        conn_lbl.get_style_context().add_class('conn-title')
        summary.pack_start(conn_lbl, False, False, 0)
        sub_parts = [p for p in (st['connectivityLabel'], st['ip']) if p]
        sub_txt = ' · '.join(sub_parts) if sub_parts else ('No active connection' if not is_conn else 'Connected')
        sub_lbl = Gtk.Label(label=sub_txt, xalign=0)
        sub_lbl.set_ellipsize(Pango.EllipsizeMode.END)
        sub_lbl.get_style_context().add_class('conn-meta')
        summary.pack_start(sub_lbl, False, False, 0)
        head.pack_start(summary, True, True, 0)

        if st['wifiHardware']:
            sw = Gtk.Switch()
            sw.set_valign(Gtk.Align.CENTER)
            sw.set_sensitive(bool(st['wifiAllowed']))
            sw.get_accessible().set_name('Enable Wi-Fi')
            self._syncing_wifi = True
            sw.set_active(bool(st['wireless']))
            self._syncing_wifi = False
            sw.connect('state-set', self._on_wifi_switch)
            head.pack_end(sw, False, False, 0)
            self._focusables.append(sw)
        self.content.pack_start(head, False, False, 0)

        # Wi-Fi networks section
        if st['wifiHardware'] and st['wireless']:
            div1 = Gtk.Box()
            div1.get_style_context().add_class('conn-divider')
            self.content.pack_start(div1, False, False, 1)

            sec = Gtk.Label(label='WI-FI NETWORKS', xalign=0)
            sec.get_style_context().add_class('conn-section')
            self.content.pack_start(sec, False, False, 0)

            if st['networks']:
                for entry in st['networks']:
                    self.content.pack_start(self._build_wifi_row(entry, pal), False, False, 0)
            else:
                empty_txt = 'Looking for networks…' if st['busy'] else 'No Wi-Fi networks found.'
                empty = Gtk.Label(label=empty_txt, xalign=0)
                empty.get_style_context().add_class('conn-meta')
                self.content.pack_start(empty, False, False, 2)

            if self._prompt_entry is not None:
                prompt_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
                prompt_box.get_style_context().add_class('conn-row')
                p_lbl = Gtk.Label(label=f'Password for “{self._prompt_entry.get("ssid", "")}”', xalign=0)
                p_lbl.get_style_context().add_class('conn-meta')
                prompt_box.pack_start(p_lbl, False, False, 0)
                entry_w = Gtk.Entry()
                entry_w.set_visibility(False)
                entry_w.set_placeholder_text('Wi-Fi password')
                entry_w.get_style_context().add_class('conn-entry')
                entry_w.get_accessible().set_name('Wi-Fi password')
                entry_w.connect('activate', lambda *_: self._submit_prompt())
                self._password_widget = entry_w
                prompt_box.pack_start(entry_w, False, False, 0)
                actions = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
                cancel_b = Gtk.Button(label='Cancel')
                cancel_b.get_style_context().add_class('conn-btn')
                cancel_b.connect('clicked', lambda *_: (self._clear_prompt(), self._render_gtk()))
                join_b = Gtk.Button(label='Connect')
                join_b.get_style_context().add_class('conn-btn')
                join_b.get_style_context().add_class('conn-primary')
                join_b.connect('clicked', lambda *_: self._submit_prompt())
                actions.pack_end(join_b, False, False, 0)
                actions.pack_end(cancel_b, False, False, 0)
                prompt_box.pack_start(actions, False, False, 0)
                self._focusables.extend((entry_w, cancel_b, join_b))
                self.content.pack_start(prompt_box, False, False, 0)

        # Phone Hotspot section (from paired Continuity phone)
        hotspot = st.get('phoneHotspot')
        if isinstance(hotspot, dict) and hotspot.get('available'):
            div_hs = Gtk.Box()
            div_hs.get_style_context().add_class('conn-divider')
            self.content.pack_start(div_hs, False, False, 1)

            h_sec = Gtk.Label(label='PHONE HOTSPOT', xalign=0)
            h_sec.get_style_context().add_class('conn-section')
            self.content.pack_start(h_sec, False, False, 0)

            h_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
            h_row.get_style_context().add_class('conn-row')
            h_icon = Gtk.DrawingArea()
            h_icon.set_size_request(22, 22)
            h_icon.set_valign(Gtk.Align.CENTER)
            h_conn = bool(hotspot.get('connected'))
            h_fg = _rgb01(pal['accent_outline'] if h_conn else pal['fg_secondary'], 1.0)
            h_icon.connect('draw', lambda _a, ctx, _fg=h_fg: (_draw_bt_category_icon(ctx, 'phone', 11.0, 11.0, 15.0, _fg), True)[1])
            h_row.pack_start(h_icon, False, False, 0)

            h_info = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
            h_info.set_valign(Gtk.Align.CENTER)
            h_name_str = str(hotspot.get('name') or 'Phone')
            h_name = Gtk.Label(label=h_name_str, xalign=0)
            h_name.set_ellipsize(Pango.EllipsizeMode.END)
            h_name.get_style_context().add_class('conn-name')
            h_info.pack_start(h_name, False, False, 0)
            parts = []
            bat = hotspot.get('battery')
            if isinstance(bat, int) and 0 <= bat <= 100:
                parts.append(f'{bat}%')
            net_type = str(hotspot.get('networkType') or '').strip()
            if net_type:
                parts.append(net_type)
            if h_conn:
                parts.append('Connected')
            h_sub_str = ' · '.join(parts) if parts else ('Connected' if h_conn else 'Available')
            h_sub = Gtk.Label(label=h_sub_str, xalign=0)
            h_sub.get_style_context().add_class('conn-meta')
            h_info.pack_start(h_sub, False, False, 0)
            h_row.pack_start(h_info, True, True, 0)

            h_verb = 'Disconnect' if h_conn else 'Connect Hotspot'
            h_btn = Gtk.Button(label=h_verb)
            h_btn.set_valign(Gtk.Align.CENTER)
            h_btn.get_style_context().add_class('conn-btn')
            if not h_conn:
                h_btn.get_style_context().add_class('conn-primary')
            h_btn.get_accessible().set_name(f'Phone Hotspot: {h_name_str}, {h_sub_str}, {h_verb}')
            h_id = str(hotspot.get('deviceId') or '')
            h_btn.connect('clicked', lambda *_b, d=h_id, c=(not h_conn): self.toggle_phone_hotspot(d, c))
            h_row.pack_end(h_btn, False, False, 0)
            self._focusables.append(h_btn)
            self.content.pack_start(h_row, False, False, 0)

        # VPN / WireGuard section
        if st['vpns']:
            div_vpn = Gtk.Box()
            div_vpn.get_style_context().add_class('conn-divider')
            self.content.pack_start(div_vpn, False, False, 1)

            v_sec = Gtk.Label(label='VPN', xalign=0)
            v_sec.get_style_context().add_class('conn-section')
            self.content.pack_start(v_sec, False, False, 0)

            for vpn in st['vpns']:
                v_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
                v_row.get_style_context().add_class('conn-row')
                v_icon = Gtk.DrawingArea()
                v_icon.set_size_request(22, 22)
                v_icon.set_valign(Gtk.Align.CENTER)
                v_active = bool(vpn.get('active'))
                v_fg = _rgb01(pal['accent_outline'] if v_active else pal['fg_secondary'], 1.0)
                v_icon.connect('draw', lambda _a, ctx, _fg=v_fg: (_draw_vpn_icon(ctx, 11.0, 11.0, 15.0, _fg), True)[1])
                v_row.pack_start(v_icon, False, False, 0)
                v_info = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
                v_name = Gtk.Label(label=vpn.get('name') or 'VPN', xalign=0)
                v_name.set_ellipsize(Pango.EllipsizeMode.END)
                v_name.get_style_context().add_class('conn-name')
                v_info.pack_start(v_name, False, False, 0)
                v_sub = Gtk.Label(label=f'{vpn.get("type", "VPN")} · {"Connected" if v_active else "Off"}', xalign=0)
                v_sub.get_style_context().add_class('conn-meta')
                v_info.pack_start(v_sub, False, False, 0)
                v_row.pack_start(v_info, True, True, 0)
                v_sw = Gtk.Switch()
                v_sw.set_valign(Gtk.Align.CENTER)
                v_sw.get_accessible().set_name(f'VPN {vpn.get("name", "VPN")}')
                self._syncing_vpns = True
                v_sw.set_active(v_active)
                self._syncing_vpns = False
                v_uuid = vpn.get('uuid') or ''
                v_sw.connect('state-set', self._on_vpn_switch, v_uuid)
                v_row.pack_end(v_sw, False, False, 0)
                self._focusables.append(v_sw)
                self.content.pack_start(v_row, False, False, 0)

        if st['error']:
            err_lbl = Gtk.Label(label=st['error'], xalign=0)
            err_lbl.set_line_wrap(True)
            err_lbl.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
            err_lbl.set_max_width_chars(36)
            err_lbl.get_style_context().add_class('conn-error')
            self.content.pack_start(err_lbl, False, False, 0)

        div_end = Gtk.Box()
        div_end.get_style_context().add_class('conn-divider')
        self.content.pack_start(div_end, False, False, 1)

        footer = Gtk.Button(label='Network Settings…')
        footer.get_style_context().add_class('conn-footer')
        footer.get_accessible().set_name('Network Settings')
        footer.connect('clicked', lambda *_: self.open_settings())
        self.content.pack_start(footer, False, False, 0)
        self._focusables.append(footer)

        if self._spinner_areas and not self._is_reduced():
            self._spin_timer = GLib.timeout_add(40, self._tick_spinner)
        self.content.show_all()
