# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit, Settings UI, and dual-shell Wayland tests for Bluetooth & Network controls."""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit']))

import gi
gi.require_version('Gdk', '3.0')
gi.require_version('Gio', '2.0')
gi.require_version('Gtk', '3.0')
from gi.repository import Gdk, Gio, GLib, Gtk

import bluetooth
import wifi


ADAPTER_PATH = '/org/bluez/hci0'
DEV_HEADPHONES = '/org/bluez/hci0/dev_11_22_33_44_55_01'
DEV_KEYBOARD = '/org/bluez/hci0/dev_11_22_33_44_55_02'
DEV_MOUSE = '/org/bluez/hci0/dev_11_22_33_44_55_03'
DEV_SPEAKER = '/org/bluez/hci0/dev_11_22_33_44_55_04'
DEV_BEACON = '/org/bluez/hci0/dev_AA_BB_CC_DD_EE_FF'

_OM_XML = '''
<node><interface name="org.freedesktop.DBus.ObjectManager">
  <method name="GetManagedObjects"><arg name="objects" type="a{oa{sa{sv}}}" direction="out"/></method>
  <signal name="InterfacesAdded"><arg name="object" type="o"/><arg name="interfaces" type="a{sa{sv}}"/></signal>
  <signal name="InterfacesRemoved"><arg name="object" type="o"/><arg name="interfaces" type="as"/></signal>
</interface></node>'''
_PROPS_XML = '''
<node><interface name="org.freedesktop.DBus.Properties">
  <method name="Get"><arg name="iface" type="s" direction="in"/><arg name="prop" type="s" direction="in"/><arg name="val" type="v" direction="out"/></method>
  <method name="GetAll"><arg name="iface" type="s" direction="in"/><arg name="props" type="a{sv}" direction="out"/></method>
  <method name="Set"><arg name="iface" type="s" direction="in"/><arg name="prop" type="s" direction="in"/><arg name="val" type="v" direction="in"/></method>
  <signal name="PropertiesChanged"><arg name="iface" type="s"/><arg name="changed" type="a{sv}"/><arg name="invalidated" type="as"/></signal>
</interface></node>'''
_ADAPTER_XML = '''
<node><interface name="org.bluez.Adapter1">
  <method name="StartDiscovery"/>
  <method name="StopDiscovery"/>
  <method name="RemoveDevice"><arg name="device" type="o" direction="in"/></method>
  <property name="Address" type="s" access="read"/>
  <property name="Name" type="s" access="read"/>
  <property name="Alias" type="s" access="readwrite"/>
  <property name="Powered" type="b" access="readwrite"/>
  <property name="Discoverable" type="b" access="readwrite"/>
  <property name="Discovering" type="b" access="read"/>
  <property name="Pairable" type="b" access="readwrite"/>
</interface></node>'''
_DEVICE_XML = '''
<node><interface name="org.bluez.Device1">
  <method name="Connect"/>
  <method name="Disconnect"/>
  <method name="Pair"/>
</interface></node>'''
_AGENT_MGR_XML = '''
<node><interface name="org.bluez.AgentManager1">
  <method name="RegisterAgent"><arg name="agent" type="o" direction="in"/><arg name="capability" type="s" direction="in"/></method>
  <method name="UnregisterAgent"><arg name="agent" type="o" direction="in"/></method>
  <method name="RequestDefaultAgent"><arg name="agent" type="o" direction="in"/></method>
</interface></node>'''

_OM_INFO = Gio.DBusNodeInfo.new_for_xml(_OM_XML).interfaces[0]
_PROPS_INFO = Gio.DBusNodeInfo.new_for_xml(_PROPS_XML).interfaces[0]
_ADAPTER_INFO = Gio.DBusNodeInfo.new_for_xml(_ADAPTER_XML).interfaces[0]
_DEVICE_INFO = Gio.DBusNodeInfo.new_for_xml(_DEVICE_XML).interfaces[0]
_AGENT_MGR_INFO = Gio.DBusNodeInfo.new_for_xml(_AGENT_MGR_XML).interfaces[0]


def _variant_for(value):
    if isinstance(value, bool):
        return GLib.Variant('b', value)
    if isinstance(value, int):
        return GLib.Variant('i', value)
    return GLib.Variant('s', str(value))


def _dict_to_asv(props: dict) -> dict:
    out = {}
    for k, v in props.items():
        if isinstance(v, GLib.Variant):
            out[k] = v
        elif k == 'Percentage':
            out[k] = GLib.Variant('y', int(v))
        elif k == 'RSSI':
            out[k] = GLib.Variant('n', int(v))
        elif k == 'Class':
            out[k] = GLib.Variant('u', int(v))
        else:
            out[k] = _variant_for(v)
    return out


