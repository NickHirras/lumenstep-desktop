# SPDX-License-Identifier: GPL-2.0-or-later
"""Local wallpaper sources and viewport previews for the native Settings app."""
import base64
from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
import hashlib
from io import BytesIO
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
COLLECTIONS = ('All backgrounds', 'LumenStep', 'System', 'My backgrounds')
ALL, LUMENSTEP, SYSTEM, PERSONAL = range(len(COLLECTIONS))
BUNDLED = Path(__file__).with_name('wallpaper-previews')
BATCH = 8
CACHE_SIZE = 512
DISK_LIMIT = 2048
WORKERS = 3
EXTENSIONS = {'.jpg', '.jpeg', '.png', '.webp', '.bmp', '.tiff', '.tif', '.svg', '.jxl', '.avif'}
ERRORS = (GLib.Error, OSError, ValueError, OverflowError, cairo.Error)


def render(name, width, height, x=.5, y=.5, zoom=1):
    """Cover each display, keeping the chosen point centered wherever possible."""
    if name in BUILTINS:
        image = wallpaper(width, height, name)
        if zoom == 1:
            return image
    else:
        image = _decode(name, width, height, zoom)
    surface = cairo.ImageSurface(cairo.FORMAT_RGB24, width, height)
    ctx = cairo.Context(surface)
    ctx.set_source_rgb(.07, .14, .32)
    ctx.paint()
    w, h = image.get_width(), image.get_height()
    scale = max(width / w, height / h) * zoom
    ctx.translate(min(0, max(width - w * scale, width / 2 - x * w * scale)),
                  min(0, max(height - h * scale, height / 2 - y * h * scale)))
    ctx.scale(scale, scale)
    if isinstance(image, cairo.ImageSurface):
        ctx.set_source_surface(image)
    else:
        Gdk.cairo_set_source_pixbuf(ctx, image, 0, 0)
    ctx.get_source().set_extend(cairo.EXTEND_PAD)
    ctx.paint()
    return surface


def _decode(name, width, height, zoom):
    if not Path(name).is_file():
        raise ValueError()
    info, w, h = GdkPixbuf.Pixbuf.get_file_info(name)
    if not info or not w or not h or w * h > 100_000_000:
        raise ValueError()
    # Decode so the shorter axis still covers the target crop without upscaling blur.
    need = max(width / w, height / h) * zoom
    dw = min(w, min(4096, max(width, int(round(w * need)))))
    dh = min(h, min(4096, max(height, int(round(h * need)))))
    image = GdkPixbuf.Pixbuf.new_from_file_at_scale(name, dw, dh, True)
    return image.apply_embedded_orientation()


def thumbnail(name):
    from PIL import Image   # only the picture library of Settings needs it
    surface = render(name, 168, 94)
    pix = Gdk.pixbuf_get_from_surface(surface, 0, 0, 168, 94)
    # Encode our own small RGB buffer locally. GdkPixbuf's JPEG writer
    # otherwise starts a sandboxed image editor for a thumbnail on Ubuntu.
    data = BytesIO()
    Image.frombytes('RGB', (168, 94), pix.get_pixels(), 'raw', 'RGB', pix.get_rowstride()).save(
        data, 'JPEG', quality=88)
    return base64.b64encode(data.getvalue()).decode('ascii')


def build_previews(directory):
    directory.mkdir(exist_ok=True)
    for name in BUILTINS:
        (directory / (name + '.jpg')).write_bytes(base64.b64decode(thumbnail(name)))


def images(path):
    if path.is_dir():
        for folder, dirs, files in os.walk(path):
            dirs[:] = sorted(d for d in dirs if not d.startswith('.'))
            for f in sorted(files, key=str.casefold):
                if not f.startswith('.') and Path(f).suffix.lower() in EXTENSIONS:
                    yield Path(folder) / f
    else:
        yield path


def system_roots(data_dirs, share=Path('/usr/share')):
    for directory in data_dirs:
        for folder in ('backgrounds', 'wallpapers'):
            yield Path(directory)/folder
    yield share/'images/desktop-base'
    yield from (share/'desktop-base').glob('*/wallpaper')


