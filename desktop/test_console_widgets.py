# SPDX-License-Identifier: GPL-2.0-or-later
"""Widget commands against a disposable broker, and validation without any desktop."""
from contextlib import chdir
from copy import deepcopy
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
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
import console_cli as cli
import console_plans as plans
import console_recipes as recipes
import console_scenes as scenes
import console_sessions as sessions
import console_tui as tui
import console_widgets
import console_workflows as workflows
from console_server import ConsoleServer
import widgets

CLIENT = Path(__file__).resolve().with_name('lumen')



class Fixture(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_CONFIG_HOME=str(self.root/'config'),
                                     XDG_STATE_HOME=str(self.root/'state'), XDG_RUNTIME_DIR=str(self.root),
                                     WAYLAND_DISPLAY='fixture', LUMEN_WIDGETS_NO_SPAWN='1',
                                     LUMEN_WIDGETS_SYNC_PROVIDERS='1', LUMEN_WIDGETS_OFFLINE_SYNTH='1'))
        self.bundle = deepcopy(widgets.builtin_catalog()[0]['bundle'])

    def write(self, name, data):
        path = self.root/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(data if isinstance(data, str) else json.dumps(data))
        return path

    def archive(self, name='Sample.lumenwidget', **changes):
        return self.write(name, dict(format='lumenwidget/1', bundle=self.bundle, source_py=None) | changes)


class Validation(Fixture):
    """The client needs no compositor, shell, socket or session bus here."""

    def lumen(self, *args, cwd=None):
        env = {k: v for k, v in os.environ.items() if k not in ('WAYLAND_DISPLAY', 'DBUS_SESSION_BUS_ADDRESS')}
        return subprocess.run([CLIENT, 'widgets', *args], env=env, cwd=cwd or self.root,
                              capture_output=True, text=True, timeout=20)

    def test_folder_manifest_and_bundle_pass_offline(self):
        self.write('Mine/widget.json', self.bundle)
        self.write('Mine/source.py', 'def load(ctx):\n    return {}\n')
        self.write('plain.json', self.bundle)
        self.archive()
        for path in ('Mine', './Mine/widget.json', 'plain.json', 'Sample.lumenwidget', '~/plain.json'):
            with self.subTest(path=path):
                result = self.lumen('validate', path, '--json')
                self.assertEqual((result.returncode, result.stderr), (0, ''), result.stdout)
                data = json.loads(result.stdout)
                self.assertTrue(data['valid'])
                self.assertEqual((data['cells_passed'], data['cell_count'], data['errors']), (12, 12, []))
                self.assertGreaterEqual(data['contrast']['dark.ink'], 4.5)
        human = self.lumen('validate', 'Mine').stdout
        self.assertIn('✓ ' + self.bundle['name'], human)
        self.assertRegex(human, r'12/12 cells · [\d.]+ ms')
        self.assertRegex(human, r'Contrast light · ink [\d.]+:1')

    def test_problems_name_the_field_and_the_fix(self):
        broken = self.bundle | {'widget': 9}
        del broken['empty']
        self.write('Broken/widget.json', broken)
        self.write('Broken/source.py', 'def load(:\n')
        result = self.lumen('validate', 'Broken')
        self.assertEqual(result.returncode, 1)
        self.assertIn('✗ ', result.stdout)
        self.assertRegex(result.stdout, r'(?m)^empty: .+ — .+$')
        self.assertRegex(result.stdout, r'(?m)^source\.py: Python syntax error on line 1')
        data = json.loads(self.lumen('validate', 'Broken', '--json').stdout)
        self.assertFalse(data['valid'])
        self.assertLessEqual({'widget', 'empty', 'source.py'}, {e['path'] for e in data['errors']})

    def test_damaged_files_are_diagnostics_not_crashes(self):
        (self.root/'Empty').mkdir()
        self.write('syntax.json', '{\n  "widget": 1,,\n}')
        self.write('list.json', [1])
        self.write('types.json', self.bundle | {'sizes': [[]]})
        self.write('deep.json', '[' * 100000)
        (self.root/'latin.json').write_bytes(b'{"name": "\xff"}')
        self.write('wrong.lumenwidget', self.bundle)
        self.archive('source.lumenwidget', source_py=4)
        for name in ('Empty', 'syntax.json', 'list.json', 'types.json', 'deep.json', 'latin.json',
                     'wrong.lumenwidget', 'source.lumenwidget'):
            with self.subTest(name=name):
                data = console_widgets.validate(self.root/name)
                self.assertFalse(data['valid'])
                self.assertTrue(data['errors'][0]['fix'])
                self.assertFalse(data['actions'])
        self.assertIn('line 2', console_widgets.validate(self.root/'syntax.json')['errors'][0]['error'])
        for args in (['validate'], ['validate', 'a', 'b'], ['validate', 'missing.json']):
            self.assertEqual(self.lumen(*args).returncode, 2)
        self.write('.ssh/config.json', self.bundle)
        with self.assertRaisesRegex(ValueError, 'Protected'):
            console_widgets.validate(self.root/'.ssh/config.json')

    def test_owner_approval_does_not_travel(self):
        mixed = self.bundle | {'grants': dict(local_sources=['calendar.next'], hosts=['example.org'],
                                              cross_taint_owner_approved=True)}
        path = self.archive(bundle=mixed)
        self.assertEqual(console_widgets.validate(path)['errors'][0]['path'], 'grants')


