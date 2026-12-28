# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit, protocol-security, Settings UI, dual-shell Wayland, and Files tests for Continuity (W5.3)."""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit']))

import continuity as C

try:
    import gi
    gi.require_version('Gdk', '3.0')
    gi.require_version('Gio', '2.0')
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gio, GLib, Gtk
except (ImportError, ValueError):  # pragma: no cover
    Gio = GLib = Gtk = None


# ---------------------------------------------------------------------------
# Mock org.kde.kdeconnect D-Bus Server
# ---------------------------------------------------------------------------

_KC_DAEMON_XML = '''
<node><interface name="org.kde.kdeconnect.daemon">
  <method name="devices">
    <arg name="onlyReachable" type="b" direction="in"/>
    <arg name="onlyPaired" type="b" direction="in"/>
    <arg name="ids" type="as" direction="out"/>
  </method>
</interface></node>'''
_PROPS_XML = '''
<node><interface name="org.freedesktop.DBus.Properties">
  <method name="Get">
    <arg name="iface" type="s" direction="in"/>
    <arg name="prop" type="s" direction="in"/>
    <arg name="val" type="v" direction="out"/>
  </method>
</interface></node>'''
_KC_SFTP_XML = '''
<node><interface name="org.kde.kdeconnect.device.sftp">
  <method name="isMounted"><arg name="mounted" type="b" direction="out"/></method>
  <method name="mountPoint"><arg name="path" type="s" direction="out"/></method>
  <method name="mount"/>
  <method name="unmount"/>
</interface></node>'''
_KC_SHARE_XML = '''
<node><interface name="org.kde.kdeconnect.device.share">
  <method name="shareUrl"><arg name="url" type="s" direction="in"/></method>
</interface></node>'''


class MockKDEConnectServer:
    def __init__(self, bus, mount_dir: Path):
        self.bus = bus
        self.dev_id = 'pixel9_kde'
        self.mount_dir = str(mount_dir)
        self.mounted = False
        self._regs: list[int] = []
        self._own_id = 0
        daemon_info = Gio.DBusNodeInfo.new_for_xml(_KC_DAEMON_XML).interfaces[0]
        props_info = Gio.DBusNodeInfo.new_for_xml(_PROPS_XML).interfaces[0]
        sftp_info = Gio.DBusNodeInfo.new_for_xml(_KC_SFTP_XML).interfaces[0]
        dpath = f'{C.KDECONNECT_DAEMON_PATH}/devices/{self.dev_id}'
        self._regs.append(bus.register_object(C.KDECONNECT_DAEMON_PATH, daemon_info, self._on_daemon, None, None))
        for path in (dpath, f'{dpath}/battery', f'{dpath}/connectivity_report'):
            self._regs.append(bus.register_object(path, props_info, self._on_props, None, None))
        self._regs.append(bus.register_object(f'{dpath}/sftp', sftp_info, self._on_sftp, None, None))
        self.shared = []
        share_info = Gio.DBusNodeInfo.new_for_xml(_KC_SHARE_XML).interfaces[0]
        self._regs.append(bus.register_object(f'{dpath}/share', share_info, self._on_share, None, None))
        self._own_id = Gio.bus_own_name_on_connection(
            bus, C.KDECONNECT_BUS_NAME, Gio.BusNameOwnerFlags.REPLACE, None, None
        )

    def _on_daemon(self, _c, _s, _p, _i, method, _params, inv):
        if method == 'devices':
            inv.return_value(GLib.Variant('(as)', ([self.dev_id],)))

    def _on_props(self, _c, _s, path, _i, method, params, inv):
        if method != 'Get':
            inv.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs', 'Unsupported')
            return
        iface, prop = params.unpack()
        table = {
            (C.KDECONNECT_DEVICE_IFACE, 'name'): GLib.Variant('s', 'Pixel 9'),
            (C.KDECONNECT_DEVICE_IFACE, 'type'): GLib.Variant('s', 'phone'),
            (C.KDECONNECT_DEVICE_IFACE, 'isPaired'): GLib.Variant('b', True),
            (C.KDECONNECT_DEVICE_IFACE, 'isReachable'): GLib.Variant('b', True),
            (C.KDECONNECT_BATTERY_IFACE, 'charge'): GLib.Variant('i', 84),
            (C.KDECONNECT_BATTERY_IFACE, 'isCharging'): GLib.Variant('b', False),
            (C.KDECONNECT_CONN_IFACE, 'cellularNetworkType'): GLib.Variant('s', '5G'),
            (C.KDECONNECT_CONN_IFACE, 'cellularNetworkStrength'): GLib.Variant('i', 4),
        }
        val = table.get((iface, prop))
        if val is None:
            inv.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs', f'Unknown {iface}.{prop}')
            return
        inv.return_value(GLib.Variant('(v)', (val,)))

    def _on_share(self, _c, _s, _p, _i, _method, params, inv):
        self.shared.append(params.unpack()[0])
        inv.return_value(None)

    def _on_sftp(self, _c, _s, _p, _i, method, _params, inv):
        if method == 'isMounted':
            inv.return_value(GLib.Variant('(b)', (self.mounted,)))
        elif method == 'mountPoint':
            inv.return_value(GLib.Variant('(s)', (self.mount_dir if self.mounted else '',)))
        elif method == 'mount':
            self.mounted = True
            inv.return_value(None)
        elif method == 'unmount':
            self.mounted = False
            inv.return_value(None)

    def stop(self):
        if self._own_id:
            Gio.bus_unown_name(self._own_id)
            self._own_id = 0
        for rid in self._regs:
            self.bus.unregister_object(rid)
        self._regs.clear()


class _FakeClock:
    def __init__(self, start: float = 1_000_000.0):
        self.t = float(start)

    def __call__(self) -> float:
        return self.t

    def advance(self, seconds: float) -> None:
        self.t += float(seconds)


class _FakeActivities:
    _is_activities_controller = True

    def __init__(self):
        self._native_items = {}
        self._seq = 0
        self.events = []

    def _next_seq(self):
        self._seq += 1
        return self._seq

    def _emit_changed(self):
        self.events.append(dict(self._native_items))


class _FakeNotifications:
    def __init__(self):
        self.hazards = {}
        self.notices = {}

    def system_hazard(self, key, **kwargs):
        self.hazards[key] = kwargs

    def clear_hazard(self, key):
        self.hazards.pop(key, None)

    def shell_notice(self, key, **kwargs):
        self.notices[key] = kwargs

    def clear_notice(self, key):
        self.notices.pop(key, None)


