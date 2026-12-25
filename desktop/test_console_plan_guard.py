# SPDX-License-Identifier: GPL-2.0-or-later
"""Reviewed plan actions with a disposable desktop, profile and seat."""
from datetime import datetime
import json
import os
from pathlib import Path
import socket
import tempfile
import time
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from appearance import VALID_MODES
from capture_cli import packet
import console_scenes as scenes
import console_plans as plans
from console_server import ConsoleServer
from notifications import Store
from preferences import SIZES


class PlanGuard(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, XDG_CONFIG_HOME=str(self.root)))
        self.store = Store(self.root / 'quiet.json')
        self.addCleanup(setattr, self.store, 'dnd', False)
        self.settings = settings = Mock(data={}, channel=None)
        settings.appearance.state = {'mode': 'light', 'tinted': True, 'accent': '456789'}
        settings.appearance.set_mode.side_effect = lambda m: settings.appearance.state.update(mode=m)
        settings.apply_preference.side_effect = lambda key, v: settings.appearance.set_mode(VALID_MODES[v])
        desks = [dict(name='Desk', id=1, index=0), dict(name='1', id=2, index=1)]
        self.ws = Mock(workspaces=desks, active=0, active_id=1, last_switch=dict(seq=4))
        self.server = ConsoleServer.__new__(ConsoleServer)
        self.server.local_plans = {}
        self.server.programs = {'Editor': object()}
        self.desktop = self.server.desktop = NS(
            settings=settings, workspaces=self.ws, notifications=self.store, launcher=Mock(),
            switcher=Mock(), preferences=NS(size=next(iter(SIZES.values())), dodge=False),
            capture=NS(locked=lambda: False), file_manager=NS(_session_modal_blocking=lambda: False),
            open=Mock())

    def preview(self, *argv):
        return self.server.handle(['_plan', 'preview', *argv])['revision']

    def apply(self, *argv, revision=None):
        if revision is None:
            revision = self.preview(*argv)
        return self.server.handle(['_plan', 'apply', revision, *argv])

    def undo(self, result):
        return self.server.handle(['_plan', 'undo', result['undo']])

    def test_closed_command_set_and_stale_review(self):
        for args in (['dev', 'build'], ['open', 'Editor'], ['notes', '../secret.txt'], ['chat', 'new'],
                     ['quiet', '25h'], ['theme', 'invalid'], ['theme', 'dark', '--revision', 'x'],
                     ['audio', 'input', 'mute'], ['bluetooth', 'connect', 'Speaker']):
            with self.subTest(args=args), self.assertRaises(ValueError):
                self.preview(*args)
        revision = self.preview('theme', 'dark')
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.apply('quiet', 'on', revision=revision)
        self.settings.appearance.state['mode'] = 'auto'
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.apply('theme', 'dark', revision=revision)
        self.settings.apply_preference.assert_not_called()
        self.assertFalse(self.store.dnd)

    def test_one_shot_undo_and_later_edits(self):
        result = self.apply('theme', 'dark')
        self.assertFalse(result['requested'])
        self.assertIsNone(self.apply('theme', 'dark')['undo'])
        self.undo(result)
        self.assertEqual(self.settings.appearance.state['mode'], 'light')
        with self.assertRaisesRegex(ValueError, 'expired'):
            self.undo(result)
        result = self.apply('theme', 'dark')
        self.settings.appearance.set_mode('auto')
        with self.assertRaisesRegex(ValueError, 'later'):
            self.undo(result)
        self.assertEqual(self.settings.appearance.state['mode'], 'auto')
        self.settings.appearance.set_mode('dark')
        with self.assertRaisesRegex(ValueError, 'expired'):
            self.undo(result)

    def test_quiet_deadline_not_duration_and_later_timer(self):
        result = self.apply('quiet', '2h')
        deadline = self.store.dnd_until
        self.assertTrue(self.store.dnd)
        self.undo(result)
        self.assertFalse(self.store.dnd)
        self.store.quiet_for(300)
        result = self.apply('quiet', 'off')
        self.assertFalse(self.store.dnd)
        self.undo(result)
        self.assertTrue(self.store.dnd)
        self.assertLess(self.store.dnd_until, deadline)
        result = self.apply('quiet', '2h')
        self.store.quiet_for(123)
        with self.assertRaisesRegex(ValueError, 'later'):
            self.undo(result)
        self.assertTrue(self.store.dnd)

    def test_quiet_until_freezes_the_local_date_and_uses_time_left_at_approval(self):
        def fetch(argv):
            return self.server.handle(argv)

        now = datetime(2026, 12, 31, 14, 30)
        client = self.enterContext(patch('console_plans.datetime', wraps=datetime))
        server = self.enterContext(patch('console_plan_guard.datetime', wraps=datetime))
        clock = self.enterContext(patch('console_plan_guard.time.time'))
        client.now.return_value = server.now.return_value = now
        clock.return_value = now.timestamp()
        rows = plans.parse('Silence notifications until 4pm')
        plan = plans.prepare(rows, fetch)
        self.assertTrue(plan.ready, plan.report())
        self.assertIn('2026-12-31 16:00', plan.steps[0].lines[0])
        self.assertFalse(self.store.dnd)
        clock.return_value += 1800
        plans.validate(plan, fetch)
        self.assertFalse(self.store.dnd)
        result = plans.apply_step(plan, 0, fetch)
        self.assertAlmostEqual(self.store.dnd_until - time.monotonic(), 3600, delta=1)
        self.undo(result)
        self.assertFalse(self.store.dnd)
        clock.return_value += 3601
        with self.assertRaisesRegex(ValueError, 'future'):
            plans.apply_step(plan, 0, fetch)
        client.now.return_value = server.now.return_value = datetime.fromtimestamp(clock.return_value)
        self.assertFalse(plans.prepare([list(plan.steps[0].argv)], fetch).ready)
        tomorrow = plans.prepare(rows, fetch)
        self.assertTrue(tomorrow.ready)
        self.assertIn('2027-01-01 16:00', tomorrow.steps[0].lines[0])
        self.assertFalse(self.store.dnd)

    def test_invalid_ambiguous_and_skipped_deadlines(self):
        with patch.dict(os.environ, TZ='EST5EDT,M3.2.0,M11.1.0'):
            time.tzset()
            self.addCleanup(time.tzset)
            for value in ('2026-03-08T02:30', '2026-11-01T01:30'):
                now = datetime.fromisoformat(value).replace(hour=0)
                with patch('console_plan_guard.datetime', wraps=datetime) as clock, \
                        patch('console_plan_guard.time.time', return_value=now.timestamp()):
                    clock.now.return_value = now
                    with self.assertRaisesRegex(ValueError, 'skipped or repeated'):
                        self.preview('quiet', 'until', value)
        for value in ('4pm', 'never', '2026-12-31T16:00+00:00', '2026-12-31T23:60'):
            with self.assertRaises(ValueError):
                self.preview('quiet', 'until', value)
        self.assertFalse(self.store.dnd)

    def test_workspace_names_are_literal_and_switches_use_ids(self):
        result = self.apply('workspace', 'switch', '1')
        self.ws.switch.assert_called_once_with(ws_id=2)
        self.ws.active_id = 2
        self.ws.last_switch['seq'] += 1
        self.undo(result)
        self.ws.switch.assert_called_with(ws_id=1)
        self.ws.active_id = 1
        result = self.apply('workspace', 'switch', '1')
        self.ws.active_id = 2
        self.ws.last_switch['seq'] += 3
        with self.assertRaisesRegex(ValueError, 'later'):
            self.undo(result)

    def test_exact_application_and_document(self):
        app = Mock()
        app.get_commandline.return_value = 'example'
        app.get_display_name.return_value = 'Editor'
        app.get_filename.return_value = 'editor.desktop'
        self.desktop.launcher.catalog = NS(apps={'editor.desktop': app}, native={})
        revision = self.preview('open', '@editor.desktop')
        self.desktop.launcher.activate_app.assert_not_called()
        app.get_commandline.return_value = 'replaced'
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.apply('open', '@editor.desktop', revision=revision)
        self.assertIsNone(self.apply('open', '@editor.desktop')['undo'])
        self.desktop.launcher.activate_app.assert_called_once_with('editor.desktop')
        notes = self.root / 'My notes.md'
        notes.write_text('Sample')
        revision = self.preview('notes', str(notes))
        notes.write_text('Changed')
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.apply('notes', str(notes), revision=revision)
        self.desktop.open.assert_not_called()
        self.assertIsNone(self.apply('notes', str(notes))['undo'])
        self.desktop.open.assert_called_once_with('Editor', args=['--', str(notes)])
        link = self.root / 'symlink.md'
        link.symlink_to(notes)
        with self.assertRaises(ValueError):
            self.preview('notes', str(link))

    def test_audio_targets_and_undo(self):
        s = self.settings
        a = dict(id='a', label='Speaker', volume=20, mute=False)
        b = dict(a, id='b', label='USB')
        s.data['sink'] = group = dict(devices=[a, b], selected=a)
        review = self.preview('audio', 'volume', '60')
        group['selected'] = b
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.apply('audio', 'volume', '60', revision=review)
        s.set_media_volume.assert_not_called()
        result = self.apply('audio', 'volume', '60')
        s.set_media_volume.assert_called_once_with('sink', 60)
        b['volume'] = 60
        self.undo(result)
        s.set_media_volume.assert_called_with('sink', 20)
        result = self.apply('audio', 'mute')
        group['selected'] = a
        with self.assertRaisesRegex(ValueError, 'later'):
            self.undo(result)
        target = self.server.handle(['audio'])['outputs'][1]['target']
        result = self.apply('audio', 'use', target)
        s.set_media_device.assert_called_once_with('sink', 'b')
        group['selected'] = b
        self.undo(result)
        s.set_media_device.assert_called_with('sink', 'a')

    def test_bluetooth_stale_and_reviewed_target(self):
        service = self.settings.bluetooth_service
        device = dict(path='/fixture', name='Headphones', connected=False, paired=True)
        service.state = dict(present=True, powered=True, myDevices=[device])
        target = self.server.handle(['bluetooth'])['devices'][0]['target']
        args = ('bluetooth', 'connect', target)
        revision = self.preview(*args)
        device['name'] = 'Changed'
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.apply(*args, revision=revision)
        service.connect_device.assert_not_called()
        self.assertTrue(self.apply(*args)['requested'])
        service.connect_device.assert_called_once_with('/fixture')
        device['connected'] = True
        revision = self.preview(*args)
        self.assertFalse(self.apply(*args, revision=revision)['requested'])
        service.connect_device.assert_called_once_with('/fixture')
        device['connected'] = False
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.apply(*args, revision=revision)

    def power(self, **changes):
        state = dict(present=True, hasBattery=True, acOnline=False, device='panel', brightness=60, editable=True,
                     profiles=['power-saver', 'balanced', 'performance'], profile='performance', profileEditable=True,
                     saverActive=False, stayAwakeMode='off', stayAwakeDuration='indefinite',
                     stayAwakeRemaining=None) | changes
        for name in ('PERSONAL', 'SEAT'):
            self.enterContext(patch('settings.' + name, True))
        controls = self.settings.power_controls = Mock(state=state)
        controls.change.side_effect = lambda _, v: state.update(brightness=v)
        controls.change_profile.side_effect = lambda v: state.update(profile=v)
        controls.set_battery_saver.side_effect = lambda v: state.update(saverActive=v)
        controls.set_stay_awake.side_effect = lambda mode, duration=None: state.update(
            stayAwakeMode=mode, stayAwakeDuration=duration)
        return controls

    def test_power_steps_undo_and_keep_later_changes(self):
        controls = self.power()
        state = controls.state
        for args, field, later in ((('profile', 'balanced'), 'profile', 'power-saver'),
                                   (('brightness', '35'), 'brightness', 80),
                                   (('saver', 'on'), 'saverActive', False),
                                   (('awake', '2h'), 'stayAwakeMode', 'unlocked')):
            with self.subTest(args=args):
                before = state[field]
                result = self.apply('power', *args)
                self.assertTrue(result['requested'])
                self.assertNotEqual(state[field], before)
                self.undo(result)
                self.assertEqual(state[field], before)
                result = self.apply('power', *args)
                state[field] = later
                controls.reset_mock()
                with self.assertRaisesRegex(ValueError, 'later'):
                    self.undo(result)
                self.assertFalse(controls.mock_calls)
                state[field] = before
        self.assertIsNone(self.apply('power', 'profile', 'performance')['undo'])
        self.assertIsNone(self.apply('power', 'awake', 'off')['undo'])
        for args in (('keep-unlocked', '1h'), ('keep-unlocked', 'off'), ('awake', 'indefinite'), ('awake', '3h'),
                     ('profile', 'turbo'), ('brightness', '0'), ('kbd-brightness', '10'), ('open',)):
            with self.subTest(args=args), self.assertRaises(ValueError):
                self.preview('power', *args)

    def test_power_reviews_bind_the_target_but_not_a_ticking_timer(self):
        controls = self.power(stayAwakeMode='awake', stayAwakeDuration='1h', stayAwakeRemaining=1200)
        state = controls.state
        revision = self.preview('power', 'awake', 'off')
        state['stayAwakeRemaining'] = 1100
        result = self.apply('power', 'awake', 'off', revision=revision)
        self.assertEqual(result['undo_label'], 'Restore Keep Awake · 1h')
        self.undo(result)
        controls.set_stay_awake.assert_called_with('awake', '1h')
        revision = self.preview('power', 'awake', '2h')
        state['stayAwakeMode'] = 'unlocked'
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.apply('power', 'awake', '2h', revision=revision)
        # Battery Saver dims the display after its own step.
        revision = self.preview('power', 'brightness', '40')
        state['brightness'] = 36
        result = self.apply('power', 'brightness', '40', revision=revision)
        self.assertEqual(result['undo_label'], 'Restore display brightness · 36%')
        revision = self.preview('power', 'brightness', '20')
        state['device'] = 'external'
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.apply('power', 'brightness', '20', revision=revision)

    def test_disconnect_and_access_gates(self):
        result = self.apply('quiet', 'on')
        revision = self.preview('theme', 'dark')
        self.desktop.capture.locked = lambda: True
        with self.assertRaisesRegex(ValueError, 'Unlock'):
            self.undo(result)
        self.desktop.capture.locked = lambda: False
        self.desktop.file_manager._session_modal_blocking = lambda: True
        with self.assertRaisesRegex(ValueError, 'Unlock'):
            self.apply('theme', 'dark', revision=revision)
        self.desktop.file_manager._session_modal_blocking = lambda: False
        self.desktop.switcher.sock = object()
        with self.assertRaisesRegex(ValueError, 'expired'):
            self.undo(result)
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.apply('theme', 'dark', revision=revision)

    def test_scene_output_override_keeps_explicit_microphone_route(self):
        d = self.desktop
        devices = [dict(id=k, label=k.title(), volume=57, mute=True) for k in ('usb', 'internal')]
        for kind in ('sink', 'source'):
            self.settings.data[kind] = dict(selected=devices[0], devices=devices)
        scenes.handle(d, ['scene', 'save', 'Studio'], [])
        scenes.handle(d, ['scene', 'edit', 'Studio', 'audio', 'current'], [])
        for kind in ('sink', 'source'):
            self.settings.data[kind]['selected'] = devices[1]
        plan = ['_plan_scene', 'Studio', 'audio']
        preview = scenes.handle(d, [*plan, '--dry-run'], [])
        self.assertEqual(preview['changes'], ['Input → Usb (usb)'])
        self.settings.data['sink']['selected'] = devices[0]
        scenes.handle(d, [*plan, '--revision', preview['revision']], [])
        self.settings.set_media_device.assert_called_once_with('source', 'usb')
        self.assertNotIn('sink', d.console_undo['routes'])

    def test_scene_mask_and_async_receipt(self):
        d = self.desktop
        scenes.handle(d, ['scene', 'save', 'Writing'], [])
        self.settings.appearance.set_mode('dark')
        self.store.dnd = True
        plan = ['_plan_scene', 'Writing', 'quiet,theme']
        review = scenes.handle(d, [*plan, '--dry-run'], [])
        self.assertFalse(review['changes'])
        with self.assertRaisesRegex(ValueError, 'changed'):
            scenes.handle(d, ['_plan_scene', 'Writing', 'quiet', '--revision', review['revision']], [])
        with self.assertRaises(ValueError):
            scenes.handle(d, ['_plan_scene', 'Writing', 'bogus', '--dry-run'], [])
        plan[2] = 'quiet'
        revision = scenes.handle(d, [*plan, '--dry-run'], [])['revision']
        self.store.dnd = False
        applied = scenes.handle(d, [*plan, '--revision', revision], [])
        self.assertEqual(self.settings.appearance.state['mode'], 'light')
        self.assertNotIn('dnd', d.console_undo['prefs'])
        s = self.server
        s.events, s.glib = Mock(), Mock()
        peer, client = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        self.addCleanup(peer.close)
        self.addCleanup(client.close)
        client.settimeout(.5)
        s.clients, s.waiters = {peer: 1}, set()
        cmd = ['_plan', 'undo', applied['undo']]
        client.send(json.dumps(dict(argv=cmd)).encode())
        self.assertTrue(s._receive(0, 0, peer))
        d.console_undo['receipt'] = 'other'
        d.switcher.snapshot_session.call_args.args[0]([])
        self.assertIn('replaced', packet(client)['error'])
        self.assertEqual(self.settings.appearance.state['mode'], 'light')
        d.console_undo['receipt'] = applied['undo']
        scenes.handle(d, cmd, [])
        self.assertEqual(self.settings.appearance.state['mode'], 'dark')
        with self.assertRaisesRegex(ValueError, 'replaced'):
            scenes.handle(d, cmd, [])
