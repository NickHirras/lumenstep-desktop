# SPDX-License-Identifier: GPL-2.0-or-later
"""Battery telemetry, power rules, Battery Saver and Stay Awake for the LumenStep shell."""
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
CRITICAL_ACTION_PERCENT = int(POWER_TOKENS.get('criticalActionPercent', 5))

# Rule choices. Zero means Never.
DISPLAY_OFF_DELAYS = (60, 120, 300, 600, 900, 1800, 3600, 0)
LOCK_DELAYS = (60, 300, 600, 900, 1800, 0)
SLEEP_DELAYS = (300, 600, 900, 1800, 3600, 7200, 0)
LID_ACTIONS = {'battery': ('suspend', 'lock', 'ignore'), 'ac': ('docked', 'suspend', 'lock')}
LID_ACTION_NAMES = {'suspend': 'Suspend', 'lock': 'Lock screen', 'ignore': 'Do nothing',
                    'docked': 'Stay awake with an external display'}
CRITICAL_ACTIONS = ('suspend', 'hybrid-sleep')
AUTO_SAVER_PERCENTS = (15, 20, 30)
SAVER_DISPLAY_OFF = 120
SAVER_SLEEP_DELAY = 300
STAY_AWAKE_MODES = ('off', 'awake', 'unlocked')
STAY_AWAKE_SECONDS = {'30m': 1800, '1h': 3600, '2h': 7200}
STAY_AWAKE_DURATIONS = (*STAY_AWAKE_SECONDS, 'agents', 'indefinite')
STAY_AWAKE_TITLES = ('Normal', 'Awake', 'Unlocked')
STAY_AWAKE_NAMES = ('Normal sleep and lock', 'Keep Awake', 'Keep Unlocked')
STAY_AWAKE_DURATION_TITLES = ('30m', '1h', '2h', 'Agents', '∞')
STAY_AWAKE_DURATION_NAMES = ('30 minutes', '1 hour', '2 hours', 'While AI agents run', 'Until turned off')
AGENT_GRACE_SECONDS = 30
# Long enough for logind to act on an explicit Suspend once our own inhibitor
# is released. CLOCK_MONOTONIC stops during sleep, so the rest runs on resume.
SUSPEND_RELEASE_SECONDS = 15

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
            volt = _read_positive_magnitude(entry / 'voltage_now')
            if not rate:
                watts = None
            elif unit == 'energy':
                watts = rate / 1_000_000
            else:
                watts = rate * volt / 1e12 if volt else None
            batteries.append({
                'watts': watts,
                'design': _read_int(entry / f'{unit}_full_design'),
                'cycles': _read_int(entry / 'cycle_count'),
                'limit': _read_charge_limit(entry),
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
            'power_watts': None, 'health_percent': None, 'cycle_count': None,
            'full_wh': None, 'design_wh': None,
            'charge_limit_supported': False, 'charge_limit': None,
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
        **_battery_details(batteries, status),
    }


def _read_charge_limit(battery_dir):
    """Return (supported, percent) for one battery's end-of-charge threshold."""
    for name in ('charge_control_end_threshold', 'charge_stop_threshold'):
        path = battery_dir / name
        if not path.exists():
            continue
        value = _read_int(path)
        if value is None or not 0 <= value <= 100:
            return True, None
        # Firmware reports 0 when no threshold is set.
        if value == 0 or value >= 95:
            return True, 100
        return True, 80 if value <= 85 else value
    return False, None


def _battery_details(batteries, status):
    watts = [b['watts'] for b in batteries if b['watts'] and b['status'] == status]
    rated = [b for b in batteries if b['full'] and b['design'] and b['design'] > 0]
    health = None
    if rated and len({b['unit'] for b in rated}) == 1:
        health = max(1, min(100, round(
            sum(b['full'] for b in rated) * 100 / sum(b['design'] for b in rated))))
    energy = [b for b in batteries if b['unit'] == 'energy' and b['full']]
    designed = [b for b in energy if b['design'] and b['design'] > 0]
    limits = [b['limit'] for b in batteries if b['limit'][0]]
    return {
        'power_watts': round(sum(watts), 1) if watts else None,
        'health_percent': health,
        'cycle_count': max((b['cycles'] for b in batteries if b['cycles'] and b['cycles'] > 0), default=None),
        'full_wh': round(sum(b['full'] for b in energy) / 1_000_000, 1) if energy else None,
        'design_wh': round(sum(b['design'] for b in designed) / 1_000_000, 1) if designed else None,
        'charge_limit_supported': bool(limits),
        'charge_limit': next((value for _, value in limits if value is not None), None),
    }


def on_external_power(battery):
    """Classify the active source. A machine without a battery always has power."""
    if not battery.get('present'):
        return True
    status = battery.get('status')
    if battery.get('ac_online') is True or status in ('Charging', 'Full'):
        return True
    return battery.get('ac_online') is None and status != 'Discharging'


def is_discharging(battery):
    return bool(battery.get('present') and not on_external_power(battery))


def read_external_display(sysfs=SYS_ROOT):
    """Report whether a display other than the built-in panel is connected."""
    try:
        connectors = sorted((Path(sysfs) / 'class' / 'drm').glob('card*-*'))
    except OSError:
        return False
    for connector in connectors:
        kind = connector.name.split('-', 1)[1]
        if not kind.startswith(('eDP', 'LVDS', 'DSI', 'Writeback')) \
                and _read_text(connector / 'status') == 'connected':
            return True
    return False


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
        'external_display': read_external_display(sysfs),
    }


