# SPDX-License-Identifier: GPL-2.0-or-later
import base64
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import cairo
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('GdkPixbuf', '2.0')
from gi.repository import GdkPixbuf

import art
from backgrounds import BUILTINS, Gallery, render, thumbnail


class BackgroundTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = self.root = Path(tmp.name)
        env = patch.dict(os.environ, HOME=str(root))
        env.start()
        self.addCleanup(env.stop)
        for key, value in [('system_data_dirs', [str(root/'system')]), ('user_data_dir', str(root/'user')),
                           ('user_config_dir', str(root/'.config')), ('user_special_dir', str(root/'Pics'))]:
            mock = patch('backgrounds.GLib.get_' + key, return_value=value)
            mock.start()
            self.addCleanup(mock.stop)
        self.sample = render('Dawn', 250, 100)

    def picture(self, name):
        path = self.root/name
        path.parent.mkdir(exist_ok=True, parents=True)
        self.sample.write_to_png(str(path))
        return str(path)

    def test_curated_builtins_and_thumbnails(self):
        expected = ('Dusk', 'Dawn', 'Aurora', 'Dunes', 'Fjord', 'Canopy', 'Prism', 'Obsidian')
        self.assertEqual(BUILTINS, expected)

        for width, height in ((1920, 1200), (1600, 1000)):
            seen = set()
            for name in BUILTINS:
                surface = render(name, width, height)
                self.assertEqual(surface.get_format(), cairo.FORMAT_RGB24)
                self.assertEqual((surface.get_width(), surface.get_height()), (width, height))
                raw = bytes(surface.get_data())
                self.assertTrue(any(raw))
                seen.add(raw)
            self.assertEqual(len(seen), len(BUILTINS))
            self.assertEqual(bytes(render('Dusk', width, height).get_data()),
                             bytes(art.wallpaper(width, height, False).get_data()))
            self.assertEqual(bytes(render('Dawn', width, height).get_data()),
                             bytes(art.wallpaper(width, height, True).get_data()))
            self.assertEqual(bytes(art.wallpaper(width, height, 'Unknown').get_data()),
                             bytes(art.wallpaper(width, height, False).get_data()))

        thumbs = set()
        for name in BUILTINS:
            encoded = thumbnail(name)
            self.assertTrue(encoded)
            jpeg = base64.b64decode(encoded, validate=True)
            self.assertTrue(jpeg.startswith(b'\xff\xd8'))
            self.assertTrue(jpeg.endswith(b'\xff\xd9'))
            loader = GdkPixbuf.PixbufLoader.new_with_type('jpeg')
            loader.write(jpeg)
            loader.close()
            pix = loader.get_pixbuf()
            self.assertEqual((pix.get_width(), pix.get_height()), (168, 94))
            thumbs.add(encoded)
        self.assertEqual(len(thumbs), len(BUILTINS))

    def test_collections(self):
        system = self.picture('system/wallpapers/Blue/contents/images/cloud.png')
        user = self.picture('user/backgrounds/One.PNG')
        other = self.picture('Pics/Wallpapers/Other.png')
        for i in range(30):
            self.picture(f'user/backgrounds/Leaf {i}.png')
        gallery = Gallery(False)
        gallery.request('open', None)
        self.assertEqual(tuple(gallery.entries[:len(BUILTINS)]), BUILTINS)
        self.assertIn(system, gallery.entries)
        self.assertIn(user, gallery.entries)
        self.assertIn(other, gallery.entries)
        page = gallery.request('filter', 2)
        self.assertEqual(page['total'], 32)
        self.assertNotIn('items', page)
        generation = page['generation']
        with patch('backgrounds.thumbnail', return_value='jpeg') as make:
            self.assertEqual(len(gallery.previews(generation, 9)['items']), 8)
            self.assertEqual(make.call_count, 8)
            self.assertEqual(len(gallery.previews(generation, 30)['items']), 2)
            gallery.request('refresh', None)
            self.assertEqual(gallery.previews(generation, 9)['items'], [])
        gallery.request('pick', user)
        self.assertEqual(Gallery(False).current, 'Dusk')
        self.assertFalse(gallery.config.exists())

    def test_sources_and_persistence(self):
        source = self.root/'New collection'
        image = self.picture('New collection/subfolder/A view.png')
        gallery = Gallery(True)
        page = gallery.request('open', None)
        self.assertEqual(len(gallery.previews(page['generation'], 0)['items']), len(BUILTINS))
        for builtin in ('Aurora', 'Fjord', 'Obsidian'):
            gallery.request('pick', builtin)
            self.assertEqual(Gallery(True).current, builtin)
        page = gallery.request('add', [str(source)])
        page = gallery.previews(page['generation'], 0)
        self.assertTrue(page['items'][0]['preview'])
        self.assertEqual(page['items'][0]['name'], image)
        gallery.request('pick', image)
        self.assertEqual(render(image, 128, 90).get_height(), 90)
        gallery = Gallery(True)
        self.assertEqual(gallery.current, image)
        self.assertEqual(gallery.sources, [str(source)])
        gallery.request('filter', 3)
        other = self.picture('New collection/extra.png')
        gallery.request('refresh', None)
        self.assertIn(other, gallery.entries)
        gallery.request('remove', None)
        self.assertTrue(Path(image).exists())
        gallery.request('add', [image, other])
        gallery.request('open', None)
        self.assertEqual(gallery.entries.count(image), 1)
        with self.assertRaises(ValueError):
            gallery.request('pick', '/not-a-source.png')
        Path(image).unlink()
        with self.assertRaises(ValueError):
            thumbnail(image)
        self.assertIn(other, json.loads(gallery.config.read_text())['sources'])

    def test_previous_selection(self):
        (self.root/'.config').mkdir()
        (self.root/'.config/lumenstep-dawn').touch()
        gallery = Gallery(True)
        self.assertEqual(gallery.current, 'Dawn')
        gallery.request('open', None)
        gallery.request('pick', 'Dusk')
        self.assertEqual(Gallery(True).current, 'Dusk')


if __name__ == '__main__':
    unittest.main()
