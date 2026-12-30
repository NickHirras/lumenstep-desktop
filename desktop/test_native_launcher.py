# SPDX-License-Identifier: GPL-2.0-or-later
"""Installed launcher contract with an in-memory catalog and no real profile."""
import json
import os
from pathlib import Path
import plistlib
import sys
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import GLib
from assistant_broker import AssistantBroker
import capture
import notification_ui
from recall import RecallIndex
import reference_mcp
from native_launcher import NativeLauncher, GRID, SETTINGS, instant_answer
from test_recall import RecallFixture

KEYSTROKE_SECONDS = .010


class NativeLauncherTest(unittest.TestCase):
    def setUp(self):
        self.layers = Mock(sizes={'screen': (1600, 1000)}, scales={'screen': 1})
        self.desktop = self.layers.desktop
        self.desktop.layers = self.layers
        self.desktop.dock_names = []
        self.apps = self.desktop.launcher
        self.apps.status.return_value = (0, False)
        self.keys = [f'app{i}.desktop' for i in range(25)]
        self.apps.catalog.apps = dict.fromkeys(self.keys + [SETTINGS])
        self.apps.catalog.groups = {'Other': self.keys}
        self.apps.catalog.search.return_value = self.keys
        self.apps._pinned_keys.return_value = self.keys[:3]
        self.launcher = NativeLauncher(self.layers)
        self.launcher.tile = Mock(side_effect=lambda key: dict(key=key))
        self.launcher.dock = Mock()

    def test_ranked_pages_and_key_bursts(self):
        self.launcher.dispatch(dict(kind='activate', key=GRID, output='screen'))
        message = self.layers.send.call_args.kwargs
        self.assertTrue(message['show'])
        self.assertEqual(message['keys'], self.keys)
        self.assertEqual([row['key'] for row in message['rows']], self.keys[:20])
        self.assertEqual((message['pins'], message['fixed']), (self.keys[:3], SETTINGS))
        with patch('native_launcher.GLib.idle_add') as idle:
            for seq, query in enumerate(('a', 'ab', 'abc'), 1):
                self.launcher.dispatch(dict(kind='launcherQuery', query=query, sequence=seq, group=1))
            idle.assert_called_once()
            idle.call_args.args[0]()
        self.apps.catalog.search.assert_called_with('abc', 'Other')
        message = self.layers.send.call_args.kwargs
        self.assertEqual(message['sequence'], 3)
        self.assertFalse(message['show'])
        self.assertEqual([row['key'] for row in message['rows']], self.keys[:20])

    def test_scrolling_loads_apps_and_searches_nothing(self):
        self.launcher.toggle()
        self.apps.catalog.search.reset_mock()
        self.layers.send.reset_mock()
        scroll = lambda **change: self.launcher.dispatch(
            dict(dict(kind='launcherRows', sequence=0, start=15, count=40), **change))
        scroll()
        self.apps.catalog.search.assert_not_called()
        self.assertEqual(self.layers.send.call_args.args, ('launcherRows',))
        message = self.layers.send.call_args.kwargs
        self.assertEqual((message['sequence'], message['start']), (0, 15))
        self.assertEqual([row['key'] for row in message['rows']], self.keys[15:])
        # A pin changes while the list is scrolled. The apps in sight stay loaded.
        self.launcher.results()
        message = self.layers.send.call_args.kwargs
        self.assertEqual((message['start'], len(message['rows'])), (15, 10))
        # An answer to a scroll of the last query, or to a wild one, does no harm.
        self.layers.send.reset_mock()
        scroll(sequence=7)
        self.layers.send.assert_not_called()
        scroll(start=-4, count=10**9)
        self.assertEqual([row['key'] for row in self.layers.send.call_args.kwargs['rows']], self.keys)
        # The next query starts at the top.
        with patch('native_launcher.GLib.idle_add'):
            self.launcher.dispatch(dict(kind='launcherQuery', query='a', sequence=1, group=0))
            scroll(sequence=1)
        self.launcher.results()
        self.assertEqual(self.layers.send.call_args.kwargs['start'], 0)

    def test_stale_catalog_and_fixed_tiles(self):
        self.launcher.toggle()
        self.launcher.dispatch(dict(kind='launcherPin', key=SETTINGS))
        self.launcher.dispatch(dict(kind='reorder', key=self.keys[0], target=SETTINGS))
        self.launcher.dispatch(dict(kind='reorder', key=self.keys[4], target=self.keys[0]))
        self.launcher.dispatch(dict(kind='launcherMove', key=self.keys[0], direction=-1))
        self.apps.change.assert_not_called()
        self.launcher.dispatch(dict(kind='launcherMove', key=self.keys[0], direction=1))
        self.apps.change.assert_called_once_with(self.keys[0], self.keys[1])
        del self.apps.catalog.apps[self.keys[0]]
        self.launcher.dispatch(dict(kind='launcherOpen', key=self.keys[0]))
        self.apps.activate_app.assert_not_called()
        self.launcher.dispatch(dict(kind='launcherOpen', key=self.keys[1]))
        self.apps.activate_app.assert_called_once_with(self.keys[1])
        self.assertIsNone(self.launcher.search)

    def test_a_running_app_is_pinned_where_it_is_dropped(self):
        pins, running = self.keys[:3], self.keys[5]
        drop = lambda key, target: self.launcher.dispatch(dict(kind='launcherPinAt', key=key, target=target))
        drop(running, pins[1])
        self.apps.change.assert_called_with(running, pins[1])
        # Past the last pin, or beside one that went away during the drag.
        for target in ('', self.keys[9]):
            drop(running, target)
            self.apps.change.assert_called_with(running, None)
        self.apps.change.reset_mock()
        # Never toggle a pin off, and never pin what has no app entry.
        for key in (pins[0], SETTINGS, 'app:unlisted'):
            drop(key, pins[1])
        self.apps.change.assert_not_called()
        # The dock shows the drop at once, so a pin that was not saved is taken back.
        self.launcher.signature = 'sent'
        self.apps.change.return_value = False
        self.launcher.dock.reset_mock()
        drop(running, pins[1])
        self.assertIsNone(self.launcher.signature)
        self.launcher.dock.assert_called_once_with()

    def test_overflow_keeps_all_tiles_and_folder_stack_anchor(self):
        from dock_stacks import folder_key

        folder = folder_key('/tmp/Downloads')
        self.apps.title.return_value = 'Downloads'
        self.apps._pinned_keys.return_value = self.keys[:10]
        self.apps._transient_order = []
        self.apps._trash_count = 0
        self.desktop.preferences = SimpleNamespace(size=40, dodge=False, position='bottom')
        self.desktop.settings.appearance.effective_scheme.return_value = 'light'
        self.desktop.settings.appearance.effective_accent.return_value = 'blue'
        self.desktop.settings.appearance.state = {'tinted': False}
        self.desktop.settings.appearance.effective_palette.return_value = dict(
            dock_fill=(1, 1, 1, 1), dock_rim=(0, 0, 0, 1), card_bg=(1, 1, 1),
            fg_primary=(0, 0, 0), accent_outline=(0, 0, 1), scheme='light',
        )
        self.desktop.activities = None
        self.layers.sizes = {'other': (420, 800)}
        self.layers.scales = {'other': 1}
        self.launcher._folder_keys = Mock(return_value=[folder])
        self.launcher._folder_snapshot = Mock(return_value=None)
        self.launcher._pair_keys = Mock(return_value=[])
        self.launcher.open_stack = Mock()
        NativeLauncher.dock(self.launcher)
        self.assertTrue(self.launcher.overflow['other'])
        sent = self.layers.send.call_args.kwargs
        tiles = sent['layouts']['other']['tiles']
        keys = [t['key'] for t in tiles]
        self.assertIn(folder, keys)
        self.assertNotIn(':more', keys)
        self.assertEqual(sent['layouts']['other']['barLength'], 420 - 16)
        self.launcher.dispatch(dict(kind='activate', key=folder, output='other', offset=120, bottom=73))
        key, anchor = self.launcher.open_stack.call_args.args
        self.assertEqual(key, folder)
        self.assertEqual((anchor['output'], anchor['offset'], anchor['bottom']), ('other', 120, 73))

    def test_automatic_tablet_dock_compacts_only_above_its_keyboard(self):
        self.desktop.preferences = SimpleNamespace(size=52, dodge=True, position='right')
        self.desktop.osk = SimpleNamespace(as_tablet=lambda: True)
        appearance = self.desktop.settings.appearance
        appearance.state = {'tinted': False}
        appearance.effective_palette.return_value = dict(
            dock_fill=[], dock_rim=[], card_bg=[], fg_primary=[], accent_outline=[], scheme='light',
        )
        self.desktop.activities = None
        self.apps._transient_order = []
        self.launcher._folder_keys = Mock(return_value=[])
        self.launcher._pair_keys = Mock(return_value=[])
        self.launcher.dock = lambda: NativeLauncher.dock(self.launcher)
        self.layers.sizes = {'eDP-1': (800, 600), 'HDMI-A-1': (1280, 720)}

        def layouts():
            return self.layers.send.call_args.kwargs['layouts']

        def keyboard(output, depth):
            self.launcher.dispatch(dict(kind='launcherDockKeyboard', output=output, depth=depth))

        self.launcher.dock()
        normal = layouts()['eDP-1']
        self.assertEqual((normal['position'], normal['dodge'], normal['handle']), ('bottom', False, False))
        self.assertFalse(normal['compact'])
        keyboard('HDMI-A-1', 250)
        external = layouts()['HDMI-A-1']
        self.assertEqual((external['position'], external['dodge'], external['handle']), ('right', True, False))
        self.assertFalse(external['compact'])
        self.assertEqual(layouts()['eDP-1'], normal)

        keyboard('eDP-1', 300)
        compact = layouts()['eDP-1']
        self.assertTrue(compact['compact'])
        self.assertFalse(compact['appsOnly'])
        self.assertEqual(compact['barLength'], 8 + len(normal['tiles']) * 44)
        self.assertEqual(self.launcher.dock_drop_zone('eDP-1', 400, 275), 'pin')
        self.assertIsNone(self.launcher.dock_drop_zone('eDP-1', 400, 390))

        self.layers.sizes['eDP-1'] = (800, 420)
        self.launcher.dock()
        collapsed = layouts()['eDP-1']
        self.assertTrue(collapsed['appsOnly'])
        self.assertEqual([tile['key'] for tile in collapsed['tiles']], [GRID])
        self.assertEqual(collapsed['barLength'], 52)
        self.assertIsNone(self.launcher.dock_drop_zone('eDP-1', 400, 100))

        keyboard('eDP-1', 0)
        self.assertEqual(layouts()['eDP-1'], normal)
        self.assertEqual(layouts()['HDMI-A-1'], external)
        self.assertEqual(self.desktop.preferences.position, 'right')
        self.assertTrue(self.desktop.preferences.dodge)

    def test_chooser_revalidates_live_rows(self):
        action = Mock()
        self.apps.status.return_value = (2, True)
        self.apps.menu_items.return_value = [('window:1', 'First', action), ('window:2', 'Second', action)]
        self.launcher.dispatch(dict(kind='activate', key=self.keys[0], output='screen'))
        self.apps.activate_app.assert_not_called()
        first = self.layers.send.call_args.kwargs
        self.assertTrue(first['show'])
        self.assertFalse(first['context'])
        self.apps.menu_items.return_value = [('window:2', 'Revised', action)]
        self.launcher.refresh_menu()
        current = self.layers.send.call_args.kwargs
        self.assertFalse(current['show'])
        self.assertEqual(current['rows'], [dict(key='window:2', title='Revised')])
        self.launcher.dispatch(dict(kind='launcherAction', index=0, generation=first['generation']))
        action.assert_not_called()
        self.apps.menu_items.return_value = []
        self.launcher.refresh_menu()
        self.layers.send.assert_called_with('launcherHide')
        self.assertFalse(self.launcher.actions)

    def test_menu_actions_expire_at_next_open_or_dismissal(self):
        action = Mock()
        self.apps.menu_items.return_value = [('new', 'New Window', action)]
        request = dict(kind='launcherContext', key=self.keys[0], output='screen', offset=20, bottom=100)
        self.launcher.dispatch(request)
        first = self.layers.send.call_args.kwargs['generation']
        self.launcher.dispatch(request)
        second = self.layers.send.call_args.kwargs['generation']
        self.launcher.dispatch(dict(kind='launcherAction', index=0, generation=first))
        self.launcher.dispatch(dict(kind='launcherAction', index=-1, generation=second))
        action.assert_not_called()
        self.launcher.dispatch(dict(kind='launcherAction', index=0, generation=second))
        self.launcher.dispatch(dict(kind='launcherAction', index=0, generation=second))
        action.assert_called_once()
        self.launcher.dispatch(request)
        self.launcher.dispatch(dict(kind='launcherClosed'))
        self.launcher.dispatch(dict(kind='launcherAction', index=0, generation=second+1))
        action.assert_called_once()