# Command names and package directories used by agent CLIs and ACP adapters.
AGENT_COMMANDS = {
    'claude': 'Claude Code', 'claude-code': 'Claude Code',
    'codex': 'Codex',
    'antigravity-acp': 'Antigravity', 'agy': 'Antigravity',
    'aider': 'Aider',
    'opencode': 'OpenCode',
    'goose': 'Goose',
    'gemini-cli': 'Gemini CLI', 'gemini': 'Gemini CLI',
}
AGENT_PACKAGES = {'claude-code', 'codex', 'gemini-cli', 'opencode-ai', 'aider'}
# Node 22 and later name the main thread instead of the program.
AGENT_RUNTIMES = ('node', 'nodejs', 'MainThread', 'bun', 'deno', 'python')
# The browser extension keeps this helper running without an agent.
AGENT_HELPER_FLAGS = {b'--chrome-native-host'}
PROCESS_SCAN_LIMIT = 4096


def _read_proc(path, size=4096):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC)
    except OSError:
        return b''
    try:
        return os.read(fd, size)
    except OSError:
        return b''
    finally:
        os.close(fd)


def _process_ids(procfs, uid):
    """List numeric process directories, skipping other users where procfs says so."""
    live = str(procfs) == '/proc'
    found = []
    try:
        with os.scandir(procfs) as entries:
            for entry in entries:
                if not entry.name.isdigit():
                    continue
                try:
                    if live and entry.stat().st_uid != uid:
                        continue
                except OSError:
                    continue
                found.append(entry.name)
                if len(found) >= PROCESS_SCAN_LIMIT:
                    break
    except OSError:
        pass
    return found


def _owned_and_running(directory, uid):
    owner = state = None
    for line in _read_proc(f'{directory}/status').splitlines():
        if line.startswith(b'State:'):
            state = line.split()[1:2]
        elif line.startswith(b'Uid:'):
            owner = line.split()[1:2]
            break
    return owner == [str(uid).encode()] and state not in ([b'Z'], [b'X'])


def _agent_name(comm, argv):
    if AGENT_HELPER_FLAGS.intersection(argv):
        return None
    if comm in AGENT_COMMANDS:
        return AGENT_COMMANDS[comm]
    # A runtime hosts the agent. Its script is the first plain argument.
    script = next((a for a in argv[1:] if a and not a.startswith(b'-')), b'').decode('utf-8', 'replace')
    parts = script.split('/')
    name = parts[-1].rsplit('.', 1)[0] if parts[-1].endswith(('.js', '.mjs', '.cjs', '.py')) else parts[-1]
    if name in AGENT_COMMANDS:
        return AGENT_COMMANDS[name]
    package = next((part for part in parts[:-1] if part in AGENT_PACKAGES), None)
    return AGENT_COMMANDS.get('opencode' if package == 'opencode-ai' else package)


def scan_agent_processes(procfs=PROC_ROOT, uid=None):
    """Name the user's running agent CLIs. Reads command names, never their output."""
    uid = os.getuid() if uid is None else uid
    found = set()
    for pid in _process_ids(procfs, uid):
        directory = f'{procfs}/{pid}'
        comm = _read_proc(f'{directory}/comm', 64).strip().decode('utf-8', 'replace')
        if comm not in AGENT_COMMANDS and not comm.startswith(AGENT_RUNTIMES):
            continue
        name = _agent_name(comm, _read_proc(f'{directory}/cmdline').split(b'\0'))
        if name and name not in found and _owned_and_running(directory, uid):
            found.add(name)
    return [name for name in dict.fromkeys(AGENT_COMMANDS.values()) if name in found]


def desktop_agent_reasons(desktop, *, now=None):
    """Name agent work that the shell's own controllers report as running."""
    now = time.monotonic() if now is None else now
    reasons = []
    threads = getattr(getattr(desktop, 'assistant', None), 'threads', ())
    if isinstance(threads, (list, tuple)) and any(
            isinstance(t, dict) and t.get('running') is True for t in list(threads)):
        reasons.append('Assistant')
    mcp = getattr(desktop, 'mcp', None)
    calls = [getattr(mcp, name, 0) for name in ('active_tool_calls', '_privacy_leases')]
    seen = getattr(mcp, 'last_external_call', None)
    if (any(type(count) is int and count > 0 for count in calls)
            or type(seen) in (int, float) and 0 <= now - seen <= 60):
        reasons.append('Desktop MCP')
    items = getattr(getattr(desktop, 'activities', None), 'items', None)
    live = items() if callable(items) else ()
    for item in live if isinstance(live, (list, tuple)) else ():
        if getattr(item, 'source', '') == 'mpris' or getattr(item, 'kind', '') == 'playback':
            continue
        # Assistant turns publish an activity too. Name them once.
        if 'Assistant' in reasons and 'assistant' in str(getattr(item, 'app_id', '')).casefold():
            continue
        reasons.append('Live Activity')
        break
    return reasons


def detect_active_ai_agents(*, desktop=None, procfs=PROC_ROOT, uid=None):
    """Return the reasons agent work is running, most specific to LumenStep first."""
    reasons = desktop_agent_reasons(desktop) if desktop is not None else []
    return list(dict.fromkeys([*reasons, *scan_agent_processes(procfs, uid)]))


