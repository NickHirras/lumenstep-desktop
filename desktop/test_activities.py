# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless Wayland tests for Live Activities (W3.3). See desktop/activities-test."""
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
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit']))

import activities
from activities import ActivitiesController, ActivityItem, DesktopEntryIndex, _PeerConn

try:
    import gi
    gi.require_version('Gio', '2.0')
    gi.require_version('GLib', '2.0')
    from gi.repository import Gio, GLib
except (ImportError, ValueError):
    Gio = GLib = None


class MockMprisPlayer:
    """Minimal session-bus org.mpris.MediaPlayer2 player for testing."""

    BUS_NAME = 'org.mpris.MediaPlayer2.listen'
    ROOT_XML = """
    <node>
      <interface name="org.mpris.MediaPlayer2">
        <method name="Raise"/>
        <property name="Identity" type="s" access="read"/>
        <property name="DesktopEntry" type="s" access="read"/>
        <property name="CanRaise" type="b" access="read"/>
      </interface>
      <interface name="org.mpris.MediaPlayer2.Player">
        <method name="Previous"/>
        <method name="Next"/>
        <method name="Pause"/>
        <method name="Play"/>
        <method name="PlayPause"/>
        <property name="PlaybackStatus" type="s" access="read"/>
        <property name="CanControl" type="b" access="read"/>
        <property name="CanGoPrevious" type="b" access="read"/>
        <property name="CanGoNext" type="b" access="read"/>
        <property name="CanPause" type="b" access="read"/>
        <property name="CanPlay" type="b" access="read"/>
        <property name="Metadata" type="a{sv}" access="read"/>
      </interface>
    </node>
    """

    def __init__(self, _unused_bus=None, *, identity='Listen', desktop_entry='org.lumenstep.music',
                 title='Midnight City', artist='M83', status='Playing'):
        self.identity = identity
        self.desktop_entry = desktop_entry
        self.title = title
        self.artist = artist
        self.status = status
        self.calls: list[str] = []
        self._regs: list[int] = []
        self._own_id = 0
        self._ready = threading.Event()
        self._loop = GLib.MainLoop()
        self._ctx = GLib.MainContext.new()
        self.bus = None
        self._thread = threading.Thread(target=self._serve, daemon=True)
        self._thread.start()
        if not self._ready.wait(timeout=5.0):
            raise RuntimeError('MockMprisPlayer failed to start')

    def _serve(self):
        self._ctx.push_thread_default()
        try:
            flags = (Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
                     | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION)
            self.bus = Gio.DBusConnection.new_for_address_sync(
                os.environ['DBUS_SESSION_BUS_ADDRESS'], flags, None, None
            )
            info = Gio.DBusNodeInfo.new_for_xml(self.ROOT_XML)
            for iface in info.interfaces:
                rid = self.bus.register_object(
                    '/org/mpris/MediaPlayer2',
                    iface,
                    self._on_method,
                    self._on_get_prop,
                    None,
                )
                self._regs.append(rid)
            self._own_id = Gio.bus_own_name_on_connection(
                self.bus, self.BUS_NAME, Gio.BusNameOwnerFlags.NONE,
                lambda *_: self._ready.set(),
                lambda *_: self._ready.set(),
            )
            self._loop = GLib.MainLoop.new(self._ctx, False)
            self._loop.run()
        finally:
            self._ready.set()
            if self.bus is not None:
                if self._own_id:
                    Gio.bus_unown_name(self._own_id)
                    self._own_id = 0
                for rid in self._regs:
                    self.bus.unregister_object(rid)
                self._regs.clear()
                try:
                    self.bus.close_sync(None)
                except Exception:
                    pass
                self.bus = None
            self._ctx.pop_thread_default()

    def _on_get_prop(self, _conn, _sender, _path, iface, prop):
        if iface == 'org.mpris.MediaPlayer2':
            return {
                'Identity': GLib.Variant('s', self.identity),
                'DesktopEntry': GLib.Variant('s', self.desktop_entry),
                'CanRaise': GLib.Variant('b', True),
            }.get(prop)
        if iface == 'org.mpris.MediaPlayer2.Player':
            meta = {
                'xesam:title': GLib.Variant('s', self.title),
                'xesam:artist': GLib.Variant('as', [self.artist]),
            }
            return {
                'PlaybackStatus': GLib.Variant('s', self.status),
                'CanControl': GLib.Variant('b', True),
                'CanGoPrevious': GLib.Variant('b', True),
                'CanGoNext': GLib.Variant('b', True),
                'CanPause': GLib.Variant('b', True),
                'CanPlay': GLib.Variant('b', True),
                'Metadata': GLib.Variant('a{sv}', meta),
            }.get(prop)
        return None

    def _emit_status(self):
        changed = {'PlaybackStatus': GLib.Variant('s', self.status)}
        self.bus.emit_signal(
            None, '/org/mpris/MediaPlayer2', 'org.freedesktop.DBus.Properties',
            'PropertiesChanged',
            GLib.Variant('(sa{sv}as)', ('org.mpris.MediaPlayer2.Player', changed, [])),
        )

    def _on_method(self, _conn, _sender, _path, _iface, method, _params, inv):
        self.calls.append(method)
        if method == 'Pause':
            self.status = 'Paused'
            self._emit_status()
        elif method == 'Play':
            self.status = 'Playing'
            self._emit_status()
        elif method == 'PlayPause':
            self.status = 'Paused' if self.status == 'Playing' else 'Playing'
            self._emit_status()
        elif method == 'Next':
            self.title = 'Reunion'
        elif method == 'Previous':
            self.title = 'Intro'
        inv.return_value(None)

    def stop(self):
        if self._loop is not None and self._loop.is_running():
            self._loop.quit()
        if self._thread.is_alive():
            self._thread.join(timeout=2.0)


