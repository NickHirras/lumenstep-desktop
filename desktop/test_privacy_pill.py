# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless Wayland integration tests for Hardware Privacy Indicator (W2.2)."""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] != ['unit'])

from gi.repository import GLib
import privacy
from privacy_events import CameraWatch, PipeWireWatch


class PrivacyUnitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.apps = self.root / 'applications'
        self.apps.mkdir()
        (self.apps / 'org.mozilla.firefox.desktop').write_text(
            '[Desktop Entry]\nName=Firefox\nExec=firefox %u\nIcon=firefox\nStartupWMClass=firefox\n',
            encoding='utf-8',
        )
        (self.apps / 'sample.voicememo.desktop').write_text(
            '[Desktop Entry]\nName=Voice Memo\nExec=parec\nIcon=audio-input-microphone\n',
            encoding='utf-8',
        )
        (self.apps / 'org.lumenstep.camera.desktop').write_text(
            '[Desktop Entry]\nName=Camera\nExec=LumenCamera\nIcon=camera-web\n',
            encoding='utf-8',
        )
        self.resolver = privacy.DesktopAppResolver(desktop_dirs=[self.apps])

    def tearDown(self):
        self.tmp.cleanup()

    def test_desktop_app_attribution(self):
        # 1. portal_app_id wins
        self.assertEqual(
            self.resolver.resolve(portal_app_id='org.mozilla.firefox', binary='pacat', app_name='pacat')[:2],
            ('org.mozilla.firefox', 'Firefox'),
        )
        # 2. application.id resolves .desktop even when binary is generic parec/pacat
        self.assertEqual(
            self.resolver.resolve(app_id='sample.voicememo', binary='pacat', app_name='pacat')[:2],
            ('sample.voicememo', 'Voice Memo'),
        )
        # 3. Non-generic binary resolves via Exec
        self.assertEqual(
            self.resolver.resolve(binary='/usr/bin/LumenCamera', app_name='')[:2],
            ('org.lumenstep.camera', 'Camera'),
        )
        # 4. Generic wrapper without metadata falls back cleanly, never raw PID
        self.assertEqual(
            self.resolver.resolve(binary='pacat', app_name='pacat', pid=4212)[1],
            'Application',
        )
        # 5. Built-in friendly fallback map
        self.assertEqual(
            self.resolver.resolve(binary='wf-recorder', app_name='wf-recorder')[1],
            'Screen Recorder',
        )

    def test_pulse_source_output_parsing_and_filtering(self):
        sources = [
            {'index': 0, 'name': 'null_out.monitor', 'mute': False, 'monitor_source': 'null_out',
             'state': 'RUNNING', 'properties': {'device.class': 'monitor'}},
            {'index': 1, 'name': 'virtual_mic', 'mute': True, 'monitor_source': '',
             'state': 'RUNNING', 'properties': {'device.class': 'abstract'}},
        ]
        source_outputs = [
            # Valid recording app
            {'index': 10, 'source': 1, 'corked': False, 'resample_method': 'copy',
             'properties': {'application.id': 'sample.voicememo', 'application.process.id': '200',
                            'application.process.binary': 'pacat', 'application.name': 'Voice Memo'}},
            # Monitor source recording -> excluded
            {'index': 11, 'source': 0, 'corked': False, 'resample_method': 'copy',
             'properties': {'application.name': 'Loopback', 'application.process.id': '201'}},
            # Corked stream -> excluded
            {'index': 12, 'source': 1, 'corked': True, 'resample_method': 'copy',
             'properties': {'application.name': 'Paused App', 'application.process.id': '202'}},
            # Internal peak meter -> excluded
            {'index': 13, 'source': 1, 'corked': False, 'resample_method': 'peaks',
             'properties': {'application.name': 'pavucontrol', 'media.name': 'Peak detect',
                            'application.process.id': '203'}},
            {'index': 14, 'source': 1, 'corked': False, 'resample_method': '',
             'properties': {'application.name': 'LumenStep Microphone Test',
                            'application.process.binary': 'mic-peak', 'application.process.id': '204'}},
            # LumenCapture recording stream -> tagged
            {'index': 15, 'source': 1, 'corked': False, 'resample_method': '',
             'properties': {'application.name': 'ffmpeg', 'application.process.id': '999',
                            'application.process.binary': 'ffmpeg'}},
        ]
        accesses, muted, avail = privacy.parse_pulse_source_outputs(
            sources, source_outputs, resolver=self.resolver,
            default_source='virtual_mic', capture_pids={999},
        )
        self.assertTrue(muted)
        self.assertTrue(avail)
        self.assertEqual(len(accesses), 2)
        self.assertEqual(accesses[0].app_name, 'Voice Memo')
        self.assertFalse(accesses[0].is_lumen_capture)
        self.assertEqual(accesses[1].app_name, 'FFmpeg')
        self.assertTrue(accesses[1].is_lumen_capture)

    def test_v4l2_ir_and_metadata_filtering_and_proc_scan(self):
        sysfs = self.root / 'video4linux'
        dev = self.root / 'dev'
        proc = self.root / 'proc'
        for name, label, idx, iface in (
            ('video0', 'Integrated Camera: Integrated C', '0', 'Integrated Camera'),
            ('video1', 'Integrated Camera: Integrated C', '1', 'Integrated Camera'),  # metadata node
            ('video2', 'Integrated IR Camera', '0', 'Integrated IR Camera'),          # IR sensor
            ('video4', 'Lenovo Performance Camera: Leno', '0', 'Lenovo Performance RGB Camera'),
            ('video6', 'Lenovo Performance Camera: Leno', '0', 'Lenovo Performance IR Camera'),
        ):
            d = sysfs / name
            d.mkdir(parents=True)
            (d / 'name').write_text(label + '\n', encoding='utf-8')
            (d / 'index').write_text(idx + '\n', encoding='utf-8')
            (d / 'device').mkdir()
            (d / 'device' / 'interface').write_text(iface + '\n', encoding='utf-8')
        nodes = privacy.discover_camera_nodes(sysfs, dev)
        self.assertEqual(nodes, {
            str(dev / 'video0'): 'Integrated Camera',
            str(dev / 'video4'): 'Lenovo Performance Camera',
        })

        # Fake PID 300 holding video0 and PID 301 holding IR video2
        p300 = proc / '300'
        (p300 / 'fd').mkdir(parents=True)
        (p300 / 'comm').write_text('LumenCamera\n', encoding='utf-8')
        (p300 / 'cmdline').write_bytes(b'/opt/LumenCamera.app/LumenCamera\0')
        os.symlink(str(dev / 'video0'), p300 / 'fd' / '5')

        p301 = proc / '301'
        (p301 / 'fd').mkdir(parents=True)
        (p301 / 'comm').write_text('howdy\n', encoding='utf-8')
        (p301 / 'cmdline').write_bytes(b'/usr/bin/howdy\0')
        os.symlink(str(dev / 'video2'), p301 / 'fd' / '4')

        found = privacy.probe_v4l2_camera_users(
            sysfs, dev, proc, resolver=self.resolver, own_pids=set(),
        )
        self.assertEqual(len(found), 1)
        self.assertEqual(found[0].capability, 'camera')
        self.assertEqual(found[0].app_name, 'Camera')
        self.assertEqual(found[0].pid, 300)

        # Welcome and System Settings open the camera themselves to take the account's
        # picture. Neither has an entry that names its program, and each is still named.
        for pid, program, bundle in ((302, 'LumenWelcome', '/usr/lib/lumenstep/apps/LumenWelcome.app'),
                                     (303, 'LumenSettings', '/opt/LumenSettings.app')):
            entry = proc / str(pid)
            (entry / 'fd').mkdir(parents=True)
            (entry / 'comm').write_text(program + '\n', encoding='utf-8')
            (entry / 'cmdline').write_bytes(f'{bundle}/{program}\0-GSBackend\0libgnustep-wayland\0'.encode())
            os.symlink(str(dev / 'video4'), entry / 'fd' / '9')
        found = privacy.probe_v4l2_camera_users(sysfs, dev, proc, resolver=self.resolver, own_pids=set())
        self.assertEqual({access.pid: access.app_name for access in found},
                         {300: 'Camera', 302: 'Welcome', 303: 'System Settings'})

    def test_screen_probe_reads_arguments_only_for_candidate_or_unknown_exe(self):
        proc = self.root / 'proc'
        for pid, exe, args in (
            (100, 'other', b'ffmpeg\0-f\0x11grab\0'),
            (101, 'ffmpeg', b'ffmpeg\0-f\0x11grab\0'),
            (102, 'ffmpeg', b'ffmpeg\0-f\0wav\0'),
            (103, None, b'/usr/bin/wf-recorder\0'),
        ):
            entry = proc / str(pid)
            entry.mkdir(parents=True)
            if exe:
                (entry / 'exe').symlink_to('/usr/bin/' + exe)
            (entry / 'cmdline').write_bytes(args)
        with patch.object(privacy, '_read_proc_identity', wraps=privacy._read_proc_identity) as read:
            streams = privacy.probe_screen_capture_processes(proc, resolver=self.resolver)
        self.assertEqual({s.pid for s in streams}, {101, 103})
        self.assertEqual({call.args[0].name for call in read.call_args_list}, {'101', '102', '103'})

    def test_pipewire_screencast_and_camera_and_sharing_marker(self):
        pw = [
            {'id': 42, 'type': 'PipeWire:Interface:Node',
             'info': {'state': 'running', 'props': {
                 'media.class': 'Stream/Input/Video',
                 'media.role': 'Screen',
                 'node.name': 'xdg-desktop-portal-screencast',
                 'pipewire.access.portal.app_id': 'org.mozilla.firefox',
                 'application.process.id': '400',
             }}},
            {'id': 43, 'type': 'PipeWire:Interface:Node',
             'info': {'state': 'running', 'props': {
                 'media.class': 'Stream/Input/Video',
                 'node.name': 'v4l2-camera',
                 'application.id': 'org.lumenstep.camera',
             }}},
            {'id': 44, 'type': 'PipeWire:Interface:Node',
             'info': {'state': 'suspended', 'props': {
                 'media.class': 'Stream/Input/Video',
                 'media.role': 'Screen',
             }}},
        ]
        found = privacy.parse_pipewire_nodes(pw, resolver=self.resolver)
        self.assertEqual(len(found), 2)
        self.assertEqual(found[0].capability, 'screen')
        self.assertEqual(found[0].app_name, 'Firefox')
        self.assertTrue(found[0].controllable)
        self.assertEqual(found[0].stop_kind, 'pipewire')
        self.assertEqual(found[0].stop_target, '42')
        self.assertEqual(found[1].capability, 'camera')
        self.assertEqual(found[1].app_name, 'Camera')

        # Even a portal client claiming our helper's PID and name is another stream.
        pw[0]['info']['props']['application.name'] = 'LumenCapture'
        other = privacy.parse_pipewire_nodes(pw, resolver=self.resolver, capture_pids={400})
        self.assertFalse(other[0].is_lumen_capture)

        # Process screen capture probe
        proc = self.root / 'proc_sc'
        p500 = proc / '500'
        p500.mkdir(parents=True)
        (p500 / 'comm').write_text('ffmpeg\n', encoding='utf-8')
        (p500 / 'cmdline').write_bytes(b'ffmpeg\0-f\0x11grab\0-i\0:0.0\0out.mp4\0')
        p501 = proc / '501'
        p501.mkdir(parents=True)
        (p501 / 'comm').write_text('wf-recorder\n', encoding='utf-8')
        (p501 / 'cmdline').write_bytes(b'wf-recorder\0-f\0clip.mp4\0')
        p502 = proc / '502'
        p502.mkdir()
        (p502 / 'comm').write_text('lumen-screencopy')
        (p502 / 'cmdline').write_bytes(b'lumen-screencopy\0')
        # The recorder of Screenshots & Recording, and the same program feeding a cast,
        # which Casting reports itself.
        for pid, args in ((503, b'--h264\0--record\0--cursor\x001\0'), (504, b'--h264\0--size\x001920x1080\0')):
            (proc / str(pid)).mkdir()
            (proc / str(pid) / 'comm').write_text('lumen-screencas')
            (proc / str(pid) / 'cmdline').write_bytes(b'/opt/lumen/lumen-screencast\0' + args)
        sc_found = privacy.probe_screen_capture_processes(proc, resolver=self.resolver, capture_pids={500, 503})
        by_pid = {s.pid: s for s in sc_found}
        self.assertEqual(sorted(by_pid), [500, 501, 502, 503])
        self.assertTrue(by_pid[500].is_lumen_capture)
        self.assertFalse(by_pid[501].is_lumen_capture)
        self.assertFalse(by_pid[502].is_lumen_capture)
        self.assertTrue(by_pid[503].is_lumen_capture)
        self.assertEqual(by_pid[503].app_name, 'Screenshots & Recording')

        # Runtime sharing marker
        rt = self.root / 'rt'
        rt.mkdir()
        (rt / 'sharing').write_text(json.dumps({'app_id': 'org.mozilla.firefox', 'app': 'Firefox'}), encoding='utf-8')
        m_found = privacy.probe_runtime_sharing_marker(rt, resolver=self.resolver)
        self.assertEqual(len(m_found), 1)
        self.assertEqual(m_found[0].capability, 'screen')
        self.assertEqual(m_found[0].app_name, 'Firefox')
        self.assertEqual(m_found[0].stop_kind, 'marker')

    def test_app_microphone_markers(self):
        (self.apps / 'org.lumenstep.assistant.desktop').write_text(
            '[Desktop Entry]\nName=Assistant\nExec=start-assistant\nIcon=org.lumenstep.assistant\n',
            encoding='utf-8')
        probe = lambda: [(a.app_id, a.app_name, a.capability) for a in
                         privacy.probe_runtime_mic_marker(self.root, resolver=self.resolver)]
        self.assertEqual(probe(), [])
        assistant = self.root / 'lumen-assistant-mic.json'
        assistant.write_text(json.dumps({'pid': os.getpid()}), encoding='utf-8')
        self.assertEqual(probe(), [('org.lumenstep.assistant', 'Assistant', privacy.CAP_MIC)])
        (self.root / 'lumen-recorder-mic.json').write_text(json.dumps({'pid': os.getpid()}), encoding='utf-8')
        self.assertEqual([name for _, name, _ in probe()], ['Recorder', 'Assistant'])
        # A marker left by a crash names a process that is gone, and a damaged one is ignored.
        assistant.write_text(json.dumps({'pid': 2 ** 22 + 1}), encoding='utf-8')
        (self.root / 'lumen-recorder-mic.json').write_text('{', encoding='utf-8')
        self.assertEqual(probe(), [])

    def test_recent_linger_expiry_reactivation_and_labels(self):
        tracker = privacy.PrivacyTracker(linger_seconds=5.0)
        mic = privacy.PrivacyAccess('mic', 'org.mozilla.firefox', 'Browser')
        cam = privacy.PrivacyAccess('camera', 'org.mozilla.firefox', 'Browser')
        scr = privacy.PrivacyAccess('screen', 'org.mozilla.firefox', 'Browser', controllable=True)

        snap = tracker.update([mic, cam, scr], now=10.0)
        self.assertEqual(snap['mode'], 'active')
        self.assertEqual(snap['active_caps'], ['mic', 'camera', 'screen'])
        self.assertTrue(snap['screen_sharing'])
        self.assertEqual(snap['accessible_label'], 'Privacy: Browser using Microphone, Camera, and Screen')

        # Drop screen + mic, keep camera active -> screen_sharing clears immediately!
        snap = tracker.update([cam], now=11.0)
        self.assertEqual(snap['mode'], 'active')
        self.assertEqual(snap['active_caps'], ['camera'])
        self.assertEqual(snap['recent_caps'], ['mic', 'screen'])
        self.assertFalse(snap['screen_sharing'])

        # Drop camera -> all recent linger for 5s
        snap = tracker.update([], now=12.0)
        self.assertEqual(snap['mode'], 'recent')
        self.assertFalse(snap['screen_sharing'])
        self.assertIn('used recently by Browser', snap['accessible_label'])
        self.assertAlmostEqual(snap['next_expiry_delay'], 4.0, places=2)

        # At t=16.9 (4.9s after camera closed) camera is still lingering
        snap = tracker.update([], now=16.9)
        self.assertEqual(snap['mode'], 'recent')
        self.assertEqual(snap['recent_caps'], ['camera'])
        self.assertEqual(snap['accessible_label'], 'Privacy: Camera used recently by Browser')

        # At t=17.0 (5.0s after camera closed) pill hides cleanly
        snap = tracker.update([], now=17.0)
        self.assertEqual(snap['mode'], 'hidden')
        self.assertFalse(snap['visible'])

        # Reactivation cancels linger
        tracker.update([cam], now=20.0)
        tracker.update([], now=21.0)
        snap = tracker.update([cam], now=22.0)
        self.assertEqual(snap['mode'], 'active')
        self.assertEqual(snap['recent_caps'], [])

        # Suppress LumenCapture streams when active recording bar is visible
        cap_mic = privacy.PrivacyAccess('mic', 'org.lumenstep.capture', 'Screenshots & Recording', is_lumen_capture=True)
        snap = tracker.update([cap_mic], now=30.0, suppress_lumen_capture=True)
        self.assertEqual(snap['active_caps'], [])

    def test_pipewire_changes_arrive_without_asking_again(self):
        """`pw-dump --monitor` prints everything, then an array of what changed, as PipeWire's own does."""
        def node(number, state):
            return {'id': number, 'type': 'PipeWire:Interface:Node', 'info': {
                'state': state, 'props': {'media.class': 'Stream/Input/Video', 'media.role': 'Screen',
                                          'application.name': 'Call'}}}
        batches = [[node(40, 'suspended'), {'id': 1, 'type': 'PipeWire:Interface:Core', 'info': {}}],
                   [{'id': 60, 'type': 'PipeWire:Interface:Client', 'info': {}}],
                   [node(40, 'running')], [{'id': 40, 'info': None}]]
        script = self.root / 'pw-dump'
        script.write_text('#!/usr/bin/python3\nimport sys\n' + ''.join(
            f'print({json.dumps(json.dumps(b, indent=2))}, flush=True)\nsys.stdin.readline()\n' for b in batches))
        step, told = threading.Event(), []
        read, write = os.pipe()
        self.addCleanup(os.close, write)
        spawn = subprocess.Popen
        with patch('privacy_events.subprocess.Popen',
                   side_effect=lambda argv, **kw: spawn(argv, **dict(kw, stdin=read))):
            watch = PipeWireWatch(lambda: (told.append(1), step.set()), argv=['/usr/bin/python3', str(script)])
            self.addCleanup(watch.stop)
            self.assertTrue(step.wait(10))
        os.close(read)
        running = lambda: privacy.parse_pipewire_nodes(watch.objects() or [], resolver=self.resolver)
        self.assertEqual(running(), [])
        step.clear()
        os.write(write, b'\n')  # A client came and went, as each of our own questions does.
        self.assertFalse(step.wait(.3))
        os.write(write, b'\n')
        self.assertTrue(step.wait(10))
        self.assertEqual([a.app_name for a in running()], ['Call'])
        step.clear()
        os.write(write, b'\n')
        self.assertTrue(step.wait(10))
        self.assertEqual((running(), len(told)), ([], 3))
        step.clear()
        os.write(write, b'\n')  # PipeWire stopped: ask the slow way until it is back.
        self.assertTrue(step.wait(10))
        self.assertIsNone(watch.objects())

    def test_a_camera_that_is_opened_says_so(self):
        dev = self.root / 'dev'
        dev.mkdir()
        (dev / 'video0').touch()
        (dev / 'random').touch()
        told = []
        watch = CameraWatch(lambda: told.append(1), dev_root=dev)
        self.addCleanup(watch.stop)
        self.assertTrue(watch.live)
        (dev / 'random').read_bytes()
        watch.read()
        self.assertEqual(told, [])
        with open(dev / 'video0'):
            watch.read()
            self.assertEqual(len(told), 1)
        watch.read()
        self.assertEqual(len(told), 2)
        (dev / 'video2').touch()  # One is plugged in,
        watch.read()
        told.clear()
        (dev / 'video2').read_bytes()  # and used.
        watch.read()
        self.assertEqual(len(told), 1)

    def test_an_idle_desktop_does_not_look_again_each_second(self):
        backend = privacy.SystemProbeBackend(runtime_dir=self.root)
        backend._has_pactl = backend._has_pw_dump = False
        with patch('privacy.PrivacyController.refresh_now') as refresh:
            control = privacy.PrivacyController(SimpleNamespace(), backend=backend)
            self.addCleanup(control.shutdown)
            if not backend.cameras.live:
                self.skipTest('this container keeps its cameras to itself')
            control._polling = False
            self.assertRegex(control._newest_process(), rb'^\d+$')
            refresh.reset_mock()
            process = self.enterContext(patch.object(control, '_newest_process', return_value=b'4242'))
            recorders = self.enterContext(patch('privacy.probe_screen_capture_processes', return_value=[]))

            def tick():
                control._on_poll_tick()
                control._pool.submit(lambda: None).result(5)
                while GLib.MainContext.default().iteration(False):
                    pass

            tick()  # Nothing was looked at yet.
            refresh.assert_called_once()
            control._watch_streams = False
            tick()
            refresh.assert_called_once()
            recorders.assert_not_called()

            process.return_value = b'4243'  # Another process, but not a recorder. Asking for all would start more.
            tick()
            recorders.assert_called_once()
            refresh.assert_called_once()

            process.return_value = b'4244'
            recorders.return_value = [privacy.PrivacyAccess(capability=privacy.CAP_SCREEN, app_id='kooha',
                                                            app_name='Kooha', stream_id='proc:4244:screen')]
            tick()
            self.assertEqual(refresh.call_count, 2)

            process.return_value = b''  # Nobody can say. Look each second.
            tick()
            tick()
            self.assertEqual(refresh.call_count, 4)

    def test_what_ends_without_an_event_is_watched_until_it_has(self):
        backend = privacy.SystemProbeBackend(runtime_dir=self.root)
        backend._has_pactl = backend._has_pw_dump = False
        control = privacy.PrivacyController(SimpleNamespace(), backend=backend)
        self.addCleanup(control.shutdown)

        def watched(stream_id):
            return control._ends_unsaid(privacy.PrivacyAccess(
                capability=privacy.CAP_MIC, app_id='sample', app_name='Sample', stream_id=stream_id))

        for stream_id in ('proc:12:screen', 'mic-lease:/run/a', 'marker:/run/sharing', 'hook:1'):
            self.assertTrue(watched(stream_id), stream_id)
        for stream_id in ('pw:34:screen', 'v4l2:12:/dev/video0'):
            self.assertFalse(watched(stream_id), stream_id)
        self.assertTrue(watched('pa:7'))        # Nothing says when a microphone is let go,
        backend.pulse.subscription(True)
        self.assertFalse(watched('pa:7'))       # until the subscription does.

    def test_notifications_sharing_dnd_suppression(self):
        from notifications import Store

        store = Store()
        store.names['sample.mail'] = 'Mail'
        store.present = Mock(return_value=True)
        store.present_hazard = Mock(return_value=True)
        store.chime_hazard = Mock(return_value=True)
        store.signal = Mock()

        try:
            self.assertTrue(store.set_sharing_privacy(True))
            self.assertFalse(store.set_sharing_privacy(True))  # idempotent
            # Ordinary notification cue is suppressed while sharing_privacy is True
            store.notify(':1.1', 'Mail', 0, '', 'Hello', 'Secret', [], {'desktop-entry': 'sample.mail'}, -1)
            store.present.assert_not_called()
            # Hazard cue & chime are also suppressed while sharing_privacy is True
            store.system_hazard('battery', summary='Battery low', level='low')
            store.present_hazard.assert_not_called()
            store.chime_hazard.assert_not_called()
            # Clearing sharing_privacy re-enables cues for subsequent arrivals
            self.assertTrue(store.set_sharing_privacy(False))
            store.next_cue = 0
            store.silence.clear()
            store.notify(':1.2', 'Mail', 0, '', 'After', 'Visible', [], {'desktop-entry': 'sample.mail'}, -1)
            store.present.assert_called_once()
        finally:
            for entry in list(store.entries.values()):
                store.close(entry)