LOGIND = 'org.freedesktop.login1'


def detect_active_ssh_sessions(*, bus=None, procfs=PROC_ROOT, uid=None, enabled=True):
    """Count this user's connected SSH logins."""
    if not enabled:
        return 0
    uid = os.getuid() if uid is None else uid
    try:
        conn = bus if bus is not None else Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        sessions = conn.call_sync(
            LOGIND, '/org/freedesktop/login1', LOGIND + '.Manager', 'ListSessions', None,
            GLib.VariantType.new('(a(susso))'), Gio.DBusCallFlags.NO_AUTO_START, 500, None,
        ).unpack()[0]
    except (GLib.Error, TypeError, ValueError, IndexError):
        return _count_ssh_processes(procfs, uid)
    count = 0
    for row in sessions:
        if row[1] != uid:
            continue
        try:
            props = conn.call_sync(
                LOGIND, row[4], 'org.freedesktop.DBus.Properties', 'GetAll',
                GLib.Variant('(s)', (LOGIND + '.Session',)), GLib.VariantType.new('(a{sv})'),
                Gio.DBusCallFlags.NO_AUTO_START, 500, None,
            ).unpack()[0]
        except (GLib.Error, TypeError, ValueError, IndexError):
            continue  # The session ended between the two calls.
        if ((props.get('Remote') is True or props.get('Service') in ('sshd', 'ssh'))
                and props.get('State') in ('active', 'online') and props.get('Class') == 'user'):
            count += 1
    return count


def _count_ssh_processes(procfs, uid):
    count = 0
    for pid in _process_ids(procfs, uid):
        directory = f'{procfs}/{pid}'
        # OpenSSH titles each interactive worker “sshd-session: user@pts/3”.
        if (_read_proc(f'{directory}/comm', 64).startswith(b'sshd')
                and b'@pts/' in _read_proc(f'{directory}/cmdline', 512)
                and _owned_and_running(directory, uid)):
            count += 1
    return count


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
    _atomic_write_text(path, json.dumps(payload))


def _atomic_write_text(path, text):
    target = Path(path)
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(dir=str(target.parent), prefix='.power-')
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, 'w', encoding='utf-8') as handle:
            handle.write(text)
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
    """Update the Automatic Battery Saver switch, leaving other power rules alone."""
    target = Path(path) if path is not None else default_power_pref_path()
    clean = {'auto_saver': bool(prefs.get('auto_saver', True))}
    _atomic_write_json(target, dict(_read_json(target), **clean))
    return clean


def _read_json(path):
    try:
        raw = json.loads(Path(path).read_text(encoding='utf-8'))
    except (OSError, ValueError, TypeError):
        return {}
    return raw if isinstance(raw, dict) else {}


def _choice(value, allowed, default):
    # JSON booleans compare equal to 0 and 1.
    return value if type(value) is not bool and value in allowed else default


def sanitize_power_config(raw, *, has_battery=True, legacy_idle_delay=None):
    raw = raw if isinstance(raw, dict) else {}
    legacy = _choice(legacy_idle_delay, LOCK_DELAYS, None)
    defaults = {
        'battery': dict(display_off=300, lock_delay=300, sleep_delay=900),
        # Keep machines without a battery on the lock timer they already had.
        'ac': dict(display_off=900 if has_battery else 0, lock_delay=600, sleep_delay=0),
    }
    config = {
        'auto_saver_percent': _choice(raw.get('auto_saver_percent'), AUTO_SAVER_PERCENTS, 20),
        'critical_action': _choice(raw.get('critical_action'), CRITICAL_ACTIONS, 'suspend'),
    }
    for key, default in (('auto_saver', True), ('manual_saver', False),
                         ('agent_keep_awake', True), ('ssh_keep_awake_ac', True)):
        config[key] = raw[key] if isinstance(raw.get(key), bool) else default
    for source, base in defaults.items():
        rule = raw.get(source) if isinstance(raw.get(source), dict) else {}
        brightness = rule.get('brightness')
        config[source] = {
            'profile': _choice(rule.get('profile'), PROFILE_ORDER, 'balanced'),
            'brightness': brightness if type(brightness) is int and 1 <= brightness <= 100 else None,
            'display_off': _choice(rule.get('display_off'), DISPLAY_OFF_DELAYS, base['display_off']),
            'lock_delay': _choice(rule.get('lock_delay'), LOCK_DELAYS,
                                  base['lock_delay'] if legacy is None else legacy),
            'sleep_delay': _choice(rule.get('sleep_delay'), SLEEP_DELAYS, base['sleep_delay']),
            'lid_action': _choice(rule.get('lid_action'), LID_ACTIONS[source], LID_ACTIONS[source][0]),
        }
    return config


def load_power_config(path=None, *, has_battery=True, legacy_idle_delay=None):
    """Load every power preference, replacing missing or damaged values with defaults."""
    target = Path(path) if path is not None else default_power_pref_path()
    return sanitize_power_config(_read_json(target), has_battery=has_battery,
                                 legacy_idle_delay=legacy_idle_delay)


def save_power_config(config, path=None):
    target = Path(path) if path is not None else default_power_pref_path()
    clean = sanitize_power_config(config)
    _atomic_write_json(target, clean)
    return clean


def tlp_is_active(available, *, runtime=Path('/run/tlp'), config=Path('/etc/tlp.conf'), which=None):
    """Detect TLP from files alone. Its status command needs root and is slow."""
    if Path(runtime).exists():
        return True
    return bool(not available and Path(config).is_file() and (which or shutil.which)('tlp'))