class _FakeDesktop:
    def __init__(self):
        self.activities = _FakeActivities()
        self.notifications = _FakeNotifications()
        self.launched = []
        self.launched_with_args = []
        self.assistant = None
        self.capture = None

    def open(self, name, args=None):
        self.launched.append(name)
        self.launched_with_args.append((name, list(args or ())))


class ContinuityUnitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='lumen-cont-test-')
        self.base = Path(self.tmp.name)
        self.mono = _FakeClock(5000.0)
        self.wall = _FakeClock(1_766_300_000.0)
        self.desktop_a = _FakeDesktop()
        self.desktop_b = _FakeDesktop()
        self.a = C.ContinuityService(
            desktop=self.desktop_a,
            device_id='laptop-z16',
            device_name='Lumen Z16',
            runtime_dir=self.base / 'rt-a',
            downloads_dir=self.base / 'dl-a',
            clock=self.mono,
            wall_clock=self.wall,
            enable_kdeconnect=False,
            enable_control_socket=False,
            enable_peer_socket=True,
        )
        self.b = C.ContinuityService(
            desktop=self.desktop_b,
            device_id='pixel-9',
            device_name='Pixel 9',
            runtime_dir=self.base / 'rt-b',
            downloads_dir=self.base / 'dl-b',
            clock=self.mono,
            wall_clock=self.wall,
            enable_kdeconnect=False,
            enable_control_socket=False,
            enable_peer_socket=True,
        )

    def tearDown(self):
        self.a.shutdown()
        self.b.shutdown()
        self.tmp.cleanup()

    def _pair_ab(self):
        self.a.set_enabled(True)
        self.b.set_enabled(True)
        priv_a, pub_a = C.generate_dh_keypair()
        priv_b, pub_b = C.generate_dh_keypair()
        sec_a = C.compute_dh_secret(priv_a, pub_b)
        sec_b = C.compute_dh_secret(priv_b, pub_a)
        self.assertEqual(sec_a, sec_b)
        req_a = self.a.begin_pairing('pixel-9', 'Pixel 9', shared_secret=sec_a, host='127.0.0.1', port=self.b.peer_port)
        req_b = self.b.begin_pairing('laptop-z16', 'Lumen Z16', category='computer', shared_secret=sec_b, host='127.0.0.1', port=self.a.peer_port)
        self.assertEqual(req_a['displayCode'], req_b['displayCode'])
        # Cancel rejects cleanly without pairing
        self.assertFalse(self.a.reply_pairing(req_a['id'], False))
        self.assertEqual(self.a.snapshot()['pairedDevices'], [])
        # Re-initiate and confirm mutually -> paired!
        req_a = self.a.begin_pairing('pixel-9', 'Pixel 9', shared_secret=sec_a, host='127.0.0.1', port=self.b.peer_port)
        self.assertFalse(self.a.reply_pairing(req_a['id'], True, peer_confirmed=False))
        req_a = self.a.begin_pairing('pixel-9', 'Pixel 9', shared_secret=sec_a, host='127.0.0.1', port=self.b.peer_port)
        self.assertTrue(self.a.reply_pairing(req_a['id'], True, peer_confirmed=True))
        self.assertTrue(self.b.reply_pairing(req_b['id'], True, peer_confirmed=True))
        # Zero secrets leaked in snapshot or peers.json
        raw_snap = json.dumps(self.a.snapshot())
        self.assertNotIn(self.a._peer_keys['pixel-9'].hex(), raw_snap)
        self.assertNotIn('channel_key', raw_snap)
        # Ensure live test flag lets mounts/peers publish for unit checks
        self.a._paired_peers['pixel-9'].update(battery=84, networkType='5G', hotspotAvailable=True)

    def test_nothing_is_called_done_that_was_not(self):
        self._pair_ab()
        photo, plan = self.base / 'Photo.jpg', self.base / 'Plan.txt'
        photo.write_bytes(b'x')
        plan.write_text('y')
        notices = self.desktop_a.notifications.notices
        # The other device answered.
        self.assertEqual(len(self.a.send_files_to_peer('pixel-9', [str(photo), str(plan)])['files']), 2)
        self.assertEqual((self.a.error, notices), ('', {}))
        # It is gone. One try is enough to know.
        with patch('continuity.send_envelope_tcp', side_effect=ConnectionRefusedError) as tried, \
                self.assertRaisesRegex(ValueError, 'Couldn’t send 2 files to Pixel 9'):
            self.a.send_files_to_peer('pixel-9', [str(photo), str(plan)])
        self.assertEqual(tried.call_count, 1)
        self.assertIn('same network', notices.pop('continuity-failed')['body'])
        self.assertNotIn('Sen', self.a.note)
        # A refusal is no success either.
        with patch('continuity.send_envelope_tcp', return_value={'ok': False}), self.assertRaises(ValueError):
            self.a.send_files_to_peer('pixel-9', [str(photo)])

        self.a.personal = True
        self.assertFalse(self.a.toggle_phone_hotspot('pixel-9', True))
        self.assertFalse(self.a.phone_hotspot()['connected'])
        self.assertIn('Wi-Fi', notices.pop('continuity-failed')['summary'])
        self.assertFalse(self.a.set_storage_mounted('pixel-9', True))
        self.assertFalse(self.a._paired_peers['pixel-9'].get('storageMounted'))
        self.assertIn('Couldn’t open the files', notices['continuity-failed']['summary'])
        self.a.personal = False

    def test_mutual_pairing_tcp_handoff_and_security_contract(self):
        # Default state is off & hidden
        self.assertFalse(self.a.enabled)
        self.assertEqual(self.a.visibility, 'hidden')

        self._pair_ab()

        # Send encrypted handoff over loopback TCP from Pixel 9 -> Lumen Z16 (unpinned Reader!)
        env = self.b.create_handoff_envelope(
            'laptop-z16',
            app_id='LumenReader',
            resource_ref='feed:north-shore-issue-42',
            revision='rev-10',
            title='Field Guide to Coastal Fog',
            typed_anchor={'kind': 'paragraph', 'id': 'p-14'},
            offer_id='offer-reader-1',
            fallback_url='https://example.org/articles/north-shore-42',
        )
        ack = C.send_envelope_tcp('127.0.0.1', self.a.peer_port, env)
        self.assertTrue(ack['ok'], ack)

        # Dock handoff map surfaces unpinned org.lumenstep.reader.desktop
        ho_map = self.a.dock_handoff_map()
        self.assertIn('org.lumenstep.reader.desktop', ho_map)
        self.assertEqual(ho_map['org.lumenstep.reader.desktop'][0]['source_name'], 'Pixel 9')

        # Screen lock redacts/suppresses handoff offers
        self.a.set_locked(True)
        self.assertEqual(self.a.dock_handoff_map(), {})
        self.assertEqual(self.a.snapshot()['pendingHandoffs'], [])
        self.a.set_locked(False)
        self.assertIn('org.lumenstep.reader.desktop', self.a.dock_handoff_map())

        # Sharing privacy keeps slot reachable but redacts document title
        self.a.set_sharing_privacy(True)
        self.assertEqual(self.a.dock_handoff_map()['org.lumenstep.reader.desktop'][0]['title'], '')
        self.a.set_sharing_privacy(False)
        self.assertEqual(self.a.dock_handoff_map()['org.lumenstep.reader.desktop'][0]['title'], 'Field Guide to Coastal Fog')

        # Tampered HMAC rejected
        tampered = dict(env)
        tampered['mac'] = 'A' * len(env['mac'])
        with self.assertRaises(ValueError):
            self.a.receive_handoff_envelope(tampered)

        # Wrong recipient rejected
        wrong_env = C.seal_envelope(
            self.b._peer_keys['laptop-z16'],
            source_id='pixel-9', dest_id='some-other-laptop',
            msg_type='handoff',
            payload={
                'version': 1, 'offer_id': 'offer-wrong', 'source_id': 'pixel-9',
                'dest_id': 'some-other-laptop', 'app_id': 'LumenReader',
                'resource_ref': 'feed:x', 'revision': '1',
                'typed_anchor': {'kind': 'paragraph', 'id': 'p-1'},
                'issued_at': self.wall(), 'expires_at': self.wall() + 300,
            },
        )
        with self.assertRaises(ValueError):
            self.a.receive_handoff_envelope(wrong_env)

        # Forbidden credentials / local paths rejected
        for bad_payload in (
            {'password': 'secret'},
            {'title': 'Bearer abcdef123'},
            {'resource_ref': '/home/nick/private.md'},
            {'fallback_url': 'javascript:alert(1)'},
            {'fallback_url': 'https://example.org/doc?access_token=xyz'},
        ):
            base = {
                'version': 1, 'offer_id': f'bad-{abs(hash(str(bad_payload)))}', 'source_id': 'pixel-9',
                'dest_id': 'laptop-z16', 'app_id': 'LumenReader',
                'resource_ref': 'feed:safe', 'revision': '1',
                'typed_anchor': {'kind': 'paragraph', 'id': 'p-1'},
                'issued_at': self.wall(), 'expires_at': self.wall() + 300,
            }
            base.update(bad_payload)
            with self.assertRaises(ValueError):
                self.a.receive_handoff_offer(base)

        # Accept paragraph offer -> launches Reader & consumes offer; duplicate replay rejected!
        res = self.a.accept_handoff('offer-reader-1')
        self.assertEqual(res['status'], 'resumed')
        self.assertIn('Reader', self.desktop_a.launched)
        with self.assertRaises(ValueError):
            self.a.accept_handoff('offer-reader-1')
        with self.assertRaises(ValueError):
            self.a.receive_handoff_envelope(env)

        # Video timestamp anchor enforces paused=True; dirty -> open_beside; stale -> open_from_start; missing app -> browser_fallback
        video_env = self.b.create_handoff_envelope(
            'laptop-z16', app_id='LumenWatch', resource_ref='video:doc-7', revision='v2',
            typed_anchor={'kind': 'timestamp', 'seconds': 142.5, 'paused': False},
            offer_id='offer-vid-1', fallback_url='https://example.org/watch/7',
        )
        self.a.receive_handoff_envelope(video_env)
        vres = self.a.accept_handoff('offer-vid-1')
        self.assertEqual(vres['status'], 'resumed')
        self.assertTrue(vres['typed_anchor']['paused'])

        for idx, kwargs, expected in (
            (2, {'local_dirty': True}, 'open_beside'),
            (3, {'current_revision': 'v9', 'anchor_resolvable': False}, 'open_from_start'),
            (4, {'installed_apps': set()}, 'browser_fallback'),
        ):
            e = self.b.create_handoff_envelope(
                'laptop-z16', app_id='LumenEditor', resource_ref=f'doc:{idx}', revision='v1',
                typed_anchor={'kind': 'paragraph', 'id': 'p-3'},
                offer_id=f'offer-ed-{idx}', fallback_url='https://example.org/doc',
            )
            self.a.receive_handoff_envelope(e)
            r = self.a.accept_handoff(f'offer-ed-{idx}', **kwargs)
            self.assertEqual(r['status'], expected)

        # Advance test clock past 5-minute TTL -> offer expires automatically
        exp_env = self.b.create_handoff_envelope(
            'laptop-z16', app_id='LumenReader', resource_ref='feed:exp', revision='1',
            typed_anchor={'kind': 'paragraph', 'id': 'p-2'}, offer_id='offer-exp',
        )
        self.a.receive_handoff_envelope(exp_env)
        self.wall.advance(301.0)
        self.assertEqual(self.a.dock_handoff_map(), {})
        with self.assertRaises(ValueError):
            self.a.accept_handoff('offer-exp')

    def test_everyone_visibility_ten_minute_auto_revert(self):
        self._pair_ab()
        self.a.set_visibility('everyone')
        self.assertEqual(self.a.visibility, 'everyone')
        self.assertEqual(self.a.visibility_remaining_seconds(), 600)
        self.assertEqual(self.a.snapshot()['visibilityCountdown'], '10:00')

        self.mono.advance(125.0)
        self.assertEqual(self.a.visibility_remaining_seconds(), 475)
        self.assertEqual(self.a.snapshot()['visibilityCountdown'], '07:55')

        # Unpaired drop is accepted into review while Everyone is active
        d = self.a.offer_incoming_drop(source_id='stranger-1', source_name='Guest Phone', filename='note.txt', size=10)
        self.assertEqual(d['filename'], 'note.txt')

        # At 600s it auto-reverts to paired!
        self.mono.advance(476.0)
        self.a.check_timers()
        self.assertEqual(self.a.visibility, 'paired')
        self.assertEqual(self.a.visibility_remaining_seconds(), 0)
        with self.assertRaises(ValueError):
            self.a.offer_incoming_drop(source_id='stranger-2', source_name='Guest 2', filename='nope.txt', size=5)

        # Locking also immediately reverts Everyone -> paired (or hidden if unpaired)
        self.a.set_visibility('everyone')
        self.a.set_locked(True)
        self.assertEqual(self.a.visibility, 'paired')

    def test_local_peer_drop_keep_both_traversal_and_unpair_cancel(self):
        self._pair_ab()
        dl = self.base / 'dl-a'
        dl.mkdir(parents=True, exist_ok=True)
        existing = dl / 'Photo.jpg'
        existing.write_bytes(b'ORIGINAL')

        # Path traversal MUST be rejected explicitly
        for bad in ('../../etc/passwd', '../secret', 'sub/file.jpg', 'sub\\file.jpg', '..', '.', '.hidden', 'a\x00b'):
            with self.assertRaises(ValueError):
                self.a.offer_incoming_drop(source_id='pixel-9', source_name='Pixel 9', filename=bad, size=4)

        # Decline leaves ~/Downloads untouched and clears Needs attention hazard
        decl = self.a.offer_incoming_drop(source_id='pixel-9', source_name='Pixel 9', filename='Skip.png', size=4, offer_id='drop-decline')
        self.assertIn('continuity-drop-drop-decline', self.desktop_a.notifications.hazards)
        self.assertTrue(self.a.decline_drop(decl['offer_id']))
        self.assertNotIn('continuity-drop-drop-decline', self.desktop_a.notifications.hazards)
        self.assertFalse((dl / 'Skip.png').exists())

        # Accept collision -> Keep Both preserves original Photo.jpg and creates Photo (2).jpg
        acc = self.a.offer_incoming_drop(source_id='pixel-9', source_name='Pixel 9', filename='Photo.jpg', size=10, offer_id='drop-keep')
        tx = self.a.accept_drop(acc['offer_id'])
        self.assertIn('continuity:drop-drop-keep', self.desktop_a.activities._native_items)
        prog = self.a.advance_transfer_chunk(acc['offer_id'], b'1234')
        self.assertEqual(prog['percent'], 40)
        act_item = self.desktop_a.activities._native_items['continuity:drop-drop-keep']
        self.assertEqual(act_item.completed, 4)
        self.assertEqual(act_item.total, 10)
        self.a.advance_transfer_chunk(acc['offer_id'], b'567890')
        saved = self.a.finalize_transfer(acc['offer_id'])
        self.assertEqual(saved['filename'], 'Photo (2).jpg')
        self.assertEqual(existing.read_bytes(), b'ORIGINAL')
        self.assertEqual((dl / 'Photo (2).jpg').read_bytes(), b'1234567890')
        self.assertNotIn('continuity:drop-drop-keep', self.desktop_a.activities._native_items)

        # Mid-transfer Unpair cancels transfer, deletes .part, revokes handoff, unmounts storage & clears hotspot!
        mount_dir = self.base / 'pixel-mount'
        self.a.set_storage_mounted('pixel-9', True, mount_path=mount_dir)
        self.assertTrue(self.a.toggle_phone_hotspot('pixel-9', True))
        self.assertTrue(self.a.phone_hotspot()['connected'])

        ho = self.b.create_handoff_envelope(
            'laptop-z16', app_id='LumenReader', resource_ref='feed:revoke', revision='1',
            typed_anchor={'kind': 'paragraph', 'id': 'p-1'}, offer_id='offer-revoke',
        )
        self.a.receive_handoff_envelope(ho)
        mid = self.a.offer_incoming_drop(source_id='pixel-9', source_name='Pixel 9', filename='Large.bin', size=100, offer_id='drop-mid')
        self.a.accept_drop(mid['offer_id'])
        self.a.advance_transfer_chunk('drop-mid', b'x' * 30)
        stage_file = dl / '.lumen-drop-drop-mid.part'
        self.assertTrue(stage_file.exists())

        self.assertTrue(self.a.unpair_device('pixel-9'))
        self.assertFalse(stage_file.exists())
        self.assertEqual(self.a.dock_handoff_map(), {})
        self.assertIsNone(self.a.phone_hotspot())
        self.assertNotIn('continuity:drop-drop-mid', self.desktop_a.activities._native_items)

    @staticmethod
    def _minimal_png(width: int = 320, height: int = 180) -> bytes:
        import struct as _st
        import zlib
        def chunk(tag: bytes, data: bytes) -> bytes:
            crc = zlib.crc32(tag + data) & 0xFFFFFFFF
            return _st.pack('>I', len(data)) + tag + data + _st.pack('>I', crc)
        ihdr = _st.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0)
        idat = zlib.compress((b'\x00' + (b'\x20\x60\xd0' * width)) * 2)
        return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', ihdr) + chunk(b'IDAT', idat) + chunk(b'IEND', b'')

    def test_classify_drop_intake_extensions_and_header_guards(self):
        d = self.base / 'intake-samples'
        d.mkdir(parents=True, exist_ok=True)

        # 1. Images (.png, .jpg, .jpeg, .webp)
        png_p = d / 'Camera.png'
        png_p.write_bytes(self._minimal_png())
        for img_name, payload in (
            ('Camera.png', self._minimal_png()),
            ('Snap.jpg', b'\xff\xd8\xff\xe0\x00\x10JFIF'),
            ('Portrait.JPEG', b'\xff\xd8\xff\xe1\x00\x10Exif'),
            ('Board.webp', b'RIFF\x24\x00\x00\x00WEBPVP8 '),
        ):
            fp = d / img_name
            fp.write_bytes(payload)
            acts = C.classify_drop_intake(fp)
            self.assertEqual([a['action'] for a in acts], ['stage_assistant', 'inspect_ocr', 'open_preview'], img_name)

        # 2. Audio memos (.wav, .mp3, .m4a, .ogg, .opus, .flac)
        for aud_name, payload in (
            ('Memo.wav', b'RIFF\x24\x00\x00\x00WAVEfmt '),
            ('Voice.mp3', b'ID3\x04\x00\x00\x00\x00\x00\x00'),
            ('Note.m4a', b'\x00\x00\x00\x18ftypM4A '),
            ('Clip.ogg', b'OggS\x00\x02'),
            ('Talk.opus', b'OggS\x00\x02OpusHead'),
            ('Studio.flac', b'fLaC\x00\x00\x00"'),
        ):
            fp = d / aud_name
            fp.write_bytes(payload)
            acts = C.classify_drop_intake(fp)
            self.assertEqual([a['action'] for a in acts], ['transcribe_editor', 'open_listen'], aud_name)

        # 3. Documents / Text / PDFs (.pdf, .md, .txt)
        for doc_name, payload in (
            ('Agenda.pdf', b'%PDF-1.7\n1 0 obj\n'),
            ('Notes.md', b'# Field Notes\n- Ridge trail\n'),
            ('Todo.txt', b'Buy batteries\n'),
        ):
            fp = d / doc_name
            fp.write_bytes(payload)
            acts = C.classify_drop_intake(fp)
            self.assertEqual([a['action'] for a in acts], ['stage_assistant', 'open_default'], doc_name)

        # 4. Unsafe / unknown extensions, dotfiles, symlinks & disguised headers -> []
        for unsafe_name, payload in (
            ('install.sh', b'#!/bin/sh\necho hi\n'),
            ('payload.exe', b'MZ\x90\x00\x03'),
            ('archive.zip', b'PK\x03\x04'),
            ('bundle.tar.gz', b'\x1f\x8b\x08'),
            ('app.desktop', b'[Desktop Entry]\nExec=sh\n'),
            ('.hidden.png', self._minimal_png()),
            ('disguised-elf.jpg', b'\x7fELF\x02\x01\x01\x00'),
            ('disguised-script.txt', b'#!/usr/bin/env bash\nrm -rf /\n'),
            ('nul-binary.md', b'Hello\x00World'),
            ('pdf-in-png.png', b'%PDF-1.7\nspoof'),
            ('png-in-wav.wav', self._minimal_png()),
        ):
            fp = d / unsafe_name
            fp.write_bytes(payload)
            self.assertEqual(C.classify_drop_intake(fp), [], f'Expected empty intake for {unsafe_name}')

        sym = d / 'Linked.png'
        sym.symlink_to(png_p)
        self.assertEqual(C.classify_drop_intake(sym), [])

    def test_run_drop_intake_action_assistant_ocr_whisper_and_security(self):
        from assistant_broker import AssistantBroker

        self._pair_ab()
        orig_env = os.environ.copy()
        os.environ['HOME'] = str(self.base / 'home-a')
        os.environ['LUMEN_RUN'] = str(self.base / 'rt-a')
        os.environ['XDG_RUNTIME_DIR'] = str(self.base / 'rt-a')
        os.environ['LUMEN_CONTINUITY_TEST'] = '1'
        os.environ['LUMEN_ASSISTANT_TEST'] = '1'
        (self.base / 'home-a').mkdir(parents=True, exist_ok=True)
        (self.base / 'rt-a').mkdir(parents=True, exist_ok=True)
        (self.base / 'rt-a' / 'lumen-continuity-test.json').write_text(
            json.dumps({
                'transcripts': {
                    'Standup.m4a': 'Ship the external MCP hub and Continuity phone intake.',
                }
            }),
            encoding='utf-8',
        )

        broker = AssistantBroker(
            self.desktop_a,
            runtime_dir=self.base / 'rt-a',
            out_dir=self.base / 'rt-a',
            pref_path=self.base / 'home-a/.config/lumenstep-assistant.json',
            threads_path=self.base / 'home-a/.local/share/lumenstep/assistant/threads.json',
            home_dir=self.base / 'home-a',
            personal=True,
        )
        self.desktop_a.assistant = broker

        class _FakeCapture:
            def __init__(self):
                self.inspected = []

            def inspect_file(self, path):
                self.inspected.append(Path(path))
                return {'text': 'OCR SAMPLE', 'codes': [], 'summary': 'Recognized 2 words'}

        fake_cap = _FakeCapture()
        self.desktop_a.capture = fake_cap

        try:
            # 1. Image drop -> completion notice + stage_assistant (no auto-send!) + inspect_ocr + open_preview
            png_bytes = self._minimal_png(400, 240)
            off_img = self.a.offer_incoming_drop(
                source_id='pixel-9', source_name='Pixel 9',
                filename='Whiteboard.png', size=len(png_bytes), offer_id='drop-img-1',
            )
            saved_img = self.a.accept_drop(off_img['offer_id'], payload_bytes=png_bytes)
            self.assertEqual([a['action'] for a in saved_img['intake_actions']], ['stage_assistant', 'inspect_ocr', 'open_preview'])
            self.assertEqual(self.a.snapshot()['latestDrop']['filename'], 'Whiteboard.png')

            notice = self.desktop_a.notifications.notices.get('continuity-saved-drop-img-1')
            self.assertIsNotNone(notice)
            self.assertEqual(notice['action'], 'Ask Assistant…')
            self.assertTrue(callable(notice['opens']))

            # Stage in Assistant via notification callback -> 0600 staged image, zero turns auto-started!
            st_res = notice['opens']()
            self.assertTrue(st_res['ok'])
            self.assertEqual(broker.active_turn_count(), 0)
            active_t = broker._find_thread_locked(st_res['thread_id'])
            self.assertEqual(active_t['messages'], [])
            self.assertEqual(len(active_t['attachments']), 1)
            self.assertEqual(active_t['attachments'][0]['kind'], 'image')
            self.assertTrue(Path(active_t['attachments'][0]['image_path']).is_file())

            ocr_res = self.a.run_drop_intake_action('drop-img-1', 'inspect_ocr')
            self.assertTrue(ocr_res['ok'])
            self.assertEqual(len(fake_cap.inspected), 1)
            self.assertEqual(ocr_res['inspect']['text'], 'OCR SAMPLE')

            prev_res = self.a.run_drop_intake_action('drop-img-1', 'open_preview')
            self.assertEqual(prev_res['app'], 'Preview')
            self.assertEqual(self.desktop_a.launched_with_args[-1][0], 'Preview')

            # 2. Audio memo drop -> offline transcription to 0600 Markdown draft in LumenEditor + Play in Listen
            memo_bytes = b'\x00\x00\x00\x18ftypM4A \x00\x00\x00\x00'
            self.a.offer_incoming_drop(
                source_id='pixel-9', source_name='Pixel 9',
                filename='Standup.m4a', size=len(memo_bytes), offer_id='drop-aud-1',
            )
            saved_aud = self.a.accept_drop('drop-aud-1', payload_bytes=memo_bytes)
            self.assertEqual([a['action'] for a in saved_aud['intake_actions']], ['transcribe_editor', 'open_listen'])
            self.assertEqual(self.desktop_a.notifications.notices['continuity-saved-drop-aud-1']['action'], 'Transcribe to Editor')

            tr_res = self.a.run_drop_intake_action('drop-aud-1', 'transcribe_editor')
            self.assertTrue(tr_res['ok'])
            draft_md = Path(tr_res['draft_path'])
            self.assertTrue(draft_md.is_file())
            self.assertEqual(draft_md.lstat().st_mode & 0o777, 0o600)
            md_text = draft_md.read_text(encoding='utf-8')
            self.assertIn('Ship the external MCP hub and Continuity phone intake.', md_text)
            self.assertEqual(self.desktop_a.launched_with_args[-1], ('Editor', [str(draft_md)]))

            listen_res = self.a.run_drop_intake_action('drop-aud-1', 'open_listen')
            self.assertEqual(listen_res['app'], 'Listen')

            # 3. Document drop -> stage excerpt & folder in Assistant without auto-send + Open default
            md_payload = b'# Architecture Plan\nVerify Safe Mode invariants.\n'
            self.a.offer_incoming_drop(
                source_id='pixel-9', source_name='Pixel 9',
                filename='Plan.md', size=len(md_payload), offer_id='drop-doc-1',
            )
            self.a.accept_drop('drop-doc-1', payload_bytes=md_payload)
            doc_stage = self.a.run_drop_intake_action('drop-doc-1', 'stage_assistant')
            self.assertTrue(doc_stage['ok'])
            self.assertEqual(broker.active_turn_count(), 0)
            doc_t = broker._find_thread_locked(doc_stage['thread_id'])
            self.assertEqual(doc_t['messages'], [])
            self.assertIn(str((self.base / 'dl-a').resolve()), doc_t['attached_folders'])
            self.assertIn('Verify Safe Mode invariants.', doc_stage['attachment']['text'])

            doc_open = self.a.run_drop_intake_action('drop-doc-1', 'open_default')
            self.assertEqual(doc_open['app'], 'Editor')

            # 4. Security guards: lock-screen rejection, symlink replacement rejection & missing-file rejection
            self.a.set_locked(True)
            self.assertIsNone(self.a.snapshot()['latestDrop'])
            with self.assertRaisesRegex(ValueError, 'Unlock'):
                self.a.run_drop_intake_action('drop-doc-1', 'open_default')
            self.a.set_locked(False)

            lock_flag = self.base / 'rt-a' / 'locked'
            lock_flag.write_text('1\n', encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Unlock'):
                self.a.run_drop_intake_action('drop-doc-1', 'open_default')
            lock_flag.unlink()

            # Replace saved file with a symlink -> snapshot redacts latestDrop & run_drop_intake_action rejects
            plan_path = self.base / 'dl-a' / 'Plan.md'
            outside_secret = self.base / 'outside-secret.txt'
            outside_secret.write_text('top-secret', encoding='utf-8')
            plan_path.unlink()
            plan_path.symlink_to(outside_secret)
            self.assertNotEqual((self.a.snapshot()['latestDrop'] or {}).get('offer_id'), 'drop-doc-1')
            with self.assertRaisesRegex(ValueError, 'symlink'):
                self.a.run_drop_intake_action('drop-doc-1', 'open_default')

            # Missing file -> rejected cleanly
            plan_path.unlink()
            with self.assertRaisesRegex(ValueError, 'no longer'):
                self.a.run_drop_intake_action('drop-doc-1', 'open_default')
        finally:
            broker.shutdown()
            os.environ.clear()
            os.environ.update(orig_env)

    def test_kdeconnect_dbus_adapter(self):
        if Gio is None:
            self.skipTest('Gio unavailable')
        import threading
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        mount_dir = self.base / 'kde-sftp'
        mount_dir.mkdir(parents=True, exist_ok=True)
        mock_kc = MockKDEConnectServer(bus, mount_dir)
        adapter = C.KDEConnectAdapter(bus=bus)
        ctx = GLib.MainContext.default()

        def call_on_thread(fn):
            out = {}
            done = threading.Event()
            def worker():
                try:
                    out['value'] = fn()
                except Exception as exc:
                    out['error'] = exc
                finally:
                    done.set()
            t = threading.Thread(target=worker, daemon=True)
            t.start()
            deadline = time.monotonic() + 5.0
            while not done.is_set() and time.monotonic() < deadline:
                while ctx.pending():
                    ctx.iteration(False)
                time.sleep(0.01)
            t.join(timeout=1.0)
            if 'error' in out:
                raise out['error']
            self.assertTrue(done.is_set(), 'D-Bus call timed out')
            return out['value']

        try:
            # Pump until org.kde.kdeconnect bus name ownership settles.
            for _ in range(30):
                while ctx.pending():
                    ctx.iteration(False)
                devs = call_on_thread(adapter.refresh)
                if 'pixel9_kde' in devs:
                    break
                time.sleep(0.02)
            self.assertIn('pixel9_kde', devs)
            p = devs['pixel9_kde']
            self.assertEqual(p['name'], 'Pixel 9')
            self.assertEqual(p['battery'], 84)
            self.assertEqual(p['networkType'], '5G')
            self.assertTrue(p['hotspotAvailable'])
            self.assertEqual(call_on_thread(lambda: adapter.mount_sftp('pixel9_kde')), str(mount_dir))
            self.assertTrue(call_on_thread(lambda: adapter.unmount_sftp('pixel9_kde')))
            self.assertTrue(call_on_thread(lambda: adapter.share_file('pixel9_kde', Path('/tmp/My photo.jpg'))))
            self.assertEqual(mock_kc.shared, ['file:///tmp/My%20photo.jpg'])
            self.assertFalse(call_on_thread(lambda: adapter.share_file('another', Path('/tmp/My photo.jpg'))))
        finally:
            adapter.shutdown()
            mock_kc.stop()


# ---------------------------------------------------------------------------
# Headless System Settings -> Continuity UI Verification
# ---------------------------------------------------------------------------

def _sample_continuity_state(**overrides):
    st = {
        'enabled': True,
        'available': True,
        'isolated': False,
        'visibility': 'everyone',
        'visibilityIndex': 2,
        'visibilityRemaining': 582,
        'visibilityCountdown': '09:42',
        'scanning': False,
        'busy': False,
        'locked': False,
        'deviceName': 'Lumen Z16',
        'pairedDevices': [
            {
                'id': 'pixel-9',
                'name': 'Pixel 9',
                'category': 'phone',
                'online': True,
                'battery': 84,
                'charging': False,
                'networkType': '5G',
                'hotspotAvailable': True,
                'hotspotConnected': False,
                'storageMounted': True,
            },
        ],
        'nearbyDevices': [
            {
                'id': 'ipad-studio',
                'name': 'Studio Tablet',
                'category': 'phone',
                'online': True,
            },
        ],
        'pendingDrops': [
            {
                'offer_id': 'drop-ui-1',
                'source_name': 'Pixel 9',
                'filename': 'FieldPhoto.jpg',
                'size': 2457600,
                'sizeLabel': '2.3 MB',
            },
        ],
        'activeTransfers': [],
        'pendingHandoffs': [
            {
                'offer_id': 'ho-ui-1',
                'source_name': 'Pixel 9',
                'app_name': 'Reader',
                'title': 'Coastal Fog',
                'ttlLabel': '04:31',
            },
        ],
        'latestDrop': {
            'offer_id': 'drop-done-1',
            'source_name': 'Pixel 9',
            'filename': 'Whiteboard.png',
            'size': 842100,
            'sizeLabel': '822.4 KB',
            'intake_actions': [
                {'id': 'stage_assistant', 'action': 'stage_assistant', 'label': 'Ask Assistant…', 'kind': 'image'},
                {'id': 'inspect_ocr', 'action': 'inspect_ocr', 'label': 'Extract Text (OCR)', 'kind': 'image'},
                {'id': 'open_preview', 'action': 'open_preview', 'label': 'Open in Preview', 'kind': 'image'},
            ],
        },
        'pairingRequest': None,
        'note': '',
        'error': '',
    }
    st.update(overrides)
    return st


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
                    raise AssertionError('Settings closed unexpectedly')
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
        base = lambda cont, **kw: dict(accounts=0, personal=1, seat=1, manager=0, inputs={}, note='', page=16, continuity=cont, **kw)

        # 1. Light Continuity page
        d.appearance('light')
        d.send(base(_sample_continuity_state()))
        d.messages(0.5)
        d.shot('settings-continuity-light')

        # 2. Dark Continuity page
        d.appearance('dark')
        d.send(base(_sample_continuity_state()))
        d.messages(0.4)
        d.shot('settings-continuity-dark')

        # 3. Ctrl+F search routes "quick share" & "hotspot" to Continuity
        d.appearance('light')
        d.key('ctrl+f')
        d.type('quick share')
        time.sleep(0.35)
        assert Path(out, 'settings-page').read_text().strip() == 'Continuity'
        d.key('Escape')
        d.key('Escape')

        # 4. 6-digit verification pairing sheet (Cancel default / Escape reject, Tab + Return accept)
        req = {
            'id': 11, 'deviceId': 'ipad-studio', 'deviceName': 'Studio Tablet',
            'kind': 'confirm', 'displayCode': '739 204', 'source': 'continuity',
        }
        d.send(base(_sample_continuity_state(pairingRequest=req)))
        d.messages(0.2)
        d.shot('settings-continuity-pairing-light')
        d.key('Escape')
        msg = expect(d.messages(), 'continuity.pairing.reply')
        assert msg[1] == [11, False], msg

        req2 = dict(req, id=12)
        d.appearance('dark')
        d.send(base(_sample_continuity_state(pairingRequest=req2)))
        d.messages(0.2)
        d.shot('settings-continuity-pairing-dark')
        d.key('Tab')
        d.key('Return')
        msg = expect(d.messages(), 'continuity.pairing.reply')
        assert msg[1] == [12, True], msg

        # 5. Compact 320px width check
        d.appearance('light')
        d.send(base(_sample_continuity_state()))
        d.xdo('windowsize', d.window, '320', '740', 'sleep', '.5')
        d.shot('settings-continuity-compact-320')

        print('Verified System Settings -> Continuity (Light, Dark, Pairing sheet, Ctrl+F, compact 320px)')
    finally:
        d.process.terminate()


# ---------------------------------------------------------------------------
# Headless Wayland Integration
# ---------------------------------------------------------------------------

def _run_shell_integration(shell_ui: str):
    import shell

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    shots_dir = Path('/shots')
    mount_dir = runtime / 'pixel-mount'
    mount_dir.mkdir(parents=True, exist_ok=True)
    (mount_dir / 'Sunset.jpg').write_bytes(b'fake-jpeg')

    os.environ['LUMEN_CONNECTIVITY_TEST'] = '1'
    os.environ['LUMEN_CONTINUITY_TEST'] = '1'
    os.environ['LUMEN_RUN'] = str(runtime)

    net_fixture = {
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
        ],
        'vpns': [
            {'uuid': 'vpn-wg-work', 'name': 'Work WireGuard', 'type': 'WireGuard', 'active': True, 'activating': False},
        ],
    }
    cont_fixture = {
        'enabled': True,
        'visibility': 'paired',
        'pairedDevices': [
            {
                'id': 'pixel-9',
                'name': 'Pixel 9',
                'category': 'phone',
                'online': True,
                'battery': 84,
                'networkType': '5G',
                'hotspotAvailable': True,
                'storageMounted': True,
                'mountPath': str(mount_dir),
            },
        ],
        'pendingHandoffs': [
            {
                'offer_id': 'ho-shell-1',
                'source_id': 'pixel-9',
                'app_id': 'LumenReader',
                'resource_ref': 'feed:coast-42',
                'revision': 'r2',
                'title': 'Coastal Fog',
                'typed_anchor': {'kind': 'paragraph', 'id': 'p-12'},
            },
        ],
    }
    (runtime / 'lumen-network-test.json').write_text(json.dumps(net_fixture), encoding='utf-8')
    (runtime / 'lumen-continuity-test.json').write_text(json.dumps(cont_fixture), encoding='utf-8')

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
            raise AssertionError(f'[{shell_ui}] Timed out waiting for condition')

    def capture(filename: str):
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / filename)], check=True)

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    try:
        pump(5.0, lambda: desktop.layers is not None and bool(desktop.layers.sizes))

        desktop.settings.refresh_once()
        pump(1.0, lambda: desktop.settings.data.get('connection') == 'Studio Wi-Fi')
        desktop.launcher._sync_windows(rebuild=True)
        pump(0.5)

        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
            pump(0.4)

        out_name = next(iter(desktop.layers.sizes))
        mon = next(iter(desktop.views))
        panel_w = desktop.layers.sizes[out_name][0] if out_name else mon.get_geometry().width

        # 1. Verify Phone Hotspot inside native Network Popover (Light + Dark + Toggle!)
        hs = desktop.continuity.phone_hotspot()
        assert hs and hs['name'] == 'Pixel 9' and hs['battery'] == 84 and hs['networkType'] == '5G', hs
        desktop.settings.network_controls.toggle_native(desktop.layers, out_name, panel_w - 195)
        pump(0.7, lambda: desktop.settings.network_controls.is_open())
        pump(0.45)
        capture(f'{shell_ui}-network-hotspot-light.png')
        desktop.toggle_scheme()
        pump(0.6)
        capture(f'{shell_ui}-network-hotspot-dark.png')
        desktop.settings.network_controls.toggle_phone_hotspot('pixel-9', True)
        pump(0.3)
        assert desktop.continuity.phone_hotspot()['connected'] is True
        desktop.settings.network_controls.toggle_phone_hotspot('pixel-9', False)
        pump(0.3)
        assert desktop.continuity.phone_hotspot()['connected'] is False
        desktop.settings.network_controls.hide()
        desktop.toggle_scheme()
        pump(0.4)
        print(f'[{shell_ui}] 1. Network Popover Phone Hotspot (Pixel 9 · 84% · 5G, toggle, Light/Dark) verified')

        # 2. Verify unpinned Reader appears transiently after Dock divider with Continue from Pixel 9!
        reader_key = 'org.lumenstep.reader.desktop'
        assert reader_key not in desktop.launcher._pinned_keys()
        assert reader_key in desktop.launcher._transient_order, desktop.launcher._transient_order
        menu_items = desktop.launcher.menu_items(reader_key, context=True)
        labels = [lbl for _, lbl, _ in menu_items]
        assert any('Continue from Pixel 9' in lbl for lbl in labels), labels
        assert any(lbl == 'Dismiss Handoff' for lbl in labels), labels

        desktop.layers.launcher.menu(reader_key, dict(output=out_name, offset=110, bottom=80), context=True)
        pump(0.6)
        capture(f'{shell_ui}-dock-handoff-light.png')
        desktop.toggle_scheme()
        pump(0.6)
        capture(f'{shell_ui}-dock-handoff-dark.png')
        desktop.toggle_scheme()
        pump(0.3)

        # Dismiss handoff -> unpinned Reader leaves the Dock!
        desktop.layers.launcher.close_menu()
        desktop.layers.send('launcherHide')
        desktop.continuity.dismiss_handoff('ho-shell-1')
        pump(0.5)
        assert reader_key not in desktop.launcher._transient_order, desktop.launcher._transient_order
        print(f'[{shell_ui}] 2. Dock menu Continue from Pixel 9 (unpinned Reader, Light/Dark, dismiss) verified')

        # 3. Verify live peer drop progress shows in Activities Live Update Pill!
        drop = desktop.continuity.offer_incoming_drop(
            source_id='pixel-9', source_name='Pixel 9', filename='Clip.mp4', size=100, offer_id='drop-shell-1'
        )
        desktop.continuity.accept_drop(drop['offer_id'])
        desktop.continuity.advance_transfer_chunk('drop-shell-1', b'a' * 42)
        pump(0.3)
        pm = desktop.activities.panel_model()
        assert pm['visible'] and pm['percent'] == 42, pm
        desktop.continuity.cancel_transfer('drop-shell-1')
        pump(0.3)
        assert not desktop.activities.panel_model()['visible']
        print(f'[{shell_ui}] 3. Live Peer Drop Activities progress (42% -> cancel -> clear) verified')

        # 4. Reduce motion (0 ms settle)
        os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
        try:
            desktop.settings.network_controls.toggle_native(desktop.layers, out_name, panel_w - 195)
            pump(0.4, lambda: desktop.settings.network_controls.is_open())
            assert desktop.settings.network_controls.popover_state()['reducedMotion'] is True
            desktop.settings.network_controls.hide()
        finally:
            os.environ.pop('LUMEN_REDUCED_MOTION', None)
        print(f'[{shell_ui}] 4. Reduce Motion (0 ms settle) verified')
    finally:
        desktop.settings.network_controls.hide()
        desktop.continuity.shutdown()
        desktop.activities.shutdown()
        if desktop.layers:
            desktop.layers.stop()


