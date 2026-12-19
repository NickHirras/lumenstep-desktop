# SPDX-License-Identifier: GPL-2.0-or-later
"""Power settings page and panel battery indicator for the LumenStep shell."""
import math
import os
from pathlib import Path
import socket
import cairo
import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk, GLib, Gdk

SYS_ROOT = Path('/sys')
PROC_ROOT = Path('/proc')
_CSS_SCREENS = set()
_STYLE_DATA = b"""
#bar button.indicator > label,
#bar button.indicator > box > label,
#bar button.indicator > widget > box > label {color:white; font:12px Inter;}
#bar button.indicator > image,
#bar button.indicator > box > image,
#bar button.indicator > widget > box > image {color:white;}
#preferences .power-warning {color:#9a3412; font:13px Inter;}
#preferences button.power-btn {
    border-radius: 8px;
    border: 1px solid rgba(100,115,139,.45);
    padding: 6px 14px;
    transition: background-color 80ms ease-out, border-radius 80ms ease-out;
}
#preferences button.power-btn:active {border-radius: 5px;}
"""


def _ensure_css():
    screen = Gdk.Screen.get_default()
    if screen is None or screen in _CSS_SCREENS:
        return
    provider = Gtk.CssProvider()
    provider.load_from_data(_STYLE_DATA)
    Gtk.StyleContext.add_provider_for_screen(screen, provider, 802)
    _CSS_SCREENS.add(screen)


def _read_text(path):
    try:
        return path.read_text(encoding='utf-8', errors='replace').strip()
    except OSError:
        return None


def _read_int(path):
    text = _read_text(path)
    if text is None:
        return None
    try:
        return int(text)
    except ValueError:
        return None


def _icon(name, size=Gtk.IconSize.MENU):
    return Gtk.Image.new_from_icon_name(name, size)


def _label(text, style=''):
    widget = Gtk.Label(label=text, xalign=0)
    widget.set_line_wrap(True)
    widget.set_max_width_chars(48)
    if style:
        widget.get_style_context().add_class(style)
    return widget


def _row(box, name, control):
    line = Gtk.Box(spacing=16)
    line.set_name('setting-row')
    line.pack_start(_label(name), True, True, 0)
    line.pack_end(control, False, False, 0)
    box.pack_start(line, False, False, 0)
    return control


def _button(text, action):
    widget = Gtk.Button(label=text)
    widget.get_style_context().add_class('power-btn')
    widget.connect('clicked', lambda *_: action())
    return widget


def read_battery(sysfs=SYS_ROOT):
    """Read system battery and AC adapter state from sysfs (read-only)."""
    supply_dir = Path(sysfs) / 'class' / 'power_supply'
    batteries = []
    ac_states = []
    try:
        entries = sorted(supply_dir.iterdir(), key=lambda p: p.name)
    except OSError:
        entries = []

    for entry in entries:
        if not entry.is_dir():
            continue
        kind = _read_text(entry / 'type')
        if kind == 'Battery':
            if _read_text(entry / 'scope') == 'Device':
                continue
            if _read_int(entry / 'present') == 0:
                continue
            status = _read_text(entry / 'status') or 'Unknown'
            cap = _read_int(entry / 'capacity')
            now = _read_int(entry / 'energy_now')
            full = _read_int(entry / 'energy_full')
            unit = 'energy'
            if now is None or full is None or full <= 0:
                now = _read_int(entry / 'charge_now')
                full = _read_int(entry / 'charge_full')
                unit = 'charge'
            if cap is None and now is not None and full is not None and full > 0:
                cap = round(now * 100 / full)
            if cap is not None:
                cap = max(0, min(100, cap))
            batteries.append({
                'name': entry.name,
                'status': status,
                'capacity': cap,
                'now': now if (now is not None and full is not None and full > 0) else None,
                'full': full if (now is not None and full is not None and full > 0) else None,
                'unit': unit,
            })
        elif kind == 'Mains':
            online = _read_int(entry / 'online')
            if online is not None:
                ac_states.append(online == 1)

    ac_online = any(ac_states) if ac_states else None
    if not batteries:
        return {'present': False, 'capacity': None, 'status': 'None', 'ac_online': ac_online}

    statuses = [b['status'] for b in batteries]
    if 'Charging' in statuses:
        status = 'Charging'
    elif 'Discharging' in statuses:
        status = 'Discharging'
    elif all(s == 'Full' for s in statuses):
        status = 'Full'
    elif 'Not charging' in statuses:
        status = 'Not charging'
    else:
        status = statuses[0] if statuses else 'Unknown'

    units = {b['unit'] for b in batteries if b['full'] is not None}
    if len(batteries) > 1 and len(units) == 1 and all(b['full'] is not None for b in batteries):
        total_full = sum(b['full'] for b in batteries)
        total_now = sum(b['now'] for b in batteries)
        capacity = max(0, min(100, round(total_now * 100 / total_full))) if total_full > 0 else None
    else:
        caps = [b['capacity'] for b in batteries if b['capacity'] is not None]
        capacity = max(0, min(100, round(sum(caps) / len(caps)))) if caps else None

    return {'present': True, 'capacity': capacity, 'status': status, 'ac_online': ac_online}