def read_power_profiles(*, bus=None, enabled=True, tlp_active=None):
    """Query power-profiles-daemon without auto-starting an absent service."""
    snapshot = {'available': False, 'profiles': [], 'active': None}
    if enabled:
        snapshot = _query_power_profiles(bus)
    if tlp_active is None:
        tlp_active = enabled and tlp_is_active(snapshot['available'])
    return dict(snapshot, tlp_active=bool(tlp_active))


def _query_power_profiles(bus):
    empty = {'available': False, 'profiles': [], 'active': None}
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
        self.auto_percent = LOW_BATTERY_PERCENT
        self.manual = False
        # Turning off an automatic saver lasts until power returns or charge recovers.
        self.dismissed = False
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
        self.dismissed = raw.get('dismissed') is True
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
        if not self.saver_active and not self.dismissed and self.alert_stage == 'none':
            try:
                self.state_path.unlink(missing_ok=True)
            except OSError:
                pass
            return
        payload = {
            'saver_active': self.saver_active,
            'dismissed': self.dismissed,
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

    def note_manual_kbd_brightness(self, percent):
        if self.saver_active and type(percent) is int and 0 <= percent <= 100:
            self.kbd_overridden = True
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
        self.dismissed = False
        self._reconsider(power_state, profiles, can_edit)

    def set_auto_percent(self, percent, *, power_state=None, profiles=None, can_edit=False):
        self.auto_percent = percent
        self.dismissed = False
        self._reconsider(power_state, profiles, can_edit)

    def set_manual(self, enabled, *, power_state=None, profiles=None, can_edit=False):
        """Turn Battery Saver on or off now. Off also overrides an automatic start."""
        self.manual = bool(enabled)
        self.dismissed = not self.manual and self.saver_active
        self._reconsider(power_state, profiles, can_edit)

    def _wanted(self, capacity):
        if self.manual:
            return True
        return bool(self.auto_saver and not self.dismissed
                    and capacity is not None and capacity <= self.auto_percent)

    def _reconsider(self, power_state, profiles, can_edit):
        """Apply an explicit change immediately, without waiting for hysteresis."""
        capacity = ((power_state or {}).get('battery') or {}).get('capacity')
        if self.saver_active and not self._wanted(capacity):
            if can_edit and power_state is not None:
                self._revert(power_state, profiles or {})
            else:
                self._clear_saver_fields()
        self._save_runtime_state()
        if power_state is not None:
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
            present and not on_ac
            and (status == 'Discharging' or ac_online is False)
        )

        self._detect_external_overrides(power_state, profiles)
        dirty = False

        recovered = capacity is not None and capacity >= max(RECOVER_BATTERY_PERCENT, self.auto_percent + 5)
        if not present or on_ac or recovered:
            if self.saver_active and not (recovered and discharging and self.manual):
                if can_edit and present:
                    self._revert(power_state, profiles)
                else:
                    self._clear_saver_fields()
                dirty = True
            if self.dismissed:
                self.dismissed = False
                dirty = True
            if self.alert_stage != 'none':
                self.alert_stage = 'none'
                dirty = True
                if callable(self._on_clear_hazard):
                    self._on_clear_hazard('battery')

        if discharging:
            actions = []
            if can_edit and not self.saver_active and self._wanted(capacity):
                actions = self._engage(power_state, profiles)
                dirty = True

            if capacity is not None and capacity <= CRITICAL_BATTERY_PERCENT:
                if can_edit and self._clamp_critical_brightness(power_state):
                    if 'dimmed the display' not in actions:
                        actions.append('dimmed the display')
                    dirty = True
                if self.alert_stage != 'critical':
                    self.alert_stage = 'critical'
                    dirty = True
                    if callable(self._on_hazard):
                        self._on_hazard('critical', capacity, actions)
            elif capacity is not None and capacity <= LOW_BATTERY_PERCENT and self.alert_stage == 'none':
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


class StayAwakeState:
    """One session's Keep Awake or Keep Unlocked choice. Never saved as a preference."""

    def __init__(self, *, clock=time.monotonic):
        self.clock = clock
        self.mode = 'off'
        self.duration = '1h'
        self.started_at = 0.0
        self.expires_at = None

    def set(self, mode, duration=None):
        if mode not in STAY_AWAKE_MODES or duration not in (None, *STAY_AWAKE_DURATIONS):
            raise ValueError('Unknown stay awake choice')
        self.mode = mode
        self.duration = duration or self.duration
        self.started_at = self.clock()
        seconds = STAY_AWAKE_SECONDS.get(self.duration)
        self.expires_at = self.started_at + seconds if seconds and mode != 'off' else None

    def reset(self):
        self.mode = 'off'
        self.expires_at = None

    def evaluate(self, agents_running):
        """End a choice whose time or agent work is over."""
        if self.mode == 'off':
            return
        now = self.clock()
        if self.expires_at is not None and now >= self.expires_at:
            self.reset()
        elif (self.duration == 'agents' and not agents_running
              and now - self.started_at >= AGENT_GRACE_SECONDS):
            self.reset()

    @property
    def remaining(self):
        if self.mode == 'off' or self.expires_at is None:
            return None
        return max(0, math.ceil(self.expires_at - self.clock()))

    def dump(self):
        return dict(mode=self.mode, duration=self.duration,
                    started_at=self.started_at, expires_at=self.expires_at)

    def restore(self, raw):
        """Resume after a shell restart. Monotonic times stay valid within one boot."""
        if (not isinstance(raw, dict) or raw.get('mode') not in STAY_AWAKE_MODES
                or raw.get('duration') not in STAY_AWAKE_DURATIONS
                or type(raw.get('started_at')) not in (int, float)):
            return
        expires = raw.get('expires_at')
        timed = raw['duration'] in STAY_AWAKE_SECONDS and raw['mode'] != 'off'
        if timed and type(expires) not in (int, float):
            return
        self.mode, self.duration, self.started_at = raw['mode'], raw['duration'], raw['started_at']
        self.expires_at = expires if timed else None


