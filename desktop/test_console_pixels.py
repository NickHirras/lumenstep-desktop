# SPDX-License-Identifier: GPL-2.0-or-later
"""Check the picture engine, the painter over curses and the charts, without a terminal."""
import curses
import os
from pathlib import Path
import re
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import console_ambient as ambient
from console_art import Palette
import console_charts as charts
import console_pixels as pixels
from console_pixels import HOLE, Canvas, Glass, Plate, Sprite, Tint, encode


class Pictures(unittest.TestCase):
    def test_cells_take_the_two_colors_that_matter(self):
        p = Plate(16, 8, 0x102030)
        p.rect(4, 0, 4, 4, 0xFFFFFF)
        p.rect(8, 0, 2, 8, 0xFF0000)
        c = encode(p)
        self.assertEqual(c.rows[0], [' ', '▀', '▌', ' '])
        self.assertEqual((c.ink[0][1], c.paper[0][1]), (0xFFFFFF, 0x102030))
        self.assertEqual((c.ink[0][2], c.paper[0][2]), (0xFF0000, 0x102030))

    def test_a_sprite_leaves_its_holes_alone(self):
        p = Plate(8, 8, HOLE)
        p.rect(0, 0, 4, 4, 0x00FF00)
        c = Canvas(3, 1, 0x000044)
        c.stamp(Sprite(encode(p)), 1, 0)
        self.assertEqual([row[0] for row in (c.rows[0], c.paper[0])], [' ', 0x44])
        self.assertEqual((c.rows[0][1], c.ink[0][1], c.paper[0][1]), ('▀', 0x00FF00, 0x44))
        self.assertEqual((c.rows[0][2], c.paper[0][2]), (' ', 0x44))
        c.stamp(Sprite(encode(p)), -5, 7)       # out of sight

    def test_light_never_wraps_around(self):
        c = Canvas(4, 2, 0xF0F0F0)
        c.shine(8, 8, 40, 40, 0xFFFFFF, 1)
        self.assertEqual({v for row in c.paper for v in row}, {0xFFFFFF})

    def test_256_colors_leave_the_terminals_own_sixteen_alone(self):
        for color in (0, 0xFFFFFF, 0x0A0A20, 0x804020, 0x777777, 0x00FF00):
            self.assertGreaterEqual(pixels.xterm(color), 16)
        self.assertEqual(pixels.xterm(0x5F87AF), 67)
        self.assertGreaterEqual(pixels.xterm(0x767676), 232)

    def test_without_color_lettering_still_shows(self):
        c = Canvas(12, 1, 0x000000)
        c.put(1, 0, ' ? Codex ', 0x1C1200, 0xFFCB45)
        screen = Mock()
        pixels.plain(c, screen)
        shown = {call.args[2]: call.args[3] for call in screen.addstr.call_args_list}
        self.assertEqual(shown[' ? Codex '], curses.A_REVERSE)

    def printed(self, canvas, **how):
        """What a picture without color puts on the screen: its glyphs and their looks, row by row."""
        rows = [[None]*canvas.w for _ in range(canvas.h)]
        def put(y, x, text, look):
            rows[y][x:x+len(text)] = [(g, look) for g in text]
        screen = Mock()
        screen.addstr.side_effect = put
        pixels.plain(canvas, screen, **how)
        return rows

    def test_without_color_a_picture_is_exposed_by_what_it_holds(self):
        # A dim room and a bright one both come out with black, full ink and a tone in between.
        for dark, mid, lit in ((0x0A0612, 0x30203A, 0x705040), (0x404858, 0x8090A8, 0xF0F4FF)):
            c = Canvas(30, 8, dark)
            for y in range(2, 6):
                c.put(4, y, ' '*8, mid, mid)
                c.put(20, y, ' '*3, lit, lit)
            rows = self.printed(c, faint=False, scene=(dark, 'room'))
            glyphs = {g for row in rows for g, look in row}
            self.assertEqual(rows[0][0], (' ', 0))
            self.assertEqual(rows[3][21], ('█', 0))
            self.assertIn(rows[3][6][0], '░▒▓')
            self.assertLessEqual(glyphs, set(' ░▒▓█'))

    def test_without_color_a_shape_keeps_its_edge(self):
        p = Plate(32, 16, 0x05050A)
        p.rect(8, 0, 10, 16, 0xFFE0A0)          # ends in the middle of a cell
        c = encode(p)
        for faint in (False, True):
            row = self.printed(c, faint=faint, scene='edge')[0]
            self.assertEqual([g for g, look in row[:5]], [' ', ' ', '█', '█', '▌'])
        # On paper the same picture is the other way around, and nothing of the ground is left as a hole.
        row = self.printed(c, light=True, faint=False, scene='edge')[0]
        self.assertEqual(row[:5], [('█', 0), ('█', 0), (' ', 0), (' ', 0), ('▌', curses.A_REVERSE)])

    def test_without_color_a_shade_is_not_taken_for_lettering(self):
        # Lettering stands on an even strip, which is cut out of the ground beside it. Flat ground is not lettering.
        for light in (False, True):
            c = Canvas(12, 2, 0x8088A0)
            c.put(3, 0, '  ', 0x101010, 0x101010)
            c.put(8, 0, '  ', 0xFFFFFF, 0xFFFFFF)
            row = self.printed(c, light=light, faint=False, scene=('shade', light))[0]
            ground = {row[x] for x in (0, 1, 2, 5, 6, 7, 10, 11)}
            self.assertEqual(len(ground), 1)
            self.assertIn(ground.pop()[0], '░▒▓')
            self.assertEqual({row[3][0], row[8][0]}, {' ', '█'})

    def test_without_color_a_flicker_does_not_change_the_exposure(self):
        def room(glow):
            c = Canvas(40, 10, 0x0A0612)
            for y in range(3, 7):
                c.put(5, y, ' '*10, 0x30203A, 0x30203A)
                c.put(22, y, ' '*4, glow, glow)
            return c
        first = self.printed(room(0xFFC060), faint=False, scene='fire')
        exposure = list(pixels._exposure)
        for glow in (0xF0B050, 0xFFD080, 0xE8A848)*20:
            self.printed(room(glow), faint=False, scene='fire')
        self.assertEqual(exposure, pixels._exposure)
        self.assertEqual(first, self.printed(room(0xFFC060), faint=False, scene='fire'))

    def test_256_colors_weave_a_color_that_lies_between_two_entries(self):
        self.assertEqual(pixels.blend(0x5F87AF), (67, 67, 0, 67))
        for color in (0x1B1040, 0x0A1428, 0x2A1808, 0x12301C):
            p, q, share, one = pixels.blend(color)
            self.assertNotEqual(p, q)
            self.assertTrue(.1 < share < .9)
            self.assertGreaterEqual(min(p, q, one), 16)
            # A dark color keeps some of its hue. The nearest entry by brightness alone would be a gray.
            self.assertLess(min(p, q), 232)
        painter = pixels.Painter(true=False)
        c = Canvas(4, 1, 0x1B1040)
        c.put(1, 0, '▀', 0xFFFFFF, 0x1B1040)
        text = painter.frame(c, 0, 0)
        # A flat cell is a shade of the two entries. A cell with a shape of its own takes one entry for each color.
        self.assertRegex(text, r'[░▒▓]')
        self.assertRegex(text, r'38;5;231m▀')
        self.assertNotIn('38;2;', text)

    def test_a_sprite_is_colored_again_only_when_its_own_colors_change(self):
        p = Plate(8, 8, HOLE)
        p.rect(0, 0, 4, 4, 1)
        sprite = Sprite(encode(p))
        table = {0: 0x000000, 1: 0x00FF00, 2: 0x101010}
        first = sprite.under(table, 1)
        table[2] = 0x202020                     # some other sprite's color
        self.assertIs(sprite.under(table, 2), first)
        table[1] = 0xFF0000
        again = sprite.under(table, 3)
        self.assertIsNot(again, first)
        c = Canvas(2, 1, 0)
        c.stamp(again, 0, 0)
        self.assertEqual(c.ink[0][0], 0xFF0000)


