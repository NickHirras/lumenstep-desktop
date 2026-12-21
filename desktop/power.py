# SPDX-License-Identifier: GPL-2.0-or-later
"""Power settings page and panel battery indicator for the LumenStep shell."""
import io
import json
import math
import os
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import tempfile
import time
import wave
import cairo
import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, Gtk, GLib, Gdk

SYS_ROOT = Path('/sys')
PROC_ROOT = Path('/proc')


def _load_power_tokens():
    here = Path(__file__).resolve().parent
    for candidate in (here / 'tokens.json', here.parent / 'docs/hig/tokens.json',
                      Path('/opt/lumen/tokens.json')):
        try:
            data = json.loads(candidate.read_text(encoding='utf-8'))
            if isinstance(data.get('power'), dict):
                return data['power']
        except (OSError, ValueError, TypeError):
            continue
    return {
        'lowPercent': 20, 'recoverPercent': 25, 'criticalPercent': 10,
        'saverBrightnessPercent': 60, 'saverBrightnessFloor': 15, 'criticalBrightnessCap': 15,
    }


POWER_TOKENS = _load_power_tokens()
LOW_BATTERY_PERCENT = int(POWER_TOKENS['lowPercent'])
RECOVER_BATTERY_PERCENT = int(POWER_TOKENS['recoverPercent'])
CRITICAL_BATTERY_PERCENT = int(POWER_TOKENS['criticalPercent'])
SAVER_BRIGHTNESS_PERCENT = int(POWER_TOKENS['saverBrightnessPercent'])
SAVER_BRIGHTNESS_FLOOR = int(POWER_TOKENS['saverBrightnessFloor'])
CRITICAL_BRIGHTNESS_CAP = int(POWER_TOKENS['criticalBrightnessCap'])

PROFILE_ORDER = ('power-saver', 'balanced', 'performance')
PROFILE_LABELS = {
    'power-saver': 'Power Saver',
    'balanced': 'Balanced',
    'performance': 'Performance',
}
PROFILE_SHORT_LABELS = {
    'power-saver': 'Saver',
    'balanced': 'Balanced',
    'performance': 'Performance',
}
POWER_PROFILE_ENDPOINTS = (
    ('org.freedesktop.UPower.PowerProfiles', '/org/freedesktop/UPower/PowerProfiles'),
    ('net.hadess.PowerProfiles', '/net/hadess/PowerProfiles'),
)
UPOWER_DISPLAY_DEVICE = (
    'org.freedesktop.UPower',
    '/org/freedesktop/UPower/devices/DisplayDevice',
    'org.freedesktop.UPower.Device',
)
MAX_BATTERY_ESTIMATE_SECONDS = 24 * 3600
_RATE_HISTORY = {}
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


def _read_positive_magnitude(path):
    value = _read_int(path)
    if value is None or value == 0:
        return None
    return abs(value)


def smooth_battery_rate(history, key, status, rate, now_mono, *, alpha=0.35, max_gap=60.0):
    """Smooth live sysfs power/current readings across polls without blending status transitions."""
    if rate is None or rate <= 0:
        return None
    prev = history.get(key)
    if prev is not None:
        prev_rate, prev_status, prev_ts = prev
        if prev_status == status and 0 <= (now_mono - prev_ts) <= max_gap:
            smoothed = max(1, round(prev_rate * (1.0 - alpha) + rate * alpha))
        else:
            smoothed = rate
    else:
        smoothed = rate
    history[key] = (smoothed, status, now_mono)
    return smoothed


def _sanitize_estimate_seconds(seconds, *, status=None, capacity=None):
    if (seconds is None or isinstance(seconds, bool)
            or not isinstance(seconds, (int, float)) or not math.isfinite(seconds)):
        return None
    sec = int(round(seconds))
    if sec <= 0 or sec > MAX_BATTERY_ESTIMATE_SECONDS:
        return None
    if sec < 60:
        if status == 'Discharging' and capacity is not None and capacity > 5:
            return None
        if status == 'Charging' and capacity is not None and capacity < 95:
            return None
        sec = 60
    return sec


