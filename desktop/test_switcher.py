# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and Cairo rendering tests for desktop/switcher.py."""
from __future__ import annotations

import os
from pathlib import Path
import sys
import unittest

import cairo

sys.path.insert(0, str(Path(__file__).resolve().parent))
import appearance
import switcher


class TestSwitcherHelpers(unittest.TestCase):
    def test_clean_window_subtitle_strips_redundant_app_names(self):
        self.assertEqual(switcher.clean_window_subtitle('Files', 'Files', 'GWorkspace'), '')
        self.assertEqual(switcher.clean_window_subtitle('Files', 'GWorkspace', 'GWorkspace'), '')
        self.assertEqual(
            switcher.clean_window_subtitle('Calendar', 'Calendar — SimpleAgenda', 'SimpleAgenda'),
            '',
        )
        self.assertEqual(
            switcher.clean_window_subtitle('Editor', 'Field Notes.md — Editor', 'LumenEditor'),
            'Field Notes.md',
        )
        self.assertEqual(
            switcher.clean_window_subtitle('Files', 'Studio', 'GWorkspace'),
            'Studio',
        )
        self.assertEqual(
            switcher.clean_window_subtitle('Terminal', 'Terminal - nick@debian: ~', 'LumenTerminal'),
            'nick@debian: ~',
        )

    def test_layout_responsive_and_scrollable(self):
        small = switcher.compute_layout(1, 1600)
        self.assertEqual(small.tile_w, 100)
        self.assertEqual(small.icon_size, 64)
        self.assertFalse(small.scrollable)
        self.assertGreaterEqual(small.platter_w, switcher.MIN_PLATTER_WIDTH)

        medium = switcher.compute_layout(6, 1600)
        self.assertFalse(medium.scrollable)
        self.assertEqual(medium.label_h, switcher.TILE_DOT_LANE_H)
        self.assertEqual(medium.strip_h, medium.tile_h + medium.label_h)
        self.assertEqual(medium.hit_test_tile(medium.tile_x(2, 0) + 20, medium.strip_y + 20, 0), 2)
        self.assertEqual(
            medium.hit_test_tile(medium.tile_x(2, 0) + 20, medium.strip_y + medium.tile_h + 6, 0),
            2,
        )
        self.assertIsNone(
            medium.hit_test_tile(medium.tile_x(2, 0) + 20, medium.strip_y + medium.strip_h + 4, 0),
        )
        self.assertIsNone(medium.hit_test_tile(5, 5, 0))
        self.assertTrue(medium.point_in_platter(medium.platter_x + 40, medium.platter_y + 40))
        self.assertFalse(medium.point_in_platter(2, 2))

        crowded = switcher.compute_layout(16, 1280, has_duplicates=True)
        self.assertTrue(crowded.scrollable)
        self.assertTrue(crowded.show_tile_subtitles)
        self.assertEqual(crowded.label_h, switcher.TILE_SUBTITLE_LANE_H)
        self.assertEqual(crowded.tile_h, switcher.compute_layout(16, 1280, has_duplicates=False).tile_h)
        self.assertGreater(crowded.max_scroll(), 0)
        sc = crowded.target_scroll_for(14, 0.0)
        self.assertGreater(sc, 0.0)
        self.assertLessEqual(sc, crowded.max_scroll())

    def test_resolver_names_and_icons(self):
        resolver = switcher.AppResolver()
        self.assertEqual(resolver.display_name('GWorkspace'), 'Files')
        self.assertEqual(resolver.display_name('SimpleAgenda'), 'Calendar')
        self.assertEqual(resolver.display_name('AddressManager'), 'Contacts')
        self.assertEqual(resolver.display_name('GNUMail'), 'Mail')
        self.assertEqual(resolver.display_name('LumenBrowser'), 'Browser')
        self.assertEqual(switcher.APP_ID_TO_DESKTOP['LumenBrowser'], 'org.lumenstep.browser.desktop')
        self.assertEqual(resolver.display_name('LumenTerminal'), 'Terminal')
        self.assertEqual(resolver.display_name('LumenSettings'), 'System Settings')
        self.assertEqual(resolver.display_name('org.example.MyEditor'), 'MyEditor')

        # Exercise art.py icon, VECTOR_SVGS icon, and monogram fallback at 1x and 2x scale.
        for app_id, scale in (
            ('GWorkspace', 1),
            ('LumenEditor', 2),
            ('LumenTerminal', 1),
            ('LumenSettings', 2),
            ('org.example.CustomApp', 1),
        ):
            name = resolver.display_name(app_id)
            surf = resolver.icon_surface(app_id, name, 64, scale)
            self.assertEqual(surf.get_width(), 64 * scale)
            self.assertEqual(surf.get_height(), 64 * scale)
            self.assertTrue(any(bytes(surf.get_data())))

    def test_resolver_chrome_pwas_builtins_and_xwayland_instance(self):
        class FakeDesktopApp:
            def __init__(self, name, exe, cmdline='', wm_class=''):
                self._name = name
                self._exe = exe
                self._cmdline = cmdline or exe
                self._wm_class = wm_class

            def get_display_name(self):
                return self._name

            def get_executable(self):
                return self._exe

            def get_commandline(self):
                return self._cmdline

            def get_string(self, key):
                return self._wm_class if key == 'StartupWMClass' else None

            def get_icon(self):
                return None

        gemini_id = 'gdfaincndogidkdcdkhapmbffkckbhhn'
        gemini_key = f'chrome-{gemini_id}-Default.desktop'
        docs_key = 'chrome-docs.example.com__-Default.desktop'
        # Intentionally place PWAs before google-chrome.desktop to verify no collision.
        apps = {
            gemini_key: FakeDesktopApp(
                'Gemini',
                '/opt/google/chrome/google-chrome',
                f'/opt/google/chrome/google-chrome --profile-directory=Default --app-id={gemini_id}',
                f'crx_{gemini_id}',
            ),
            docs_key: FakeDesktopApp(
                'Docs',
                '/opt/google/chrome/google-chrome',
                '/opt/google/chrome/google-chrome --profile-directory=Default --app=https://docs.example.com/',
                'chrome-docs.example.com__-Default',
            ),
            'google-chrome.desktop': FakeDesktopApp(
                'Google Chrome',
                '/opt/google/chrome/google-chrome',
                '/opt/google/chrome/google-chrome %U',
                'Google-chrome',
            ),
            'org.lumenstep.files.desktop': FakeDesktopApp('Files (LumenStep)', '/usr/lib/lumenstep/launch/files'),
            'org.lumenstep.calculator.desktop': FakeDesktopApp('Calculator (LumenStep)', '/usr/lib/lumenstep/launch/calculator'),
            'org.xfce.mousepad.desktop': FakeDesktopApp('Mousepad', '/usr/bin/mousepad'),
        }

        class FakeDesktop:
            class launcher:
                class catalog:
                    pass

        FakeDesktop.launcher.catalog.apps = apps
        resolver = switcher.AppResolver(FakeDesktop())

        # Built-in LumenStep apps map directly to their installed desktop entries.
        self.assertEqual(resolver.resolve_desktop_entry('GWorkspace')[0], 'org.lumenstep.files.desktop')
        self.assertEqual(resolver.resolve_desktop_entry('LumenCalculator')[0], 'org.lumenstep.calculator.desktop')
        self.assertEqual(resolver.resolve_desktop_entry('LumenSettings')[0], 'org.lumenstep.settings.desktop')
        self.assertEqual(resolver.resolve_desktop_entry('mousepad')[0], 'org.xfce.mousepad.desktop')

        # Wayland Chrome PWA matching (full stem, crx_ WMClass, or different profile suffix).
        self.assertEqual(resolver.resolve_desktop_entry(f'chrome-{gemini_id}-Default')[0], gemini_key)
        self.assertEqual(resolver.resolve_desktop_entry(f'crx_{gemini_id}')[0], gemini_key)
        self.assertEqual(resolver.resolve_desktop_entry(f'chrome-{gemini_id}-Profile_1')[0], gemini_key)
        self.assertEqual(resolver.display_name(f'chrome-{gemini_id}-Default'), 'Gemini')

        # XWayland Chrome PWA has class=Google-chrome and instance=crx_<id>.
        self.assertEqual(resolver.resolve_desktop_entry('Google-chrome', f'crx_{gemini_id}')[0], gemini_key)
        self.assertEqual(resolver.display_name('Google-chrome', 'Gemini', f'crx_{gemini_id}'), 'Gemini')

        # Regular Chrome must resolve to google-chrome.desktop, never to an installed PWA.
        self.assertEqual(resolver.resolve_desktop_entry('google-chrome')[0], 'google-chrome.desktop')
        self.assertEqual(resolver.resolve_desktop_entry('Google-chrome', 'google-chrome')[0], 'google-chrome.desktop')

        # URL-shortcut Chrome web app ("Open as window").
        self.assertEqual(resolver.resolve_desktop_entry('chrome-docs.example.com__-Default')[0], docs_key)

    def test_draw_switcher_light_dark_tinted_and_scrollable(self):
        resolver = switcher.AppResolver()
        sample = [
            {'index': 0, 'app_id': 'GWorkspace', 'title': 'Studio', 'minimized': False, 'focused': True},
            {'index': 1, 'app_id': 'LumenEditor', 'title': 'Field Notes.md', 'minimized': False, 'focused': False},
            {'index': 2, 'app_id': 'SimpleAgenda', 'title': 'Calendar — SimpleAgenda', 'minimized': True, 'focused': False},
            {'index': 3, 'app_id': 'LumenTerminal', 'title': 'nick@debian: ~/Work', 'minimized': False, 'focused': False},
            {'index': 4, 'app_id': 'LumenTerminal', 'title': 'htop', 'minimized': False, 'focused': False},
        ]
        layout = switcher.compute_layout(len(sample), 1600, has_duplicates=True)

        configs = [
            ('light', '1766D8', False, 1),
            ('dark', 'E11D48', True, 2),
            ('dark', '1766D8', False, 3),
        ]
        out_dir = Path(os.environ.get('LUMEN_OUT', '/tmp'))
        for scheme, accent, tinted, sel in configs:
            pal = appearance.compute_palette(scheme, accent, tinted)
            surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, layout.canvas_w, layout.canvas_h)
            ctx = cairo.Context(surf)
            switcher.draw_switcher(
                ctx,
                layout,
                sample,
                selected=sel,
                anim_sel=float(sel),
                scroll=0.0,
                hover=0 if sel != 0 else 1,
                opacity=1.0,
                palette=pal,
                font_family='Inter',
                resolver=resolver,
                scale=1,
            )
            data = bytes(surf.get_data())
            # Corner of shadow canvas stays transparent; platter center is painted.
            self.assertEqual(data[:4], b'\x00\x00\x00\x00')
            cx = int(layout.platter_x + layout.platter_w // 2)
            cy = int(layout.platter_y + layout.platter_h // 2)
            off = (cy * layout.canvas_w + cx) * 4
            self.assertGreater(data[off + 3], 180)
            if out_dir.is_dir() and os.access(out_dir, os.W_OK):
                surf.write_to_png(str(out_dir / f'switcher-unit-{scheme}-{accent}.png'))

    def test_icons_share_vertical_centerline_across_mixed_tiles(self):
        class SolidIconResolver(switcher.AppResolver):
            def icon_surface(self, app_id, app_name, size, scale=1, instance=''):
                surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
                ctx = cairo.Context(surf)
                ctx.set_source_rgba(1.0, 0.0, 1.0, 1.0)
                ctx.paint()
                return surf

        resolver = SolidIconResolver()
        windows = [
            {'index': 0, 'app_id': 'GWorkspace', 'title': 'Files', 'minimized': False, 'focused': False},
            {'index': 1, 'app_id': 'LumenEditor', 'title': 'Untitled', 'minimized': False, 'focused': True},
            {'index': 2, 'app_id': 'SimpleAgenda', 'title': 'Calendar', 'minimized': False, 'focused': False},
            {'index': 3, 'app_id': 'GWorkspace', 'title': 'AGENTS.md', 'minimized': False, 'focused': False},
        ]
        layout = switcher.compute_layout(len(windows), 1600, has_duplicates=True)
        pal = appearance.compute_palette('light', '1766D8', False)
        surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, layout.canvas_w, layout.canvas_h)
        ctx = cairo.Context(surf)
        switcher.draw_switcher(
            ctx,
            layout,
            windows,
            selected=1,
            anim_sel=1.0,
            scroll=0.0,
            hover=None,
            opacity=1.0,
            palette=pal,
            font_family='Inter',
            resolver=resolver,
            scale=1,
        )
        stride = surf.get_stride()
        data = bytes(surf.get_data())
        expected_cy = layout.strip_y + layout.tile_h / 2.0
        centers = []
        for idx in range(len(windows)):
            col_x = int(round(layout.tile_x(idx, 0.0) + layout.tile_w / 2.0))
            ys = []
            for y in range(int(layout.strip_y), int(layout.strip_y + layout.tile_h)):
                off = y * stride + col_x * 4
                b, g, r, _a = data[off:off + 4]
                if r > 220 and b > 220 and g < 40:
                    ys.append(y)
            self.assertTrue(ys, f'icon pixels not found for tile {idx}')
            centers.append((ys[0] + ys[-1]) / 2.0)

        for idx, cy in enumerate(centers):
            self.assertAlmostEqual(cy, expected_cy - 0.5, delta=1.0, msg=f'tile {idx} misaligned: {centers}')
        self.assertLessEqual(max(centers) - min(centers), 1.0)


if __name__ == '__main__':
    unittest.main()
