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
        # The tests below count seconds. Only one is about how often the shell asks.
        often = patch.object(native_layers, 'PING_SECONDS', 1.0)
        often.start()
        self.addCleanup(often.stop)
        self.clock = _FakeClock(100.0)
        self.helpers = []
        self.idle_queue = []
        self.timeouts = []

        self.desktop = types.SimpleNamespace(
            background='Dusk',
            layers=None,
            views={'mon-1': object()},
            global_menu=types.SimpleNamespace(views=[], attach=MagicMock(), current=None),
            launcher=MagicMock(),
            leaving=MagicMock(),
            workspace=MagicMock(),
            switcher=MagicMock(),
            unresponsive=MagicMock(),
            clock_popover=MagicMock(native_output=None),
            settings=types.SimpleNamespace(
                power_controls=types.SimpleNamespace(output=None),
                casting_controls=MagicMock(),
                bluetooth_controls=MagicMock(),
                network_controls=MagicMock(),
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
                reset=MagicMock(),
                dispatch=MagicMock(),
                sections=None,
            ),
        )
        dialogs_patch = patch.object(
            self.nl,
            'NativeDialogs',
            side_effect=lambda layers: types.SimpleNamespace(
                reset=MagicMock(),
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
                keyboard_depth={},
                close_menu=MagicMock(),
                close_stack=MagicMock(),
                dispatch=MagicMock(),
                signature='sig',
                search=None,
            ),
        )
        popen_patch = patch.object(self.nl, 'subprocess', MagicMock(wraps=subprocess, Popen=MagicMock(side_effect=self._spawn_fake_helper)))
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

    def test_reveals_share_one_choice_and_only_the_latest_wallpaper_can_land(self):
        layers = self._make_layers()
        layers.send = MagicMock()
        layers.sizes = {'left': (800, 600), 'right': (640, 480)}
        layers.scales = {'left': 1, 'right': 2}
        submitted = self.desktop.wall_pool.submit
        callbacks = []

        def change(name, **kw):
            self.desktop.background = name
            submitted.side_effect = lambda fn: types.SimpleNamespace(add_done_callback=callbacks.append)
            layers.update_wallpaper(**kw)

        def finish():
            layers.send.reset_mock()
            for cb in reversed(callbacks):
                cb(types.SimpleNamespace(exception=lambda: None, result=lambda: b'png'))
            callbacks.clear()
            self._drain_idle()
            self.assertEqual(layers.send.call_count, 2)
            left, right = [call.kwargs['reveal'] for call in layers.send.call_args_list]
            self.assertEqual(left, right)
            return left

        with patch.object(self.nl.motion, 'reduced', return_value=False) as reduced:
            change('Dawn')
            change('Dusk')
            change('Dawn', x=0, y=.2)
            reveal = finish()
            self.assertEqual((reveal['x'], reveal['y']), (0, .2))
            change('Dusk')
            self.assertNotEqual(finish()['effect'], reveal['effect'])
            change('Dawn', automatic=True)
            self.assertEqual(finish()['effect'], 'dissolve')
            change('Fjord')
            reduced.return_value = True  # Changed while the worker was drawing.
            self.assertEqual(finish(), {})
            change('Prism')
            self.assertEqual(finish(), {})

    def test_folio_reveals_are_shared_and_fall_back_when_disconnected(self):
        layers = self._make_layers()
        layers.sizes = {'left': (600, 400), 'right': (300, 200)}
        layers.scales = {'left': 1, 'right': 2}
        layers.send = MagicMock()
        command = self.desktop.switcher.send_command
        self.desktop.background = 'Dawn'
        frame = {(600, 400): b'decoded'}
        with patch.object(self.nl.motion, 'reduced', return_value=False) as reduced:
            layers.update_wallpaper(folio=True, origin=(87, 47), prepared=frame, preference='iris')
            command.assert_called_once_with('folio-reveal iris local 87 47')
            self.assertEqual(layers.send.call_count, 2)
            self.assertEqual(layers.send.call_args.kwargs['reveal'], {})
            self.desktop.wall_crop = (.1, .5, 2)
            command.return_value = False
            layers.update_wallpaper(folio=True, prepared=frame, preference='light')
            self.assertEqual(layers.send.call_args.kwargs['reveal']['effect'], 'light')
            command.reset_mock()
            for choice in ('off', 'iris'):
                reduced.return_value = choice == 'iris'
                self.desktop.background = choice
                layers.update_wallpaper(folio=True, prepared=frame, preference=choice)
                self.assertEqual(layers.send.call_args.kwargs['reveal'], {})
            command.assert_not_called()

    def test_sleep_freeze_monotonic_jump_keeps_helper(self):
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

        self.assertFalse(layers.recovering)

    def test_a_drop_of_many_files_is_one_event(self):
        layers = self._make_layers()
        helper = self.helpers[-1]
        paths = [f'/home/sam/Pictures/Holiday in the mountains/IMG_{i:04}.jpg' for i in range(2000)]
        with patch.object(layers.launcher, 'dispatch') as dispatch:
            helper.peer.sendall(json.dumps(dict(kind='launcherTrashFiles', paths=paths)).encode() + b'\n')
            deadline = time.monotonic() + 3
            while not dispatch.called and not layers.recovering and time.monotonic() < deadline:
                self._drain_idle()
                time.sleep(.005)
        self.assertFalse(layers.recovering)
        self.assertEqual(dispatch.call_args.args[0]['paths'], paths)

    def test_hung_helper_restarts_after_active_timeout(self):
        """A deadlocked helper during active 1s ticks restarts after 8s."""
        layers = self._make_layers()

        # First tick sends the initial ping.
        self.clock.advance(1.0)
        layers.tick()
        self.assertIs(self.desktop.layers, layers)

        # Next 8 active 1-second ticks with no reply accumulate 8s of silence;
        # the 9th active tick (>8s unanswered) triggers recovery.
        for step in range(8):
            self.clock.advance(1.0)
            layers.tick()
            self.assertIs(self.desktop.layers, layers, f'Restarted early at step {step + 1}')

        self.clock.advance(1.0)
        layers.tick()
        self._drain_idle()
        self.assertIs(self.desktop.layers, layers)
        self.assertTrue(layers.recovering)

    def test_an_idle_shell_asks_every_fourth_second_and_still_finds_one_that_hangs(self):
        with patch.object(self.nl, 'PING_SECONDS', 4.0):
            layers = self._make_layers()
            helper = self.helpers[-1]
            with patch.object(layers, 'send', wraps=layers.send) as send:
                for _ in range(12):
                    self.clock.advance(1.0)
                    layers.tick()
                    if layers.awaiting_ping:
                        self._reply_pong(helper, layers)
                self.assertEqual([c.args[0] for c in send.call_args_list if c.args[0] == 'ping'], ['ping'] * 3)
            seconds = 0
            while not layers.recovering:
                self.clock.advance(1.0)
                layers.tick()
                self._drain_idle()
                seconds += 1
                self.assertLessEqual(seconds, 14)  # Up to 4 until it asks, then over 8 without an answer.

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
        self.assertIsNone(layers.last_resume)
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
        self.assertEqual(layers.last_resume, self.clock())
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

    def test_initial_exec_failure_retries_without_replacing_service(self):
        with patch.object(self.nl.NativeLayers, '_start_helper', side_effect=FileNotFoundError()):
            layers = self._make_layers()
        self.assertTrue(layers.recovering)
        timer, = [t for t in self.timeouts if t[4]]
        timer[4] = False
        self.assertFalse(timer[2](*timer[3]))
        self.assertFalse(layers.recovering)
        self.assertIs(self.desktop.layers, layers)
        self.assertEqual(len(self.helpers), 1)

    def test_bounded_recovery_throttles_crash_loop(self):
        """Transient helper exits during sleep/wake grace recover up to MAX_FAST_RESTARTS."""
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
            self.assertFalse(layers.recovering)

        # A third failure waits out the rolling budget. A failed exec must
        # leave exactly one new retry and shutdown must cancel it.
        self.helpers[-1].kill()
        self._wait_idle_until(lambda: layers.recovering)
        timer, = [t for t in self.timeouts if t[4]]
        self.assertGreaterEqual(timer[1], 60000)
        self.clock.advance(timer[1] / 1000)
        timer[4] = False
        with patch.object(layers, '_start_helper', side_effect=FileNotFoundError()):
            self.assertFalse(timer[2](*timer[3]))
        self.assertTrue(layers.recovering)
        self.assertEqual(len([t for t in self.timeouts if t[4]]), 1)
        layers.stop()
        self.assertFalse(any(t[4] for t in self.timeouts))

    def test_sigkill_restarts_and_rejects_stale_messages(self):
        layers = self._make_layers()
        generation = layers.generation
        layers.dialogs.visible['logout'] = 1
        self.helpers[-1].kill()
        self._wait_idle_until(lambda: layers.recovering)
        self.desktop.leaving.answer.assert_called_once_with(False)
        timer, = [t for t in self.timeouts if t[4]]
        self.assertEqual(timer[1], self.nl.RESTART_DELAY_MS)
        self.assertFalse(timer[2](*timer[3]))
        self.desktop.settings.casting_controls.hide.assert_called_once_with()
        self.desktop.settings.network_controls.hide.assert_called_once_with()
        self.desktop.switcher.resume_dialogs.assert_called_once_with()
        self.desktop.unresponsive.resume_dialog.assert_called_once_with()
        self.desktop.workspace.sync_appearance.assert_called_once_with()
        layers._on_helper_failed(generation)
        layers._dispatch_gen(generation, {'kind': 'panelClick'})
        layers.panel.dispatch.assert_not_called()
        self.assertFalse(layers.recovering)
        self.assertEqual(len(self.helpers), 2)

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
        self.assertEqual(desktop.global_menu.views, [layers.panel])
        self.assertFalse(hasattr(desktop.launcher, 'window'))
        self.assertFalse(hasattr(desktop.settings, 'media_popover'))
        self.assertFalse(hasattr(desktop.tray, 'boxes'))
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
            # All Apps comes before the pins, Settings and Trash after. Center on a tile even
            # when an updated default pin list puts a divider at mid-screen.
            pitch = desktop.preferences.size + 16
            offset = i - len(layers.launcher.keys()) / 2
            point(f'{round((640 + offset * pitch)*1600/1280)} 944')

        # Keep the hover target fixed regardless of clock, tray or hardware.
        sound_hint = 'Output: 40% (USB Headset)\nInput: 100% (Camera microphone)\nWebcam: Integrated Camera'
        send = layers.send

        def fixed_panel(kind, data=b'', **fields):
            if kind == 'panel':
                fields.update(clock='12:00', shortClock='12:00', indicators=[
                    dict(key='sound', width=80, title='Sound', hint=hint)])
                fields.pop('quickSettings', None)   # Its pill would take the pointer.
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
            # The window can be drawn once before the compositor has set the Dock's room aside.
            heights = []

            def settled():
                heights.append(client.get_allocated_height())
                return heights[-1] if len(heights) >= 15 and len(set(heights[-15:])) == 1 else 0
            baseline = wait_for(settled)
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
                    groups=['All Apps'], rows=[], keys=[], query='',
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
        self.assertEqual(desktop.global_menu.views, [layers.panel])
        wait_for(lambda: capture('HEADLESS-2').getpixel((100, 200))[0] > 120)
        wait_for(lambda: has_dock(capture('HEADLESS-2')))

        # A crash cannot authorize logout, drop the app, or leave the
        # session waiting for a decision on a surface that no longer exists.
        probe = shell.Gtk.Window(title='Recovery probe')
        probe.show()
        try:
            wait_for(lambda: any(w.get('title') == 'Recovery probe'
                                 for w in desktop.switcher.live_windows))
            desktop.leaving.request(desktop.leaving.logout_action)
            wait_for(lambda: 'logout' in layers.dialogs.visible)
            old_pid = layers.process.pid
            layers.process.kill()
            wait_for(lambda: not layers.recovering and layers.process.pid != old_pid
                     and layers.sizes.keys() == outputs)
            self.assertIs(desktop.layers, layers)
            self.assertIsNone(desktop.leaving.pending)
            self.assertNotIn('logout', layers.dialogs.visible)
            self.assertIn(b'Recovery probe', subprocess.check_output(['wlrctl', 'toplevel', 'list']))
        finally:
            probe.destroy()
        wait_for(lambda: not desktop.launcher._transient_order)
        wait_for(lambda: has_dock(capture('HEADLESS-2')))
        desktop.launcher.toggle()
        wait_for(lambda: layers.launcher.search is not None)
        pump(.35)
        subprocess.run(['grim', '-s', '1', str(shell.OUT/'native-recovery.png')], check=True)
        desktop.launcher.toggle()
        wait_for(lambda: layers.launcher.search is None)


if __name__ == '__main__':
    unittest.main()