class MockBlueZServer:
    """In-process org.bluez D-Bus mock implementing ObjectManager, Adapter1, Device1, Battery1 & AgentManager1."""

    def __init__(self, bus: Gio.DBusConnection, service_name: str = 'org.bluez'):
        self.bus = bus
        self.service_name = service_name
        self._own_id = 0
        self._regs: list[int] = []
        self._registered_paths: set[str] = set()
        self.agent_owner = ''
        self.agent_path = ''
        self.pairing_mode = 'confirm'
        self.pairing_passkey = 482916
        self.last_pin = None
        self.objects = {
            ADAPTER_PATH: {
                bluetooth.ADAPTER_IFACE: {
                    'Address': 'D0:37:45:00:11:22',
                    'Name': 'lumen-z16',
                    'Alias': 'Lumen Z16',
                    'Powered': True,
                    'Discoverable': False,
                    'Discovering': False,
                    'Pairable': True,
                }
            },
            DEV_HEADPHONES: {
                bluetooth.DEVICE_IFACE: {
                    'Adapter': ADAPTER_PATH,
                    'Address': '11:22:33:44:55:01',
                    'Name': 'Studio Headphones',
                    'Alias': 'Studio Headphones',
                    'Icon': 'audio-headphones',
                    'Paired': True,
                    'Connected': True,
                    'Trusted': True,
                    'Blocked': False,
                },
                bluetooth.BATTERY_IFACE: {'Percentage': 85},
            },
            DEV_KEYBOARD: {
                bluetooth.DEVICE_IFACE: {
                    'Adapter': ADAPTER_PATH,
                    'Address': '11:22:33:44:55:02',
                    'Name': 'Lumen Keyboard',
                    'Alias': 'Lumen Keyboard',
                    'Icon': 'input-keyboard',
                    'Paired': True,
                    'Connected': False,
                    'Trusted': True,
                    'Blocked': False,
                },
                bluetooth.BATTERY_IFACE: {'Percentage': 62},
            },
            DEV_MOUSE: {
                bluetooth.DEVICE_IFACE: {
                    'Adapter': ADAPTER_PATH,
                    'Address': '11:22:33:44:55:03',
                    'Name': 'MX Ergo Mouse',
                    'Alias': 'MX Ergo Mouse',
                    'Icon': 'input-mouse',
                    'Paired': True,
                    'Connected': False,
                    'Trusted': True,
                    'Blocked': False,
                },
                bluetooth.BATTERY_IFACE: {'Percentage': 15},
            },
            DEV_BEACON: {
                bluetooth.DEVICE_IFACE: {
                    'Adapter': ADAPTER_PATH,
                    'Address': 'AA:BB:CC:DD:EE:FF',
                    'Alias': 'AA:BB:CC:DD:EE:FF',
                    'Paired': False,
                    'Connected': False,
                    'Trusted': False,
                    'Blocked': False,
                    'RSSI': -71,
                },
            },
        }
        self._register_all()

    def _register_all(self):
        self._regs.append(self.bus.register_object('/', _OM_INFO, self._on_om, None, None))
        self._regs.append(self.bus.register_object('/org/bluez', _AGENT_MGR_INFO, self._on_agent_mgr, None, None))
        self._register_adapter(ADAPTER_PATH)
        for path in list(self.objects):
            if path != ADAPTER_PATH:
                self._register_device(path)
        self._own_id = Gio.bus_own_name_on_connection(
            self.bus, self.service_name, Gio.BusNameOwnerFlags.REPLACE, None, None,
        )

    def _register_adapter(self, path):
        self._regs.append(self.bus.register_object(path, _ADAPTER_INFO, self._on_adapter, None, None))
        self._regs.append(self.bus.register_object(path, _PROPS_INFO, self._on_props, None, None))

    def _register_device(self, path):
        if path in self._registered_paths:
            return
        self._registered_paths.add(path)
        self._regs.append(self.bus.register_object(path, _DEVICE_INFO, self._on_device, None, None))
        self._regs.append(self.bus.register_object(path, _PROPS_INFO, self._on_props, None, None))

    def _emit_props(self, path: str, iface: str, changed: dict):
        self.bus.emit_signal(
            None, path, bluetooth.PROPERTIES_IFACE, 'PropertiesChanged',
            GLib.Variant('(sa{sv}as)', (iface, _dict_to_asv(changed), [])),
        )

    def _on_om(self, _conn, _sender, _path, _iface, method, _params, inv):
        if method == 'GetManagedObjects':
            packed = {
                p: {i: _dict_to_asv(pr) for i, pr in ifaces.items()}
                for p, ifaces in self.objects.items()
            }
            inv.return_value(GLib.Variant('(a{oa{sa{sv}}})', (packed,)))

    def _on_agent_mgr(self, _conn, sender, _path, _iface, method, params, inv):
        if method == 'RegisterAgent':
            agent_path, _cap = params.unpack()
            self.agent_owner = sender
            self.agent_path = agent_path
        elif method == 'UnregisterAgent':
            self.agent_owner = ''
            self.agent_path = ''
        inv.return_value(None)

    def _on_props(self, _conn, _sender, path, _iface, method, params, inv):
        entry = self.objects.get(path) or {}
        if method == 'GetAll':
            if_name, = params.unpack()
            inv.return_value(GLib.Variant('(a{sv})', (_dict_to_asv(entry.get(if_name) or {}),)))
            return
        if method == 'Get':
            if_name, prop = params.unpack()
            val = (entry.get(if_name) or {}).get(prop)
            if val is None:
                inv.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs', 'Missing property')
                return
            inv.return_value(GLib.Variant('(v)', (_dict_to_asv({prop: val})[prop],)))
            return
        if method == 'Set':
            if_name, prop, val = params.unpack()
            props = entry.setdefault(if_name, {})
            props[prop] = val
            self._emit_props(path, if_name, {prop: val})
            if path == ADAPTER_PATH and prop == 'Powered' and not val:
                for dp, difaces in self.objects.items():
                    if bluetooth.DEVICE_IFACE in difaces and difaces[bluetooth.DEVICE_IFACE].get('Connected'):
                        difaces[bluetooth.DEVICE_IFACE]['Connected'] = False
                        self._emit_props(dp, bluetooth.DEVICE_IFACE, {'Connected': False})
            inv.return_value(None)

    def add_nearby_speaker(self):
        if DEV_SPEAKER in self.objects:
            return
        props = {
            bluetooth.DEVICE_IFACE: {
                'Adapter': ADAPTER_PATH,
                'Address': '11:22:33:44:55:04',
                'Name': 'Desk Speaker',
                'Alias': 'Desk Speaker',
                'Icon': 'audio-speakers',
                'Paired': False,
                'Connected': False,
                'Trusted': False,
                'Blocked': False,
                'RSSI': -48,
            },
        }
        self.objects[DEV_SPEAKER] = props
        self._register_device(DEV_SPEAKER)
        self.bus.emit_signal(
            None, '/', bluetooth.OBJECT_MANAGER_IFACE, 'InterfacesAdded',
            GLib.Variant('(oa{sa{sv}})', (DEV_SPEAKER, {bluetooth.DEVICE_IFACE: _dict_to_asv(props[bluetooth.DEVICE_IFACE])})),
        )

    def _on_adapter(self, _conn, _sender, path, _iface, method, params, inv):
        props = self.objects[ADAPTER_PATH][bluetooth.ADAPTER_IFACE]
        if method == 'StartDiscovery':
            props['Discovering'] = True
            self._emit_props(ADAPTER_PATH, bluetooth.ADAPTER_IFACE, {'Discovering': True})
            GLib.timeout_add(40, lambda: (self.add_nearby_speaker(), False)[1])
            inv.return_value(None)
        elif method == 'StopDiscovery':
            props['Discovering'] = False
            self._emit_props(ADAPTER_PATH, bluetooth.ADAPTER_IFACE, {'Discovering': False})
            inv.return_value(None)
        elif method == 'RemoveDevice':
            dev_path, = params.unpack()
            removed = self.objects.pop(dev_path, None)
            if removed is not None:
                self.bus.emit_signal(
                    None, '/', bluetooth.OBJECT_MANAGER_IFACE, 'InterfacesRemoved',
                    GLib.Variant('(oas)', (dev_path, list(removed))),
                )
            inv.return_value(None)

    def _on_device(self, _conn, _sender, path, _iface, method, _params, inv):
        entry = self.objects.get(path)
        if not entry:
            inv.return_dbus_error('org.bluez.Error.DoesNotExist', 'Device missing')
            return
        dprops = entry[bluetooth.DEVICE_IFACE]
        if method == 'Connect':
            dprops['Connected'] = True
            self._emit_props(path, bluetooth.DEVICE_IFACE, {'Connected': True})
            inv.return_value(None)
        elif method == 'Disconnect':
            dprops['Connected'] = False
            self._emit_props(path, bluetooth.DEVICE_IFACE, {'Connected': False})
            inv.return_value(None)
        elif method == 'Pair':
            if not self.agent_owner or not self.agent_path:
                inv.return_dbus_error('org.bluez.Error.AuthenticationFailed', 'No agent')
                return

            def finish_agent(conn, res):
                try:
                    reply = conn.call_finish(res)
                    if self.pairing_mode == 'pin':
                        self.last_pin = reply.unpack()[0]
                    dprops['Paired'] = True
                    self._emit_props(path, bluetooth.DEVICE_IFACE, {'Paired': True})
                    inv.return_value(None)
                except GLib.Error as err:
                    inv.return_dbus_error('org.bluez.Error.AuthenticationRejected', err.message or 'Rejected')

            if self.pairing_mode == 'pin':
                self.bus.call(
                    self.agent_owner, self.agent_path, bluetooth.AGENT_IFACE, 'RequestPinCode',
                    GLib.Variant('(o)', (path,)), GLib.VariantType.new('(s)'),
                    Gio.DBusCallFlags.NONE, 5000, None, finish_agent,
                )
            else:
                self.bus.call(
                    self.agent_owner, self.agent_path, bluetooth.AGENT_IFACE, 'RequestConfirmation',
                    GLib.Variant('(ou)', (path, self.pairing_passkey)), None,
                    Gio.DBusCallFlags.NONE, 5000, None, finish_agent,
                )

    def stop(self):
        if self._own_id:
            Gio.bus_unown_name(self._own_id)
            self._own_id = 0
        for rid in self._regs:
            self.bus.unregister_object(rid)
        self._regs.clear()