def _run_integration(shell_ui: str) -> None:
    import gi
    gi.require_version('Gdk', '3.0')
    gi.require_version('Gio', '2.0')
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gio, GLib, Gtk

    import notifications as notif_mod
    import shell

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    shots_dir = Path('/shots')
    hook_file = runtime / privacy.TEST_HOOK_FILENAME
    os.environ['LUMEN_PRIVACY_TEST'] = '1'
    os.environ['LUMEN_RUN'] = str(runtime)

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
            raise AssertionError(
                f'Timed out; privacy={desktop.privacy.snapshot()}, '
                f'sharing={desktop.notifications.sharing_privacy}'
            )

    def capture(filename: str):
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / filename)], check=True)

    def pa_muted(source_name: str = 'virtual_mic') -> bool:
        out = subprocess.check_output(['pactl', 'get-source-mute', source_name], text=True).strip()
        return 'yes' in out.lower()

    def send_dbus_notification(summary: str):
        flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        bus = Gio.DBusConnection.new_for_address_sync(os.environ['DBUS_SESSION_BUS_ADDRESS'], flags)
        hints = {
            'desktop-entry': GLib.Variant('s', 'sample.mail'),
            'category': GLib.Variant('s', 'email.arrived'),
        }
        replies = []
        bus.call(
            notif_mod.NAME, notif_mod.PATH, notif_mod.NAME, 'Notify',
            GLib.Variant('(susssasa{sv}i)', ('Mail', 0, '', summary, 'Private body', [], hints, -1)),
            GLib.VariantType.new('(u)'),
            Gio.DBusCallFlags.NO_AUTO_START, 2000, None,
            lambda _obj, res: replies.append(res),
        )
        pump(3.0, lambda: bool(replies))
        return bus.call_finish(replies[0]).unpack()[0]

    def write_hook(streams: list[dict]):
        hook_file.write_text(json.dumps({'streams': streams}), encoding='utf-8')
        desktop.privacy.refresh_now()

    with unittest.mock.patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    rec_proc = None
    try:
        pump(4.0, lambda: desktop.layers is not None and bool(desktop.layers.sizes))

        # Ensure initial state is hidden with no active streams
        hook_file.unlink(missing_ok=True)
        desktop.privacy.refresh_now()
        pump(1.5, lambda: desktop.privacy.snapshot()['mode'] == 'hidden')
        assert not desktop.privacy.panel_model()['visible']
        pulse = desktop.settings.pulse
        assert desktop.privacy.backend.pulse is pulse
        pump(3, lambda: pulse._replies is not None and
             ('pactl', '--format=json', 'list', 'source-outputs') in pulse._replies)
        print(f'[{shell_ui}] 1. Hidden idle state verified')

        # 1. Live PulseAudio recording stream (parec) -> green Privacy Pill + AT-SPI label + Mute toggle
        rec_proc = subprocess.Popen(
            [
                'parec', '--device=virtual_mic',
                '--client-name=Voice Memo',
                '--stream-name=Recording',
                '--property=application.id=sample.voicememo',
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        pump(4.0, lambda: 'mic' in desktop.privacy.snapshot()['active_caps'])
        snap = desktop.privacy.snapshot()
        assert snap['mode'] == 'active', snap
        assert 'Voice Memo' in snap['accessible_label'] and 'Microphone' in snap['accessible_label'], snap
        model = desktop.privacy.panel_model()
        assert model['visible'] and model['mode'] == 'active', model
        assert 'Voice Memo' in model['accessibleLabel'], model
        out_name = next(iter(desktop.layers.sizes))
        w = desktop.layers.sizes[out_name][0]
        desktop.privacy.toggle_native(desktop.layers, out_name, max(160, w - 260))
        pump(0.5, lambda: desktop.privacy.is_open())

        # Trigger Mute Microphone and verify real PulseAudio source mute toggles
        assert not pa_muted('virtual_mic'), 'virtual_mic should start unmuted'
        desktop.privacy.toggle_mic_mute()
        pump(2.5, lambda: pa_muted('virtual_mic') and desktop.privacy.snapshot()['mic_muted'])
        # Toggle back to unmuted
        desktop.privacy.toggle_mic_mute()
        pump(2.5, lambda: (not pa_muted('virtual_mic')) and (not desktop.privacy.snapshot()['mic_muted']))
        desktop.privacy.hide()
        pump(0.3)
        # Lose only our private event subscriber. A change made by another
        # client must be picked up on the next poll, then events must resume.
        desktop.privacy._pa_proc.terminate()
        pump(1, lambda: pulse._replies is None)
        subprocess.run(['pactl', 'set-source-mute', 'virtual_mic', '1'], check=True)
        pump(1.8, lambda: desktop.privacy.snapshot()['mic_muted'])
        pump(4, lambda: pulse._replies is not None)
        subprocess.run(['pactl', 'set-source-mute', 'virtual_mic', '0'], check=True)
        pump(2, lambda: not desktop.privacy.snapshot()['mic_muted'])
        print(f'[{shell_ui}] 2. Live parec mic pill, AT-SPI label, and real Mute/Unmute verified')

        # 2. Simultaneous Camera + controllable Screen Share alongside live parec Mic
        write_hook([
            {'capability': 'camera', 'app_id': 'org.lumenstep.camera', 'app_name': 'Camera', 'stream_id': 'test-cam'},
            {'capability': 'screen', 'app_id': 'org.mozilla.firefox', 'app_name': 'Browser',
             'controllable': True, 'stream_id': 'test-screen'},
        ])
        pump(3.0, lambda: set(desktop.privacy.snapshot()['active_caps']) == {'mic', 'camera', 'screen'})
        assert desktop.notifications.sharing_privacy is True, 'Screen sharing must auto-enable notifications privacy'
        assert desktop.notifications.private() is True

        # Send a real D-Bus notification while screen sharing is active -> cue suppressed!
        send_dbus_notification('Confidential message during share')
        pump(0.6)
        assert desktop.notifications.cue is None, f'Notification cue must be suppressed during sharing: {desktop.notifications.cue}'
        # Continuity follows the same answer: what a phone sends now shows nowhere until sharing ends.
        phone = desktop.continuity
        assert phone.sharing_privacy is True, 'Continuity must follow screen sharing'
        photo = phone.downloads_dir / 'Holiday.png'
        photo.parent.mkdir(parents=True, exist_ok=True)
        photo.write_bytes(b'\x89PNG\r\n\x1a\n')
        phone.enabled = True
        phone._paired_peers['pixel'] = {'id': 'pixel', 'name': 'Pixel 9', 'source': 'fixture'}
        phone.receive_file('pixel', photo.as_uri())
        pump(0.4)
        assert desktop.notifications.cue is None and phone.snapshot()['latestDrop'] is None
        waiting = [e for e in desktop.notifications.entries.values() if e.summary == 'Received Holiday.png']
        assert len(waiting) == 1 and not waiting[0].seen, waiting
        assert desktop.settings.quick_settings._modes_state()['sharingPrivacy'] is True
        print(f'[{shell_ui}] 3. Simultaneous Mic+Camera+Screen and automatic sharing DND verified')

        # 2b. The panel shows private content and hides it again without ending the share.
        def indicator():
            return [i['key'] for i in desktop.layers.controls.indicators() if i['key'] in ('showPrivate', 'demoMode')]

        def press(key, output):
            desktop.layers.controls.dispatch(dict(kind='control', key=key, button=1, output=output, x=900))

        view = next(iter(desktop.layers.sizes))
        assert indicator() == ['showPrivate'] and 'Show Private Content' in dict(desktop.build_system_menu())
        assert desktop.assistant._presentation_hidden
        capture('appkit-private-hidden.png')
        press('showPrivate', view)
        assert indicator() == ['demoMode'] and not desktop.assistant._presentation_hidden
        assert desktop.notifications.private() is True and 'Hide Private Content' in dict(desktop.build_system_menu())
        desktop.notifications.next_cue = 0
        send_dbus_notification('Now it may be seen')
        pump(3.0, lambda: desktop.notifications.cue)
        assert desktop.notifications.cue is not None, 'A shown banner must appear on the shared screen'
        pump(0.4)
        capture('appkit-private-shown.png')
        pump(6.0, lambda: desktop.notifications.cue is None)
        desktop.notifications.toggle()
        pump(0.6)
        assert desktop.notifications.history and not desktop.notifications.history.redacted
        capture('appkit-private-shown-history.png')
        desktop.notifications.hide()
        hook_streams = json.loads(hook_file.read_text())['streams']
        write_hook([*hook_streams, {'capability': 'screen', 'app_id': 'sample.mail', 'app_name': 'Mail',
                                    'stream_id': 'second'}])
        pump(3.0, lambda: indicator() == ['showPrivate'])
        assert indicator() == ['showPrivate'], 'One more app that sees the screen must hide private content'
        assert desktop.assistant._presentation_hidden
        write_hook(hook_streams)
        pump(3.0, lambda: len(desktop.privacy.snapshot()['active_streams']) == len(hook_streams) + 1)
        for scheme in ('light', 'dark'):
            if desktop.settings.appearance.effective_scheme() != scheme:
                desktop.toggle_scheme()
                pump(0.5)
            desktop.capture.show_private()
            desktop.privacy.toggle_native(desktop.layers, view, desktop.layers.sizes[view][0] - 280)
            assert desktop.privacy.popover_state()['privateContent'] == 'shown'
            pump(0.6)
            capture(f'appkit-private-popover-{scheme}.png')
            with unittest.mock.patch.object(desktop.layers, 'send', wraps=desktop.layers.send) as sent:
                desktop.privacy.dispatch_native(dict(serial=desktop.privacy.serial, action='togglePrivate'))
            assert 'hidden' in [call.kwargs.get('privateContent') for call in sent.call_args_list]
            desktop.privacy.hide()
        print(f'[{shell_ui}] 3b. Private content shown, hidden and hidden by a second viewer')

        # 3. Capture Light & Dark screenshots of Privacy Pill + open Privacy Popover
        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
            pump(0.5)
        desktop.privacy.sync_appearance()
        out_name = next(iter(desktop.layers.sizes))
        w = desktop.layers.sizes[out_name][0]
        desktop.privacy.toggle_native(desktop.layers, out_name, max(160, w - 280))
        pump(0.6)
        capture('appkit-light-pill-popover.png')
        desktop.toggle_scheme()
        pump(0.6)
        desktop.privacy.sync_appearance()
        pump(0.4)
        capture('appkit-dark-pill-popover.png')
        desktop.privacy.hide()
        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
            pump(0.4)
        print(f'[{shell_ui}] 4. Light & Dark screenshots captured')

        # 4. Trigger Stop Sharing -> screen sharing ends & notification privacy clears
        desktop.privacy.stop_sharing()
        pump(3.0, lambda: 'screen' not in desktop.privacy.snapshot()['active_caps'])
        assert desktop.notifications.sharing_privacy is False, 'Sharing privacy must clear once screen share ends'
        assert phone.sharing_privacy is False and phone.snapshot()['latestDrop']['filename'] == 'Holiday.png'
        # A recording of our own counts as well, paused too, and a presentation.
        for state in ('recording', 'paused', 'idle'):
            desktop.capture._set_state(state)
            assert phone.sharing_privacy is (state != 'idle'), state
        (runtime / 'presenting').touch()
        pump(2.0, lambda: phone.sharing_privacy)
        (runtime / 'presenting').unlink()
        pump(2.0, lambda: not phone.sharing_privacy)
        print(f'[{shell_ui}] 5. Stop Sharing cleared screen share and sharing DND')

        # 5. End remaining Mic + Camera streams -> verify 5-second Recent-access linger then hidden
        rec_proc.terminate()
        try:
            rec_proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            rec_proc.kill()
            rec_proc.wait()
        rec_proc = None
        write_hook([])
        pump(3.0, lambda: desktop.privacy.snapshot()['mode'] == 'recent')
        recent_snap = desktop.privacy.snapshot()
        assert 'used recently' in recent_snap['accessible_label'].lower(), recent_snap
        assert desktop.privacy.panel_model()['mode'] == 'recent'
        # Wait past 5s linger expiry -> pill hides cleanly
        pump(6.5, lambda: desktop.privacy.snapshot()['mode'] == 'hidden')
        assert not desktop.privacy.panel_model()['visible']
        print(f'[{shell_ui}] 6. 5-second Recent-access linger and clean disappearance verified')

        # 6. Reduce Motion (0 ms) check
        os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
        try:
            assert desktop.privacy.is_reduced_motion() is True
            write_hook([{'capability': 'camera', 'app_id': 'org.lumenstep.camera', 'app_name': 'Camera'}])
            pump(2.0, lambda: desktop.privacy.snapshot()['mode'] == 'active')
            assert desktop.privacy.panel_model()['reducedMotion'] is True
            write_hook([])
            pump(1.0, lambda: desktop.privacy.snapshot()['mode'] == 'recent')
        finally:
            os.environ.pop('LUMEN_REDUCED_MOTION', None)
        print(f'[{shell_ui}] 7. Reduce Motion (0 ms) settle verified')

        assert desktop.layers is not None, 'AppKit layers dropped during privacy pill test'
    finally:
        if rec_proc is not None and rec_proc.poll() is None:
            rec_proc.terminate()
            try:
                rec_proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                rec_proc.kill()
        hook_file.unlink(missing_ok=True)
        desktop.privacy.shutdown()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    import unittest.mock
    if len(sys.argv) >= 2 and sys.argv[1] == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(PrivacyUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    _run_integration(sys.argv[1])