def format_battery_duration(seconds):
    """Format an estimated battery duration calmly ('45 min', '1 hr', '1 hr 15 min')."""
    if (seconds is None or isinstance(seconds, bool)
            or not isinstance(seconds, (int, float)) or not math.isfinite(seconds)):
        return None
    if seconds <= 0 or seconds > MAX_BATTERY_ESTIMATE_SECONDS:
        return None
    minutes = max(1, round(seconds / 60))
    if minutes >= 60:
        minutes = max(60, round(minutes / 5) * 5)
    if minutes > (MAX_BATTERY_ESTIMATE_SECONDS // 60):
        return None
    hours, rem = divmod(minutes, 60)
    if hours <= 0:
        return f'{rem} min'
    if rem == 0:
        return f'{hours} hr'
    return f'{hours} hr {rem} min'


def read_upower_display_device(*, bus=None, enabled=True):
    """Query UPower's smoothed DisplayDevice estimate without auto-starting an absent service."""
    if not enabled:
        return None
    try:
        conn = bus if bus is not None else Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    except GLib.Error:
        return None
    service, obj_path, iface = UPOWER_DISPLAY_DEVICE
    try:
        reply = conn.call_sync(
            service, obj_path, 'org.freedesktop.DBus.Properties', 'GetAll',
            GLib.Variant('(s)', (iface,)), GLib.VariantType.new('(a{sv})'),
            Gio.DBusCallFlags.NO_AUTO_START, 500, None,
        )
        props = reply.unpack()[0]
    except (GLib.Error, TypeError, ValueError, IndexError):
        return None
    if not isinstance(props, dict):
        return None
    raw_state = props.get('State')
    state = raw_state if isinstance(raw_state, int) and not isinstance(raw_state, bool) else None
    raw_tte = props.get('TimeToEmpty')
    tte = raw_tte if isinstance(raw_tte, int) and not isinstance(raw_tte, bool) and raw_tte > 0 else None
    raw_ttf = props.get('TimeToFull')
    ttf = raw_ttf if isinstance(raw_ttf, int) and not isinstance(raw_ttf, bool) and raw_ttf > 0 else None
    return {'state': state, 'time_to_empty': tte, 'time_to_full': ttf}


def read_battery(sysfs=SYS_ROOT, *, bus=None, upower=None):
    """Read system battery and AC adapter state from sysfs (read-only), with optional UPower smoothing."""
    sysfs_path = Path(sysfs)
    is_live_sysfs = (sysfs_path == Path('/sys'))
    supply_dir = sysfs_path / 'class' / 'power_supply'
    batteries = []
    ac_states = []
    now_mono = time.monotonic()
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
            valid_qty = (now is not None and full is not None and now >= 0 and full > 0)
            if cap is None and valid_qty:
                cap = round(now * 100 / full)
            if cap is not None:
                cap = max(0, min(100, cap))
            raw_rate = None
            if status in ('Charging', 'Discharging'):
                if unit == 'energy':
                    raw_rate = (_read_positive_magnitude(entry / 'power_avg')
                                or _read_positive_magnitude(entry / 'power_now'))
                    if raw_rate is None:
                        cur = (_read_positive_magnitude(entry / 'current_avg')
                               or _read_positive_magnitude(entry / 'current_now'))
                        volt = _read_positive_magnitude(entry / 'voltage_now')
                        if cur and volt:
                            raw_rate = round(cur * volt / 1_000_000) or None
                else:
                    raw_rate = (_read_positive_magnitude(entry / 'current_avg')
                                or _read_positive_magnitude(entry / 'current_now'))
            rate = (smooth_battery_rate(_RATE_HISTORY, entry.name, status, raw_rate, now_mono)
                    if is_live_sysfs else raw_rate)
            target_full = full if valid_qty else None
            if target_full is not None:
                stop_pct = (_read_int(entry / 'charge_control_end_threshold')
                            or _read_int(entry / 'charge_stop_threshold'))
                if stop_pct is not None and 1 <= stop_pct < 100:
                    threshold_full = round(target_full * stop_pct / 100)
                    if now < threshold_full:
                        target_full = threshold_full
            batteries.append({
                'name': entry.name,
                'status': status,
                'capacity': cap,
                'now': now if valid_qty else None,
                'full': full if valid_qty else None,
                'target_full': target_full,
                'rate': rate,
                'unit': unit,
            })
        elif kind == 'Mains':
            online = _read_int(entry / 'online')
            if online is not None:
                ac_states.append(online == 1)

    ac_online = any(ac_states) if ac_states else None
    if not batteries:
        return {
            'present': False, 'capacity': None, 'status': 'None', 'ac_online': ac_online,
            'time_to_empty': None, 'time_to_full': None,
        }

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

    time_to_empty = None
    time_to_full = None
    use_upower = (bus is not None or is_live_sysfs) if upower is None else bool(upower)
    if status in ('Charging', 'Discharging') and use_upower:
        up = read_upower_display_device(bus=bus, enabled=True)
        if up is not None:
            if status == 'Discharging' and up['state'] in (2, None) and up['time_to_empty']:
                time_to_empty = _sanitize_estimate_seconds(
                    up['time_to_empty'], status=status, capacity=capacity,
                )
            elif status == 'Charging' and up['state'] in (1, None) and up['time_to_full']:
                time_to_full = _sanitize_estimate_seconds(
                    up['time_to_full'], status=status, capacity=capacity,
                )

    if len(units) == 1 and all(b['full'] is not None for b in batteries):
        if status == 'Discharging' and time_to_empty is None:
            total_now = sum(b['now'] for b in batteries if b['now'] is not None)
            total_rate = sum(b['rate'] for b in batteries if b['status'] == 'Discharging' and b['rate'])
            if total_now > 0 and total_rate > 0:
                time_to_empty = _sanitize_estimate_seconds(
                    total_now * 3600 / total_rate, status=status, capacity=capacity,
                )
        elif status == 'Charging' and time_to_full is None:
            remaining = sum(
                max(0, b['target_full'] - b['now'])
                for b in batteries
                if b['now'] is not None and b['target_full'] is not None and b['status'] != 'Full'
            )
            total_rate = sum(b['rate'] for b in batteries if b['status'] == 'Charging' and b['rate'])
            if remaining > 0 and total_rate > 0:
                time_to_full = _sanitize_estimate_seconds(
                    remaining * 3600 / total_rate, status=status, capacity=capacity,
                )

    return {
        'present': True,
        'capacity': capacity,
        'status': status,
        'ac_online': ac_online,
        'time_to_empty': time_to_empty,
        'time_to_full': time_to_full,
    }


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
        'kbd_backlight': read_kbd_backlight(sysfs),
        'lid': read_lid(sysfs, procfs),
    }


