# SPDX-License-Identifier: GPL-2.0-or-later
"""AppKit shell integration on the private two-output labwc in displays-test."""
from io import BytesIO
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import time
import types
import unittest
from unittest.mock import MagicMock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from gi.repository import GLib


class _FakeClock:
    def __init__(self, now=100.0):
        self.now = float(now)

    def __call__(self):
        return self.now

    def advance(self, seconds):
        self.now += float(seconds)
        return self.now


class _FakeHelperProcess:
    def __init__(self, peer_sock):
        self.peer = peer_sock
        self.returncode = None
        self.pid = 42424

    def poll(self):
        return self.returncode

    def wait(self, timeout=None):
        if self.returncode is None:
            self.returncode = 0
        self.close_peer()
        return self.returncode

    def kill(self):
        self.returncode = -signal.SIGKILL
        self.close_peer()

    def exit_with(self, code):
        self.returncode = code
        self.close_peer()

    def close_peer(self):
        if self.peer is not None:
            try:
                self.peer.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                self.peer.close()
            except OSError:
                pass
            self.peer = None


class NativeLayersSleepResumeUnitTests(unittest.TestCase):
    def setUp(self):
        import native_layers

        self.nl = native_layers
        self.clock = _FakeClock(100.0)
        self.helpers = []
        self.idle_queue = []
        self.timeouts = []

        self.desktop = types.SimpleNamespace(
            background='Dusk',
            layers=None,
            views={'mon-1': object()},
            restore_gtk=MagicMock(),
            global_menu=types.SimpleNamespace(views=[], attach=MagicMock(), current=None),
            launcher=MagicMock(),
            leaving=MagicMock(),
            clock_popover=types.SimpleNamespace(native_output=None, dispatch_native=MagicMock()),
            settings=types.SimpleNamespace(
                power_controls=types.SimpleNamespace(output=None),
                stop_microphone=MagicMock(),
            ),
            wall_pool=MagicMock(),
        )

    def _spawn_fake_helper(self, _argv, *, stdin, env):
        dup_fd = os.dup(stdin.fileno())
        peer = socket.socket(fileno=dup_fd)
        proc = _FakeHelperProcess(peer)
        self.helpers.append(proc)
        return proc

    def _drain_idle(self):
        while self.idle_queue:
            fn, args = self.idle_queue.pop(0)
            fn(*args)

    def _make_layers(self, *, system_bus=None):
        def fake_idle_add(fn, *args):
            self.idle_queue.append((fn, args))
            return len(self.idle_queue)

        def fake_timeout_add(delay_ms, fn, *args):
            timer_id = len(self.timeouts) + 1
            self.timeouts.append([timer_id, delay_ms, fn, args, True])
            return timer_id

        def fake_source_remove(timer_id):
            for entry in self.timeouts:
                if entry[0] == timer_id:
                    entry[4] = False

        panel_patch = patch.object(
            self.nl,
            'NativePanel',
            side_effect=lambda layers: types.SimpleNamespace(
                tick=MagicMock(),
                refresh=MagicMock(),
                redraw=MagicMock(),
                stop=MagicMock(),
                dispatch=MagicMock(),
                signature='sig',
                popup=False,
                active=types.SimpleNamespace(grabbed=set()),
                tray=types.SimpleNamespace(stop=MagicMock()),
                tray_key=None,
            ),
        )
        controls_patch = patch.object(
            self.nl,
            'NativeControls',
            side_effect=lambda layers: types.SimpleNamespace(
                tick=MagicMock(),
                fallback=MagicMock(),
                dispatch=MagicMock(),
                sections=None,
            ),
        )
        dialogs_patch = patch.object(
            self.nl,
            'NativeDialogs',
            side_effect=lambda layers: types.SimpleNamespace(
                fallback=MagicMock(),
                dispatch=MagicMock(),
                visible={},
                tiles=None,
            ),
        )
        launcher_patch = patch.object(
            self.nl,
            'NativeLauncher',
            side_effect=lambda layers: types.SimpleNamespace(
                dock=MagicMock(),
                close_menu=MagicMock(),
                dispatch=MagicMock(),
                signature='sig',
                search=None,
            ),
        )
        popen_patch = patch.object(self.nl.subprocess, 'Popen', side_effect=self._spawn_fake_helper)
        idle_patch = patch.object(self.nl.GLib, 'idle_add', side_effect=fake_idle_add)
        timeout_patch = patch.object(self.nl.GLib, 'timeout_add', side_effect=fake_timeout_add)
        remove_patch = patch.object(self.nl.GLib, 'source_remove', side_effect=fake_source_remove)

        for p in (panel_patch, controls_patch, dialogs_patch, launcher_patch,
                  popen_patch, idle_patch, timeout_patch, remove_patch):
            p.start()
            self.addCleanup(p.stop)

        layers = self.nl.NativeLayers(
            self.desktop, '/theme', Path('/nonexistent-root'), {},
            clock=self.clock, system_bus=system_bus,
        )
        self.desktop.layers = layers
        self.addCleanup(self._cleanup_layers, layers)
        return layers

    def _cleanup_layers(self, layers):
        for helper in self.helpers:
            helper.close_peer()
        layers.stop()

    def _read_helper_packet(self, helper):
        helper.peer.settimeout(1.0)
        buf = b''
        while b'\n' not in buf:
            chunk = helper.peer.recv(4096)
            if not chunk:
                break
            buf += chunk
        line, _, _ = buf.partition(b'\n')
        return json.loads(line.decode('utf-8'))

    def _reply_pong(self, helper, layers):
        deadline = time.time() + 1.0
        helper.peer.sendall(b'{"kind":"pong"}\n')
        while time.time() < deadline:
            if not layers.awaiting_ping:
                return
            time.sleep(0.005)
        self.fail('Timed out waiting for NativeLayers.listen() to record pong')

    def test_sleep_freeze_monotonic_jump_does_not_fallback(self):
        """Reproduces Dec 20 (13.65s s2idle monotonic jump) and Dec 19 (7.7s jump)."""
        layers = self._make_layers()
        helper = self.helpers[-1]

        # Normal tick + pong before suspend.
        self.clock.advance(1.0)
        layers.tick()
        self.assertEqual(self._read_helper_packet(helper)['kind'], 'ping')
        self._reply_pong(helper, layers)
        self._drain_idle()

        # Case A: user.slice freezes right after a ping was sent (before pong),
        # and CLOCK_MONOTONIC advances 13.65s across s2idle device suspend/resume.
        self.clock.advance(1.0)
        layers.tick()
        self.assertEqual(self._read_helper_packet(helper)['kind'], 'ping')
        self.assertTrue(layers.awaiting_ping)

        self.clock.advance(13.65)
        layers.tick()
        self.assertIs(self.desktop.layers, layers)
        self.assertTrue(layers.in_sleep_grace())
        self.assertEqual(layers.silence, 0.0)
        self.assertEqual(self._read_helper_packet(helper)['kind'], 'ping')
        self._reply_pong(helper, layers)
        self._drain_idle()

        # Case B: Second suspend/resume cycle (shallow 8.2s s2idle jump + 3503s jump).
        for jump in (8.2, 3503.0, 2.0):
            self.clock.advance(jump)
            layers.tick()
            self.assertIs(self.desktop.layers, layers)
            self.assertEqual(self._read_helper_packet(helper)['kind'], 'ping')
            self._reply_pong(helper, layers)
            self._drain_idle()

        self.desktop.restore_gtk.assert_not_called()

    def test_genuine_helper_hang_triggers_gtk_fallback_after_active_timeout(self):
        """A deadlocked helper during active 1s ticks still falls back after 8s."""
        layers = self._make_layers()

        # First tick sends the initial ping.
        self.clock.advance(1.0)
        layers.tick()
        self.assertIs(self.desktop.layers, layers)

        # Next 8 active 1-second ticks with no reply accumulate 8s of silence;
        # the 9th active tick (>8s unanswered) triggers GTK fallback.
        for step in range(8):
            self.clock.advance(1.0)
            layers.tick()
            self.assertIs(self.desktop.layers, layers, f'Fell back early at step {step + 1}')

        self.clock.advance(1.0)
        layers.tick()
        self._drain_idle()
        self.assertIsNone(self.desktop.layers)
        self.desktop.restore_gtk.assert_called_once()

    def test_idle_callback_delay_does_not_false_positive_when_socket_replied(self):
        """Socket replies update heartbeat immediately even if GLib idle dispatch lags."""
        layers = self._make_layers()
        helper = self.helpers[-1]

        for _ in range(12):
            self.clock.advance(1.0)
            layers.tick()
            self.assertEqual(self._read_helper_packet(helper)['kind'], 'ping')
            # Reply arrives on socket, but we deliberately do NOT drain GLib.idle_add.
            self._reply_pong(helper, layers)
            self.assertIs(self.desktop.layers, layers)

        self.assertGreaterEqual(len(self.idle_queue), 12)
        self._drain_idle()
        self.assertIs(self.desktop.layers, layers)

    def test_prepare_for_sleep_signal_grants_grace_and_unsubscribes(self):
        bus = MagicMock()
        bus.signal_subscribe.return_value = 77
        layers = self._make_layers(system_bus=bus)
        bus.signal_subscribe.assert_called_once()
        callback = bus.signal_subscribe.call_args.args[6]

        callback(bus, 'org.freedesktop.login1', '/org/freedesktop/login1',
                 'org.freedesktop.login1.Manager', 'PrepareForSleep',
                 GLib.Variant('(b)', (True,)))
        self.assertTrue(layers.sleeping)
        self.assertTrue(layers.in_sleep_grace())

        # Ticks while sleeping never accumulate silence even without replies.
        for _ in range(12):
            self.clock.advance(1.0)
            layers.tick()
        self.assertIs(self.desktop.layers, layers)

        layers.panel.redraw.reset_mock()
        callback(bus, 'org.freedesktop.login1', '/org/freedesktop/login1',
                 'org.freedesktop.login1.Manager', 'PrepareForSleep',
                 GLib.Variant('(b)', (False,)))
        self.assertFalse(layers.sleeping)
        self.assertTrue(layers.in_sleep_grace())
        layers.panel.redraw.assert_called_once()

        layers.stop()
        bus.signal_unsubscribe.assert_called_once_with(77)

    def _wait_idle_until(self, predicate):
        deadline = time.time() + 1.0
        while time.time() < deadline:
            self._drain_idle()
            if predicate():
                return
            time.sleep(0.005)
        self._drain_idle()
        self.assertTrue(predicate())

    def test_bounded_wake_recovery_restarts_helper_and_falls_back_when_exhausted(self):
        """Transient helper exits during sleep/wake grace recover up to MAX_WAKE_RESTARTS."""
        layers = self._make_layers()
        layers.prepare_for_sleep(False)
        self.assertEqual(len(self.helpers), 1)

        # Two unexpected helper exits during wake grace recover in place.
        for expected_count in (2, 3):
            current = self.helpers[-1]
            current.exit_with(1)
            self._wait_idle_until(lambda: layers.recovering)
            self.assertIs(self.desktop.layers, layers)

            active_timers = [t for t in self.timeouts if t[4]]
            self.assertEqual(len(active_timers), 1)
            active_timers[0][4] = False
            self.assertFalse(active_timers[0][2](*active_timers[0][3]))
            self.assertFalse(layers.recovering)
            self.assertEqual(len(self.helpers), expected_count)
            self.assertIs(self.desktop.layers, layers)
            self.desktop.restore_gtk.assert_not_called()

        # Third exit within the 60s window exhausts the budget and restores GTK.
        self.helpers[-1].exit_with(1)
        self._wait_idle_until(lambda: self.desktop.layers is None)
        self.desktop.restore_gtk.assert_called_once()

    def test_sigkill_falls_back_immediately_even_during_wake_grace(self):
        layers = self._make_layers()
        layers.prepare_for_sleep(False)
        self.helpers[-1].kill()
        self._wait_idle_until(lambda: self.desktop.layers is None)
        self.assertEqual(len(self.helpers), 1)
        self.desktop.restore_gtk.assert_called_once()

    def test_wake_burst_above_32_messages_does_not_overflow_queue(self):
        layers = self._make_layers()
        for i in range(80):
            layers.send('panel', epoch=i)
        self._drain_idle()
        self.assertIs(self.desktop.layers, layers)


