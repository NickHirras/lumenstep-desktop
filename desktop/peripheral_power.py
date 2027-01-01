# SPDX-License-Identifier: GPL-2.0-or-later
"""Every wireless device's battery: one model that every surface takes its words from.

Combines Linux /sys/class/power_supply peripheral entries (including I2C-HID
USI pens on Chromebooks/Flex convertibles and Wacom AES digitizers on ThinkPads)
with BlueZ org.bluez.Battery1 readings. docs/hig/README.md, Device batteries,
says what is shown.

A device keeps its last reading while it stays connected, or, for a stylus,
paired or known to the screen. Active capacitive pens only report while the tip
is near the display, and other devices stop answering while they sleep. The
readings are remembered for the account (`load_memory`, `save_memory`).

Reading sysfs can wait on a device, so the shell reads on its status thread
(`Batteries.read`) and its surfaces show the snapshot kept there.
"""
from __future__ import annotations

from datetime import datetime
import json
import os
from pathlib import Path
import re
import tempfile
import threading
import time
from typing import Any

import battery_outlook
import clock_format

SYS_POWER_SUPPLY = Path('/sys/class/power_supply')


def _tokens() -> dict[str, Any]:
    here = Path(__file__).resolve().parent
    for path in (here / 'tokens.json', here.parent / 'docs/hig/tokens.json', Path('/opt/lumen/tokens.json')):
        try:
            found = json.loads(path.read_text(encoding='utf-8'))['power']
        except (OSError, ValueError, KeyError, TypeError):
            continue
        if isinstance(found, dict):
            return found
    return {}


_TOKENS = _tokens()
LOW_THRESHOLD = int(_TOKENS.get('lowPercent', 20))
CRITICAL_THRESHOLD = int(_TOKENS.get('criticalPercent', 10))
HELD_SECONDS = int(_TOKENS.get('deviceHeldSeconds', 600))
FORGET_SECONDS = 90 * 86400
MEMORY_ENV = 'LUMEN_DEVICE_BATTERY_STATE'
# The file is written again for a newer time only once it is this far behind.
_MEMORY_SLACK = {'readAt': HELD_SECONDS, 'seenAt': 86400}
_LEVELS = {'normal': 'good', 'high': 'good', 'full': 'good', 'good': 'good', 'low': 'low', 'critical': 'critical'}
_STEP_WORDS = {'good': 'Good', 'low': 'Low', 'critical': 'Very low'}
_PAGES = ('keyboard', 'mouse', 'touchpad', 'stylus')
_KIND_WORDS = {'keyboard': 'keyboard', 'mouse': 'mouse', 'touchpad': 'trackpad', 'stylus': 'stylus'}
_GENERIC_NAMES = {'stylus', 'wirelesskeyboard', 'wirelessmouse', 'wirelesstrackpad', 'headphones', 'speaker',
                  'controller', 'wirelessdevice', 'bluetoothdevice', 'device'}

_PERIPHERAL_TOKENS: tuple[str, ...] = (
    'hid', 'bluetooth', 'bt', 'mouse', 'keyboard', 'kbd', 'head', 'buds',
    'airpod', 'trackpad', 'touchpad', 'controller', 'wacom', 'sony', 'xbox',
    'dualshock', 'dualsense', 'gamepad', 'magic', 'logi', 'stylus', 'pen', 'usi',
)
_MAC_RE = re.compile(r'([0-9a-f]{2}(?:[:-][0-9a-f]{2}){5})', re.IGNORECASE)
_HEX_BUS_RE = re.compile(
    r'\b(?:[0-9a-f]{4}:)?[0-9a-f]{4}:[0-9a-f]{4}(?:\.[0-9a-f]+)?\b',
    re.IGNORECASE,
)
_ACPI_PREFIX_RE = re.compile(
    r'^(?:i2c-)?(?:elan|wacf|wcom|gdix|rayd|atml|nvtk|g2tp|goog)[0-9a-f]{3,4}(?::\d{2})?\b',
    re.IGNORECASE,
)
_PEN_WORD_RE = re.compile(r'\b(?:stylus|pen|pencil|wacom|usi)\b', re.IGNORECASE)

