# SPDX-License-Identifier: GPL-2.0-or-later
"""Local recording consent and the presentation boundary."""
from itertools import combinations
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from capture import Capture
from console_automation import Scheduler
from demo_mode import CHOICES, EVERYTHING, DemoMode
from notification_ui import Notifications
from privacy import PrivacyAccess, PrivacyController


class RecordingConsent(unittest.TestCase):
    def setUp(self):
        self.runtime = Path(self.enterContext(TemporaryDirectory()))
        self.streams = []
        self.alerts = n = Notifications.__new__(Notifications)
        n.runtime = self.runtime
        n._presentation = n.cue = n.history = None
        n.sharing_privacy = n.dnd = False
        n.changed = Mock()
        n.focused = lambda: {}
        self.capture = c = Capture.__new__(Capture)
        self.desktop = d = n.desktop = c.desktop = NS(
            notifications=n, capture=c, assistant=Mock(), widgets=Mock(),
            layers=NS(sizes={'display': (1280, 800)}, recovering=False, panel=NS(popup=None),
                      controls=NS(output=None)), settings=NS(power_controls=NS(output=None)),
            privacy=NS(_stopped=False, refresh_now=Mock(), is_open=lambda: False,
                       snapshot=lambda: dict(active_streams=self.streams)),
            file_manager=NS(_session_modal_blocking=lambda: False))
        c.cli = None
        c.locked = lambda: (self.runtime / 'locked').exists()
        c.stopped = c.error = False
        c.state = 'idle'
        c.prefs = {'kind': 'recording'}
        c.channel = Mock()
        c.screencopy_proc = Mock(pid=72, poll=Mock(return_value=None))
        c.ffmpeg_proc = Mock(pid=73, poll=Mock(return_value=None))
        self.stream = PrivacyAccess('screen', 'Capture', 'Capture', pid=72, stream_id='proc:72:screen')
        self.demo = c.demo = DemoMode(c)
        self.enterContext(patch('notification_ui.Gtk.grab_get_current', return_value=None))

    def start(self, keys=CHOICES):
        self.demo.selected = frozenset(keys)
        self.capture.state = 'idle'
        review = self.demo.request()
        self.assertEqual(review['items'], [CHOICES[k] for k in keys])
        self.assertTrue(self.demo.confirm(review['token']))
        self.capture.state = 'recording'
        self.demo.started()
        self.assertFalse(self.demo.visible())
        self.demo.observed([self.stream, PrivacyAccess('camera', 'Camera', 'Camera')])
        self.alerts.sync_presentation()
        self.assertEqual(self.demo.visible(), frozenset(keys))

    def test_all_subsets_leave_privacy_and_automation_alone(self):
        with self.assertRaises(ValueError):
            self.demo.request()
        for count in range(1, len(CHOICES) + 1):
            for keys in combinations(CHOICES, count):
                with self.subTest(keys=keys):
                    self.start(keys)
                    self.assertTrue(self.alerts.private())
                    self.assertTrue(Scheduler(self.desktop)._blocked())
                    self.assertEqual(self.alerts.hidden('history'), 'history' not in keys)
                    self.assertEqual(bool(self.alerts.quiet()), 'banners' not in keys)
                    self.alerts.dnd = True
                    self.assertTrue(self.alerts.quiet())
                    self.alerts.dnd = False
                    for name in ('widgets', 'assistant'):
                        getattr(self.desktop, name).set_presentation_hidden.assert_called_with(name not in keys)
                    self.demo.revoke()
                    self.alerts.sync_presentation()
                    self.assertTrue(self.alerts.hidden('history'))
                    self.assertTrue(self.alerts.quiet())
                    self.desktop.assistant.set_presentation_hidden.assert_called_with(True)
                    self.desktop.widgets.set_presentation_hidden.assert_called_with(True)

    def test_preferences_are_strict_and_never_activate_a_recording(self):
        path = self.runtime / 'preferences'
        path.write_text('{"history":"true","banners":1,"other":true}')
        prefs = DemoMode(self.capture, path)
        self.assertFalse(prefs.selected)
        prefs.configure('history', True)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        token = prefs.request()['token']
        prefs.configure('titles', True)
        self.assertFalse(prefs.confirm(token))
        self.assertTrue(prefs.confirm(prefs.request()['token']))
        prefs.configure('widgets', True)
        self.assertEqual(prefs.confirmed, {'history', 'titles'})
        self.assertEqual(set(json.loads(path.read_text())), set(CHOICES))
        fresh = DemoMode(self.capture, path)
        self.assertEqual(fresh.selected, {'history', 'titles', 'widgets'})
        self.assertFalse(fresh.confirmed or fresh.visible())

    def test_private_socket_one_use_and_cancellation(self):
        c = self.capture
        c._begin_requested_capture = Mock()
        self.demo.configure('history', True)
        c._dispatch(c.channel, ['reviewDemo', None])
        token = json.loads(c.channel.sendall.call_args.args[0])['demoReview']['token']
        c._dispatch(Mock(), ['confirmDemo', token])
        c._dispatch(c.channel, ['cancelDemo', token])
        self.assertFalse(self.demo.confirm(token))
        c._begin_requested_capture.assert_not_called()
        token = self.demo.request()['token']
        c._dispatch(c.channel, ['confirmDemo', token])
        c._begin_requested_capture.assert_called_once()
        self.assertFalse(self.demo.confirm(token) or self.demo.confirmed)  # failed to start

    def test_overlaps_probe_failure_or_owner_loss_never_resume(self):
        for streams in ([], [self.stream, self.stream],
                        [self.stream, PrivacyAccess('screen', 'Capture', 'Capture', pid=72)],
                        [PrivacyAccess('screen', 'Capture', 'Capture', pid=72, stream_id='pw:72')]):
            self.start()
            self.demo.observed(streams)
            self.demo.observed([self.stream])
            self.assertFalse(self.demo.visible())
        for proc in (self.capture.screencopy_proc, self.capture.ffmpeg_proc):
            self.start()
            proc.poll.return_value = 1
            self.assertFalse(self.demo.visible())
            proc.poll.return_value = None
            self.assertFalse(self.demo.confirmed)
        self.start()
        self.demo.verified_until = 1
        self.demo.observed([self.stream])
        self.assertFalse(self.demo.confirmed)

    def test_stale_and_incomplete_probes_cannot_extend_consent(self):
        self.start()
        p = PrivacyController.__new__(PrivacyController)
        p.desktop = self.desktop
        p._stopped = p._polling = False
        p._pool = Mock()
        p._apply_probe_result = Mock()
        p._merge_leases = list
        self.alerts.poll = self.alerts.sync_presentation
        with patch('privacy.GLib.idle_add', side_effect=lambda callback, arg: callback(arg)):
            p.refresh_now()
            future = p._pool.submit.return_value
            done = future.add_done_callback.call_args.args[0]
            future.result.return_value = dict(accesses=[self.stream], screen_probe_ok=True)
            self.demo.revoke()
            self.start(['widgets'])
            before = self.demo.verified_until
            done(future)
            self.assertEqual(self.demo.verified_until, before)
            p.refresh_now()
            future.result.return_value = dict(accesses=[self.stream], screen_probe_ok=False)
            future.add_done_callback.call_args.args[0](future)
            self.assertFalse(self.demo.confirmed)
            self.desktop.widgets.set_presentation_hidden.assert_called_with(True)

    def test_cancellation_and_stopping_discard_approval(self):
        c = self.capture
        c.elapsed_timer = 0
        c.runtime = self.runtime
        c.reopen = False
        c._update_indicator_tooltip = Mock()
        self.alerts.poll = self.alerts.sync_presentation
        for stage in ('pending', 'picking', 'countdown'):
            self.demo.selected = frozenset(CHOICES)
            self.assertTrue(self.demo.confirm(self.demo.request()['token']))
            c._set_state(stage)
            self.assertFalse(self.demo.visible())
            c._set_state('idle')
            self.assertFalse(self.demo.confirmed)
        self.start()
        c._set_state('saving')
        self.assertFalse(self.demo.confirmed)
        self.desktop.assistant.set_presentation_hidden.assert_called_with(True)
        c._set_state('idle')
        self.desktop.assistant.set_presentation_hidden.assert_called_with(False)

    def test_other_owners_lock_and_panel_failure(self):
        for name in ('sharing', 'presenting', 'locked'):
            self.start()
            marker = self.runtime / name
            marker.touch()
            self.assertFalse(self.demo.visible())
            with self.assertRaises(ValueError):
                self.demo.request()
            marker.unlink()
            self.assertFalse(self.demo.visible())
        self.start()
        self.alerts.set_sharing_privacy(True)
        self.alerts.set_sharing_privacy(False)
        self.assertFalse(self.demo.visible())
        self.start()
        self.desktop.layers.recovering = True
        self.assertFalse(self.demo.visible())
        self.desktop.layers.recovering = False
        self.capture.cli = NS(owner=object())
        with self.assertRaises(ValueError):
            self.demo.request()

    def screen(self, app, **more):
        return PrivacyAccess('screen', app, app, stream_id=app, **more)

    def share(self, *apps):
        self.streams = [self.screen(app) for app in apps]
        self.alerts.sharing_privacy = bool(apps)

    def test_switch_shows_everything_only_to_the_apps_that_already_see_the_screen(self):
        self.assertFalse(self.demo.can_show() or self.demo.show())  # Nothing is shared.
        self.share('cast')
        self.assertTrue(self.demo.can_show())
        self.assertTrue(self.alerts.hidden('history') and self.alerts.cues_hidden())
        self.capture.show_private = Capture.show_private.__get__(self.capture)
        self.alerts.poll = self.alerts.sync_presentation
        self.capture.toggle_private()
        self.assertEqual(self.demo.visible(), EVERYTHING)
        self.assertTrue(EVERYTHING > frozenset(CHOICES))
        self.assertFalse(self.demo.selected)  # Demo Mode's choices are for its own recordings.
        self.assertFalse(any(map(self.alerts.hidden, EVERYTHING)) or self.alerts.cues_hidden() or self.alerts.quiet())
        self.desktop.assistant.set_presentation_hidden.assert_called_with(False)
        self.desktop.widgets.set_presentation_hidden.assert_called_with(False)
        # Agents, automation and chimes go on as on any shared screen.
        self.assertTrue(self.alerts.private() and Scheduler(self.desktop)._blocked())
        self.capture.toggle_private()
        self.assertFalse(self.demo.visible())
        self.desktop.assistant.set_presentation_hidden.assert_called_with(True)
        self.assertTrue(self.demo.show())
        self.share('cast', 'call')
        self.assertFalse(self.demo.visible())
        self.share('cast')
        self.assertFalse(self.demo.visible())  # It never comes back on its own.

    def test_switch_ends_with_sharing_lock_pause_or_the_panel(self):
        def lock():
            (self.runtime / 'locked').touch()

        def lose_panel():
            self.desktop.layers.recovering = True

        def pause():
            self.capture.state = 'paused'

        def record():
            self.capture.state = 'recording'

        for start, end in ((lambda: self.share('cast'), self.share), (lambda: self.share('cast'), lock),
                           (lambda: self.share('cast'), lose_panel), (lambda: self.share('cast'), record),
                           (record, pause), (record, lambda: self.share('cast')),
                           ((self.runtime / 'presenting').touch, (self.runtime / 'presenting').unlink)):
            start()
            self.assertTrue(self.demo.show())
            end()
            self.assertFalse(self.demo.visible())
            self.share()
            self.capture.state = 'idle'
            self.desktop.layers.recovering = False
            for name in ('locked', 'presenting'):
                (self.runtime / name).unlink(missing_ok=True)

    def test_switch_survives_a_screenshot_and_the_shells_own_recorder(self):
        self.share('cast')
        self.assertTrue(self.demo.show())
        with patch('demo_mode._our_child', side_effect=lambda pid: pid == 72):
            self.streams += [self.screen('lumen-screencopy', pid=72), self.screen('Capture', is_lumen_capture=True)]
            self.assertTrue(self.demo.visible())
            self.capture.state = 'capturing'
            self.demo.end_recording()
            self.assertTrue(self.demo.visible())
            self.streams.append(self.screen('lumen-screencopy', pid=99))
            self.assertFalse(self.demo.visible())

    def test_failed_probe_or_a_marker_that_came_and_went_hides_again(self):
        self.share('cast')
        self.alerts.poll = self.alerts.sync_presentation
        p = PrivacyController.__new__(PrivacyController)
        p.desktop = self.desktop
        p._stopped = p._polling = False
        p._pool, p._apply_probe_result = Mock(), Mock()
        with patch('privacy.GLib.idle_add', side_effect=lambda callback, arg: callback(arg)):
            for result, shown in ((dict(accesses=[], screen_probe_ok=True), True),
                                  (dict(accesses=[], screen_probe_ok=False), False), (None, False)):
                self.assertTrue(self.demo.show())
                p.refresh_now()
                future = p._pool.submit.return_value
                future.result.return_value = result
                future.add_done_callback.call_args.args[0](future)
                self.assertEqual(bool(self.demo.visible()), shown)
                self.demo.revoke()
        self.assertTrue(self.demo.show())
        self.alerts.request(None, NS(get_basename=lambda: 'sharing'))
        self.assertFalse(self.demo.visible())


if __name__ == '__main__':
    unittest.main()
