# SPDX-License-Identifier: GPL-2.0-or-later
"""Non-blocking BlueZ D-Bus client and org.bluez.Agent1 pairing handler."""
from __future__ import annotations

import os
import re
from typing import Callable

from gi.repository import Gio, GLib

from live_values import LiveValues

ADAPTER_IFACE = 'org.bluez.Adapter1'
DEVICE_IFACE = 'org.bluez.Device1'
BATTERY_IFACE = 'org.bluez.Battery1'
OBJECT_MANAGER_IFACE = 'org.freedesktop.DBus.ObjectManager'
PROPERTIES_IFACE = 'org.freedesktop.DBus.Properties'
AGENT_MANAGER_IFACE = 'org.bluez.AgentManager1'
AGENT_IFACE = 'org.bluez.Agent1'
AGENT_PATH = '/org/lumenstep/BluetoothAgent'
PAIRING_TIMEOUT_SECONDS = 60

_AGENT_XML = '''
<node>
  <interface name="org.bluez.Agent1">
    <method name="Release"/>
    <method name="RequestPinCode">
      <arg name="device" type="o" direction="in"/>
      <arg name="pincode" type="s" direction="out"/>
    </method>
    <method name="DisplayPinCode">
      <arg name="device" type="o" direction="in"/>
      <arg name="pincode" type="s" direction="in"/>
    </method>
    <method name="RequestPasskey">
      <arg name="device" type="o" direction="in"/>
      <arg name="passkey" type="u" direction="out"/>
    </method>
    <method name="DisplayPasskey">
      <arg name="device" type="o" direction="in"/>
      <arg name="passkey" type="u" direction="in"/>
      <arg name="entered" type="q" direction="in"/>
    </method>
    <method name="RequestConfirmation">
      <arg name="device" type="o" direction="in"/>
      <arg name="passkey" type="u" direction="in"/>
    </method>
    <method name="RequestAuthorization">
      <arg name="device" type="o" direction="in"/>
    </method>
    <method name="AuthorizeService">
      <arg name="device" type="o" direction="in"/>
      <arg name="uuid" type="s" direction="in"/>
    </method>
    <method name="Cancel"/>
  </interface>
</node>
'''
_AGENT_INFO = Gio.DBusNodeInfo.new_for_xml(_AGENT_XML).interfaces[0]

_MAC_RE = re.compile(r'^(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$')
_CATEGORY_ICONS = {
    'headphones': 'audio-headphones-symbolic',
    'speaker': 'audio-speakers-symbolic',
    'keyboard': 'input-keyboard-symbolic',
    'mouse': 'input-mouse-symbolic',
    'touchpad': 'input-touchpad-symbolic',
    'controller': 'input-gaming-symbolic',
    'stylus': 'input-tablet-symbolic',
    'phone': 'phone-symbolic',
    'computer': 'computer-symbolic',
    'bluetooth': 'bluetooth-symbolic',
}
_CATEGORY_LABELS = {
    'headphones': 'Headphones',
    'speaker': 'Speaker',
    'keyboard': 'Keyboard',
    'mouse': 'Mouse',
    'touchpad': 'Touchpad',
    'controller': 'Controller',
    'stylus': 'Stylus',
    'phone': 'Phone',
    'computer': 'Computer',
    'bluetooth': 'Device',
}


def bluez_service_name() -> str:
    return os.getenv('LUMEN_BLUEZ_SERVICE') or 'org.bluez'


def bluez_bus_type() -> Gio.BusType:
    if os.getenv('LUMEN_BLUEZ_BUS', '').strip().lower() == 'session':
        return Gio.BusType.SESSION
    return Gio.BusType.SYSTEM


def is_mac_alias(text: str) -> bool:
    return bool(text and _MAC_RE.fullmatch(text.strip()))


