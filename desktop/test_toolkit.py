# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for desktop/toolkit.py."""
from __future__ import annotations

import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk

sys.path.insert(0, str(Path(__file__).resolve().parent))
import appearance
import toolkit


class _FakeSettings:
    def __init__(self, values: dict[str, str]):
        self.values = values

    def get_string(self, key: str) -> str:
        return self.values[key]

    def set_string(self, key: str, value: str) -> None:
        self.values[key] = value


class ToolkitTests(unittest.TestCase):
    def test_gtk3_css_parses_cleanly_with_traffic_lights(self):
        for scheme, muted in (('light', '#cbd0d9'), ('dark', '#586278')):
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
                backdrop_svg = (directory / 'assets' / 'backdrop.svg').read_text()
                self.assertIn(muted, backdrop_svg)
                self.assertIn('width="16" height="16" viewBox="0 0 16 16"', backdrop_svg)
                self.assertIn('r="6.6"', backdrop_svg)
                self.assertIn('stroke-width="0.8"', backdrop_svg)
                close_hover_2x = (directory / 'assets' / 'close-hover@2.svg').read_text()
                self.assertIn('width="32" height="32" viewBox="0 0 16 16"', close_hover_2x)
                self.assertIn('#ff6159', close_hover_2x)
                self.assertIn('#781710', close_hover_2x)
                for kind, fill, _edge, active_fill, _active_edge, mark in toolkit.TRAFFIC_LIGHTS:
                    self.assertIn(fill, (directory / 'assets' / f'{kind}.svg').read_text())
                    self.assertIn(mark, (directory / 'assets' / f'{kind}-hover.svg').read_text())
                    self.assertIn(active_fill, (directory / 'assets' / f'{kind}-active.svg').read_text())
            self.assertIn('headerbar button.titlebutton.close:hover', css)
            self.assertIn('headerbar button.titlebutton.close:backdrop', css)
            self.assertIn('headerbar.default-decoration button.titlebutton.close', css)
            self.assertIn('background-size: 16px 16px;', css)
            self.assertIn('-gtk-scaled(url("assets/close.svg"), url("assets/close@2.svg"))', css)

    def test_gtk4_css_contains_windowcontrols_traffic_lights(self):
        for scheme in ('light', 'dark'):
            palette = appearance.compute_palette(scheme)
            css = toolkit.gtk_css(palette, 'Inter', 13, 4)
            for token in (
                'windowcontrols { border-spacing: 6px; padding: 0 4px; }',
                'headerbar windowcontrols.start { margin-left: 4px; }',
                'windowcontrols > button.titlebutton.close',
                'windowcontrols > button.close > image',
                'windowcontrols > button.minimize > image',
                'windowcontrols > button.maximize > image',
                'min-width: 18px; min-height: 18px;',
                'background-size: 16px 16px;',
                '-gtk-scaled(url("assets/close.svg"), url("assets/close@2.svg"))',
                '-gtk-scaled(url("assets/backdrop.svg"), url("assets/backdrop@2.svg"))',
                '-gtk-scaled(url("assets/maximize-toggled-hover.svg"), url("assets/maximize-toggled-hover@2.svg"))',
            ):
                self.assertIn(token, css)

    def test_publish_updates_theme_and_button_layout(self):
        palette = appearance.compute_palette('dark')
        interface_store = {'gtk-theme': 'LumenStep-dark-A', 'color-scheme': 'prefer-light'}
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
                toolkit.publish(palette, 'Inter', 13)

            self.assertEqual(interface_store['color-scheme'], 'prefer-dark')
            self.assertEqual(interface_store['gtk-theme'], 'LumenStep-dark-B')
            self.assertEqual(wm_store['button-layout'], 'close,minimize,maximize:')
            sync_mock.assert_called_once()
            for version in (3, 4):
                theme_dir = Path(runtime) / 'lumen-config' / 'themes' / 'LumenStep-dark-B' / f'gtk-{version}.0'
                css_file = theme_dir / 'gtk.css'
                dark_css_file = theme_dir / 'gtk-dark.css'
                self.assertTrue(css_file.is_file(), f'Missing generated {css_file}')
                self.assertTrue(dark_css_file.is_file(), f'Missing generated {dark_css_file}')
                self.assertEqual(css_file.read_text(), dark_css_file.read_text())
                self.assertIn('assets/close.svg', css_file.read_text())
                for asset in (
                    'close.svg', 'close@2.svg', 'close-hover.svg', 'close-active.svg',
                    'minimize.svg', 'maximize.svg', 'maximize-toggled-hover.svg',
                    'backdrop.svg', 'backdrop@2.svg',
                ):
                    asset_file = theme_dir / 'assets' / asset
                    self.assertTrue(asset_file.is_file(), f'Missing generated {asset_file}')
                self.assertIn('#ff6159', (theme_dir / 'assets' / 'close.svg').read_text())
                self.assertIn('#586278', (theme_dir / 'assets' / 'backdrop.svg').read_text())

    def test_publish_noop_without_session(self):
        palette = appearance.compute_palette('light')
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop('LUMEN_SESSION', None)
            with mock.patch.object(toolkit.Gio.SettingsSchemaSource, 'get_default') as source_mock:
                toolkit.publish(palette, 'Inter', 13)
                source_mock.assert_not_called()


if __name__ == '__main__':
    unittest.main()