class InstantAnswerTest(unittest.TestCase):
    def check(self, answers):
        for query, value in answers.items():
            with self.subTest(query):
                self.assertEqual((instant_answer(query) or {}).get('value'), value)

    def test_math(self):
        self.check({
            '128 * 1.0825': '138.56', 'sqrt(144) + 2**5': '44', '(144 + 56) * 1.5': '300', '24 * 7': '168',
            '15% of 240': '36', '15%': '0.15', '200 + 10%': '220', '200 / 10%': '2000', '10 % 3': '1',
            '7 // 2': '3', '2^10': '1024', '2^3^2': '512', '-2**2': '-4', '2 × 3 ÷ 4': '1.5', '2+2=': '4',
            '0.1 + 0.2': '0.3', '1/3': '0.333333333333', '1,536 * 2': '3072', 'max(1,200)': '200', '007 + 1': '8',
            'sin(pi)': '0', 'cos(0)': '1', 'tan(0)': '0', 'asin(1) * 2 / pi': '1', 'acos(1)': '0', 'atan(0)': '0',
            'ln(e)': '1', 'log(1000)': '3', 'log10(100)': '2', 'log2(8)': '3', 'abs(-3)': '3',
            'round(2.5)': '3', 'floor(-1.5)': '-2', 'ceil(1.2)': '2', '2**64': '18446744073709551616',
            '1e-9 * 2': '2e-9',
        })

    def test_bases(self):
        self.check({
            '0xff to dec': '255', '0xff in dec': '255', '0xdeadbeef to dec': '3735928559', '255 to hex': '0xFF',
            '255 in bin': '0b11111111', '42 in bin': '0b101010', '42 in binary': '0b101010',
            '0b101010 to dec': '42', '0b101010 to hex': '0x2A', '0o755 to dec': '493', '8 as octal': '0o10',
            '-255 to hex': '-0xFF', '0xff + 1': '256', '1.5 to hex': None, 'files to hex': None,
        })
        self.assertEqual(instant_answer('0xFF'), dict(value='255', detail='0xFF · 0b11111111'))
        self.assertEqual(instant_answer('0b101010'), dict(value='42', detail='0b101010 · 0x2A'))

    def test_units(self):
        self.check({
            '72 f to c': '22.22 °C', '72°F in °C': '22.22 °C', '-40 c in f': '-40 °F', '-40 c to f': '-40 °F',
            '300 kelvin as celsius': '26.85 °C', '5.5 km in mi': '3.4175 mi', '5 in in cm': '12.7 cm',
            '6 ft to m': '1.8288 m', '1536 MiB to GiB': '1.5 GiB', '500 mb to gb': '0.5 GB', '8 Mb to MB': '1 MB',
            '2.5 lb to kg': '1.134 kg', '16 oz to lb': '1 lb', '3 fl oz to ml': '88.7206 mL', '1 tbsp to tsp': '3 tsp',
            '1 gal in l': '3.7854 L', '1 week in days': '7 d', '90 min to h': '1.5 h', '60 mph to km/h': '96.5606 km/h',
            '10 knot in m/s': '5.1444 m/s', '180° to rad': '3.1416 rad', 'pi rad to deg': '180°',
            '5 kg to km': None, 'km to mi': None, '5 to cm': None,
        })

    def test_app_names_and_code_are_not_answers(self):
        for query in ('files', 'mail', 'chess', 'camera', 'watch', 'tv', 'c', 'f', 'e', 'pi', '42', '-5', '7-zip',
                      '3d', 'music in c', 'save as pdf', '1/0', '(-8)**0.5', 'asin(2)', '2**99999', '9**9**9**9',
                      '1e300*1e300', '(' * 150 + '1', '1' * 500, "__import__('os')", '(1).real', '2(3)', '1j*2',
                      '1 if 1 else 2', 'lambda: 0', '[1]*3', '_percent(5)', ''):
            with self.subTest(query):
                self.assertIsNone(instant_answer(query))


