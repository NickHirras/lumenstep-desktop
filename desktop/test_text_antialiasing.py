# SPDX-License-Identifier: GPL-2.0-or-later
"""Grey antialiasing in a LumenStep session: the folder its programs look in first, and whose choice wins.

A stand-in for the computer's files asks for subpixel text the way Ubuntu's
10-sub-pixel-rgb.conf does, so the result is the same on any computer.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

HERE = Path(__file__).resolve().parent
HEAD = '<?xml version="1.0"?>\n<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">\n<fontconfig>\n'
SUBPIXEL = ('<match target="{target}"><edit name="rgba" mode="{mode}"><const>{order}</const></edit></match>\n')
# What FC_RGBA says: 1 is red, green, blue from the left, 2 the reverse, 5 none.
RGB, BGR, NONE = '1', '2', '5'

# One letter, drawn the way the shell and every Pango program draws it, into a
# see-through picture. Prints how many of its pixels are not the ink.
DRAW = '''
import cairo, gi
gi.require_version('Pango', '1.0'); gi.require_version('PangoCairo', '1.0')
from gi.repository import Pango, PangoCairo
surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 64, 64)
ctx = cairo.Context(surface)
layout = PangoCairo.create_layout(ctx)
layout.set_font_description(Pango.FontDescription('Sans Bold 40px'))
layout.set_text('B', -1)
ctx.set_source_rgb(0x45 / 255.0, 0x52 / 255.0, 0x6A / 255.0)
ctx.move_to(8, 4)
PangoCairo.show_layout(ctx, layout)
surface.flush()
data = surface.get_data()
drawn = tinted = 0
for i in range(0, len(data), 4):
    b, g, r, a = data[i:i + 4]
    drawn += a > 0
    tinted += any(abs(have - want * a / 255.0) > 2.0 for have, want in ((r, 0x45), (g, 0x52), (b, 0x6A)))
print(drawn, tinted)
'''


@unittest.skipUnless(shutil.which('fc-match'), 'needs fontconfig')
class TextAntialiasingTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.home = self.root / 'home'
        (self.home / '.config/fontconfig').mkdir(parents=True)
        # The computer: its real fonts, and a wish for subpixel text that only appends.
        self.computer = self.root / 'computer.conf'
        self.computer.write_text(HEAD + SUBPIXEL.format(target='pattern', mode='append', order='rgb')
                                 + '<include ignore_missing="yes">/etc/fonts/fonts.conf</include>\n'
                                 # as 50-user.conf does on a real computer
                                 + '<include ignore_missing="yes" prefix="xdg">fontconfig/fonts.conf</include>\n'
                                 + '</fontconfig>\n')
        # The session: its folder, named first, with the stand-in as the computer's file.
        self.assertEqual([path.name for path in (HERE / 'fontconfig').iterdir()], ['fonts.conf'])
        session = (HERE / 'fontconfig/fonts.conf').read_text()
        self.assertEqual(session.count('/etc/fonts/fonts.conf'), 1)
        self.session = self.root / 'session'
        self.session.mkdir()
        (self.session / 'fonts.conf').write_text(session.replace('/etc/fonts/fonts.conf', str(self.computer)))

    def environment(self, config):
        """A program's environment: the computer's file alone, or a folder to look in first."""
        env = {name: value for name, value in os.environ.items() if not name.startswith('FONTCONFIG_')}
        env.update(HOME=str(self.home), XDG_CONFIG_HOME=str(self.home / '.config'),
                   XDG_CACHE_HOME=str(self.root / 'cache'))
        if config is not None:
            env['FONTCONFIG_PATH' if Path(config).suffix != '.conf' else 'FONTCONFIG_FILE'] = str(config)
        return env

    def asked(self, config):
        """The subpixel order a program is given: the first value of rgba."""
        out = subprocess.run(['fc-match', '-v', 'sans-serif'], env=self.environment(config), check=True,
                             capture_output=True, text=True).stdout
        line = next(line for line in out.splitlines() if line.strip().startswith('rgba:'))
        return line.split(':', 1)[1].split('(')[0].strip()

    def own(self, **how):
        (self.home / '.config/fontconfig/fonts.conf').write_text(HEAD + SUBPIXEL.format(**how) + '</fontconfig>\n')

    def test_session_draws_grey_where_the_computer_asks_for_subpixel(self):
        self.assertEqual(self.asked(self.computer), RGB)
        self.assertEqual(self.asked(self.session), NONE)

    def test_a_persons_own_choice_wins(self):
        self.own(target='font', mode='assign', order='rgb')
        self.assertEqual(self.asked(self.session), RGB)
        self.own(target='pattern', mode='assign', order='bgr')
        self.assertEqual(self.asked(self.session), BGR)

    def test_a_program_that_cannot_see_the_folder_reads_its_own_configuration(self):
        # As in a Snap or Flatpak, where the folder is not there. An older
        # fontconfig given a file it cannot read drops every rule instead.
        def found(config):
            return [subprocess.run(['fc-match', '-v', family], env=self.environment(config), check=True,
                                   capture_output=True, text=True) for family in ('sans-serif', 'serif', 'monospace')]
        alone, sandboxed = found(None), found(self.root / 'not-there')
        self.assertEqual([run.stdout for run in alone], [run.stdout for run in sandboxed])
        self.assertEqual([run.stderr for run in sandboxed], ['', '', ''])

    def test_fonts_are_the_computers(self):
        for family in ('sans-serif', 'monospace', 'Inter'):
            found = [subprocess.run(['fc-match', family], env=self.environment(config), check=True,
                                    capture_output=True, text=True).stdout for config in (self.computer, self.session)]
            self.assertEqual(found[0], found[1])

    def test_no_pixel_of_a_letter_is_tinted(self):
        def draw(config):
            done = subprocess.run([sys.executable, '-B', '-c', DRAW], env=self.environment(config),
                                  capture_output=True, text=True)
            if done.returncode:
                self.skipTest('needs Pango and cairo for Python')
            return tuple(map(int, done.stdout.split()))
        drawn, tinted = draw(self.session)
        self.assertGreater(drawn, 200)
        self.assertEqual(tinted, 0)
        # The same letter under the computer's wish alone is what this guards against.
        self.assertGreater(draw(self.computer)[1], 0)


if __name__ == '__main__':
    unittest.main()
