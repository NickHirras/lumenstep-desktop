# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for desktop/toolkit.py."""
from __future__ import annotations

import json
import os
from pathlib import Path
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
from gi.repository import Gdk, GdkPixbuf, Gtk

sys.path.insert(0, str(Path(__file__).resolve().parent))
import appearance
import decorations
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
                            for page in (' desktop', ' desktop', ' appearance', ' displays', ''))])
        # The wallpaper is on that page, and is what people look for on the desktop.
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
        tokens = json.loads((Path(__file__).resolve().parent.parent / 'docs/hig/tokens.json').read_text())['palette']
        for scheme in ('light', 'dark'):
            hig = {name: value.lower() for name, value in tokens[scheme].items()}
            for version in (3, 4):
                with self.subTest(scheme=scheme, version=version):
                    css = toolkit.gtk_css(appearance.compute_palette(scheme), 'Inter', 13, version)
                    rule = 'button:not(.flat):not(.destructive-action):not(.titlebutton) {'
                    button = css.split(rule, 1)[1].split('}', 1)[0]
                    self.assertIn(f"background-color: {hig['button']};", button)
                    self.assertIn(f"border: 1px solid {hig['buttonEdge']};", button)
                    field = css.split('\nentry {', 1)[1].split('}', 1)[0]
                    self.assertIn(f"background-color: {hig['field']};", field)
                    self.assertIn(f"border: 1px solid {hig['fieldEdge']};", field)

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

    def test_publish_noop_without_session(self):
        palette = appearance.compute_palette('light')
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop('LUMEN_SESSION', None)
            with mock.patch.object(toolkit.Gio.SettingsSchemaSource, 'get_default') as source_mock:
                toolkit.publish(palette, 'Inter', 13)
                source_mock.assert_not_called()


if __name__ == '__main__':
    unittest.main()
