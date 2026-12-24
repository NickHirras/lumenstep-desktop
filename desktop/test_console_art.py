# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise terminal art without a graphical desktop or live terminal."""
import curses
import os
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_art import Light, Palette, SWEEP, WIDE_COLUMNS


class ArtTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ, {}, clear=True))
        self.enterContext(patch.multiple(curses, COLORS=256, COLOR_PAIRS=256, create=True))
        self.enterContext(patch('curses.has_colors', return_value=True))
        self.enterContext(patch('curses.use_default_colors'))
        self.init = self.enterContext(patch('curses.init_pair'))
        self.enterContext(patch('curses.color_pair', side_effect=lambda i: i))

    def test_accent_and_terminal_contrast(self):
        p = Palette()
        p.adapt('light', '1766D8')
        self.assertTrue(p.light)
        blue = p.ramp
        p.adapt('light', '#16A34A')
        self.assertNotEqual(p.ramp, blue)
        self.assertEqual(p.styles['accent'], p.pair(p.ramp[5]))
        for env in ({'TERM_PROGRAM': 'LumenStepTerminal'},
                    {'TMUX': '/tmp/tmux-1/lumenstep-terminal,42,0'}, {'COLORFGBG': '15;0'}):
            with patch.dict(os.environ, env):
                p.adapt('light', None)
                self.assertFalse(p.light)
        with patch.dict(os.environ, COLORFGBG='0;15'):
            p.adapt('dark', 'invalid')
            self.assertTrue(p.light)

    def test_stream_highlight_is_bounded_and_respects_motion(self):
        def frame(tick, enabled=True, theme='ocean'):
            cells = {}
            Palette(theme).stream(lambda y, x, ch, style: cells.update({(y, x): (ch, style)}),
                                  24, tick, enabled)
            self.assertTrue(all(y == 1 and 1 < x < 23 for y, x in cells))
            return cells
        self.assertNotEqual(frame(.5), frame(1))
        self.assertEqual(frame(.5, False), frame(1, False))
        self.assertEqual(frame(.5, theme='mono'), frame(1, theme='mono'))
        with patch.dict(os.environ, LUMEN_REDUCED_MOTION='YES'):
            self.assertEqual(frame(.5), frame(1))

    def test_compact_and_full_sunrise_stay_within_the_banner(self):
        p = Palette()
        for w, top, bottom in ((58, 4, 8), (80, 4, 8), (WIDE_COLUMNS, 3, 10)):
            def frame(age):
                cells = {}
                def put(y, x, ch, style):
                    self.assertTrue(top <= y <= bottom and 4 <= x < w-2)
                    cells[y, x] = ch, style
                p.banner(put, 4, w, age, landscape=True)
                return cells
            settled = frame(None)
            self.assertEqual(settled, frame(SWEEP + .5))
            self.assertNotEqual(settled, frame(SWEEP / 3))
            if w >= 80:
                self.assertGreater(len(settled), len(frame(0)))
            self.assertLess(len(p.pairs), 256)

    def test_terminal_fallbacks_and_motion(self):
        os.environ['NO_COLOR'] = ''
        p = Palette()
        p.adapt('light', '16A34A')
        light = Light(p.rich)
        light.trigger()
        self.assertIsNone(light.start)
        self.assertEqual(p.selection(0), curses.A_REVERSE)
        self.init.assert_not_called()
        del os.environ['NO_COLOR']
        with patch.multiple(curses, COLORS=8, COLOR_PAIRS=8):
            p = Palette()
            self.assertFalse(p.rich)
            self.assertEqual(self.init.call_count, 5)
        p = Palette()
        os.environ['LUMEN_REDUCED_MOTION'] = '1'
        light = Light(p.rich)
        light.trigger()
        self.assertIsNone(light.start)
        cells = []
        p.rail(lambda y, x, ch, style: cells.append(ch), 10, 80, None)
        self.assertEqual(''.join(cells), '─' * 77)
        cells.clear()
        p.rail(lambda y, x, ch, style: cells.append(ch), 10, 80, SWEEP/2)
        self.assertIn('━', cells)
        self.assertEqual(len(cells), 77)

    def test_contrast_adjusted_skies_and_pair_budget_include_image_reserve(self):
        from console_preferences import THEMES
        for theme in ('aurora', 'ember', 'orchid', 'lagoon', 'solstice'):
            palette = Palette(theme)
            dark = palette.ramp
            palette.adapt('light', '1766D8')
            self.assertNotEqual(palette.ramp, dark)
            for scheme in ('light', 'dark'):
                palette.adapt(scheme, '1268FE')
                def frame(age):
                    cells = {}
                    def put(y, x, ch, style):
                        cells[y, x] = ch, style
                    palette.banner(put, 4, 120, age, True)
                    palette.banner(put, 15, 80, age, False)
                    for preview in THEMES:
                        sample = palette.preview(preview)
                        sample.rail(put, 22, 120, age)
                        sample.banner(put, 4, 58, age, False)
                    return cells
                settled = frame(None)
                for index in range(16):
                    frame(index * SWEEP / 16)
                self.assertEqual(settled, frame(SWEEP+1))
                self.assertLess(len(palette.pairs), 84)

    def test_theme_preview_does_not_replace_saved_palette(self):
        p = Palette('ocean')
        original = p.ramp
        def rail(theme, age=None):
            cells = []
            sample = p.preview(theme) if theme else p
            sample.rail(lambda y, x, ch, style: cells.append((ch, style)), 10, 50, age if sample.rich else None)
            return cells
        self.assertNotEqual(rail('ember'), rail('aurora'))
        self.assertNotEqual(rail('ember'), rail('ember', SWEEP/2))
        self.assertEqual(rail('mono'), rail('mono', SWEEP/2))
        self.assertEqual(rail('ocean'), rail(None))
        self.assertIs(p.ramp, original)

    def test_small_lockup_and_job_motion(self):
        for variant in ('lagoon', 'solstice'):
            palette = Palette(variant)
            cells = {}
            palette.banner(lambda y, x, ch, style: cells.update({(y, x): ch}), 4, 24, None, False)
            self.assertEqual(''.join(cells.values()), '✦  L U M E N')
            self.assertTrue(all(y == 4 and x < 23 for y, x in cells))
            self.assertNotEqual(palette.activity(.1, True), palette.activity(.3, True))
            self.assertEqual(palette.activity(.1, False), '…')
            with patch.dict(os.environ, LUMEN_REDUCED_MOTION='YES'):
                self.assertEqual(palette.activity(.1, True), '…')