def _pump_until(cond, timeout=5.0):
    ctx = GLib.MainContext.default()
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        while ctx.pending():
            ctx.iteration(False)
        if cond():
            return
        time.sleep(0.015)
    raise AssertionError('Timed out waiting for condition')


class ActivitiesUnitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.apps_dir = Path(self.tmp.name) / 'apps'
        self.apps_dir.mkdir()
        (self.apps_dir / 'org.lumenstep.mail.desktop').write_text(
            '[Desktop Entry]\nType=Application\nName=Mail\nExec=/usr/bin/LumenMail\nIcon=mail-unread\n'
        )
        (self.apps_dir / 'org.lumenstep.videoeditor.desktop').write_text(
            '[Desktop Entry]\nType=Application\nName=Video Editor\nExec=/out/LumenVideoEditor\nIcon=video-x-generic\n'
        )
        (self.apps_dir / 'org.lumenstep.music.desktop').write_text(
            '[Desktop Entry]\nType=Application\nName=Listen\nExec=/usr/bin/LumenListen\nIcon=audio-x-generic\n'
        )

    def test_peercred_blocks_spoofed_pid_and_app_id(self):
        index = DesktopEntryIndex([self.apps_dir])
        ctrl = ActivitiesController(
            SimpleNamespace(),
            desktop_dirs=[self.apps_dir],
            enable_socket=False,
            enable_mpris=False,
        )
        self.addCleanup(ctrl.shutdown)

        # Rogue binary claiming org.lumenstep.mail and spoofed pid=1 must be attributed to /tmp/rogue.
        a, b = socket.socketpair()
        self.addCleanup(a.close)
        self.addCleanup(b.close)
        peer_rogue = _PeerConn(a, peer_pid=9999, peer_exe='/tmp/rogue', peer_cmdline=['/tmp/rogue'], peer_comm='rogue')
        ctrl.handle_peer_message(peer_rogue, {
            'type': 'upsert',
            'id': 'op-1',
            'pid': 1,  # MUST be ignored!
            'app_id': 'org.lumenstep.mail',
            'label': 'Stealing mail badge',
            'completed': 50,
            'total': 100,
            'can_stop': True,
        })
        item = ctrl.items()[0]
        self.assertEqual(item.pid, 9999)
        self.assertFalse(item.verified_app)
        self.assertEqual(item.app_key, 'app:rogue')
        self.assertNotEqual(item.app_key, 'org.lumenstep.mail.desktop')

        # Verified executable matching .desktop Exec is trusted.
        peer_real = _PeerConn(b, peer_pid=4242, peer_exe='/out/LumenVideoEditor', peer_cmdline=['/out/LumenVideoEditor'], peer_comm='LumenVideoEditor')
        ctrl.handle_peer_message(peer_real, {
            'type': 'upsert',
            'id': 'op-2',
            'app_id': 'org.lumenstep.videoeditor',
            'label': 'Exporting Summer Trip',
            'completed': 42,
            'total': 100,
            'can_stop': True,
        })
        ve = next(i for i in ctrl.items() if i.pid == 4242)
        self.assertTrue(ve.verified_app)
        self.assertEqual(ve.app_key, 'org.lumenstep.videoeditor.desktop')
        self.assertEqual(ve.app_name, 'Video Editor')
        self.assertEqual(ve.percent, 42)
        self.assertIsNotNone(index)

    def test_never_averages_unrelated_jobs_and_panel_model(self):
        ctrl = ActivitiesController(
            SimpleNamespace(),
            desktop_dirs=[self.apps_dir],
            enable_socket=False,
            enable_mpris=False,
        )
        self.addCleanup(ctrl.shutdown)

        s1, s2 = socket.socketpair()
        self.addCleanup(s1.close)
        self.addCleanup(s2.close)
        peer = _PeerConn(s1, peer_pid=1234, peer_exe='/out/LumenVideoEditor', peer_cmdline=['/out/LumenVideoEditor'], peer_comm='LumenVideoEditor')
        ctrl.handle_peer_message(peer, {
            'type': 'upsert', 'id': 'j1', 'app_id': 'org.lumenstep.videoeditor',
            'label': 'Exporting A', 'completed': 20, 'total': 100, 'can_stop': True,
        })

        # Single measurable job shows progress ring even when windows are open!
        d_win = ctrl.dock_summary('org.lumenstep.videoeditor.desktop', window_count=2)
        self.assertTrue(d_win['show_badge'])
        self.assertEqual(d_win['percent'], 20)
        self.assertAlmostEqual(d_win['progress'], 0.2)

        model = ctrl.panel_model()
        self.assertTrue(model['visible'])
        self.assertEqual(model['kind'], 'progress')
        self.assertEqual(model['suffix'], ' · 20%')
        self.assertEqual(model['compactText'], '20%')
        self.assertIn('20 percent', model['accessibleLabel'])

        # Adding a second job MUST NOT average progress (20% + 80% != 50%).
        ctrl.handle_peer_message(peer, {
            'type': 'upsert', 'id': 'j2', 'app_id': 'org.lumenstep.videoeditor',
            'label': 'Exporting B', 'completed': 80, 'total': 100, 'can_stop': True,
        })
        d_multi_win = ctrl.dock_summary('org.lumenstep.videoeditor.desktop', window_count=1)
        self.assertIsNone(d_multi_win['progress'])
        self.assertIsNone(d_multi_win['percent'])
        self.assertFalse(d_multi_win['show_badge'])  # window line owns slot when multiple jobs
        self.assertIn('2 active tasks', d_multi_win['accessible'])

        d_multi_nowin = ctrl.dock_summary('org.lumenstep.videoeditor.desktop', window_count=0)
        self.assertTrue(d_multi_nowin['show_badge'])
        self.assertEqual(d_multi_nowin['badge'], 'job')
        self.assertIsNone(d_multi_nowin['progress'])

        # Updating j1 and verifying start order stays intact.
        ctrl.handle_peer_message(peer, {
            'type': 'upsert', 'id': 'j1', 'app_id': 'org.lumenstep.videoeditor',
            'label': 'Exporting A', 'completed': 42, 'total': 100, 'can_stop': True,
        })
        self.assertEqual([i.raw_op_id for i in ctrl.items()], ['j1', 'j2'])

    def test_vanished_worker_cleanup_and_wrong_uid_rejected(self):
        sock_path = Path(self.tmp.name) / 'activities.sock'
        ctrl = ActivitiesController(
            SimpleNamespace(),
            socket_path=sock_path,
            desktop_dirs=[self.apps_dir],
            enable_mpris=False,
        )
        self.addCleanup(ctrl.shutdown)

        client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        client.connect(str(sock_path))
        payload = json.dumps({
            'type': 'upsert', 'id': 'job-vanish', 'label': 'Transient Render',
            'completed': 15, 'total': 100, 'can_stop': True,
        }) + '\n'
        client.sendall(payload.encode())
        _pump_until(lambda: len(ctrl.items()) == 1)
        client.close()
        _pump_until(lambda: len(ctrl.items()) == 0)
        self.assertFalse(ctrl.panel_model()['visible'])

        # Reject mismatched UID from SO_PEERCRED.
        a, b = socket.socketpair()
        self.addCleanup(a.close)
        self.addCleanup(b.close)
        with patch('activities.get_peer_cred', return_value=(1234, os.getuid() + 1, os.getgid())):
            self.assertIsNone(ctrl.accept_peer(a))

    def test_mpris_dedup_and_transport_actions(self):
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        ctrl = ActivitiesController(
            SimpleNamespace(),
            desktop_dirs=[self.apps_dir],
            bus=bus,
            enable_socket=False,
            enable_mpris=True,
        )
        self.addCleanup(ctrl.shutdown)
        player = MockMprisPlayer(bus)
        self.addCleanup(player.stop)
        _pump_until(lambda: any(i.source == 'mpris' for i in ctrl.items()))
        # The player says when it changes, so nothing looks again meanwhile.
        self.assertFalse(ctrl._mpris_retry_timer)

        # Native generic playback activity from the same app is deduplicated behind MPRIS.
        s1, s2 = socket.socketpair()
        self.addCleanup(s1.close)
        self.addCleanup(s2.close)
        peer = _PeerConn(s1, peer_pid=os.getpid(), peer_exe='/usr/bin/LumenListen',
                         peer_cmdline=['/usr/bin/LumenListen'], peer_comm='LumenListen')
        ctrl.handle_peer_message(peer, {
            'type': 'upsert', 'id': 'nat-play', 'app_id': 'org.lumenstep.music',
            'label': 'Listen playback', 'kind': 'playback', 'can_stop': True,
        })
        items = ctrl.items()
        self.assertEqual(len(items), 1)
        mp = items[0]
        self.assertEqual(mp.source, 'mpris')
        self.assertEqual(mp.app_name, 'Listen')
        self.assertEqual(mp.label, 'Midnight City')
        self.assertEqual(mp.fallback_show_id, f'native:{os.getpid()}:nat-play')

        d_play = ctrl.dock_summary('org.lumenstep.music.desktop', window_count=0)
        self.assertTrue(d_play['show_badge'])
        self.assertEqual(d_play['badge'], 'playback')
        self.assertIsNone(d_play['progress'])

        self.assertTrue(ctrl.mpris_action(mp.id, 'next'))
        self.assertTrue(ctrl.mpris_action(mp.id, 'previous'))
        self.assertTrue(ctrl.mpris_action(mp.id, 'pause'))
        _pump_until(lambda: not any(i.source == 'mpris' for i in ctrl.items()))
        self.assertEqual(player.calls, ['Next', 'Previous', 'Pause'])
        player.stop()
        _pump_until(lambda: not ctrl._mpris_players)
        self.assertFalse(ctrl._mpris_retry_timer)

    def test_a_player_that_hangs_never_holds_up_the_shell(self):
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        player = MockMprisPlayer(bus)
        self.addCleanup(player.stop)
        # On the bus, and never answers, like a browser that has frozen.
        flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        hung = Gio.DBusConnection.new_for_address_sync(os.environ['DBUS_SESSION_BUS_ADDRESS'], flags, None, None)
        self.addCleanup(hung.close_sync, None)
        hung.add_filter(lambda _c, message, incoming: None if incoming and message.get_message_type()
                        == Gio.DBusMessageType.METHOD_CALL else message)
        hung.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
                       GLib.Variant('(su)', ('org.mpris.MediaPlayer2.aaa', 0)), None, 0, 1000, None)
        started = time.monotonic()
        ctrl = ActivitiesController(SimpleNamespace(), desktop_dirs=[self.apps_dir], bus=bus,
                                    enable_socket=False, enable_mpris=True)
        self.addCleanup(ctrl.shutdown)
        # The one that answers is there long before the other is given up on.
        _pump_until(lambda: any(i.app_name == 'Listen' for i in ctrl.items()), timeout=1)
        self.assertLess(time.monotonic() - started, 1)
        longest, last = 0, time.monotonic()
        while time.monotonic() - started < 1.2:
            ctrl._on_mpris_props_changed(bus, player.bus.get_unique_name(), None, None, None, None)
            ctrl.refresh_mpris()
            GLib.MainContext.default().iteration(False)
            now = time.monotonic()
            longest, last = max(longest, now - last), now
        self.assertLess(longest, .1)

    def test_reduced_motion_and_bell_isolation(self):
        from notifications import Store
        store = Store()
        self.assertEqual(store.counts(), (0, 0))
        with patch.dict(os.environ, {'LUMEN_REDUCED_MOTION': 'YES'}):
            self.assertTrue(activities.is_reduced_motion())
        ctrl = ActivitiesController(
            SimpleNamespace(),
            desktop_dirs=[self.apps_dir],
            enable_socket=False,
            enable_mpris=False,
        )
        self.addCleanup(ctrl.shutdown)
        ctrl.set_mpris_items_for_test([ActivityItem(
            id='mpris:test', source='mpris', kind='playback',
            app_key='org.lumenstep.music.desktop', app_id='org.lumenstep.music',
            app_name='Listen', icon_key='audio-x-generic', label='Midnight City',
            playback_status='Playing', can_pause=True, started_seq=1,
        )])
        self.assertEqual(store.counts(), (0, 0))  # Activity alone never lights the bell!
        with patch.dict(os.environ, {'LUMEN_REDUCED_MOTION': 'YES'}):
            self.assertTrue(ctrl.panel_model()['reducedMotion'])