def battery_icon_name(capacity, status):
    """Return a valid Adwaita symbolic icon name for the given battery state."""
    if capacity is None:
        return 'battery-missing-symbolic'
    if status == 'Full':
        return 'battery-level-100-charged-symbolic'
    if status == 'Charging':
        level = min(100, max(0, round(capacity / 10) * 10))
        if level >= 100:
            return 'battery-level-100-charged-symbolic'
        return f'battery-level-{level}-charging-symbolic'
    if capacity <= 0:
        level = 0
    elif capacity <= CRITICAL_BATTERY_PERCENT:
        level = 10
    elif capacity <= LOW_BATTERY_PERCENT:
        level = 20
    else:
        level = min(100, max(30, round(capacity / 10) * 10))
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
        duration = format_battery_duration(
            _sanitize_estimate_seconds(battery.get('time_to_full'), status='Charging', capacity=capacity)
        )
        if duration:
            return f'{pct} · {duration} until full'
        return f'{pct} · Charging'
    if status == 'Discharging':
        duration = format_battery_duration(
            _sanitize_estimate_seconds(battery.get('time_to_empty'), status='Discharging', capacity=capacity)
        )
        if duration:
            return f'{pct} · {duration} left'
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


def _atomic_write_json(path, payload):
    target = Path(path)
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(dir=str(target.parent), prefix='.power-')
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, 'w', encoding='utf-8') as handle:
            json.dump(payload, handle)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_name, target)
    except Exception:
        Path(tmp_name).unlink(missing_ok=True)
        raise


def default_power_pref_path():
    base = Path(os.getenv('XDG_CONFIG_HOME') or (Path.home() / '.config'))
    return base / 'lumenstep-power.json'


def load_power_preferences(path=None):
    """Load persistent user power preferences, defaulting auto_saver to True."""
    target = Path(path) if path is not None else default_power_pref_path()
    try:
        raw = json.loads(target.read_text(encoding='utf-8'))
        if isinstance(raw, dict) and isinstance(raw.get('auto_saver'), bool):
            return {'auto_saver': raw['auto_saver']}
    except (OSError, ValueError, TypeError):
        pass
    return {'auto_saver': True}