def memory_path() -> Path:
    """Where the account's device readings are kept. LUMEN_DEVICE_BATTERY_STATE names another file, for tests."""
    named = os.environ.get(MEMORY_ENV, '')
    if named:
        return Path(named)
    state = os.environ.get('XDG_STATE_HOME', '')
    return (Path(state) if state.startswith('/') else Path.home() / '.local/state') / 'lumenstep/device-batteries.json'


def load_memory(path: Path | None = None) -> dict[str, dict[str, Any]]:
    """What is remembered of each device, by its id. A missing or damaged file remembers nothing."""
    try:
        raw = json.loads((path or memory_path()).read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return {}
    if not isinstance(raw, dict):
        return {}
    memory = {}
    for key, entry in raw.items():
        if not isinstance(entry, dict):
            continue
        # Other keys, and `history` and `noticed`, are their owners' to check.
        if not _percent(entry.get('capacity')):
            entry['capacity'] = None
        if entry.get('level') not in _STEP_WORDS:
            entry['level'] = None
        for stamp in _MEMORY_SLACK:
            if stamp in entry and type(entry[stamp]) not in (int, float):
                del entry[stamp]
        memory[key] = entry
    return memory


def _memory_changed(old: dict, new: dict) -> bool:
    if old.keys() != new.keys():
        return True
    for key, entry in new.items():
        was = old[key]
        if ({k: v for k, v in entry.items() if k not in _MEMORY_SLACK}
                != {k: v for k, v in was.items() if k not in _MEMORY_SLACK}):
            return True
        if any(abs(entry.get(k, 0) - was.get(k, 0)) >= slack for k, slack in _MEMORY_SLACK.items()):
            return True
    return False


def save_memory(memory: dict[str, dict[str, Any]], path: Path | None = None) -> bool:
    """Keep `memory` for the next session, privately. Writes only when it changed, and says whether it did."""
    path = path or memory_path()
    if not _memory_changed(load_memory(path), memory):
        return False
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        descriptor, temporary = tempfile.mkstemp(prefix='.device-batteries.', dir=path.parent)  # mode 0600
        try:
            with os.fdopen(descriptor, 'w', encoding='utf-8') as stream:
                json.dump(memory, stream, sort_keys=True)
            os.replace(temporary, path)
        except BaseException:
            Path(temporary).unlink(missing_ok=True)
            raise
    except (OSError, TypeError, ValueError):
        return False
    return True


def _percent(value: Any) -> bool:
    return type(value) is int and 0 <= value <= 100


def _read_text(path: Path, limit: int = 160) -> str | None:
    try:
        raw = path.read_text(encoding='utf-8', errors='replace')
    except OSError:
        return None
    text = raw[:limit].strip()
    return text if text else None


def _read_int(path: Path) -> int | None:
    text = _read_text(path)
    if text is None:
        return None
    try:
        return int(text)
    except ValueError:
        return None


def _read_capacity(entry: Path) -> int | None:
    cap = _read_int(entry / 'capacity')
    if cap is not None:
        return max(0, min(100, cap))
    for now_key, full_key in (('energy_now', 'energy_full'), ('charge_now', 'charge_full')):
        now_v = _read_int(entry / now_key)
        full_v = _read_int(entry / full_key)
        if now_v is not None and full_v is not None and full_v > 0:
            return max(0, min(100, int(round((now_v / full_v) * 100.0))))
    return None


def _extract_mac(text: str) -> str:
    m = _MAC_RE.search(text or '')
    return m.group(1).lower().replace('-', ':') if m else ''


def _sibling_input_info(entry: Path) -> tuple[list[str], bool]:
    """Return (sibling input device names, has_pen_tool_capability) under entry/device."""
    dev_dir = entry / 'device'
    try:
        if not dev_dir.exists():
            return [], False
    except OSError:
        return [], False

    names: list[str] = []
    has_pen_cap = False
    candidates: list[Path] = []
    for pattern in ('input/input*', '*/input/input*'):
        try:
            candidates.extend(sorted(dev_dir.glob(pattern)))
        except OSError:
            pass

    for inp in candidates[:12]:
        nm = _read_text(inp / 'name')
        if nm and nm not in names:
            names.append(nm)
        # Linux EV_KEY bitmap: BTN_TOOL_PEN is 0x140 (bit 320 -> word index 5 from right on 64-bit).
        key_caps = _read_text(inp / 'capabilities/key', limit=512)
        if key_caps:
            words = key_caps.split()
            try:
                bits = 0
                for w in words:
                    bits = (bits << (len(w) * 4)) | int(w, 16)
                if bits & (1 << 0x140):
                    has_pen_cap = True
            except ValueError:
                pass
    return names, has_pen_cap


def classify_supply(
    entry_name: str,
    model_name: str | None,
    manufacturer: str | None,
    sibling_names: list[str],
    has_pen_cap: bool,
    scope: str,
) -> str:
    """Classify a peripheral power_supply entry into a device category."""
    low_entry = entry_name.lower()
    joined = ' '.join(
        part for part in (entry_name, model_name or '', manufacturer or '', *sibling_names) if part
    ).lower()

    if has_pen_cap or low_entry.startswith(('wacom_battery', 'usi')) or _PEN_WORD_RE.search(joined):
        return 'stylus'
    # Bus 0018 is BUS_I2C: internal laptop touchpads/keyboards carry no battery,
    # so an I2C-HID Device-scoped battery is an active screen digitizer stylus.
    if low_entry.startswith('hid-0018:') and scope == 'device':
        return 'stylus'
    if any(tok in joined for tok in ('headphone', 'headset', 'buds', 'airpod', 'earbud')):
        return 'headphones'
    if any(tok in joined for tok in ('speaker', 'soundbar', 'boombox')):
        return 'speaker'
    if any(tok in joined for tok in ('trackpad', 'touchpad', 'magic trackpad')):
        return 'touchpad'
    if any(tok in joined for tok in ('mouse', 'mx master', 'mx anywhere', 'mx ergo', 'deathadder', 'g pro')):
        return 'mouse'
    if any(tok in joined for tok in ('keyboard', 'kbd', 'keychron', 'hhkb')):
        return 'keyboard'
    if any(tok in joined for tok in ('controller', 'dualshock', 'dualsense', 'xbox', 'gamepad', 'joy-con')):
        return 'controller'
    return 'bluetooth'


def clean_hardware_label(raw: str | None, category: str = 'stylus') -> str:
    """Turn a kernel/udev input or power_supply label into plain human words."""
    if not raw:
        return 'Stylus' if category == 'stylus' else category.title()
    text = re.sub(r'\s+', ' ', raw).strip()
    if not text or _MAC_RE.fullmatch(text):
        return 'Stylus' if category == 'stylus' else category.title()

    low = text.lower()
    # Strip raw hex bus/vendor:product tags and ACPI controller prefixes (e.g. ELAN9008:00 04F3:2C82).
    had_wacom = 'wacom' in low or low.startswith(('wacf', 'wcom'))
    had_usi = 'usi' in low
    cleaned = _HEX_BUS_RE.sub('', text)
    cleaned = _ACPI_PREFIX_RE.sub('', cleaned)
    cleaned = _MAC_RE.sub('', cleaned)
    cleaned = re.sub(r'\b(?:Multi-Touch(?: by \S+)?|Touchscreen|I2C|HID)\b', '', cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r'[_/]+', ' ', cleaned)
    cleaned = re.sub(r'\s*[-:]+\s*$', '', cleaned)
    cleaned = re.sub(r'^\s*[-:]+\s*', '', cleaned)
    cleaned = re.sub(r'\s+', ' ', cleaned).strip()

    if category == 'stylus':
        if not cleaned or cleaned.lower() in ('stylus', 'pen', 'battery', 'device', 'peripheral'):
            if had_usi:
                return 'USI Stylus'
            if had_wacom:
                return 'Wacom Stylus'
            return 'Stylus'
        if had_wacom and 'wacom' not in cleaned.lower() and 'lenovo' not in cleaned.lower() and 'thinkpad' not in cleaned.lower():
            return 'Wacom Stylus'
        if cleaned.lower().startswith('hidpp battery'):
            return 'Stylus'
        return cleaned[:36]

    if not cleaned or cleaned.lower().startswith(('hidpp battery', 'hid ')):
        return {
            'keyboard': 'Wireless Keyboard',
            'mouse': 'Wireless Mouse',
            'touchpad': 'Wireless Trackpad',
            'headphones': 'Headphones',
            'speaker': 'Speaker',
            'controller': 'Controller',
        }.get(category, 'Wireless Device')
    return cleaned[:36]


def _pick_friendly_name(
    entry_name: str,
    model_name: str | None,
    manufacturer: str | None,
    sibling_names: list[str],
    category: str,
) -> str:
    if model_name:
        label = clean_hardware_label(model_name, category)
        if label.lower() not in ('stylus', 'wireless device', 'bluetooth'):
            if manufacturer:
                mfg = clean_hardware_label(manufacturer, '')
                if mfg and mfg.lower() not in label.lower() and len(f'{mfg} {label}') <= 36:
                    if mfg.lower() not in ('elan', 'goodix', 'raydium', 'atmel', 'hid'):
                        return f'{mfg} {label}'
            return label
    for sib in sibling_names:
        if category == 'stylus' and _PEN_WORD_RE.search(sib):
            return clean_hardware_label(sib, category)
    if sibling_names:
        return clean_hardware_label(sibling_names[0], category)
    return clean_hardware_label(model_name or entry_name, category)


def _figure(capacity: int | None, level: str | None) -> str:
    return f'{capacity}%' if capacity is not None else _STEP_WORDS.get(level, '')


def describe(device: dict[str, Any], now: float) -> dict[str, Any]:
    """Add what every surface says about a device to what was read of it."""
    capacity, charging, unread = device['capacity'], device['charging'], device['unread']
    level = device['level'] if device['steps'] else None
    spent = charging is not True and not unread
    critical = spent and (level == 'critical' if capacity is None else capacity <= CRITICAL_THRESHOLD)
    low = critical or spent and (level == 'low' if capacity is None else capacity <= LOW_THRESHOLD)
    age = max(0.0, now - device['readAt'])
    held = not unread and age > HELD_SECONDS
    estimate = '' if held or unread or capacity is None else device['estimate']
    if unread:
        words = 'Battery level not read yet'
    elif held and age < 3600:
        words = f'Read {int(age // 60)} min ago'
    elif held:
        words = f'Read at {clock_format.format_time(datetime.fromtimestamp(device["readAt"]))}'
    elif charging is True:
        words = 'Charging'
    elif low:
        words = 'Very low battery' if critical else 'Low battery'
    else:
        words = 'Charged' if device['full'] else estimate
    if unread or capacity is None:
        tone = 'none'
    elif held:
        tone = 'held'
    else:
        tone = 'filling' if charging is True else 'critical' if critical else 'low' if low else 'plenty'
    if unread:
        said = ['battery level not read yet']
    else:
        said = [f'battery {capacity} percent' if capacity is not None
                else f'battery {_STEP_WORDS.get(level, "").lower()}']
        if capacity is not None and low:
            said.append('very low' if critical else 'low')
        if held:
            minutes = int(age // 60)
            said.append(f'read {minutes} minutes ago' if age < 3600 else words[0].lower() + words[1:])
        elif charging is True:
            said.append('charging')
        elif device['full']:
            said.append('charged')
        if estimate:
            said.append(estimate[0].lower() + estimate[1:])
    category = device['category']
    return dict(
        device, low=low, critical=critical, held=held, estimate=estimate, words=words, status=words,
        figure='' if unread else _figure(capacity, level), tone=tone,
        note=f'This {_KIND_WORDS.get(category, "device")} reports its battery in steps' if device['steps'] else '',
        spoken=', '.join([device['name'], *said]),
        opens=category if category in _PAGES else 'bluetooth',
    )


def _test_fixture() -> dict[str, Any] | None:
    raw = (os.environ.get('LUMEN_TEST_PERIPHERAL_POWER') or '').strip()
    if not raw:
        return None
    try:
        if raw.startswith('{'):
            data = json.loads(raw)
        else:
            data = json.loads(Path(raw).read_text(encoding='utf-8'))
        return data if isinstance(data, dict) else None
    except (OSError, ValueError):
        return None


def _stable_id(entry_name: str, mac: str, serial: str) -> str:
    """An id that survives a reconnect, which gives a HID supply a new instance number."""
    if mac or serial:
        return f'dev:{mac or serial.lower()}'
    return 'sys:' + re.sub(r'\.[0-9a-fA-F]{4}(?=(-battery)?$)', '', entry_name)


def _scan_sysfs(base: Path) -> list[dict[str, Any]]:
    try:
        entries = sorted(base.iterdir(), key=lambda p: p.name.lower())
    except OSError:
        return []
    found: list[dict[str, Any]] = []
    for entry in entries:
        try:
            if not entry.is_dir():
                continue
        except OSError:
            continue

        supply_type = (_read_text(entry / 'type') or '').lower()
        if supply_type and supply_type != 'battery':
            continue

        name_low = entry.name.lower()
        scope = (_read_text(entry / 'scope') or '').lower()
        if scope == 'system':
            continue
        is_host = scope != 'device' and name_low.startswith(('bat', 'cmb', 'macsmc'))
        if is_host:
            continue
        if not supply_type and scope != 'device' and not any(tok in name_low for tok in _PERIPHERAL_TOKENS):
            continue

        model_name = _read_text(entry / 'model_name')
        manufacturer = _read_text(entry / 'manufacturer')
        serial = _read_text(entry / 'serial_number') or _read_text(entry / 'device/uniq') or ''
        sibling_names, has_pen_cap = _sibling_input_info(entry)
        category = classify_supply(entry.name, model_name, manufacturer, sibling_names, has_pen_cap, scope)

        present = _read_text(entry / 'present')
        online = _read_text(entry / 'online')
        status_low = (_read_text(entry / 'status') or 'Unknown').lower()
        capacity = _read_capacity(entry)
        level = _LEVELS.get((_read_text(entry / 'capacity_level') or '').lower())
        steps = level is not None and not capacity
        # Out of range or asleep: present=0, online=0, no value (ENODATA), or 0% and Unknown.
        read = not (
            present == '0'
            or online == '0'
            or (capacity is None and not steps)
            or (not steps and capacity == 0 and status_low == 'unknown' and present != '1')
        )
        charging = {'charging': True, 'discharging': False, 'not charging': False, 'full': False}.get(status_low)
        if steps:
            capacity = None
        # Linux HID pens report Discharging or Unknown even at 100%.
        full = status_low == 'full' or (charging is not True
                                         and (capacity == 100 or (steps and (_read_text(entry / 'capacity_level') or '') == 'Full')))
        mac = _extract_mac(entry.name) or _extract_mac(serial) or _extract_mac(model_name or '')
        found.append({
            'key': _stable_id(entry.name, mac, serial),
            'mac': mac,
            'ids': {mac or serial.lower()} - {''},
            'name': _pick_friendly_name(entry.name, model_name, manufacturer, sibling_names, category),
            'category': category,
            'source': 'sysfs',
            'connected': True,
            'read': read,
            'capacity': capacity if read else None,
            'level': level if read and steps else None,
            'steps': bool(read and steps),
            'charging': charging if read else None,
            'full': bool(read and full),
        })
    return found


def _scan_bluetooth(bt: dict[str, Any]) -> list[dict[str, Any]]:
    """Connected devices, and paired BLE styluses that report a battery."""
    if not bt.get('powered', True):
        return []
    candidates = [(item, True) for item in bt.get('connected') or () if isinstance(item, dict)]
    candidates += [(item, False) for item in bt.get('paired') or ()
                   if isinstance(item, dict) and str(item.get('category') or '') == 'stylus']
    found: list[dict[str, Any]] = []
    seen: set[str] = set()
    for item, connected in candidates:
        path = str(item.get('path') or '')
        if path and path in seen:
            continue
        seen.add(path)
        value = item.get('battery')
        capacity = (max(0, min(100, int(round(value))))
                    if type(value) in (int, float) else None)
        mac = _extract_mac(str(item.get('address') or '')) or _extract_mac(path.replace('_', ':'))
        name = str(item.get('name') or 'Bluetooth Device').strip()
        low_name = name.lower()
        category = str(item.get('category') or 'bluetooth')
        if category == 'mouse' and ('trackpad' in low_name or 'touchpad' in low_name):
            category = 'touchpad'
        elif category not in ('stylus', 'keyboard', 'mouse', 'touchpad', 'headphones', 'speaker') \
                and _PEN_WORD_RE.search(low_name):
            category = 'stylus'
        found.append({
            'key': f'dev:{mac}' if mac else (path or f'bt:{name}'),
            'mac': mac,
            'ids': {mac} - {''},
            'name': name[:36],
            'category': category,
            'source': 'bluetooth',
            'connected': connected,
            'read': capacity is not None,
            'capacity': capacity,
            'level': None,
            'steps': False,
            'charging': None,       # BlueZ has no word for it.
            'full': False,
        })
    return found


def _normalized(name: str) -> str:
    return re.sub(r'[^a-z0-9]', '', name.lower())


def _same_device(one: dict, other: dict) -> bool:
    """Whether a receiver, a cable or Bluetooth show the same device twice."""
    if one['ids'] & other['ids']:
        return True
    name = _normalized(one['name'])
    if name != _normalized(other['name']) or name in _GENERIC_NAMES:
        return False
    if one['mac'] and other['mac']:
        return False
    # Two of one model on a receiver have a serial each.
    return not (one['source'] == other['source'] == 'sysfs' and one['ids'] and other['ids'])


def _merge_duplicates(found: list[dict[str, Any]]) -> list[dict[str, Any]]:
    def worth(item):
        return (item['connected'], item['read'], item['capacity'] is not None,
                item['charging'] is not None, item['source'] == 'sysfs')

    devices: list[dict[str, Any]] = []
    for item in sorted(found, key=worth, reverse=True):
        kept = next((d for d in devices if _same_device(d, item)), None)
        if kept is None:
            devices.append(dict(item, keys=[item['key']]))
            continue
        kept['keys'].append(item['key'])
        kept['ids'] = kept['ids'] | item['ids']
        kept['mac'] = kept['mac'] or item['mac']
        if kept['category'] == 'bluetooth':
            kept['category'] = item['category']
        if kept['charging'] is None:
            kept['charging'] = item['charging']
    return devices


def _remembered(item: dict, memory: dict, taken: set[str]) -> tuple[str, dict]:
    """The id and memory entry of a device, by any of the ways it has been connected."""
    keys = list(item['keys'])
    keys += [key for key, entry in memory.items()
             if key not in keys and set(keys) & set(entry.get('also') or ())]
    key = next((k for k in keys if k in memory and k not in taken), keys[0])
    number = 2
    while key in taken:
        key, number = f'{keys[0]}#{number}', number + 1
    entry = memory.get(key) or {'rechargeable': False, 'capacity': None, 'level': None,
                                'readAt': 0.0, 'history': [], 'noticed': ''}
    others = sorted(set(entry.get('also') or ()) | set(item['keys']) - {key})
    if others:
        entry['also'] = others
    if any(memory.get(k, {}).get('rechargeable') for k in item['keys']):
        entry['rechargeable'] = True
    return key, entry


def _compose(
    found: list[dict[str, Any]],
    memory: dict[str, dict[str, Any]],
    now: float,
    *,
    digitizer_present: bool,
    digitizer_name: str,
) -> dict[str, Any]:
    devices: list[dict[str, Any]] = []
    awaiting_stylus: dict[str, Any] | None = None
    taken: set[str] = set()
    for item in _merge_duplicates(found):
        key, entry = _remembered(item, memory, taken)
        known = entry.get('capacity') is not None or entry.get('level') is not None
        live = item['connected'] and item['read']
        if not item['read'] and not known:
            if item['category'] == 'stylus' and item['source'] == 'sysfs':
                awaiting_stylus = awaiting_stylus or {'id': key, 'name': item['name']}
                continue
            if item['source'] == 'bluetooth':
                continue            # Nothing says this device has a battery.
        taken.add(key)
        charging = item['charging']
        if live:
            entry.update(capacity=item['capacity'], level=item['level'], charging=charging,
                         full=item['full'], readAt=now, name=item['name'])
            if charging is True:
                entry['rechargeable'] = True
            if not item['steps']:
                battery_outlook.note(entry, now, item['capacity'], charging)
        elif not known and item['read']:
            # A paired stylus that is out of reach, met for the first time.
            entry.update(capacity=item['capacity'], readAt=now, name=item['name'])
            known = True
        entry['seenAt'] = now
        memory[key] = entry
        unread = not live and not known
        capacity = None if unread else entry.get('capacity')
        level = None if unread else entry.get('level')
        if not live:
            charging = None if unread else entry.get('charging')
        estimate = ''
        if not unread and capacity is not None and now - entry.get('readAt', 0) <= HELD_SECONDS:
            estimate = battery_outlook.phrase(entry, now, capacity, charging)
        devices.append(describe({
            'id': key,
            'name': item['name'] if live else str(entry.get('name') or item['name']),
            'category': item['category'],
            'source': item['source'],
            'capacity': capacity,
            'steps': capacity is None and level is not None,
            'level': level if capacity is None else None,
            'charging': charging,
            'full': bool(not unread and entry.get('full')),
            'rechargeable': bool(entry.get('rechargeable')),
            'readAt': 0.0 if unread else entry.get('readAt', now),
            'unread': unread,
            'estimate': estimate,
            'live': live,
            'cached': not live and not unread,
        }, now))

    for key in [k for k, entry in memory.items() if now - entry.setdefault('seenAt', now) > FORGET_SECONDS]:
        del memory[key]

    return _assemble_snapshot(
        devices,
        awaiting_stylus=awaiting_stylus,
        digitizer_present=digitizer_present,
        digitizer_name=digitizer_name,
    )


def _scan(sysfs: Path | None, bluetooth_state: dict[str, Any] | None) -> list[dict[str, Any]]:
    bt = bluetooth_state if isinstance(bluetooth_state, dict) else {}
    return _scan_sysfs(sysfs if sysfs is not None else SYS_POWER_SUPPLY) + _scan_bluetooth(bt)


def read_peripheral_batteries(
    sysfs: Path | None = None,
    *,
    bluetooth_state: dict[str, Any] | None = None,
    digitizer_present: bool = False,
    digitizer_name: str = '',
    memory: dict[str, dict[str, Any]] | None = None,
    now: float | None = None,
) -> dict[str, Any]:
    """Read every device's battery. `memory` (see `load_memory`) is updated in place.

    Reading sysfs can wait on a device: never call this on the shell's main loop.
    Without `memory`, nothing is held from one call to the next.
    """
    now = time.time() if now is None else now
    fixture = _test_fixture() if sysfs is None else None
    if fixture is not None:
        return _normalize_fixture(fixture, now, digitizer_present=digitizer_present, digitizer_name=digitizer_name)
    return _compose(_scan(sysfs, bluetooth_state), {} if memory is None else memory, now,
                    digitizer_present=digitizer_present, digitizer_name=digitizer_name)


def empty_snapshot() -> dict[str, Any]:
    return _assemble_snapshot([], awaiting_stylus=None, digitizer_present=False, digitizer_name='')


class Batteries:
    """The account's one reading of its devices and the one owner of what is remembered of them.

    `read` runs on a worker thread and every surface shows `snapshot`. Hold
    `lock` to use `memory` from another thread, and `save` after changing it.
    A preview (`persist` False) neither reads nor writes the account's file.
    """

    def __init__(self, *, persist: bool = True, path: Path | None = None) -> None:
        self.persist, self.path = persist, path
        self.lock = threading.RLock()
        self.memory: dict[str, dict[str, Any]] | None = None
        self.snapshot = empty_snapshot()

    def read(self, sysfs: Path | None = None, *, bluetooth_state: dict[str, Any] | None = None,
             digitizer_present: bool = False, digitizer_name: str = '') -> dict[str, Any]:
        # The devices are asked without the lock, so the main loop never waits for one.
        found = _scan(sysfs, bluetooth_state)
        with self.lock:
            if self.memory is None:
                self.memory = load_memory(self.path) if self.persist else {}
            self.snapshot = _compose(found, self.memory, time.time(),
                                     digitizer_present=digitizer_present, digitizer_name=digitizer_name)
            self.save()
            return self.snapshot

    def save(self) -> None:
        with self.lock:
            if self.persist and self.memory is not None:
                save_memory(self.memory, self.path)


def _normalize_fixture(
    fixture: dict[str, Any],
    now: float,
    *,
    digitizer_present: bool,
    digitizer_name: str,
) -> dict[str, Any]:
    devs: list[dict[str, Any]] = []
    for idx, raw in enumerate(fixture.get('devices') or ()):
        if not isinstance(raw, dict):
            continue
        cap = raw.get('capacity')
        cap = None if cap is None else max(0, min(100, int(cap)))
        level = None if cap is not None else _LEVELS.get(str(raw.get('level') or '').lower())
        unread = bool(raw.get('unread', cap is None and level is None))
        if unread:
            cap = level = None
        chg = raw.get('charging', False)
        chg = None if chg is None or unread else bool(chg)
        cat = str(raw.get('category') or 'stylus')
        read_ago = float(raw.get('readAgo', 0))
        cached = bool(raw.get('cached', read_ago > HELD_SECONDS))
        devs.append(describe({
            'id': str(raw.get('id') or f'test-{idx}'),
            'name': str(raw.get('name') or clean_hardware_label('', cat)),
            'category': cat,
            'source': str(raw.get('source') or 'sysfs'),
            'capacity': cap,
            'steps': level is not None,
            'level': level,
            'charging': chg,
            'full': bool(raw.get('full', cap == 100 and chg is False)),
            'rechargeable': bool(raw.get('rechargeable', chg is True)),
            'readAt': 0.0 if unread else now - read_ago,
            'unread': unread,
            'estimate': str(raw.get('estimate') or ''),
            'live': not cached and not unread,
            'cached': cached,
        }, now))
    awaiting = fixture.get('awaitingStylus')
    if not isinstance(awaiting, dict):
        awaiting = None
    dig_present = bool(fixture.get('digitizerPresent', digitizer_present))
    dig_name = str(fixture.get('digitizerName', digitizer_name) or '')
    return _assemble_snapshot(
        devs,
        awaiting_stylus=awaiting,
        digitizer_present=dig_present,
        digitizer_name=dig_name,
    )


def _assemble_snapshot(
    devices: list[dict[str, Any]],
    *,
    awaiting_stylus: dict[str, Any] | None,
    digitizer_present: bool,
    digitizer_name: str,
) -> dict[str, Any]:
    # Very low, then low, then the lowest first. Steps that are good and unread devices have no level to order.
    ordered = sorted(
        devices,
        key=lambda d: (0 if d['critical'] else 1 if d['low'] else 2 if d['capacity'] is not None else 3,
                       d['capacity'] or 0, d['name'].lower()),
    )

    by_cat: dict[str, list[dict[str, Any]]] = {
        'stylus': [],
        'keyboard': [],
        'mouse': [],
        'touchpad': [],
    }
    for dev in ordered:
        cat = dev['category']
        if cat in by_cat:
            by_cat[cat].append(dev)

    stylus_devs = by_cat['stylus']
    fallback_name = clean_hardware_label(digitizer_name, 'stylus') if digitizer_name else 'Stylus'

    if stylus_devs:
        primary = next((d for d in stylus_devs if d['live']), stylus_devs[0])
        cap, figure, words = primary['capacity'], primary['figure'], primary['words']
        if primary['charging'] is True:
            short = f'Charging · {figure}'
        elif primary['low'] and cap is not None:
            short = f'{"Very low" if primary["critical"] else "Low"} · {figure}'
        else:
            short = figure
        stylus_info = {
            'present': True,
            'name': primary['name'],
            # A pen that reports steps has no figure, so nothing may draw one.
            'hasBattery': cap is not None,
            'batterySupported': True,
            'awaitingProximity': False,
            'status': ' · '.join(part for part in (figure, words) if part),
            'shortStatus': short,
            **{key: primary[key] for key in (
                'capacity', 'charging', 'full', 'low', 'critical', 'cached', 'steps', 'level', 'held',
                'figure', 'words', 'tone', 'note', 'estimate', 'spoken')},
        }
    elif awaiting_stylus is not None:
        stylus_info = {
            'present': True,
            'name': str(awaiting_stylus.get('name') or fallback_name),
            'hasBattery': False,
            'batterySupported': True,
            'awaitingProximity': True,
            'capacity': None,
            'charging': False,
            'full': False,
            'low': False,
            'critical': False,
            'cached': False,
            'status': 'Touch the screen with your pen to read its battery',
            'shortStatus': 'Ready',
        }
    elif digitizer_present:
        stylus_info = {
            'present': True,
            'name': fallback_name,
            'hasBattery': False,
            'batterySupported': False,
            'awaitingProximity': False,
            'capacity': None,
            'charging': False,
            'full': False,
            'low': False,
            'critical': False,
            'cached': False,
            'status': 'Pen digitizer ready · Battery level is shown when a supported active pen reports it',
            'shortStatus': 'Ready',
        }
    else:
        stylus_info = {
            'present': False,
            'name': 'Stylus',
            'hasBattery': False,
            'batterySupported': False,
            'awaitingProximity': False,
            'capacity': None,
            'charging': False,
            'full': False,
            'low': False,
            'critical': False,
            'cached': False,
            'status': 'No stylus or pen digitizer detected',
            'shortStatus': 'Unavailable',
        }

    return {
        'devices': ordered,
        'byCategory': by_cat,
        'stylus': stylus_info,
    }