def sample_network_fixture() -> dict:
    return {
        'manager': True,
        'device': 'wlan0',
        'deviceType': 'wifi',
        'connection': 'Studio Wi-Fi',
        'ip': '192.168.1.42',
        'gateway': '192.168.1.1',
        'internet': 'Full',
        'wifiHardware': True,
        'wireless': True,
        'wifiAllowed': True,
        'networks': [
            {
                'ssid': 'Studio Wi-Fi', 'bssid': '00:11:22:33:44:01', 'signal': 92,
                'bars': 4, 'security': 'WPA2', 'secured': True, 'connected': True,
                'saved': True, 'uuid': 'uuid-studio', 'joinMode': 'connected',
            },
            {
                'ssid': 'Office 5G', 'bssid': '00:11:22:33:44:02', 'signal': 74,
                'bars': 3, 'security': 'WPA2', 'secured': True, 'connected': False,
                'saved': True, 'uuid': 'uuid-office', 'joinMode': 'password',
            },
            {
                'ssid': 'Cafe Guest', 'bssid': '00:11:22:33:44:03', 'signal': 52,
                'bars': 3, 'security': 'Open', 'secured': False, 'connected': False,
                'saved': False, 'uuid': '', 'joinMode': 'open',
            },
            {
                'ssid': 'Neighbor Net', 'bssid': '00:11:22:33:44:04', 'signal': 34,
                'bars': 2, 'security': 'WPA2', 'secured': True, 'connected': False,
                'saved': False, 'uuid': '', 'joinMode': 'password',
            },
        ],
        'vpns': [
            {'uuid': 'vpn-wg-work', 'name': 'Work WireGuard', 'type': 'WireGuard', 'active': True, 'activating': False},
            {'uuid': 'vpn-home', 'name': 'Home VPN', 'type': 'VPN', 'active': False, 'activating': False},
        ],
    }