def save_power_preferences(prefs, path=None):
    target = Path(path) if path is not None else default_power_pref_path()
    clean = {'auto_saver': bool(prefs.get('auto_saver', True))}
    _atomic_write_json(target, clean)
    return clean


def read_power_profiles(*, bus=None, enabled=True):
    """Query power-profiles-daemon without auto-starting an absent service."""
    empty = {'available': False, 'profiles': [], 'active': None}
    if not enabled:
        return empty
    try:
        conn = bus if bus is not None else Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    except GLib.Error:
        return empty
    for service, obj_path in POWER_PROFILE_ENDPOINTS:
        try:
            reply = conn.call_sync(
                service, obj_path, 'org.freedesktop.DBus.Properties', 'GetAll',
                GLib.Variant('(s)', (service,)), GLib.VariantType.new('(a{sv})'),
                Gio.DBusCallFlags.NO_AUTO_START, 1000, None,
            )
            props = reply.unpack()[0]
        except (GLib.Error, TypeError, ValueError, IndexError):
            continue
        raw_profiles = props.get('Profiles') or ()
        advertised = {
            row.get('Profile')
            for row in raw_profiles
            if isinstance(row, dict) and isinstance(row.get('Profile'), str)
        }
        ordered = [p for p in PROFILE_ORDER if p in advertised]
        active = props.get('ActiveProfile')
        if not ordered and active in PROFILE_ORDER:
            ordered = [p for p in PROFILE_ORDER if p in {'power-saver', 'balanced', active}]
        if ordered and active in ordered:
            return {'available': True, 'profiles': ordered, 'active': active}
    return empty


def set_power_profile(profile, *, bus=None, enabled=True):
    """Switch ActiveProfile on power-profiles-daemon when available."""
    if not enabled or profile not in PROFILE_ORDER:
        return False
    try:
        conn = bus if bus is not None else Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    except GLib.Error:
        return False
    for service, obj_path in POWER_PROFILE_ENDPOINTS:
        try:
            conn.call_sync(
                service, obj_path, 'org.freedesktop.DBus.Properties', 'Set',
                GLib.Variant('(ssv)', (service, 'ActiveProfile', GLib.Variant('s', profile))),
                None, Gio.DBusCallFlags.NO_AUTO_START, 1500, None,
            )
            return True
        except GLib.Error:
            continue
    return False


def build_battery_tone_wav(level='low', sample_rate=44100):
    """Synthesize a warm descending low-battery or critical-battery tone as 16-bit PCM WAV."""
    if level == 'critical':
        # Crisp three-note descending motif: C5 -> A4 -> D4.
        notes = (
            (0.00, 0.17, 523.25, 0.36),
            (0.14, 0.31, 440.00, 0.38),
            (0.28, 0.58, 293.66, 0.42),
        )
        duration = 0.58
    else:
        # Gentle two-note descending fourth: A4 -> E4.
        notes = (
            (0.00, 0.21, 440.00, 0.31),
            (0.16, 0.44, 329.63, 0.34),
        )
        duration = 0.44

    total_frames = int(round(duration * sample_rate))
    attack = 0.006
    fade_out = 0.018
    pcm = bytearray(total_frames * 2)
    tau = math.tau

    for idx in range(total_frames):
        t = idx / sample_rate
        sample = 0.0
        for start, end, freq, amp in notes:
            if t < start or t > end:
                continue
            dt = t - start
            span = end - start
            if dt < attack:
                env = 0.5 * (1.0 - math.cos(math.pi * dt / attack))
            else:
                env = math.exp(-5.2 * (dt - attack) / max(0.08, span))
            rem = end - t
            if rem < fade_out:
                env *= max(0.0, rem / fade_out)
            fundamental = math.sin(tau * freq * dt)
            harmonic2 = 0.24 * math.exp(-7.0 * dt) * math.sin(tau * (2.0 * freq) * dt)
            harmonic3 = 0.08 * math.exp(-12.0 * dt) * math.sin(tau * (3.0 * freq) * dt)
            sample += amp * env * (fundamental + harmonic2 + harmonic3)
        clamped = max(-0.95, min(0.95, sample))
        struct.pack_into('<h', pcm, idx * 2, int(round(clamped * 32767)))

    buf = io.BytesIO()
    with wave.open(buf, 'wb') as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(bytes(pcm))
    return buf.getvalue()


