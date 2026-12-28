# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise terminal art without a graphical desktop or live terminal."""
import curses
import os
import unittest
from types import SimpleNamespace
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_art import Light, Palette, SelectionTrail, SKIES, SWEEP, WIDE_COLUMNS, outcome
import console_banner as banner
from console_banner import LOGO_WIDTH
import console_harbor as harbor
from console_harbor import Harbor
from console_pixels import Canvas, rgb


class ArtTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ, {}, clear=True))
        self.enterContext(patch.multiple(curses, COLORS=256, COLOR_PAIRS=256, create=True))
        self.enterContext(patch('curses.has_colors', return_value=True))
        self.enterContext(patch('curses.use_default_colors'))
        self.init = self.enterContext(patch('curses.init_pair'))
        self.enterContext(patch('curses.color_pair', side_effect=lambda i: i))
        self.clock = self.enterContext(patch('console_banner.now', return_value=6))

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

    def test_progress_never_rounds_up_or_marks_unknown_as_success(self):
        for palette in (Palette(), Palette('mono')):
            def meter(fraction, cells=4):
                output = []
                def put(y, x, glyph, attr):
                    self.assertEqual((y, x), (2, 8 + len(output)))
                    output.append(glyph)
                palette.progress(put, 2, 8, cells, fraction)
                return ''.join(output)
            rest = '  ' if palette.rich else '─·'
            self.assertEqual(meter(.499), '█▉'+rest)
            self.assertEqual(meter(0), rest[0]*3+rest[1])
            self.assertEqual(meter(1), '████')
            self.assertEqual(meter(None), '┄┄┄┄')
            self.assertEqual(meter(1, 0), '')
            self.assertEqual(meter(.5, 1), '▌')
        self.assertEqual(outcome('completed'), ('✓', 'good'))
        self.assertEqual(outcome('Failed'), ('×', 'error'))
        for state in ('Canceled', 'Partial', 'Unknown', 'Requested', 'Other'):
            self.assertNotEqual(outcome(state)[1], 'good')

    def test_selection_reversal_preserves_motion_and_reduced_mode_settles(self):
        palette = Palette()
        trail = SelectionTrail()
        cells = []
        def focus(row, age):
            trail.draw(lambda y, *args: cells.append(y), palette, row, age)
        with patch('console_art.time.monotonic', side_effect=[0, 1, 1.03, 1.03, 1.04, 1.05]):
            focus(4, None)
            focus(7, 0)
            self.assertEqual(cells, [4])
            focus(7, .03)
            self.assertGreater(trail.speed, 0)
            last = trail.position, trail.speed
            focus(4, 0)
            self.assertEqual((trail.position, trail.speed), last)
            cells.clear()
            focus(4, None)
            self.assertEqual((trail.position, trail.speed), (4, 0))
            focus(12, 0)
            self.assertFalse(cells)

    def test_view_change_reveals_the_gradient_then_stops(self):
        palette = Palette('glacier')
        def rail(age, review=False):
            cells = []
            palette.rail(lambda y, x, text, style: cells.append((text, style)), 1, 68, age, review)
            return cells
        frame = rail(SWEEP/2)
        self.assertEqual(len(frame), len(rail(None)))
        self.assertEqual(frame[-1], ('─', palette.styles['rule']))
        self.assertEqual(sum(ch == '◆' for ch, _ in frame), 1)
        self.assertEqual(rail(SWEEP+1), rail(None))
        self.assertEqual(rail(.2, True), rail(None, True))
        light = Light(True)
        light.trigger()
        light.enabled = False
        self.assertIsNone(light.sample(light.start+.01))
        self.assertIsNone(light.start)

    def test_compact_and_full_picture_stay_within_the_banner(self):
        p = Palette()
        for w, room in ((58, 14), (80, 18), (WIDE_COLUMNS, 20), (200, 50)):
            rows = p.banner_rows(w, room)
            top, bottom = 3, 2+rows
            def frame(age):
                cells = {}
                def put(y, x, text, style):
                    self.assertTrue(top <= y <= bottom and 4 <= x and x+len(text) <= w-2)
                    for i, ch in enumerate(text):
                        cells[y, x+i] = ch, style.fg, style.bg
                p.banner(put, 4, w, age, rows)
                return cells
            settled = frame(None)
            self.assertEqual(settled, frame(SWEEP + .5))
            self.assertNotEqual(settled, frame(SWEEP / 3))
            self.assertGreaterEqual(len(settled), (w-6)*rows*.9)
            # Artwork has exact colors, so it never uses up the pairs that text needs.
            self.assertLess(len(p.pairs), 20)

    def test_the_wordmark_has_air_and_the_peaks_stand_beside_it(self):
        p = Palette()
        for cols, rows in ((LOGO_WIDTH, 6), (52, 6), (74, 6), (74, 8), (114, 10), (114, 12), (194, 14), (240, 14)):
            for light, hour in ((False, 6), (False, 13), (True, 13), (True, 22)):
                picture = banner.Lake(cols, rows, p.shades, light, hour)
                letters = (banner._LETTERS-picture.skip)*picture.size
                # A narrow picture leaves the star out, and the word ends inside it.
                self.assertEqual(bool(picture.skip), cols*4 < banner._LETTERS+40)
                self.assertLessEqual(picture.at+letters, cols*4)
                land = Canvas(cols, rows, 0x123456)
                land.stamp(picture.land, 0, 0)
                top = min(y for x in range(min(cols, int((picture.at+letters)/4)+3)) for y in range(rows+1)
                          if y == rows or land.paper[y][x] != 0x123456 or land.rows[y][x] != ' ')
                # Behind the letters and for a few cells after them the land stays low: no peak runs into the word.
                self.assertGreaterEqual(top*8, 20*picture.size, (cols, rows))

    def test_the_lake_follows_the_clock(self):
        p = Palette()
        for light in (False, True):
            day = [banner.Lake(89, 12, p.shades, light, hour) for hour in range(24)]
            views = [picture.draw() for picture in day]
            for hour in range(24):
                a, b = views[hour], views[hour-1]
                self.assertNotEqual((a.rows, a.ink, a.paper), (b.rows, b.ink, b.paper), hour)
                self.assertEqual(day[hour].sunny, 6 <= hour <= 18)
                # The sun and the moon stay in the picture, beside the word and not wholly behind a peak.
                picture = day[hour]
                self.assertTrue(picture.at+(banner._LETTERS-picture.skip)*picture.size+picture.radius
                                < picture.sun < picture.w-picture.radius/2, hour)
                bare = picture.back.copy()
                bare.stamp(picture.ball, (picture.sun-picture.reach) >> 2, round((picture.rise[0]-picture.reach)/8))
                bare.stamp(picture.land, 0, 0)
                y, x = max(0, int((picture.rise[0]-picture.radius*.6)//8)), picture.sun//4
                self.assertGreater(min(rgb(bare.mean(x, y))), 90, hour)
            for lights in (range(6, 19), [*range(19, 24), *range(6)]):
                across = [day[hour].sun for hour in lights]
                self.assertEqual(across, sorted(across))
                self.assertLess(day[lights[len(lights)//2]].rise[0], min(day[lights[0]].rise[0], day[lights[-1]].rise[0]))
        # Six in the morning keeps the colors that the harbor shares.
        self.assertEqual(banner.colors(p.shades, False), banner.colors(p.shades, False, 6))

    def test_the_wordmark_stands_out_at_every_hour(self):
        def bright(color):
            parts = [v/255 for v in rgb(color)]
            return sum(k*(v/12.92 if v <= .04045 else ((v+.055)/1.055)**2.4) for k, v in zip((.2126, .7152, .0722), parts))
        for theme in ('system', *SKIES):
            p = Palette(theme)
            for scheme in ('dark', 'light'):
                p.adapt(scheme, None)
                for hour in (0, 5, 6, 7, 9, 12, 15, 17, 18, 19, 21):
                    picture = banner.Lake(74, 8, p.shades, p.light, hour)
                    behind = picture.back.copy()
                    behind.stamp(picture.land, 0, 0)
                    found = []
                    for y, (runs, _) in enumerate(picture.letters.runs):
                        for a, b, _, _, papers in runs:
                            for x, color in zip(range(a, b), papers):
                                one, two = bright(color), bright(behind.mean(x+(picture.at >> 2), y))
                                found.append((max(one, two)+.05)/(min(one, two)+.05))
                    found.sort()
                    self.assertGreater(found[len(found)//20], 2.1, (theme, scheme, hour))
                    self.assertGreater(found[len(found)//2], 3, (theme, scheme, hour))

    def test_a_banner_changes_with_the_hour_and_says_when(self):
        p = Palette()
        def frame():
            cells = {}
            p.banner(lambda y, x, text, style: cells.update({(y, x): (text, style.fg, style.bg)}), 4, 80, None, 8)
            return cells
        first = frame()
        self.assertEqual(first, frame())
        self.clock.return_value = 7
        self.assertNotEqual(first, frame())
        self.clock.return_value = 6
        self.assertEqual(first, frame())
        for minute, second, left in ((0, 0, 3600), (59, 59, 1), (30, 0, 1800), (59, 60, 1)):
            at = SimpleNamespace(tm_hour=6, tm_min=minute, tm_sec=second)
            with patch('console_banner.time.localtime', return_value=at):
                self.assertEqual(banner.remaining(), left)

    def test_the_harbor_is_drawn_on_the_lines_of_the_cells(self):
        p = Palette()
        for light in (False, True):
            picture = Harbor(p.shades, light)
            lit = picture.draw(1)
            self.assertEqual((lit.w, lit.h), (harbor.COLS, harbor.ROWS))
            self.assertIs(lit, picture.draw(1))
            dark = picture.draw(0)
            lamp = 0xFFB84A if light else 0xFFD27A
            shapes = Canvas(harbor.COLS, harbor.ROWS, 0x123456)
            shapes.stamp(picture.sprite, 0, 0)
            row = (picture.sea-14)//8
            for x in picture.windows:
                # A window is a whole cell wide, so it is one clean bar of lamplight between two of wall.
                self.assertEqual(x % 4, 0)
                self.assertIn(lamp, (shapes.ink[row][x//4], shapes.paper[row][x//4]))
                self.assertNotIn(lamp, (shapes.ink[row][x//4-1], shapes.paper[row][x//4-1]))
            # The windows light as the picture arrives. The far ones are still dark when it starts.
            far = picture.windows[-1]//4
            self.assertNotEqual(dark.paper[row+1][far], lit.paper[row+1][far])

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
        for theme in SKIES:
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
                    palette.banner(put, 4, 120, age, 8)
                    palette.banner(put, 15, 80, age)
                    for preview in THEMES:
                        sample = palette.preview(preview)
                        sample.selection(0)
                        sample.rail(put, 22, 120, age)
                        sample.banner(put, 4, 58, age)
                    return cells
                settled = frame(None)
                for index in range(0, 16, 3):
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

    def test_mono_can_preview_color_but_no_color_cannot(self):
        p = Palette('mono')
        p.adapt('light', '#16A34A')
        sample = p.preview('meadow')
        self.assertTrue(sample.rich and sample.light)
        self.assertEqual(sample.styles['accent'], sample.pair(sample.ramp[5]))
        self.assertFalse(p.rich or p.pairs)
        self.assertEqual(p.selection(0), curses.A_REVERSE)
        with patch.dict(os.environ, NO_COLOR=''):
            self.init.reset_mock()
            self.assertFalse(Palette('mono').preview('glacier').rich)
            self.init.assert_not_called()

    def test_small_lockup_and_job_motion(self):
        for variant in ('lagoon', 'solstice'):
            palette = Palette(variant)
            cells = {}
            palette.banner(lambda y, x, ch, style: cells.update({(y, x): ch}), 4, 24, None)
            self.assertEqual(''.join(cells.values()), '✦  L U M E N')
            self.assertTrue(all(y == 4 and x < 23 for y, x in cells))
            self.assertNotEqual(palette.activity(.1, True), palette.activity(.3, True))
            self.assertEqual(palette.activity(.1, False), '…')
            with patch.dict(os.environ, LUMEN_REDUCED_MOTION='YES'):
                self.assertEqual(palette.activity(.1, True), '…')
