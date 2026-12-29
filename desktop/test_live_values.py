# SPDX-License-Identifier: GPL-2.0-or-later
"""A level the person sets never jumps back to an older reading, on any surface."""
from concurrent.futures import ThreadPoolExecutor
import contextlib
import io
import json
import os
from pathlib import Path
import socket
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import GLib

import live_values
import media_keys
import power
import settings
import status_controls


class Clock:
    """Timers that run when the test moves the time."""
    def __init__(self):
        self.now, self.timers, self.serial = 100.0, {}, 0

    def later(self, delay, action, *args):
        self.serial += 1
        self.timers[self.serial] = (self.now + delay / 1000, action, args)
        return self.serial

    def cancel(self, timer):
        del self.timers[timer]

    def run(self, milliseconds):
        end = self.now + milliseconds / 1000
        while self.timers and min(self.timers.items(), key=lambda t: (t[1][0], t[0]))[1][0] <= end + 1e-9:
            timer = min(self.timers, key=lambda t: (self.timers[t][0], t))
            due, action, args = self.timers.pop(timer)
            self.now = max(self.now, due)
            assert not action(*args), 'A timer of LiveValues never repeats'
        self.now = end

    def values(self, look=None):
        return live_values.LiveValues(look, clock=lambda: self.now, later=self.later, cancel=self.cancel)


class RuleTests(unittest.TestCase):
    def setUp(self):
        self.clock = Clock()
        self.sent, self.looks = [], []
        self.live = self.clock.values(self.looks.append)

    def write(self, value, **more):
        self.live.write('brightness', value, self.sent.append, device='panel', **more)

    def shown(self, reading, **more):
        return self.live.shown('brightness', reading, device='panel', **more)

    def test_the_shell_waits_as_long_as_the_kit(self):
        tokens = json.loads((Path(__file__).parents[1] / 'docs/hig/tokens.json').read_text())
        self.assertEqual(live_values.GIVE_UP_MS, tokens['time']['valueSettle'])

    def test_an_older_reading_never_wins_and_agreement_ends_the_choice(self):
        self.assertEqual(self.shown(40), 40)
        self.write(80)
        self.assertEqual(self.sent, [80])
        self.assertEqual(self.shown(40), 80)
        self.clock.run(150)
        # 80 read this soon may be from an earlier visit to 80. Keep waiting.
        self.assertEqual([self.shown(80), self.shown(40)], [80, 80])
        self.clock.run(150)
        self.assertEqual(self.shown(80), 80)
        self.assertFalse(self.live.chosen('brightness'))
        self.assertEqual(self.shown(35), 35)
        self.assertFalse(self.clock.timers)

    def test_a_reading_is_judged_by_when_it_was_taken(self):
        self.write(80)
        self.clock.run(400)
        self.assertEqual(self.shown(80, taken=self.clock.now - .3), 80)
        self.assertTrue(self.live.chosen('brightness'))
        self.assertEqual(self.shown(40, taken=self.clock.now - .3), 80)

    def test_a_refused_or_rounded_level_ends_at_the_hardware_once(self):
        self.write(43, within=10)
        self.assertEqual(self.shown(20), 43)
        self.clock.run(250)
        self.assertEqual(self.shown(40), 40)
        self.write(80)
        shown = []
        for _ in range(40):
            shown.append(self.shown(40))
            self.clock.run(50)
        self.assertEqual(sorted(set(shown), key=shown.index), [80, 40])
        self.assertEqual(shown, sorted(shown, reverse=True))
        # Somebody looks again both when it should have settled and when it never did.
        self.assertGreaterEqual(len(self.looks), 3)

    def test_a_drag_writes_evenly_and_always_where_it_ends(self):
        times = []
        for value in range(1, 101):
            self.live.write('brightness', value, lambda level: (times.append(self.clock.now), self.sent.append(level)),
                            device='panel')
            self.assertEqual(self.shown(1), value)
            self.clock.run(8)
        self.clock.run(100)
        self.assertEqual(self.sent[-1], 100)
        self.assertEqual(self.sent, sorted(set(self.sent)))
        gaps = [round((b - a) * 1000) for a, b in zip(times, times[1:])]
        self.assertTrue(all(30 <= gap <= 50 for gap in gaps), gaps)

    def test_another_device_ends_the_choice_and_its_waiting_write(self):
        self.write(50)
        self.write(60)
        self.assertEqual(self.live.shown('brightness', 20, device='other'), 20)
        self.clock.run(5000)
        self.assertEqual(self.sent, [50])

    def test_a_failure_shows_the_hardware_at_once_but_not_over_a_later_choice(self):
        self.live.expect('wireless', True)
        self.live.failed('wireless', True)
        self.assertIs(self.live.shown('wireless', False), False)
        self.live.expect('wireless', True)
        self.live.expect('wireless', False)
        self.live.failed('wireless', True)
        self.assertIs(self.live.shown('wireless', True), False)
        self.live.close()
        self.assertFalse(self.clock.timers)


