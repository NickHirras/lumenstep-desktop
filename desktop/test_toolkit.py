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
            provider = Gtk.CssProvider()
            errors: list[str] = []
            provider.connect('parsing-error', lambda _p, _s, err: errors.append(str(err)))
            provider.load_from_data(css.encode('utf-8'))
            self.assertEqual(errors, [], f'GTK3 CSS parse errors in {scheme}: {errors}')
            for token in ('#ff6159', '#ffbe35', '#32c858', '#781710', '#784500', '#075725', muted):
                self.assertIn(token, css)
            self.assertIn('headerbar button.titlebutton.close:hover', css)
            self.assertIn('headerbar button.titlebutton.close:backdrop', css)

    def test_gtk4_css_contains_windowcontrols_traffic_lights(self):
        for scheme, muted in (('light', '#cbd0d9'), ('dark', '#586278')):
            palette = appearance.compute_palette(scheme)
            css = toolkit.gtk_css(palette, 'Inter', 13, 4)
            for token in (
                'windowcontrols > button.close > image',
                'windowcontrols > button.minimize > image',
                'windowcontrols > button.maximize > image',
                'headerbar windowcontrols.start { margin-left: 4px; }',
                '#ff6159', '#ffbe35', '#32c858',
                '#781710', '#784500', '#075725',
                muted,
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
                css_file = Path(runtime) / 'lumen-config' / 'themes' / 'LumenStep-dark-B' / f'gtk-{version}.0' / 'gtk.css'
                self.assertTrue(css_file.is_file(), f'Missing generated {css_file}')
                self.assertIn('#ff6159', css_file.read_text())

    def test_publish_noop_without_session(self):
        palette = appearance.compute_palette('light')
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop('LUMEN_SESSION', None)
            with mock.patch.object(toolkit.Gio.SettingsSchemaSource, 'get_default') as source_mock:
                toolkit.publish(palette, 'Inter', 13)
                source_mock.assert_not_called()


if __name__ == '__main__':
    unittest.main()