class GlassTests(unittest.TestCase):
    def setUp(self):
        self.screen = Mock()
        self.screen.getmaxyx.return_value = 24, 80
        self.written = []
        self.glass = Glass(self.screen, self.written.append, True)

    def frame(self, *cells):
        self.written.clear()
        self.screen.redrawln.reset_mock()
        self.screen.redrawwin.reset_mock()
        self.glass.erase()
        for cell in cells:
            self.glass.addstr(*cell)
        self.glass.refresh()
        return ''.join(self.written)

    def test_exact_color_follows_what_curses_draws(self):
        blue = Tint(7, 0x1020FF)
        out = self.frame((2, 3, 'ab', blue))
        self.assertIn('\x1b[3;4H\x1b[0;38;2;16;32;255mab', out)
        self.screen.addstr.assert_called_with(2, 3, 'ab', 7)
        self.assertEqual(self.frame((2, 3, 'ab', blue)), '')
        self.assertIn('b', self.frame((2, 3, 'ab', Tint(7, 0xFF0000))))

    def test_plain_text_takes_a_colored_cell_back(self):
        self.frame((2, 3, 'ab', Tint(0, 0x1020FF)))
        # The same letters without a tint look unchanged to curses, so it is told to draw the line again.
        self.assertEqual(self.frame((2, 3, 'ab', 0)), '')
        self.screen.redrawln.assert_called_once_with(2, 1)
        out = self.frame((2, 3, 'abc', Tint(0, 0x1020FF)), (2, 4, 'X', 0))
        self.assertIn('a', out)
        self.assertNotIn('b', out)

    def test_artwork_never_shows_without_its_color(self):
        # curses would draw these first, in the terminal's own ink, wherever the terminal shows both writes.
        out = self.frame((2, 3, '▄', Tint(0, 0x1020FF, 0x203040)), (3, 0, '日', Tint(0, 0x1020FF)))
        self.assertIn('▄', out)
        self.assertEqual([c.args[2] for c in self.screen.addstr.call_args_list], ['\xa0', '\xa0\xa0'])

    def test_wide_and_combining_characters_keep_their_columns(self):
        out = self.frame((0, 0, '日本e\u0301x', Tint(0, 0xFFFFFF)))
        places = re.findall(r'\x1b\[1;(\d+)H', out)
        self.assertEqual(places, ['1', '3', '5'])
        self.assertIn('e\u0301x', re.sub(r'\x1b\[[\d;]*[mH]', '', out))

    def test_a_palette_of_256_keeps_its_pairs_and_colors_artwork(self):
        self.glass.true = False
        self.assertEqual(self.frame((0, 0, 'a', Tint(9, 0x1020FF))), '')
        self.assertRegex(self.frame((0, 0, '▀', Tint(0, 0x1020FF, 0xFFFFFF))), r'48;5;231m\x1b\[38;5;\d+m▀')
        # Artwork laid as text is woven like a picture: a flat cell between two entries becomes a shade of both.
        self.assertRegex(self.frame((0, 0, ' ', Tint(0, 0x1B1040, 0x1B1040))), r'48;5;\d+m\x1b\[38;5;\d+m[░▒▓]')

    def test_a_picture_is_written_once_and_cleared_when_it_leaves(self):
        c = Canvas(80, 24, 0x203040)
        def show():
            self.written.clear()
            self.glass.erase()
            self.glass.picture(0, 0, c)
            self.glass.refresh()
            return ''.join(self.written)
        self.assertIn('48;2;32;48;64', show())
        self.assertNotIn('48;2;', show())
        c.put(5, 5, 'x', 0xFFFFFF)
        self.assertIn('\x1b[6;6H', show())
        self.screen.getmaxyx.return_value = 30, 90
        self.assertIn('48;2;32;48;64', show())
        self.screen.redrawwin.assert_not_called()
        self.assertEqual(self.frame((0, 0, 'a', 0)), '')
        self.screen.redrawwin.assert_called_once()

    def test_a_line_drawn_again_takes_the_picture_beside_it_along(self):
        c = Canvas(10, 3, 0x203040)
        def show(*cells):
            self.written.clear()
            self.glass.erase()
            self.glass.picture(0, 0, c)
            for cell in cells:
                self.glass.addstr(*cell)
            self.glass.refresh()
            return ''.join(self.written)
        show((1, 20, 'a', Tint(0, 0xFF0000)))
        out = show((1, 20, 'a', 0))
        self.assertIn('\x1b[2;1H', out)
        self.assertNotIn('\x1b[1;1H', out)

    def test_a_picture_that_only_moves_inside_costs_curses_nothing(self):
        c = Canvas(80, 24)
        for _ in range(2):
            self.screen.addstr.reset_mock()
            self.glass.erase()
            self.glass.picture(0, 0, c)
            self.glass.refresh()
        self.screen.addstr.assert_not_called()