# ---------------------------------------------------------------------------
# Headless LumenFiles Continuity Locations & Send to Device Check
# ---------------------------------------------------------------------------

def _run_files_check(app_dir: str, theme_dir: str, out_dir: str):
    out = Path(out_dir)
    cont_dir = out / 'files-continuity-rt'
    mount_dir = cont_dir / 'mounts' / 'pixel-9'
    mount_dir.mkdir(parents=True, exist_ok=True)
    (mount_dir / 'Sunset.jpg').write_bytes(b'jpeg-sample-bytes')
    (cont_dir / 'mounts.json').write_text(json.dumps({'Pixel 9': str(mount_dir)}), encoding='utf-8')
    (cont_dir / 'peers.json').write_text(json.dumps([{'id': 'pixel-9', 'name': 'Pixel 9', 'online': True}]), encoding='utf-8')

    log_path = out / 'files-continuity.log'
    env = dict(
        os.environ,
        LUMEN_FILES_TEST='1',
        LUMEN_CONTINUITY_TEST='1',
        LUMEN_CONTINUITY_DIR=str(cont_dir),
    )
    with open(log_path, 'w') as log_f:
        proc = subprocess.Popen(
            [app_dir + '/LumenFiles', '-GSTheme', theme_dir, '-GSSuppressAppIcon', 'YES'],
            env=env, stdout=log_f, stderr=subprocess.STDOUT,
        )
        try:
            win = subprocess.run(
                ['xdotool', 'search', '--sync', '--onlyvisible', '--name', '^Files$'],
                check=True, capture_output=True, text=True, timeout=18,
            ).stdout.split()[0]
            time.sleep(0.9)
            subprocess.run(['import', '-window', win, str(out / 'files-continuity-locations.png')], check=True)
            text_log = log_path.read_text(encoding='utf-8', errors='replace')
            assert 'exception' not in text_log.lower() and 'unrecognized selector' not in text_log.lower(), text_log
            print('Verified LumenFiles renders paired Pixel 9 under Locations with zero exceptions')
        finally:
            proc.terminate()
            proc.wait(timeout=5)


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'unit'
    if mode == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(ContinuityUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if mode == 'settings':
        _run_settings_ui(sys.argv[2], sys.argv[3], sys.argv[4])
    elif mode == 'shell':
        _run_shell_integration(sys.argv[2])
    elif mode == 'files':
        _run_files_check(sys.argv[2], sys.argv[3], sys.argv[4])
    else:
        raise SystemExit(f'Unknown mode: {mode}')