def classify_device(icon: str = '', name: str = '', device_class: int = 0) -> str:
    """Classify a BlueZ Device1 into a compact LumenStep vector glyph category."""
    ic = (icon or '').strip().lower()
    # BlueZ has one icon for a mouse and a trackpad, so the name tells them apart.
    lowered = (name or '').lower()
    if (ic == 'input-touchpad' or ic in ('', 'input-mouse', 'input-tablet')
            and ('trackpad' in lowered or 'touchpad' in lowered) and 'keyboard' not in lowered):
        return 'touchpad'
    if ic in ('audio-headset', 'audio-headphones', 'audio-earbuds'):
        return 'headphones'
    if ic in ('audio-card', 'audio-speakers', 'audio-speaker', 'multimedia-player'):
        return 'speaker'
    if ic == 'input-keyboard':
        return 'keyboard'
    if ic == 'input-tablet':
        return 'stylus'
    if ic == 'input-mouse':
        return 'mouse'
    if ic == 'input-gaming':
        return 'controller'
    if ic == 'phone':
        return 'phone'
    if ic == 'computer':
        return 'computer'

    # Bluetooth Class of Device (CoD) major/minor fallback.
    try:
        cod = int(device_class or 0)
    except (TypeError, ValueError):
        cod = 0
    if cod:
        major = (cod >> 8) & 0x1F
        minor = (cod >> 2) & 0x3F
        if major == 1:
            return 'computer'
        if major == 2:
            return 'phone'
        if major == 4:
            if minor in (1, 2, 6, 7):
                return 'headphones'
            if minor in (4, 5, 8, 9, 10):
                return 'speaker'
        if major == 5:
            if (minor & 0x10) and not (minor & 0x20):
                return 'keyboard'
            if (minor & 0x20) and not (minor & 0x10):
                return 'mouse'
            if minor & 0x10:
                return 'keyboard'
            if minor & 0x20:
                return 'mouse'

    nm = (name or '').strip().lower()
    if any(tok in nm for tok in ('headphone', 'earbud', 'airpod', 'buds', 'headset', 'wh-1000', 'qc45', 'qc35', 'xm4', 'xm5')):
        return 'headphones'
    if any(tok in nm for tok in ('speaker', 'soundbar', 'homepod', 'boombox', 'bose mini')):
        return 'speaker'
    if any(tok in nm for tok in ('keyboard', 'keychron', 'hhkb', 'magic keyboard')):
        return 'keyboard'
    if any(tok in nm for tok in ('stylus', 'pencil', 'wacom', 'precision pen', 'active pen', 'thinkpad pen', 'lenovo pen', 'slim pen', 'usi pen')) or re.search(r'\bpen\b', nm):
        return 'stylus'
    if any(tok in nm for tok in ('mouse', 'mx master', 'mx ergo', 'mx anywhere', 'magic mouse')):
        return 'mouse'
    if any(tok in nm for tok in ('phone', 'iphone', 'pixel', 'galaxy s', 'android')):
        return 'phone'
    if any(tok in nm for tok in ('laptop', 'thinkpad', 'macbook', 'desktop', 'computer', 'notebook')):
        return 'computer'
    return 'bluetooth'


def category_symbolic_icon(category: str) -> str:
    return _CATEGORY_ICONS.get(category, 'bluetooth-symbolic')


def category_label(category: str) -> str:
    return _CATEGORY_LABELS.get(category, 'Device')


def with_batteries(state: dict, snapshot: dict | None) -> dict:
    """A popover's state, its connected devices showing what Power shows of their batteries.

    `snapshot` is peripheral_power's. A device is found by its address, or by a name only one has.
    """
    devices = (snapshot or {}).get('devices') or ()
    connected = []
    for item in state.get('connected') or ():
        address = str(item.get('address') or '').lower()
        match = next((d for d in devices if address and d.get('id') == f'dev:{address}'), None)
        if match is None:
            named = str(item.get('name') or '')[:36].casefold()
            same = [d for d in devices if str(d.get('name') or '').casefold() == named]
            match = same[0] if len(same) == 1 else None
        if match is not None and match.get('figure'):
            item = dict(item, batteryFigure=match['figure'], batteryTone=match['tone'],
                        batteryCharging=match.get('charging') is True)
        connected.append(item)
    return dict(state, connected=connected)


def format_passkey(code) -> str:
    """Format a 6-digit Bluetooth passkey as '482 916'."""
    if isinstance(code, bool):
        raise ValueError('Invalid passkey')
    if isinstance(code, int):
        if not 0 <= code <= 999999:
            raise ValueError('Invalid passkey')
        digits = f'{code:06d}'
    elif isinstance(code, str):
        raw = ''.join(ch for ch in code if ch.isdigit())
        if not raw or len(raw) > 6:
            raise ValueError('Invalid passkey')
        digits = raw.zfill(6)
    else:
        raise ValueError('Invalid passkey')
    return f'{digits[:3]} {digits[3:]}'


def sanitize_pin(pin: str) -> str:
    """Validate a PIN code without echoing its value in error messages."""
    if not isinstance(pin, str):
        raise ValueError('Enter a valid PIN code.')
    cleaned = pin.strip()
    if not cleaned or len(cleaned) > 16:
        raise ValueError('PIN code must be 1 to 16 characters.')
    if any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in cleaned):
        raise ValueError('PIN code contains unsupported characters.')
    return cleaned


def _unwrap_val(val):
    if isinstance(val, GLib.Variant):
        return val.unpack()
    return val


def _unwrap_props(props) -> dict:
    if not isinstance(props, dict):
        return {}
    return {k: _unwrap_val(v) for k, v in props.items()}


def _valid_battery(value) -> int | None:
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, (int, float)):
        pct = int(round(value))
        if 0 <= pct <= 100:
            return pct
    return None


def _empty_state(error: str = '') -> dict:
    return {
        'present': False,
        'path': '',
        'name': 'Bluetooth',
        'address': '',
        'powered': False,
        'discoverable': False,
        'discovering': False,
        'pairable': False,
        'connected': [],
        'paired': [],
        'myDevices': [],
        'nearby': [],
        'pairingRequest': None,
        'error': error,
        'busy': False,
    }


