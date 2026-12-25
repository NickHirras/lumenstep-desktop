# SPDX-License-Identifier: GPL-2.0-or-later
"""Decode one page or still in a disposable, offline process. No source path or desktop access."""
from io import BytesIO
import math
import os
from pathlib import Path
import resource
import struct
import subprocess
import sys

_SIDE = 1568
_PAGES = 4096
_HEADER = struct.Struct('!5I')  # RGB dimensions, original dimensions, number of pages
_TEXT = 128 * 1024
_OUTPUT = _HEADER.size + 3 * _SIDE ** 2 + _TEXT


def _pdf(raw, number):
    import cairo
    import gi
    gi.require_version('Poppler', '0.18')
    from gi.repository import GLib, Poppler
    from PIL import Image

    document = Poppler.Document.new_from_bytes(GLib.Bytes.new(raw), None)
    count = document.get_n_pages()
    if not 1 <= number <= count <= _PAGES:
        raise ValueError
    page = document.get_page(number - 1)
    width, height = page.get_size()
    if not all(1 <= d <= 14400 for d in (width, height)):
        raise ValueError
    # Check the page's text layer for credentials in the caller. Never display it:
    # it can include words obscured by other objects or absent from the visible page.
    text = (page.get_text() or '').encode()
    if len(text) > _TEXT:
        raise ValueError
    scale = _SIDE / max(width, height)
    size = tuple(max(1, round(d * scale)) for d in (width, height))
    surface = cairo.ImageSurface(cairo.FORMAT_RGB24, *size)
    context = cairo.Context(surface)
    context.set_source_rgb(1, 1, 1)
    context.paint()
    context.scale(scale, scale)
    page.render(context)
    surface.flush()
    image = Image.frombytes('RGB', size, surface.get_data(), 'raw', 'BGRX')
    return image, (round(width), round(height)), count, text


def validate_image(image, edge, pixels):
    if (max(image.size) > edge or math.prod(image.size) > pixels
            or getattr(image, 'is_animated', False)):
        raise ValueError('Choose a still image up to 24 megapixels and 16,000 pixels per side.')


def still(raw, fmt, edge, pixels):
    from PIL import Image, ImageOps

    with Image.open(BytesIO(raw), formats=[fmt]) as image:
        validate_image(image, edge, pixels)
        original = image.size
        image.thumbnail((_SIDE, _SIDE), Image.Resampling.LANCZOS)
        if image.getexif().get(274) in (5, 6, 7, 8):
            original = original[::-1]
        rgba = ImageOps.exif_transpose(image).convert('RGBA')
    clean = Image.new('RGB', rgba.size, 'white')
    clean.paste(rgba, mask=rgba.getchannel('A'))
    return clean, original


def _main(fmt, number, edge, pixels):
    for kind, limit in ((resource.RLIMIT_CPU, 2), (resource.RLIMIT_AS, 384 << 20),
                        (resource.RLIMIT_FSIZE, _OUTPUT), (resource.RLIMIT_CORE, 0)):
        resource.setrlimit(kind, (limit, limit))
    raw = sys.stdin.buffer.read((16 << 20) + 1)
    if not 0 < len(raw) <= 16 << 20:
        raise ValueError
    if fmt == 'PDF':
        image, original, count, text = _pdf(raw, int(number))
    else:
        image, original = still(raw, fmt, int(edge), int(pixels))
        count, text = 1, b''
    out = sys.stdout.buffer
    out.write(_HEADER.pack(*image.size, *original, count))
    out.write(image.tobytes())
    out.write(text)


def render(raw, fmt, number):
    """Only fixed-size raw pixels and bounded text cross back into the console."""
    from capture import SCROLL_MAX_HEIGHT, SCROLL_MAX_PIXELS
    from PIL import Image

    if fmt == 'PDF' and not raw.startswith(b'%PDF-'):
        raise ValueError('Choose a valid PDF.')
    args = ['/usr/bin/bwrap', '--unshare-all', '--die-with-parent', '--new-session',
            '--ro-bind', '/usr', '/usr', '--symlink', 'usr/lib', '/lib',
            '--symlink', 'usr/lib64', '/lib64', '--ro-bind', '/etc/fonts', '/etc/fonts',
            '--ro-bind-try', '/var/cache/fontconfig', '/var/cache/fontconfig',
            '--ro-bind', str(Path(__file__).absolute()), '/worker.py',
            '/usr/bin/python3', '-IB', '/worker.py', fmt, str(number),
            str(SCROLL_MAX_HEIGHT), str(SCROLL_MAX_PIXELS)]
    try:
        # A size-limited anonymous file avoids unbounded pipe buffering and disk caches.
        with os.fdopen(os.memfd_create('quick-look'), 'w+b') as output:
            subprocess.run(args, input=raw, stdout=output, stderr=subprocess.DEVNULL,
                           env={'PATH': '/usr/bin', 'LANG': 'C.UTF-8'}, check=True, timeout=3)
            output.seek(0)
            w, h, ow, oh, count = _HEADER.unpack(output.read(_HEADER.size))
            if (not 1 <= number <= count <= _PAGES or not 1 <= min(w, h) <= max(w, h) <= _SIDE
                    or not 1 <= min(ow, oh) <= max(ow, oh) <= SCROLL_MAX_HEIGHT):
                raise ValueError
            image = Image.frombytes('RGB', (w, h), output.read(w * h * 3))
            text = output.read(_TEXT + 1)
            if len(text) > _TEXT:
                raise ValueError
        return image, (ow, oh), count, text
    except subprocess.TimeoutExpired:
        raise ValueError('Preview timed out. Try a smaller file.') from None
    except (OSError, subprocess.SubprocessError, struct.error, ValueError):
        raise ValueError(f'Cannot preview this {fmt}. Check the file and preview tools.') from None


if __name__ == '__main__':
    _main(*sys.argv[1:])
