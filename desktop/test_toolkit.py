# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for desktop/toolkit.py."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gdk', '3.0')
gi.require_version('GdkPixbuf', '2.0')
gi.require_version('Gtk', '3.0')
from gi.repository import Gdk, GdkPixbuf, GLib, GObject, Gtk

sys.path.insert(0, str(Path(__file__).resolve().parent))
import appearance
import decorations
import folio
import toolkit


class _FakeSettings:
    def __init__(self, values: dict[str, str]):
        self.values = values

    def get_string(self, key: str) -> str:
        return self.values.get(key, '')

    def set_string(self, key: str, value: str) -> None:
        self.values[key] = value


class ToolkitTests(unittest.TestCase):
    def test_desktop_and_window_menus(self):
        config = Path(__file__).parent / 'config'
        root = ET.parse(config / 'rc.xml').find('mouse/context[@name="Root"]')
        bindings = {b.get('button'): b.find('action').get('name') for b in root.findall('mousebind')}
        self.assertEqual(bindings, {'Left': 'None', 'Middle': 'None', 'Right': 'ShowMenu'})
        menus = ET.parse(config / 'menu.xml')
        desktop = menus.find('menu[@id="root-menu"]')
        self.assertEqual([a.get('command') for a in desktop.findall('item/action')],
                         ['/usr/lib/lumenstep/show-notifications widgets',
                          *('/usr/lib/lumenstep/show-apps --settings' + page
                            for page in (' wallpaper', ' desktop', ' appearance', ' displays', ''))])
        # The first two settings shortcuts have different destinations.
        self.assertEqual([item.get('label') for item in desktop.findall('item')][1:3], ['Change Wallpaper…', 'Desktop & Dock…'])
        window = menus.find('menu[@id="client-menu"]')
        actions = [a.get('name') for a in window.findall('item/action')]
        self.assertEqual(actions[-1], 'Close')
        self.assertNotIn('ForceQuit', actions)

    def test_compositor_layout_and_glyphs(self):
        config = Path(__file__).parent / 'config'
        tree = ET.parse(config / 'rc.xml')
        self.assertEqual(tree.findtext('theme/titlebar/layout'), 'menu:iconify,max,close')
        theme = dict(line.split(': ', 1) for line in (config / 'themerc').read_text().splitlines()
                     if line.startswith('window.'))
        for dimension in ('width', 'height'):
            self.assertEqual(int(theme[f'window.button.{dimension}']), decorations.TARGET)
            self.assertEqual(int(theme[f'window.titlebar.padding.{dimension}']), 8)
        self.assertEqual(theme['window.button.spacing'], '0')
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp) / 'labwc'
            with mock.patch.object(decorations, 'THEME', directory):
                decorations.build()
            for name in ('menu', 'iconify', 'max', 'max_toggled', 'close'):
                for state in ('active', 'inactive'):
                    asset = directory / f'{name}-{state}.png'
                    surface = decorations.cairo.ImageSurface.create_from_png(str(asset))
                    self.assertEqual((surface.get_width(), surface.get_height()), (32, 32))
                    self.assertTrue(any(surface.get_data()))

    def test_gtk3_css_parses_cleanly_with_split_controls(self):
        for scheme, muted in (('light', '#45526a'), ('dark', '#b8c5db')):
            palette = appearance.compute_palette(scheme)
            css = toolkit.gtk_css(palette, 'Inter', 13, 3)
            with tempfile.TemporaryDirectory() as tmp:
                directory = Path(tmp)
                toolkit.write_window_control_assets(directory, scheme == 'dark')
                css_file = directory / 'gtk.css'
                css_file.write_text(css)
                provider = Gtk.CssProvider()
                errors: list[str] = []
                provider.connect('parsing-error', lambda _p, _s, err: errors.append(str(err)))
                provider.load_from_path(str(css_file))
                self.assertEqual(errors, [], f'GTK3 CSS parse errors in {scheme}: {errors}')
                backdrop_svg = (directory / 'assets' / 'close-backdrop.svg').read_text()
                self.assertIn(muted, backdrop_svg)
                self.assertIn('width="20" height="20" viewBox="0 0 20 20"', backdrop_svg)
                self.assertIn('stroke-width="1.75"', backdrop_svg)
                close_hover_2x = (directory / 'assets' / 'close-hover@2.svg').read_text()
                self.assertIn('width="40" height="40" viewBox="0 0 20 20"', close_hover_2x)
                self.assertIn('#ac2039' if scheme == 'light' else '#ff9ba9', close_hover_2x)
                for kind, path in (('minimize', 'M5 7 L10 12 L15 7 M4 16 L16 16'),
                                   ('maximize', 'M4 9 L4 4 L9 4 M11 16 L16 16 L16 11'),
                                   ('restore', 'M9 4 L9 9 L4 9 M16 11 L11 11 L11 16'),
                                   ('close', 'M5 5 L15 15 M15 5 L5 15')):
                    for suffix in ('', '-hover', '-backdrop'):
                        asset = directory / 'assets' / f'{kind}{suffix}.svg'
                        self.assertIn(path, asset.read_text())
            self.assertIn('headerbar button.titlebutton.close:hover', css)
            self.assertIn('headerbar button.titlebutton.close:backdrop', css)
            self.assertIn('headerbar.default-decoration button.titlebutton.close', css)
            self.assertIn('background-size: 20px 20px;', css)
            self.assertIn('-gtk-scaled(url("assets/close.svg"), url("assets/close@2.svg"))', css)

    def test_gtk_buttons_and_fields_take_the_hig_palette(self):
        tokens = json.loads((Path(__file__).resolve().parent.parent / 'docs/hig/tokens.json').read_text())
        for scheme, stock in tokens['palette'].items():
            for version in (3, 4):
                with self.subTest(scheme=scheme, version=version):
                    css = toolkit.gtk_css(appearance.compute_palette(scheme), 'Inter', 13, version)
                    button = self.declarations(css, 'button:not(.flat):not(.destructive-action):not(.titlebutton)')
                    field = self.declarations(css, 'entry')
                    for control, key in ((button, 'button'), (field, 'field')):
                        self.assertEqual(control['background-color'], stock[key].lower())
                        self.assertEqual(control['border'], '1px solid ' + stock[key + 'Edge'].lower())

    def test_gtk_buttons_and_fields_take_the_folio_palette(self):
        for pack in folio._collection():
            for scheme in ('light', 'dark'):
                variant = pack[scheme]
                palette = appearance.compute_palette(scheme, variant['accent'], variant['tinted'], variant)
                for version in (3, 4):
                    with self.subTest(folio=pack['id'], scheme=scheme, version=version):
                        css = toolkit.gtk_css(palette, variant['font'], 13, version)
                        button_selector = 'button:not(.flat):not(.destructive-action):not(.titlebutton)'
                        button = self.declarations(css, button_selector)
                        self.assertEqual(button['background-color'], self.hex_color(palette['btn_bg']))
                        self.assertEqual(button['color'], self.hex_color(palette['btn_fg']))
                        self.assertIn(self.hex_color(palette['banner_border']), button['border'])
                        hover = self.declarations(css, button_selector + ':hover')
                        self.assertEqual(hover['background-color'], self.hex_color(palette['btn_hover']))
                        self.assertGreaterEqual(appearance.contrast_ratio(
                            appearance.hex_to_rgb(hover['color']), palette['btn_hover']), 4.5)
                        field = self.declarations(css, 'entry')
                        self.assertEqual(field['background-color'], self.hex_color(palette['input_bg']))
                        edge = appearance.hex_to_rgb(field['border'].split()[-1])
                        self.assertGreaterEqual(appearance.contrast_ratio(edge, palette['input_bg']), 3)
                        self.assertEqual(self.declarations(css, 'entry:focus')['border-color'],
                                         self.hex_color(palette['accent_control']))

    def test_gtk_browser_menu_and_selection_roles(self):
        pack = next(folio._collection())
        for scheme in ('light', 'dark'):
            variant = pack[scheme]
            palette = appearance.compute_palette(scheme, variant['accent'], variant['tinted'], variant)
            default = appearance.compute_palette(scheme)
            for version in (3, 4):
                with self.subTest(scheme=scheme, version=version):
                    css = toolkit.gtk_css(palette, variant['font'], 13, version)
                    stock_css = toolkit.gtk_css(default, variant['font'], 13, version)
                    menu = 'menu' if version == 3 else 'popover.background.menu > contents'
                    item = 'menu menuitem' if version == 3 else 'popover.menu modelbutton'
                    popover = 'popover.background' if version == 3 else 'popover.background > contents'
                    self.assertEqual(self.declarations(css, menu)['background-color'],
                                     self.hex_color(palette['menu_bg']))
                    self.assertEqual(self.declarations(css, menu)['border-color'],
                                     self.hex_color(palette['menu_border']))
                    self.assertEqual(self.declarations(css, popover)['background-color'],
                                     self.hex_color(palette['popover_bg']))
                    hover = self.declarations(css, item + ':hover')
                    self.assertNotEqual(hover['background-color'], self.hex_color(palette['menu_bg']))
                    self.assertNotEqual(hover['background-color'],
                                        self.declarations(stock_css, item + ':hover')['background-color'])
                    self.assertEqual(hover, self.declarations(css, item + ':focus'))
                    hover_ink = appearance.hex_to_rgb(hover['color'])
                    hover_bg = appearance.hex_to_rgb(hover['background-color'])
                    self.assertGreaterEqual(appearance.contrast_ratio(hover_ink, hover_bg), 4.5)
                    self.assertEqual(self.declarations(css, item + ' accelerator')['color'],
                                     self.hex_color(palette['menu_accel']))
                    self.assertIn('@define-color theme_selected_bg_color mix(', css)
                    self.assertIn('@define-color theme_selected_fg_color @theme_text_color;', css)
                    self.assertEqual(self.declarations(css, 'selection')['background-color'],
                                     '@theme_selected_bg_color')
                    self.assertEqual(self.declarations(css, 'treeview.view.cell:selected:focus')['background-color'],
                                     '@accent_bg_color')

    @staticmethod
    def hex_color(rgb):
        return '#%02x%02x%02x' % rgb

    @staticmethod
    def declarations(css, selector):
        for selectors, body in re.findall(r'([^{}]+)\{([^{}]+)\}', css.split('window.background', 1)[1]):
            selectors = re.sub(r'/\*.*?\*/', '', selectors, flags=re.S)
            if selector in [part.strip() for part in selectors.split(',')]:
                declarations = [declaration.split(':', 1) for declaration in body.split(';')
                                if declaration.strip()]
                return {name.strip(): value.strip() for name, value in declarations}
        raise AssertionError(f'No CSS rule for {selector}')

    def test_gtk3_renders_menu_hover_and_focused_selection(self):
        if Gdk.Screen.get_default() is None:
            self.skipTest('GTK style contexts need a display')
        variant = next(folio._collection())['light']
        palette = appearance.compute_palette('light', variant['accent'], variant['tinted'], variant)
        css = toolkit.gtk_css(palette, variant['font'], 13, 3)
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            toolkit.write_window_control_assets(directory, False)
            file = directory / 'gtk.css'
            file.write_text(css)
            provider = Gtk.CssProvider()
            provider.load_from_path(str(file))

            def render(nodes, state):
                context = None
                for name, classes in nodes:
                    path = context.get_path().copy() if context else Gtk.WidgetPath.new()
                    index = path.append_type(GObject.TYPE_NONE)
                    path.iter_set_object_name(index, name)
                    path.iter_set_state(index, state)
                    for css_class in classes:
                        path.iter_add_class(index, css_class)
                    child = Gtk.StyleContext.new()
                    child.set_path(path)
                    child.set_parent(context)
                    child.set_state(state)
                    child.add_provider(provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
                    context = child
                cairo = decorations.cairo
                surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 1, 1)
                Gtk.render_background(context, cairo.Context(surface), 0, 0, 1, 1)
                surface.flush()
                return tuple(surface.get_data()[2::-1])

            menu = [('menu', ['context-menu']), ('menuitem', [])]
            hover = self.declarations(css, 'menu.context-menu menuitem:hover')
            self.assertEqual(render(menu, Gtk.StateFlags.PRELIGHT), appearance.hex_to_rgb(hover['background-color']))
            selection = [('textview', ['view']), ('text', []), ('selection', [])]
            expected = appearance._mix_rgb(palette['card_bg'], palette['accent_outline'],
                                           toolkit._design_tokens()['accent']['selection']['light'])
            for observed, channel in zip(render(selection, Gtk.StateFlags.FOCUSED), expected):
                self.assertAlmostEqual(observed, channel, delta=1)

    def test_gtk4_generated_css_parses_cleanly(self):
        probe = """
import sys
import gi
try:
    gi.require_version('Gtk', '4.0')
except ValueError:
    sys.exit(77)
from gi.repository import Gtk
for path in sys.argv[1:]:
    provider = Gtk.CssProvider()
    errors = []
    provider.connect('parsing-error', lambda _p, _s, error: errors.append(str(error)))
    provider.load_from_path(path)
    if errors:
        sys.exit(f'{path}: {errors}')
"""
        with tempfile.TemporaryDirectory() as tmp:
            files = []
            pack = next(folio._collection())
            for scheme in ('light', 'dark'):
                directory = Path(tmp) / scheme
                variant = pack[scheme]
                palette = appearance.compute_palette(scheme, variant['accent'], variant['tinted'], variant)
                toolkit.write_window_control_assets(directory, scheme == 'dark')
                path = directory / 'gtk.css'
                path.write_text(toolkit.gtk_css(palette, variant['font'], 13, 4))
                files.append(path)
            result = subprocess.run([sys.executable, '-B', '-c', probe, *files],
                                    capture_output=True, text=True, timeout=15)
            if result.returncode == 77:
                self.skipTest('GTK 4 is unavailable')
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_gtk4_css_contains_windowcontrols_split_controls(self):
        for scheme in ('light', 'dark'):
            palette = appearance.compute_palette(scheme)
            css = toolkit.gtk_css(palette, 'Inter', 13, 4)
            for token in (
                'windowcontrols { border-spacing: 0; }',
                'windowcontrols > button.titlebutton.close',
                'windowcontrols > button.close > image',
                'windowcontrols > button.minimize > image',
                'windowcontrols > button.maximize > image',
                'min-width: 31px; min-height: 30px;',
                'min-width: 30px; min-height: 30px; margin: 1px 0 1px 12px; border-radius: 15px;',
                'border-radius: 15px 4px 4px 15px;',
                'border-radius: 4px 15px 15px 4px;',
                'background-size: 20px 20px;',
                '-gtk-scaled(url("assets/close.svg"), url("assets/close@2.svg"))',
                '-gtk-scaled(url("assets/close-backdrop.svg"), url("assets/close-backdrop@2.svg"))',
                '-gtk-scaled(url("assets/restore-hover.svg"), url("assets/restore-hover@2.svg"))',
                'windowcontrols > button.minimize:first-child:nth-last-child(2)',
                'windowcontrols > button.titlebutton.minimize:first-child:nth-last-child(2):backdrop',
                'windowcontrols > button.maximize:first-child:backdrop',
                'min-width: 30px; margin: 1px 0; border-radius: 15px;',
            ):
                self.assertIn(token, css)
            solo_idx = css.index('windowcontrols > button.minimize:first-child:nth-last-child(2)')
            active_idx = css.index('windowcontrols > button.minimize:active')
            self.assertLess(solo_idx, active_idx)

    def test_symbolic_window_icons_match_cairo_glyphs_and_recolor(self):
        size = 80
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / 'lumen-config'
            toolkit.write_symbolic_window_icons(root)
            theme_dir = root / 'icons' / 'LumenStep'
            self.assertIn('Inherits=Adwaita,hicolor', (theme_dir / 'index.theme').read_text())
            ui_dir = theme_dir / 'symbolic' / 'ui'
            for kind, segments in decorations.GLYPHS.items():
                svg_path = ui_dir / f'window-{kind}-symbolic.svg'
                self.assertTrue(svg_path.is_file(), f'Missing {svg_path}')
                surface = decorations.cairo.ImageSurface(decorations.cairo.FORMAT_ARGB32, size, size)
                ctx = decorations.cairo.Context(surface)
                ctx.scale(size / decorations.ICON, size / decorations.ICON)
                ctx.set_source_rgba(1, 1, 1, 1)
                ctx.set_line_width(decorations.STROKE)
                ctx.set_line_cap(decorations.cairo.LINE_CAP_ROUND)
                ctx.set_line_join(decorations.cairo.LINE_JOIN_ROUND)
                for first, *rest in segments:
                    ctx.move_to(*first)
                    for point in rest:
                        ctx.line_to(*point)
                ctx.stroke()
                surface.flush()
                cairo_bytes = surface.get_data()
                cairo_mask = [cairo_bytes[i * 4 + 3] > 127 for i in range(size * size)]

                loader = GdkPixbuf.PixbufLoader.new_with_type('svg')
                loader.set_size(size, size)
                loader.write(svg_path.read_bytes())
                loader.close()
                pixbuf = loader.get_pixbuf()
                pixels = pixbuf.get_pixels()
                channels = pixbuf.get_n_channels()
                stride = pixbuf.get_rowstride()
                svg_mask = [
                    pixels[y * stride + x * channels + 3] > 127
                    for y in range(size)
                    for x in range(size)
                ]
                inter = sum(a and b for a, b in zip(cairo_mask, svg_mask))
                union = sum(a or b for a, b in zip(cairo_mask, svg_mask))
                self.assertGreater(inter / union, 0.99, f'Geometry mismatch for {kind}')

            icon_theme = Gtk.IconTheme.new()
            icon_theme.set_search_path([str(root / 'icons'), '/usr/share/icons'])
            icon_theme.set_custom_theme('LumenStep')
            info = icon_theme.lookup_icon('window-close-symbolic', 16, Gtk.IconLookupFlags.FORCE_SYMBOLIC)
            self.assertIsNotNone(info)
            self.assertEqual(Path(info.get_filename()), ui_dir / 'window-close-symbolic.svg')
            fallback = icon_theme.lookup_icon('open-menu-symbolic', 16, Gtk.IconLookupFlags.FORCE_SYMBOLIC)
            self.assertIsNotNone(fallback)
            self.assertIn('/Adwaita/', fallback.get_filename())
            for hex_color, expected_rgb in (('#202b43', (0x20, 0x2B, 0x43)), ('#e8edf6', (0xE8, 0xED, 0xF6))):
                rgba = Gdk.RGBA()
                self.assertTrue(rgba.parse(hex_color))
                recolored, was_symbolic = info.load_symbolic(rgba, None, None, None)
                self.assertTrue(was_symbolic)
                raw = recolored.get_pixels()
                ch = recolored.get_n_channels()
                opaque = [
                    (raw[i], raw[i + 1], raw[i + 2])
                    for i in range(0, len(raw), ch)
                    if raw[i + 3] == 255
                ]
                self.assertTrue(opaque)
                self.assertIn(expected_rgb, opaque)

    def test_publish_updates_theme_and_button_layout(self):
        palette = appearance.compute_palette('dark')
        interface_store = {'gtk-theme': 'LumenStep-dark-A', 'color-scheme': 'prefer-light', 'icon-theme': 'Adwaita'}
        wm_store = {'button-layout': 'appmenu:close'}
        schemas = {
            toolkit.INTERFACE: object(),
            toolkit.WM_PREFERENCES: object(),
        }

        class FakeSource:
            def lookup(self, name, _recursive):
                return schemas.get(name)

        def fake_new_full(schema, _backend, _path):
            if schema is schemas[toolkit.INTERFACE]:
                return _FakeSettings(interface_store)
            if schema is schemas[toolkit.WM_PREFERENCES]:
                return _FakeSettings(wm_store)
            raise AssertionError(f'Unexpected schema {schema}')

        with tempfile.TemporaryDirectory() as runtime:
            env = {'LUMEN_SESSION': '1', 'XDG_RUNTIME_DIR': runtime}
            with mock.patch.dict(os.environ, env, clear=False), \
                 mock.patch.object(toolkit.Gio.SettingsSchemaSource, 'get_default', return_value=FakeSource()), \
                 mock.patch.object(toolkit.Gio.Settings, 'new_full', side_effect=fake_new_full), \
                 mock.patch.object(toolkit.Gio.Settings, 'sync') as sync_mock:
                toolkit.publish(palette, appearance.DEFAULT_FONT_FAMILY, 14)

            self.assertEqual(interface_store['color-scheme'], 'prefer-dark')
            self.assertEqual(interface_store['gtk-theme'], 'LumenStep-dark-B')
            self.assertEqual(interface_store['icon-theme'], 'LumenStep')
            self.assertEqual(wm_store['button-layout'], ':minimize,maximize,close')
            sync_mock.assert_called_once()
            for version in (3, 4):
                font_file = Path(runtime) / 'lumen-config' / f'gtk-{version}.0' / 'settings.ini'
                self.assertEqual(font_file.read_text(), '[Settings]\ngtk-font-name=Google Sans Flex 10\n')
                theme_dir = Path(runtime) / 'lumen-config' / 'themes' / 'LumenStep-dark-B' / f'gtk-{version}.0'
                css_file = theme_dir / 'gtk.css'
                dark_css_file = theme_dir / 'gtk-dark.css'
                self.assertIn('font-family: "Google Sans Flex", sans-serif; font-size: 14px;', css_file.read_text())
                self.assertTrue(css_file.is_file(), f'Missing generated {css_file}')
                self.assertTrue(dark_css_file.is_file(), f'Missing generated {dark_css_file}')
                self.assertEqual(css_file.read_text(), dark_css_file.read_text())
                self.assertIn('assets/close.svg', css_file.read_text())
                for asset in (
                    'close.svg', 'close@2.svg', 'close-hover.svg', 'restore.svg',
                    'minimize.svg', 'maximize.svg', 'restore-hover.svg',
                    'close-backdrop.svg', 'close-backdrop@2.svg',
                ):
                    asset_file = theme_dir / 'assets' / asset
                    self.assertTrue(asset_file.is_file(), f'Missing generated {asset_file}')
                self.assertIn('#e8edf6', (theme_dir / 'assets' / 'close.svg').read_text())
                self.assertIn('#b8c5db', (theme_dir / 'assets' / 'close-backdrop.svg').read_text())
            symbolic_dir = Path(runtime) / 'lumen-config' / 'icons' / 'LumenStep' / 'symbolic' / 'ui'
            self.assertTrue((Path(runtime) / 'lumen-config' / 'icons' / 'LumenStep' / 'index.theme').is_file())
            for kind in ('close', 'minimize', 'maximize', 'restore'):
                symbolic_file = symbolic_dir / f'window-{kind}-symbolic.svg'
                self.assertTrue(symbolic_file.is_file(), f'Missing generated {symbolic_file}')
                self.assertIn('fill="#2e3436"', symbolic_file.read_text())

            # Preserve explicit third-party user icon theme choices.
            interface_store['icon-theme'] = 'Papirus'
            with mock.patch.dict(os.environ, env, clear=False), \
                 mock.patch.object(toolkit.Gio.SettingsSchemaSource, 'get_default', return_value=FakeSource()), \
                 mock.patch.object(toolkit.Gio.Settings, 'new_full', side_effect=fake_new_full), \
                 mock.patch.object(toolkit.Gio.Settings, 'sync'):
                toolkit.publish(palette, 'Inter', 13)
            self.assertEqual(interface_store['icon-theme'], 'Papirus')

    def test_theme_name_presets_tinted_and_custom_hex(self):
        self.assertEqual(
            toolkit.theme_name(appearance.compute_palette('dark'), 'LumenStep-dark-A'),
            'LumenStep-dark-B',
        )
        self.assertEqual(
            toolkit.theme_name(appearance.compute_palette('light', 'E11D48', False), ''),
            'LumenStep-light-coral-A',
        )
        self.assertEqual(
            toolkit.theme_name(appearance.compute_palette('dark', '16A34A', True), 'LumenStep-dark-A'),
            'LumenStep-dark-emerald-tinted-B',
        )
        self.assertEqual(
            toolkit.theme_name(appearance.compute_palette('light', 'FF5500', False), ''),
            'LumenStep-light-amber-A',
        )

    def test_publish_sets_gnome_accent_color_and_prunes_stale_themes(self):
        palette = appearance.compute_palette('dark', 'E11D48', True)
        interface_store = {
            'gtk-theme': 'LumenStep-dark-A',
            'color-scheme': 'prefer-light',
            'icon-theme': 'LumenStep',
        }
        wm_store = {'button-layout': ':minimize,maximize,close'}

        class FakeSchema:
            def __init__(self, keys):
                self._keys = keys

            def has_key(self, key):
                return key in self._keys

            def get_key(self, key):
                assert key == 'accent-color'
                return self

            def get_range(self):
                return GLib.Variant('(sv)', ('enum', GLib.Variant('as', ['blue', 'red', 'orange'])))

        schemas = {
            toolkit.INTERFACE: FakeSchema({'gtk-theme', 'color-scheme', 'icon-theme', 'accent-color'}),
            toolkit.WM_PREFERENCES: FakeSchema({'button-layout'}),
        }

        class FakeSource:
            def lookup(self, name, _recursive):
                return schemas.get(name)

        def fake_new_full(schema, _backend, _path):
            if schema is schemas[toolkit.INTERFACE]:
                return _FakeSettings(interface_store)
            if schema is schemas[toolkit.WM_PREFERENCES]:
                return _FakeSettings(wm_store)
            raise AssertionError(f'Unexpected schema {schema}')

        with tempfile.TemporaryDirectory() as runtime:
            themes_root = Path(runtime) / 'lumen-config' / 'themes'
            stale = themes_root / 'LumenStep-light-teal-A'
            previous = themes_root / 'LumenStep-dark-A'
            stale.mkdir(parents=True)
            previous.mkdir(parents=True)
            env = {'LUMEN_SESSION': '1', 'XDG_RUNTIME_DIR': runtime}
            with mock.patch.dict(os.environ, env, clear=False), \
                 mock.patch.object(toolkit.Gio.SettingsSchemaSource, 'get_default', return_value=FakeSource()), \
                 mock.patch.object(toolkit.Gio.Settings, 'new_full', side_effect=fake_new_full), \
                 mock.patch.object(toolkit.Gio.Settings, 'sync'):
                toolkit.publish(palette, 'Inter', 13)

            self.assertEqual(interface_store['gtk-theme'], 'LumenStep-dark-coral-tinted-B')
            self.assertEqual(interface_store['accent-color'], 'red')
            self.assertFalse(stale.exists())
            self.assertTrue(previous.exists())
            self.assertTrue((themes_root / 'LumenStep-dark-coral-tinted-B').is_dir())

    def test_gnome_accent_respects_the_installed_enum(self):
        brown = (0x98, 0x6A, 0x44)
        self.assertEqual(toolkit.nearest_gnome_accent(brown, {'blue', 'orange', 'brown'}), 'brown')
        self.assertEqual(toolkit.nearest_gnome_accent(brown, {'blue', 'orange'}), 'orange')

    def test_publish_noop_without_session(self):
        palette = appearance.compute_palette('light')
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop('LUMEN_SESSION', None)
            with mock.patch.object(toolkit.Gio.SettingsSchemaSource, 'get_default') as source_mock:
                toolkit.publish(palette, 'Inter', 13)
                source_mock.assert_not_called()


if __name__ == '__main__':
    unittest.main()