class Charts(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ, {}, clear=True))
        self.enterContext(patch.multiple(curses, COLORS=256, COLOR_PAIRS=256, create=True))
        for name in ('has_colors', 'use_default_colors', 'init_pair'):
            self.enterContext(patch('curses.'+name))
        self.enterContext(patch('curses.color_pair', side_effect=lambda i: i << 8))

    def draw(self, theme, function, *args, **kwargs):
        cells = {}
        def put(y, x, text, style):
            for i, ch in enumerate(text):
                cells[y, x+i] = ch, style
        function(put, Palette(theme), *args, **kwargs)
        return cells

    def test_a_gap_is_never_a_zero(self):
        for theme in ('system', 'mono'):
            for rows in (1, 4):
                cells = self.draw(theme, charts.area, 0, 0, 12, rows, [0]*4+[None]*4+[50]*4, 100)
                floor = [cells[rows-1, x][0] for x in range(12)]
                self.assertEqual(floor[4:8], ['·']*4, (theme, rows))
                self.assertNotIn('·', floor[:4]+floor[8:])
                self.assertEqual({y for y, x in cells if x < 8}, {rows-1})
                self.assertTrue(all(0 <= y < rows and 0 <= x < 12 for y, x in cells))

    def test_a_reading_has_its_own_height(self):
        for theme in ('system', 'mono'):
            for value, top in ((100, 0), (75, 2), (50, 4), (12.5, 7)):
                cells = self.draw(theme, charts.area, 0, 0, 30, 8, [value]*10, 100, 10)
                self.assertEqual(min(y for y, x in cells), top, (theme, value))
            # A short history ends at the right edge. What came before it is a gap.
            cells = self.draw(theme, charts.area, 0, 0, 20, 4, [100], 100, 10)
            self.assertEqual({x for y, x in cells if y == 0}, {18, 19})

    def test_parts_fill_the_whole_and_a_small_one_shows(self):
        parts, start = [], 0
        for part in (.53, .465, .005):
            cells = self.draw('mono', charts.share, 0, 0, 40, start, part, 0)
            parts.append({x for (_, x), (ch, _) in cells.items() if ch == '━'})
            start += part
        self.assertEqual(sorted(x for p in parts for x in p if x < 39), list(range(39)))
        self.assertEqual(parts[2], {39})

    def test_miniatures_follow_the_placement(self):
        palette = Palette()
        seen = {name: charts.miniature(palette, (charts.place(name),)) for name in
                ('left', 'right', 'top left', 'wide right', 'middle', 'maximized', 'floating', 'minimized')}
        self.assertEqual({(c.w, c.h) for c in seen.values()}, {(8, 2)})
        looks = {repr((c.rows, c.ink, c.paper)) for c in seen.values()}
        self.assertEqual(len(looks), len(seen))

    def test_every_workspace_gets_a_display(self):
        desks = [dict(number=1, name='Desk', active=True), dict(number=2, name='Mail', active=False)]
        windows = [dict(workspace=1, placement='left', focused=True, app='Editor')]
        cells = self.draw('system', charts.overview, 0, 0, 80, 12, desks, windows)
        rows = [''.join(cells.get((y, x), ' ')[0] for x in range(80)) for y in range(12)]
        self.assertTrue(any('Editor' in row for row in rows))
        self.assertTrue(any('● Desk' in row and '○ Mail' in row for row in rows))
        self.assertFalse(self.draw('mono', charts.overview, 0, 0, 80, 12, desks, windows))


class Resizing(unittest.TestCase):
    def test_the_last_picture_is_cut_to_fit_while_a_window_is_dragged(self):
        panel = ambient.Ambient.__new__(ambient.Ambient)
        panel.size, panel.stages, panel.canvas, panel.index = None, {}, None, 6
        panel.t, panel.next_tick, panel.due = 0, 0, 0
        self.assertEqual(panel.picture(80, 24).w, 80)
        with patch.object(ambient, 'STAGES', (None,)*8):
            small = panel.picture(60, 20)
        self.assertEqual((small.w, small.h, len(small.rows), len(small.rows[0])), (60, 20, 20, 60))
        panel.resized -= 1
        self.assertIsNot(panel.stage, None)
        self.assertEqual(panel.picture(60, 20).w, 60)
        self.assertEqual(panel.stage.w, 60)


if __name__ == '__main__':
    unittest.main()