class PowerManager:
    """Resolve the two source rules, Battery Saver and Stay Awake into one seat policy."""

    def __init__(self, saver, *, pref_path=None, runtime_dir=None, idle_path=None, send_seat=None,
                 set_profile=None, lock=None, restore=False, clock=time.monotonic):
        self.saver = saver
        self.pref_path = Path(pref_path) if pref_path is not None else None
        self.idle_path = Path(idle_path) if idle_path is not None else None
        runtime = Path(runtime_dir) if runtime_dir is not None else None
        self.policy_path = runtime / 'power-policy.json' if runtime else None
        self.state_path = runtime / 'power-session.json' if runtime else None
        self._send_seat = send_seat or send_seat_control
        self._set_profile = set_profile or (lambda profile: set_power_profile(profile))
        self._lock = lock
        self.clock = clock

        self.stay_awake = StayAwakeState(clock=clock)
        self.source = None
        self.agents = []
        self.ssh_sessions = 0
        self.can_edit = False
        self._config = None
        self._first_use = False
        self._state = {}
        self._rule_pending = False
        self._critical_done = False
        self._baseline = None
        self._settling = 0
        self._lid = None
        self._suspend_until = 0.0
        self._written = None
        self.policy_revision = 0
        self._session_saved = None
        # Only a shell restart resumes. A new login must never start unlocked.
        if restore:
            self._restore_session()

    # Preferences

    @property
    def config(self):
        if self._config is None:
            self._load(bool(read_battery(upower=False)['present']))
        return self._config

    def _load(self, has_battery):
        legacy = _read_int(self.idle_path) if self.idle_path else None
        raw = _read_json(self.pref_path) if self.pref_path else {}
        self._config = sanitize_power_config(raw, has_battery=has_battery, legacy_idle_delay=legacy)
        self._first_use = 'battery' not in raw and 'ac' not in raw
        self.saver.manual = self._config['manual_saver']
        self.saver.auto_percent = self._config['auto_saver_percent']

    def _save(self):
        if self.pref_path is not None:
            save_power_config(self.config, self.pref_path)

    def _edit(self, target, key, value):
        """Commit one preference, or leave the working copy as it was."""
        previous = target[key]
        if previous == value:
            return
        target[key] = value
        try:
            self._save()
        except OSError:
            target[key] = previous
            raise

    def set_option(self, key, value):
        allowed = {
            'agent_keep_awake': (False, True), 'ssh_keep_awake_ac': (False, True),
            'critical_action': CRITICAL_ACTIONS,
        }[key]
        if value not in allowed:
            raise ValueError('Unknown power preference')
        self._edit(self.config, key, value)
        self.apply_policy()

    def set_rule(self, source, key, value):
        allowed = {'profile': PROFILE_ORDER, 'display_off': DISPLAY_OFF_DELAYS, 'lock_delay': LOCK_DELAYS,
                   'sleep_delay': SLEEP_DELAYS, 'lid_action': LID_ACTIONS.get(source, ())}
        if source not in LID_ACTIONS or type(value) is bool or value not in allowed[key]:
            raise ValueError('Unknown power rule')
        self._edit(self.config[source], key, value)
        if key == 'profile' and source == self.source and self.can_edit and not self.saver.saver_active:
            self._set_profile(value)
        self.apply_policy()

    def set_auto_saver(self, enabled, *, profiles=None):
        # The saver writes this switch itself. Keep both copies in step.
        self._run_saver(self.saver.set_auto_saver, enabled, profiles)
        self.config['auto_saver'] = bool(enabled)

    def set_auto_saver_percent(self, percent, *, profiles=None):
        if percent not in AUTO_SAVER_PERCENTS:
            raise ValueError('Unknown Battery Saver threshold')
        self._edit(self.config, 'auto_saver_percent', percent)
        self._run_saver(self.saver.set_auto_percent, percent, profiles)

    def set_manual_saver(self, enabled, *, profiles=None):
        self._edit(self.config, 'manual_saver', bool(enabled))
        self._run_saver(self.saver.set_manual, enabled, profiles)

    def _run_saver(self, action, value, profiles):
        state = self._undimmed(self._state) if self._state else None
        self._follow_saver(lambda: action(value, power_state=state, profiles=profiles, can_edit=self.can_edit))
        self.apply_policy()

    def _follow_saver(self, action):
        """Run a saver step and adopt the brightness it requested."""
        saver = self.saver
        active, applied, saved = saver.saver_active, saver.applied_brightness, saver.saved_brightness
        kept = saver.brightness_overridden
        action()
        if saver.applied_brightness not in (None, applied):
            self._baseline = saver.applied_brightness
        elif active and not saver.saver_active and saved is not None and not kept:
            self._baseline = saved
        else:
            return
        self._settling = 2

    def note_brightness(self, percent):
        """Remember a deliberate brightness for the active source."""
        self.saver.note_manual_brightness(percent)
        self._baseline = percent
        self._settling = 2
        self._remember_brightness(percent)

    def _remember_brightness(self, percent):
        # Changes made under Battery Saver last only for that discharge.
        if self.source and not self.saver.saver_active:
            self._remember('brightness', percent)

    def _remember(self, key, value):
        # The change itself still applies when the preference cannot be saved.
        try:
            self._edit(self.config[self.source], key, value)
        except OSError:
            pass

    def note_profile(self, profile):
        self.saver.note_manual_profile(profile)
        if self.source and not self.saver.saver_active:
            self._remember('profile', profile)

    # Stay Awake

    def set_stay_awake(self, mode, duration=None):
        """Change the session choice. Return False when a low battery refuses it."""
        self.stay_awake.set(mode, duration)
        self._release_on_low_battery()
        self._save_session()
        self.apply_policy()
        return self.stay_awake.mode == mode

    def _release_on_low_battery(self):
        battery = self._state.get('battery') or {}
        capacity = battery.get('capacity')
        if capacity is None or not is_discharging(battery):
            return
        if (self.stay_awake.mode == 'unlocked' and capacity <= CRITICAL_BATTERY_PERCENT
                or capacity <= CRITICAL_ACTION_PERCENT):
            self.stay_awake.reset()

    def note_lock(self):
        """An explicit or observed lock always ends Keep Unlocked."""
        if self.stay_awake.mode == 'unlocked':
            self.stay_awake.reset()
            self._save_session()
            self.apply_policy()

    def prepare_suspend(self):
        """Release our own sleep inhibitor so an explicit Suspend can proceed."""
        if self.stay_awake.mode == 'unlocked':
            self.stay_awake.reset()
            self._save_session()
        self._suspend_until = self.clock() + SUSPEND_RELEASE_SECONDS
        self.apply_policy()

    @property
    def auto_reasons(self):
        battery = self._state.get('battery') or {}
        capacity = battery.get('capacity')
        discharging = is_discharging(battery)
        reasons = []
        if self.config['agent_keep_awake'] and not (
                discharging and capacity is not None and capacity <= CRITICAL_BATTERY_PERCENT):
            reasons.extend(self.agents)
        if self.config['ssh_keep_awake_ac'] and self.ssh_sessions and not discharging:
            reasons.append('SSH session')
        return reasons

    @property
    def keep_unlocked(self):
        return self.stay_awake.mode == 'unlocked'

    @property
    def keep_awake(self):
        return self.stay_awake.mode != 'off' or bool(self.auto_reasons)

    # Observation

    def observe(self, state, profiles=None, *, can_edit=False, agents=(), ssh_sessions=0, locked=False):
        """Take one hardware snapshot and apply whatever it changes."""
        battery = state.get('battery') or {}
        if self._config is None:
            self._load(bool(battery.get('present')))
        first = self.source is None
        source = 'ac' if on_external_power(battery) else 'battery'
        changed = not first and source != self.source
        self._state, self.source, self.can_edit = state, source, bool(can_edit)
        self.agents, self.ssh_sessions = list(agents), int(ssh_sessions)

        if first and self._first_use and can_edit:
            # Start from the mode already in use, then keep it with the rule.
            active = (profiles or {}).get('active')
            if active in PROFILE_ORDER:
                self._config[source]['profile'] = active
            try:
                self._save()
            except OSError:
                pass
            self._first_use = False
        elif first or changed:
            self._rule_pending = True

        if changed:
            self._settling = 2
        seen = self._undimmed(state)
        self._track_brightness((seen.get('backlight') or {}).get('percent'))
        self._follow_saver(lambda: self.saver.observe(seen, profiles, can_edit=can_edit))
        if can_edit and self._rule_pending and not self.saver.saver_active:
            self._rule_pending = False
            self._apply_rule(state, profiles or {})

        self.stay_awake.evaluate(self.agents)
        self._release_on_low_battery()
        if locked and self.stay_awake.mode == 'unlocked':
            self.stay_awake.reset()
        if source == 'ac':
            self._critical_done = False
        self.apply_policy()
        self.check_lid(state.get('lid') or {})
        self._check_critical(battery)
        self._save_session()

    def _tolerance(self, light):
        # Coarse panels round a requested percentage to their nearest level.
        return max(1, math.ceil(100 / max(1, int(light.get('max') or 100))))

    def _undimmed(self, state):
        """Hide the seat's idle dimming, which is neither a choice nor a new baseline."""
        light, written = state.get('backlight'), self._written or {}
        if (light and self._baseline is not None and written.get('dim_delay')
                and light['percent'] < self._baseline
                and abs(light['percent'] - written['dim_percent']) <= self._tolerance(light)):
            return dict(state, backlight=dict(light, percent=self._baseline))
        return state

    def _track_brightness(self, percent):
        previous, settling = self._baseline, self._settling
        if settling and percent is not None and previous is not None:
            # Wait for the hardware to report the brightness we just requested.
            self._settling -= 1
            if self._settling:
                return
        self._baseline = percent
        if (percent is not None and previous is not None and not settling and self.can_edit
                and abs(percent - previous) > self._tolerance(self._state['backlight'])):
            self._remember_brightness(percent)  # Brightness keys bypass the shell controls.

    def _apply_rule(self, state, profiles):
        rule = self.config[self.source]
        if profiles.get('available') and rule['profile'] in profiles.get('profiles', ()):
            self._set_profile(rule['profile'])
        light = state.get('backlight')
        if light and rule['brightness'] and rule['brightness'] != light.get('percent'):
            self._send(f"brightness {rule['brightness']}".encode('ascii'))
            self._baseline = rule['brightness']
            self._settling = 2

    def _check_critical(self, battery):
        """Sleep once per discharge before the battery cuts power."""
        capacity = battery.get('capacity')
        if (not self.can_edit or self._critical_done or capacity is None
                or capacity > CRITICAL_ACTION_PERCENT or not is_discharging(battery)):
            return
        self._critical_done = True
        self._save_session()
        self._send(self.config['critical_action'].encode('ascii'))

    def check_lid(self, lid):
        """Lock on the closing edge. The seat only holds off sleep for this rule."""
        closed = {'Closed': True, 'Open': False}.get(lid.get('state'))
        closing = closed and self._lid is False
        self._lid = closed
        if closing and self.can_edit and self.lid_action == 'lock' and callable(self._lock):
            self._lock()

    @property
    def lid_action(self):
        return self.config[self.source or 'ac']['lid_action']

    # Policy

    def policy(self):
        """Build the document that the seat service reads."""
        source = self.source or 'ac'
        rule = self.config[source]
        display_off, sleep_delay = rule['display_off'], rule['sleep_delay']
        if self.saver.saver_active and source == 'battery':
            display_off = min(display_off or SAVER_DISPLAY_OFF, SAVER_DISPLAY_OFF)
            sleep_delay = min(sleep_delay or SAVER_SLEEP_DELAY, SAVER_SLEEP_DELAY)
        dim_delay, dim, restore = 0, 100, 100
        if display_off >= 60 and self._baseline is not None:
            dim_delay = max(30, round(display_off * .8))
            dim, restore = max(15, round(self._baseline * .5)), self._baseline
        suspending = self.clock() < self._suspend_until
        # Desktops report docked displays constantly. Only a lid needs an inhibitor.
        has_lid = bool((self._state.get('lid') or {}).get('present')
                       or (self._state.get('battery') or {}).get('present'))
        docked = (rule['lid_action'] == 'docked' and source == 'ac'
                  and bool(self._state.get('external_display')))
        return {
            'lock_delay': rule['lock_delay'],
            'display_off': display_off,
            'dim_delay': dim_delay,
            'dim_percent': dim,
            'restore_percent': restore,
            'sleep_delay': sleep_delay,
            'sleep_action': 'suspend',
            'keep_awake': self.keep_awake and not suspending,
            'keep_unlocked': self.keep_unlocked,
            'lid_inhibit_sleep': has_lid and (rule['lid_action'] in ('lock', 'ignore') or docked),
        }

    def apply_policy(self):
        """Publish a changed policy and ask the seat to reload it."""
        if not self.can_edit or self.policy_path is None or self.source is None:
            return False
        policy = self.policy()
        self._sync_idle(policy['lock_delay'])
        if policy == self._written:
            return False
        try:
            _atomic_write_json(self.policy_path, policy)
        except OSError:
            return False
        self._written = policy
        self.policy_revision += 1
        self._send(b'idle')
        return True

    def _sync_idle(self, delay):
        if self.idle_path is None or _read_int(self.idle_path) == delay:
            return
        try:
            _atomic_write_text(self.idle_path, f'{delay}\n')
        except OSError:
            pass

    def _send(self, command):
        try:
            self._send_seat(command)
        except OSError:
            pass

    def _restore_session(self):
        raw = _read_json(self.state_path) if self.state_path else {}
        self.stay_awake.restore(raw.get('stay_awake'))
        self._critical_done = raw.get('critical_done') is True
        if raw.get('source') in LID_ACTIONS:
            self.source = raw['source']
        self._written = (_read_json(self.policy_path) if self.policy_path else {}) or None

    def _save_session(self):
        if self.state_path is None or not self.can_edit:
            return
        payload = dict(stay_awake=self.stay_awake.dump(), critical_done=self._critical_done,
                       source=self.source)
        if payload == self._session_saved:
            return
        try:
            _atomic_write_json(self.state_path, payload)
            self._session_saved = payload
        except OSError:
            pass

    def snapshot(self):
        """Describe the active rules for the panel, Settings and the console."""
        config, policy = self.config, self.policy()
        reasons = self.auto_reasons
        return dict(
            manualSaver=config['manual_saver'], autoSaver=self.saver.auto_saver,
            autoSaverPercent=config['auto_saver_percent'],
            stayAwakeMode=self.stay_awake.mode, stayAwakeDuration=self.stay_awake.duration,
            stayAwakeRemaining=self.stay_awake.remaining,
            effectiveKeepAwake=self.keep_awake, effectiveKeepUnlocked=self.keep_unlocked,
            autoAwakeReasons=reasons, agentKeepAwake=config['agent_keep_awake'],
            sshKeepAwakeAc=config['ssh_keep_awake_ac'], activeRuleSource=self.source or 'ac',
            displayOffSeconds=policy['display_off'], lockDelaySeconds=policy['lock_delay'],
            sleepDelaySeconds=policy['sleep_delay'], lidAction=self.lid_action,
        )


