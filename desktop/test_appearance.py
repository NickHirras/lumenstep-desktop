# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and GTK3 integration tests for desktop/appearance.py."""
from __future__ import annotations

from datetime import datetime
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
from gi.repository import Gtk, Gdk

sys.path.insert(0, str(Path(__file__).resolve().parent))
import appearance


def _pump_gtk(duration: float = 0.0) -> None:
    deadline = time.monotonic() + duration
    while True:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        if time.monotonic() >= deadline:
            break
        time.sleep(0.01)


def _bg_rgba(widget: Gtk.Widget) -> Gdk.RGBA:
    ctx = widget.get_style_context()
    return ctx.get_property('background-color', ctx.get_state())


def _fg_rgba(widget: Gtk.Widget) -> Gdk.RGBA:
    ctx = widget.get_style_context()
    return ctx.get_color(ctx.get_state())


def _rgba_to_rgb255(rgba: Gdk.RGBA) -> tuple[int, int, int]:
    return (
        int(round(rgba.red * 255)),
        int(round(rgba.green * 255)),
        int(round(rgba.blue * 255)),
    )


class ColorAndContrastTests(unittest.TestCase):
    def test_hex_parsing_and_formatting(self):
        self.assertEqual(appearance.normalize_hex('#3465d8'), '3465D8')
        self.assertEqual(appearance.normalize_hex('  #abc '), 'AABBCC')
        self.assertEqual(appearance.normalize_hex('invalid', '1766D8'), '1766D8')
        with self.assertRaises(ValueError):
            appearance.normalize_hex('not-a-color', fallback=None)
        self.assertEqual(appearance.hex_to_rgb('1766D8'), (23, 102, 216))
        self.assertEqual(appearance.rgb_to_hex((23, 102, 216)), '1766D8')

    def test_pick_on_color_guarantees_wcag_aa_across_srgb_grid(self):
        # Sample 729 RGB points including extremes and all presets.
        samples = [
            (r, g, b)
            for r in range(0, 256, 32)
            for g in range(0, 256, 32)
            for b in range(0, 256, 32)
        ]
        samples.extend([
            (255, 255, 255),
            (0, 0, 0),
            (255, 255, 0),
            (0, 255, 255),
            (255, 0, 255),
            (128, 128, 128),
        ])
        samples.extend(appearance.hex_to_rgb(hx) for _, hx in appearance.ACCENT_PRESETS)

        for bg in samples:
            fg = appearance.pick_on_color(bg)
            ratio = appearance.contrast_ratio(bg, fg)
            self.assertGreaterEqual(
                ratio,
                4.5,
                f'Expected >= 4.5:1 contrast on {bg}, got {ratio:.2f} with {fg}',
            )

    def test_default_light_palette_preserves_existing_lumenstep_look(self):
        pal = appearance.compute_palette('light', appearance.DEFAULT_ACCENT, False)
        self.assertTrue(pal['is_default_light'])
        self.assertEqual(pal['window_bg'], (243, 245, 249))       # #f3f5f9
        self.assertEqual(pal['sidebar_bg'], (230, 235, 243))      # #e6ebf3
        self.assertEqual(pal['card_bg'], (255, 255, 255))         # #ffffff
        self.assertEqual(pal['card_border'], (225, 230, 237))     # #e1e6ed
        self.assertEqual(pal['fg_primary'], (25, 34, 55))         # #192237
        self.assertEqual(pal['fg_secondary'], (89, 103, 130))     # #596782
        self.assertEqual(pal['btn_bg'], (232, 239, 250))          # #e8effa
        self.assertEqual(pal['btn_hover'], (218, 230, 253))       # #dae6fd
        self.assertEqual(pal['btn_fg'], (23, 88, 183))            # #1758b7
        self.assertEqual(pal['accent'], (23, 102, 216))           # #1766d8
        self.assertEqual(pal['accent_fg'], (255, 255, 255))
        self.assertEqual(pal['panel_bg'], 'rgba(17, 28, 64, 0.82)')
        self.assertEqual(pal['dock_bg'], 'rgba(225, 237, 255, 0.96)')
        self.assertEqual(pal['menu_bg'], (250, 251, 255))         # #fafbff
        self.assertEqual(pal['canvas_bg'], (234, 240, 248))       # #eaf0f8

    def test_all_modes_tints_and_extreme_accents_maintain_readable_contrast(self):
        accents = [hx for _, hx in appearance.ACCENT_PRESETS] + [
            'FFFFFF', '000000', 'FFFF00', '00FFFF', 'FF00FF', '3465D8',
        ]
        for scheme in ('light', 'dark'):
            for tinted in (False, True):
                for accent in accents:
                    pal = appearance.compute_palette(scheme, accent, tinted)
                    self.assertGreaterEqual(pal['accent_contrast'], 4.5, (scheme, tinted, accent))
                    self.assertGreaterEqual(pal['text_contrast'], 7.0, (scheme, tinted, accent))
                    self.assertGreaterEqual(pal['note_contrast'], 4.5, (scheme, tinted, accent))
                    self.assertGreaterEqual(pal['button_contrast'], 4.5, (scheme, tinted, accent))
                    # Dark mode surfaces must stay genuinely dark even with white accent + tinted.
                    if scheme == 'dark':
                        self.assertLess(appearance.relative_luminance(pal['window_bg']), 0.08)
                        self.assertLess(appearance.relative_luminance(pal['card_bg']), 0.12)
                    else:
                        self.assertGreater(appearance.relative_luminance(pal['window_bg']), 0.70)

    def test_tinted_surfaces_modify_surfaces_in_light_and_dark(self):
        for scheme in ('light', 'dark'):
            plain = appearance.compute_palette(scheme, 'E11D48', False)
            tinted = appearance.compute_palette(scheme, 'E11D48', True)
            self.assertNotEqual(plain['window_bg'], tinted['window_bg'])
            self.assertNotEqual(plain['sidebar_bg'], tinted['sidebar_bg'])
            self.assertNotEqual(plain['card_border'], tinted['card_border'])
            self.assertNotEqual(plain['panel_bg'], tinted['panel_bg'])


