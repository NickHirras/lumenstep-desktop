# SPDX-License-Identifier: GPL-2.0-or-later
"""Isolated desktop console tests. No session bus or real profile."""
import json
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('GtkLayerShell', '0.1')
import console_scenes as scenes


def window(wid=19, app='LumenEditor', **changes):
    win = dict(id=wid, title='Confidential.md', app_id=app, placement=[42, 1200, 900, 90, 90, 630, 404],
               workspace=0, focused=True, minimized=False, omnipresent=False, output='DP-1')
    return win | changes


class ScenesTest(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict('os.environ', XDG_CONFIG_HOME=root))
        self.path = Path(root) / 'lumenstep/scenes.json'
        self.document = Path(root) / 'Writing notes.md'
        self.wins = [window()]
        desks = [dict(name=n, number=i+1, index=i, id=i+21, active=i == 0, windows=1)
                 for i, n in enumerate(('Workspace 1', 'Work'))]
        self.ws = Mock(workspaces=desks, active=0, active_id=21, count=2, max_count=8, last_switch=dict(seq=0))
        appearance = NS(state=dict(mode='dark'))
        appearance.set_mode = lambda m: appearance.state.update(mode=m)
        notifications = NS(dnd=True)
        notifications.set_preference = lambda k, v: setattr(notifications, k, v)
        self.sw = Mock()
        self.sw.resolver.display_name.side_effect = lambda app, *_: app.removeprefix('Lumen')
        self.sw.send_command.return_value = True
        self.desktop = NS(workspaces=self.ws, switcher=self.sw,
                          capture=NS(locked=lambda: False), file_manager=NS(_session_modal_blocking=lambda: False),
                          settings=NS(appearance=appearance, channel=None, data={}), notifications=notifications,
                          workspace=NS(builtins={'lumeneditor': 'Editor'}, app_ids={'Editor': 'LumenEditor'}),
                          apps={}, open=Mock(),
                          tile_pairs=NS(_next_restore_label=lambda: 123456))

    def command(self, *args):
        return scenes.handle(self.desktop, list(args), self.wins)

    def calls(self):
        return [args[0][0] for args in self.sw.send_command.call_args_list]

    def test_workspace_identity_and_window_refs(self):
        self.assertEqual(self.command('workspace')['active'], 1)
        self.command('workspace', 'switch', '@Work')
        self.ws.switch.assert_called_once_with(ws_id=22)
        self.command('workspace', 'rename', '1', 'Lab')
        self.ws.rename.assert_called_once_with(0, 'Lab')
        self.command('workspace', 'create', 'Research')
        self.ws.create.assert_called_once_with('Research')
        self.assertEqual(self.command('windows')['windows'][0]['id'], 19)
        self.command('windows', 'move', '@Editor', '2')
        self.ws.move_window.assert_called_once_with(19, index=1, follow=False)
        self.wins.append(window(20))
        with self.assertRaisesRegex(ValueError, 'Multiple'):
            self.command('windows', 'focus', 'Editor')
        self.command('windows', 'focus', '@20')
        self.sw.focus_view.assert_called_once_with(20)
        with self.assertRaises(ValueError):
            self.command('workspace', 'switch', '0')
        with self.assertRaises(ValueError):
            self.command('workspace', 'create', 'a\nb')

    def test_complementary_cells_share_label_and_cuts(self):
        tile = [736, 0, 0, 2345678, 4000000, 3000000]
        self.wins.append(window(20, 'LumenFiles', tile=tile))
        with self.assertRaisesRegex(ValueError, 'occupied'):
            self.command('windows', 'tile', '19', 'left')
        self.assertEqual(self.calls(), [])
        self.command('windows', 'tile', '19', 'right')
        self.assertTrue(self.calls()[-2].endswith('123456 0 1 2345678 4000000 3000000'))
        self.assertTrue(self.calls()[-1].endswith('123456 0 0 2345678 4000000 3000000'))

    def test_capture_excludes_private_and_ambiguous_data(self):
        self.wins.extend([window(24, 'LumenTerminal'), window(25, 'LumenTerminal'),
                          window(23, 'LumenCamera'), window(26, 'Mail', fullscreen=True),
                          window(30, 'Settings', minimized=True), window(31, 'Browser', workspace=1)])
        self.wins[0]['tile'] = [736, 0, 0, 3000000, 4000000, 3000000]
        self.command('scene', 'save', 'Writing')
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        saved = self.path.read_text()
        for key in ('Confidential', '736', 'pid', 'title', 'Terminal', 'Camera', 'Browser', 'Settings'):
            self.assertNotIn(key, saved)
        self.assertEqual(self.command('scene', 'list')['scenes'], ['Writing'])
        self.assertIn('LumenEditor · left', self.command('scene', 'show', 'Writing')['lines'])
        with self.assertRaises(ValueError):
            self.command('scene', 'save', 'Writing')
        self.command('scene', 'remove', 'Writing')
        self.assertEqual(self.command('scene')['scenes'], [])

    def test_same_app_windows_follow_identity_and_skip_replacements(self):
        self.wins.append(window(21, maximized=True))
        other = self.wins[1]
        saved = self.command('scene', 'save', 'Pair')
        self.assertEqual(saved['skipped'], [])
        self.assertIn('2 windows · this session only', saved['lines'][1])
        self.assertEqual(saved['scene']['windows'], [])
        self.assertEqual(saved['scene']['session_count'], 2)
        self.assertNotIn('LumenEditor', self.path.read_text())
        self.assertIn('@21 LumenEditor · maximized · this session only',
                      self.command('scene', 'show', 'Pair')['lines'])
        self.wins.reverse()
        other.update(title='A different name', maximized=False)
        self.wins[1]['maximized'] = True
        args = ('scene', 'apply', 'Pair')
        preview = self.command(*args, '--dry-run')
        self.assertIn('@21 Editor → Workspace 1 · maximized', preview['changes'])
        self.assertIn('@19 Editor → Workspace 1 · floating', preview['changes'])
        self.wins[1] = window(25, maximized=True)
        with self.assertRaisesRegex(ValueError, 'Preview'):
            self.command(*args, '--revision', preview['revision'])
        self.assertEqual(self.calls(), [])
        result = self.command(*args)
        self.assertIn('original window closed', result['skipped'][0])
        self.assertEqual(len(self.calls()), 1)
        self.assertTrue(self.calls()[0].startswith('restore_view 21 '))
        self.assertTrue(self.calls()[0].endswith(' 1 0'))
        other['maximized'] = True
        self.command('undo')
        self.assertEqual(len(self.calls()), 2)
        self.assertTrue(self.calls()[1].startswith('restore_view 21 '))
        self.assertTrue(self.calls()[1].endswith(' 0 0'))

    def test_scene_of_an_earlier_release_finds_its_workspace(self):
        self.command('scene', 'save', 'Writing')
        library = json.loads(self.path.read_text())
        library['scenes']['Writing']['desk'] = 'Desk 1'
        self.path.write_text(json.dumps(library))
        self.assertIn('Workspace 1', self.command('scene', 'show', 'Writing')['lines'][0])
        self.command('scene', 'apply', 'Writing', '--dry-run')

    def test_single_window_stays_bound_when_another_opens(self):
        self.command('scene', 'save', 'Single')
        self.wins[0]['placement'][3] = 123
        self.wins.insert(0, window(29, maximized=True))
        result = self.command('scene', 'apply', 'Single')
        self.assertEqual(result['skipped'], [])
        self.assertEqual(self.calls(), ['restore_view 19 42 1200 900 90 90 630 404 0 0'])

    def test_bad_session_only_targets_are_skipped(self):
        self.wins.extend([window(20, tile=[1, 0, 4, 0, 0, 0]), window(19)])
        saved = self.command('scene', 'save', 'Invalid')
        self.assertEqual(len(saved['skipped']), 3)
        self.assertEqual(self.command('scene', 'apply', 'Invalid')['changes'], [])
        self.assertEqual(self.calls(), [])

    def test_named_layout_across_shell_restart(self):
        self.wins.extend([window(23, 'Files'), window(25, 'Files')])
        self.command('scene', 'save', 'Pair')
        # A new shell has only the v1 file. Never guess which Files window survived.
        del self.desktop.console_scene_bindings
        self.wins = [window(33, maximized=True), window(23, 'Files', maximized=True)]
        result = self.command('scene', 'apply', 'Pair')
        self.assertIn('original session', result['skipped'][0])
        self.assertEqual(len(self.calls()), 1)
        self.assertTrue(self.calls()[0].startswith('restore_view 33 '))
        self.wins.append(window(34, maximized=True))
        self.assertIn('multiple matching windows',
                      self.command('scene', 'apply', 'Pair')['skipped'][-1])
        self.assertEqual(len(self.calls()), 1)
        self.command('scene', 'remove', 'Pair')
        self.wins = [window(35)]
        self.command('scene', 'save', 'Pair')
        self.assertNotIn('session_count', self.command('scene', 'show', 'Pair')['scene'])

    def test_reconnect_expires_preview_bindings_and_undo(self):
        self.command('scene', 'save', 'Demo')
        self.wins[0]['maximized'] = True
        args = ('scene', 'apply', 'Demo')
        preview = self.command(*args, '--dry-run')
        self.command(*args)
        self.sw.sock = object()
        with self.assertRaisesRegex(ValueError, 'Preview'):
            self.command(*args, '--revision', preview['revision'])
        self.assertIn('Cannot identify', self.command(*args)['skipped'][0])
        with self.assertRaisesRegex(ValueError, 'No scene'):
            self.command('undo')
        self.assertEqual(len(self.calls()), 1)

    def test_preview_and_conditional_undo(self):
        self.command('scene', 'save', 'Work')
        self.desktop.settings.appearance.set_mode('light')
        self.desktop.notifications.dnd = False
        self.wins[0]['maximized'] = True
        result = self.command('scene', 'apply', 'Work', '--dry-run')
        self.assertEqual(len(result['changes']), 3)
        self.assertEqual(self.calls(), [])
        self.assertFalse(self.desktop.notifications.dnd)
        self.assertFalse(hasattr(self.desktop, 'console_undo'))
        self.command('scene', 'apply', 'Work')
        self.assertTrue(self.desktop.notifications.dnd)
        self.assertEqual(self.desktop.settings.appearance.state['mode'], 'dark')
        self.assertTrue(self.calls()[-1].endswith(' 0 0'))
        self.wins[0]['maximized'] = False
        self.wins[0]['placement'][3] = 174  # manual move
        self.desktop.settings.appearance.set_mode('auto')
        self.assertEqual(len(self.command('undo')['skipped']), 2)
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual(self.desktop.settings.appearance.state['mode'], 'auto')
        self.assertFalse(self.desktop.notifications.dnd)
        with self.assertRaises(ValueError):
            self.command('undo')

    def test_undo_survives_workspace_reordering_and_preserves_timer(self):
        self.command('scene', 'save', 'Demo')
        self.desktop.notifications.dnd = False
        self.desktop.notifications.dnd_until = 10
        self.wins[0].update(workspace=1, maximized=True)
        self.ws.active_id, self.ws.active = 22, 1
        self.command('scene', 'apply', 'Demo')
        self.assertEqual(self.calls()[:2], ['switch_workspace 0', 'move_view_workspace 19 0'])
        self.assertFalse(self.desktop.notifications.dnd)
        self.ws.workspaces.reverse()
        for i, w in enumerate(self.ws.workspaces):
            w['index'] = i
        self.ws.active_id = 21
        self.ws.last_switch['seq'] = 1
        self.wins[0]['maximized'] = False
        self.command('undo')
        self.assertTrue(self.calls()[-3].endswith(' 1 0'))
        self.assertEqual(self.calls()[-2:], ['move_view_workspace 19 0', 'switch_workspace 0'])

    def test_preview_binds_targets_and_preferences(self):
        self.command('scene', 'save', 'Demo')
        self.wins[0]['maximized'] = True
        args = ['scene', 'apply', 'Demo']
        rev = self.command(*args, '--dry-run')['revision']
        self.wins[0]['id'] += 1
        with self.assertRaisesRegex(ValueError, 'Preview'):
            self.command(*args, '--revision', rev)
        self.assertEqual(self.calls(), [])
        self.assertIn('original window closed', self.command(*args)['skipped'][0])
        self.assertEqual(self.calls(), [])
        self.wins[0]['id'] -= 1
        rev = self.command(*args, '--dry-run')['revision']
        self.desktop.notifications.dnd = False
        with self.assertRaisesRegex(ValueError, 'Preview'):
            self.command(*args, '--revision', rev)
        self.assertFalse(self.desktop.notifications.dnd)
        self.assertEqual(self.calls(), [])
        rev = self.command(*args, '--dry-run')['revision']
        self.command(*args, '--revision', rev)
        self.assertTrue(self.desktop.notifications.dnd)
        self.assertEqual(len(self.calls()), 1)

    def test_undo_does_not_switch_after_user_navigation(self):
        self.command('scene', 'save', 'Demo')
        self.ws.active_id, self.ws.active = 22, 1
        self.command('scene', 'apply', 'Demo')
        self.ws.active_id, self.ws.active = 21, 0
        self.ws.last_switch['seq'] = 3  # switched away and back
        self.command('undo')
        self.assertEqual(self.calls(), ['switch_workspace 0'])

    def edit(self, field, value):
        return self.command('scene', 'edit', 'Demo', field, str(value))

    def test_edit_preserves_session_targets_and_invalidates_review(self):
        self.wins.append(window(22))
        self.command('scene', 'save', 'Demo')
        self.wins[1]['maximized'] = True
        args = ('scene', 'apply', 'Demo')
        preview = self.command(*args, '--dry-run')
        self.edit('theme', 'light')
        self.edit('quiet', 'keep')
        self.edit('workspace', '@Work')
        self.assertTrue(self.desktop.notifications.dnd)
        self.assertEqual(self.desktop.settings.appearance.state['mode'], 'dark')
        with self.assertRaisesRegex(ValueError, 'Preview'):
            self.command(*args, '--revision', preview['revision'])
        self.assertEqual(self.calls(), [])
        fresh = self.command(*args, '--dry-run')
        self.assertIn('@22 Editor → Work · floating', fresh['changes'])
        self.assertIn('Appearance → light', fresh['changes'])
        self.assertNotIn('Do Not Disturb', str(fresh))
        self.document.write_text('Notes')
        original = self.path.read_bytes()
        for field, value in [('command', 'ls'), ('theme', 'other'), ('launch', 'yes'),
                             ('document', self.document), ('audio', 'current'), ('workspace', 'Missing')]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                self.edit(field, value)
        self.assertEqual(self.path.read_bytes(), original)

    def test_launch_excludes_replacements_shared_ids_and_unknown_apps(self):
        self.wins.extend([window(20, 'LumenFiles'), window(21, 'LumenFiles'), window(22, '/tmp/app')])
        self.command('scene', 'save', 'Demo')
        self.wins = []
        self.assertFalse(self.command('scene', 'apply', 'Demo')['changes'])
        self.edit('launch', 'on')
        args = ('scene', 'apply', 'Demo')
        preview = self.command(*args, '--dry-run')
        self.assertEqual(len(preview['changes']), 1)
        self.assertIn('Open Editor', preview['changes'][0])
        self.wins = [window(31)]
        with self.assertRaisesRegex(ValueError, 'Preview'):
            self.command(*args, '--revision', preview['revision'])
        self.assertFalse(self.command(*args)['changes'])
        self.wins = []
        self.desktop.apps['Editor'] = Mock(poll=lambda: None)
        self.assertFalse(self.command(*args)['changes'])
        self.desktop.apps.clear()
        self.desktop.open.side_effect = OSError('Unavailable')
        result = self.command(*args)
        self.assertIn('Editor · could not start', result['skipped'])
        self.desktop.open.assert_called_once_with('Editor', restore_env={}, args=None)
        self.edit('launch', 'off')
        self.assertFalse(self.command(*args)['changes'])

    def test_document_opt_in_and_revision(self):
        self.command('scene', 'save', 'Demo')
        self.document.write_text('private contents')
        link = self.document.with_name('link.txt')
        link.symlink_to(self.document)
        pipe = self.document.with_name('pipe.md')
        os.mkfifo(pipe)
        for value in ('https://example.com/a.txt', 'relative.md', link, pipe, '/missing.txt', self.path):
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.edit('document', value)
        self.edit('document', self.document)
        self.assertNotIn('private contents', self.path.read_text())
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        args = ('scene', 'apply', 'Demo')
        self.assertFalse(self.command(*args)['changes'])  # already open
        self.wins = []
        preview = self.command(*args, '--dry-run')
        self.assertIn(str(self.document), str(preview['changes']))
        self.desktop.open.assert_not_called()
        self.document.write_text('updated')
        with self.assertRaisesRegex(ValueError, 'Preview'):
            self.command(*args, '--revision', preview['revision'])
        self.document.unlink()
        self.assertIn('LumenEditor · document unavailable', self.command(*args)['skipped'])
        self.desktop.open.assert_not_called()
        self.edit('document', 'off')
        self.assertNotIn(str(self.document), self.path.read_text())
        self.assertFalse(self.command(*args)['changes'])

    def _dispatch_launch(self, opened, settled=None, before_place=None, *, restart=False):
        self.document.write_text('Notes')
        self.command('scene', 'save', 'Demo')
        self.edit('document', self.document)
        if restart:
            del self.desktop.console_scene_bindings
        self.wins = []
        proc = Mock(pid=133, poll=lambda: None)
        self.desktop.open.side_effect = lambda name, **kw: self.desktop.apps.update({name: proc})
        args = ['scene', 'apply', 'Demo']
        preview = self.command(*args, '--dry-run')
        done = Mock()
        with patch.object(scenes.GLib, 'timeout_add') as schedule:
            scenes.dispatch(self.desktop, [*args, '--revision', preview['revision']], done)
            self.sw.snapshot_session.call_args.args[0]([])
            self.desktop.open.assert_called_once_with('Editor', restore_env={}, args=['--', str(self.document)])
            done.assert_not_called()
            if before_place:
                before_place()
            schedule.call_args.args[1]()
            self.sw.snapshot_session.call_args.args[0](opened)
            if settled is not None:
                schedule.call_args.args[1]()
                self.sw.snapshot_session.call_args.args[0](settled)
        done.assert_called_once()
        result, error = done.call_args.args
        self.assertIsNone(error)
        json.dumps(result)
        return result

    def test_document_launch_places_process_and_rebinds_without_closing_on_undo(self):
        launched = window(28, pid=133, maximized=True)
        result = self._dispatch_launch([launched], [window(28, pid=133)])
        self.assertFalse(result['skipped'])
        self.assertEqual(self.calls(), ['restore_view 28 42 1200 900 90 90 630 404 0 0'])
        self.wins = [launched, window(52)]
        self.assertIn('Left open · LumenEditor', self.command('undo')['lines'])
        self.assertEqual(len(self.calls()), 1)
        self.assertIn('@28 Editor → Workspace 1 · floating', self.command('scene', 'apply', 'Demo')['changes'])

    def test_launch_in_later_session_keeps_new_binding_and_skips_shared_ids(self):
        self.wins.extend([window(21, 'Files'), window(30, 'Files')])
        self._dispatch_launch([window(28, pid=133)], [window(28, pid=133)], restart=True)
        self.wins = [window(39, maximized=True)]
        self.edit('launch', 'off')
        result = self.command('scene', 'apply', 'Demo')
        self.assertIn('original session', str(result['skipped']))
        self.assertIn('original window closed', str(result['skipped']))
        self.assertEqual(len(self.calls()), 1)

    def test_launch_skips_unrelated_process(self):
        result = self._dispatch_launch([window(28, pid=888)])
        self.assertIn('ambiguous', str(result['skipped']))
        self.assertEqual(self.calls(), [])

    def test_launch_abandons_placement_after_navigation(self):
        result = self._dispatch_launch([window(28, pid=133)], before_place=lambda: self.ws.last_switch.update(seq=2))
        self.assertIn('changed', str(result['skipped']))
        self.assertEqual(self.calls(), [])

    def test_audio_capture_and_conditional_undo(self):
        settings = self.desktop.settings
        devices = [dict(id=k, label=k.title(), volume=57, mute=True) for k in ('usb', 'internal', 'desk')]
        output = settings.data['sink'] = dict(selected=devices[0], devices=devices)
        mic = settings.data['source'] = dict(selected=devices[1], devices=devices)
        settings.set_media_device = Mock(side_effect=lambda k, v: settings.data[k].update(
            selected=next(d for d in devices if d['id'] == v)))
        self.command('scene', 'save', 'Demo')
        self.assertNotIn('usb', self.path.read_text())
        scene = self.edit('audio', 'current')['scene']
        self.assertEqual(scene['audio'], dict(sink='usb', source='internal'))
        output['selected'], mic['selected'] = devices[1], devices[0]
        args = ('scene', 'apply', 'Demo')
        preview = self.command(*args, '--dry-run')
        self.assertIn('Input → Internal (internal)', preview['changes'])
        settings.set_media_device.assert_not_called()
        output['selected'] = devices[2]
        with self.assertRaisesRegex(ValueError, 'Preview'):
            self.command(*args, '--revision', preview['revision'])
        settings.set_media_device.assert_not_called()
        self.command(*args)
        self.assertEqual(output['selected'], devices[0])
        self.assertEqual(mic['selected'], devices[1])
        mic['selected'] = devices[2]
        self.assertIn('Kept later change to input', self.command('undo')['skipped'])
        self.assertEqual(mic['selected'], devices[2])
        self.assertEqual(output['selected'], devices[2])
        devices[0]['available'] = False
        self.assertIn('Output · audio device unavailable', self.command(*args, '--dry-run')['skipped'])
        self.edit('audio', 'off')
        self.assertFalse(self.command(*args)['changes'])

    def test_awake_applies_and_undo_restores_the_prior_timer(self):
        state = dict(stayAwakeMode='off', stayAwakeDuration='indefinite', stayAwakeRemaining=None)
        controls = self.desktop.settings.power_controls = Mock(state=state)
        controls.set_stay_awake.side_effect = lambda mode, duration=None: state.update(
            stayAwakeMode=mode, stayAwakeDuration=duration, stayAwakeRemaining=None)
        self.command('scene', 'save', 'Demo')
        args = ('scene', 'apply', 'Demo')
        self.assertFalse(self.command(*args, '--dry-run')['changes'])
        self.assertIn('Keep Awake · on', self.edit('awake', 'on')['lines'])
        with patch('settings.PERSONAL', False):
            self.assertIn('Keep Awake · unavailable', self.command(*args)['skipped'])
        self.assertFalse(controls.mock_calls)
        for name in ('PERSONAL', 'SEAT'):
            self.enterContext(patch('settings.' + name, True))
        preview = self.command(*args, '--dry-run')
        self.assertEqual(preview['changes'], ['Keep Awake → on'])
        self.assertFalse(controls.mock_calls)
        state.update(stayAwakeMode='unlocked', stayAwakeDuration='30m', stayAwakeRemaining=1790)
        with self.assertRaisesRegex(ValueError, 'Preview'):
            self.command(*args, '--revision', preview['revision'])
        self.command(*args)
        controls.set_stay_awake.assert_called_once_with('awake', 'indefinite')
        self.assertIn('1 setting', self.command('undo')['lines'][0])
        controls.set_stay_awake.assert_called_with('unlocked', '30m')
        self.command(*args)
        state['stayAwakeMode'] = 'off'
        controls.reset_mock()
        self.assertIn('Kept later change to Keep Awake', self.command('undo')['skipped'])
        # A timer already satisfies the scene. An explicit plan step also wins.
        state.update(stayAwakeMode='awake', stayAwakeDuration='1h', stayAwakeRemaining=5)
        self.assertFalse(self.command(*args)['changes'])
        self.edit('awake', 'off')
        self.assertEqual(self.command(*args, '--dry-run')['changes'], ['Keep Awake → off'])
        self.assertFalse(self.command('_plan_scene', 'Demo', 'awake', '--dry-run')['changes'])
        self.assertNotIn('awake', self.edit('awake', 'keep')['scene'])
        self.assertFalse(controls.mock_calls)
        with self.assertRaises(ValueError):
            self.edit('awake', 'unlocked')

    def test_invalid_optional_actions_rejected(self):
        self.command('scene', 'save', 'Demo')
        for field, value in [('launch', 1), ('awake', 'unlocked'), ('document', 'file:///tmp/a.txt'), ('audio', {'exec': 'x'}),
                             ('audio', {'sink': 'bad\nname'}), ('audio', ['sink'])]:
            data = json.loads(self.path.read_text())
            scene = data['scenes']['Demo']
            for key in ('launch', 'audio', 'document', 'awake'):
                scene.pop(key, None)
            scene[field] = value
            self.path.write_text(json.dumps(data))
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, 'Invalid scene'):
                self.command('scene', 'apply', 'Demo')
        self.assertEqual(self.calls(), [])

    def test_library_rejects_symlinks_and_pipes(self):
        self.path.parent.mkdir()
        os.mkfifo(self.path)
        with self.assertRaises(ValueError):
            self.command('scene')
        self.path.unlink()
        self.path.symlink_to('missing')
        with self.assertRaises(OSError):
            self.command('scene', 'save', 'Demo')

    def test_scene_rejects_malformed_ipc_and_library(self):
        self.command('scene', 'save', 'Demo')
        data = json.loads(self.path.read_text())
        data['scenes']['Demo']['windows'][0]['placement'][0] = '0\nclose_view 19'
        self.path.write_text(json.dumps(data))
        with self.assertRaises(ValueError):
            self.command('scene', 'apply', 'Demo')
        self.assertEqual(self.calls(), [])
        self.path.write_text('{')
        with self.assertRaises(ValueError):
            self.command('scene', 'save', 'Other')
        self.assertEqual(self.path.read_text(), '{')

    def test_lock_between_request_and_snapshot(self):
        done = Mock()
        scenes.dispatch(self.desktop, ['windows', 'move', '19', '2'], done)
        self.desktop.capture.locked = lambda: True
        self.sw.snapshot_session.call_args.args[0](self.wins)
        self.assertIn('Unlock', done.call_args.args[1])
        self.ws.move_window.assert_not_called()

    def test_compositor_declined_tile(self):
        done = Mock()
        self.sw.snapshot_session.side_effect = lambda cb: cb(self.wins)
        with patch.object(scenes.GLib, 'timeout_add', side_effect=lambda delay, cb: cb()):
            scenes.dispatch(self.desktop, ['windows', 'tile', '19', 'right'], done)
        self.assertIn('constrained', done.call_args.args[1])


if __name__ == '__main__':
    unittest.main()
