# SPDX-License-Identifier: GPL-2.0-or-later
"""Local wallpaper sources and viewport previews for the native Settings app."""
import base64
import json
import os
from pathlib import Path
import tempfile

import cairo
import gi
gi.require_version('Gdk', '3.0')
from gi.repository import Gdk, GdkPixbuf, GLib
from art import wallpaper

BUILTINS = ('Dusk', 'Dawn', 'Aurora', 'Dunes', 'Fjord', 'Canopy', 'Prism', 'Obsidian')
BATCH = 8
EXTENSIONS = {'.jpg', '.jpeg', '.png', '.webp', '.bmp', '.tiff', '.tif', '.svg', '.jxl', '.avif'}
ERRORS = (GLib.Error, OSError, ValueError, OverflowError, cairo.Error)


def render(name, width, height):
    if name in BUILTINS:
        return wallpaper(width, height, name)
    if not Path(name).is_file():
        raise ValueError()
    info, w, h = GdkPixbuf.Pixbuf.get_file_info(name)
    if not info or not w or not h or w * h > 100_000_000:
        raise ValueError()
    # Decode so the shorter axis still covers the target crop without upscaling blur.
    need = max(width / w, height / h)
    dw = min(w, min(4096, max(width, int(round(w * need)))))
    dh = min(h, min(4096, max(height, int(round(h * need)))))
    image = GdkPixbuf.Pixbuf.new_from_file_at_scale(name, dw, dh, True)
    image = image.apply_embedded_orientation()
    surface = cairo.ImageSurface(cairo.FORMAT_RGB24, width, height)
    ctx = cairo.Context(surface)
    ctx.set_source_rgb(.07, .14, .32)
    ctx.paint()
    w, h = image.get_width(), image.get_height()
    scale = max(width / w, height / h)
    ctx.translate((width - w * scale) / 2, (height - h * scale) / 2)
    ctx.scale(scale, scale)
    Gdk.cairo_set_source_pixbuf(ctx, image, 0, 0)
    ctx.get_source().set_extend(cairo.EXTEND_PAD)
    ctx.paint()
    return surface


def thumbnail(name):
    surface = render(name, 168, 94)
    pix = Gdk.pixbuf_get_from_surface(surface, 0, 0, 168, 94)
    _, data = pix.save_to_bufferv('jpeg', ['quality'], ['88'])
    return base64.b64encode(data).decode('ascii')


def images(path):
    if path.is_dir():
        for folder, dirs, files in os.walk(path):
            dirs[:] = sorted(d for d in dirs if not d.startswith('.'))
            for f in sorted(files, key=str.casefold):
                if not f.startswith('.') and Path(f).suffix.lower() in EXTENSIONS:
                    yield Path(folder) / f
    else:
        yield path


class Gallery:
    def __init__(self, personal):
        self.personal = personal
        self.config = Path(GLib.get_user_config_dir()) / 'lumenstep-wallpaper.json'
        self.current, self.sources = 'Dusk', []
        self.index = self.generation = 0
        self.entries = []
        if personal:
            if (Path.home()/'.config/lumenstep-dawn').exists():
                self.current = 'Dawn'
            try:
                data = json.loads(self.config.read_text())
                if isinstance(data, dict):
                    name = data.get('current')
                    if isinstance(name, str) and (name in BUILTINS or os.path.isabs(name)):
                        self.current = name
                    if isinstance(data.get('sources'), list):
                        self.sources = [p for p in data['sources'] if isinstance(p, str) and os.path.isabs(p)]
            except (ValueError, OSError):
                pass

    def save(self):
        if not self.personal:
            return
        self.config.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile('w', dir=self.config.parent, delete=False) as f:
            json.dump(dict(current=self.current, sources=self.sources), f)
        os.replace(f.name, self.config)

    def scan(self):
        system = [Path(p)/d for p in GLib.get_system_data_dirs() for d in ('backgrounds','wallpapers')]
        system.append(Path('/usr/share/images/desktop-base'))
        system.extend(Path('/usr/share/desktop-base').glob('*/wallpaper'))
        user = [Path(GLib.get_user_data_dir())/d for d in ('backgrounds','wallpapers')]
        pictures = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_PICTURES)
        user.extend(Path(pictures or Path.home()/'Pictures')/d for d in ('Wallpapers','Backgrounds'))
        groups = [[], system, user] + [[Path(p)] for p in self.sources]
        self.entries = []
        seen = set()
        for i, roots in enumerate(groups):
            if self.index and self.index != i and not (self.index == 2 and i >= 3):
                continue
            if not i:
                self.entries.extend(BUILTINS)
            for root in roots:
                for path in images(root):
                    if path.suffix.lower() not in EXTENSIONS or not path.is_file():
                        continue
                    key = os.path.realpath(path)
                    if key not in seen:
                        seen.add(key)
                        self.entries.append(str(path))

    def request(self, action, value):
        # Called serially on a worker, never during GTK drawing.
        if action == 'add':
            added = []
            for path in value:
                p = Path(path)
                if not p.is_absolute():
                    raise ValueError()
                if not p.is_dir():
                    thumbnail(path)
                if path not in self.sources and path not in added:
                    added.append(path)
            self.sources.extend(added)
            self.index = self.sources.index(value[0]) + 3 if len(value) == 1 else 2
            self.save()
        elif action == 'remove' and self.index >= 3:
            self.sources.pop(self.index-3)
            self.index = 0
            self.save()
        elif action == 'filter' and 0 <= value < 3+len(self.sources):
            self.index = value
        elif action == 'pick' and value in self.entries:
            thumbnail(value)
            self.current = value
            self.save()
        elif action == 'open':
            self.index = 0
        elif action != 'refresh':
            raise ValueError()
        if action != 'pick':
            self.scan()
            self.generation += 1
        return dict(total=len(self.entries), generation=self.generation,
                    selected=self.entries.index(self.current) if self.current in self.entries else -1,
                    current=self.current, index=self.index,
                    sources=['All backgrounds','System','My backgrounds',*self.sources])

    def previews(self, generation, start):
        # Never accept a path from the view. An older scan may finish after
        # the user has already switched collections.
        items = []
        if generation == self.generation and type(start) is int and 0 <= start < len(self.entries):
            for name in self.entries[start:start+BATCH]:
                try:
                    preview = thumbnail(name)
                except ERRORS:
                    preview = ''
                items.append(dict(name=name, preview=preview))
        return dict(generation=generation, start=start, items=items)
