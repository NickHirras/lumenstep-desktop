# SPDX-License-Identifier: GPL-2.0-or-later
"""Folio palette suggestions use disposable artwork and collections."""
from copy import deepcopy
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from PIL import Image
from appearance import contrast_ratio, hex_to_rgb
from folio import PALETTE_STYLES, SCHEMES, Store, _oklch


class PaletteSuggestions(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        self.store = Store(root / 'collection')
        self.light = root / 'light.png'
        self.dark = root / 'dark.png'
        Image.new('RGB', (80, 40), '#A64730').save(self.light)
        Image.new('RGB', (40, 80), '#267CA3').save(self.dark)

    def test_one_picture_or_two(self):
        pair = self.store.picture(self.light, self.dark)
        self.assertEqual(pair['light'], self.store.picture(self.light)['light'])
        self.assertEqual(pair['dark'], self.store.picture(self.dark)['dark'])
        self.assertEqual(self.store.picture(self.light), self.store.picture(self.light, self.light))
        self.assertNotEqual(pair['dark']['accent'], self.store.picture(self.light)['dark']['accent'])
        self.assertEqual(set(pair), set(SCHEMES))
        self.assertFalse(self.store.root.exists())

    def test_treatments_on_pictures_and_builtins(self):
        for color in ('#F90032', '#155ABB', '#14FB44', '#FBEC17', '#808080', '#000000', '#FFFFFF'):
            Image.new('RGB', (80, 40), color).save(self.light)
            self.check_treatments(dict(self.store.picture(self.light), name='Sample'))
        for pack in self.store.list():
            self.check_treatments(pack)

    def test_expressive_draws_from_second_hue(self):
        image = Image.new('RGB', (80, 40), '#B53D32')
        image.paste('#3488BA', (64, 0, 80, 40))
        image.save(self.light)
        faithful = hex_to_rgb(self.store.picture(self.light)['light']['accent'])
        expressive = hex_to_rgb(self.store.picture(self.light, style='expressive')['light']['accent'])
        self.assertGreater(faithful[0], faithful[2])
        self.assertGreater(expressive[2], expressive[0])

    def test_current_draft_keeps_metadata_and_settings(self):
        pack = dict(self.store.picture(self.light, self.dark), name='Coast', author='Alix',
                    description='Two photographs', id='draft', fonts=[dict(family='Inter')])
        pack['light'].update(x=.125, y=.8, zoom=2, font='Inter', heading='Source Serif 4',
                             preview='day', treatment='frosted', tinted=False)
        pack['dark'].update(warmth=-.5, translucency=.2, mono='Geist Mono', preview='night')
        original = deepcopy(pack)
        choices = self.store.palettes(pack)
        self.assertEqual(len(choices), 4)
        for style, choice in zip(PALETTE_STYLES, choices):
            expected = deepcopy(original)
            pair = self.store.picture(self.light, self.dark, style=style)
            for mode in SCHEMES:
                expected[mode].update({key: pair[mode][key] for key in ('accent', 'surface', 'ink')})
            self.assertEqual(choice, expected)
        choices[0]['fonts'][0]['family'] = 'Other'
        self.assertEqual(choices[1]['fonts'], original['fonts'])
        self.assertEqual(pack, original)
        self.assertFalse(self.store.root.exists())

    def test_saved_treatment_round_trips_both_pictures(self):
        pair = self.store.picture(self.light, self.dark, style='contrast')
        saved = self.store.save(dict(pair, name='Coast'))
        archive = self.light.with_suffix('.lumenfolio')
        self.store.export(saved['id'], archive)
        imported = Store(self.light.parent / 'imported').install(archive)
        self.assertEqual(imported['id'], saved['id'])
        for mode, source in zip(SCHEMES, (self.light, self.dark)):
            with Image.open(source) as original, Image.open(imported[mode]['wallpaper']) as picture:
                self.assertEqual(picture.size, original.size)
                self.assertEqual(picture.tobytes(), original.tobytes())
            for key in ('accent', 'surface', 'ink'):
                self.assertEqual(imported[mode][key], pair[mode][key])

    def test_invalid_treatment_and_second_picture(self):
        with self.assertRaises(ValueError):
            self.store.picture(self.light, style='unknown')
        self.dark.write_bytes(b'not an image')
        with self.assertRaises(ValueError):
            self.store.picture(self.light, self.dark)
        self.assertFalse(self.store.root.exists())

    def check_treatments(self, pack):
        choices = self.store.palettes(pack)
        with self.subTest(wallpaper=pack['light']['wallpaper'], name=pack['name']):
            for mode in SCHEMES:
                self.assertEqual(len({choice[mode]['accent'] for choice in choices}), 4)
                self.assertEqual(len({choice[mode]['surface'] for choice in choices}), 4)
                ratios = []
                for choice in choices:
                    face = choice[mode]
                    surface, ink, accent = map(hex_to_rgb, (face['surface'], face['ink'], face['accent']))
                    ratio = contrast_ratio(surface, ink)
                    ratios.append(ratio)
                    self.assertGreaterEqual(ratio, 4.5)
                    self.assertGreaterEqual(contrast_ratio(surface, accent), 4.5)
                self.assertGreater(ratios[-1], max(ratios[:-1]))
                soft_chroma = _oklch(hex_to_rgb(choices[1][mode]['accent']))[1]
                faithful_chroma = _oklch(hex_to_rgb(choices[0][mode]['accent']))[1]
                self.assertLessEqual(soft_chroma, faithful_chroma + .001)