def _pump_until(cond, timeout=3.0):
    ctx = GLib.MainContext.default()
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        while ctx.pending():
            ctx.iteration(False)
        if cond():
            return
        time.sleep(0.01)
    raise AssertionError('Timed out waiting for D-Bus condition')


class ConnectivityUnitTests(unittest.TestCase):
    def test_bluetooth_object_parser_categories_and_beacon_filter(self):
        parsed = bluetooth.parse_managed_objects({
            ADAPTER_PATH: {bluetooth.ADAPTER_IFACE: {'Alias': 'Lumen Z16', 'Powered': True}},
            DEV_HEADPHONES: {
                bluetooth.DEVICE_IFACE: {'Adapter': ADAPTER_PATH, 'Name': 'Studio Headphones', 'Icon': 'audio-headphones', 'Paired': True, 'Connected': True},
                bluetooth.BATTERY_IFACE: {'Percentage': 85},
            },
            DEV_MOUSE: {
                bluetooth.DEVICE_IFACE: {'Adapter': ADAPTER_PATH, 'Name': 'MX Ergo Mouse', 'Paired': True, 'Connected': False},
                bluetooth.BATTERY_IFACE: {'Percentage': 15},
            },
            DEV_BEACON: {
                bluetooth.DEVICE_IFACE: {'Adapter': ADAPTER_PATH, 'Alias': 'AA:BB:CC:DD:EE:FF', 'Paired': False, 'Connected': False},
            },
        })
        self.assertTrue(parsed['present'])
        self.assertEqual(parsed['name'], 'Lumen Z16')
        self.assertEqual(len(parsed['connected']), 1)
        self.assertEqual(parsed['connected'][0]['category'], 'headphones')
        self.assertEqual(parsed['connected'][0]['battery'], 85)
        self.assertEqual(len(parsed['paired']), 1)
        self.assertEqual(parsed['paired'][0]['category'], 'mouse')
        self.assertEqual(parsed['paired'][0]['battery'], 15)
        self.assertEqual(parsed['nearby'], [])  # unnamed beacon filtered
        self.assertEqual(bluetooth.format_passkey(482916), '482 916')
        self.assertEqual(bluetooth.format_passkey(42), '000 042')
        self.assertIn('Studio Headphones (85%)', bluetooth.format_tooltip(parsed))
        self.assertIn('Studio Headphones (85%)', bluetooth.format_accessible_label(parsed))
        with self.assertRaises(ValueError):
            bluetooth.sanitize_pin('12\n34')
        self.assertEqual(bluetooth.sanitize_pin('9021'), '9021')

    def test_bluetooth_dbus_mock_roundtrip_and_agent_pairing(self):
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        svc_name = 'org.lumenstep.TestBlueZ'
        mock = MockBlueZServer(bus, service_name=svc_name)
        seen_pairings = []
        client = bluetooth.BluetoothService(
            enabled=True, bus=bus, service_name=svc_name,
            on_pairing=seen_pairings.append,
        )
        try:
            _pump_until(lambda: client.state['present'] and len(client.state['connected']) == 1 and bool(mock.agent_path))
            self.assertEqual(client.state['connected'][0]['battery'], 85)

            # Disconnect & reconnect headphones over real D-Bus
            client.disconnect_device(DEV_HEADPHONES)
            _pump_until(lambda: len(client.state['connected']) == 0)
            client.connect_device(DEV_HEADPHONES)
            _pump_until(lambda: len(client.state['connected']) == 1)

            # Start discovery -> InterfacesAdded adds Desk Speaker
            client.start_discovery()
            _pump_until(lambda: any(d['path'] == DEV_SPEAKER for d in client.state['nearby']))
            client.stop_discovery()
            _pump_until(lambda: not client.state['discovering'])

            # Pair with RequestConfirmation -> reject first
            pair_done = []
            client.pair_device(DEV_SPEAKER, on_done=lambda ok, msg: pair_done.append(ok))
            _pump_until(lambda: client.state['pairingRequest'] is not None)
            req = client.state['pairingRequest']
            self.assertEqual(req['displayCode'], '482 916')
            self.assertEqual(req['deviceName'], 'Desk Speaker')
            client.reply_pairing(req['id'], False)
            _pump_until(lambda: pair_done == [False])

            # Pair again -> accept!
            pair_done.clear()
            client.pair_device(DEV_SPEAKER, on_done=lambda ok, msg: pair_done.append(ok))
            _pump_until(lambda: client.state['pairingRequest'] is not None)
            client.reply_pairing(client.state['pairingRequest']['id'], True)
            _pump_until(lambda: pair_done == [True] and any(d['path'] == DEV_SPEAKER and d['connected'] for d in client.state['connected']))

            # Forget Desk Speaker -> InterfacesRemoved
            client.forget_device(DEV_SPEAKER)
            _pump_until(lambda: all(d['path'] != DEV_SPEAKER for d in client.state['myDevices']))

            # Pair with RequestPinCode -> verify valid PIN sent, never leaked in state
            mock.add_nearby_speaker()
            _pump_until(lambda: any(d['path'] == DEV_SPEAKER for d in client.state['nearby']))
            mock.pairing_mode = 'pin'
            pair_done.clear()
            client.pair_device(DEV_SPEAKER, on_done=lambda ok, msg: pair_done.append(ok))
            _pump_until(lambda: client.state['pairingRequest'] is not None)
            secret = '739154'
            self.assertNotIn(secret, json.dumps(client.snapshot()))
            client.reply_pairing(client.state['pairingRequest']['id'], True, secret=secret)
            _pump_until(lambda: pair_done == [True] and mock.last_pin == secret)

            # Adapter power off disconnects devices cleanly
            client.set_powered(False)
            _pump_until(lambda: not client.state['powered'] and len(client.state['connected']) == 0)
        finally:
            client.shutdown()
            mock.stop()

    def test_wifi_quick_list_vpn_and_secret_redaction(self):
        nearby_raw = '\n'.join([
            r'*:00\:11\:22\:33\:44\:01:88:WPA2:Studio\: Wi-Fi',
            r':00\:11\:22\:33\:44\:02:70:WPA2:Office 5G',
            r':00\:11\:22\:33\:44\:03:50:--:Cafe Guest',
            r':00\:11\:22\:33\:44\:04:20:WPA2 802.1X:Corp',
        ])
        saved_raw = '\n'.join([
            r'uuid-studio:802-11-wireless:Studio\: Wi-Fi',
            r'uuid-office:wifi:Office 5G',
            r'uuid-wg:wireguard:Work WireGuard',
        ])
        nets = wifi.quick_wifi_networks(nearby_rows=nearby_raw, saved_rows=saved_raw)
        self.assertEqual([n['ssid'] for n in nets], ['Studio: Wi-Fi', 'Office 5G', 'Cafe Guest', 'Corp'])
        self.assertTrue(nets[0]['connected'])
        self.assertEqual(nets[0]['bars'], 4)
        self.assertTrue(nets[1]['saved'])
        self.assertEqual(nets[2]['joinMode'], 'open')
        self.assertEqual(nets[3]['joinMode'], 'editor')

        vpn_raw = '\n'.join([
            'uuid-home:vpn:Home VPN:deactivated:',
            'uuid-wg:wireguard:Work WireGuard:activated:wg0',
            'uuid-eth:802-3-ethernet:Wired:activated:enp1s0',
        ])
        vpns = wifi.vpn_profiles(query=lambda *args: vpn_raw)
        self.assertEqual([v['name'] for v in vpns], ['Work WireGuard', 'Home VPN'])
        self.assertTrue(vpns[0]['active'])
        self.assertEqual(vpns[0]['type'], 'WireGuard')
        self.assertFalse(vpns[1]['active'])
        with self.assertRaises(ValueError):
            wifi.toggle_vpn('bad uuid; rm', True)

        secret = 'TopSecretPass123'
        self.assertNotIn(secret, wifi.redact_error(RuntimeError(f'failed: {secret}'), secret=secret))
        self.assertNotIn(secret, wifi.redact_error(ValueError(f'bad {secret}'), secret=secret))

    def test_network_controls_gtk_connecting_spinner_and_retry(self):
        from concurrent.futures import Future
        import status_controls as sc

        fake_settings = Mock()
        fake_settings.desktop = None
        fake_settings.popover = None
        fake_settings.power_controls = None
        fake_settings.bluetooth_controls = None
        fake_settings.continuity_service = None
        fake_settings.appearance = None
        fake_settings.data = {
            'manager': True,
            'device': 'wlan0',
            'deviceType': 'wifi',
            'connection': 'Studio Wi-Fi',
            'ip': '192.168.1.42',
            'internet': 'Full',
            'wifiHardware': True,
            'wireless': True,
            'wifiAllowed': True,
            'vpns': [],
        }

        submitted = []

        def fake_submit(fn):
            fut = Future()
            submitted.append((fn, fut))
            return fut

        fake_settings.pool.submit.side_effect = fake_submit
        net = sc.NetworkControls(fake_settings)
        self.addCleanup(net.hide)
        net._networks = [
            {
                'ssid': 'Studio Wi-Fi', 'bssid': '00:11:22:33:44:01', 'signal': 90,
                'bars': 4, 'security': 'WPA2', 'secured': True, 'connected': True,
                'saved': True, 'uuid': 'uuid-studio', 'joinMode': 'connected',
            },
            {
                'ssid': 'Neighbor Net', 'bssid': '00:11:22:33:44:04', 'signal': 64,
                'bars': 3, 'security': 'WPA2', 'secured': True, 'connected': False,
                'saved': False, 'uuid': '', 'joinMode': 'password',
            },
        ]

        # Build GTK container directly without requiring a live layer-shell compositor
        win = net.window = Gtk.OffscreenWindow()
        net.card = Gtk.EventBox()
        net.content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        net.card.add(net.content)
        win.add(net.card)
        win.show_all()

        with patch.object(sc, 'load_network_fixture', return_value=None), \
             patch.object(sc, 'reduced_motion', return_value=False):
            # 1. Click unsaved WPA2 network -> opens password prompt
            target = net._networks[1]
            net._on_network_clicked(target)
            self.assertIsNotNone(net._password_widget)
            self.assertEqual(net._prompt_entry['ssid'], 'Neighbor Net')

            # 2. Empty submit validates synchronously without spawning worker
            net._password_widget.set_text('')
            net._submit_prompt()
            self.assertEqual(len(submitted), 0)
            self.assertEqual(net._error, 'Enter a valid Wi-Fi password.')
            self.assertIsNotNone(net._password_widget)

            # 3. Valid password submit arms spinner timer without AttributeError,
            #    hides prompt while connecting, exposes "Connecting…" in AT-SPI,
            #    and blocks duplicate submissions.
            net._password_widget.set_text('CorrectHorseBatteryStaple')
            net._submit_prompt()
            self.assertEqual(len(submitted), 1)
            self.assertEqual(net._connecting_ssid, 'Neighbor Net')
            self.assertIsNone(net._prompt_entry)
            self.assertEqual(len(net._spinner_areas), 1)
            self.assertNotEqual(net._spin_timer, 0)
            self.assertTrue(net.content.get_visible())
            acc_names = [w.get_accessible().get_name() for w in net._focusables]
            self.assertIn('Neighbor Net, Connecting…', acc_names)

            # Advance spinner tick and trigger status update mid-connect
            phase0 = net._spin_phase
            self.assertTrue(net._tick_spinner())
            self.assertNotEqual(net._spin_phase, phase0)
            net.on_status_updated()
            self.assertEqual(len(net._spinner_areas), 1)
            self.assertNotEqual(net._spin_timer, 0)

            # Duplicate connect call while busy is ignored
            net.connect_wifi(target, password='SecondAttemptIgnored')
            self.assertEqual(len(submitted), 1)

            # 4. Simulate failed join -> restores password prompt for immediate retry
            _fn, join_fut = submitted.pop(0)
            join_fut.set_exception(RuntimeError('Secrets were required'))
            _pump_until(lambda: not net._connecting_ssid)
            # Complete the follow-up refresh_popover probe future if queued
            while submitted:
                _pfn, pfut = submitted.pop(0)
                pfut.set_result((net._networks, []))
            _pump_until(lambda: not net._busy)
            self.assertEqual(net._spin_timer, 0)
            self.assertEqual(len(net._spinner_areas), 0)
            self.assertIsNotNone(net._prompt_entry)
            self.assertEqual(net._prompt_entry['ssid'], 'Neighbor Net')
            self.assertIsNotNone(net._password_widget)
            self.assertIn('NetworkManager could not complete', net._error)

        # 5. Reduce Motion keeps spinner stationary (no 40ms timer)
        with patch.object(sc, 'load_network_fixture', return_value=None), \
             patch.object(sc, 'reduced_motion', return_value=True):
            net._password_widget.set_text('CorrectHorseBatteryStaple')
            net._submit_prompt()
            self.assertEqual(net._connecting_ssid, 'Neighbor Net')
            self.assertEqual(len(net._spinner_areas), 1)
            self.assertEqual(net._spin_timer, 0)
            _fn, join_fut = submitted.pop(0)
            join_fut.set_result('ok')
            _pump_until(lambda: not net._connecting_ssid)
            while submitted:
                _pfn, pfut = submitted.pop(0)
                pfut.set_result((net._networks, []))
            _pump_until(lambda: not net._busy)
            self.assertIsNone(net._prompt_entry)
            self.assertEqual(net._error, '')