class Hardware:
    """A backlight and its slow seat helper, with every surface's reading of them."""
    def __init__(self, delay=250, refuse=False, levels=100):
        self.percent, self.delay, self.refuse, self.levels = 40, delay, refuse, levels

    def light(self, *_):
        return dict(device='panel', percent=self.percent, max=self.levels, raw=round(self.percent * self.levels / 100))

    def state(self, *_, **__):
        return dict(battery=dict(present=False, capacity=None, status='None', ac_online=True),
                    backlight=self.light(), kbd_backlight=None, lid={}, external_display=False)

    def request(self, command):
        if command.startswith(b'brightness ') and not self.refuse:
            level = round(int(command.split()[1]) * self.levels / 100)
            GLib.timeout_add(self.delay, setattr, self, 'percent', round(level * 100 / self.levels))


class SurfaceTests(unittest.TestCase):
    """The real panel, Quick Settings and key code on the real main loop."""
    def start(self, **hardware):
        self.hardware = hardware = Hardware(**hardware)
        self.enterContext(patch.multiple(power, read_power_state=hardware.state, read_backlight=hardware.light))
        self.enterContext(patch.object(settings, 'RUNTIME', Path(self.enterContext(tempfile.TemporaryDirectory()))))
        s = self.settings = settings.Settings.__new__(settings.Settings)
        s.live = live_values.LiveValues(s._look_again)
        self.addCleanup(s.live.close)
        s.desktop, s.power_manager, s.battery_saver = Mock(), Mock(), Mock(saver_active=False)
        s.power_manager.snapshot.return_value = None
        s.channel, s.upower, s.data = object(), False, {}
        s.power_profiles = dict(available=False)
        s.request, s.sync_power_indicator, s.refresh_once = hardware.request, Mock(), Mock()
        s.publish = lambda: self.window.append(power.shown_power_state(s.live)['backlight']['percent'])
        self.popover, self.quick, self.window = [], [], []
        layers = s.desktop.layers
        layers.sizes = {'Left': (640, 360)}
        layers.send = lambda kind, **state: self.popover.append(state['brightness'])
        s.power_controls = status_controls.PowerControls(s, lambda: True)
        s.quick_settings = Mock(_is_quick_settings=True)
        s.quick_settings.send_state = lambda: self.quick.append(s.power_controls.state['brightness'])
        s.power_controls.native(layers, dict(kind='panelIndicator', x=420, output='Left'))
        # Unrelated news keeps every surface reading the hardware.
        self.poll = GLib.timeout_add(20, self.unrelated)
        self.addCleanup(lambda: GLib.source_remove(self.poll))

    def unrelated(self):
        self.settings.power_controls.refresh()
        self.settings.level_shown()
        self.settings.publish()
        return True

    def loop(self, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            GLib.MainContext.default().iteration(False)
            time.sleep(.001)

    def moves(self, seen):
        return [value for i, value in enumerate(seen) if not i or value != seen[i - 1]]

    def set(self, value):
        self.settings.power_controls.native(self.settings.desktop.layers, dict(
            kind='powerControls', action='brightness', serial=1, device='panel', value=value))

    def test_a_click_moves_every_surface_once(self):
        self.start()
        self.loop(.1)
        self.set(80)
        self.loop(.9)
        for seen in (self.popover, self.quick, self.window):
            self.assertEqual(self.moves(seen), [40, 80])
        self.settings.power_manager.note_brightness.assert_called_once_with(80)

    def test_a_refused_level_returns_once(self):
        self.start(refuse=True)
        self.loop(.1)
        self.set(80)
        self.loop(1.8)
        for seen in (self.popover, self.quick, self.window):
            self.assertEqual(self.moves(seen), [40, 80, 40])

    def test_a_reported_refusal_does_not_wait(self):
        self.start(refuse=True)
        self.set(80)
        (settings.RUNTIME / 'power-failed').touch()
        self.loop(.4)
        self.assertEqual(self.moves(self.popover), [40, 80, 40])
        self.settings.refresh_once.assert_called_once()
        self.settings.power_manager.note_brightness.assert_not_called()

    def test_a_helper_that_is_gone_or_hangs_never_holds_up_the_desktop(self):
        self.start()
        del self.settings.request
        self.settings.error = Mock()
        self.set(80)
        self.loop(.05)
        self.assertEqual(self.moves(self.popover), [40, 80, 40])
        self.settings.error.assert_called_once()
        self.assertNotIn('Errno', self.settings.error.call_args.args[0])
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as hung:
            hung.bind(str(settings.RUNTIME / 'seat-control'))
            began = time.monotonic()
            with contextlib.redirect_stderr(io.StringIO()):
                answers = [self.settings.request(b'brightness %d' % (level % 100 + 1)) for level in range(600)]
            self.assertLess(time.monotonic() - began, 1)
            self.assertEqual((answers[0], answers[-1]), (True, False))

    def test_failures_share_one_message(self):
        self.start()
        self.settings.error('First.')
        shown = self.settings.error_dialog
        self.settings.error('Second.')
        self.assertIs(self.settings.error_dialog, shown)
        self.assertEqual(shown.get_property('text'), 'Second.')
        shown.destroy()
        self.assertIsNone(self.settings.error_dialog)

    def test_a_coarse_panel_rounds_once(self):
        self.start(levels=10)
        self.set(83)
        self.loop(.9)
        self.assertEqual(self.moves(self.popover), [40, 83, 80])

    def test_keys_count_from_the_level_on_show_and_move_every_surface(self):
        self.start()
        desktop = Mock(settings=self.settings)
        keys = media_keys.MediaKeys(desktop, runtime=settings.RUNTIME, audio_enabled=False, power_enabled=True,
                                    seat_sender=self.hardware.request, mpris=Mock(), osd=Mock())
        self.addCleanup(keys.shutdown)
        self.loop(.05)
        for _ in range(4):
            keys.handle('brightness-up')
            self.loop(.03)
        self.loop(.9)
        self.assertEqual(self.hardware.percent, 60)
        for seen in (self.popover, self.quick):
            self.assertEqual(self.moves(seen), [40, 45, 50, 55, 60])


class ReadingTests(unittest.TestCase):
    """Sound, Wi-Fi and power mode arrive in one status reading."""
    def setUp(self):
        self.clock = Clock()
        s = self.settings = settings.Settings.__new__(settings.Settings)
        s.live = self.clock.values()
        s.data, s.media_errors, s.level_writes = self.reading(), {}, {}
        s.channel, s.output_test = None, None
        s.publish_media, s.refresh_once, s.writes = Mock(), Mock(), Mock()
        s.play_output_feedback = Mock()
        s.writes.submit.side_effect = lambda job: job()
        self.enterContext(patch.object(settings, 'AUDIO', True))
        self.enterContext(patch.object(settings.GLib, 'idle_add', side_effect=lambda job, *args: job(*args)))
        self.command = self.enterContext(patch.object(settings, 'command'))

    def reading(self, volume=30, mute=False, wireless=True, profile='balanced'):
        speaker = dict(id='speaker', label='Speakers', volume=volume, mute=mute, available=True)
        other = dict(id='usb', label='Headset', volume=70, mute=False, available=True)
        return dict(sink=dict(devices=[speaker, other], selected=speaker), volume=volume, mute=mute, wireless=wireless,
                    power_profiles=dict(available=True, profiles=['balanced', 'performance'], active=profile))

    def keep(self, data, age=0):
        self.settings._keep_choices(data, self.clock.now - age)
        return data

    def test_volume_and_mute(self):
        s = self.settings
        for volume in range(31, 61):
            s.set_media_volume('sink', volume)
            self.assertEqual(s.data['volume'], volume)
            self.clock.run(10)
        self.clock.run(60)
        written = [int(call.args[-1][:-1]) for call in self.command.call_args_list]
        self.assertEqual(written[-1], 60)
        self.assertLess(len(written), 12)
        s.set_media_mute('sink', True)
        data = self.keep(self.reading())
        self.assertEqual((data['volume'], data['mute'], data['sink']['selected']['volume']), (60, True, 60))
        # One sound when the drag is over, not one for each step.
        s.play_output_feedback.assert_not_called()
        s._look_again('sink.volume')
        s._look_again('sink.volume')
        s.play_output_feedback.assert_called_once_with('volume', sink_id='speaker', volume=60)
        self.clock.run(500)
        self.assertEqual(self.keep(self.reading(60, True))['volume'], 60)
        self.assertEqual(self.keep(self.reading(20, False))['volume'], 20)

    def test_a_failed_write_shows_the_truth_and_says_so(self):
        self.command.side_effect = OSError('unplugged')
        self.settings.set_media_volume('sink', 90)
        self.assertEqual(self.keep(self.reading())['volume'], 30)
        self.assertIn('sink', self.settings.media_errors)
        self.settings.refresh_once.assert_called_once()

    def test_the_chosen_output_stays_chosen(self):
        self.settings.set_media_device('sink', 'usb')
        data = self.keep(self.reading())
        self.assertEqual((data['sink']['selected']['id'], data['volume']), ('usb', 70))

    def test_wireless_and_power_mode(self):
        s = self.settings
        s.expect_wireless(False)
        s.power_profiles = s.data['power_profiles']
        s.writes.submit = Mock()
        s._write_power_mode('performance', Mock())
        self.clock.run(3000)
        data = self.keep(self.reading())
        self.assertEqual((data['wireless'], data['power_profiles']['active']), (False, 'performance'))
        done = s.writes.submit.return_value.add_done_callback.call_args.args[0]
        done(Mock(exception=lambda: None, result=lambda: False))
        self.assertEqual(self.keep(self.reading())['power_profiles']['active'], 'balanced')
        self.clock.run(6000)
        self.assertIs(self.keep(self.reading())['wireless'], True)

    def test_a_reading_that_fails_does_not_end_all_readings(self):
        s = self.settings
        s.pending, s.look_again, s.revision, s.selected_webcam = False, False, 0, None
        s.pool, s.pulse, s.held, s.update = ThreadPoolExecutor(1), Mock(), Mock(), Mock()
        self.addCleanup(s.pool.shutdown)
        with patch.object(settings, 'status', side_effect=[UnicodeDecodeError('utf-8', b'x', 0, 1, 'bad'), dict(manager=True)]):
            with contextlib.redirect_stderr(io.StringIO()):
                s.refresh(True)
                s.pool.submit(int).result()
                time.sleep(.05)
            self.assertFalse(s.pending)
            s.update.assert_not_called()
            s.refresh(True)
            s.pool.submit(int).result()
            time.sleep(.05)
        s.update.assert_called_once_with(dict(manager=True), 0)

    def test_an_action_during_a_reading_asks_for_another(self):
        s = self.settings
        s.pulse, s.held, s.pool, s.pending, s.look_again = Mock(), Mock(), Mock(), True, False
        s.refresh(True)
        self.assertFalse(s.look_again)
        s.refresh()
        self.assertTrue(s.look_again)
        s.pool.submit.assert_not_called()


class SlowProgramTests(unittest.TestCase):
    """fc-list, wl-copy and wl-paste can take their time. The panel does not wait with them."""
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        for name in ('fc-list', 'wl-copy', 'wl-paste'):
            tool = root / name
            tool.write_text('#!/bin/bash\nsleep .4\n' + {
                'fc-list': "printf 'Hack-Regular\\tHack\\nGeistMonoNFM\\tOther\\n'",
                'wl-copy': f'cat > {root}/copied; [ ! -e {root}/refuse ]',
                'wl-paste': f'cat {root}/copied'}[name] + '\n')
            tool.chmod(0o755)
        self.root = root
        self.enterContext(patch.dict(os.environ, PATH=f'{root}:{os.environ["PATH"]}', WAYLAND_DISPLAY='none'))
        self.enterContext(patch.object(settings, 'TERMINAL', root / 'terminal.json'))
        self.enterContext(patch.object(settings.A, 'discover_font_families', return_value=[]))
        s = self.settings = settings.Settings.__new__(settings.Settings)
        s.desktop, s.displays, s.appearance = Mock(), Mock(), Mock()
        s.desktop.preferences.choices = {}
        s.desktop.mcp.snapshot.return_value = dict(configSnippet='{"lumenstep": 1}')
        s.channel, s.publish, s.undo, s.redo = object(), Mock(), [], []
        s.last, s.note, s.note_page = None, '', 0
        s.pool, s.writes = ThreadPoolExecutor(2), ThreadPoolExecutor(1)
        self.addCleanup(s.pool.shutdown)
        self.addCleanup(s.writes.shutdown)

    def press(self, key, value=''):
        start = time.monotonic()
        self.settings.dispatch(self.settings.channel, [key, value])
        self.assertLess(time.monotonic() - start, .2, f'{key} held up the panel')
        self.assertEqual(self.settings.note, '')

    def until(self, condition):
        end = time.monotonic() + 5
        while not condition():
            self.assertLess(time.monotonic(), end)
            GLib.MainContext.default().iteration(False)
            time.sleep(.002)

    def test_copying_says_so_once_it_is_done(self):
        said = []
        with patch.object(settings, 'say', lambda _s, text, _key='', error=False, **_: text and said.append((text, error))):
            self.press('mcp.copyConfig')
            self.assertEqual(said, [])
            self.until(lambda: said)
            self.assertEqual((self.root / 'copied').read_text(), '{"lumenstep": 1}')
            (self.root / 'refuse').touch()
            self.press('mcp.copyConfig')
            self.until(lambda: len(said) == 2)
        self.assertEqual(said, [('Copied to the clipboard.', False), ('Could not copy. Try again.', True)])

    def test_importing_reads_the_clipboard_and_then_what_was_sent(self):
        taken = self.settings.desktop.assistant.import_external_mcp_json
        (self.root / 'copied').write_text('from the clipboard')
        self.press('assistant.mcpImportClipboard', 'typed')
        self.until(lambda: taken.called)
        taken.assert_called_once_with('from the clipboard')
        (self.root / 'copied').unlink()
        self.press('assistant.mcpImportClipboard', 'typed')
        self.until(lambda: taken.call_count == 2)
        taken.assert_called_with('typed')

    def test_the_terminal_font_is_kept_until_the_fonts_are_listed(self):
        s = self.settings
        settings.TERMINAL.write_text(json.dumps(dict(face='Hack-Regular', size=15)))
        s.monospace, s.faces_known = dict(settings.BUNDLED_MONOSPACE), False
        s._read_terminal_font()
        self.assertEqual(s.terminal, dict(face='Hack-Regular', size=15))
        s.pool.submit(settings.monospace_faces).add_done_callback(lambda t: GLib.idle_add(s._monospace_found, t))
        self.until(lambda: s.publish.called)
        self.assertEqual(s.monospace, {'GeistMonoNFM': 'GeistMono Nerd Font Mono', 'Hack-Regular': 'Hack'})
        self.assertEqual(s.terminal, dict(face='Hack-Regular', size=15))
        # A font that was removed falls back to the bundled one once the list is in.
        settings.TERMINAL.write_text(json.dumps(dict(face='Gone', size=15)))
        s._read_terminal_font()
        self.assertEqual(s.terminal, dict(face='GeistMonoNFM', size=15))


if __name__ == '__main__':
    unittest.main()