def read_backlight(sysfs=SYS_ROOT):
    """Read the first sorted backlight device under /sys/class/backlight (read-only)."""
    backlight_dir = Path(sysfs) / 'class' / 'backlight'
    try:
        entries = [p for p in sorted(backlight_dir.iterdir(), key=lambda p: p.name) if p.is_dir()]
    except OSError:
        return None
    if not entries:
        return None

    device = entries[0]
    maximum = _read_int(device / 'max_brightness')
    if maximum is None or maximum <= 0:
        return None
    current = _read_int(device / 'brightness')
    if current is None:
        current = _read_int(device / 'actual_brightness')
    if current is None:
        return None

    percent = max(1, min(100, round(current * 100 / maximum)))
    return {'device': device.name, 'percent': percent, 'raw': current, 'max': maximum}


def read_kbd_backlight(sysfs=SYS_ROOT):
    """Read the first sorted keyboard backlight LED under /sys/class/leds (read-only)."""
    leds_dir = Path(sysfs) / 'class' / 'leds'
    try:
        entries = [
            p for p in sorted(leds_dir.iterdir(), key=lambda p: p.name)
            if p.is_dir() and 'kbd_backlight' in p.name
        ]
    except OSError:
        return None
    if not entries:
        return None

    device = entries[0]
    maximum = _read_int(device / 'max_brightness')
    if maximum is None or maximum <= 0:
        return None
    current = _read_int(device / 'brightness')
    if current is None or current < 0:
        return None

    percent = max(0, min(100, round(current * 100 / maximum)))
    return {'device': device.name, 'percent': percent, 'raw': current, 'max': maximum}


def read_lid(sysfs=SYS_ROOT, procfs=PROC_ROOT):
    """Read lid open/closed state via ACPI procfs and lid switch presence via sysfs."""
    lid_dir = Path(procfs) / 'acpi' / 'button' / 'lid'
    try:
        entries = sorted(lid_dir.iterdir(), key=lambda p: p.name)
    except OSError:
        entries = []
    for entry in entries:
        if not entry.is_dir():
            continue
        text = _read_text(entry / 'state')
        if not text:
            continue
        for line in text.splitlines():
            value = line.split(':', 1)[-1].strip().lower()
            if value in ('open', 'closed'):
                return {'present': True, 'state': value.capitalize()}

    input_dir = Path(sysfs) / 'class' / 'input'
    try:
        inputs = sorted(input_dir.iterdir(), key=lambda p: p.name)
    except OSError:
        inputs = []
    for entry in inputs:
        sw = _read_text(entry / 'capabilities' / 'sw')
        if not sw:
            continue
        try:
            # Linux prints input bitmaps MSB-first; SW_LID is bit 0 of the lowest word.
            if int(sw.split()[-1], 16) & 1:
                return {'present': True, 'state': None}
        except ValueError:
            continue

    acpi_dir = Path(sysfs) / 'bus' / 'acpi' / 'devices'
    try:
        for entry in sorted(acpi_dir.iterdir(), key=lambda p: p.name):
            if entry.name.startswith('PNP0C0D'):
                return {'present': True, 'state': None}
    except OSError:
        pass

    return {'present': False, 'state': None}