def delay_name(seconds):
    if not seconds:
        return 'Never'
    unit, count = ('hour', seconds // 3600) if seconds % 3600 == 0 else ('minute', seconds // 60)
    return f'{count} {unit}' + ('' if count == 1 else 's')


def power_caption(state):
    """Add the live rate to the source line of the panel and Settings."""
    watts = state.get('powerWatts')
    return state['source'] + (f' · {watts:.1f} W' if watts else '')


def draw_battery_gauge(area, ctx, capacity, charging):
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

    ctx.set_source_rgba(*((0.19, 0.22, 0.29, 1.0) if dark else (0.86, 0.89, 0.94, 1.0)))
    capsule(w)
    ctx.fill()
    if capacity <= 0:
        return
    if charging:
        fill = (0.45, 0.87, 0.68) if dark else (0.07, 0.41, 0.27)
    elif capacity <= CRITICAL_BATTERY_PERCENT:
        fill = (1.0, 0.61, 0.66) if dark else (0.67, 0.13, 0.22)
    elif capacity <= LOW_BATTERY_PERCENT:
        fill = (1.0, 0.80, 0.50) if dark else (0.85, 0.47, 0.02)
    else:
        fill = (0.26, 0.39, 0.92) if dark else (0.09, 0.40, 0.85)
    ctx.set_source_rgb(*fill)
    capsule(min(w, max(h, round(w * (capacity / 100.0)))))
    ctx.fill()


def stay_awake_detail(state):
    """One caption shared by both panel renderers and Settings."""
    mode = state.get('stayAwakeMode')
    if mode in ('awake', 'unlocked'):
        effect = 'Blocks idle lock & sleep' if mode == 'unlocked' else 'Blocks sleep'
        remaining = state.get('stayAwakeRemaining')
        if state.get('stayAwakeDuration') == 'agents':
            limit = 'While agents run'
        elif remaining is not None:
            limit = f'{format_battery_duration(max(60, remaining))} left'
        else:
            limit = 'Until turned off'
        return f'{limit} · {effect}'
    reasons = state.get('autoAwakeReasons') or []
    if not reasons:
        return ''
    if len(reasons) > 1:
        return f'Awake for {reasons[0]} and {len(reasons) - 1} more'
    named = {'SSH session': 'an SSH session is connected', 'Live Activity': 'a Live Activity runs'}
    return 'Awake while ' + named.get(reasons[0], f'{reasons[0]} runs')


def active_inhibitors(state):
    """Name everything that keeps this computer awake now."""
    chosen = {'awake': 'Keep Awake', 'unlocked': 'Keep Unlocked'}.get(state.get('stayAwakeMode'))
    if chosen:
        chosen += ' · ' + stay_awake_detail(state).partition(' · ')[0]
    return ', '.join(filter(None, (chosen, *(state.get('autoAwakeReasons') or ()))))


# Panel status colors from the dark-panel tokens.
PANEL_WARNING = (0xFF, 0xCB, 0x80)
PANEL_CRITICAL = (0xFF, 0x9B, 0xA9)
PANEL_AWAKE = (0x73, 0xDE, 0xAD)


def panel_icon(battery, *, keep_awake=False, keep_unlocked=False, size=18, scale=2):
    """Render the Power indicator at twice its logical size, or None for the plain icon."""
    capacity = battery.get('capacity')
    tint = None
    if battery.get('present') and capacity is not None and is_discharging(battery):
        if capacity <= CRITICAL_BATTERY_PERCENT:
            tint = PANEL_CRITICAL
        elif capacity <= LOW_BATTERY_PERCENT:
            tint = PANEL_WARNING
    dot = PANEL_WARNING if keep_unlocked else PANEL_AWAKE if keep_awake else None
    if tint is None and dot is None:
        return None
    pixels = size * scale
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, pixels, pixels)
    ctx = cairo.Context(surface)
    try:
        info = Gtk.IconTheme.get_default().lookup_icon(
            panel_icon_name(battery), pixels, Gtk.IconLookupFlags.FORCE_SIZE)
        ink = Gdk.RGBA(*(channel / 255 for channel in tint or (255, 255, 255)), 1)
        # Theme glyphs carry their own warning colors. Use one ink for all of them.
        pixbuf, _ = info.load_symbolic(ink, ink, ink, ink)
    except (AttributeError, GLib.Error):
        return None
    Gdk.cairo_set_source_pixbuf(ctx, pixbuf, 0, 0)
    ctx.paint()
    if dot:
        radius = 3.5 * scale
        center = pixels - radius
        # Cut a ring so the dot stays separate from the glyph.
        ctx.set_operator(cairo.OPERATOR_CLEAR)
        ctx.arc(center, center, radius + scale, 0, math.tau)
        ctx.fill()
        ctx.set_operator(cairo.OPERATOR_OVER)
        ctx.set_source_rgb(*(channel / 255 for channel in dot))
        ctx.arc(center, center, radius, 0, math.tau)
        ctx.fill()
    surface.flush()
    return Gdk.pixbuf_get_from_surface(surface, 0, 0, pixels, pixels)


def panel_icon_name(battery):
    if not battery.get('present'):
        return 'ac-adapter-symbolic'
    return battery_icon_name(battery.get('capacity'), battery.get('status'))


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
        draw_battery_gauge(area, ctx, cap, battery.get('status') in ('Charging', 'Full'))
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