def parse_managed_objects(
    objects: dict | None,
    *,
    pending_ops: dict[str, str] | None = None,
    pairing_request: dict | None = None,
    error: str = '',
) -> dict:
    """Parse org.freedesktop.DBus.ObjectManager.GetManagedObjects output."""
    if not isinstance(objects, dict):
        return _empty_state(error=error)

    pending = pending_ops or {}
    adapters = []
    for path in sorted(objects):
        ifaces = objects.get(path) or {}
        if ADAPTER_IFACE in ifaces:
            adapters.append((path, _unwrap_props(ifaces.get(ADAPTER_IFACE))))

    if not adapters:
        return _empty_state(error=error)

    # Prefer a powered adapter when multiple adapters exist.
    adapter_path, adapter_props = next(
        ((p, pr) for p, pr in adapters if bool(pr.get('Powered', False))),
        adapters[0],
    )
    adapter_prefix = adapter_path.rstrip('/') + '/'
    adapter_name = str(adapter_props.get('Alias') or adapter_props.get('Name') or 'Bluetooth').strip() or 'Bluetooth'
    powered = bool(adapter_props.get('Powered', False))

    connected = []
    paired = []
    nearby = []
    busy = bool(pending)

    for path in sorted(objects):
        ifaces = objects.get(path) or {}
        if DEVICE_IFACE not in ifaces:
            continue
        dev_props = _unwrap_props(ifaces.get(DEVICE_IFACE))
        owner_adapter = str(dev_props.get('Adapter') or '')
        if owner_adapter:
            if owner_adapter != adapter_path:
                continue
        elif not path.startswith(adapter_prefix):
            continue

        is_paired = bool(dev_props.get('Paired', False))
        is_connected = bool(dev_props.get('Connected', False))
        is_blocked = bool(dev_props.get('Blocked', False))
        is_trusted = bool(dev_props.get('Trusted', False))
        raw_name = str(dev_props.get('Name') or '').strip()
        raw_alias = str(dev_props.get('Alias') or '').strip()
        address = str(dev_props.get('Address') or '').strip()

        # Filter out unnamed anonymous LE beacons from nearby discovery results.
        if not is_paired and not is_connected:
            if is_blocked:
                continue
            if not raw_name and (not raw_alias or is_mac_alias(raw_alias)):
                continue

        display_name = raw_alias or raw_name or address or 'Bluetooth Device'
        raw_icon = str(dev_props.get('Icon') or '').strip()
        raw_class = dev_props.get('Class')
        try:
            dev_class = int(raw_class) if raw_class is not None and not isinstance(raw_class, bool) else 0
        except (TypeError, ValueError):
            dev_class = 0
        category = classify_device(raw_icon, raw_name or display_name, dev_class)

        battery = None
        if BATTERY_IFACE in ifaces:
            bat_props = _unwrap_props(ifaces.get(BATTERY_IFACE))
            battery = _valid_battery(bat_props.get('Percentage'))

        rssi = dev_props.get('RSSI')
        if isinstance(rssi, bool) or not isinstance(rssi, int):
            rssi = None

        op = pending.get(path, '')
        entry = {
            'path': path,
            'name': display_name,
            'address': address,
            'icon': raw_icon,
            'category': category,
            'symbolicIcon': category_symbolic_icon(category),
            'categoryLabel': category_label(category),
            'paired': is_paired,
            'connected': is_connected,
            'trusted': is_trusted,
            'blocked': is_blocked,
            'battery': battery,
            'rssi': rssi,
            'connecting': bool(op),
            'operation': op,
        }
        if is_connected:
            connected.append(entry)
        elif is_paired:
            paired.append(entry)
        else:
            nearby.append(entry)

    connected.sort(key=lambda d: d['name'].casefold())
    paired.sort(key=lambda d: d['name'].casefold())
    nearby.sort(key=lambda d: (-(d['rssi'] if d['rssi'] is not None else -999), d['name'].casefold()))

    safe_pairing = None
    if isinstance(pairing_request, dict):
        safe_pairing = {
            'id': int(pairing_request['id']),
            'devicePath': str(pairing_request.get('devicePath') or ''),
            'deviceName': str(pairing_request.get('deviceName') or 'Bluetooth Device'),
            'address': str(pairing_request.get('address') or ''),
            'kind': str(pairing_request.get('kind') or 'confirm'),
            'displayCode': str(pairing_request.get('displayCode') or ''),
        }

    return {
        'present': True,
        'path': adapter_path,
        'name': adapter_name,
        'address': str(adapter_props.get('Address') or ''),
        'powered': powered,
        'discoverable': bool(adapter_props.get('Discoverable', False)) if powered else False,
        'discovering': bool(adapter_props.get('Discovering', False)) if powered else False,
        'pairable': bool(adapter_props.get('Pairable', False)) if powered else False,
        'connected': connected,
        'paired': paired,
        'myDevices': connected + paired,
        'nearby': nearby if powered else [],
        'pairingRequest': safe_pairing,
        'error': error,
        'busy': busy,
    }


def panel_icon_name(state: dict | None) -> str:
    if not state or not state.get('present'):
        return ''
    if not state.get('powered'):
        return 'bluetooth-disabled'
    if any(d.get('connecting') for d in state.get('myDevices') or ()):
        return 'bluetooth-acquiring'
    return 'bluetooth-active'