class AutoScheduleTests(unittest.TestCase):
    def test_explicit_modes_ignore_clock(self):
        noon = datetime(2026, 6, 15, 12, 0)
        midnight = datetime(2026, 6, 15, 0, 0)
        self.assertEqual(appearance.resolve_scheme('light', '07:00', '19:00', midnight), 'light')
        self.assertEqual(appearance.resolve_scheme('dark', '07:00', '19:00', noon), 'dark')

    def test_normal_daytime_auto_schedule(self):
        self.assertEqual(appearance.resolve_scheme('auto', '07:00', '19:00', datetime(2026, 6, 15, 6, 59)), 'dark')
        self.assertEqual(appearance.resolve_scheme('auto', '07:00', '19:00', datetime(2026, 6, 15, 7, 0)), 'light')
        self.assertEqual(appearance.resolve_scheme('auto', '07:00', '19:00', datetime(2026, 6, 15, 18, 59)), 'light')
        self.assertEqual(appearance.resolve_scheme('auto', '07:00', '19:00', datetime(2026, 6, 15, 19, 0)), 'dark')
        self.assertEqual(appearance.resolve_scheme('auto', '07:00', '19:00', datetime(2026, 6, 15, 23, 30)), 'dark')

    def test_inverted_overnight_auto_schedule(self):
        # Light 20:00 -> 06:00, Dark 06:00 -> 20:00
        self.assertEqual(appearance.resolve_scheme('auto', '20:00', '06:00', datetime(2026, 6, 15, 5, 59)), 'light')
        self.assertEqual(appearance.resolve_scheme('auto', '20:00', '06:00', datetime(2026, 6, 15, 6, 0)), 'dark')
        self.assertEqual(appearance.resolve_scheme('auto', '20:00', '06:00', datetime(2026, 6, 15, 19, 59)), 'dark')
        self.assertEqual(appearance.resolve_scheme('auto', '20:00', '06:00', datetime(2026, 6, 15, 20, 0)), 'light')

    def test_equal_times_fallback(self):
        self.assertEqual(appearance.resolve_scheme('auto', '08:00', '08:00', datetime(2026, 6, 15, 22, 0)), 'light')


class RuntimeIPCAndPersistenceTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_runtime_appearance_atomic_ascii_format(self):
        rdir = self.root / 'runtime'
        rdir.mkdir()
        path = appearance.write_runtime_appearance('dark', '#3465d8', True, runtime_dir=rdir)
        self.assertEqual(path, rdir / 'lumen-appearance')
        raw = path.read_bytes()
        text = raw.decode('ascii')
        self.assertEqual(text, 'dark 3465D8 1\n')
        tokens = text.strip().split(' ')
        self.assertEqual(len(tokens), 3)
        self.assertIn(tokens[0], ('light', 'dark'))
        self.assertEqual(len(tokens[1]), 6)
        self.assertNotIn('#', tokens[1])
        self.assertIn(tokens[2], ('0', '1'))
        # Ensure atomic write left no stray temporary files behind.
        self.assertEqual(sorted(p.name for p in rdir.iterdir()), ['lumen-appearance'])


class AppearancePaneGtkTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.runtime_dir = self.root / 'runtime'
        self.runtime_dir.mkdir()
        self.config_path = self.root / 'config' / 'lumenstep-appearance.json'
        self._panes: list[appearance.AppearancePane] = []
        self._windows: list[Gtk.Window] = []

    def tearDown(self):
        for pane in self._panes:
            pane.cleanup(remove_css=True)
        for win in self._windows:
            win.destroy()
        _pump_gtk()
        self.tmp.cleanup()

    def _make_settings_shell(
        self,
        *,
        personal: bool = False,
        now_fn=None,
    ) -> tuple[Gtk.Window, Gtk.Box, Gtk.Box, appearance.AppearancePane]:
        win = Gtk.Window(title='System Settings')
        win.set_name('preferences')
        win.set_default_size(790, 520)
        self._windows.append(win)

        body = Gtk.Box()
        win.add(body)

        stack = Gtk.Stack()
        body.pack_start(stack, True, True, 0)

        scroller = Gtk.ScrolledWindow()
        scroller.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        app_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10, margin=26)
        app_box.pack_start(Gtk.Label(label='Appearance', xalign=0), False, False, 0)
        app_box.pack_start(Gtk.Label(label='Theme, accent color, and surfaces', xalign=0), False, False, 4)
        scroller.add(app_box)
        stack.add_named(scroller, 'Appearance')

        typo_scroller = Gtk.ScrolledWindow()
        typo_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10, margin=26)
        typo_box.pack_start(Gtk.Label(label='Fonts & Typography', xalign=0), False, False, 0)
        typo_box.pack_start(Gtk.Label(label='Desktop font family and size', xalign=0), False, False, 4)
        typo_scroller.add(typo_box)
        stack.add_named(typo_scroller, 'Fonts & Typography')

        pane = appearance.AppearancePane(
            app_box,
            win,
            personal,
            config_path=self.config_path,
            runtime_dir=self.runtime_dir,
            now_fn=now_fn,
            schedule_poll_seconds=0,
        )
        pane.build_typography(typo_box)
        self._panes.append(pane)
        win.show_all()
        _pump_gtk()
        return win, app_box, typo_box, pane

    def test_hovered_parent_does_not_highlight_submenu_labels(self):
        for scheme in ('light', 'dark'):
            provider = Gtk.CssProvider()
            provider.load_from_data(appearance.build_shell_css(scheme).encode())
            palette = appearance.compute_palette(scheme)
            for hovered in (False, True):
                path = Gtk.WidgetPath()
                for name in ('menu', 'menuitem', 'menu', 'menuitem', 'label'):
                    index = path.append_type(Gtk.Widget)
                    path.iter_set_object_name(index, name)
                path.iter_set_state(1, Gtk.StateFlags.PRELIGHT)
                if hovered:
                    path.iter_set_state(3, Gtk.StateFlags.PRELIGHT)
                context = Gtk.StyleContext()
                context.set_path(path)
                context.add_provider(provider, 800)
                color = context.get_color(Gtk.StateFlags.NORMAL)
                self.assertEqual(_rgba_to_rgb255(color), palette['accent_fg' if hovered else 'menu_fg'])

    def test_panel_card_and_anchor_follow_popup_lifetime(self):
        window = Gtk.Window()
        self._windows.append(window)
        anchor = Gtk.Button(label='Sound')
        window.add(anchor)
        window.show_all()
        _pump_gtk(0.1)
        popup = appearance.panel_popover(anchor)
        card = Gtk.Box()
        card.add(Gtk.Label(label='Output'))
        popup.add(card)
        provider = Gtk.CssProvider()
        screen = window.get_screen()
        Gtk.StyleContext.add_provider_for_screen(screen, provider, 850)
        try:
            for scheme in ('light', 'dark'):
                provider.load_from_data(appearance.build_shell_css(scheme).encode())
                popup.show_all()
                popup.popup()
                _pump_gtk(0.3)
                self.assertTrue(anchor.get_style_context().has_class('panel-open'))
                self.assertEqual(_bg_rgba(popup).alpha, 0)
                self.assertEqual(_rgba_to_rgb255(_bg_rgba(card)),
                                 appearance.compute_palette(scheme)['card_bg'])
                popup.popdown()
                _pump_gtk(0.3)
                self.assertFalse(anchor.get_style_context().has_class('panel-open'))
        finally:
            popup.destroy()
            Gtk.StyleContext.remove_provider_for_screen(screen, provider)

    def test_popover_spinbutton_and_entry_follow_light_and_dark_palette(self):
        provider = Gtk.CssProvider()
        screen = Gdk.Screen.get_default()
        Gtk.StyleContext.add_provider_for_screen(screen, provider, 950)
        try:
            for scheme in ('light', 'dark'):
                provider.load_from_data(appearance.build_shell_css(scheme).encode())
                pal = appearance.compute_palette(scheme)
                window = Gtk.Window()
                self._windows.append(window)
                anchor = Gtk.Button(label='Power')
                window.add(anchor)
                window.show_all()
                popup = appearance.panel_popover(anchor)
                card = Gtk.Box()
                spin = Gtk.SpinButton.new_with_range(1, 100, 1)
                entry = Gtk.Entry()
                card.add(spin)
                card.add(entry)
                popup.add(card)
                popup.show_all()
                popup.popup()
                _pump_gtk(0.1)
                for widget in (spin, entry):
                    self.assertEqual(_rgba_to_rgb255(_bg_rgba(widget)), pal['input_bg'])
                    self.assertEqual(_rgba_to_rgb255(_fg_rgba(widget)), pal['fg_primary'])
                popup.popdown()
                popup.destroy()
        finally:
            Gtk.StyleContext.remove_provider_for_screen(screen, provider)

    def test_css_parses_cleanly_across_all_combinations(self):
        screen = Gdk.Screen.get_default()
        self.assertIsNotNone(screen)
        errors = []
        provider = Gtk.CssProvider()
        provider.connect('parsing-error', lambda _p, _s, err: errors.append(str(err)))

        combos = [
            ('light', '1766D8', False, 'Inter', 14),
            ('light', '1766D8', True, 'DejaVu Sans', 12),
            ('dark', '3465D8', False, 'Liberation Sans', 16),
            ('dark', 'E11D48', True, 'DejaVu Serif', 18),
            ('light', 'FFFF00', True, 'Inter', 10),
            ('dark', 'FFFFFF', True, 'DejaVu Sans Mono', 22),
            ('dark', '000000', False, 'Inter', 14),
        ]
        for scheme, accent, tinted, family, size in combos:
            errors.clear()
            css = appearance.build_shell_css(scheme, accent, tinted, family, size)
            provider.load_from_data(css.encode('utf-8'))
            self.assertEqual(errors, [], f'CSS parse errors for {(scheme, accent, tinted, family, size)}: {errors}')

    def test_non_personal_session_never_persists_but_writes_runtime_ipc(self):
        # Pre-seed a saved config file; non-personal session MUST ignore it and not overwrite it.
        self.config_path.parent.mkdir(parents=True, exist_ok=True)
        seed = {'version': 1, 'mode': 'dark', 'accent': 'E11D48', 'tinted': True, 'font_size': 18}
        self.config_path.write_text(json.dumps(seed), encoding='utf-8')

        _win, _app_box, _typo_box, pane = self._make_settings_shell(personal=False)
        self.assertEqual(pane.state['mode'], 'light')
        self.assertEqual(pane.state['accent'], '1766D8')
        self.assertFalse(pane.state['tinted'])
        self.assertEqual((self.runtime_dir / 'lumen-appearance').read_text('ascii'), 'light 1766D8 0\n')

        pane.set_mode('dark')
        pane.set_accent('3465D8')
        pane.set_tinted(True)
        self.assertEqual((self.runtime_dir / 'lumen-appearance').read_text('ascii'), 'dark 3465D8 1\n')
        # Seed file must remain untouched!
        self.assertEqual(json.loads(self.config_path.read_text('utf-8')), seed)

    def test_personal_session_persists_and_reloads(self):
        _win, _app_box, _typo_box, pane = self._make_settings_shell(personal=True)
        pane.set_mode('auto')
        pane.set_schedule('06:30', '20:15')
        pane.set_accent('0D9488')
        pane.set_tinted(True)
        pane.set_typography('DejaVu Sans', 16)

        self.assertTrue(self.config_path.is_file())
        saved = json.loads(self.config_path.read_text('utf-8'))
        self.assertEqual(saved['mode'], 'auto')
        self.assertEqual(saved['light_time'], '06:30')
        self.assertEqual(saved['dark_time'], '20:15')
        self.assertEqual(saved['accent'], '0D9488')
        self.assertTrue(saved['tinted'])
        self.assertEqual(saved['font_family'], 'DejaVu Sans')
        self.assertEqual(saved['font_size'], 16)

        # Clean up first pane and recreate a fresh personal pane to verify reload.
        pane.cleanup(remove_css=True)
        self._panes.remove(pane)

        clock = [datetime(2026, 6, 15, 21, 0)]
        _win2, _app2, _typo2, pane2 = self._make_settings_shell(personal=True, now_fn=lambda: clock[0])
        self.assertEqual(pane2.state['mode'], 'auto')
        self.assertEqual(pane2.state['light_time'], '06:30')
        self.assertEqual(pane2.state['dark_time'], '20:15')
        self.assertEqual(pane2.state['accent'], '0D9488')
        self.assertTrue(pane2.state['tinted'])
        self.assertEqual(pane2.state['font_family'], 'DejaVu Sans')
        self.assertEqual(pane2.state['font_size'], 16)
        self.assertEqual(pane2.effective_scheme(), 'dark')
        self.assertEqual((self.runtime_dir / 'lumen-appearance').read_text('ascii'), 'dark 0D9488 1\n')

        # Advance local time past 06:30 -> auto schedule switches live to light!
        clock[0] = datetime(2026, 6, 16, 7, 0)
        changed = pane2.check_schedule()
        self.assertTrue(changed)
        self.assertEqual(pane2.effective_scheme(), 'light')
        self.assertEqual((self.runtime_dir / 'lumen-appearance').read_text('ascii'), 'light 0D9488 1\n')

        # Reset restores appearance defaults and updates runtime IPC and persisted config.
        pane2.reset()
        self.assertEqual(pane2.state['mode'], 'light')
        self.assertEqual(pane2.state['accent'], '1766D8')
        self.assertFalse(pane2.state['tinted'])
        self.assertEqual((self.runtime_dir / 'lumen-appearance').read_text('ascii'), 'light 1766D8 0\n')
        # Typography remains intact unless explicitly reset via reset_typography().
        self.assertEqual(pane2.state['font_family'], 'DejaVu Sans')
        self.assertEqual(pane2.state['font_size'], 16)

        pane2.reset_typography()
        self.assertEqual(pane2.state['font_family'], 'Inter')
        self.assertEqual(pane2.state['font_size'], 14)

    def test_live_css_overrides_shell_settings_displays_power_and_dialogs(self):
        # Register simulated baseline providers matching shell.py (800), settings.py (801), displays/power (802).
        screen = Gdk.Screen.get_default()
        base_providers = []
        for prio, css in (
            (800, b'window {background: transparent;} #bar {background: rgba(17,28,64,.82);}'),
            (801, b'#preferences {background: #f3f5f9; color: #192237;}'),
            (802, b'#preferences .power-warning {color: #9a3412;} .displays-primary {background: #1766d8; color: white;}'),
        ):
            p = Gtk.CssProvider()
            p.load_from_data(css)
            Gtk.StyleContext.add_provider_for_screen(screen, p, prio)
            base_providers.append(p)

        try:
            win, app_box, _typo_box, pane = self._make_settings_shell(personal=False)
            self.assertEqual(pane._css_errors, [])

            # Add representative widgets from power, displays, panel, and dialogs.
            power_warn = Gtk.Label(label='Warning')
            power_warn.get_style_context().add_class('power-warning')
            disp_primary = Gtk.Button(label='Apply')
            disp_primary.get_style_context().add_class('displays-primary')
            app_box.pack_start(power_warn, False, False, 0)
            app_box.pack_start(disp_primary, False, False, 0)

            panel_win = Gtk.Window()
            bar = Gtk.Box()
            bar.set_name('bar')
            panel_win.add(bar)
            panel_win.show_all()
            self._windows.append(panel_win)

            msg = Gtk.MessageDialog(transient_for=win, text='Confirm action', buttons=Gtk.ButtonsType.OK)
            msg.show_all()
            self._windows.append(msg)

            win.show_all()
            _pump_gtk()

            # Default light mode matches #f3f5f9 and keeps layer-shell window transparent.
            self.assertEqual(_rgba_to_rgb255(_bg_rgba(win)), (243, 245, 249))
            self.assertAlmostEqual(_bg_rgba(panel_win).alpha, 0.0, places=2)

            # Switch to Dark mode with bright yellow custom accent (#FACC15) + tinted surfaces!
            pane.set_mode('dark')
            pane.set_accent('FACC15')
            pane.set_tinted(True)
            _pump_gtk()
            self.assertEqual(pane._css_errors, [])

            # Settings window, dialog, power warning, and displays primary button all update live!
            dark_win_bg = _rgba_to_rgb255(_bg_rgba(win))
            self.assertLess(appearance.relative_luminance(dark_win_bg), 0.06)
            self.assertAlmostEqual(_bg_rgba(panel_win).alpha, 0.0, places=2)

            dlg_bg = _rgba_to_rgb255(_bg_rgba(msg))
            self.assertLess(appearance.relative_luminance(dlg_bg), 0.08)

            warn_fg = _rgba_to_rgb255(_fg_rgba(power_warn))
            self.assertGreater(appearance.relative_luminance(warn_fg), 0.45)

            prim_bg = _rgba_to_rgb255(_bg_rgba(disp_primary))
            prim_fg = _rgba_to_rgb255(_fg_rgba(disp_primary))
            self.assertEqual(prim_bg, (250, 204, 21))
            # Adaptive dark ink on bright yellow!
            self.assertGreaterEqual(appearance.contrast_ratio(prim_bg, prim_fg), 10.0)
        finally:
            for p in base_providers:
                Gtk.StyleContext.remove_provider_for_screen(screen, p)

    def test_ui_controls_and_typography_controls_work_interactively(self):
        clock = [datetime(2026, 6, 15, 14, 0)]
        _win, _app_box, _typo_box, pane = self._make_settings_shell(
            personal=False,
            now_fn=lambda: clock[0],
        )

        # Schedule card hidden in light mode
        self.assertFalse(pane.schedule_card.get_visible())

        # Click Auto mode radio button
        pane.mode_buttons['auto'].set_active(True)
        _pump_gtk()
        self.assertEqual(pane.state['mode'], 'auto')
        self.assertTrue(pane.schedule_card.get_visible())
        self.assertEqual(pane.effective_scheme(), 'light')

        # Adjust dark start spinbutton to 13:00 (earlier than 14:00) -> flips to dark!
        pane.dark_hour_spin.set_value(13)
        pane.dark_min_spin.set_value(0)
        _pump_gtk()
        self.assertEqual(pane.state['dark_time'], '13:00')
        self.assertEqual(pane.effective_scheme(), 'dark')
        self.assertEqual((self.runtime_dir / 'lumen-appearance').read_text('ascii'), 'dark 1766D8 0\n')

        # Click Coral swatch button
        pane.swatch_buttons['E11D48'].clicked()
        _pump_gtk()
        self.assertEqual(pane.effective_accent(), 'E11D48')

        # Toggle Tinted surfaces switch
        pane.tinted_switch.set_active(True)
        _pump_gtk()
        self.assertTrue(pane.state['tinted'])
        self.assertEqual((self.runtime_dir / 'lumen-appearance').read_text('ascii'), 'dark E11D48 1\n')

        # Typography slider & preset toggles
        pane._size_scale.set_value(18)
        _pump_gtk()
        self.assertEqual(pane.state['font_size'], 18)
        active_presets = [px for px, btn in pane._size_preset_buttons if btn.get_active()]
        self.assertEqual(active_presets, [18])

        # Non-preset size unchecks all preset toggle buttons cleanly
        pane._size_scale.set_value(15)
        _pump_gtk()
        self.assertEqual(pane.state['font_size'], 15)
        active_presets = [px for px, btn in pane._size_preset_buttons if btn.get_active()]
        self.assertEqual(active_presets, [])

        # Click Compact preset button
        compact_btn = dict(pane._size_preset_buttons)[12]
        compact_btn.set_active(True)
        _pump_gtk()
        self.assertEqual(pane.state['font_size'], 12)
        self.assertEqual(int(round(pane._size_scale.get_value())), 12)

        # Click Reset button on Appearance page
        pane.reset_button.clicked()
        _pump_gtk()
        self.assertEqual(pane.state['mode'], 'light')
        self.assertEqual(pane.effective_accent(), '1766D8')
        self.assertFalse(pane.state['tinted'])
        self.assertFalse(pane.schedule_card.get_visible())

    def test_menubar_check_items_have_symmetric_padding(self):
        # DbusmenuGtk3 creates Genericmenuitem instances derived from GtkCheckMenuItem.
        # Top-level #bar menubar titles must collapse their unused check/radio indicator
        # gadget and keep symmetric 10px horizontal padding, without affecting dropdown menus.
        _win, _app_box, _typo_box, pane = self._make_settings_shell(personal=False)
        self.assertEqual(pane._css_errors, [])

        panel_win = Gtk.Window()
        bar = Gtk.Box()
        bar.set_name('bar')
        menubar = Gtk.MenuBar()

        plain = Gtk.MenuItem(label='View')
        dbus_like = Gtk.CheckMenuItem(label='View')
        radio_like = Gtk.CheckMenuItem(label='View')
        radio_like.set_draw_as_radio(True)

        submenu = Gtk.Menu()
        sub_check = Gtk.CheckMenuItem(label='Show bookmarks bar')
        submenu.append(sub_check)
        submenu.show_all()
        dbus_like.set_submenu(submenu)

        for item in (plain, dbus_like, radio_like):
            item.set_reserve_indicator(False)
            menubar.append(item)

        bar.pack_start(menubar, False, False, 0)
        panel_win.add(bar)
        panel_win.show_all()
        self._windows.append(panel_win)
        _pump_gtk()

        # Check- and radio-derived top-level items match plain GtkMenuItem width (no ghost indicator gutter).
        self.assertEqual(dbus_like.get_allocated_width(), plain.get_allocated_width())
        self.assertEqual(radio_like.get_allocated_width(), plain.get_allocated_width())

        # Label sits symmetrically inside the 10px horizontal padding (not clobbered by menuitem { padding: 6px 16px }).
        item_alloc = dbus_like.get_allocation()
        label_alloc = dbus_like.get_child().get_allocation()
        left_gap = label_alloc.x - item_alloc.x
        right_gap = (item_alloc.x + item_alloc.width) - (label_alloc.x + label_alloc.width)
        self.assertEqual(left_gap, right_gap)
        self.assertEqual(left_gap, 10)

        ctx = dbus_like.get_style_context()
        pad = ctx.get_padding(ctx.get_state())
        self.assertEqual((pad.left, pad.right, pad.top, pad.bottom), (10, 10, 0, 0))

        # Dropdown menu items keep their normal 16px horizontal padding.
        sub_ctx = sub_check.get_style_context()
        sub_pad = sub_ctx.get_padding(sub_ctx.get_state())
        self.assertEqual((sub_pad.left, sub_pad.right), (16, 16))

    def test_attached_panel_indicator_menu_keeps_light_and_dark_contrast(self):
        # StatusNotifier menus (such as nm-applet) attach to panel indicator/tray buttons
        # under #bar. Panel indicator rules must not bleed white panel_fg or indicator_size
        # into attached menus or their submenus while keeping panel icons/labels styled.
        gi.require_version('GtkLayerShell', '0.1')
        import power
        import settings
        import shell

        screen = Gdk.Screen.get_default()
        base_providers = []
        for prio, css in (
            (800, shell._STYLE_DATA),
            (801, settings._INDICATOR_CSS),
            (802, power._STYLE_DATA),
        ):
            p = Gtk.CssProvider()
            p.load_from_data(css)
            Gtk.StyleContext.add_provider_for_screen(screen, p, prio)
            base_providers.append(p)

        menus = []
        try:
            _win, _app_box, _typo_box, pane = self._make_settings_shell(personal=False)
            self.assertEqual(pane._css_errors, [])

            panel_win = Gtk.Window()
            bar = Gtk.Box()
            bar.set_name('bar')

            net_btn = Gtk.Button()
            net_btn.get_style_context().add_class('indicator')
            net_img = Gtk.Image.new_from_icon_name('network-wireless-signal-excellent-symbolic', Gtk.IconSize.MENU)
            net_btn.set_image(net_img)
            bar.pack_end(net_btn, False, False, 0)

            bat_btn = Gtk.Button()
            bat_btn.get_style_context().add_class('indicator')
            bat_box = Gtk.Box(spacing=4)
            bat_img = Gtk.Image.new_from_icon_name('battery-good-symbolic', Gtk.IconSize.MENU)
            bat_lbl = Gtk.Label(label='85%')
            bat_box.pack_start(bat_img, False, False, 0)
            bat_box.pack_start(bat_lbl, False, False, 0)
            bat_btn.add(bat_box)
            bar.pack_end(bat_btn, False, False, 0)

            cap_btn = Gtk.Button()
            cap_btn.get_style_context().add_class('indicator')
            cap_img = Gtk.Image.new_from_icon_name('camera-photo-symbolic', Gtk.IconSize.MENU)
            cap_btn.add(cap_img)
            bar.pack_end(cap_btn, False, False, 0)

            tray_btn = Gtk.Button()
            tray_img = Gtk.Image.new_from_icon_name('application-x-executable-symbolic', Gtk.IconSize.MENU)
            tray_btn.set_image(tray_img)
            bar.pack_end(tray_btn, False, False, 0)

            panel_win.add(bar)

            # Menu attached to #bar button.indicator (NetworkManager applet path)
            net_menu = Gtk.Menu()
            net_menu.attach_to_widget(net_btn, None)
            menus.append(net_menu)

            mi_header = Gtk.MenuItem(label='Wi-Fi Networks')
            mi_header.set_sensitive(False)
            net_menu.append(mi_header)

            mi_net = Gtk.MenuItem()
            mi_net_box = Gtk.Box(spacing=6)
            mi_net_img = Gtk.Image.new_from_icon_name('network-wireless-signal-excellent-symbolic', Gtk.IconSize.MENU)
            mi_net_lbl = Gtk.Label(label='homeweb')
            mi_net_box.pack_start(mi_net_img, False, False, 0)
            mi_net_box.pack_start(mi_net_lbl, False, False, 0)
            mi_net.add(mi_net_box)
            net_menu.append(mi_net)

            mi_check = Gtk.CheckMenuItem(label='Enable Wi-Fi')
            mi_check.set_active(True)
            net_menu.append(mi_check)

            submenu = Gtk.Menu()
            mi_sub = Gtk.MenuItem(label='Guest Wi-Fi')
            submenu.append(mi_sub)
            mi_parent = Gtk.MenuItem(label='Available networks')
            mi_parent.set_submenu(submenu)
            net_menu.append(mi_parent)

            # Menu attached to plain #bar button (other tray items)
            tray_menu = Gtk.Menu()
            tray_menu.attach_to_widget(tray_btn, None)
            menus.append(tray_menu)
            tray_mi = Gtk.MenuItem()
            tray_mi_box = Gtk.Box(spacing=6)
            tray_mi_img = Gtk.Image.new_from_icon_name('dialog-information-symbolic', Gtk.IconSize.MENU)
            tray_mi_lbl = Gtk.Label(label='Tray Action')
            tray_mi_box.pack_start(tray_mi_img, False, False, 0)
            tray_mi_box.pack_start(tray_mi_lbl, False, False, 0)
            tray_mi.add(tray_mi_box)
            tray_menu.append(tray_mi)

            panel_win.show_all()
            net_menu.show_all()
            submenu.show_all()
            tray_menu.show_all()
            self._windows.append(panel_win)
            _pump_gtk()

            for scheme, tinted in (('light', False), ('light', True), ('dark', False)):
                pane.set_mode(scheme)
                pane.set_tinted(tinted)
                _pump_gtk()
                pal = appearance.compute_palette(scheme, pane.effective_accent(), tinted)

                # Panel indicator icons & labels remain styled with panel_fg.
                for w in (net_btn.get_image(), bat_img, bat_lbl, cap_img, tray_btn.get_image()):
                    self.assertEqual(_rgba_to_rgb255(_fg_rgba(w)), pal['panel_fg'])

                # Menu background and all attached menu labels/icons match menu palette.
                menu_bg = _rgba_to_rgb255(_bg_rgba(net_menu))
                self.assertEqual(menu_bg, pal['menu_bg'])
                for w in (mi_net_lbl, mi_net_img, mi_check.get_child(), mi_sub.get_child(),
                          tray_mi_lbl, tray_mi_img):
                    fg = _rgba_to_rgb255(_fg_rgba(w))
                    self.assertEqual(fg, pal['menu_fg'])
                    self.assertGreaterEqual(appearance.contrast_ratio(menu_bg, fg), 7.0)

                # Disabled section header keeps fg_disabled (never white panel_fg in light mode).
                self.assertEqual(_rgba_to_rgb255(_fg_rgba(mi_header.get_child())), pal['fg_disabled'])

                # Menu labels keep the menu font size, not indicator_size.
                menu_font_px = mi_net_lbl.get_style_context().get_property(
                    'font', mi_net_lbl.get_style_context().get_state()
                ).get_size() / 1024.0
                bat_font_px = bat_lbl.get_style_context().get_property(
                    'font', bat_lbl.get_style_context().get_state()
                ).get_size() / 1024.0
                self.assertGreater(menu_font_px, bat_font_px)
        finally:
            for menu in menus:
                if menu.get_attach_widget():
                    menu.detach()
            for p in base_providers:
                Gtk.StyleContext.remove_provider_for_screen(screen, p)


if __name__ == '__main__':
    unittest.main()
