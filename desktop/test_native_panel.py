# SPDX-License-Identifier: GPL-2.0-or-later
"""Live menu trees without an installed shell, bus connection or real applications."""
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import clock_format
from native_panel import Dbusmenu, Gio, GLib, Menu, NativePanel, label, panel_items, shortcut


class MenuTest(unittest.TestCase):
    def setUp(self):
        self.tree = Menu(self, 'focus1')
        self.addCleanup(self.tree.stop)

    def changed(self, *_):
        self.tree.cache = None

    def test_dbusmenu_live_properties(self):
        root = Dbusmenu.Menuitem.new_with_id(0)
        menu = Dbusmenu.Menuitem.new_with_id(10)
        menu.property_set('label', '_View')
        root.child_append(menu)
        child = Dbusmenu.Menuitem.new_with_id(11)
        child.property_set('label', '_Source')
        child.property_set('toggle-type', 'checkmark')
        child.property_set_int('toggle-state', 0)
        child.property_set_variant('shortcut', GLib.Variant('aas', [['Control', 'Shift', 's']]))
        menu.child_append(child)
        self.tree.client = SimpleNamespace(get_root=lambda: root)
        item = self.tree.rows()[0]['children'][0]
        self.assertEqual(item['shortcut'], 'Ctrl+Shift+S')
        self.assertEqual(item['checked'], 0)
        events = []
        child.connect('event', lambda _, name, *args: events.append(name))
        self.tree.dispatch(item['id'], 'clicked')
        self.assertEqual(events, ['clicked'])
        child.property_set_int('toggle-state', 1)
        child.property_set_bool('enabled', False)
        updated = self.tree.rows()[0]['children'][0]
        self.assertTrue(updated['checked'])
        self.assertTrue(updated['disabled'])
        self.tree.dispatch(item['id'], 'clicked')
        self.assertEqual(events, ['clicked'])
        child.property_set_bool('visible', False)
        self.assertEqual(self.tree.rows()[0]['children'], [])

    def test_only_a_lumenstep_app_is_asked_again_while_its_menu_shows(self):
        root = Dbusmenu.Menuitem.new_with_id(0)
        menu = Dbusmenu.Menuitem.new_with_id(10)
        menu.property_set('label', 'Job')
        root.child_append(menu)
        self.tree.client = SimpleNamespace(get_root=lambda: root)
        self.global_menu = SimpleNamespace(bus=MagicMock())
        key = self.tree.rows()[0]['id']
        self.tree.dispatch(key, 'opened')
        self.assertFalse(self.tree.asking)
        self.tree.bridged = ':1.7'
        self.tree.dispatch(key, 'opened')
        self.assertTrue(self.tree.asking)
        self.assertTrue(self.tree.ask())
        call = self.global_menu.bus.call.call_args.args
        self.assertEqual((call[0], call[3], call[4].unpack()), (':1.7', 'AboutToShow', (10,)))
        self.tree.dispatch(key, 'closed')
        self.assertFalse(self.tree.asking or self.tree.showing)

    def test_gmenu_stateful_targets_and_dynamic_sections(self):
        actions = Gio.SimpleActionGroup()
        selected = Gio.SimpleAction.new_stateful(
            'mode', GLib.VariantType('s'), GLib.Variant('s', 'source'))
        actions.add_action(selected)
        self.tree.groups['win'] = actions
        self.tree.listen(actions, 'action-state-changed', 'action-enabled-changed')
        self.tree.model = Gio.Menu()
        self.tree.model.append('_Source', 'win.mode::source')
        section = Gio.Menu()
        self.tree.model.append_section(None, section)
        self.assertEqual(len(self.tree.rows()), 1)
        section.append('_Formatted', 'win.mode::formatted')
        source, divider, formatted = self.tree.rows()
        self.assertTrue(source['checked'] and divider['separator'])
        self.assertFalse(formatted['checked'])
        self.tree.dispatch(formatted['id'], 'clicked')
        self.assertEqual(selected.get_state().unpack(), 'formatted')
        self.assertTrue(self.tree.rows()[2]['checked'])
        selected.set_enabled(False)
        self.assertTrue(self.tree.rows()[0]['disabled'])
        self.tree.dispatch(source['id'], 'clicked')
        self.assertEqual(selected.get_state().unpack(), 'formatted')
        section.remove_all()
        self.assertEqual(len(self.tree.rows()), 1)

    def test_menu_grab_and_focus_switch(self):
        current = ('wl-123-1', 'Editor', 'local')
        focus = SimpleNamespace(views=[], current=current)
        panel = NativePanel(SimpleNamespace(desktop=SimpleNamespace(global_menu=focus),
                                            controls=SimpleNamespace(output=None)))
        self.addCleanup(panel.stop)
        first = panel.active
        focus.current = None
        panel.present(None)
        self.assertTrue(panel.unfocus)
        panel.dispatch(dict(kind='panelPopup', active=True))
        self.assertFalse(panel.unfocus)
        panel.present(None)
        self.assertFalse(panel.unfocus)
        panel.dispatch(dict(kind='panelPopup', active=False))
        self.assertTrue(panel.unfocus)
        panel.dispatch(dict(kind='panelPopup', active=True))
        self.assertFalse(panel.unfocus)
        self.assertIs(panel.active, first)
        focus.current = ('wl-234-2', 'Files', 'local')
        panel.present(focus.current)
        self.assertNotEqual(panel.active.prefix, first.prefix)
        self.assertEqual(focus.views, [panel])

    def test_reveal_requires_the_same_window_and_live_command(self):
        from actions_broker import AppMenuSession

        entry = ('wl-123-1', 'Sample', 'GMenu', ':1.25', '/Bar', '', '', '/Window')
        focus = SimpleNamespace(views=[], current=None, generation=7, active=lambda: entry)
        desktop = SimpleNamespace(global_menu=focus, notifications=SimpleNamespace(output=lambda: 'Screen'))
        desktop.layers = layers = MagicMock(desktop=desktop)
        panel = layers.panel = NativePanel(layers)
        self.addCleanup(panel.stop)
        panel.current = focus.current = entry
        session = AppMenuSession(desktop, entry, focus.generation, lambda: None)
        self.addCleanup(session.stop)
        session.model = panel.active.model = Gio.Menu()
        group = Gio.SimpleActionGroup()
        action = Gio.SimpleAction.new('choose', GLib.VariantType.new('s'))
        invoked = []
        action.connect('activate', lambda *_: invoked.append(True))
        group.add_action(action)
        panel.active.groups['win'] = session.groups['win'] = group
        submenu = Gio.Menu()
        submenu.append('Choose', 'win.choose::first')
        session.model.append_submenu('File', submenu)
        row, = session.commands()
        parent, = panel.active.rows()
        path = [parent['id'], parent['children'][0]['id']]
        self.assertTrue(session.reveal(row['id'], row['menu_path']))
        layers.send.assert_called_once_with('panelReveal', epoch=panel.epoch, path=path, output='Screen')
        layers.send.reset_mock()
        self.assertFalse(session.reveal(row['id'], 'Edit → Choose'))
        self.assertFalse(session.reveal('desktop:lock', 'File → Choose'))
        focus.generation += 1
        self.assertFalse(session.reveal(row['id'], row['menu_path']))
        focus.generation -= 1
        focus.active = lambda: ('wl-123-2', *entry[1:])
        self.assertFalse(session.reveal(row['id'], row['menu_path']))
        focus.active = lambda: entry
        action.set_enabled(False)
        self.assertFalse(session.reveal(row['id'], row['menu_path']))
        action.set_enabled(True)
        # Same title at the same index, but a different radio value.
        submenu.remove_all()
        submenu.append('Choose', 'win.choose::second')
        self.assertFalse(session.reveal(row['id'], row['menu_path']))
        session.disconnected = True
        self.assertFalse(session.reveal(row['id'], row['menu_path']))
        layers.send.assert_not_called()
        self.assertEqual(invoked, [])

    def test_clock_follows_the_preference_on_the_next_redraw(self):
        desktop = MagicMock(activities=None, workspaces=None, privacy=None)
        desktop.build_system_menu.return_value = []
        desktop.global_menu = SimpleNamespace(views=[], current=None)
        desktop.settings.appearance.effective_palette.side_effect = None
        desktop.settings.appearance.effective_palette.return_value = dict.fromkeys(
            ('panel_fg', 'menu_bg', 'menu_border', 'menu_fg', 'menu_accel', 'fg_disabled', 'accent', 'accent_fg'),
            (0, 0, 0)) | {'panel_fill': (0, 0, 0, 1), 'scheme': 'light'}
        desktop.notifications = SimpleNamespace(cue=None, history=None)
        layers = MagicMock(desktop=desktop)
        layers.controls.indicators.return_value = []
        panel = NativePanel(layers)
        self.addCleanup(panel.stop)
        with patch.object(clock_format, '_session_mode', '12h'):
            panel.refresh()
            sent = layers.send.call_args.kwargs
            self.assertRegex(sent['clock'], r'^\w{3}  \w{3} \d+     \d{1,2}:\d\d [AP]M$')
            self.assertRegex(sent['shortClock'], r'^\d{1,2}:\d\d [AP]M$')
            clock_format.write_clock_format_pref('24h', personal=False)
            panel.refresh()
        sent = layers.send.call_args.kwargs
        self.assertRegex(sent['clock'], r'^\w{3}  \w{3} \d+     \d\d:\d\d$')
        self.assertRegex(sent['shortClock'], r'^\d\d:\d\d$')

    def test_lazy_gmenu_submenu(self):
        group = Gio.SimpleActionGroup()
        open_state = Gio.SimpleAction.new_stateful('open', None, GLib.Variant('b', False))
        group.add_action(open_state)
        self.tree.groups['app'] = group
        self.tree.model = Gio.Menu()
        item = Gio.MenuItem.new_submenu('Recent', Gio.Menu())
        item.set_attribute_value('submenu-action', GLib.Variant('s', 'app.open'))
        self.tree.model.append_item(item)
        key = self.tree.rows()[0]['id']
        self.tree.dispatch(key, 'opened')
        self.assertTrue(open_state.get_state().unpack())
        self.tree.dispatch(key, 'closed')
        self.assertFalse(open_state.get_state().unpack())

    def test_clipboard_action_waits_for_same_focused_window(self):
        current = ('wl-123-1', 'Editor', 'local')
        focus = SimpleNamespace(views=[], current=current)
        panel = NativePanel(SimpleNamespace(desktop=SimpleNamespace(global_menu=focus),
                                            controls=SimpleNamespace(output=None)))
        self.addCleanup(panel.stop)
        menu = panel.active
        menu.model = Gio.Menu()
        menu.model.append('Paste', 'win.paste')
        group = Gio.SimpleActionGroup()
        action = Gio.SimpleAction.new('paste', None)
        clicks = []
        action.connect('activate', lambda *_: clicks.append(True))
        group.add_action(action)
        menu.groups['win'] = group
        menu.listen(group, 'action-enabled-changed')
        key = menu.rows()[0]['id']
        panel.dispatch(dict(kind='panelPopup', active=True))
        focus.current = None
        action.set_enabled(False)
        self.assertFalse(menu.rows()[0]['disabled'])
        panel.dispatch(dict(kind='panelPopup', active=False))
        deadline = GLib.get_monotonic_time()+300000
        self.assertTrue(panel.activate_after_grab(menu, key, deadline))
        focus.current = current
        self.assertTrue(panel.activate_after_grab(menu, key, deadline))
        action.set_enabled(True)
        self.assertFalse(panel.activate_after_grab(menu, key, deadline))
        focus.current = ('wl-123-2', 'Editor', 'local')
        panel.present(focus.current)
        self.assertFalse(panel.activate_after_grab(menu, key, deadline))
        self.assertEqual(clicks, [True])

    def test_electron_command_waits_for_its_window(self):
        current = ('wl-123-1', 'Chat', 'DBusMenu', ':1.9', '/com/canonical/menu/1')
        focus = SimpleNamespace(views=[], current=current)
        panel = NativePanel(SimpleNamespace(desktop=SimpleNamespace(global_menu=focus),
                                            controls=SimpleNamespace(output=None)))
        self.addCleanup(panel.stop)
        self.assertTrue(panel.active.waits)
        clicks = []
        panel.active.dispatch = lambda key, event: clicks.append((key, event))
        panel.system = {}
        with patch('native_panel.GLib.timeout_add') as later:
            panel.dispatch(dict(kind='panelPopup', active=True))
            panel.dispatch(dict(kind='panelAction', id='1:5', event='opened'))
            panel.dispatch(dict(kind='panelAction', id='1:5', event='clicked'))
            self.assertEqual(clicks, [('1:5', 'opened')])
            self.assertEqual(later.call_args.args[1:4], (panel.activate_after_grab, panel.active, '1:5'))
            # A native app takes its command at once.
            panel.active.waits = False
            panel.dispatch(dict(kind='panelAction', id='1:5', event='clicked'))
        self.assertEqual(clicks[1:], [('1:5', 'clicked')])

    def test_shortcut_keys_named_by_their_character(self):
        for key, name in (('n', 'N'), ('=', '='), ('\r', 'Enter'), ('\b', 'Backspace'), ('\x7f', 'Delete'),
                          ('\t', 'Tab'), ('\x1b', 'Esc'), ('Return', 'Enter')):
            self.assertEqual(shortcut(['Control', key]), 'Ctrl+' + name)

    def test_system_star_and_app_label(self):
        system = [dict(id='settings', title='Settings')]
        file = dict(id='file', title='File', children=[])
        self.assertEqual(panel_items(system, None, [file]),
                         [dict(id='system', title='LumenStep', bold=True, children=system)])
        star, menu = panel_items(system, 'Mail', [file])
        self.assertEqual(star, dict(id='system', title='Mail', bold=True, children=system))
        self.assertIs(menu, file)
        placeholder = dict(id='mail', title='LumenMail', disabled=True, children=[])
        self.assertEqual(panel_items(system, 'Mail', [placeholder, file]), [star, menu])

    def test_exported_app_menu_remains_interactive(self):
        for alias in ('App', 'GWorkspace', 'Files'):
            app = dict(id='app', title=alias, children=[dict(title='Quit')])
            star, title = panel_items([], 'Files', [app])
            self.assertEqual(star['title'], '')
            self.assertEqual(title, dict(app, title='Files', bold=True))
            self.assertEqual(app['title'], alias)

    def test_process_placeholder_before_real_app_menu(self):
        app = dict(id='controls', title='Controls', children=[dict(title='Quit')])
        star, title = panel_items([], 'Controls', [dict(title='Gallery', disabled=True), app])
        self.assertEqual(star['title'], '')
        self.assertEqual(title, dict(app, bold=True))

    def test_animated_panel_indicator_artwork_and_reduced_motion(self):
        import cairo
        import os
        from capture import draw_tray_icon
        from clipboard import clipboard_icon
        from notification_ui import SPATIAL_FAST, Spring, bell

        palette = {'panel_fg': (255, 255, 255), 'accent': (66, 99, 235)}
        b_rest = bytes(bell(palette, (0, 0), 0.0).get_data())
        b_swung = bytes(bell(palette, (0, 0), 0.75).get_data())
        self.assertNotEqual(b_rest, b_swung)

        c_rest = bytes(clipboard_icon(palette, True, 0.0).get_data())
        c_clasped = bytes(clipboard_icon(palette, True, 0.85).get_data())
        self.assertNotEqual(c_rest, c_clasped)

        def cam_bytes(aperture):
            surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, 44, 44)
            surf.set_device_scale(2, 2)
            draw_tray_icon(cairo.Context(surf), 22, 22, 'idle', 0, False, aperture)
            return bytes(surf.get_data())

        self.assertNotEqual(cam_bytes(0.0), cam_bytes(0.8))

        star = Spring(0.0, (24.0, 0.82), quantum=0.003)
        star.target(1.0, now=10.0, reduced=False)
        self.assertTrue(star.active)
        # Even if initial menu popup setup stalls >33ms, the step clamp keeps
        # the first visible clockwise opening frame near 1/60s rather than 90 deg.
        now = 10.08
        if star.active and now - star.updated > 1.0 / 30.0:
            star.updated = now - 1.0 / 60.0
        star.advance(now)
        self.assertGreater(star.value, 0.03)
        self.assertLess(star.value, 0.35)
        # Subsequent 60 Hz steps advance monotonically clockwise toward +90 deg
        # and reverse counterclockwise back toward 0 deg on close.
        prev = star.value
        star.advance(now + 1.0 / 60.0)
        self.assertGreater(star.value, prev)
        star.advance(now + 0.30)
        self.assertAlmostEqual(star.value, 1.0, places=2)
        star.target(0.0, now=now + 0.30, reduced=False)
        star.advance(now + 0.30 + 1.0 / 60.0)
        self.assertLess(star.value, 0.97)
        self.assertGreater(star.value, 0.5)
        old = os.environ.get('LUMEN_REDUCED_MOTION')
        try:
            os.environ['LUMEN_REDUCED_MOTION'] = '1'
            star.target(0.0, now=10.1, reduced=True)
            self.assertFalse(star.active)
            self.assertEqual(star.value, 0.0)
        finally:
            if old is None:
                os.environ.pop('LUMEN_REDUCED_MOTION', None)
            else:
                os.environ['LUMEN_REDUCED_MOTION'] = old

    def test_clock_pull_only_previews_a_closed_calendar_on_a_live_output(self):
        desktop = MagicMock(global_menu=SimpleNamespace(views=[], current=None))
        layers = MagicMock(desktop=desktop, sizes={'HEADLESS-1': (1440, 900)})
        panel = NativePanel(layers)
        self.addCleanup(panel.stop)
        request = dict(kind='panelPull', key='clock', output='HEADLESS-1', request=5, x=1370)
        clock = desktop.clock_popover
        clock.is_open.return_value = True
        panel.dispatch(request)
        clock.is_open.return_value = False
        panel.dispatch(dict(request, output='gone'))
        clock.pull_state.assert_not_called()
        layers.send.assert_not_called()
        clock.pull_state.return_value = {'monthTitle': 'December 2026'}
        panel.dispatch(request)
        layers.send.assert_called_once_with('panelPull', key='clock', output='HEADLESS-1',
                                            request=5, screenWidth=1440, screenHeight=900,
                                            monthTitle='December 2026')
        clock.toggle_native.assert_not_called()

    def test_quick_settings_panel_model_dispatch_and_mock_safety(self):
        desktop = MagicMock(activities=None, workspaces=None, privacy=None)
        desktop.build_system_menu.return_value = []
        desktop.global_menu = SimpleNamespace(views=[], current=None)
        desktop.settings.appearance.effective_palette.return_value = dict.fromkeys(
            ('panel_fg', 'menu_bg', 'menu_border', 'menu_fg', 'menu_accel', 'fg_disabled', 'accent', 'accent_fg'),
            (0, 0, 0)) | {'panel_fill': (0, 0, 0, 1), 'scheme': 'light'}
        desktop.notifications = SimpleNamespace(cue=None, history=None)
        layers = MagicMock(desktop=desktop)
        layers.controls.indicators.return_value = []
        panel = NativePanel(layers)
        self.addCleanup(panel.stop)

        # MagicMock quick_settings must be ignored safely (no truthy mock payload).
        panel.refresh()
        sent = layers.send.call_args.kwargs
        self.assertEqual(sent['quickSettings'], {'visible': False})
        self.assertFalse(sent['quickSettingsOpen'])
        self.assertNotIn('quickSettings', sent['openOutputs'])

        # Real-shaped quick_settings emits model, openOutputs, and routes clicks/scrolls.
        qs = MagicMock(_is_quick_settings=True, native_output='HEADLESS-1')
        qs.panel_model.return_value = {'visible': True, 'networkKind': 'wifi', 'volume': 55}
        desktop.settings.quick_settings = qs
        panel.refresh()
        sent = layers.send.call_args.kwargs
        self.assertEqual(sent['quickSettings'], {'visible': True, 'networkKind': 'wifi', 'volume': 55})
        self.assertTrue(sent['quickSettingsOpen'])
        self.assertEqual(sent['openOutputs'].get('quickSettings'), 'HEADLESS-1')

        panel.dispatch(dict(kind='panelIndicator', key='quickSettings', button=1, output='HEADLESS-1', x=1300))
        qs.toggle_native.assert_called_once_with(layers, 'HEADLESS-1', 1300, pull_height=0)
        layers.sizes = {'HEADLESS-1': (1440, 900)}
        layers.send.reset_mock()
        request = dict(kind='panelPull', key='quickSettings', output='HEADLESS-1', request=7, x=1300)
        qs.is_open.return_value = True
        panel.dispatch(request)
        qs.is_open.return_value = False
        panel.dispatch(dict(request, output='gone'))
        layers.send.assert_not_called()
        qs.popover_state.return_value = {'view': 'main'}
        panel.dispatch(request)
        layers.send.assert_called_once_with('panelPull', output='HEADLESS-1', request=7,
                                            screenWidth=1440, screenHeight=900, x=1300,
                                            view='main', reducedMotion=True)
        qs.toggle_native.assert_called_once()
        panel.dispatch(dict(kind='panelIndicator', key='quickSettings', button=3, output='HEADLESS-1', x=1300))
        qs.hide.assert_called_once_with()
        desktop.settings.show.assert_called_once_with()
        panel.dispatch(dict(kind='panelIndicator', key='quickSettings', button=4, output='HEADLESS-1', x=1300))
        panel.dispatch(dict(kind='panelIndicator', key='quickSettings', button=5, output='HEADLESS-1', x=1300))
        self.assertEqual([c.args for c in desktop.settings.step_output_volume.call_args_list], [(5,), (-5,)])


    def test_notification_cue_click(self):
        desktop = MagicMock()
        desktop.global_menu = SimpleNamespace(views=[], current=None)
        desktop.switcher._resolve_monitor.return_value = ('mon-1', None)
        desktop.settings.quick_settings = MagicMock()
        desktop.settings.network_controls = MagicMock()
        desktop.settings.bluetooth_controls = MagicMock()
        desktop.settings.casting_controls = MagicMock()
        layers = MagicMock(desktop=desktop)
        panel = NativePanel(layers)
        self.addCleanup(panel.stop)

        panel.dispatch(dict(kind='panelIndicator', key='notificationCue', button=1, output='HEADLESS-1', x=1000))
        desktop.settings.quick_settings.hide.assert_called_once_with()
        desktop.settings.network_controls.hide.assert_called_once_with()
        desktop.settings.bluetooth_controls.hide.assert_called_once_with()
        desktop.settings.casting_controls.hide.assert_called_once_with()
        desktop.notifications.open_cue.assert_called_once_with('mon-1')

        panel.dispatch(dict(kind='panelIndicator', key='notificationCue', button=3, output='HEADLESS-1', x=1000))
        desktop.notifications.open_cue.assert_called_once_with('mon-1')

    def test_mnemonics(self):
        self.assertEqual(label('_File__name'), 'File_name')


if __name__ == '__main__':
    unittest.main()