class Live(Fixture):
    def setUp(self):
        super().setUp()
        self.write('config/lumenstep/scenes.json', dict(version=1, scenes={
            'Writing': dict(desk='Desk', mode='dark', dnd=None, windows=[])}))
        self.broker = widgets.WidgetBroker(runtime_dir=self.root, widgets_dir=self.root/'widgets')
        self.addCleanup(self.broker.shutdown)
        # Without the shell, prompts are always drafted on this device.
        self.desktop = NS(widgets=self.broker, capture=NS(locked=lambda: False),
                          file_manager=NS(_session_modal_blocking=lambda: False), switcher=Mock())
        self.server = ConsoleServer.__new__(ConsoleServer)
        self.server.desktop, self.server.programs = self.desktop, {}
        self.enterContext(patch.object(cli, 'rpc', self.rpc))

    def rpc(self, argv):
        if argv[0] == 'scene':
            result = scenes.handle(self.desktop, argv, [])
        else:
            result = self.server.handle(argv)
        return json.loads(json.dumps(result))

    def call(self, *args):
        return cli.execute(['widgets', *args])

    def place(self, **options):
        return self.broker.install_widget(deepcopy(self.bundle), **options)['widget_id']

    def rows(self):
        return self.broker.snapshot_for_ui()['widgets']

    def test_list_and_show_describe_placement_and_provenance(self):
        self.assertEqual(self.call()['widgets'], [])
        self.assertIn('No widgets placed on the desktop.', self.call('list')['lines'])
        wid = self.place(output='DP-1')
        data = self.call()
        row, = data['widgets']
        self.assertTrue(data['enabled'])
        self.assertFalse(data['quick_peek'])
        self.assertEqual((row['id'], row['name'], row['output'], row['scene'], row['moment'], row['state']),
                         (wid, self.bundle['name'], 'DP-1', 'all', 'always', 'visible'))
        self.assertNotIn('tree', row)
        self.assertEqual(set(row['provenance']), {'reads', 'network', 'wakes', 'updated'})
        self.assertIn((f'/widgets show {wid}', 'Inspect ' + row['name']), [tuple(a) for a in tui.actions(data)])
        self.assertIn(('/widgets peek', 'Toggle Quick Peek'), [tuple(a) for a in tui.actions(data)])
        shown = self.call('show', wid)
        self.assertEqual(shown['widget']['settings'], self.rows()[0]['settings_values'])
        self.assertIn(row['provenance']['reads'], shown['lines'])
        with self.assertRaisesRegex(ValueError, 'No widget'):
            self.call('show', 'w-missing')
        for args in (['show'], ['list', 'x'], ['wat'], ['enable', 'x'], ['remove'], ['scene', wid]):
            with self.subTest(args=args), self.assertRaisesRegex(ValueError, 'Use widgets'):
                self.call(*args)

    def test_visibility_and_peek_keep_the_layout(self):
        wid = self.place(x=24, y=60)
        before = [(r['widget_id'], r['x'], r['y']) for r in self.rows()]
        for word, enabled in (('disable', False), ('on', True), ('off', False), ('enable', True)):
            self.assertEqual(self.call(word)['enabled'], enabled)
            self.assertEqual(self.call()['enabled'], enabled)
            self.assertEqual(self.call()['widgets'][0]['state'], 'visible' if enabled else 'hidden')
        self.assertTrue(self.call('peek')['quick_peek'])
        self.assertFalse(self.call('peek')['quick_peek'])
        self.assertEqual([(r['widget_id'], r['x'], r['y']) for r in self.rows()], before)
        self.call('remove', wid)
        self.assertIn('Browse', self.call('peek')['lines'][0])

    def test_studio_modes_and_draft(self):
        self.call('browse')
        self.assertEqual(self.broker.snapshot_for_ui()['studio_mode'], 'browse')
        self.call('create')
        self.assertEqual(self.broker.snapshot_for_ui()['studio_mode'], 'create')
        with patch.object(self.broker, 'show_studio', wraps=self.broker.show_studio) as show:
            data = self.call('create', 'Countdown', 'to', "Mom's birthday")
            show.assert_called_once_with(mode='create')
        self.assertTrue(data['validation']['valid'])
        self.assertEqual(data['validation']['cells_passed'], 12)
        self.assertIn('12/12 cells', '\n'.join(data['lines']))
        self.assertEqual(self.broker.snapshot_for_ui()['draft']['name'], data['draft']['name'])
        self.assertEqual(self.rows(), [])
        self.assertEqual(tui.parse("/widgets create Countdown to Mom's birthday"),
                         ['widgets', 'create', "Countdown to Mom's birthday"])

    def test_import_resolves_here_and_only_previews(self):
        self.archive('Bundles/Sample.lumenwidget')
        with chdir(self.root/'Bundles'):
            data = self.call('import', 'Sample.lumenwidget')
        self.assertEqual(data['path'], str((self.root/'Bundles/Sample.lumenwidget').resolve()))
        self.assertEqual(data['name'], self.bundle['name'])
        self.assertEqual(self.rows(), [])
        with self.assertRaisesRegex(ValueError, 'No such file'):
            self.call('import', 'missing.lumenwidget')
        with self.assertRaisesRegex(ValueError, 'absolute'):
            self.rpc(['widgets', 'import', 'Sample.lumenwidget'])
        path = self.archive('bad.lumenwidget', bundle=self.bundle | {'empty': ''})
        with self.assertRaisesRegex(ValueError, 'validation.*empty: .+ — '):
            self.call('import', str(path))

    def test_scene_binding_survives_removal(self):
        wid = self.place()
        self.assertNotIn('widgets', cli.execute(['scene', 'show', 'Writing']))
        self.assertEqual(self.call('scene', wid, 'Writing')['scene'], 'Writing')
        self.assertEqual(self.call()['widgets'][0]['state'], 'parked')
        shown = cli.execute(['scene', 'show', 'Writing'])
        self.assertEqual([w['id'] for w in shown['widgets']], [wid])
        self.assertIn('1 widget · ' + self.bundle['name'], shown['lines'])
        with self.assertRaisesRegex(ValueError, 'No such scene'):
            self.call('scene', wid, 'Missing')
        self.assertEqual(self.call('remove', wid)['actions'][0][0], '/widgets undo')
        self.assertEqual(self.call()['widgets'], [])
        self.assertEqual(self.call('undo')['restored'], wid)
        self.assertEqual(self.call()['widgets'][0]['scene'], 'Writing')
        for word in ('all', 'none'):
            self.call('scene', wid, 'Writing')
            self.assertEqual(self.call('scene', wid, word)['scene'], 'all')
        with self.assertRaisesRegex(ValueError, 'Nothing to undo'):
            self.call('undo')

    def test_a_scene_in_the_design_can_be_cleared(self):
        self.bundle['scene'] = 'Writing'
        wid = self.place()
        self.assertEqual(self.call('scene', wid, 'all')['scene'], 'all')
        self.broker.reload_widget_from_disk(wid)
        self.assertEqual(self.call()['widgets'][0]['scene'], 'all')

    def test_display_bays_are_named_and_parked(self):
        laptop = dict(name='eDP-1', display_id='edid-laptop', label='Built-in Display', width=1440, height=900, primary=True)
        desk = dict(name='DP-1', display_id='edid-desk', label='U2723QE', width=2560, height=1440)
        self.broker.set_mock_outputs([laptop, desk])
        wid = self.place(output='DP-1')
        data = self.call()
        row, = data['widgets']
        self.assertEqual((row['output'], row['display'], row['parked'], row['state']), ('DP-1', 'U2723QE', False, 'visible'))
        self.assertIn('U2723QE [DP-1] (', data['lines'][1])
        self.assertIn('Display · U2723QE [DP-1]', self.call('show', wid)['lines'])

        self.broker.set_mock_outputs([laptop])
        data = self.call()
        row, = data['widgets']
        self.assertEqual((row['output'], row['display'], row['parked'], row['state']), ('DP-1', '', True, 'parked'))
        self.assertIn('DP-1 disconnected', data['lines'][1])
        shown = self.call('show', wid)
        self.assertTrue(shown['widget']['parked'])
        self.assertIn('Display · DP-1 disconnected · returns when you reconnect it', shown['lines'])

        # Identical monitors already have the connector in their label.
        twins = [dict(desk, name=name, display_id='twin') for name in ('DP-1', 'DP-2')]
        self.broker.set_mock_outputs(twins)
        self.place(output='DP-2')
        self.assertIn('U2723QE (DP-2) (', '\n'.join(self.call()['lines']))

    def test_move_to_a_display_by_connector_or_label(self):
        laptop = dict(name='eDP-1', display_id='edid-laptop', label='Built-in Display', width=1536, height=960,
                      x=1920, primary=True)
        desk = dict(name='DP-9', display_id='edid-desk', label='LEN P24q-20', width=1920, height=1080)
        self.broker.set_mock_outputs([laptop, desk])
        wid = self.place()
        self.assertEqual(self.rows()[0]['output'], 'eDP-1')
        self.assertIn(f'/widgets move {wid} DP-9', [a[0] for a in self.call('show', wid)['actions']])
        for target, output in (('DP-9', 'DP-9'), ('built-in', 'eDP-1'), ('LEN P24q-20', 'DP-9'),
                               ('edp-1', 'eDP-1'), ('p24Q', 'DP-9')):
            with self.subTest(target=target):
                data = self.call('move', wid, target)
                self.assertEqual((data['output'], self.rows()[0]['output']), (output, output))
                self.assertIn('→', data['lines'][0])
        self.assertEqual(self.call('move', wid, 'LEN', 'P24q-20')['output'], 'DP-9')  # unquoted
        again = self.call('move', wid, 'DP-9')
        self.assertIn('already on LEN P24q-20 [DP-9]', again['lines'][0])
        self.assertNotIn('Move it back', [a[1] for a in again['actions']])
        with self.assertRaisesRegex(ValueError, 'No connected display.*eDP-1 .Built-in Display., DP-9 .LEN P24q-20.'):
            self.call('move', wid, 'HDMI-A-1')
        with self.assertRaisesRegex(ValueError, 'More than one'):
            self.call('move', wid, 'DP')
        with self.assertRaisesRegex(ValueError, 'No widget'):
            self.call('move', 'w-missing', 'DP-9')
        for args in (['move'], ['move', wid]):
            with self.assertRaisesRegex(ValueError, 'Use widgets'):
                self.call(*args)
        self.assertEqual(self.rows()[0]['output'], 'DP-9')

        # A parked widget can be brought back this way too.
        self.broker.set_mock_outputs([laptop])
        self.assertTrue(self.rows()[0]['parked'])
        self.assertEqual(self.call('move', wid, 'eDP-1')['output'], 'eDP-1')
        self.assertFalse(self.rows()[0]['parked'])

    def test_missing_service(self):
        self.desktop.widgets = None
        with self.assertRaisesRegex(RuntimeError, 'unavailable'):
            self.call()

    def test_recipe_runs_and_undoes_through_the_planner(self):
        self.place()
        recipes.handle(['save', 'Focus', '/widgets off\n/widgets peek'])['apply']()
        plan = plans.prepare(recipes.handle(['run', 'Focus'])['commands'], self.rpc)
        self.assertTrue(plan.ready, plan.report()['lines'])
        self.assertEqual([s.argv for s in plan.steps], [('widgets', 'disable'), ('widgets', 'peek')])
        self.assertTrue(all(s.reversible for s in plan.steps))
        results = [plans.apply_step(plan, i, self.rpc) for i in range(2)]
        self.assertEqual((self.call()['enabled'], self.call()['quick_peek']), (False, True))
        for result in reversed(results):
            plans.undo(plans.Receipt(result['undo_label'], result['undo']), self.rpc)
        self.assertEqual((self.call()['enabled'], self.call()['quick_peek']), (True, False))
        self.assertFalse(plans.prepare([['widgets', 'enable'], ['widgets', 'disable']], self.rpc).ready)
        again = plans.prepare([['widgets', 'enable']], self.rpc)
        self.assertFalse(again.steps[0].reversible)
        for step in ('/widgets remove w-1', '/widgets create Clock', '/widgets undo'):
            with self.assertRaises(ValueError, msg=step):
                recipes.handle(['save', 'Bad', step])

    def test_undo_keeps_a_later_change(self):
        plan = plans.prepare([['widgets', 'disable']], self.rpc)
        result = plans.apply_step(plan, 0, self.rpc)
        self.call('enable')
        with self.assertRaisesRegex(ValueError, 'later change'):
            plans.undo(plans.Receipt('', result['undo']), self.rpc)
        self.assertTrue(self.call()['enabled'])

    def test_recorded_workflow(self):
        self.assertFalse(workflows.recordable(['widgets', 'remove', 'w-1']))
        workflows.save('Quiet desk', [['widgets', 'off']])
        cli.execute(['run', 'Quiet desk'])
        self.assertFalse(self.call()['enabled'])
        self.assertEqual(cli.candidates(['workflow', 'insert', 'Quiet desk', '1', 'widgets']),
                         ('enable', 'disable', 'peek'))

    def test_completion(self):
        wid = self.place()
        self.write('Here/Mine/widget.json', self.bundle)
        self.archive('Here/Shared.lumenwidget')
        self.write('Here/plain.json', self.bundle)
        self.write('Here/notes.txt', '')

        def complete(*words):
            return list(cli.candidates(['widgets', *words], self.rpc))

        self.assertEqual(complete(), ['list', 'show', 'enable', 'disable', 'peek', 'browse', 'create',
                                      'validate', 'import', 'move', 'scene', 'remove', 'undo'])
        for word in ('show', 'remove', 'scene', 'move'):
            self.assertEqual(complete(word), [wid])
        self.assertEqual(complete('scene', wid), ['all', 'Writing'])
        self.assertEqual(complete('move', wid), [])
        self.broker.set_mock_outputs([dict(name='eDP-1', label='Built-in Display'), dict(name='DP-9', label='LEN P24q-20')])
        self.assertEqual(cli.candidates(['widgets', 'move', wid], self.rpc),
                         {'eDP-1': ('', 'Built-in Display'), 'DP-9': ('', 'LEN P24q-20')})
        for words in (['list'], ['show', wid], ['create'], ['scene', wid, 'all'], ['validate', 'x']):
            self.assertEqual(complete(*words), [])
        with chdir(self.root/'Here'):
            self.assertEqual(complete('validate'), ['Mine', 'plain.json', 'Shared.lumenwidget'])
            self.assertEqual(complete('import'), ['Mine', 'Shared.lumenwidget'])

    def test_bash_leaves_paths_to_readline(self):
        script = ('PATH="$1:$PATH"; . "$1/lumen.bash"; COMP_WORDS=(lumen "${@:2}"); '
                  'COMP_CWORD=$((${#COMP_WORDS[@]}-1)); _lumen_complete; echo "${COMPREPLY[*]}"')
        self.write('Mine/widget.json', self.bundle)
        for words, expected in ((['widgets', 'pe'], 'peek'), (['widgets', 'val'], 'validate'),
                                (['widgets', 'validate', ''], ''), (['widgets', 'import', 'Mi'], '')):
            result = subprocess.run(['bash', '-c', script, '-', CLIENT.parent, *words], cwd=self.root,
                                    capture_output=True, text=True, timeout=5)
            self.assertEqual(result.stdout.strip(), expected)


