# SPDX-License-Identifier: GPL-2.0-or-later
"""Live menu trees without an installed shell, bus connection or real applications."""
from types import SimpleNamespace
import unittest

from native_panel import Dbusmenu, Gio, GLib, Menu, NativePanel, label, panel_items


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
        panel.dispatch(dict(kind='panelPopup', active=True))
        focus.current = None
        panel.check_focus()
        self.assertIs(panel.active, first)
        focus.current = ('wl-234-2', 'Files', 'local')
        panel.present(focus.current)
        self.assertNotEqual(panel.active.prefix, first.prefix)
        self.assertEqual(focus.views, [panel])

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

    def test_mnemonics(self):
        self.assertEqual(label('_File__name'), 'File_name')


if __name__ == '__main__':
    unittest.main()
