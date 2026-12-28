# SPDX-License-Identifier: GPL-2.0-or-later
"""Continuity against a stand-in for KDE Connect, then Settings, the shell and Files. Never a real phone."""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit'], ['kdeconnectd']))

import continuity as C
from gi.repository import Gio, GLib

DEVICE_XML = """<node><interface name="org.kde.kdeconnect.device">
  <property name="name" type="s" access="read"/><property name="type" type="s" access="read"/>
  <property name="isPaired" type="b" access="read"/><property name="isReachable" type="b" access="read"/>
  <property name="isPairRequested" type="b" access="read"/><property name="isPairRequestedByPeer" type="b" access="read"/>
  <property name="verificationKey" type="s" access="read"/>
  <method name="requestPairing"/><method name="acceptPairing"/><method name="cancelPairing"/><method name="unpair"/>
</interface></node>"""
BATTERY_XML = """<node><interface name="org.kde.kdeconnect.device.battery">
  <property name="charge" type="i" access="read"/><property name="isCharging" type="b" access="read"/>
</interface></node>"""
NETWORK_XML = """<node><interface name="org.kde.kdeconnect.device.connectivity_report">
  <property name="cellularNetworkType" type="s" access="read"/>
</interface></node>"""
SFTP_XML = """<node><interface name="org.kde.kdeconnect.device.sftp">
  <method name="isMounted"><arg type="b" direction="out"/></method>
  <method name="mountPoint"><arg type="s" direction="out"/></method>
  <method name="mountAndWait"><arg type="b" direction="out"/></method>
  <method name="unmount"/>
</interface></node>"""
SHARE_XML = """<node><interface name="org.kde.kdeconnect.device.share">
  <method name="shareUrls"><arg name="urls" type="as" direction="in"/></method>
</interface></node>"""
DAEMON_XML = """<node><interface name="org.kde.kdeconnect.daemon">
  <method name="devices"><arg type="b" direction="in"/><arg type="b" direction="in"/><arg type="as" direction="out"/></method>
  <method name="forceOnNetworkChange"/>
</interface></node>"""
PROGRAM_XML = """<node><interface name="org.qtproject.Qt.QCoreApplication"><method name="quit"/></interface></node>"""


class StandInKDEConnect:
    """The parts of kdeconnectd that Continuity uses, on a connection and a thread of its own."""

    def __init__(self, mount_dir: Path):
        self.mount_dir = str(mount_dir)
        self.phones: dict[str, dict] = {}
        self.calls: list[tuple] = []
        self.loop = None
        ready = threading.Event()
        self.thread = threading.Thread(target=self._run, args=(ready,), daemon=True)
        self.thread.start()
        assert ready.wait(10)

    def _run(self, ready):
        context = GLib.MainContext.new()
        context.push_thread_default()
        self.bus = Gio.DBusConnection.new_for_address_sync(
            os.environ['DBUS_SESSION_BUS_ADDRESS'],
            Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
        self._serve(C.KDECONNECT_DAEMON_PATH, DAEMON_XML, self._daemon)
        self._serve('/MainApplication', PROGRAM_XML, self._quit)
        self._name('RequestName', GLib.Variant('(su)', (C.KDECONNECT_BUS_NAME, 0)))
        self.loop = GLib.MainLoop.new(context, False)
        ready.set()
        self.loop.run()
        context.pop_thread_default()

    def _name(self, method, params):
        self.bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', method, params,
                           None, Gio.DBusCallFlags.NONE, 2000, None)

    def _serve(self, path, xml, method=None, get=None):
        return self.bus.register_object(path, Gio.DBusNodeInfo.new_for_xml(xml).interfaces[0], method, get, None)

    def on_thread(self, job):
        """Objects belong to the thread that registered them."""
        done = threading.Event()
        def work(*_):
            job()
            done.set()
            return False
        source = GLib.idle_source_new()
        source.set_callback(work)
        source.attach(self.loop.get_context())
        assert done.wait(5)

    def add(self, dev_id, **about):
        phone = {'name': 'Pixel 9', 'type': 'phone', 'isPaired': False, 'isReachable': True, 'isPairRequested': False,
                 'isPairRequestedByPeer': False, 'verificationKey': 'OLDCODE1', 'charge': 84, 'isCharging': False,
                 'cellularNetworkType': '5G', 'mounted': False, 'answers': True, 'mounts': True, **about}
        self.phones[dev_id] = phone
        path = f'{C.KDECONNECT_DAEMON_PATH}/devices/{dev_id}'

        def get(_c, _s, _p, _i, prop):
            kind = 'i' if prop == 'charge' else 'b' if prop.startswith('is') else 's'
            return GLib.Variant(kind, phone[prop])

        def called(_c, _s, _p, _i, method, params, inv):
            self.calls.append((dev_id, method, *params.unpack()))
            if not phone['answers']:
                inv.return_dbus_error('org.kde.kdeconnect.Error', 'No link')
                return
            answer = None
            if method == 'requestPairing':
                phone.update(isPairRequested=True, verificationKey='7F3A91C2')
            elif method == 'acceptPairing':
                phone.update(isPaired=True, isPairRequestedByPeer=False)
            elif method == 'cancelPairing':
                phone.update(isPairRequested=False, isPairRequestedByPeer=False)
            elif method == 'unpair':
                phone.update(isPaired=False)
            elif method == 'isMounted':
                answer = GLib.Variant('(b)', (phone['mounted'],))
            elif method == 'mountPoint':
                answer = GLib.Variant('(s)', (self.mount_dir,))
            elif method == 'mountAndWait':
                phone['mounted'] = phone['mounts']
                answer = GLib.Variant('(b)', (phone['mounts'],))
            elif method == 'unmount':
                phone['mounted'] = False
            inv.return_value(answer)

        def serve():
            self._serve(path, DEVICE_XML, called, get)
            self._serve(path + '/battery', BATTERY_XML, None, get)
            self._serve(path + '/connectivity_report', NETWORK_XML, None, get)
            self._serve(path + '/sftp', SFTP_XML, called)
            self._serve(path + '/share', SHARE_XML, called)
        self.on_thread(serve)
        self.news()

    def _quit(self, _c, _s, _p, _i, _method, _params, inv):
        self.calls.append(('daemon', 'quit'))
        inv.return_value(None)
        self._name('ReleaseName', GLib.Variant('(s)', (C.KDECONNECT_BUS_NAME,)))
        self.loop.quit()

    def _daemon(self, _c, _s, _p, _i, method, _params, inv):
        self.calls.append(('daemon', method))
        inv.return_value(GLib.Variant('(as)', (list(self.phones),)) if method == 'devices' else None)

    def change(self, dev_id, **about):
        self.phones[dev_id].update(about)
        self.news()

    def news(self):
        self.bus.emit_signal(None, C.KDECONNECT_DAEMON_PATH, C.KDECONNECT_DAEMON_IFACE, 'deviceListChanged', None)

    def sent_a_file(self, dev_id, url):
        self.bus.emit_signal(None, f'{C.KDECONNECT_DAEMON_PATH}/devices/{dev_id}/share', C.KDECONNECT_SHARE_IFACE,
                             'shareReceived', GLib.Variant('(s)', (url,)))

    def stop(self):
        self.loop.quit()
        self.thread.join(5)
        self.bus.close_sync(None)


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
        self.notifications = _FakeNotifications()
        self.launched_with_args = []
        self.assistant = None
        self.capture = None

    def open(self, name, args=None):
        self.launched_with_args.append((name, list(args or ())))


class ContinuityUnitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='lumen-cont-test-')
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.downloads = self.base / 'Downloads'
        self.downloads.mkdir()
        self.kde = self.svc = None
        env = patch.dict(os.environ, HOME=str(self.base), XDG_CONFIG_HOME=str(self.base / 'config'),
                         LUMEN_RUN=str(self.base / 'run'), LUMEN_CONTINUITY_TEST='')
        env.start()
        self.addCleanup(env.stop)

    def _kde(self):
        self.kde = StandInKDEConnect(self.base / 'phone')
        self.addCleanup(self.kde.stop)
        return self.kde

    def _service(self, *, enable=True, bus=None):
        self.desktop = _FakeDesktop()
        self.asked = []
        self.svc = C.ContinuityService(self.desktop, personal=True, runtime_dir=self.base / 'run/lumenstep-continuity',
                                       downloads_dir=self.downloads, bus=bus, on_pairing=self.asked.append)
        self.addCleanup(self.svc.shutdown)
        if enable:
            self.svc.set_enabled(True)
        return self.svc

    def _until(self, condition, what='the change'):
        context, end = GLib.MainContext.default(), time.monotonic() + 8
        while not condition():
            self.assertLess(time.monotonic(), end, f'{what} never came: {self.svc.snapshot()}')
            context.iteration(False)
            time.sleep(0.005)

    def _paired(self, **about):
        kde = self._kde()
        kde.add('pixel', isPaired=True, **about)
        svc = self._service()
        self._until(lambda: svc.snapshot()['pairedDevices'], 'the phone')
        return kde, svc

    def test_a_phone_paired_in_kde_connect_is_paired_here_and_after_a_restart(self):
        kde, svc = self._paired()
        phone = svc.snapshot()['pairedDevices'][0]
        self.assertEqual((phone['name'], phone['battery'], phone['networkType'], phone['online']), ('Pixel 9', 84, '5G', True))
        kde.change('pixel', charge=20)
        self._until(lambda: svc.snapshot()['pairedDevices'][0]['battery'] == 20, 'the battery')
        kde.change('pixel', isReachable=False)
        self._until(lambda: not svc.snapshot()['pairedDevices'][0]['online'], 'the phone leaving')
        svc.shutdown()
        again = self._service(enable=False)
        self.assertTrue(again.enabled)
        self._until(lambda: again.snapshot()['pairedDevices'], 'the phone after a restart')

    def test_pairing_shows_the_code_kde_connect_gives_and_waits_for_the_phone(self):
        kde = self._kde()
        kde.add('pixel')
        kde.add('laptop', name='Another computer', type='laptop')
        svc = self._service()
        self._until(lambda: svc.snapshot()['nearbyDevices'], 'the phone')
        self.assertEqual([d['id'] for d in svc.snapshot()['nearbyDevices']], ['pixel'])   # no computers
        self.assertTrue(svc.pair_nearby_device('pixel'))
        self.assertEqual(svc.snapshot()['nearbyDevices'][0]['code'], '')    # never one made up here
        self._until(lambda: svc.snapshot()['nearbyDevices'][0]['code'], 'the code')
        self.assertEqual(svc.snapshot()['nearbyDevices'][0]['code'], '7F3A91C2')
        self.assertEqual(svc.snapshot()['pairedDevices'], [])
        kde.change('pixel', isPaired=True, isPairRequested=False)
        self._until(lambda: svc.snapshot()['pairedDevices'], 'the pairing')
        self.assertEqual((svc.note, svc.error, svc.snapshot()['nearbyDevices']), ('Paired with Pixel 9.', '', []))
        # Unpairing is KDE Connect's too.
        svc.unpair_device('pixel')
        self._until(lambda: svc.snapshot()['nearbyDevices'], 'the end of the pairing')
        self.assertFalse(kde.phones['pixel']['isPaired'])
        self.assertEqual((svc.note, svc.snapshot()['pairedDevices']), ('Unpaired Pixel 9.', []))

    def test_a_phone_that_refuses_is_no_dead_end(self):
        kde = self._kde()
        kde.add('pixel')
        svc = self._service()
        self._until(lambda: svc.snapshot()['nearbyDevices'], 'the phone')
        svc.pair_nearby_device('pixel')
        self._until(lambda: svc.snapshot()['nearbyDevices'][0]['code'], 'the code')
        kde.change('pixel', isPairRequested=False)      # refused, or no answer in time
        self._until(lambda: svc.error, 'the refusal')
        self.assertIn('choose Pair again', svc.error)
        self.assertFalse(svc.snapshot()['nearbyDevices'][0]['waiting'])
        # Canceled here, it is not a refusal.
        svc.pair_nearby_device('pixel')
        self._until(lambda: svc.snapshot()['nearbyDevices'][0]['code'], 'the code')
        svc.cancel_pairing('pixel')
        self._until(lambda: not kde.phones['pixel']['isPairRequested'], 'the cancel')
        self.assertEqual(svc.error, '')
        # KDE Connect could not reach it.
        kde.phones['pixel']['answers'] = False
        svc.pair_nearby_device('pixel')
        self._until(lambda: svc.error, 'the failure')
        self.assertIn('same network', svc.error)

    def test_a_phone_that_asks_is_answered_in_the_sheet(self):
        kde = self._kde()
        kde.add('pixel', isPairRequestedByPeer=True, verificationKey='00FF00FF')
        svc = self._service()
        self._until(lambda: svc.snapshot()['pairingRequest'], 'the question')
        first = svc.snapshot()['pairingRequest']
        self.assertEqual((first['deviceName'], first['displayCode']), ('Pixel 9', '00FF00FF'))
        self.assertEqual(self.asked, [first])
        svc.set_locked(True)
        self.assertIsNone(svc.snapshot()['pairingRequest'])
        self.assertFalse(svc.reply_pairing(first['id'], True))
        svc.set_locked(False)
        self.assertFalse(svc.reply_pairing(first['id'] + 1, True))
        svc.reply_pairing(first['id'], False)
        self._until(lambda: not kde.phones['pixel']['isPairRequestedByPeer'], 'the refusal')
        self.assertFalse(kde.phones['pixel']['isPaired'])
        kde.change('pixel', isPairRequestedByPeer=True, verificationKey='0A0A0A0A')
        self._until(lambda: svc.snapshot()['pairingRequest'], 'the second question')
        svc.reply_pairing(svc.snapshot()['pairingRequest']['id'], True)
        self._until(lambda: svc.snapshot()['pairedDevices'], 'the pairing')

    def test_without_kde_connect_it_says_so_and_notices_when_it_comes(self):
        svc = self._service()
        self._until(lambda: svc.snapshot()['service'], 'the answer')
        self.assertEqual(svc.snapshot()['service'], 'missing')
        kde = self._kde()
        kde.add('pixel')
        self._until(lambda: svc.snapshot()['nearbyDevices'], 'the phone')
        self.assertEqual(svc.snapshot()['service'], 'running')
        svc.set_scanning(True)
        self._until(lambda: ('daemon', 'forceOnNetworkChange') in kde.calls, 'the search')
        # Turned off, it asks nothing and knows nothing.
        svc.set_enabled(False)
        self.assertEqual((svc.snapshot()['nearbyDevices'], svc.snapshot()['service']), ([], ''))

    def _activatable(self):
        """A bus that starts a stand-in, as the real one is started from its service file."""
        folder = self.base / 'services'
        folder.mkdir()
        (folder / f'{C.KDECONNECT_BUS_NAME}.service').write_text(
            f'[D-BUS Service]\nName={C.KDECONNECT_BUS_NAME}\n'
            f'Exec={sys.executable} -B {Path(__file__).resolve()} kdeconnectd\n')
        config = self.base / 'bus.conf'
        config.write_text(f"""<busconfig><type>session</type><listen>unix:dir={self.base}</listen>
            <servicedir>{folder}</servicedir><policy context="default"><allow send_destination="*" eavesdrop="true"/>
            <allow eavesdrop="true"/><allow own="*"/></policy></busconfig>""")
        daemon = subprocess.Popen(['dbus-daemon', f'--config-file={config}', '--nofork', '--print-address'],
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        self.addCleanup(daemon.stdout.close)
        self.addCleanup(daemon.wait)
        self.addCleanup(daemon.terminate)
        address = daemon.stdout.readline().strip()
        flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        bus = Gio.DBusConnection.new_for_address_sync(address, flags, None, None)
        self.addCleanup(bus.close_sync, None)
        return bus

    def test_turned_off_it_quits_the_kde_connect_it_started(self):
        bus = self._activatable()
        svc = self._service(bus=bus)
        self._until(lambda: svc.snapshot()['service'] == 'running', 'KDE Connect')
        self.assertTrue(svc._kdeconnect.owner())
        # The shell can have started again meanwhile.
        svc.shutdown()
        svc = self._service(enable=False, bus=bus)
        self._until(lambda: svc.snapshot()['service'] == 'running', 'KDE Connect again')
        svc.set_enabled(False)
        self._until(lambda: not svc._kdeconnect.owner(), 'the end of KDE Connect')
        self.assertEqual((svc.snapshot()['service'], svc.error), ('', ''))
        # Off and on again in one breath, it runs.
        svc.set_enabled(True)
        self._until(lambda: svc.snapshot()['service'] == 'running', 'the new start')
        svc.set_enabled(False)
        svc.set_enabled(True)
        time.sleep(.4)
        self._until(lambda: svc.snapshot()['service'] == 'running' and svc._kdeconnect.owner(), 'the start after both')
        svc.set_enabled(False)
        self._until(lambda: not svc._kdeconnect.owner(), 'the last end')

    def test_the_kde_connect_of_another_desktop_is_left_and_named(self):
        kde, svc = self._paired()
        svc.set_enabled(False)
        self._until(lambda: svc.snapshot()['service'] == 'kept', 'the state')
        self.assertNotIn(('daemon', 'quit'), kde.calls)
        self.assertTrue(kde.phones['pixel']['isPaired'])
        # Still so after a restart of the shell, and gone from the page once it is gone.
        svc.shutdown()
        svc = self._service(enable=False)
        self._until(lambda: svc.snapshot()['service'] == 'kept', 'the state after a restart')
        svc.stop_kde_connect()
        self._until(lambda: svc.snapshot()['service'] == '', 'the end the person asked for')
        self.assertIn(('daemon', 'quit'), kde.calls)
        self.assertEqual(svc.error, '')

    def test_kde_connect_is_not_touched_when_continuity_was_never_on(self):
        kde = self._kde()
        svc = self._service(enable=False)
        with patch.object(svc._kdeconnect, '_call') as asked:
            svc.refresh()
            time.sleep(.2)
            GLib.MainContext.default().iteration(False)
        self.assertLessEqual({c.args[2] for c in asked.call_args_list}, {'GetNameOwner'})
        self.assertEqual(kde.calls, [])

    def test_a_file_that_comes_while_the_screen_is_shared_waits(self):
        kde, svc = self._paired()
        photo = self.downloads / 'Holiday.png'
        photo.write_bytes(self._minimal_png())
        svc.set_sharing_privacy(True)
        svc.receive_file('pixel', photo.as_uri())
        self.assertIsNone(svc.snapshot()['latestDrop'])
        # Notifications keeps it, and shows nothing until sharing ends.
        self.assertEqual([n['summary'] for n in self.desktop.notifications.notices.values()], ['Received Holiday.png'])
        svc.set_sharing_privacy(False)
        self.assertEqual(svc.snapshot()['latestDrop']['filename'], 'Holiday.png')

    def test_files_go_through_kde_connect_and_a_failure_is_said(self):
        kde, svc = self._paired()
        photo, plan = self.base / 'My photo.jpg', self.base / 'Plan.txt'
        photo.write_bytes(b'x')
        plan.write_text('y')
        notices = self.desktop.notifications.notices
        svc.send_files_to_peer('pixel', [str(photo), str(plan), str(self.base)])
        self.assertEqual(kde.calls[-1], ('pixel', 'shareUrls', [photo.as_uri(), plan.as_uri()]))
        self.assertEqual((svc.note, svc.error, notices), ('Sending 2 files to Pixel 9.', '', {}))
        kde.phones['pixel']['answers'] = False
        with self.assertRaisesRegex(ValueError, 'Couldn’t send My photo.jpg to Pixel 9'):
            svc.send_files_to_peer('pixel', [str(photo)])
        self.assertIn('same network', notices['continuity-failed']['body'])
        with self.assertRaisesRegex(ValueError, 'no longer paired'):
            svc.send_files_to_peer('gone', [str(photo)])
        with self.assertRaisesRegex(ValueError, 'Folders'):
            svc.send_files_to_peer('pixel', [str(self.base)])

    def test_files_app_can_name_thousands_of_files(self):
        kde, svc = self._paired()
        photo = self.base / 'Photo.jpg'
        photo.write_bytes(b'x')
        request = json.dumps({'action': 'send_files', 'peer_id': 'pixel', 'paths': [str(photo)] * 4000}).encode() + b'\n'
        self.assertGreater(len(request), 100_000)
        reply = []
        def ask():
            with socket.socket(socket.AF_UNIX) as files:
                files.connect(str(self.base / 'run/lumenstep-continuity/control.sock'))
                files.sendall(request)
                reply.append(json.loads(files.recv(4096)))
        threading.Thread(target=ask, daemon=True).start()
        self._until(lambda: reply, 'the reply')
        self.assertEqual(reply, [{'ok': True, 'sent': 4000}])

    def test_the_files_on_a_phone_open_and_close(self):
        kde, svc = self._paired()
        (self.base / 'phone').mkdir()
        mounts = self.base / 'run/lumenstep-continuity/mounts.json'
        self.assertTrue(svc.set_storage_mounted('pixel', True))
        self.assertTrue(svc.snapshot()['pairedDevices'][0]['storageBusy'])
        self.assertFalse(svc.set_storage_mounted('pixel', True))    # one at a time
        self._until(lambda: svc.snapshot()['pairedDevices'][0]['storageMounted'], 'the files')
        self.assertEqual(json.loads(mounts.read_text()), {'Pixel 9': str(self.base / 'phone')})
        svc.set_storage_mounted('pixel', False)
        self._until(lambda: not svc.snapshot()['pairedDevices'][0]['storageMounted'], 'the end')
        self.assertEqual(json.loads(mounts.read_text()), {})
        kde.phones['pixel']['mounts'] = False
        svc.set_storage_mounted('pixel', True)
        self._until(lambda: svc.error, 'the failure')
        self.assertIn('Couldn’t open the files on Pixel 9', svc.error)
        self.assertFalse(svc.snapshot()['pairedDevices'][0]['storageMounted'])

    def test_the_desktop_never_waits_for_a_phone(self):
        kde, svc = self._paired()
        slow = threading.Event()
        with patch.object(svc._kdeconnect, 'read', side_effect=lambda: (slow.wait(5), ('running', {}))[1]), \
                patch.object(svc._kdeconnect, 'mount', side_effect=lambda _i: (slow.wait(5), '')[1]):
            started = time.monotonic()
            svc.refresh()
            svc.set_storage_mounted('pixel', True)
            svc.snapshot()
            self.assertLess(time.monotonic() - started, 0.25)
            slow.set()
            self._until(lambda: not svc.snapshot()['pairedDevices'], 'the slow answer')

    def test_a_received_file_is_offered_only_when_it_is_the_phones(self):
        kde, svc = self._paired()
        photo = self.downloads / 'Trail #2 50%.png'
        photo.write_bytes(self._minimal_png())
        outside = self.base / 'secret.txt'
        outside.write_text('x')
        (self.downloads / 'link.txt').symlink_to(outside)
        for url in ('https://example.com/a.png', outside.as_uri(), (self.downloads / 'link.txt').as_uri(),
                    f'file://elsewhere{photo}', 'file:///nowhere/a.png'):
            svc.receive_file('pixel', url)
        svc.receive_file('stranger', photo.as_uri())
        self.assertIsNone(svc.snapshot()['latestDrop'])
        kde.sent_a_file('pixel', photo.as_uri())
        self._until(lambda: svc.snapshot()['latestDrop'], 'the file')
        drop = svc.snapshot()['latestDrop']
        self.assertEqual((drop['filename'], drop['source_name']), (photo.name, 'Pixel 9'))
        self.assertEqual(self.desktop.notifications.notices[f'continuity-saved-{drop["offer_id"]}']['summary'], f'Received {photo.name}')

    def test_the_hotspot_says_what_to_do_on_the_phone(self):
        _kde, svc = self._paired()
        self.assertEqual(svc.phone_hotspot()['name'], 'Pixel 9')
        self.assertFalse(svc.toggle_phone_hotspot('pixel', True))
        self.assertFalse(svc.phone_hotspot()['connected'])
        self.assertIn('Wi-Fi', self.desktop.notifications.notices['continuity-failed']['summary'])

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

        self._service()
        self.svc._paired_peers['pixel'] = {'id': 'pixel', 'name': 'Pixel 9', 'online': True}
        orig_env = os.environ.copy()
        os.environ['HOME'] = str(self.base / 'home')
        os.environ['LUMEN_RUN'] = str(self.base / 'run')
        os.environ['XDG_RUNTIME_DIR'] = str(self.base / 'run')
        os.environ['LUMEN_CONTINUITY_TEST'] = '1'
        os.environ['LUMEN_ASSISTANT_TEST'] = '1'
        (self.base / 'home').mkdir(parents=True, exist_ok=True)
        (self.base / 'run').mkdir(parents=True, exist_ok=True)
        (self.base / 'run' / 'lumen-continuity-test.json').write_text(
            json.dumps({
                'transcripts': {
                    'Standup.m4a': 'Ship the external MCP hub and Continuity phone intake.',
                }
            }),
            encoding='utf-8',
        )

        broker = AssistantBroker(
            self.desktop,
            runtime_dir=self.base / 'run',
            out_dir=self.base / 'run',
            pref_path=self.base / 'home/.config/lumenstep-assistant.json',
            threads_path=self.base / 'home/.local/share/lumenstep/assistant/threads.json',
            home_dir=self.base / 'home',
            personal=True,
        )
        self.desktop.assistant = broker

        class _FakeCapture:
            def __init__(self):
                self.inspected = []

            def inspect_file(self, path):
                self.inspected.append(Path(path))
                return {'text': 'OCR SAMPLE', 'codes': [], 'summary': 'Recognized 2 words'}

        fake_cap = _FakeCapture()
        self.desktop.capture = fake_cap

        def arrive(name, data):
            path = self.downloads / name
            path.write_bytes(data)
            self.svc.receive_file('pixel', path.as_uri())
            return self.svc._completed_drops[-1]

        try:
            # 1. Image drop -> completion notice + stage_assistant (no auto-send!) + inspect_ocr + open_preview
            png_bytes = self._minimal_png(400, 240)
            saved_img = arrive('Whiteboard.png', png_bytes)
            self.assertEqual([a['action'] for a in saved_img['intake_actions']], ['stage_assistant', 'inspect_ocr', 'open_preview'])
            self.assertEqual(self.svc.snapshot()['latestDrop']['filename'], 'Whiteboard.png')

            notice = self.desktop.notifications.notices.get('continuity-saved-' + saved_img['offer_id'])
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

            ocr_res = self.svc.run_drop_intake_action(saved_img['offer_id'], 'inspect_ocr')
            self.assertTrue(ocr_res['ok'])
            self.assertEqual(len(fake_cap.inspected), 1)
            self.assertEqual(ocr_res['inspect']['text'], 'OCR SAMPLE')

            prev_res = self.svc.run_drop_intake_action(saved_img['offer_id'], 'open_preview')
            self.assertEqual(prev_res['app'], 'Preview')
            self.assertEqual(self.desktop.launched_with_args[-1][0], 'Preview')

            # 2. Audio memo drop -> offline transcription to 0600 Markdown draft in LumenEditor + Play in Listen
            memo_bytes = b'\x00\x00\x00\x18ftypM4A \x00\x00\x00\x00'
            saved_aud = arrive('Standup.m4a', memo_bytes)
            self.assertEqual([a['action'] for a in saved_aud['intake_actions']], ['transcribe_editor', 'open_listen'])
            self.assertEqual(self.desktop.notifications.notices['continuity-saved-' + saved_aud['offer_id']]['action'], 'Transcribe to Editor')

            tr_res = self.svc.run_drop_intake_action(saved_aud['offer_id'], 'transcribe_editor')
            self.assertTrue(tr_res['ok'])
            draft_md = Path(tr_res['draft_path'])
            self.assertTrue(draft_md.is_file())
            self.assertEqual(draft_md.lstat().st_mode & 0o777, 0o600)
            md_text = draft_md.read_text(encoding='utf-8')
            self.assertIn('Ship the external MCP hub and Continuity phone intake.', md_text)
            self.assertEqual(self.desktop.launched_with_args[-1], ('Editor', [str(draft_md)]))

            listen_res = self.svc.run_drop_intake_action(saved_aud['offer_id'], 'open_listen')
            self.assertEqual(listen_res['app'], 'Listen')

            # 3. Document drop -> stage excerpt & folder in Assistant without auto-send + Open default
            md_payload = b'# Architecture Plan\nVerify Safe Mode invariants.\n'
            plan = arrive('Plan.md', md_payload)['offer_id']
            doc_stage = self.svc.run_drop_intake_action(plan, 'stage_assistant')
            self.assertTrue(doc_stage['ok'])
            self.assertEqual(broker.active_turn_count(), 0)
            doc_t = broker._find_thread_locked(doc_stage['thread_id'])
            self.assertEqual(doc_t['messages'], [])
            self.assertIn(str((self.base / 'Downloads').resolve()), doc_t['attached_folders'])
            self.assertIn('Verify Safe Mode invariants.', doc_stage['attachment']['text'])

            doc_open = self.svc.run_drop_intake_action(plan, 'open_default')
            self.assertEqual(doc_open['app'], 'Editor')

            # 4. Security guards: lock-screen rejection, symlink replacement rejection & missing-file rejection
            self.svc.set_locked(True)
            self.assertIsNone(self.svc.snapshot()['latestDrop'])
            with self.assertRaisesRegex(ValueError, 'Unlock'):
                self.svc.run_drop_intake_action(plan, 'open_default')
            self.svc.set_locked(False)

            lock_flag = self.base / 'run' / 'locked'
            lock_flag.write_text('1\n', encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Unlock'):
                self.svc.run_drop_intake_action(plan, 'open_default')
            lock_flag.unlink()

            # Replace saved file with a symlink -> snapshot redacts latestDrop & run_drop_intake_action rejects
            plan_path = self.base / 'Downloads' / 'Plan.md'
            outside_secret = self.base / 'outside-secret.txt'
            outside_secret.write_text('top-secret', encoding='utf-8')
            plan_path.unlink()
            plan_path.symlink_to(outside_secret)
            self.assertNotEqual((self.svc.snapshot()['latestDrop'] or {}).get('offer_id'), plan)
            with self.assertRaisesRegex(ValueError, 'symlink'):
                self.svc.run_drop_intake_action(plan, 'open_default')

            # Missing file -> rejected cleanly
            plan_path.unlink()
            with self.assertRaisesRegex(ValueError, 'no longer'):
                self.svc.run_drop_intake_action(plan, 'open_default')
        finally:
            broker.shutdown()
            os.environ.clear()
            os.environ.update(orig_env)


# ---------------------------------------------------------------------------
# Headless System Settings -> Continuity UI Verification
# ---------------------------------------------------------------------------

def _sample_continuity_state(**overrides):
    st = {
        'enabled': True,
        'service': 'running',
        'isolated': False,
        'scanning': False,
        'locked': False,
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
                'storageBusy': False,
            },
        ],
        'nearbyDevices': [
            {
                'id': 'ipad-studio',
                'name': 'Studio Tablet',
                'category': 'phone',
                'online': True,
                'waiting': False,
                'code': '',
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

        # 3. Search: a phone is here, and what is not offered is nowhere
        d.appearance('light')
        for words, page in (('kde connect', 'Continuity'), ('send files', 'Continuity')):
            d.key('ctrl+f')
            d.type(words)
            time.sleep(0.35)
            assert Path(out, 'settings-page').read_text().strip() == page, words
            d.key('Escape')
            d.key('Escape')

        # 4. The sheet for a phone that asks (Cancel default / Escape reject, Tab + Return accept)
        req = {
            'id': 11, 'deviceId': 'ipad-studio', 'deviceName': 'Studio Tablet',
            'kind': 'confirm', 'displayCode': '7F3A91C2', 'source': 'continuity',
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

        # 5. Waiting for the phone, with its code, then what to do without KDE Connect
        waiting = _sample_continuity_state(latestDrop=None, pairedDevices=[])
        waiting['nearbyDevices'][0].update(waiting=True, code='7F3A91C2')
        for name, st in (('waiting', waiting),
                         ('empty', _sample_continuity_state(latestDrop=None, pairedDevices=[], nearbyDevices=[])),
                         ('missing', _sample_continuity_state(service='missing')),
                         ('silent', _sample_continuity_state(service='silent')),
                         ('kept', _sample_continuity_state(enabled=False, service='kept')),
                         ('off', _sample_continuity_state(enabled=False, service=''))):
            for mode in ('light', 'dark'):
                d.appearance(mode)
                d.send(base(st))
                d.messages(0.3)
                d.shot(f'settings-continuity-{name}-{mode}')
        d.appearance('light')
        d.send(base(_sample_continuity_state(service='missing')))
        d.messages(0.3)
        d.key('Tab')
        for _ in range(12):     # to the one button that leads on
            d.key('Tab')
            d.key('Return')
            if any(m[0] == 'continuity.install' for m in d.messages(0.15)):
                break
        else:
            raise AssertionError('Open in Store cannot be reached with the keyboard')

        d.send(base(_sample_continuity_state(enabled=False, service='kept')))
        d.messages(0.3)
        for _ in range(12):
            d.key('Tab')
            d.key('Return')
            if any(m[0] == 'continuity.stopKDEConnect' for m in d.messages(0.15)):
                break
        else:
            raise AssertionError('Stop KDE Connect cannot be reached with the keyboard')

        # 6. Compact 320px width check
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
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gtk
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

        # 2. The panel's Phone tile names the phone, and turns the connection off and on
        quick = desktop.settings.quick_settings
        quick.toggle_native(desktop.layers, out_name, panel_w - 120)
        pump(0.8)
        tile = next(t for t in quick.popover_state()['tiles'] if t['id'] == 'continuity')
        assert (tile['title'], tile['subtitle'], tile['active']) == ('Phone', 'Pixel 9', True), tile
        capture(f'{shell_ui}-phone-tile-light.png')
        quick.dispatch_native({'serial': quick.serial, 'action': 'setView', 'view': 'continuity'})
        pump(0.6)
        for mode in ('light', 'dark'):
            capture(f'{shell_ui}-phone-page-{mode}.png')
            desktop.toggle_scheme()
            pump(0.6)
        quick.hide()
        pump(0.3)
        print(f'[{shell_ui}] 2. Phone tile verified')

        # 3. Reduce motion (0 ms settle)
        os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
        try:
            desktop.settings.network_controls.toggle_native(desktop.layers, out_name, panel_w - 195)
            pump(0.4, lambda: desktop.settings.network_controls.is_open())
            assert desktop.settings.network_controls.popover_state()['reducedMotion'] is True
            desktop.settings.network_controls.hide()
        finally:
            os.environ.pop('LUMEN_REDUCED_MOTION', None)
        print(f'[{shell_ui}] 3. Reduce Motion (0 ms settle) verified')
    finally:
        desktop.settings.network_controls.hide()
        desktop.continuity.shutdown()
        desktop.activities.shutdown()
        if desktop.layers:
            desktop.layers.stop()


# ---------------------------------------------------------------------------
# Headless LumenFiles Locations check
# ---------------------------------------------------------------------------

def _run_files_check(app_dir: str, theme_dir: str, out_dir: str):
    out = Path(out_dir)
    cont_dir = out / 'files-continuity-rt'
    mount_dir = cont_dir / 'mounts' / 'pixel-9'
    mount_dir.mkdir(parents=True, exist_ok=True)
    (mount_dir / 'Sunset.jpg').write_bytes(b'jpeg-sample-bytes')
    (cont_dir / 'mounts.json').write_text(json.dumps({'Pixel 9': str(mount_dir)}), encoding='utf-8')
    (cont_dir / 'peers.json').write_text(json.dumps([
        {'id': 'pixel-9', 'name': 'Pixel 9', 'online': True},
        {'id': 'tablet', 'name': 'Studio Tablet', 'online': False}]), encoding='utf-8')

    plan = Path(os.environ['HOME']) / 'Studio/A plan.txt'
    plan.write_text('A plan\n', encoding='utf-8')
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
            # Send to Phone: the phone that is near can be chosen, and gets what is selected.
            listener = socket.socket(socket.AF_UNIX)
            listener.bind(str(cont_dir / 'control.sock'))
            listener.listen(1)
            listener.settimeout(8)
            xdo = lambda *args: subprocess.run(['xdotool', *args], check=True, capture_output=True)
            xdo('windowfocus', '--sync', win)
            xdo('mousemove', '--window', win, '280', '298', 'click', '1', 'sleep', '.3', 'click', '3', 'sleep', '.6')
            xdo('mousemove', '620', '710', 'sleep', '.3', 'click', '1', 'sleep', '.6')
            subprocess.run(['import', '-window', 'root', str(out / 'files-send-to-phone.png')], check=True)
            xdo('mousemove', '740', '710', 'click', '1')
            peer = listener.accept()[0]
            peer.settimeout(8)
            request = json.loads(peer.makefile().readline())
            assert request == {'action': 'send_files', 'peer_id': 'pixel-9', 'paths': [str(plan)]}, request
            text_log = log_path.read_text(encoding='utf-8', errors='replace')
            assert 'exception' not in text_log.lower() and 'unrecognized selector' not in text_log.lower(), text_log
            print('Verified Files: the phone under Locations, and Send to Phone')
        finally:
            proc.terminate()
            proc.wait(timeout=5)


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'unit'
    if mode == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(ContinuityUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if mode == 'kdeconnectd':       # what the bus starts in a unit test
        os.environ['DBUS_SESSION_BUS_ADDRESS'] = os.environ['DBUS_STARTER_ADDRESS']
        StandInKDEConnect(Path('/nowhere')).thread.join()
    elif mode == 'settings':
        _run_settings_ui(sys.argv[2], sys.argv[3], sys.argv[4])
    elif mode == 'shell':
        _run_shell_integration(sys.argv[2])
    elif mode == 'files':
        _run_files_check(sys.argv[2], sys.argv[3], sys.argv[4])
    else:
        raise SystemExit(f'Unknown mode: {mode}')