class LauncherAnswersTest(RecallFixture):
    """Rows beside the apps, with disposable content, a real index and no window."""

    def setUp(self):
        super().setUp()
        self.desktop = SimpleNamespace(
            personal=True, open=Mock(return_value=False), assistant=Mock(), launcher=Mock(),
            mcp=SimpleNamespace(_dbus_app_mcp_perform=Mock(return_value=None)), settings=Mock())
        self.layers = Mock(sizes={'screen': (1280, 800)}, scales={'screen': 1}, desktop=self.desktop)
        self.desktop.layers = self.layers
        self.apps = self.desktop.launcher
        self.apps.catalog.apps, self.apps.catalog.groups = {}, {}
        self.apps.catalog.search.return_value = []
        self.apps._pinned_keys.return_value = []
        self.launcher = NativeLauncher(self.layers)
        self.launcher.tile = lambda key: dict(key=key, title=key)
        self.addCleanup(self.settle)
        self.sequence = 0
        self.launcher.toggle()

    def settle(self):
        search, self.launcher.search = self.launcher.recall, None
        while GLib.MainContext.default().iteration(False):
            pass  # A queued result must not search the next test's home.
        self.pump(lambda: not search.searching and not search.refreshing)
        for index in filter(None, (search.reader, search.writer)):
            index.close()

    def pump(self, ready):
        context, until = GLib.MainContext.default(), time.monotonic() + 5
        while not ready():
            self.assertLess(time.monotonic(), until, 'Timed out')
            context.iteration(False)
            time.sleep(.002)

    def type(self, query):
        """Send one query as LumenShell does. Return its rows and how long the main loop was busy."""
        self.sequence += 1
        self.launcher.dispatch(dict(kind='launcherQuery', query=query, sequence=self.sequence, group=0))
        self.launcher.pending = False
        begun = time.perf_counter()
        self.launcher.results()
        return self.rows(), time.perf_counter() - begun

    def rows(self):
        return self.layers.send.call_args.kwargs['extras']

    def kinds(self, query):
        return [row['kind'] for row in self.type(query)[0]]

    def recall(self, query):
        self.type(query)
        self.pump(lambda: any(row['kind'] == 'recall' for row in self.rows()))
        return [row for row in self.rows() if row['kind'] == 'recall']

    def activate(self, row):
        self.launcher.dispatch(dict(kind='launcherExtra', key=row['key']))
        self.assertIsNone(self.launcher.search)
        self.pump(lambda: not self.launcher.opening.busy)

    def quickest(self, query):
        """The best of several runs, so a busy test machine does not count against the code."""
        best, until = self.type(query)[1], time.monotonic() + 3
        while best >= KEYSTROKE_SECONDS and time.monotonic() < until:
            best = min(best, self.type(query)[1])
        return best

    def test_result_is_copied_and_the_launcher_closes(self):
        for query, value in (('24 * 7', '168'), ('72 f to c', '22.22 °C'), ('0xff to dec', '255')):
            rows, _ = self.type(query)
            self.assertEqual([row['kind'] for row in rows], ['calc', 'assistant'])
            self.assertEqual((rows[0]['title'], rows[0]['value'], rows[0]['hint']), (value, value, 'Enter  Copy'))
            with patch.object(capture, 'copy_text_to_clipboard') as copy:
                self.activate(rows[0])
                self.pump(lambda: copy.called)
            copy.assert_called_once_with(value)
            self.launcher.toggle()

    def test_apps_and_answers_travel_together(self):
        self.apps.catalog.apps = {'files.desktop': None}
        self.apps.catalog.search.return_value = ['files.desktop']
        self.assertEqual(self.kinds('files'), ['assistant'])
        sent = self.layers.send.call_args.kwargs
        self.assertEqual(([row['key'] for row in sent['rows']], sent['keys']), (['files.desktop'],) * 2)
        self.assertEqual(self.kinds(''), [])
        self.assertEqual(self.kinds('   '), [])

    def test_answers_fit_between_keystrokes(self):
        self.write('LumenStep/Documents/Turbine.md', 'turbine housing')
        for number in range(200):
            self.write(f'LumenStep/Documents/n{number}.md', f'turbine {number} ' + 'filler words ' * 200)
        self.recall('turbine')
        reference_mcp.warm_offline_dictionary()
        for query in ('128 * 1.0825', '72 f to c', '0xff to dec', 'files', 'define water', 'turbine', 'turbine fil'):
            with self.subTest(query):
                self.assertLess(self.quickest(query), KEYSTROKE_SECONDS)

    def test_a_slow_index_never_delays_a_key(self):
        def slow(*_args, **_options):
            time.sleep(1)
            return []

        with patch('native_launcher.recall.RecallIndex.search', slow):
            rows, spent = self.type('turbine')
            self.assertEqual([row['kind'] for row in rows], ['assistant'])
            self.assertLess(spent, .5)
            self.pump(lambda: not self.launcher.recall.searching and not self.launcher.recall.refreshing)

    def dictionary(self):
        text = b'harbor\n    n 1: a sheltered port where ships can take on cargo\n'
        code = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
        self.write('dict/wn.dict', text)
        self.write('dict/wn.index', f'harbor\tA\t{code[len(text) // 64]}{code[len(text) % 64]}\n')
        self.enterContext(patch.dict(os.environ, LUMEN_DICTIONARY_DIRS=str(self.home / 'dict')))

    def test_define_works_offline_and_in_preview(self):
        self.dictionary()
        self.desktop.personal = False
        row, *rest = self.type('  Define  harbors ')[0]
        self.assertEqual([other['kind'] for other in rest], ['assistant'])
        self.assertEqual(row['key'], 'extra:define:harbor')
        self.assertEqual(row['title'], 'harbor — noun · A sheltered port where ships can take on cargo')
        self.assertEqual(row['detail'], 'WordNet · Open in Dictionary')
        self.assertLess(self.quickest('define harbor'), KEYSTROKE_SECONDS)
        self.activate(row)
        self.desktop.mcp._dbus_app_mcp_perform.assert_called_once_with(
            'org.lumenstep.dictionary', 'open_word', {'word': 'harbor'})
        self.desktop.open.assert_called_once_with('Dictionary', args=['-Define', 'harbor'])
        self.launcher.toggle()
        for query in ('define', 'define ', 'define zzqxv', 'define 42'):
            self.assertEqual(self.kinds(query), ['assistant'], query)

    @unittest.skipUnless(Path('/usr/share/dictd/wn.index').is_file(), 'WordNet is not installed')
    def test_define_reads_the_installed_dictionary(self):
        reference_mcp.warm_offline_dictionary()
        row = self.type('define lumen')[0][0]
        self.assertEqual((row['kind'], row['key']), ('define', 'extra:define:lumen'))
        self.assertIn('luminous flux', row['title'])
        self.assertLess(self.quickest('define lumen'), KEYSTROKE_SECONDS)

    def test_define_reuses_a_running_dictionary(self):
        self.dictionary()
        self.desktop.mcp._dbus_app_mcp_perform.return_value = {'ok': True, 'word': 'harbor'}
        self.activate(self.type('define harbor')[0][0])
        self.desktop.open.assert_called_once_with('Dictionary', args=[])

    def test_lock_hides_everything_private(self):
        self.dictionary()
        self.write('LumenStep/Documents/Turbine.md', 'turbine housing')
        row = self.recall('turbine')[0]
        self.lock()
        self.assertEqual(self.kinds('turbine'), [])
        self.assertEqual(self.kinds('define harbor'), [])
        self.assertEqual(self.kinds('2 + 2'), ['calc'])
        # A row drawn just before the lock opens nothing.
        self.launcher.targets[row['key']] = opened = Mock()
        self.activate(row)
        opened.assert_not_called()
        self.launcher.toggle()
        self.launcher.dispatch(dict(kind='launcherAsk', query='turbine'))
        self.desktop.assistant.show.assert_not_called()

    def test_topic_search_filters_sources_and_only_opens_the_original(self):
        import ambient
        control = ambient.Ambient(True, self.run_dir)
        self.addCleanup(control.shutdown)
        control.change('enabled', True)
        control.change('documents', True)
        control.tick()
        control.worker.join(3)
        control.tick()
        note = self.write('Documents/tickets.md', 'Railway and hotel reservations in Coimbra.')
        row, = self.recall('find my notes about a vacation in Coimbra')
        self.assertIn('Documents/Travel', row['detail'])
        self.activate(row)
        self.assertEqual(self.desktop.assistant.activate_outcome.call_args.args[1]['path'], str(note))
        self.assertFalse((note.parent / 'Travel').exists())

    def test_recall_is_personal_and_limited(self):
        for name in 'abcde':
            self.write(f'LumenStep/Documents/{name}.md', 'turbine housing')
        rows = self.recall('turbine')
        self.assertEqual(len(rows), 3)
        self.assertEqual(self.rows()[-1]['kind'], 'assistant')
        self.assertIn('Editor — turbine housing', rows[0]['detail'])
        for query in ('tu', '. . .', '2 + 2 + 2'):
            self.assertNotIn('recall', self.kinds(query), query)
        # A name, a mock or a missing attribute is not permission.
        for desktop in (dict(personal=False), dict(personal=None), dict(personal='yes'),
                        dict(personal=False, mcp=SimpleNamespace(personal=True))):
            with patch.multiple(self.desktop, **desktop), patch.object(self.launcher.recall, 'find') as find:
                self.assertEqual(self.kinds('turbine'), ['assistant'])
                find.assert_not_called()

    def test_recall_follows_the_session_kind_of_the_shell(self):
        # shell.Desktop has no `personal` of its own.
        del self.desktop.personal
        with patch.object(self.launcher.recall, 'find', return_value=[]) as find:
            for personal in (False, True):
                self.desktop.mcp.personal = personal
                self.type('turbine')
                self.assertEqual(find.called, personal)

    def test_late_rows_answer_only_the_current_query(self):
        ready = self.launcher._recall_ready
        self.type('turbine')
        self.layers.send.reset_mock()
        ready('turb')
        self.layers.send.assert_not_called()
        ready('turbine')
        self.assertEqual(self.layers.send.call_args.kwargs['sequence'], self.sequence)
        self.launcher.dispatch(dict(kind='launcherClosed'))
        self.layers.send.reset_mock()
        ready('turbine')
        self.layers.send.assert_not_called()

    def test_rows_arrive_when_another_index_read_the_files(self):
        """Super+/ can finish the shared index between this search and its refresh."""
        self.write('LumenStep/Documents/Turbine.md', 'turbine housing')
        refresh = RecallIndex.refresh_if_stale

        def after_another(index, **limits):
            other = self.index()
            self.assertTrue(other.refresh()['complete'])
            done = refresh(index, **limits)
            other.close()
            return done

        with patch.object(RecallIndex, 'refresh_if_stale', after_another):
            self.assertEqual(self.recall('turbine')[0]['title'], 'Turbine.md')
            self.settle()

    def test_indexed_note_opens_and_a_deleted_one_does_not(self):
        path = self.write('LumenStep/Documents/Turbine.md', 'turbine housing')
        self.desktop.assistant = None
        self.activate(self.recall('turbine')[0])
        self.desktop.open.assert_called_once_with('Editor', args=[str(path)])
        self.launcher.toggle()
        row = self.recall('turbine')[0]
        path.unlink()
        self.activate(row)
        self.desktop.open.assert_called_once()
        self.desktop.settings.error.assert_called_once()

    def test_indexed_recording_opens_at_the_matched_second(self):
        self.write_recording()
        self.desktop.assistant = None
        row, = self.recall('chamfer')
        self.assertIn('Recorder · 00:19', row['detail'])
        self.activate(row)
        self.desktop.open.assert_called_once_with(
            'Recorder', args=['-SelectRecording', 'rec-7', '-SeekSeconds', '19.40'])

    def test_every_kind_opens_its_exact_record(self):
        note, pdf = self.write('LumenStep/Documents/a.md', 'x'), self.write('LumenStep/Documents/b.pdf', 'x')
        # kind: hit fields, launch arguments, live operation and its arguments
        cases = {
            'note': (dict(path=str(note)), 'Editor', [str(note)], None, {}),
            'pdf': (dict(path=str(pdf), page=4), 'Preview', ['-Document', str(pdf), '-Page', '4'],
                    'open_page', {'path': str(pdf), 'page': 4}),
            'recording': (dict(item_id='rec-7', seek_seconds=19.4), 'Recorder',
                          ['-SelectRecording', 'rec-7', '-SeekSeconds', '19.40'],
                          'open_recording', {'recording_id': 'rec-7', 'seek_seconds': 19.4}),
            'article': (dict(item_id='art-1'), 'Reader', ['-SelectArticle', 'art-1'],
                        'open_article', {'article_id': 'art-1'}),
            'event': (dict(item_id='ev-1', subtitle='Calendar · 2026-12-24 09:00'), 'Calendar',
                      ['-SelectEvent', 'ev-1', '-SelectDate', '2026-12-24'], 'open_event', {'event_id': 'ev-1'}),
            'contact': (dict(item_id='c-1'), 'Contacts', ['-SelectContact', 'c-1'],
                        'open_contact', {'contact_id': 'c-1'}),
            'mail': (dict(item_id='<m@x>'), 'Mail', ['-SelectMessage', '<m@x>'],
                     'open_message', {'message_id': '<m@x>'}),
        }
        # The real Assistant routing, without starting its broker.
        broker = SimpleNamespace(lock_path=self.run_dir / 'locked', desktop=self.desktop,
                                 _run_on_desktop_main=lambda action: action())
        broker.activate_outcome = AssistantBroker.activate_outcome.__get__(broker)
        perform = self.desktop.mcp._dbus_app_mcp_perform
        for kind, (fields, app, args, operation, live) in cases.items():
            hit = dict(dict(kind=kind, title='Turbine', subtitle=app, snippet='', path='', item_id='', page=None,
                            seek_seconds=None, app=app), **fields)
            for assistant in (None, broker):
                for running in (False, True) if operation and (assistant or kind in ('event', 'contact', 'mail')) \
                        else (False,):
                    with self.subTest(kind, assistant=bool(assistant), running=running):
                        self.desktop.assistant = assistant
                        self.desktop.open.reset_mock()
                        perform.reset_mock()
                        perform.return_value = {'ok': True} if running else None
                        if self.launcher.search is None:
                            self.launcher.toggle()
                        with patch.object(self.launcher.recall, 'find', return_value=[hit]):
                            row = self.type('turbine')[0][0]
                        self.activate(row)
                        if running:
                            bus, name, sent = perform.call_args.args
                            self.assertEqual((bus, name), (f'org.lumenstep.{app.lower()}', operation))
                            self.assertLessEqual(live.items(), sent.items())
                            self.desktop.open.assert_not_called()
                        else:
                            self.desktop.open.assert_called_once_with(app, args=args)

    def test_stores_reach_their_own_apps(self):
        """Index real store files, so the record IDs are the ones the apps save."""
        self.desktop.assistant = None
        self.write('GNUstep/Library/LumenCalendar/home.ics', 'BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:ev-1\n'
                   'DTSTART:20261224T090000\nSUMMARY:Gearbox handover\nEND:VEVENT\nEND:VCALENDAR\n')
        self.write('GNUstep/Library/LumenContacts/AddressBook.plist', plistlib.dumps(
            [{'FirstName': 'Ada', 'LastName': 'Gearwright', 'UID': 'c-1'}]))
        self.activate(self.recall('handover')[0])
        self.desktop.open.assert_called_with(
            'Calendar', args=['-SelectEvent', 'ev-1', '-SelectDate', '2026-12-24'])
        self.launcher.toggle()
        self.activate(self.recall('gearwright')[0])
        self.desktop.open.assert_called_with('Contacts', args=['-SelectContact', 'c-1'])

    def test_assistant_gets_an_unsent_draft(self):
        show = self.desktop.assistant.show
        row = self.type(' plan my week ')[0][-1]
        self.assertEqual((row['title'], row['hint']), ('Ask Assistant: “plan my week”', 'Shift+Enter'))
        self.activate(row)
        show.assert_called_once_with(prompt='plan my week', auto_send=False)
        # Shift+Enter carries its own text, so it works before the rows arrive.
        self.launcher.toggle()
        self.launcher.dispatch(dict(kind='launcherAsk', query='plan my day '))
        show.assert_called_with(prompt='plan my day', auto_send=False)
        self.assertIsNone(self.launcher.search)
        show.reset_mock()
        self.launcher.toggle()
        self.launcher.dispatch(dict(kind='launcherAsk', query='  '))
        show.assert_not_called()

    def test_assistant_socket_fallback_never_sends(self):
        self.desktop.assistant = None
        sent = []
        with patch.object(notification_ui, 'stage_prompt', lambda path, prompt: sent.append((path, prompt))):
            self.type('plan')
            self.launcher.dispatch(dict(kind='launcherAsk', query='plan'))
            self.pump(lambda: sent)
        self.assertEqual(sent, [(self.run_dir / 'lumen-assistant.sock', 'plan')])

    def test_stale_and_unknown_rows_do_nothing(self):
        row = self.type('24 * 7')[0][0]
        self.type('files')
        with patch.object(self.launcher, '_copy') as copy:
            self.launcher.dispatch(dict(kind='launcherExtra', key=row['key']))
            copy.assert_not_called()

    def test_payload_is_plain_json(self):
        self.write('LumenStep/Documents/Turbine.md', 'turbine housing')
        self.recall('turbine')
        json.dumps(self.layers.send.call_args.kwargs['extras'])


if __name__ == '__main__':
    unittest.main()
