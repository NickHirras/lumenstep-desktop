# SPDX-License-Identifier: GPL-2.0-or-later
import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
from io import BytesIO, StringIO
import json
import os
from pathlib import Path
import struct
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch
import zlib

import cairo
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('GdkPixbuf', '2.0')
from gi.repository import GdkPixbuf

import art
import backgrounds
from backgrounds import BUILTINS, PERSONAL, WORKERS, Gallery, render, thumbnail


class BackgroundTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = self.root = Path(tmp.name)
        env = patch.dict(os.environ, HOME=str(root))
        env.start()
        self.addCleanup(env.stop)
        for key, value in [('system_data_dirs', [str(root/'system')]), ('user_data_dir', str(root/'user')),
                           ('user_config_dir', str(root/'.config')), ('user_cache_dir', str(root/'.cache')), ('user_special_dir', str(root/'Pics'))]:
            mock = patch('backgrounds.GLib.get_' + key, return_value=value)
            mock.start()
            self.addCleanup(mock.stop)
        self.sample = render('Dawn', 250, 100)

    def picture(self, name):
        path = self.root/name
        path.parent.mkdir(exist_ok=True, parents=True)
        self.sample.write_to_png(str(path))
        return str(path)

    def test_folio_crop(self):
        from PIL import Image
        path = self.root/'grid.png'
        grid = Image.new('RGB', (200, 100))
        grid.putdata([(x, y, 255) for y in range(100) for x in range(200)])
        grid.save(path)
        for x, y, zoom, expected in ((.5, .5, 1, (100, 50)), (0, 0, 1, (50, 50)),
                                     (1, 1, 1, (150, 50)), (0, 0, 2, (25, 25)),
                                     (1, 1, 2, (175, 75)), (.6, .3, 2, (120, 30))):
            with self.subTest(x=x, y=y, zoom=zoom):
                surface = render(str(path), 100, 100, x, y, zoom)
                pix = backgrounds.Gdk.pixbuf_get_from_surface(surface, 50, 50, 1, 1)
                r, g, b = pix.get_pixels()[:3]
                self.assertAlmostEqual(r, expected[0], delta=1)
                self.assertAlmostEqual(g, expected[1], delta=1)
                self.assertEqual(b, 255)
        left = render('Dawn', 250, 100, x=0, zoom=2)
        right = render('Dawn', 250, 100, x=1, zoom=2)
        self.assertNotEqual(bytes(left.get_data()), bytes(right.get_data()))

    def test_a_damaged_wallpaper_never_keeps_the_desktop_from_starting(self):
        """The desktop draws it at each sign-in, so whatever is in the file has to end in a picture."""
        from native_layers import NativeLayers
        good = Path(self.picture('good.png')).read_bytes()
        for kind in ('tiff', 'bmp', 'jpeg'):
            GdkPixbuf.Pixbuf.new_from_file(self.picture('good.png')).savev(str(self.root/f'good.{kind}'), kind, [], [])
        def chunk(kind, data):
            return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
        files = {
            'no-colors.gif': b'GIF89a\2\0\2\0\0\0\0,\0\0\0\0\2\0\2\0\0\2\2\204Q\0;',
            'empty-note.gif': b'GIF89a\2\0\2\0\200\0\0\0\0\0\377\377\377!\371\0,\0\0\0\0\2\0\2\0\0\2\2\204Q\0;',
            'huge.png': good[:8] + chunk(b'IHDR', struct.pack('>IIBBBBB', 12000, 12000, 1, 0, 0, 0, 0))
                        + chunk(b'IDAT', zlib.compress(bytes(12000 * 1501))) + chunk(b'IEND', b''),
            'words.jpg': b'not a picture', 'empty.png': b'',
        }
        for kind in ('png', 'tiff', 'bmp', 'jpeg'):
            whole = (self.root/f'good.{kind}').read_bytes()
            files[f'half.{kind}'] = whole[:len(whole)//2]
            files[f'head.{kind}'] = whole[:40]
            files[f'scrambled.{kind}'] = whole[:60] + bytes(b ^ 0xa5 for b in whole[60:])
        for name, data in files.items():
            (self.root/name).write_bytes(data)
        (self.root/'folder.png').mkdir()
        os.mkfifo(self.root/'pipe.png')
        fallback = bytes(art.wallpaper(320, 200, False).get_data())
        for name in (*files, 'folder.png', 'pipe.png', 'gone.png'):
            with self.subTest(name), ThreadPoolExecutor(1) as pool, redirect_stdout(StringIO()):
                layers = SimpleNamespace(generation=1, wall_revision=0, background=str(self.root/name), scales={'A': 1},
                                         sizes={'A': (320, 200)}, crop=(.5, .5, 1), send=MagicMock(),
                                         _on_helper_failed=MagicMock())
                layers.desktop = SimpleNamespace(layers=layers, wall_pool=pool)
                with patch('native_layers.GLib.idle_add', side_effect=lambda ready, job: ready(job)):
                    NativeLayers.render(layers, 'A', (320, 200))
                    pool.shutdown()
                layers._on_helper_failed.assert_not_called()
                shown = cairo.ImageSurface.create_from_png(BytesIO(layers.send.call_args.args[1]))
                self.assertEqual((shown.get_width(), shown.get_height()), (320, 200))
                if name in ('huge.png', 'words.jpg', 'empty.png', 'pipe.png', 'gone.png'):
                    self.assertEqual(bytes(shown.get_data()), fallback)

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

    def test_package_supplies_previews_without_rendering(self):
        directory = self.root/'wallpaper-previews'
        backgrounds.build_previews(directory)
        with patch('backgrounds.BUNDLED', directory), patch('backgrounds.thumbnail', wraps=thumbnail) as make:
            for personal in (True, False):
                gallery = Gallery(personal)
                gen = gallery.request('filter', backgrounds.LUMENSTEP)['generation']
                items = gallery.previews(gen, 0)['items']
                self.assertEqual([item['preview'] for item in items], [thumbnail(n) for n in BUILTINS])
                gallery.request('pick', 'Dawn')
            make.assert_not_called()
            (directory/'Dawn.jpg').unlink()
            Gallery(False).validate('Dawn')
            make.assert_called_once_with('Dawn')
            self.assertFalse((directory/'Dawn.jpg').exists())

    def test_warm_only_system_files_and_reuse_across_login(self):
        photo = self.picture('system/backgrounds/one.png')
        other = self.picture('system/wallpapers/two.png')
        private = self.picture('user/backgrounds/private.png')
        (self.root/'system/backgrounds/alias.png').symlink_to(private)
        with patch('backgrounds.thumbnail', wraps=thumbnail) as make:
            backgrounds.warm_system(self.root/'system')
            self.assertEqual([call.args[0] for call in make.call_args_list], [photo, other])
            make.reset_mock()
            backgrounds.warm_system(self.root/'system')
            gallery = Gallery(True)
            gallery.validate(photo)
            gallery.validate(other)
            make.assert_not_called()
            render('Prism', 100, 150).write_to_png(photo)
            backgrounds.warm_system(self.root/'system')
            make.assert_called_once_with(photo)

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
        self.assertIn(system, gallery.entries)
        self.assertNotIn(user, gallery.entries)
        self.assertTrue(set(BUILTINS).isdisjoint(gallery.entries))
        page = gallery.request('filter', PERSONAL)
        self.assertFalse(page['removable'])
        self.assertEqual(page['total'], 32)
        self.assertNotIn('items', page)
        generation = page['generation']
        with patch('backgrounds.thumbnail', return_value='jpeg') as make:
            self.assertEqual(len(gallery.previews(generation, 9)['items']), WORKERS)
            self.assertEqual(make.call_count, WORKERS)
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
        page_index = page['index']
        page = gallery.previews(page['generation'], 0)
        self.assertTrue(page['items'][0]['preview'])
        self.assertEqual(page['items'][0]['name'], image)
        gallery.request('pick', image)
        self.assertEqual(render(image, 128, 90).get_height(), 90)
        gallery = Gallery(True)
        self.assertEqual(gallery.current, image)
        self.assertEqual(gallery.sources, [str(source)])
        page = gallery.request('filter', page_index)
        self.assertTrue(page['removable'])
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

    def test_return_from_personal_photo(self):
        photo = self.picture('Summer.png')
        gallery = Gallery(True)
        gallery.request('add', [photo])
        gallery.request('pick', photo)
        gallery = Gallery(True)
        page = gallery.request('open', None)
        self.assertEqual(gallery.entries[page['selected']], photo)
        self.assertEqual(tuple(gallery.entries[:len(BUILTINS)]), BUILTINS)
        page = gallery.request('filter', page['sources'].index('LumenStep'))
        self.assertEqual(tuple(gallery.entries), BUILTINS)
        self.assertFalse(page['removable'])
        self.assertEqual(page['selected'], -1)
        gallery.request('pick', 'Prism')
        self.assertEqual(Gallery(True).current, 'Prism')
        self.assertEqual(Gallery(True).sources, [photo])

    def test_parallel_scroll_back_and_refresh(self):
        for i in range(12):
            self.picture(f'user/backgrounds/{i}.png')
        gallery = Gallery(False)
        gen = gallery.request('filter', PERSONAL)['generation']
        barrier = threading.Barrier(WORKERS, timeout=5)

        def decode(name):
            barrier.wait()
            return 'jpeg'

        with patch('backgrounds.thumbnail', side_effect=decode) as make:
            self.assertEqual(len(gallery.previews(gen, 0)['items']), WORKERS)
            make.side_effect = None
            make.return_value = 'jpeg'
            i = 0
            while i < 12:
                i += len(gallery.previews(gen, i)['items'])
            gallery.previews(gen, 0)
            self.assertEqual(make.call_count, 12)
            gen = gallery.request('refresh', None)['generation']
            gallery.previews(gen, 0)
            self.assertEqual(make.call_count, 12)
            self.assertFalse((self.root/'.cache').exists())

    def test_large_collection_outlives_memory_cache(self):
        folder = self.root/'Album'
        folder.mkdir()
        for i in range(600):
            (folder/f'{i:03}.jpg').touch()
        gallery = Gallery(True)
        gallery.request('open', None)
        gen = gallery.request('add', [str(folder)])['generation']
        sample = thumbnail('Dusk')
        with patch('backgrounds.thumbnail', return_value=sample) as make:
            i = 0
            while i < 600:
                batch = gallery.previews(gen, i)['items']
                self.assertTrue(batch)
                i += len(batch)
            self.assertLess(len(gallery.cache), 600)
            self.assertEqual(make.call_count, 600)
            for start in range(592, -1, -8):
                batch = gallery.previews(gen, start)['items']
                self.assertEqual([item['preview'] for item in batch], [sample] * 8)
            self.assertEqual(make.call_count, 600)

    def test_disk_previews_follow_changes_across_sessions(self):
        path = self.picture('user/backgrounds/one.png')
        self.picture('user/backgrounds/two.png')

        def load(gallery):
            gallery.request('open', None)
            gen = gallery.request('filter', PERSONAL)['generation']
            return [item['preview'] for item in gallery.previews(gen, 0)['items']]

        first = load(Gallery(True))
        self.assertTrue(all(first))
        gallery = Gallery(True)
        with patch('backgrounds.thumbnail', wraps=thumbnail) as make:
            self.assertEqual(load(gallery), first)
            make.assert_not_called()
            render('Prism', 150, 150).write_to_png(path)
            changed = load(gallery)
            self.assertNotEqual(first[0], changed[0])
            self.assertEqual(first[1], changed[1])
            make.assert_called_once_with(path)
            Path(path).unlink()
            self.assertEqual(load(gallery), first[1:])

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