class Gallery:
    def __init__(self, personal):
        self.personal = personal
        self.config = Path(GLib.get_user_config_dir()) / 'lumenstep-wallpaper.json'
        self.current, self.sources = 'Dusk', []
        self.index = self.generation = 0
        self.entries = []
        self.cache = OrderedDict()
        self.cache_dir = Path(GLib.get_user_cache_dir()) / 'lumenstep' / 'wallpapers' if personal else None
        self.writes = 0
        self.decoders = ThreadPoolExecutor(max_workers=WORKERS, thread_name_prefix='wallpaper')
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
        self.entries = list(BUILTINS) if self.index in (ALL, LUMENSTEP) else []
        if self.index == LUMENSTEP:
            return
        roots = []
        if self.index in (ALL, SYSTEM):
            roots.extend(system_roots(GLib.get_system_data_dirs()))
        if self.index in (ALL, PERSONAL):
            user = [Path(GLib.get_user_data_dir())/d for d in ('backgrounds', 'wallpapers')]
            pictures = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_PICTURES)
            user.extend(Path(pictures or Path.home()/'Pictures')/d for d in ('Wallpapers', 'Backgrounds'))
            roots.extend(user)
            roots.extend(Path(p) for p in self.sources)
        elif self.index >= len(COLLECTIONS):
            roots.append(Path(self.sources[self.index - len(COLLECTIONS)]))
        seen = set()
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
                    self.validate(path)
                if path not in self.sources and path not in added:
                    added.append(path)
            self.sources.extend(added)
            self.index = self.sources.index(value[0]) + len(COLLECTIONS) if len(value) == 1 else PERSONAL
            self.save()
        elif action == 'remove' and self.index >= len(COLLECTIONS):
            self.sources.pop(self.index - len(COLLECTIONS))
            self.index = 0
            self.save()
        elif action == 'filter' and 0 <= value < len(COLLECTIONS) + len(self.sources):
            self.index = value
        elif action == 'pick' and value in self.entries:
            self.validate(value)
            self.current = value
            self.save()
        elif action == 'open':
            self.index = 0
        elif action != 'refresh':
            raise ValueError()
        if action != 'pick':
            if action == 'open' and self.cache_dir:
                self.trim_cache()
            self.scan()
            self.generation += 1
        return dict(total=len(self.entries), generation=self.generation,
                    selected=self.entries.index(self.current) if self.current in self.entries else -1,
                    current=self.current, index=self.index,
                    removable=self.index >= len(COLLECTIONS), sources=[*COLLECTIONS, *self.sources])

    def trim_cache(self):
        # Each file is a single small JPEG. Never put originals or their
        # filenames in the cache, or write anything in Preview.
        try:
            self.cache_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
            files = sorted(self.cache_dir.glob('*.jpg'), key=lambda p: p.stat().st_mtime_ns)
            for path in files[:-DISK_LIMIT]:
                path.unlink()
        except OSError:
            pass  # A read-only or full cache must not prevent browsing.

    def cached(self, name):
        if name in BUILTINS:
            key = name
        else:
            info = os.stat(name)
            key = (name, info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)
        if key in self.cache:
            self.cache.move_to_end(key)
            return key, None, self.cache[key]
        if name in BUILTINS:
            path = BUNDLED / (name + '.jpg')
        elif self.cache_dir:
            digest = hashlib.sha256(repr(('v1', key)).encode()).hexdigest()
            path = self.cache_dir / (digest + '.jpg')
        else:
            return key, None, None
        try:
            with path.open('rb') as stream:
                data = stream.read(65536)
            if data.startswith(b'\xff\xd8') and data.endswith(b'\xff\xd9'):
                return key, path, base64.b64encode(data).decode('ascii')
        except OSError:
            pass
        return key, None if name in BUILTINS else path, None

    def validate(self, name):
        key, path, preview = self.cached(name)
        if preview is None:
            self.remember(key, path, thumbnail(name))

    def remember(self, key, path, preview):
        self.cache[key] = preview
        if len(self.cache) > CACHE_SIZE:
            self.cache.popitem(last=False)
        if path is None:
            return
        temporary = None
        try:
            with tempfile.NamedTemporaryFile(dir=self.cache_dir, delete=False) as f:
                temporary = Path(f.name)
                f.write(base64.b64decode(preview))
            temporary.replace(path)
        except OSError:
            if temporary:
                try:
                    temporary.unlink(missing_ok=True)
                except OSError:
                    pass
            return
        self.writes += 1
        if self.writes % 128 == 0:
            self.trim_cache()

    def previews(self, generation, start):
        # The serial wallpaper worker owns both caches and the scan. Only
        # independent decodes run in parallel. Limit cold work to one wave
        # so a scroll jump never queues a whole collection of originals.
        items = []
        pending = []
        if generation == self.generation and type(start) is int and 0 <= start < len(self.entries):
            for name in self.entries[start:start+BATCH]:
                item = dict(name=name, preview='')
                items.append(item)
                try:
                    key, path, preview = self.cached(name)
                except OSError:
                    continue
                if preview is None:
                    pending.append((item, key, path, self.decoders.submit(thumbnail, name)))
                    if len(pending) >= WORKERS and name not in BUILTINS:
                        break
                else:
                    item['preview'] = preview
                    self.remember(key, None, preview)
            for item, key, path, job in pending:
                try:
                    preview = job.result()
                except ERRORS:
                    continue
                item['preview'] = preview
                self.remember(key, path, preview)
        return dict(generation=generation, start=start, items=items)


def warm_system(share=Path('/usr/share')):
    # Stay under the package data directory, including for symlinks.
    # Bound the work so a huge collection cannot churn the disk cache.
    gallery = Gallery(True)
    gallery.trim_cache()
    if not os.access(gallery.cache_dir, os.W_OK):
        return
    seen = set()
    for root in system_roots([share], share):
        if not root.resolve().is_relative_to(share) or not root.is_dir():
            continue
        for path in images(root):
            try:
                target = path.resolve()
                if target in seen or not target.is_relative_to(share) or not target.is_file():
                    continue
                seen.add(target)
                gallery.validate(str(path))
            except ERRORS:
                pass
            if len(seen) >= CACHE_SIZE:
                return


if __name__ == '__main__':
    import sys
    if sys.argv[1:] == ['--warm-system']:
        os.nice(15)
        warm_system()
    elif len(sys.argv) == 3 and sys.argv[1] == '--build-previews':
        build_previews(Path(sys.argv[2]))
    else:
        raise SystemExit('Expected --warm-system or --build-previews DIRECTORY')