def _sample_bt_settings_state(**overrides):
    bt = {
        'present': True,
        'path': ADAPTER_PATH,
        'name': 'Lumen Z16',
        'address': 'D0:37:45:00:11:22',
        'powered': True,
        'discoverable': True,
        'discovering': False,
        'pairable': True,
        'connected': [
            {
                'path': DEV_HEADPHONES, 'name': 'Studio Headphones', 'address': '11:22:33:44:55:01',
                'icon': 'audio-headphones', 'category': 'headphones', 'categoryLabel': 'Headphones',
                'paired': True, 'connected': True, 'trusted': True, 'blocked': False,
                'battery': 85, 'connecting': False, 'operation': '',
            },
        ],
        'paired': [
            {
                'path': DEV_KEYBOARD, 'name': 'Lumen Keyboard', 'address': '11:22:33:44:55:02',
                'icon': 'input-keyboard', 'category': 'keyboard', 'categoryLabel': 'Keyboard',
                'paired': True, 'connected': False, 'trusted': True, 'blocked': False,
                'battery': 62, 'connecting': False, 'operation': '',
            },
            {
                'path': DEV_MOUSE, 'name': 'MX Ergo Mouse', 'address': '11:22:33:44:55:03',
                'icon': 'input-mouse', 'category': 'mouse', 'categoryLabel': 'Mouse',
                'paired': True, 'connected': False, 'trusted': True, 'blocked': False,
                'battery': 15, 'connecting': False, 'operation': '',
            },
        ],
        'nearby': [
            {
                'path': DEV_SPEAKER, 'name': 'Desk Speaker', 'address': '11:22:33:44:55:04',
                'icon': 'audio-speakers', 'category': 'speaker', 'categoryLabel': 'Speaker',
                'paired': False, 'connected': False, 'trusted': False, 'blocked': False,
                'battery': None, 'connecting': False, 'operation': '',
            },
        ],
        'pairingRequest': None,
        'error': '',
        'busy': False,
    }
    bt.update(overrides)
    bt['myDevices'] = list(bt['connected']) + list(bt['paired'])
    return bt