def _device_summary(device: dict) -> str:
    name = device.get('name') or 'Device'
    battery = device.get('battery')
    if battery is not None:
        return f'{name} ({battery}%)'
    return name


def format_tooltip(state: dict | None) -> str:
    if not state or not state.get('present'):
        return 'Bluetooth unavailable'
    if not state.get('powered'):
        return 'Bluetooth · Off'
    connected = state.get('connected') or []
    if not connected:
        return 'Bluetooth · On · No devices connected'
    if len(connected) == 1:
        return f'Bluetooth · {_device_summary(connected[0])}'
    return f'Bluetooth · {len(connected)} devices connected · {_device_summary(connected[0])}'


def format_accessible_label(state: dict | None) -> str:
    if not state or not state.get('present'):
        return 'Bluetooth unavailable'
    if not state.get('powered'):
        return 'Bluetooth, Off'
    connected = state.get('connected') or []
    if not connected:
        return 'Bluetooth, On, no devices connected'
    if len(connected) == 1:
        return f'Bluetooth, {_device_summary(connected[0])} connected'
    return f'Bluetooth, {len(connected)} devices connected, {_device_summary(connected[0])}'


class BluetoothAgent:
    """org.bluez.Agent1 implementation forwarding passkey/PIN confirmations safely."""

    def __init__(
        self,
        bus: Gio.DBusConnection,
        *,
        device_lookup: Callable[[str], dict],
        on_request: Callable[[dict | None], None],
    ):
        self.bus = bus
        self._device_lookup = device_lookup
        self._on_request = on_request
        self._reg_id = 0
        self._seq = 0
        self._pending: dict[int, tuple[Gio.DBusMethodInvocation, str, int, dict]] = {}
        self._notice: dict | None = None        # a code to type on the device, with nothing to answer

    def register(self) -> bool:
        if self._reg_id:
            return True
        try:
            self._reg_id = self.bus.register_object(
                AGENT_PATH,
                _AGENT_INFO,
                self._handle_call,
                None,
                None,
            )
            return bool(self._reg_id)
        except GLib.Error:
            self._reg_id = 0
            return False

    def unregister(self) -> None:
        self.cancel_all()
        if self._reg_id:
            try:
                self.bus.unregister_object(self._reg_id)
            except GLib.Error:
                pass
            self._reg_id = 0

    def current_request(self) -> dict | None:
        if not self._pending:
            return dict(self._notice) if self._notice else None
        latest_id = max(self._pending)
        return dict(self._pending[latest_id][3])

    def _emit_current(self) -> None:
        if self._on_request is not None:
            self._on_request(self.current_request())

    def _make_request(self, device_path: str, kind: str, display_code: str = '') -> tuple[int, dict]:
        self._seq += 1
        req_id = self._seq
        info = self._device_lookup(device_path) or {}
        req = {
            'id': req_id,
            'devicePath': device_path,
            'deviceName': str(info.get('name') or 'Bluetooth Device'),
            'address': str(info.get('address') or ''),
            'kind': kind,
            'displayCode': display_code,
        }
        return req_id, req

    def _on_timeout(self, req_id: int) -> bool:
        entry = self._pending.pop(req_id, None)
        if entry is not None:
            invocation, _kind, _tid, _req = entry
            invocation.return_dbus_error('org.bluez.Error.Rejected', 'Pairing request timed out')
            self._emit_current()
        return False

    def _enqueue(self, invocation: Gio.DBusMethodInvocation, device_path: str, kind: str, display_code: str = '') -> None:
        # Cancel any stale pending request so one sheet owns the decision at a time.
        self.cancel_all(emit=False)
        req_id, req = self._make_request(device_path, kind, display_code=display_code)
        tid = GLib.timeout_add_seconds(PAIRING_TIMEOUT_SECONDS, self._on_timeout, req_id)
        self._pending[req_id] = (invocation, kind, tid, req)
        self._emit_current()

    def _handle_call(self, _conn, _sender, _path, _iface, method, params, invocation):
        if method == 'Release':
            self.cancel_all()
            invocation.return_value(None)
            return
        if method == 'Cancel':
            self.cancel_all()
            invocation.return_value(None)
            return
        if method == 'RequestConfirmation':
            device_path, passkey = params.unpack()
            try:
                formatted = format_passkey(int(passkey))
            except ValueError:
                invocation.return_dbus_error('org.bluez.Error.Rejected', 'Invalid passkey')
                return
            self._enqueue(invocation, device_path, 'confirm', display_code=formatted)
            return
        if method == 'RequestPinCode':
            device_path, = params.unpack()
            self._enqueue(invocation, device_path, 'pin', display_code='')
            return
        if method == 'RequestPasskey':
            device_path, = params.unpack()
            self._enqueue(invocation, device_path, 'passkey', display_code='')
            return
        if method == 'RequestAuthorization':
            device_path, = params.unpack()
            self._enqueue(invocation, device_path, 'confirm', display_code='')
            return
        if method == 'AuthorizeService':
            device_path, _uuid = params.unpack()
            self._enqueue(invocation, device_path, 'confirm', display_code='')
            return
        if method == 'DisplayPinCode':
            device_path, pin = params.unpack()
            # Display-only notification; acknowledge immediately so BlueZ proceeds.
            self._on_display_notice(device_path, 'display', str(pin))
            invocation.return_value(None)
            return
        if method == 'DisplayPasskey':
            device_path, passkey, _entered = params.unpack()
            try:
                formatted = format_passkey(int(passkey))
            except ValueError:
                formatted = ''
            self._on_display_notice(device_path, 'display', formatted)
            invocation.return_value(None)
            return
        invocation.return_dbus_error('org.bluez.Error.Rejected', 'Unsupported method')

    def _on_display_notice(self, device_path: str, kind: str, display_code: str) -> None:
        if self._pending:
            return
        shown = self._notice
        if shown and (shown['devicePath'], shown['displayCode']) == (device_path, display_code):
            return                      # BlueZ says it again for each digit typed on the device
        _req_id, self._notice = self._make_request(device_path, kind, display_code=display_code)
        self._emit_current()

    def end_notice(self) -> None:
        """The code that was shown has served, or the person has read it."""
        if self._notice is not None:
            self._notice = None
            self._emit_current()

    def reply(self, req_id: int, accepted: bool, secret: str = '') -> bool:
        """Complete a pending Agent1 request. Never logs PINs or passkeys."""
        entry = self._pending.pop(int(req_id), None)
        if entry is None:
            return False
        invocation, kind, tid, _req = entry
        if tid:
            GLib.source_remove(tid)
        if not accepted:
            invocation.return_dbus_error('org.bluez.Error.Rejected', 'Pairing canceled by user')
            self._emit_current()
            return True
        try:
            if kind == 'pin':
                cleaned = sanitize_pin(secret)
                invocation.return_value(GLib.Variant('(s)', (cleaned,)))
            elif kind == 'passkey':
                raw = ''.join(ch for ch in (secret or '') if ch.isdigit())
                if not raw:
                    raise ValueError('Enter a numeric passkey.')
                code = int(raw)
                if not 0 <= code <= 999999:
                    raise ValueError('Passkey must be 000000 to 999999.')
                invocation.return_value(GLib.Variant('(u)', (code,)))
            else:
                invocation.return_value(None)
        except ValueError:
            invocation.return_dbus_error('org.bluez.Error.Rejected', 'Invalid pairing code')
            self._emit_current()
            return False
        self._emit_current()
        return True

    def cancel_all(self, *, emit: bool = True) -> None:
        if not self._pending and self._notice is None:
            return
        self._notice = None
        items = list(self._pending.values())
        self._pending.clear()
        for invocation, _kind, tid, _req in items:
            if tid:
                GLib.source_remove(tid)
            try:
                invocation.return_dbus_error('org.bluez.Error.Canceled', 'Pairing canceled')
            except GLib.Error:
                pass
        if emit:
            self._emit_current()