def _atspi_names():
    import gi as _gi
    _gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi
    Atspi.init()

    def walk(obj):
        yield obj
        for i in range(obj.get_child_count()):
            ch = obj.get_child_at_index(i)
            if ch:
                yield from walk(ch)

    return [o.get_name() for o in walk(Atspi.get_desktop(0)) if o.get_name()]


def _wait_atspi(substr, timeout=6.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        proc = subprocess.Popen(
            ['python3', '-B', __file__, 'atspi', substr],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        while proc.poll() is None:
            while GLib.MainContext.default().iteration(False):
                pass
            time.sleep(0.02)
        if proc.returncode == 0:
            return
        time.sleep(0.1)
    raise AssertionError(f'AT-SPI label containing {substr!r} not found')


def _run_shell_integration(shell_ui: str):
    import shell

    shots_dir = Path('/shots')
    out_dir = Path('/out')
    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    events_file = out_dir / 'worker-events.log'
    events_file.unlink(missing_ok=True)
    os.environ['LUMEN_ACTIVITIES_SOCKET'] = str(runtime / 'lumen-activities.sock')

    def pump(seconds: float = 0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while GLib.MainContext.default().iteration(False):
                pass
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.015)
        if cond is not None:
            raise AssertionError(f'[{shell_ui}] Timed out waiting for condition')

    def capture(filename: str):
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / filename)], check=True)

    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    mpris = MockMprisPlayer(bus)

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    worker = None
    try:
        pump(6.0, lambda: desktop.layers is not None and bool(desktop.layers.sizes))

        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
            pump(0.35)

        # Wait for MPRIS2 player to appear cleanly.
        pump(4.0, lambda: any(i.source == 'mpris' for i in desktop.activities.items()))

        # Launch real Objective-C LMActivity worker (window closes automatically after 0.45s).
        worker_env = dict(
            os.environ,
            LUMEN_ACTIVITIES_SOCKET=str(runtime / 'lumen-activities.sock'),
            GNUSTEP_USER_ROOT='/tmp/gs-worker',
        )
        worker = subprocess.Popen(
            [
                '/out/LumenVideoEditor',
                '-GSBackend', 'libgnustep-wayland',
                '-GSTheme', '/work/build/Lumen.theme',
                '-GSSuppressAppIcon', 'YES',
                '--events', str(events_file),
                '--completed', '42',
                '--total', '100',
            ],
            env=worker_env,
        )
        pump(6.0, lambda: events_file.exists() and 'window-closed' in events_file.read_text())
        pump(4.0, lambda: any(i.app_key == 'org.lumenstep.videoeditor.desktop' for i in desktop.activities.items()))
        pump(0.45)

        # 1. Verify bell remains unlit (0, 0) while live activities are active!
        assert desktop.notifications.counts() == (0, 0), desktop.notifications.counts()
        assert len(desktop.activities.items()) == 2, desktop.activities.items()
        assert 'org.lumenstep.videoeditor.desktop' in desktop.launcher._transient_order
        assert 'org.lumenstep.music.desktop' in desktop.launcher._transient_order
        print(f'[{shell_ui}] 1. Real Objective-C worker (windowless) + MPRIS2 active; bell unlit (0,0)')

        # 2. Verify AT-SPI summaries for Live Update Pill & Dock slots.
        _wait_atspi('Live activity: Video Editor Exporting Summer Trip 42 percent')
        _wait_atspi('Exporting Summer Trip, 42%')
        _wait_atspi('Playing Midnight City')
        print(f'[{shell_ui}] 2. AT-SPI verified on Live Update Pill and Dock badges')

        # 3. Verify clicking/activating windowless Video Editor dock slot invokes -showWork:.
        desktop.launcher.activate_app('org.lumenstep.videoeditor.desktop')
        pump(2.0, lambda: 'show' in events_file.read_text())
        print(f'[{shell_ui}] 3. Dock activation routed show: to real windowless Objective-C worker')

        # 4. Seed notifications across Needs attention, New, and Earlier so Super+N shows section order.
        desktop.notifications.names.update({
            'org.lumenstep.mail': 'Mail',
            'org.lumenstep.calendar': 'Calendar',
        })
        desktop.notifications.notify(
            ':1.90', 'Calendar', 0, '', 'Disk backup paused', 'Connect your studio drive to resume.',
            ['default', 'Review'], {'desktop-entry': 'org.lumenstep.calendar', 'urgency': 2}, -1,
        )
        desktop.notifications.notify(
            ':1.91', 'Mail', 0, '', 'Maya · North Shore proofs', 'Final print adjustments uploaded.',
            ['default', 'Open'], {'desktop-entry': 'org.lumenstep.mail', 'urgency': 1}, -1,
        )
        earlier_id = desktop.notifications.notify(
            ':1.92', 'Mail', 0, '', 'Studio invoice paid', 'Thanks for the quick turnaround.',
            ['default', 'Open'], {'desktop-entry': 'org.lumenstep.mail', 'urgency': 1}, -1,
        )
        earlier_entry = desktop.notifications.entries[earlier_id]
        earlier_entry.seen = True
        desktop.notifications.stop_cue()
        pump(0.45)
        capture(f'{shell_ui}-activities-panel-dock-light.png')

        # 5. Open Super+N via the Live Update Pill path (expanded + focused on Activities).
        out_name = next(iter(desktop.layers.sizes))
        desktop.layers.panel.dispatch({'kind': 'panelIndicator', 'key': 'activity', 'button': 1, 'output': out_name, 'x': 1100})
        pump(2.0, lambda: desktop.notifications.history is not None)
        pump(0.45)

        h = desktop.notifications.history
        assert h.activities_open is True
        assert len(h.activity_rows) == 2
        assert [r.section for r in h.rows] == ['Needs attention', 'New', 'Earlier']
        assert h.window.get_focus() in [ar.main_btn for ar in h.activity_rows]
        # Verify exact visual ordering inside scrolled list: Needs attention -> Activities -> New -> Earlier.
        children = h.list.get_children()
        idx_att = children.index(h.sections['Needs attention'])
        idx_act = children.index(h.activities_section)
        idx_new = children.index(h.sections['New'])
        idx_ear = children.index(h.sections['Earlier'])
        assert idx_att < idx_act < idx_new < idx_ear, (idx_att, idx_act, idx_new, idx_ear)
        capture(f'{shell_ui}-activities-open-light.png')

        # Dark mode capture with open Activities section, panel pill, and dock badges!
        desktop.toggle_scheme()
        pump(0.55)
        capture(f'{shell_ui}-activities-open-dark.png')
        desktop.toggle_scheme()
        pump(0.4)
        print(f'[{shell_ui}] 4. Live Update Pill opened Super+N focused on Activities (Light & Dark captured)')

        # 6. Mark all seen & Clear earlier MUST NEVER touch live Activities.
        h.mark()
        pump(0.25)
        h.clear()
        pump(0.35)
        assert len(desktop.activities.items()) == 2
        assert len(h.activity_rows) == 2
        assert desktop.notifications.live(earlier_entry) is False
        print(f'[{shell_ui}] 5. Mark all seen & Clear earlier left live Activities untouched')

        # 7. Trigger Pause on MPRIS & Cancel on Video Editor from Activities cards!
        mp_row = next(r for r in h.activity_rows if r.item.source == 'mpris')
        ve_row = next(r for r in h.activity_rows if r.item.app_key == 'org.lumenstep.videoeditor.desktop')
        mp_row.play_btn.clicked()
        pump(3.0, lambda: 'Pause' in mpris.calls and not any(i.source == 'mpris' for i in desktop.activities.items()))

        ve_row.cancel_btn.clicked()
        pump(4.0, lambda: worker.poll() is not None)
        assert worker.returncode == 0, f'Expected clean exit 0, got {worker.returncode}'
        ev_text = events_file.read_text()
        assert 'stop' in ev_text and 'finish' in ev_text, ev_text

        pump(2.0, lambda: len(desktop.activities.items()) == 0)
        pump(0.45)
        assert not desktop.activities.panel_model()['visible']
        assert len(h.activity_rows) == 0
        assert not h.activities_section.get_visible()
        assert 'org.lumenstep.videoeditor.desktop' not in desktop.launcher._transient_order
        assert 'org.lumenstep.music.desktop' not in desktop.launcher._transient_order
        print(f'[{shell_ui}] 6. Pause & Cancel stopped MPRIS + exited worker (rc=0) and cleared all 3 surfaces')

        # 8. Reduce Motion settles Live Update Pill & disclosure in 0 ms!
        desktop.notifications.hide()
        pump(0.2)
        os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
        try:
            desktop.activities.set_mpris_items_for_test([ActivityItem(
                id='mpris:rm', source='mpris', kind='playback',
                app_key='org.lumenstep.music.desktop', app_id='org.lumenstep.music',
                app_name='Listen', icon_key='audio-x-generic', label='Midnight City',
                playback_status='Playing', can_pause=True, started_seq=99,
            )])
            pump(0.2)
            assert desktop.activities.panel_model()['reducedMotion'] is True
            desktop.notifications.toggle(focus_activities=True)
            pump(0.15)
            rh = desktop.notifications.history
            rh.set_activities_open(False)
            assert not rh.activities_revealer._height.active
            assert not rh.activities_chevron.spring.active
            desktop.activities.set_mpris_items_for_test([])
            pump(0.15)
            desktop.notifications.hide()
        finally:
            os.environ.pop('LUMEN_REDUCED_MOTION', None)
        print(f'[{shell_ui}] 7. Reduce Motion (0 ms settle) verified')

        assert desktop.layers is not None
    finally:
        if worker is not None and worker.poll() is None:
            worker.terminate()
            worker.wait(timeout=3)
        mpris.stop()
        desktop.notifications.hide()
        desktop.activities.shutdown()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'unit'
    if mode == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(ActivitiesUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if mode == 'atspi':
        target = sys.argv[2]
        names = _atspi_names()
        if any(target in n for n in names):
            raise SystemExit(0)
        raise SystemExit(1)
    if mode == 'shell':
        _run_shell_integration(sys.argv[2])
    else:
        raise SystemExit(f'Unknown mode: {mode}')