def read_power_state(sysfs=SYS_ROOT, procfs=PROC_ROOT):
    """Read battery, backlight and lid hardware state without mutating the host."""
    return {
        'battery': read_battery(sysfs),
        'backlight': read_backlight(sysfs),
        'lid': read_lid(sysfs, procfs),
    }


def battery_icon_name(capacity, status):
    """Return a valid Adwaita symbolic icon name for the given battery state."""
    if capacity is None:
        return 'battery-missing-symbolic'
    level = min(100, max(0, round(capacity / 10) * 10))
    if status == 'Full':
        return 'battery-level-100-charged-symbolic'
    if status == 'Charging':
        if level >= 100:
            return 'battery-level-100-charged-symbolic'
        return f'battery-level-{level}-charging-symbolic'
    return f'battery-level-{level}-symbolic'


def format_battery(battery):
    """Return human-readable battery summary text."""
    if not battery.get('present'):
        if battery.get('ac_online'):
            return 'AC power (no battery)'
        return 'No battery detected'
    capacity = battery.get('capacity')
    status = battery.get('status') or 'Unknown'
    pct = f'{capacity}%' if capacity is not None else 'Unknown level'
    if status == 'Charging':
        return f'{pct} · Charging'
    if status == 'Discharging':
        return f'{pct} · Discharging'
    if status == 'Full':
        return f'{pct} · Full'
    if status == 'Not charging':
        if battery.get('ac_online'):
            return f'{pct} · Plugged in, not charging'
        return f'{pct} · Not charging'
    if battery.get('ac_online'):
        return f'{pct} · On AC power'
    return pct


def format_lid(lid):
    """Return human-readable lid switch status text."""
    if not lid.get('present'):
        return 'Not present'
    return lid.get('state') or 'Detected'