class BluetoothService:
    """Async BlueZ ObjectManager client with Agent1 pairing support."""

    def __init__(
        self,
        *,
        enabled: bool = True,
        bus: Gio.DBusConnection | None = None,
        service_name: str | None = None,
        on_change: Callable[[dict], None] | None = None,
        on_pairing: Callable[[dict | None], None] | None = None,
        live: LiveValues | None = None,
    ):
        self.live = live or LiveValues()
        self.service_name = service_name or bluez_service_name()
        self.enabled = bool(enabled or bus is not None or os.getenv('LUMEN_BLUEZ_BUS', '').lower() == 'session')
        self._on_change = on_change
        self._on_pairing = on_pairing
        self.bus = None
        self.agent = None
        self._objects: dict = {}
        self._pending_ops: dict[str, str] = {}
        self._pairing_request: dict | None = None
        self._declined = ''                     # the device whose question the person answered with Cancel
        self._error = ''
        self._watch_id = 0
        self._subs: list[int] = []
        self._discovery_owned = False
        self._discoverable_owned = False
        self._stopped = False
        self._refresh_queued = False
        self.state = _empty_state()

        if not self.enabled:
            return

        if bus is not None:
            self.bus = bus
        else:
            try:
                self.bus = Gio.bus_get_sync(bluez_bus_type(), None)
            except GLib.Error:
                self.bus = None
                return

        self._subscribe()
        self._register_agent()
        self._watch_id = Gio.bus_watch_name_on_connection(
            self.bus,
            self.service_name,
            Gio.BusNameWatcherFlags.NONE,
            self._on_name_appeared,
            self._on_name_vanished,
        )
        self.refresh()

    def _subscribe(self) -> None:
        if self.bus is None:
            return
        for iface, sig, cb in (
            (OBJECT_MANAGER_IFACE, 'InterfacesAdded', self._on_interfaces_added),
            (OBJECT_MANAGER_IFACE, 'InterfacesRemoved', self._on_interfaces_removed),
            (PROPERTIES_IFACE, 'PropertiesChanged', self._on_properties_changed),
        ):
            sub_id = self.bus.signal_subscribe(
                self.service_name,
                iface,
                sig,
                None,
                None,
                Gio.DBusSignalFlags.NONE,
                cb,
            )
            self._subs.append(sub_id)

    def _device_lookup(self, path: str) -> dict:
        ifaces = self._objects.get(path) or {}
        props = _unwrap_props(ifaces.get(DEVICE_IFACE))
        name = str(props.get('Alias') or props.get('Name') or props.get('Address') or 'Bluetooth Device')
        return {'name': name, 'address': str(props.get('Address') or '')}

    def _is_paired(self, path: str) -> bool:
        return bool(_unwrap_props((self._objects.get(path) or {}).get(DEVICE_IFACE)).get('Paired'))

    def _handle_pairing_request(self, req: dict | None) -> None:
        self._pairing_request = req
        self._rebuild()
        if self._on_pairing is not None:
            self._on_pairing(req)

    def _register_agent(self) -> None:
        if self.bus is None:
            return
        if self.agent is None:
            self.agent = BluetoothAgent(
                self.bus,
                device_lookup=self._device_lookup,
                on_request=self._handle_pairing_request,
            )
        if not self.agent.register():
            return

        def on_registered(conn, res):
            try:
                conn.call_finish(res)
            except GLib.Error:
                return
            conn.call(
                self.service_name,
                '/org/bluez',
                AGENT_MANAGER_IFACE,
                'RequestDefaultAgent',
                GLib.Variant('(o)', (AGENT_PATH,)),
                None,
                Gio.DBusCallFlags.NO_AUTO_START,
                3000,
                None,
                lambda c, r: self._finish_ignore(c, r),
            )

        self.bus.call(
            self.service_name,
            '/org/bluez',
            AGENT_MANAGER_IFACE,
            'RegisterAgent',
            GLib.Variant('(os)', (AGENT_PATH, 'KeyboardDisplay')),
            None,
            Gio.DBusCallFlags.NO_AUTO_START,
            3000,
            None,
            on_registered,
        )

    @staticmethod
    def _finish_ignore(conn, res) -> None:
        try:
            conn.call_finish(res)
        except GLib.Error:
            pass

    def _on_name_appeared(self, _conn, _name, _owner) -> None:
        if self._stopped:
            return
        self._register_agent()
        self.refresh()

    def _on_name_vanished(self, _conn, _name) -> None:
        if self._stopped:
            return
        self._objects = {}
        self._pending_ops.clear()
        self._discovery_owned = False
        self._discoverable_owned = False
        if self.agent is not None:
            self.agent.cancel_all(emit=False)
        self._pairing_request = None
        self._error = ''
        self._rebuild()

    def _on_interfaces_added(self, _conn, _sender, _path, _iface, _signal, params) -> None:
        if self._stopped or params is None:
            return
        obj_path, added = params.unpack()
        if isinstance(obj_path, str) and isinstance(added, dict):
            entry = self._objects.setdefault(obj_path, {})
            for if_name, props in added.items():
                entry[if_name] = _unwrap_props(props)
            self._rebuild()

    def _on_interfaces_removed(self, _conn, _sender, _path, _iface, _signal, params) -> None:
        if self._stopped or params is None:
            return
        obj_path, removed = params.unpack()
        if isinstance(obj_path, str) and obj_path in self._objects:
            entry = self._objects[obj_path]
            for if_name in removed or ():
                entry.pop(if_name, None)
            if not entry:
                self._objects.pop(obj_path, None)
                self._pending_ops.pop(obj_path, None)
            self._rebuild()

    def _on_properties_changed(self, _conn, _sender, obj_path, _iface, _signal, params) -> None:
        if self._stopped or params is None:
            return
        if_name, changed, invalidated = params.unpack()
        if if_name not in (ADAPTER_IFACE, DEVICE_IFACE, BATTERY_IFACE):
            return
        entry = self._objects.setdefault(obj_path, {})
        props = entry.setdefault(if_name, {})
        for key, value in (changed or {}).items():
            props[key] = _unwrap_val(value)
        for key in invalidated or ():
            props.pop(key, None)
        self._rebuild()

    def _rebuild(self) -> None:
        shown = self._pairing_request
        if shown and shown.get('kind') == 'display' and self._is_paired(shown['devicePath']):
            self.agent.end_notice()             # comes back here without the code
            return
        self.state = parse_managed_objects(
            self._objects,
            pending_ops=self._pending_ops,
            pairing_request=self._pairing_request,
            error=self._error,
        )
        if self._on_change is not None:
            self._on_change(self.state)

    def snapshot(self) -> dict:
        return dict(
            self.state,
            powered=self.live.shown('bluetooth', bool(self.state.get('powered'))),
            connected=[dict(d) for d in self.state.get('connected') or ()],
            paired=[dict(d) for d in self.state.get('paired') or ()],
            myDevices=[dict(d) for d in self.state.get('myDevices') or ()],
            nearby=[dict(d) for d in self.state.get('nearby') or ()],
            pairingRequest=dict(self.state['pairingRequest']) if self.state.get('pairingRequest') else None,
        )

    def refresh(self, on_done: Callable[[bool], None] | None = None) -> None:
        if self.bus is None or self._stopped:
            if on_done:
                on_done(False)
            return

        def finish(conn, res):
            if self._stopped:
                return
            try:
                reply = conn.call_finish(res)
                objects, = reply.unpack()
                if isinstance(objects, dict):
                    self._objects = {
                        p: {i: _unwrap_props(pr) for i, pr in (ifaces or {}).items()}
                        for p, ifaces in objects.items()
                    }
                self._error = ''
                self._rebuild()
                if on_done:
                    on_done(True)
            except GLib.Error:
                self._objects = {}
                self._rebuild()
                if on_done:
                    on_done(False)

        self.bus.call(
            self.service_name,
            '/',
            OBJECT_MANAGER_IFACE,
            'GetManagedObjects',
            None,
            GLib.VariantType.new('(a{oa{sa{sv}}})'),
            Gio.DBusCallFlags.NO_AUTO_START,
            3000,
            None,
            finish,
        )

    def _adapter_path(self) -> str:
        return str(self.state.get('path') or '')

    def _call_async(self, path: str, iface: str, method: str, args=None, *, timeout_ms: int = 20000, on_done=None):
        if self.bus is None or self._stopped or not path:
            if on_done:
                on_done(False, 'Bluetooth service is unavailable.')
            return

        def finish(conn, res):
            if self._stopped:
                return
            try:
                conn.call_finish(res)
                if on_done:
                    on_done(True, '')
            except GLib.Error as err:
                msg = getattr(err, 'message', '') or 'Bluetooth operation failed.'
                if on_done:
                    on_done(False, msg)

        self.bus.call(
            self.service_name,
            path,
            iface,
            method,
            args,
            None,
            Gio.DBusCallFlags.NO_AUTO_START,
            timeout_ms,
            None,
            finish,
        )

    def _set_property(self, path: str, iface: str, prop: str, variant: GLib.Variant, on_done=None):
        self._call_async(
            path,
            PROPERTIES_IFACE,
            'Set',
            GLib.Variant('(ssv)', (iface, prop, variant)),
            timeout_ms=5000,
            on_done=on_done,
        )

    def set_powered(self, enabled: bool, on_done=None) -> None:
        adapter = self._adapter_path()
        if not adapter:
            if on_done:
                on_done(False, 'No Bluetooth adapter found.')
            return
        self._error = ''
        want = bool(enabled)
        if not want and self.state.get('discovering'):
            self.stop_discovery()
        if not want and self._discoverable_owned:
            self.set_discoverable(False)

        self.live.expect('bluetooth', want)
        if self._on_change is not None:
            self._on_change(self.state)

        def done(ok, msg):
            if not ok:
                self.live.failed('bluetooth', want)
                self._error = 'Bluetooth could not be turned %s. Try again.' % ('on' if want else 'off')
                self._rebuild()
            else:
                self.refresh()
            if on_done:
                on_done(ok, msg)

        self._set_property(adapter, ADAPTER_IFACE, 'Powered', GLib.Variant('b', want), on_done=done)

    def set_discoverable(self, enabled: bool, on_done=None) -> None:
        adapter = self._adapter_path()
        if not adapter:
            if on_done:
                on_done(False, 'No Bluetooth adapter found.')
            return
        want = bool(enabled)
        if want and not self.state.get('powered'):
            if on_done:
                on_done(False, 'Turn on Bluetooth first.')
            return
        self._discoverable_owned = want
        self._set_property(adapter, ADAPTER_IFACE, 'Discoverable', GLib.Variant('b', want), on_done=on_done)

    def start_discovery(self, on_done=None) -> None:
        adapter = self._adapter_path()
        if not adapter or not self.state.get('powered'):
            if on_done:
                on_done(False, 'Turn on Bluetooth to scan for devices.')
            return
        self._error = ''
        self._discovery_owned = True

        def done(ok, msg):
            if not ok:
                self._discovery_owned = False
                self._error = 'Could not search for Bluetooth devices. Turn Bluetooth off and on, then try again.'
                self._rebuild()
            else:
                self.refresh()
            if on_done:
                on_done(ok, msg)

        self._call_async(adapter, ADAPTER_IFACE, 'StartDiscovery', timeout_ms=8000, on_done=done)

    def stop_discovery(self, on_done=None) -> None:
        adapter = self._adapter_path()
        if not adapter:
            self._discovery_owned = False
            if on_done:
                on_done(False, '')
            return
        self._discovery_owned = False

        def done(ok, msg):
            self.refresh()
            if on_done:
                on_done(ok, msg)

        self._call_async(adapter, ADAPTER_IFACE, 'StopDiscovery', timeout_ms=5000, on_done=done)

    def connect_device(self, device_path: str, on_done=None) -> None:
        if not device_path or device_path not in self._objects:
            if on_done:
                on_done(False, 'Device is no longer available.')
            return
        if not self.state.get('powered'):
            if on_done:
                on_done(False, 'Turn on Bluetooth first.')
            return
        self._error = ''
        self._pending_ops[device_path] = 'connect'
        self._rebuild()

        def done(ok, msg):
            self._pending_ops.pop(device_path, None)
            if not ok:
                self._error = 'Could not connect to device. Make sure it is powered on and in range.'
            self._rebuild()
            if on_done:
                on_done(ok, msg)

        self._call_async(device_path, DEVICE_IFACE, 'Connect', timeout_ms=30000, on_done=done)

    def disconnect_device(self, device_path: str, on_done=None) -> None:
        if not device_path or device_path not in self._objects:
            if on_done:
                on_done(False, 'Device is no longer available.')
            return
        self._error = ''
        self._pending_ops[device_path] = 'disconnect'
        self._rebuild()

        def done(ok, msg):
            self._pending_ops.pop(device_path, None)
            if not ok:
                self._error = 'Could not disconnect device.'
            self._rebuild()
            if on_done:
                on_done(ok, msg)

        self._call_async(device_path, DEVICE_IFACE, 'Disconnect', timeout_ms=10000, on_done=done)

    def pair_device(self, device_path: str, on_done=None) -> None:
        if not device_path or device_path not in self._objects:
            if on_done:
                on_done(False, 'Device is no longer available.')
            return
        if not self.state.get('powered'):
            if on_done:
                on_done(False, 'Turn on Bluetooth first.')
            return
        self._error = self._declined = ''
        self._pending_ops[device_path] = 'pair'
        self._rebuild()

        def after_connect(ok, msg):
            self._pending_ops.pop(device_path, None)
            if not ok:
                self._error = 'Paired, but could not connect automatically.'
            self._rebuild()
            if on_done:
                on_done(ok, msg)

        def after_pair(ok, msg):
            self.agent.end_notice()
            if not ok:
                self._pending_ops.pop(device_path, None)
                # Whoever chose Cancel knows. A device that gave up closed its question without a word.
                declined, self._declined = self._declined, ''
                name = self._device_lookup(device_path)['name']
                self._error = '' if declined == device_path else (
                    f'“{name}” didn’t finish pairing. Put it in pairing mode again, then choose Pair.')
                self._rebuild()
                if on_done:
                    on_done(False, msg)
                return
            self._set_property(device_path, DEVICE_IFACE, 'Trusted', GLib.Variant('b', True))
            self._pending_ops[device_path] = 'connect'
            self._rebuild()
            self._call_async(device_path, DEVICE_IFACE, 'Connect', timeout_ms=30000, on_done=after_connect)

        self._call_async(device_path, DEVICE_IFACE, 'Pair', timeout_ms=65000, on_done=after_pair)

    def forget_device(self, device_path: str, on_done=None) -> None:
        adapter = self._adapter_path()
        if not adapter or not device_path:
            if on_done:
                on_done(False, 'Device is no longer available.')
            return
        self._error = ''
        self._pending_ops[device_path] = 'forget'
        self._rebuild()

        def done(ok, msg):
            self._pending_ops.pop(device_path, None)
            if not ok:
                self._error = 'Could not remove paired device.'
            self.refresh()
            if on_done:
                on_done(ok, msg)

        self._call_async(
            adapter,
            ADAPTER_IFACE,
            'RemoveDevice',
            GLib.Variant('(o)', (device_path,)),
            timeout_ms=8000,
            on_done=done,
        )

    def reply_pairing(self, req_id: int, accepted: bool, secret: str = '') -> bool:
        if self.agent is None:
            return False
        if not accepted and self._pairing_request and self._pairing_request.get('kind') == 'display':
            self.agent.end_notice()
            return True
        if not accepted and self._pairing_request:
            self._declined = self._pairing_request['devicePath']
        ok = self.agent.reply(req_id, accepted, secret=secret)
        if not ok and accepted:
            self._error = 'Enter a valid pairing code.'
            self._rebuild()
        return ok

    def leave_settings_page(self) -> None:
        if self._discovery_owned:
            self.stop_discovery()
        if self._discoverable_owned:
            self.set_discoverable(False)

    def shutdown(self) -> None:
        if self._stopped:
            return
        if self._discovery_owned:
            self.stop_discovery()
        if self._discoverable_owned:
            self.set_discoverable(False)
        self._stopped = True
        if self.agent is not None:
            if self.bus is not None:
                try:
                    self.bus.call(
                        self.service_name,
                        '/org/bluez',
                        AGENT_MANAGER_IFACE,
                        'UnregisterAgent',
                        GLib.Variant('(o)', (AGENT_PATH,)),
                        None,
                        Gio.DBusCallFlags.NO_AUTO_START,
                        1000,
                        None,
                        None,
                    )
                except GLib.Error:
                    pass
            self.agent.unregister()
            self.agent = None
        if self._watch_id:
            Gio.bus_unwatch_name(self._watch_id)
            self._watch_id = 0
        if self.bus is not None:
            for sub_id in self._subs:
                try:
                    self.bus.signal_unsubscribe(sub_id)
                except GLib.Error:
                    pass
        self._subs.clear()