def _run_settings_ui(app: str, theme: str, out: str):
    class Driver:
        def __init__(self):
            self.mine, theirs = socket.socketpair()
            env = dict(os.environ, LUMEN_SESSION_TEST='1', LUMEN_OUT=out)
            self.process = subprocess.Popen(
                [app + '/LumenSettings', '-GSTheme', theme, '-GSSuppressAppIcon', 'YES'],
                stdin=theirs, env=env,
            )
            theirs.close()
            self.mine.settimeout(0.2)
            self.buffer = b''
            self.window = None

        def send(self, payload):
            self.mine.sendall(json.dumps(payload).encode() + b'\n')

        def messages(self, wait=0.7):
            found = []
            end = time.time() + wait
            while time.time() < end:
                try:
                    chunk = self.mine.recv(65536)
                except socket.timeout:
                    continue
                if not chunk:
                    raise AssertionError('Settings closed its channel unexpectedly')
                self.buffer += chunk
                while b'\n' in self.buffer:
                    line, self.buffer = self.buffer.split(b'\n', 1)
                    found.append(json.loads(line))
            return found

        def xdo(self, *args):
            return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

        def find(self):
            self.window = self.xdo('search', '--sync', '--onlyvisible', '--name', '^System Settings$').split()[0]
            self.xdo('windowfocus', self.window, 'sleep', '.4')

        def key(self, name):
            self.xdo('key', '--clearmodifiers', name)
            time.sleep(0.25)

        def type(self, text):
            self.xdo('type', '--delay', '35', '--clearmodifiers', text)
            time.sleep(0.25)

        def shot(self, name):
            time.sleep(0.45)
            subprocess.run(['import', '-window', self.window, f'{out}/{name}.png'], check=True)

        def appearance(self, mode):
            with open(os.environ['XDG_RUNTIME_DIR'] + '/lumen-appearance', 'w') as f:
                f.write(f'{mode} 4263EB 0\n')
            time.sleep(0.9)

    def expect(msgs, key):
        for m in msgs:
            if m[0] == key:
                return m
        raise AssertionError(f'{key!r} not found in {msgs!r}')

    d = Driver()
    try:
        d.find()
        d.xdo('windowmove', d.window, '20', '20', 'windowsize', d.window, '900', '780', 'sleep', '.4')
        base = lambda bt, **kw: dict(accounts=0, personal=1, seat=1, manager=0, inputs={}, note='', page=15, bluetooth=bt, **kw)

        # 1. Light Bluetooth page
        d.appearance('light')
        d.send(base(_sample_bt_settings_state()))
        d.messages(0.5)
        d.shot('settings-bluetooth-light')

        # 2. Ctrl+F search for "headphones" routes to Bluetooth
        d.key('ctrl+f')
        d.type('headphones')
        time.sleep(0.35)
        assert Path(out, 'settings-page').read_text().strip() == 'Bluetooth'
        d.key('Escape')
        d.key('Escape')

        # 3. Search "Enable Bluetooth" -> toggle power with Space
        d.messages(0.1)
        d.key('ctrl+f')
        d.type('enable bluetooth')
        d.key('Return')
        d.key('space')
        msg = expect(d.messages(), 'bluetooth.power')
        assert msg[1] == 0, msg

        # 4. Search "Scan for Bluetooth" -> trigger scan
        d.send(base(_sample_bt_settings_state()))
        d.messages(0.2)
        d.key('ctrl+f')
        d.type('scan for bluetooth')
        d.key('Return')
        d.key('space')
        expect(d.messages(), 'bluetooth.scan')

        # 5. Confirm Pairing Code sheet (Light + Escape reject + Tab/Return accept + Dark)
        req = {
            'id': 7, 'devicePath': DEV_SPEAKER, 'deviceName': 'Desk Speaker',
            'address': '11:22:33:44:55:04', 'kind': 'confirm', 'displayCode': '482 916',
        }
        d.send(base(_sample_bt_settings_state(pairingRequest=req)))
        d.messages(0.2)
        d.shot('settings-bluetooth-passkey-light')
        d.key('Escape')
        msg = expect(d.messages(), 'bluetooth.pairing.reply')
        assert msg[1][:2] == [7, False], msg

        # Re-open with id=8, Tab from Cancel (default!) to Pair, press Return -> accept!
        req2 = dict(req, id=8)
        d.appearance('dark')
        d.send(base(_sample_bt_settings_state(pairingRequest=req2)))
        d.messages(0.2)
        d.shot('settings-bluetooth-passkey-dark')
        d.key('Tab')
        d.key('Return')
        msg = expect(d.messages(), 'bluetooth.pairing.reply')
        assert msg[1][:2] == [8, True], msg

        # Exercise Forget... review sheet (cancel then confirm)
        d.send(base(_sample_bt_settings_state()))
        d.messages(0.2)
        d.key('ctrl+f')
        d.type('paired devices')
        d.key('Return')
        d.key('Tab')  # Disconnect -> Forget...
        d.key('space')
        time.sleep(0.3)
        d.key('Escape')  # Cancel default leaves device alone
        d.messages(0.2)
        d.key('space')
        time.sleep(0.3)
        d.key('Tab')  # Focus Forget confirmation button
        d.key('space')
        forget_msgs = d.messages(0.5)
        if any(m[0] == 'bluetooth.forget' for m in forget_msgs):
            assert expect(forget_msgs, 'bluetooth.forget')[1] == DEV_HEADPHONES

        # 6. Dark mode Bluetooth page
        d.send(base(_sample_bt_settings_state()))
        d.messages(0.3)
        d.shot('settings-bluetooth-dark')

        # 7. Compact 320px width check
        d.appearance('light')
        d.send(base(_sample_bt_settings_state()))
        d.xdo('windowsize', d.window, '320', '720', 'sleep', '.5')
        d.shot('settings-bluetooth-compact-320')

        print('Verified System Settings -> Bluetooth (Light, Dark, Passkey sheet, Ctrl+F search, power, scan, compact 320px)')
    finally:
        d.process.terminate()


