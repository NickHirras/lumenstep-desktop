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

    def test_studio_editions(self):
        original = self.one.get('afterglow')
        copy = self.one.save(dict(original, name='Morning'), source='afterglow')
        copy['light'].update(x=.9, y=.15, zoom=2.75, treatment='frosted', warmth=-.25, translucency=.75)
        copy['dark'].update(treatment='plain', warmth=1, translucency=0, zoom=3)
        edited = self.one.save(dict(copy, name='Evening'), source=copy['id'])
        self.assertNotEqual(copy['id'], edited['id'])
        self.assertEqual(self.one.get(copy['id'])['name'], 'Morning')
        self.assertFalse(edited['light']['tinted'])
        self.one.export(edited['id'], self.path)
        self.assertEqual(self.two.install(self.path), edited)
        with self.assertRaises(ValueError):
            self.one.save(dict(copy, name=''), source=copy['id'])
        self.assertEqual(self.one.get(copy['id'])['light'], original['light'])

    def test_legacy_defaults_keep_identity(self):
        import hashlib
        pack = self.one.get('afterglow')
        del pack['id']
        pack['version'] = 1
        for mode in SCHEMES:
            for field in ('zoom', 'warmth', 'translucency', 'treatment'):
                del pack[mode][field]
        pack['dark']['tinted'] = False
        manifest = json.dumps(pack, sort_keys=True, separators=(',', ':')).encode()
        with zipfile.ZipFile(self.path, 'w') as z:
            z.writestr('manifest.json', manifest)
        installed = self.one.install(self.path)
        self.assertEqual(installed['id'], hashlib.sha256(manifest).hexdigest())
        self.assertEqual(installed['light']['treatment'], 'tinted')
        self.assertEqual(installed['dark']['treatment'], 'plain')
        self.assertEqual(installed['dark']['zoom'], 1)

    def test_delete_to_private_trash(self):
        import os
        import subprocess
        for key in ('afterglow', '..', '.preview', [], None):
            with self.assertRaises(ValueError):
                self.one.delete(key)
        copy = self.one.save(self.one.get('afterglow'))
        # GLib caches XDG directories, so start with a fresh, disposable home.
        subprocess.run([sys.executable, '-B', '-c',
                        'import sys, folio; folio.Store(sys.argv[1]).delete(sys.argv[2])',
                        str(self.one.root), copy['id']], check=True, cwd=Path(__file__).parent,
                       env=dict(os.environ, HOME=str(self.root), XDG_DATA_HOME=str(self.root/'data')))
        self.assertEqual(len(self.one.list()), 5)
        self.assertTrue((self.root/'data/Trash/files'/copy['id']/'manifest.json').is_file())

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
                       dict(tinted='false'), dict(wallpaper='artwork/light.png'),
                       dict(zoom=True), dict(zoom=.99), dict(zoom=3.01), dict(warmth=float('nan')),
                       dict(warmth=-2), dict(translucency=1.1), dict(treatment='unknown')):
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

    def test_font_transfer_and_scope(self):
        import os
        import subprocess
        from unittest.mock import patch
        from folio import activate_fonts, FontError

        font = Path('/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf')
        terms = Path('/usr/share/doc/fonts-dejavu-core/copyright')
        pack = self.one.get('afterglow')
        pack['light']['heading'] = 'DejaVu Serif'
        local = self.one.save(pack)
        options = dict(fonts=[font], license_path=terms)
        with self.assertRaises(FontError):
            self.one.export(local['id'], self.path, **options)
        with self.assertRaises(FontError):
            self.one.export('afterglow', self.path, confirmed=True, **options)
        self.assertFalse(self.path.exists())
        self.one.export(local['id'], self.path, confirmed=True, **options)
        with zipfile.ZipFile(self.path) as z:
            self.assertEqual(z.read('licenses/fonts.txt'), terms.read_bytes())
            self.assertEqual(z.read('fonts/0.ttf'), font.read_bytes())
        broken = self.root / 'incomplete.lumenfolio'
        with zipfile.ZipFile(self.path) as z:
            manifest = z.read('manifest.json')
        for notices, binary in ((None, font.read_bytes()), (b'   ', font.read_bytes()),
                                (terms.read_bytes(), b'bad font')):
            with zipfile.ZipFile(broken, 'w') as z:
                z.writestr('manifest.json', manifest)
                z.writestr('fonts/0.ttf', binary)
                if notices is not None:
                    z.writestr('licenses/fonts.txt', notices)
            with self.assertRaises(ValueError):
                self.two.install(broken)
        self.assertFalse(self.two.root.exists())
        config = self.root / 'active.conf'
        (self.root / 'fonts.conf').write_text('<fontconfig><cachedir>' + str(self.root/'cache') + '</cachedir></fontconfig>')
        def available():
            return subprocess.check_output(['fc-list', '--format', '%{family}'], text=True)
        # Hide the system copy in this private fontconfig configuration.
        with patch.dict(os.environ, FONTCONFIG_PATH=str(self.root), FONTCONFIG_FILE=str(config),
                        LUMEN_FOLIO_CONFIG=str(config)):
            activate_fonts(None)
            review = self.two.preview(self.path)
            incoming = self.two.install(self.path, review['id'])
            self.assertEqual(available(), '')
            folder = self.two.font_folder(incoming)
            activate_fonts(folder)
            self.assertEqual(available(), 'DejaVu Serif')
            activate_fonts(None)
            self.assertEqual(available(), '')
        # No implicit redistribution of received fonts.
        renamed = self.two.save(dict(incoming, name='Renamed'), source=incoming['id'])
        self.assertEqual((self.two.font_folder(renamed) / '0.ttf').read_bytes(), font.read_bytes())
        self.assertEqual((self.two.root / renamed['id'] / 'licenses/fonts.txt').read_bytes(), terms.read_bytes())
        renamed['light']['heading'] = 'Inter'
        self.assertNotIn('fonts', self.two.save(renamed, source=renamed['id']))
        self.two.export(incoming['id'], self.path)
        with zipfile.ZipFile(self.path) as z:
            self.assertEqual(z.namelist(), ['manifest.json'])
        (folder / '0.ttf').write_bytes(b'bad')
        with self.assertRaises(FontError):
            self.two.font_folder(incoming)

    def test_font_restrictions(self):
        import struct
        from folio import FontError
        font = self.root / 'restricted.ttf'
        data = bytearray(Path('/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf').read_bytes())
        for i in range(int.from_bytes(data[4:6], 'big')):
            tag, _, start, _ = struct.unpack_from('>4sIII', data, 12 + i * 16)
            if tag == b'OS/2':
                data[start+8:start+10] = b'\0\2'
                break
        font.write_bytes(data)
        terms = self.root / 'license.txt'
        terms.write_text('Test font notices')
        self.path.write_bytes(b'keep this file')
        with self.assertRaisesRegex(FontError, 'restricts'):
            self.one.export('afterglow', self.path, confirmed=True, fonts=[font], license_path=terms)
        font.write_bytes(b'broken')
        with self.assertRaises(FontError):
            self.one.export('afterglow', self.path, confirmed=True, fonts=[font], license_path=terms)
        self.assertEqual(self.path.read_bytes(), b'keep this file')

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
