# SPDX-License-Identifier: GPL-2.0-or-later
"""Folio transfers use two independent, disposable collections."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from folio import Store, SCHEMES, WALLPAPERS


class Folios(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.one, self.two = Store(self.root / 'one'), Store(self.root / 'two')
        self.path = self.root / 'present.lumenfolio'

    def test_collection(self):
        self.assertEqual([p['name'] for p in self.one.list()],
                         ['Afterglow', 'Salt Air', 'Letterpress', 'Conservatory', 'Ultraviolet'])
        for original in self.one.list():
            self.one.export(original['id'], self.path)
            pack = self.two.install(self.path)
            self.assertEqual(self.two.get(pack['id']), pack)
            for mode in SCHEMES:
                self.assertEqual(pack[mode], original[mode])
                self.assertIn(pack[mode]['wallpaper'], WALLPAPERS)

    def test_copy(self):
        original = self.one.get('afterglow')
        original['light']['font'] = 'Inter'
        original['light']['preview'] = '/private/path'
        copy = self.one.save(dict(original, name='Morning'))
        self.assertEqual(self.one.get('afterglow')['light']['font'], 'Google Sans Flex')
        self.assertNotIn('preview', copy['light'])
        self.assertEqual(self.one.save(copy), copy)
        self.assertEqual(len(self.one.list()), 6)
        (self.one.root / copy['id'] / 'manifest.json').write_text('{')
        self.assertEqual(len(self.one.list()), 5)

    def test_review(self):
        self.one.export('salt-air', self.path)
        reviewed = self.two.preview(self.path)
        self.assertEqual(len(self.two.list()), 5)
        self.one.export('afterglow', self.path)
        with self.assertRaises(ValueError):
            self.two.install(self.path, reviewed['id'])
        self.assertEqual(len(self.two.list()), 5)

    def test_picture(self):
        from PIL import Image, PngImagePlugin
        path = self.root / 'photograph.png'
        info = PngImagePlugin.PngInfo()
        info.add_text('location', 'secret place')
        Image.new('RGB', (100, 50), '#158832').save(path, pnginfo=info)
        pair = self.one.picture(path)
        self.assertNotEqual(pair['light']['accent'], pair['dark']['accent'])
        for variant in pair.values():
            r, g, b = bytes.fromhex(variant['accent'][1:])
            self.assertGreater(g, max(r, b))
        original = self.one.save(dict(pair, name='Garden', author='Alix'))
        path.unlink()
        self.one.export(original['id'], self.path)
        self.assertNotIn(b'secret place', self.path.read_bytes())
        self.assertNotIn(bytes(self.root), self.path.read_bytes())
        preview = self.two.preview(self.path)
        pack = self.two.install(self.path, preview['id'])
        self.assertEqual(original['id'], pack['id'])
        for mode in SCHEMES:
            picture = Path(pack[mode]['wallpaper'])
            self.assertTrue(picture.is_relative_to(self.two.root / pack['id']))
            with Image.open(picture) as image:
                self.assertEqual(image.getpixel((0, 0)), (21, 136, 50))

    def test_sampled_palettes(self):
        from PIL import Image
        from itertools import product
        path = self.root / 'solid.jpg'
        for color in product((0, 128, 255), repeat=3):
            Image.new('RGB', (20, 20), color).save(path)
            pair = self.one.picture(path)
            copy = self.one.save(dict(pair, name='Sample'))
            self.assertEqual(self.one.get(copy['id']), copy)

    def test_rejections(self):
        manifest = dict(self.one.get('salt-air'), version=1)
        for change in (dict(wallpaper='/etc/passwd'), dict(wallpaper='../wall.png'),
                       dict(font='x";}'), dict(accent='red'), dict(x=float('nan')),
                       dict(y=-1), dict(ink='#F3FAF9'), dict(surface='#001122', ink='#FFFFFF'),
                       dict(tinted='false'), dict(wallpaper='artwork/light.png')):
            with self.subTest(change=change), self.assertRaises(ValueError):
                with zipfile.ZipFile(self.path, 'w') as z:
                    pack = dict(manifest, light=dict(manifest['light'], **change))
                    z.writestr('manifest.json', json.dumps(pack))
                self.two.install(self.path)
        for metadata in ('{', '[]', json.dumps(dict(manifest, version=2)), ' ' * 17000):
            with zipfile.ZipFile(self.path, 'w') as z:
                z.writestr('manifest.json', metadata)
            with self.assertRaises(ValueError):
                self.two.install(self.path)
        with zipfile.ZipFile(self.path, 'w') as z:
            z.writestr('manifest.json', json.dumps(manifest))
            z.writestr('../outside', 'X')
        with self.assertRaises(ValueError):
            self.two.install(self.path)
        self.assertFalse((self.root / 'outside').exists())
        self.assertFalse(self.two.root.exists())

    def test_bad_image(self):
        manifest = dict(self.one.get('salt-air'), version=1)
        manifest['light']['wallpaper'] = 'artwork/light.png'
        with zipfile.ZipFile(self.path, 'w') as z:
            z.writestr('manifest.json', json.dumps(manifest))
            z.writestr('artwork/light.png', 'not a picture')
        with self.assertRaises(ValueError):
            self.two.install(self.path)
        self.assertFalse(self.two.root.exists())


if __name__ == '__main__':
    unittest.main()