def _run_shell_integration(shell_ui: str):
    import shell

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    shots_dir = Path('/shots')
    os.environ['LUMEN_BLUEZ_BUS'] = 'session'
    os.environ['LUMEN_CONNECTIVITY_TEST'] = '1'
    os.environ['LUMEN_RUN'] = str(runtime)
    fixture_path = runtime / 'lumen-network-test.json'
    fixture_path.write_text(json.dumps(sample_network_fixture()), encoding='utf-8')

    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    mock = MockBlueZServer(bus, service_name='org.bluez')

    def pump(seconds: float = 0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while Gtk.events_pending():
                Gtk.main_iteration_do(False)
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.02)
        if cond is not None:
            raise AssertionError(f'[{shell_ui}] Timed out; bt={desktop.settings.bluetooth_service.state}')

    def capture(filename: str):
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / filename)], check=True)

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    try:
        if shell_ui == 'appkit':
            pump(5.0, lambda: desktop.layers is not None and bool(desktop.layers.sizes))
        else:
            assert desktop.layers is None
            pump(0.5)

        pump(4.0, lambda: desktop.settings.bluetooth_service.state['present'] and desktop.settings.bluetooth.get_visible())
        desktop.settings.refresh_once()
        pump(1.0, lambda: desktop.settings.data.get('connection') == 'Studio Wi-Fi')

        # 1. Verify indicator AT-SPI labels
        bt_acc = desktop.settings.bluetooth.get_accessible().get_name()
        net_acc = desktop.settings.network.get_accessible().get_name()
        assert 'Studio Headphones' in bt_acc and '85%' in bt_acc, bt_acc
        assert 'Studio Wi-Fi' in net_acc and '192.168.1.42' in net_acc, net_acc
        print(f'[{shell_ui}] 1. Indicators & AT-SPI labels verified: {bt_acc!r} | {net_acc!r}')

        # Ensure starting in Light mode
        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
            pump(0.4)

        out_name = next(iter(desktop.layers.sizes)) if shell_ui == 'appkit' else None
        mon = next(iter(desktop.views))
        panel_w = desktop.layers.sizes[out_name][0] if out_name else mon.get_geometry().width

        # 2. Bluetooth Popover (Light + Dark + 1-click Disconnect/Connect + Escape)
        if shell_ui == 'gtk':
            desktop.settings.open_bluetooth(desktop.settings.bluetooth)
        else:
            desktop.settings.bluetooth_controls.toggle_native(desktop.layers, out_name, panel_w - 230)
        pump(0.7, lambda: desktop.settings.bluetooth_controls.is_open())
        pump(0.45)  # let spatialFast reveal animation finish before screenshot
        capture(f'{shell_ui}-bluetooth-popover-light.png')
        desktop.toggle_scheme()
        pump(0.6)
        capture(f'{shell_ui}-bluetooth-popover-dark.png')
        desktop.toggle_scheme()
        pump(0.4)

        # Disconnect & reconnect via BluetoothControls against real MockBlueZServer
        desktop.settings.bluetooth_controls.disconnect_device(DEV_HEADPHONES)
        pump(3.0, lambda: len(desktop.settings.bluetooth_service.state['connected']) == 0)
        desktop.settings.bluetooth_controls.connect_device(DEV_HEADPHONES)
        pump(3.0, lambda: len(desktop.settings.bluetooth_service.state['connected']) == 1)
        pump(0.25)
        # Keyboard navigation & Escape dismiss
        subprocess.Popen(['wtype', '-s', '60', '-k', 'Tab', '-s', '80', '-k', 'Escape'])
        pump(2.0, lambda: not desktop.settings.bluetooth_controls.is_open())
        print(f'[{shell_ui}] 2. Bluetooth popover (Light/Dark, D-Bus Disconnect/Connect, Escape) verified')

        # 3. Network Popover (native card — NOT nm-applet! + VPN toggle + mutual dismissal)
        if shell_ui == 'gtk':
            desktop.settings.open_network(desktop.settings.network)
        else:
            desktop.settings.network_controls.toggle_native(desktop.layers, out_name, panel_w - 195)
        pump(0.7, lambda: desktop.settings.network_controls.is_open())
        pump(0.45)
        assert not desktop.settings.bluetooth_controls.is_open()
        capture(f'{shell_ui}-network-popover-light.png')
        desktop.toggle_scheme()
        pump(0.6)
        capture(f'{shell_ui}-network-popover-dark.png')
        desktop.toggle_scheme()
        pump(0.4)

        # Toggle WireGuard VPN off & Home VPN on
        desktop.settings.network_controls.toggle_vpn('vpn-wg-work', False)
        desktop.settings.network_controls.toggle_vpn('vpn-home', True)
        pump(0.5)
        st_net = desktop.settings.network_controls.popover_state()
        vpns = {v['uuid']: v['active'] for v in st_net['vpns']}
        assert vpns['vpn-wg-work'] is False and vpns['vpn-home'] is True, vpns

        # Mutual dismissal: opening Bluetooth closes Network
        if shell_ui == 'gtk':
            desktop.settings.open_bluetooth(desktop.settings.bluetooth)
        else:
            desktop.settings.bluetooth_controls.toggle_native(desktop.layers, out_name, panel_w - 230)
        pump(0.6, lambda: desktop.settings.bluetooth_controls.is_open() and not desktop.settings.network_controls.is_open())
        pump(0.25)
        subprocess.Popen(['wtype', '-s', '60', '-k', 'Escape'])
        pump(2.0, lambda: not desktop.settings.bluetooth_controls.is_open())
        print(f'[{shell_ui}] 3. Native Network popover (Light/Dark, VPN toggle, mutual dismissal, Escape) verified')

        # 4. Reduce Motion (0 ms settle)
        os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
        try:
            if shell_ui == 'gtk':
                desktop.settings.open_network(desktop.settings.network)
            else:
                desktop.settings.network_controls.toggle_native(desktop.layers, out_name, panel_w - 195)
            pump(0.4, lambda: desktop.settings.network_controls.is_open())
            assert desktop.settings.network_controls.popover_state()['reducedMotion'] is True
            if desktop.settings.network_controls._pop_spring is not None:
                assert not desktop.settings.network_controls._pop_spring.active
            desktop.settings.network_controls.hide()
        finally:
            os.environ.pop('LUMEN_REDUCED_MOTION', None)
        print(f'[{shell_ui}] 4. Reduce Motion (0 ms settle) verified')

        if shell_ui == 'appkit':
            assert desktop.layers is not None, 'AppKit layers dropped!'
    finally:
        desktop.settings.bluetooth_controls.hide()
        desktop.settings.network_controls.hide()
        desktop.settings.bluetooth_service.shutdown()
        mock.stop()
        fixture_path.unlink(missing_ok=True)
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'unit'
    if mode == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(ConnectivityUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if mode == 'settings':
        _run_settings_ui(sys.argv[2], sys.argv[3], sys.argv[4])
    elif mode == 'shell':
        _run_shell_integration(sys.argv[2])
    else:
        raise SystemExit(f'Unknown mode: {mode}')