def ensure_battery_tone_wav(runtime_dir, level='low'):
    kind = 'critical' if level == 'critical' else 'low'
    folder = Path(runtime_dir)
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    wav_path = folder / f'battery-{kind}.wav'
    if not wav_path.is_file():
        data = build_battery_tone_wav(kind)
        fd, tmp_name = tempfile.mkstemp(dir=str(folder), prefix=f'.battery-{kind}-', suffix='.wav')
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, 'wb') as handle:
                handle.write(data)
            os.replace(tmp_name, wav_path)
        except Exception:
            Path(tmp_name).unlink(missing_ok=True)
            raise
    return wav_path


def play_battery_tone(level='low', *, runtime_dir=None, runner=None, which=None):
    """Play the low-battery or critical-battery WAV asynchronously."""
    if runtime_dir is None:
        env_runtime = os.getenv('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
        if not env_runtime:
            return False
        runtime_dir = Path(env_runtime)
    try:
        wav_path = ensure_battery_tone_wav(runtime_dir, level)
    except OSError:
        return False
    find_bin = shutil.which if which is None else which
    spawn = subprocess.Popen if runner is None else runner
    for player in ('paplay', 'pw-play', 'aplay'):
        binary = find_bin(player)
        if not binary:
            continue
        try:
            spawn(
                [binary, str(wav_path)],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return True
        except OSError:
            continue
    return False


class BatterySaver:
    """Coordinate proactive low-battery power saving, manual overrides and AC restoration."""

    def __init__(self, *, pref_path=None, state_path=None, send_seat=None,
                 set_profile=None, on_hazard=None, on_clear_hazard=None):
        self.pref_path = Path(pref_path) if pref_path is not None else None
        self.state_path = Path(state_path) if state_path is not None else None
        self._send_seat = send_seat or send_seat_control
        self._set_profile = set_profile or (lambda prof: set_power_profile(prof, enabled=True))
        self._on_hazard = on_hazard
        self._on_clear_hazard = on_clear_hazard

        prefs = load_power_preferences(self.pref_path) if self.pref_path else {'auto_saver': True}
        self.auto_saver = prefs['auto_saver']
        self.saver_active = False
        self.alert_stage = 'none'
        self.saved_brightness = None
        self.applied_brightness = None
        self.brightness_device = ''
        self.brightness_overridden = False
        self.saved_kbd_brightness = None
        self.applied_kbd_brightness = None
        self.kbd_device = ''
        self.kbd_overridden = False
        self.saved_profile = None
        self.applied_profile = None
        self.profile_overridden = False
        self._brightness_grace = 0
        self._profile_grace = 0
        self._load_runtime_state()

    def _load_runtime_state(self):
        if self.state_path is None:
            return
        try:
            raw = json.loads(self.state_path.read_text(encoding='utf-8'))
            if not isinstance(raw, dict):
                return
        except (OSError, ValueError):
            return
        self.saver_active = raw.get('saver_active') is True
        stage = raw.get('alert_stage')
        if stage in ('none', 'low', 'critical'):
            self.alert_stage = stage
        for attr in ('saved_brightness', 'applied_brightness',
                     'saved_kbd_brightness', 'applied_kbd_brightness'):
            val = raw.get(attr)
            if type(val) is int and 0 <= val <= 100:
                setattr(self, attr, val)
        for attr in ('brightness_device', 'kbd_device'):
            val = raw.get(attr)
            if isinstance(val, str):
                setattr(self, attr, val)
        for attr in ('brightness_overridden', 'kbd_overridden', 'profile_overridden'):
            setattr(self, attr, raw.get(attr) is True)
        for attr in ('saved_profile', 'applied_profile'):
            val = raw.get(attr)
            if val in PROFILE_ORDER:
                setattr(self, attr, val)

    def _save_runtime_state(self):
        if self.state_path is None:
            return
        if not self.saver_active and self.alert_stage == 'none':
            try:
                self.state_path.unlink(missing_ok=True)
            except OSError:
                pass
            return
        payload = {
            'saver_active': self.saver_active,
            'alert_stage': self.alert_stage,
            'saved_brightness': self.saved_brightness,
            'applied_brightness': self.applied_brightness,
            'brightness_device': self.brightness_device,
            'brightness_overridden': self.brightness_overridden,
            'saved_kbd_brightness': self.saved_kbd_brightness,
            'applied_kbd_brightness': self.applied_kbd_brightness,
            'kbd_device': self.kbd_device,
            'kbd_overridden': self.kbd_overridden,
            'saved_profile': self.saved_profile,
            'applied_profile': self.applied_profile,
            'profile_overridden': self.profile_overridden,
        }
        try:
            _atomic_write_json(self.state_path, payload)
        except OSError:
            pass

    def _clear_saver_fields(self):
        self.saver_active = False
        self.saved_brightness = None
        self.applied_brightness = None
        self.brightness_device = ''
        self.brightness_overridden = False
        self.saved_kbd_brightness = None
        self.applied_kbd_brightness = None
        self.kbd_device = ''
        self.kbd_overridden = False
        self.saved_profile = None
        self.applied_profile = None
        self.profile_overridden = False
        self._brightness_grace = 0
        self._profile_grace = 0

    def _request_seat(self, command):
        try:
            self._send_seat(command)
            return True
        except OSError:
            return False

    def note_manual_brightness(self, percent):
        if self.saver_active and type(percent) is int and 1 <= percent <= 100:
            self.brightness_overridden = True
            self._brightness_grace = 0
            self._save_runtime_state()

    def note_manual_profile(self, profile):
        if self.saver_active and profile in PROFILE_ORDER:
            self.profile_overridden = True
            self._profile_grace = 0
            self._save_runtime_state()

    def set_auto_saver(self, enabled, *, power_state=None, profiles=None, can_edit=False):
        enabled = bool(enabled)
        if self.pref_path is not None:
            save_power_preferences({'auto_saver': enabled}, self.pref_path)
        self.auto_saver = enabled
        if not enabled and self.saver_active:
            if can_edit and power_state is not None:
                self._revert(power_state, profiles or {})
            else:
                self._clear_saver_fields()
            self._save_runtime_state()
        elif enabled and power_state is not None:
            self.observe(power_state, profiles, can_edit=can_edit)

    def _detect_external_overrides(self, power_state, profiles):
        if not self.saver_active:
            return
        backlight = power_state.get('backlight')
        if self._brightness_grace > 0:
            self._brightness_grace -= 1
        elif (backlight and not self.brightness_overridden
              and self.applied_brightness is not None
              and backlight.get('device') == self.brightness_device):
            max_b = max(1, int(backlight.get('max') or 100))
            tolerance = max(3, math.ceil(100 / max_b))
            if abs(backlight['percent'] - self.applied_brightness) > tolerance:
                self.brightness_overridden = True

        if self._profile_grace > 0:
            self._profile_grace -= 1
        elif (not self.profile_overridden and self.applied_profile is not None
              and profiles.get('available') and profiles.get('active')
              and profiles['active'] != self.applied_profile):
            self.profile_overridden = True

    def _engage(self, power_state, profiles):
        self.saver_active = True
        actions = []
        backlight = power_state.get('backlight')
        if backlight:
            cur = backlight['percent']
            target = max(SAVER_BRIGHTNESS_FLOOR, round(cur * SAVER_BRIGHTNESS_PERCENT / 100))
            if cur > target and self._request_seat(f'brightness {target}'.encode('ascii')):
                self.saved_brightness = cur
                self.applied_brightness = target
                self.brightness_device = backlight['device']
                self.brightness_overridden = False
                self._brightness_grace = 1
                actions.append('dimmed the display')

        kbd = power_state.get('kbd_backlight')
        if kbd and kbd.get('percent', 0) > 0:
            if self._request_seat(b'kbd-brightness 0'):
                self.saved_kbd_brightness = kbd['percent']
                self.applied_kbd_brightness = 0
                self.kbd_device = kbd['device']
                self.kbd_overridden = False

        avail = profiles.get('profiles') or ()
        active = profiles.get('active')
        if profiles.get('available') and 'power-saver' in avail and active and active != 'power-saver':
            if self._set_profile('power-saver'):
                self.saved_profile = active
                self.applied_profile = 'power-saver'
                self.profile_overridden = False
                self._profile_grace = 1
                actions.append('switched to Power Saver')
        return actions

    def _clamp_critical_brightness(self, power_state):
        if not self.saver_active or self.brightness_overridden:
            return False
        backlight = power_state.get('backlight')
        if not backlight:
            return False
        if self.brightness_device and backlight['device'] != self.brightness_device:
            return False
        cur = backlight['percent']
        if cur > CRITICAL_BRIGHTNESS_CAP:
            if self._request_seat(f'brightness {CRITICAL_BRIGHTNESS_CAP}'.encode('ascii')):
                if self.saved_brightness is None:
                    self.saved_brightness = cur
                    self.brightness_device = backlight['device']
                self.applied_brightness = CRITICAL_BRIGHTNESS_CAP
                self._brightness_grace = 1
                return True
        return False

    def _revert(self, power_state, profiles):
        backlight = power_state.get('backlight')
        if (self.saved_brightness is not None and not self.brightness_overridden
                and backlight and backlight.get('device') == self.brightness_device
                and backlight['percent'] < self.saved_brightness):
            self._request_seat(f'brightness {self.saved_brightness}'.encode('ascii'))

        kbd = power_state.get('kbd_backlight')
        if (self.saved_kbd_brightness is not None and not self.kbd_overridden
                and kbd and kbd.get('device') == self.kbd_device
                and kbd.get('percent') == 0):
            self._request_seat(f'kbd-brightness {self.saved_kbd_brightness}'.encode('ascii'))

        avail = profiles.get('profiles') or ()
        if (self.saved_profile is not None and not self.profile_overridden
                and profiles.get('available') and self.saved_profile in avail
                and profiles.get('active') == self.applied_profile):
            self._set_profile(self.saved_profile)

        self._clear_saver_fields()

    def observe(self, power_state, profiles=None, *, can_edit=False):
        """Evaluate current power state and apply or revert Battery Saver transitions."""
        profiles = profiles or {'available': False, 'profiles': [], 'active': None}
        battery = power_state.get('battery') or {}
        present = bool(battery.get('present'))
        capacity = battery.get('capacity')
        status = battery.get('status') or 'Unknown'
        ac_online = battery.get('ac_online')
        on_ac = bool(ac_online is True or status in ('Charging', 'Full'))
        discharging = bool(
            present and capacity is not None and not on_ac
            and (status == 'Discharging' or ac_online is False)
        )

        self._detect_external_overrides(power_state, profiles)
        dirty = False

        if not present or on_ac or (capacity is not None and capacity >= RECOVER_BATTERY_PERCENT):
            if self.saver_active:
                if can_edit and present:
                    self._revert(power_state, profiles)
                else:
                    self._clear_saver_fields()
                dirty = True
            if self.alert_stage != 'none':
                self.alert_stage = 'none'
                dirty = True
                if callable(self._on_clear_hazard):
                    self._on_clear_hazard('battery')
            if dirty:
                self._save_runtime_state()
            return self.snapshot()

        if discharging:
            actions = []
            if capacity <= LOW_BATTERY_PERCENT and can_edit and self.auto_saver and not self.saver_active:
                actions = self._engage(power_state, profiles)
                dirty = True

            if capacity <= CRITICAL_BATTERY_PERCENT:
                if can_edit and self.auto_saver and self._clamp_critical_brightness(power_state):
                    if 'dimmed the display' not in actions:
                        actions.append('dimmed the display')
                    dirty = True
                if self.alert_stage != 'critical':
                    self.alert_stage = 'critical'
                    dirty = True
                    if callable(self._on_hazard):
                        self._on_hazard('critical', capacity, actions)
            elif capacity <= LOW_BATTERY_PERCENT and self.alert_stage == 'none':
                self.alert_stage = 'low'
                dirty = True
                if callable(self._on_hazard):
                    self._on_hazard('low', capacity, actions)

        if dirty:
            self._save_runtime_state()
        return self.snapshot()

    def snapshot(self):
        return {
            'auto_saver': self.auto_saver,
            'saver_active': self.saver_active,
            'alert_stage': self.alert_stage,
        }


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
            if charging:
                fill = (0.45, 0.87, 0.68) if dark else (0.07, 0.41, 0.27)
            elif cap <= CRITICAL_BATTERY_PERCENT:
                fill = (1.0, 0.61, 0.66) if dark else (0.67, 0.13, 0.22)
            elif cap <= LOW_BATTERY_PERCENT:
                fill = (1.0, 0.80, 0.50) if dark else (0.85, 0.47, 0.02)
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