@unittest.skipUnless(os.getenv('LUMEN_PODMAN_INTEGRATION'), 'Requires isolated headless labwc')
class LayerTest(unittest.TestCase):
    def test_layers(self):
        from PIL import Image, ImageChops
        import shell
        from settings import D

        def wait_for(condition):
            deadline = time.monotonic() + 6
            while time.monotonic() < deadline:
                while shell.Gtk.events_pending():
                    shell.Gtk.main_iteration_do(False)
                result = condition()
                if result:
                    return result
                time.sleep(.04)
            self.fail(f'Timed out waiting for {condition}')

        def capture(output):
            frame = subprocess.check_output(['grim', '-o', output, '-s', '1', '-'])
            return Image.open(BytesIO(frame)).convert('RGB')

        def has_dock(image):
            # White envelope centered in the middle tile on both outputs.
            w, h = image.size
            tile = image.crop((w//2-22, h-72, w//2+22, h-32))
            return sum(min(pixel) > 220 for pixel in tile.getdata()) > 50

        backend = D.WlrRandrBackend()
        live = backend.query()
        outputs = {'HEADLESS-1', 'HEADLESS-2'}
        self.assertEqual({o.name for o in live}, outputs)
        self.addCleanup(backend.apply, live, live, include_modes=False)
        # Handle a request written before the monitor is installed, then
        # another delivered through the watch, exactly once each.
        request = shell.OUT / 'show-capture'
        request.touch()
        with patch.dict(os.environ, LUMEN_DESKTOP='1'), patch.object(shell, 'choose_startup_app', return_value=None):
            desktop = shell.Desktop()
        layers = desktop.layers
        self.assertIsNotNone(layers)
        self.addCleanup(lambda: desktop.layers and desktop.layers.stop())
        with patch.object(desktop.capture, 'on_trigger') as trigger:
            wait_for(lambda: trigger.called and layers.sizes.keys() == outputs)
            request.touch()
            wait_for(lambda: trigger.call_count == 2)
            self.assertFalse(request.exists())
        bundles = Path(f'/proc/{layers.process.pid}/maps').read_text()
        self.assertIn('LumenAccessibility.bundle', bundles)
        self.assertNotIn('LumenMenus.bundle', bundles)
        for view in desktop.views.values():
            self.assertEqual((view.wall, view.panel, view.dock), (None, None, None))
        self.assertIsNone(desktop.launcher.window)
        self.assertIsNone(desktop.settings.media_popover)
        self.assertEqual(len(desktop.tray.boxes), 1)
        self.assertFalse(desktop.capture.indicators)
        self.assertFalse(subprocess.check_output(['wlrctl', 'toplevel', 'list']).strip())
        for output in outputs:
            wait_for(lambda: has_dock(capture(output)))
        wait_for(lambda: all(capture(output).getpixel((100, 200))[0] > 30 for output in outputs))
        before = capture('HEADLESS-1')
        desktop.identify(live)
        wait_for(lambda: ImageChops.difference(before, capture('HEADLESS-1'))
                 .crop((565, 310, 715, 410)).getbbox())
        subprocess.run(['grim', '-s', '1', str(shell.OUT/'identify.png')], check=True)
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--off'], check=True)
        wait_for(lambda: layers.sizes.keys() == {'HEADLESS-2'})

        # Drive the actual AppKit window, including cancellation and a
        # reversal. pointer.py normalizes absolute positions to 1600x1000.
        pointer = subprocess.Popen(['python3', '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)
        self.addCleanup(pointer.wait, 3)
        self.addCleanup(pointer.stdin.close)

        def pump(seconds):
            until = time.monotonic() + seconds
            wait_for(lambda: time.monotonic() >= until)

        def point(cmd):
            print(cmd, file=pointer.stdin, flush=True)
            pump(.065)

        def tile(i):
            # All Apps and Settings flank the pins. Center on a tile even
            # when an updated default pin list puts a divider at mid-screen.
            pitch = desktop.preferences.size + 16
            offset = i - (len(layers.launcher.keys()) - 1) / 2
            point(f'{round((640 + offset * pitch)*1600/1280)} 944')

        # Keep the hover target fixed regardless of clock, tray or hardware.
        sound_hint = 'Output: 40% (USB Headset)\nInput: 100% (Camera microphone)\nWebcam: Integrated Camera'
        send = layers.send

        def fixed_panel(kind, data=b'', **fields):
            if kind == 'panel':
                fields.update(clock='12:00', shortClock='12:00', indicators=[
                    dict(key='sound', width=80, title='Sound', hint=hint)])
            send(kind, data, **fields)

        with patch.object(layers, 'send', fixed_panel):
            for name, hint, lines in (
                ('sound', sound_hint, 3),
                ('short', 'Sound muted', 1),
                ('wrapped', 'Output: 40% (External monitor with integrated stereo speakers and microphone)', 2),
            ):
                fixed_panel('panel', **layers.panel.signature)
                pump(.2)
                point('1450 25')
                point('1460 25')
                pump(.7)
                bar = capture('HEADLESS-2').crop((800, 0, 1280, 156))
                bar.save(shell.OUT/f'panel-hint-{name}.png')
                # Ignore isolated wallpaper stars. Each complete line must
                # occupy a separate band of bright pixels with room to spare.
                rows = [y for y in range(42, bar.height)
                        if sum(min(bar.getpixel((x, y))) > 160 for x in range(bar.width)) > 6]
                self.assertTrue(rows, name)
                self.assertGreaterEqual(rows[0], 48, name)
                self.assertEqual(1 + sum(b > a+1 for a, b in zip(rows, rows[1:])), lines, name)
                point('800 500')
        layers.panel.signature = None
        layers.panel.refresh()

        before_order = desktop.dock_names.copy()
        subprocess.run(['wtype', '-k', 'Shift_L'], check=True)
        tile(0)
        point('down')
        tile(2)
        tile(1)
        point('up')
        wait_for(lambda: desktop.dock_names[:2] == before_order[1::-1])
        pump(.3)
        tile(1)
        point('down')
        tile(3)
        subprocess.run(['wtype', '-s', '120', '-k', 'Escape'], check=True)
        pump(.15)
        point('up')
        pump(.3)
        self.assertEqual(desktop.dock_names[:2], before_order[1::-1])
        tile(1)
        point('down')
        tile(0)
        point('up')
        wait_for(lambda: desktop.dock_names == before_order)
        tile(-1)
        point('down')
        point('up')
        wait_for(lambda: layers.launcher.search is not None)
        pump(.3)
        subprocess.run(['wtype', '-s', '120', 'term'], check=True)
        wait_for(lambda: layers.launcher.search['query'] == 'term')
        subprocess.run(['wtype', '-s', '120', '-M', 'ctrl', '-k', 'p', '-m', 'ctrl'], check=True)
        wait_for(lambda: 'Terminal' in desktop.dock_names)
        subprocess.run(['wtype', '-s', '120', '-M', 'ctrl', '-M', 'shift', '-k', 'Left',
                        '-m', 'shift', '-m', 'ctrl'], check=True)
        wait_for(lambda: desktop.dock_names[-2] == 'Terminal')
        subprocess.run(['wtype', '-s', '120', '-M', 'ctrl', '-k', 'p', '-m', 'ctrl'], check=True)
        wait_for(lambda: desktop.dock_names == before_order)
        subprocess.run(['wtype', '-s', '120', '-k', 'Escape'], check=True)
        wait_for(lambda: layers.launcher.search is None)
        self.assertFalse(subprocess.check_output(['wlrctl', 'toplevel', 'list']).strip())

        # Measure the change in work area, independent of the client frame.
        # A small dock frees 8 points. Dodge also frees the bottom margin.
        client = shell.Gtk.Window(title='Work area probe')
        client.set_decorated(False)
        client.maximize()
        client.show()
        try:
            wait_for(lambda: client.get_allocated_width() == 1280)
            baseline = client.get_allocated_height()
            desktop.preferences.update('size', 0)
            wait_for(lambda: client.get_allocated_height() == baseline + 8)
            desktop.preferences.update('dodge', 1)
            wait_for(lambda: client.get_allocated_height() == baseline + 72)

            # The maximized probe overlaps the small dock. Sample the fixed
            # icons away from the pointer, menu and running window's tile.
            def icons():
                return capture('HEADLESS-2').crop((430, 650, 740, 705))

            wait_for(lambda: desktop.launcher._transient_order)
            point('1100 700')
            pump(.4)
            hidden = icons()
            desktop.launcher.focus_request.touch()
            wait_for(lambda: icons() != hidden)
            subprocess.run(['wtype', '-s', '120', '-k', 'Escape'], check=True)
            wait_for(lambda: icons() == hidden)
            point('1100 999')
            pump(.4)
            revealed = icons()
            self.assertNotEqual(hidden, revealed)
            point('1018 948')  # Running probe at the right end of the dock.
            point('rdown')
            point('rup')
            wait_for(lambda: layers.launcher.actions)
            point('1100 810')
            point('wheel-down')
            pump(.4)  # Longer than the compositor's hide animation.
            capture('HEADLESS-2').save(shell.OUT/'dock-menu.png')
            self.assertEqual(icons(), revealed)
            self.assertEqual(client.get_allocated_height(), baseline + 72)
            subprocess.run(['wtype', '-s', '120', '-k', 'Escape'], check=True)
            wait_for(lambda: not layers.launcher.actions and icons() == hidden)

            desktop.preferences.update('dodge', 0)
            desktop.preferences.update('size', 1)
            wait_for(lambda: client.get_allocated_height() == baseline)
            self.assertIn(b'Work area probe', subprocess.check_output(
                ['wlrctl', 'toplevel', 'list', 'state:active']))
        finally:
            client.destroy()
        wait_for(lambda: not desktop.launcher._transient_order)
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--on', '--transform', '90',
                        '--pos', '1280,0', '--scale', '1.5'], check=True)
        wait_for(lambda: layers.sizes.get('HEADLESS-1') == (480, 853))
        wait_for(lambda: layers.scales == {'HEADLESS-1': 2, 'HEADLESS-2': 1})
        wait_for(lambda: has_dock(capture('HEADLESS-1')))
        wait_for(lambda: layers.launcher.overflow.get('HEADLESS-1'))
        self.assertFalse(layers.launcher.overflow['HEADLESS-2'])
        desktop.background = 'Dawn'
        layers.update_wallpaper()
        wait_for(lambda: capture('HEADLESS-2').getpixel((100, 200))[0] > 120)

        # Simulate a cgroup freeze across system suspend/resume where
        # CLOCK_MONOTONIC advanced by >13s while shell.py and LumenShell were
        # frozen, plus a message targeting a vanished connector mid-modeset.
        os.kill(layers.process.pid, signal.SIGSTOP)
        try:
            layers.awaiting_ping = True
            layers.last_tick -= 14.0
            layers.last_reply -= 14.5
        finally:
            os.kill(layers.process.pid, signal.SIGCONT)
        desktop.tick()
        layers.send('launcherResults', output='VANISHED-1', show=True,
                    groups=['All Apps'], rows=[], total=0, query='',
                    group=0, start=0, sequence=1)
        pump(.4)
        self.assertIs(desktop.layers, layers)
        self.assertIsNone(layers.process.poll())
        self.assertTrue(layers.in_sleep_grace())

        # An unexpected non-SIGKILL helper exit during post-wake grace recovers
        # LumenShell in place across both outputs without mapping GTK surfaces.
        old_pid = layers.process.pid
        layers.process.terminate()
        wait_for(lambda: (
            desktop.layers is layers
            and not layers.recovering
            and layers.process.pid != old_pid
            and layers.sizes.keys() == outputs
        ))
        for view in desktop.views.values():
            self.assertEqual((view.wall, view.panel, view.dock), (None, None, None))
        wait_for(lambda: capture('HEADLESS-2').getpixel((100, 200))[0] > 120)
        wait_for(lambda: has_dock(capture('HEADLESS-2')))

        layers.process.kill()
        wait_for(lambda: desktop.layers is None and len(desktop.views) == 2 and all(
            v.bg and v.panel.get_mapped() and v.dock.get_mapped() and v.wall.get_mapped()
            for v in desktop.views.values()))
        self.assertEqual(len(desktop.global_menu.views), 2)
        self.assertTrue(all(v.buttons and v.clock_label.get_text() for v in desktop.views.values()))
        self.assertEqual(len(desktop.tray.boxes), 2)
        self.assertEqual(len(desktop.capture.indicators), 2)
        desktop.launcher.toggle()
        wait_for(lambda: desktop.launcher.window.get_mapped())
        pump(.15)
        subprocess.run(['grim', '-s', '1', str(shell.OUT/'gtk-recovery.png')], check=True)
        desktop.launcher.toggle()
        self.assertFalse(desktop.launcher.window.get_visible())


if __name__ == '__main__':
    unittest.main()
