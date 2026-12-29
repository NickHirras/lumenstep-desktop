# SPDX-License-Identifier: GPL-2.0-or-later
"""Stylus, digitizer and wireless input peripheral battery telemetry.

Combines Linux /sys/class/power_supply peripheral entries (including I2C-HID
USI pens on Chromebooks/Flex convertibles and Wacom AES digitizers on ThinkPads)
with BlueZ org.bluez.Battery1 readings.

Active capacitive pens (USI and Wacom AES) only transmit battery telemetry over
the electrostatic link while the tip is touching or hovering near the display;
lifting the pen often flips sysfs `present` to 0 or `capacity` to 0 / ENODATA.
We retain the last confirmed in-proximity reading for the session so lifting
the pen to check Quick Settings or System Settings still shows its charge.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import tempfile
import time
from typing import Any

SYS_POWER_SUPPLY = Path('/sys/class/power_supply')
LOW_THRESHOLD = 20
CRITICAL_THRESHOLD = 10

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

# Session-scoped cache of last valid stylus readings keyed by supply ID.
_STYLUS_CACHE: dict[str, dict[str, Any]] = {}


def clear_stylus_cache() -> None:
    """Reset in-memory stylus proximity cache (for deterministic tests)."""
    _STYLUS_CACHE.clear()


def _runtime_cache_path() -> Path | None:
    run = (os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR') or '').strip()
    if not run.startswith('/'):
        return None
    base = Path(run)
    return base / 'lumen-stylus-battery.json' if base.is_dir() else None


def _load_runtime_cache() -> dict[str, dict[str, Any]]:
    path = _runtime_cache_path()
    if path is None or not path.is_file():
        return {}
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return {}
    if not isinstance(raw, dict):
        return {}
    out: dict[str, dict[str, Any]] = {}
    for key, val in raw.items():
        if isinstance(key, str) and isinstance(val, dict):
            cap = val.get('capacity')
            if isinstance(cap, int) and not isinstance(cap, bool) and 0 <= cap <= 100:
                out[key] = val
    return out


def _save_runtime_cache(cache: dict[str, dict[str, Any]]) -> None:
    path = _runtime_cache_path()
    if path is None:
        return
    try:
        payload = json.dumps(cache, sort_keys=True).encode('utf-8')
        fd, tmp = tempfile.mkstemp(prefix='.stylus-bat-', dir=str(path.parent))
        try:
            with os.fdopen(fd, 'wb') as handle:
                handle.write(payload)
            os.chmod(tmp, 0o600)
            os.replace(tmp, path)
        except Exception:
            try:
                os.unlink(tmp)
            except OSError:
                pass
    except OSError:
        pass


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


def _format_status(capacity: int, charging: bool, full: bool, cached: bool) -> str:
    if charging:
        return 'Charging' if not cached else 'Charging · Last read on screen'
    if full:
        return 'Full' if not cached else 'Full · Last read on screen'
    if capacity <= CRITICAL_THRESHOLD:
        return 'Critical battery · Last read on screen' if cached else 'Critical battery'
    if capacity <= LOW_THRESHOLD:
        return 'Low battery · Last read on screen' if cached else 'Low battery'
    return 'Last read on screen' if cached else 'Connected'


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


def read_peripheral_batteries(
    sysfs: Path | None = None,
    *,
    bluetooth_state: dict[str, Any] | None = None,
    digitizer_present: bool = False,
    digitizer_name: str = '',
    persist_cache: bool = True,
) -> dict[str, Any]:
    """Read peripheral and stylus battery status without blocking on hardware or D-Bus."""
    fixture = _test_fixture() if sysfs is None else None
    if fixture is not None:
        return _normalize_fixture(fixture, digitizer_present=digitizer_present, digitizer_name=digitizer_name)

    base = sysfs if sysfs is not None else SYS_POWER_SUPPLY
    use_runtime_cache = persist_cache and (sysfs is None)
    cache = {**_load_runtime_cache(), **_STYLUS_CACHE} if use_runtime_cache else dict(_STYLUS_CACHE)
    cache_dirty = False

    try:
        entries = sorted(base.iterdir(), key=lambda p: p.name.lower())
    except OSError:
        entries = []

    devices: list[dict[str, Any]] = []
    awaiting_stylus: dict[str, Any] | None = None
    seen_macs: set[str] = set()
    seen_names: set[str] = set()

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
        serial = _read_text(entry / 'serial_number') or ''
        sibling_names, has_pen_cap = _sibling_input_info(entry)
        category = classify_supply(entry.name, model_name, manufacturer, sibling_names, has_pen_cap, scope)
        friendly = _pick_friendly_name(entry.name, model_name, manufacturer, sibling_names, category)

        present = _read_text(entry / 'present')
        online = _read_text(entry / 'online')
        raw_status = _read_text(entry / 'status') or 'Unknown'
        status_low = raw_status.lower()
        cap = _read_capacity(entry)

        # Detect out-of-proximity active pens (present=0, online=0, ENODATA, or 0%+Unknown).
        out_of_range = (
            present == '0'
            or online == '0'
            or cap is None
            or (category == 'stylus' and cap == 0 and status_low == 'unknown' and present != '1')
        )

        if out_of_range:
            if category == 'stylus':
                prev = cache.get(entry.name)
                if prev is not None:
                    c_cap = int(prev['capacity'])
                    c_chg = bool(prev.get('charging', False))
                    c_full = bool(prev.get('full', False)) or (c_cap >= 100 and not c_chg)
                    c_name = str(prev.get('name') or friendly)
                    dev = {
                        'id': entry.name,
                        'name': c_name,
                        'category': 'stylus',
                        'capacity': c_cap,
                        'charging': c_chg,
                        'full': c_full,
                        'low': (not c_chg) and c_cap <= LOW_THRESHOLD,
                        'critical': (not c_chg) and c_cap <= CRITICAL_THRESHOLD,
                        'cached': True,
                        'live': False,
                        'source': 'sysfs',
                        'status': _format_status(c_cap, c_chg, c_full, cached=True),
                    }
                    devices.append(dev)
                    seen_names.add(c_name.lower())
                elif awaiting_stylus is None:
                    awaiting_stylus = {
                        'id': entry.name,
                        'name': friendly,
                    }
            continue

        assert cap is not None
        charging = status_low == 'charging'
        # Note: Linux HID stylus batteries report Discharging/Unknown even at 100%;
        # cap == 100 without charging is still 100% full charge for user display.
        full = (status_low == 'full') or (cap >= 100 and not charging)
        mac = _extract_mac(entry.name) or _extract_mac(serial) or _extract_mac(model_name or '')
        if mac:
            seen_macs.add(mac)
        seen_names.add(friendly.lower())

        dev = {
            'id': entry.name,
            'name': friendly,
            'category': category,
            'capacity': cap,
            'charging': charging,
            'full': full,
            'low': (not charging) and cap <= LOW_THRESHOLD,
            'critical': (not charging) and cap <= CRITICAL_THRESHOLD,
            'cached': False,
            'live': True,
            'source': 'sysfs',
            'status': _format_status(cap, charging, full, cached=False),
        }
        devices.append(dev)

        if category == 'stylus':
            snap = {
                'name': friendly,
                'capacity': cap,
                'charging': charging,
                'full': full,
                'updated': int(time.time()),
            }
            if _STYLUS_CACHE.get(entry.name) != snap:
                _STYLUS_CACHE[entry.name] = snap
                cache[entry.name] = snap
                cache_dirty = True

    if cache_dirty and use_runtime_cache:
        _save_runtime_cache(cache)

    # Merge BlueZ Battery1 peripherals (connected devices, plus paired BLE styluses that report battery).
    bt = bluetooth_state if isinstance(bluetooth_state, dict) else {}
    if bt.get('powered', True):
        bt_candidates: list[tuple[dict[str, Any], bool]] = []
        for item in bt.get('connected') or ():
            if isinstance(item, dict):
                bt_candidates.append((item, True))
        for item in bt.get('paired') or ():
            if isinstance(item, dict) and str(item.get('category') or '') == 'stylus':
                bt_candidates.append((item, False))

        seen_bt_paths: set[str] = set()
        for item, is_conn in bt_candidates:
            path = str(item.get('path') or '')
            if path and path in seen_bt_paths:
                continue
            if path:
                seen_bt_paths.add(path)
            raw_bat = item.get('battery')
            if isinstance(raw_bat, bool) or not isinstance(raw_bat, (int, float)):
                continue
            cap = max(0, min(100, int(round(raw_bat))))
            addr = _extract_mac(str(item.get('address') or '')) or _extract_mac(path.replace('_', ':'))
            if addr and addr in seen_macs:
                continue
            raw_name = str(item.get('name') or 'Bluetooth Device').strip()
            bt_cat = str(item.get('category') or 'bluetooth')
            low_nm = raw_name.lower()
            if bt_cat == 'mouse' and ('trackpad' in low_nm or 'touchpad' in low_nm):
                cat = 'touchpad'
            elif bt_cat in ('stylus', 'keyboard', 'mouse', 'touchpad', 'headphones', 'speaker'):
                cat = bt_cat
            elif _PEN_WORD_RE.search(low_nm):
                cat = 'stylus'
            else:
                cat = bt_cat
            if low_nm in seen_names:
                continue
            seen_names.add(low_nm)
            if addr:
                seen_macs.add(addr)
            full = cap >= 100
            status = (
                'Low battery' if cap <= LOW_THRESHOLD
                else ('Full' if full else ('Connected' if is_conn else 'Paired'))
            )
            devices.append({
                'id': path or f'bt:{raw_name}',
                'name': raw_name[:36],
                'category': cat,
                'capacity': cap,
                'charging': False,
                'full': full,
                'low': cap <= LOW_THRESHOLD,
                'critical': cap <= CRITICAL_THRESHOLD,
                'cached': not is_conn,
                'live': is_conn,
                'source': 'bluetooth',
                'status': status,
            })

    return _assemble_snapshot(
        devices,
        awaiting_stylus=awaiting_stylus,
        digitizer_present=digitizer_present,
        digitizer_name=digitizer_name,
    )


def _normalize_fixture(
    fixture: dict[str, Any],
    *,
    digitizer_present: bool,
    digitizer_name: str,
) -> dict[str, Any]:
    devs: list[dict[str, Any]] = []
    for idx, raw in enumerate(fixture.get('devices') or ()):
        if not isinstance(raw, dict):
            continue
        cap = max(0, min(100, int(raw.get('capacity', 0))))
        chg = bool(raw.get('charging', False))
        full = bool(raw.get('full', cap >= 100 and not chg))
        cached = bool(raw.get('cached', False))
        cat = str(raw.get('category') or 'stylus')
        devs.append({
            'id': str(raw.get('id') or f'test-{idx}'),
            'name': str(raw.get('name') or clean_hardware_label('', cat)),
            'category': cat,
            'capacity': cap,
            'charging': chg,
            'full': full,
            'low': (not chg) and cap <= LOW_THRESHOLD,
            'critical': (not chg) and cap <= CRITICAL_THRESHOLD,
            'cached': cached,
            'live': not cached,
            'source': str(raw.get('source') or 'sysfs'),
            'status': str(raw.get('status') or _format_status(cap, chg, full, cached)),
        })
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
    # Sort: low batteries first, then stylus, then keyboard/mouse/touchpad, then others.
    cat_rank = {'stylus': 0, 'keyboard': 1, 'mouse': 2, 'touchpad': 3, 'headphones': 4, 'speaker': 5}
    ordered = sorted(
        devices,
        key=lambda d: (0 if d['low'] else 1, cat_rank.get(d['category'], 9), d['capacity'], d['name'].lower()),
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
        cap = int(primary['capacity'])
        chg = bool(primary['charging'])
        low = bool(primary['low'])
        cached = bool(primary['cached'])
        if chg:
            short = f'Charging · {cap}%'
            status = f'{cap}% · Charging'
        elif low:
            short = f'Low · {cap}%'
            status = f'{cap}% · Low battery' + (' (last read on screen)' if cached else '')
        elif primary['full']:
            short = f'{cap}%'
            status = f'{cap}% · Charged' + (' (last read on screen)' if cached else '')
        else:
            short = f'{cap}%'
            status = f'{cap}% · Last read on screen' if cached else f'{cap}% · Ready'
        stylus_info = {
            'present': True,
            'name': primary['name'],
            'hasBattery': True,
            'batterySupported': True,
            'awaitingProximity': False,
            'capacity': cap,
            'charging': chg,
            'full': bool(primary['full']),
            'low': low,
            'critical': bool(primary['critical']),
            'cached': cached,
            'status': status,
            'shortStatus': short,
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