def send_seat_control(action, runtime=None):
    """Send a Unix datagram request to $XDG_RUNTIME_DIR/seat-control."""
    if runtime is None:
        env_runtime = os.getenv('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
        if not env_runtime:
            raise OSError('XDG_RUNTIME_DIR is not set')
        runtime_dir = Path(env_runtime)
    else:
        runtime_dir = Path(runtime)
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as channel:
        channel.settimeout(.25)
        channel.sendto(action, str(runtime_dir / 'seat-control'))


class PowerPane:
    """GTK3 Power settings page and conditional panel battery indicator."""

    def __init__(self, box, window, bar, show_power, enabled, *,
                 sysfs=None, procfs=None, runtime=None, poll_seconds=5):
        _ensure_css()
        self.box = box
        self.window = window
        self.bar = bar
        self.show_power = show_power
        self.enabled = bool(enabled)
        self.sysfs = Path(sysfs) if sysfs is not None else SYS_ROOT
        self.procfs = Path(procfs) if procfs is not None else PROC_ROOT
        self._runtime_override = Path(runtime) if runtime is not None else None

        self.updating = False
        self.data = {}
        self._brightness_timer = 0
        self._followup_timer = 0
        self._poll_timer = 0
        self.confirm_dialog = None
        self.error_dialog = None
        self.indicator = None
        self.indicator_icon = None
        self.indicator_label = None

        battery_box = Gtk.Box(spacing=8)
        self.battery_icon = _icon('ac-adapter-symbolic')
        self.battery_label = _label('Checking…', 'note')
        self.battery_bar = Gtk.DrawingArea()
        self.battery_bar.set_size_request(88, 8)
        self.battery_bar.set_valign(Gtk.Align.CENTER)
        self.battery_bar.set_no_show_all(True)
        self.battery_bar.set_visible(False)
        self.battery_bar.connect('draw', self._draw_battery_bar)
        battery_box.pack_start(self.battery_icon, False, False, 0)
        battery_box.pack_start(self.battery_label, False, False, 0)
        battery_box.pack_start(self.battery_bar, False, False, 2)
        _row(box, 'Battery', battery_box)

        self.brightness_scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 1, 100, 1)
        self.brightness_scale.set_size_request(185, -1)
        self.brightness_scale.set_value_pos(Gtk.PositionType.RIGHT)
        self.brightness_scale.set_digits(0)
        self.brightness_scale.connect('format-value', self._format_brightness)
        self.brightness_scale.connect('value-changed', self._on_brightness_changed)
        _row(box, 'Brightness', self.brightness_scale)

        self.lid_label = _label('Checking…', 'note')
        _row(box, 'Laptop lid', self.lid_label)

        self.suspend_button = _button('Suspend…', self.confirm_suspend)
        self.suspend_button.set_sensitive(self.enabled)
        _row(box, 'Sleep', self.suspend_button)

        self.lid_note = _label(
            'Lid-close behavior is owned by systemd-logind (/etc/systemd/logind.conf). '
            'LumenStep does not override system lid policy.',
            'note',
        )
        box.pack_start(self.lid_note, False, False, 0)

        if not self.enabled:
            self.seat_note = _label(
                'Brightness and suspend controls require a personal login session.',
                'note',
            )
            box.pack_start(self.seat_note, False, False, 0)
        else:
            self.seat_note = None

        self.warning = _label('', 'power-warning')
        self.warning.set_no_show_all(True)
        self.warning.set_visible(False)
        box.pack_start(self.warning, False, False, 0)

        box.connect('destroy', self._cleanup)
        self.refresh()
        if poll_seconds and poll_seconds > 0:
            self._poll_timer = GLib.timeout_add_seconds(poll_seconds, self.refresh)

    def _runtime_dir(self):
        if self._runtime_override is not None:
            return self._runtime_override
        env_runtime = os.getenv('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
        return Path(env_runtime) if env_runtime else None

    def _draw_battery_bar(self, area, ctx):
        battery = self.data.get('battery') or {}
        cap = battery.get('capacity')
        if not battery.get('present') or cap is None:
            return False
        w = max(8, area.get_allocated_width())
        h = max(6, area.get_allocated_height())
        r = h / 2.0
        fg = area.get_style_context().get_color(Gtk.StateFlags.NORMAL)
        dark = (0.2126 * fg.red + 0.7152 * fg.green + 0.0722 * fg.blue) > 0.5

        def capsule(width):
            cr = min(r, width / 2.0)
            ctx.new_sub_path()
            ctx.arc(width - cr, r, cr, -math.pi / 2, math.pi / 2)
            ctx.arc(cr, r, cr, math.pi / 2, 3 * math.pi / 2)
            ctx.close_path()

        ctx.set_source_rgba(*( (0.19, 0.22, 0.29, 1.0) if dark else (0.86, 0.89, 0.94, 1.0) ))
        capsule(w)
        ctx.fill()
        if cap > 0:
            status = battery.get('status') or ''
            charging = status in ('Charging', 'Full')
            if cap <= 10:
                fill = (1.0, 0.61, 0.66) if dark else (0.67, 0.13, 0.22)
            elif cap <= 20:
                fill = (1.0, 0.80, 0.50) if dark else (0.85, 0.47, 0.02)
            elif charging:
                fill = (0.45, 0.87, 0.68) if dark else (0.07, 0.41, 0.27)
            else:
                fill = (0.26, 0.39, 0.92) if dark else (0.09, 0.40, 0.85)
            ctx.set_source_rgb(*fill)
            capsule(min(w, max(h, round(w * (cap / 100.0)))))
            ctx.fill()
        return True

    def _format_brightness(self, _scale, value):
        if not self.data.get('backlight'):
            return 'Unavailable'
        return f'{int(round(value))}%'

    def _set_warning(self, text):
        self.warning.set_text(text)
        self.warning.set_visible(bool(text))

    def _ensure_indicator(self):
        if self.indicator is not None or self.bar is None:
            return
        btn = Gtk.Button()
        btn.get_style_context().add_class('indicator')
        btn.get_accessible().set_name('Power')
        content = Gtk.Box(spacing=4)
        self.indicator_icon = _icon('battery-missing-symbolic')
        self.indicator_label = Gtk.Label()
        self.indicator_label.set_no_show_all(True)
        content.pack_start(self.indicator_icon, False, False, 0)
        content.pack_start(self.indicator_label, False, False, 0)
        btn.add(content)
        btn.connect('clicked', self._on_indicator_clicked)
        self.bar.pack_end(btn, False, False, 0)
        self.indicator = btn

    def _on_indicator_clicked(self, *_):
        if callable(self.show_power):
            self.show_power()

    def _update_indicator(self, battery):
        if self.bar is None:
            return
        if not battery.get('present'):
            if self.indicator is not None:
                self.indicator.set_no_show_all(True)
                self.indicator.set_visible(False)
            return

        self._ensure_indicator()
        capacity = battery.get('capacity')
        status = battery.get('status') or 'Unknown'
        self.indicator_icon.set_from_icon_name(
            battery_icon_name(capacity, status), Gtk.IconSize.MENU)
        if capacity is not None:
            self.indicator_label.set_text(f'{capacity}%')
            self.indicator_label.set_visible(True)
        else:
            self.indicator_label.set_text('')
            self.indicator_label.set_visible(False)

        tooltip = f'Battery: {format_battery(battery)}'
        self.indicator.set_tooltip_text(tooltip)
        self.indicator.get_accessible().set_name(
            f'Battery {capacity}%' if capacity is not None else 'Battery')
        self.indicator.set_no_show_all(False)
        self.indicator.show_all()

    def _check_power_failed(self):
        runtime_dir = self._runtime_dir()
        if runtime_dir is None:
            return
        marker = runtime_dir / 'power-failed'
        if not marker.exists():
            return
        detail = _read_text(marker)
        try:
            marker.unlink(missing_ok=True)
        except OSError:
            pass
        message = detail or 'Power action failed. Check system permissions or hardware support.'
        self._set_warning(message)
        self.error(message)

    def refresh(self):
        """Read current power hardware state and failure markers and update widgets."""
        self.updating = True
        try:
            self.data = read_power_state(self.sysfs, self.procfs)
            battery = self.data['battery']
            backlight = self.data['backlight']
            lid = self.data['lid']

            if battery['present']:
                self.battery_icon.set_from_icon_name(
                    battery_icon_name(battery['capacity'], battery['status']),
                    Gtk.IconSize.MENU,
                )
            else:
                self.battery_icon.set_from_icon_name('ac-adapter-symbolic', Gtk.IconSize.MENU)
            self.battery_label.set_text(format_battery(battery))
            has_gauge = bool(battery.get('present') and battery.get('capacity') is not None)
            self.battery_bar.set_visible(has_gauge)
            if has_gauge:
                self.battery_bar.queue_draw()
            self._update_indicator(battery)

            has_backlight = backlight is not None
            self.brightness_scale.set_sensitive(self.enabled and has_backlight)
            if has_backlight:
                if not self._brightness_timer:
                    self.brightness_scale.set_value(backlight['percent'])
                tip = f"Display backlight ({backlight['device']})"
                if not self.enabled:
                    tip += ' — read-only outside personal login session'
                self.brightness_scale.set_tooltip_text(tip)
            else:
                if not self._brightness_timer:
                    self.brightness_scale.set_value(1)
                self.brightness_scale.set_tooltip_text('No controllable display backlight detected')
            self.brightness_scale.queue_draw()

            self.lid_label.set_text(format_lid(lid))
            self.suspend_button.set_sensitive(self.enabled)
            self._check_power_failed()
        finally:
            self.updating = False
        return True

    def _on_brightness_changed(self, scale):
        if self.updating or not self.enabled or not self.data.get('backlight'):
            return
        if self._brightness_timer:
            GLib.source_remove(self._brightness_timer)
        percent = max(1, min(100, int(round(scale.get_value()))))
        self._brightness_timer = GLib.timeout_add(100, self._send_brightness, percent)

    def _send_brightness(self, percent):
        self._brightness_timer = 0
        percent = max(1, min(100, int(percent)))
        self.request(f'brightness {percent}'.encode('ascii'))
        return False

    def confirm_suspend(self):
        """Show a confirmation dialog before requesting system suspend."""
        if not self.enabled:
            return
        if self.confirm_dialog is not None:
            self.confirm_dialog.present()
            return
        parent = self.window if isinstance(self.window, Gtk.Window) else None
        dialog = Gtk.MessageDialog(
            transient_for=parent,
            modal=True,
            message_type=Gtk.MessageType.WARNING,
            text='Suspend this computer?',
        )
        dialog.set_title('Suspend')
        dialog.format_secondary_text(
            'Your session will lock before sleep. Save open work in case power runs out.'
        )
        dialog.add_button('_Cancel', Gtk.ResponseType.CANCEL)
        suspend_btn = dialog.add_button('_Suspend', Gtk.ResponseType.ACCEPT)
        suspend_btn.set_use_underline(True)
        dialog.set_default_response(Gtk.ResponseType.CANCEL)
        dialog.connect('response', self._on_suspend_response)
        self.confirm_dialog = dialog
        dialog.show_all()

    def _on_suspend_response(self, dialog, response):
        if self.confirm_dialog is dialog:
            self.confirm_dialog = None
        dialog.destroy()
        if response == Gtk.ResponseType.ACCEPT:
            self.request(b'suspend')

    def request(self, action):
        """Send an ASCII control datagram to $XDG_RUNTIME_DIR/seat-control."""
        if not self.enabled:
            return False
        self._set_warning('')
        try:
            send_seat_control(action, self._runtime_dir())
        except OSError as exc:
            message = f'Power request failed: {exc}'
            self._set_warning(message)
            self.error(message)
            return False
        if self._followup_timer:
            GLib.source_remove(self._followup_timer)
        self._followup_timer = GLib.timeout_add(300, self._followup_refresh)
        return True

    def _followup_refresh(self):
        self._followup_timer = 0
        self.refresh()
        return False

    def error(self, text):
        """Display a non-blocking error dialog for power failures."""
        if self.error_dialog is not None:
            self.error_dialog.destroy()
            self.error_dialog = None
        parent = self.window if isinstance(self.window, Gtk.Window) else None
        dialog = Gtk.MessageDialog(
            transient_for=parent,
            modal=False,
            message_type=Gtk.MessageType.ERROR,
            text=text,
            buttons=Gtk.ButtonsType.CLOSE,
        )
        dialog.connect('response', self._on_error_response)
        self.error_dialog = dialog
        dialog.show_all()

    def _on_error_response(self, dialog, _response):
        if self.error_dialog is dialog:
            self.error_dialog = None
        dialog.destroy()

    def _cleanup(self, *_):
        for attr in ('_poll_timer', '_brightness_timer', '_followup_timer'):
            source = getattr(self, attr)
            if source:
                GLib.source_remove(source)
                setattr(self, attr, 0)
        for attr in ('confirm_dialog', 'error_dialog'):
            dialog = getattr(self, attr)
            if dialog is not None:
                dialog.destroy()
                setattr(self, attr, None)