class Recall(Fixture):
    def test_only_read_only_forms_are_saved(self):
        console = sessions.Sessions()
        console.handle(['session', 'Work'])
        safe = (['widgets'], ['widgets', 'list'], ['widgets', 'show', 'w-0123abcd'],
                ['widgets', 'validate', 'My Widgets/Clock'])
        for argv in safe:
            line = '/' + shlex.join(argv)
            self.assertEqual(console.remember(argv), line)
            console.handle(['pin', *argv])
            console.handle(['bookmark'], last=argv, result={})
        for argv in (['widgets', 'enable'], ['widgets', 'peek'], ['widgets', 'create', 'private'],
                     ['widgets', 'import', 'private'], ['widgets', 'remove', 'w-0123abcd'], ['widgets', 'undo'],
                     ['widgets', 'scene', 'w-0123abcd', 'private'], ['widgets', 'show', 'my private name'],
                     ['widgets', 'show', 'w-1', 'private'], ['widgets', 'validate', 'private\nname'],
                     ['widgets', 'validate', '--private'], ['widgets', 'validate', 'private/' * 20]):
            self.assertEqual(console.remember(argv), '', argv)
        # The saved file still opens, with every line intact.
        reopened = sessions.Sessions()
        reopened.handle(['session', 'Work'])
        self.assertEqual(reopened.history, ['/' + shlex.join(argv) for argv in safe])
        self.assertEqual(sessions.snapshot(['widgets'], dict(widgets=[{}, {}])), {'widgets': 2})


if __name__ == '__main__':
    unittest.main()
