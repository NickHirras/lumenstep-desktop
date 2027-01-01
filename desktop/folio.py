# SPDX-License-Identifier: GPL-2.0-or-later
"""Folio documents. Only the local editor may reference a file on disk."""
from __future__ import annotations

from copy import deepcopy
import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import stat
import tempfile
import zipfile
import zlib

SCHEMES = ('light', 'dark')
PALETTE_STYLES = ('faithful', 'soft', 'expressive', 'contrast')
WALLPAPERS = ('Dusk', 'Dawn', 'Aurora', 'Dunes', 'Fjord', 'Canopy', 'Prism', 'Obsidian')
MAX_IMAGE = 32 * 1024 * 1024
MAX_MANIFEST = 16384
MAX_ARCHIVE = MAX_IMAGE * 3 + 256 * 1024
MAX_FONT = 12 * 1024 * 1024
MAX_FONTS = 8
MAX_TERMS = 128 * 1024
TERMS = 'licenses/fonts.txt'
DEFAULT_FONT = 'Google Sans Flex'
DEFAULT_MONO = 'GeistMono Nerd Font Mono'
STUDIO_DEFAULTS = dict(zoom=1, warmth=0, translucency=.5, treatment='tinted')


def _variant(wallpaper, accent, surface, ink, font=DEFAULT_FONT, heading=None, x=.5, y=.5):
    return dict(wallpaper=wallpaper, accent=accent, surface=surface, ink=ink, font=font,
                heading=heading or font, mono=DEFAULT_MONO, tinted=True, x=x, y=y, **STUDIO_DEFAULTS)


def _collection():
    for key, name, description, day, night in (
        ('afterglow', 'Afterglow', 'Rosewood and plum in the last light over the mountains.',
         _variant('Dawn', '#9C4059', '#FFF7F1', '#35213D', x=.8125, y=.395),
         _variant('Dusk', '#FFB29C', '#211F39', '#FFF1EA', x=.8125, y=.395)),
        ('salt-air', 'Salt Air', 'Sea glass by day and northern lights by night.',
         _variant('Fjord', '#006963', '#F3FAF9', '#133744', 'Inter'),
         _variant('Aurora', '#6CE5BD', '#102933', '#E1FFF8', 'Inter')),
        ('letterpress', 'Letterpress', 'Warm paper, burnt sienna and a touch of gold.',
         _variant('Dunes', '#913B19', '#FFF7E3', '#402B20', heading='Source Serif 4'),
         _variant('Obsidian', '#F6B968', '#272321', '#FFF1D4', heading='Source Serif 4')),
        ('conservatory', 'Conservatory', 'Moss and brass under a forest canopy.',
         _variant('Canopy', '#566629', '#FAF8E9', '#243727', heading='Noto Serif'),
         _variant('Canopy', '#DBBC77', '#142921', '#ECF5DC', heading='Noto Serif')),
        ('ultraviolet', 'Ultraviolet', 'Pearlescent violet and midnight indigo.',
         _variant('Prism', '#6739BD', '#F8F4FF', '#271839', 'Inter'),
         _variant('Obsidian', '#CAA3FF', '#211A38', '#F6F2FF', 'Inter')),
    ):
        yield dict(id=key, name=name, author='LumenStep', description=description, light=day, dark=night)


def _read(path, limit):
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    with os.fdopen(fd, 'rb') as source:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= limit:
            raise ValueError('Choose a regular file within the size limit.')
        data = source.read(limit + 1)
        if len(data) != info.st_size:
            raise ValueError('The file changed while it was being read.')
        return data


def _decode(data, local=False):
    from PIL import Image, ImageOps
    formats = ('PNG', 'JPEG', 'WEBP') if local else ('PNG',)
    try:
        with Image.open(io.BytesIO(data), formats=formats) as src:
            if src.width * src.height > 32_000_000 or max(src.size) > 16384 or getattr(src, 'is_animated', False):
                raise ValueError('Choose a still picture up to 32 megapixels.')
            rgb = ImageOps.exif_transpose(src).convert('RGB')
            rgb.info.clear()  # Never share metadata such as camera location.
            return rgb
    except (Image.DecompressionBombError, OSError, SyntaxError, zlib.error) as exc:
        raise ValueError('This picture could not be read.') from exc


def _png(data, local=False):
    output = io.BytesIO()
    _decode(data, local).save(output, 'PNG')
    if output.tell() > MAX_IMAGE:
        raise ValueError('Choose a smaller picture.')
    return output.getvalue()


def _text(value, limit, required=False):
    if (not isinstance(value, str) or len(value) > limit or not value.isprintable()
            or (required and not value.strip())):
        raise ValueError('Check the text in this Folio.')
    return value.strip()


def _validate(pack, local=False):
    from appearance import relative_luminance, hex_to_rgb
    if not isinstance(pack, dict) or (not local and (type(pack.get('version')) is not int or pack['version'] != 1)):
        raise ValueError('This Folio version is not supported.')
    result = dict(version=1, name=_text(pack.get('name'), 80, True),
                  author=_text(pack.get('author', ''), 100),
                  description=_text(pack.get('description', ''), 400))
    base = next(_collection())
    for mode in SCHEMES:
        item = pack.get(mode)
        if not isinstance(item, dict):
            raise ValueError('Include both light and dark appearance.')
        if not local and base[mode].keys() - STUDIO_DEFAULTS.keys() - item.keys():
            raise ValueError('Include a complete palette, artwork and fonts in each appearance.')
        style = {k: item.get(k, v) for k, v in base[mode].items()}
        if 'heading' not in item:
            style['heading'] = style['font']
        for key in ('font', 'heading', 'mono'):
            family = _text(style[key], 96, True)
            if not re.fullmatch(r'[\w .+()-]+', family):
                raise ValueError('Choose a valid font family.')
            style[key] = family
        for key in ('surface', 'ink', 'accent'):
            color = style[key]
            if not isinstance(color, str) or not re.fullmatch('#[a-fA-F0-9]{6}', color):
                raise ValueError('Use six hex digits for each color.')
            style[key] = color.upper()
        surface, ink = (relative_luminance(hex_to_rgb(style[key])) for key in ('surface', 'ink'))
        light, dark = (surface, ink) if mode == 'light' else (ink, surface)
        if (light + .05) / (dark + .05) < 4.5:
            raise ValueError('Use dark text on light surfaces and light text on dark surfaces with 4.5:1 contrast.')
        for key, low, high in (('x', 0, 1), ('y', 0, 1), ('zoom', 1, 3),
                               ('warmth', -1, 1), ('translucency', 0, 1)):
            if type(style[key]) not in (float, int) or not low <= style[key] <= high:
                raise ValueError('Check the picture crop and surface settings.')
        if type(style['tinted']) is not bool:
            raise ValueError('Choose whether to tint surfaces.')
        if 'treatment' not in item:
            style['treatment'] = 'tinted' if style['tinted'] else 'plain'
        if style['treatment'] not in ('plain', 'frosted', 'tinted'):
            raise ValueError('Choose a surface treatment.')
        style['tinted'] = style['treatment'] == 'tinted'
        art = style['wallpaper']
        if not isinstance(art, str) or (art not in WALLPAPERS and not (
                Path(art).is_absolute() if local else art == f'artwork/{mode}.png')):
            raise ValueError('Choose a built-in wallpaper or include the picture.')
        result[mode] = style
    if not local and 'fonts' in pack:
        faces = pack['fonts']
        if not isinstance(faces, list) or not 1 <= len(faces) <= MAX_FONTS:
            raise FontError('Invalid Folio font list.')
        for face in faces:
            if (not isinstance(face, dict) or face.get('type') not in ('ttf', 'otf')
                    or set(face) != {'family', 'type', 'face', 'digest'}
                    or not all(isinstance(v, str) for v in face.values())):
                raise FontError('Invalid Folio font description.')
        result['fonts'] = faces
    return result


class FontError(ValueError):
    """A fixed explanation suitable for the Settings row."""


def _font_names(pack):
    return [f'fonts/{i}.{face["type"]}' for i, face in enumerate(pack.get('fonts', []))]


def _font_record(data, pack):
    import struct
    import subprocess

    kind = {b'\x00\x01\x00\x00': 'ttf', b'OTTO': 'otf'}.get(data[:4])
    if not kind or len(data) < 12:
        raise FontError('Choose individual TrueType or OpenType files.')
    count = int.from_bytes(data[4:6], 'big')
    if not 0 < count <= 256 or len(data) < 12 + 16 * count:
        raise FontError('A font has a damaged table directory.')
    tables = {}
    for i in range(count):
        name, _, start, size = struct.unpack_from('>4sIII', data, 12 + 16*i)
        if name in tables or start + size > len(data):
            raise FontError('A font has invalid tables.')
        tables[name] = memoryview(data)[start:start+size]
    metrics = tables.get(b'OS/2', b'')
    # fsType never grants redistribution rights. Conservatively accept only
    # installable embedding. The no-subsetting bit is fine for whole files.
    if len(metrics) < 10 or int.from_bytes(metrics[8:10], 'big') not in (0, 0x100):
        raise FontError('A font restricts installation or lacks embedding information. Share names only.')
    try:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / ('face.' + kind)
            path.write_bytes(data)
            subprocess.run(['ots-sanitize', str(path)], stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, check=True, timeout=8)
            result = subprocess.run(['fc-query', '--index', '0', '--format',
                                     '%{family[0]}|%{postscriptname}|%{spacing}', str(path)],
                                    capture_output=True, check=True, timeout=5, text=True)
            family, face, spacing = result.stdout.split('|')
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        raise FontError('A font could not be validated. Share names only or choose another file.') from exc
    if (not re.fullmatch(r'[A-Za-z0-9_.+-]{1,120}', face)
            or family not in {pack[m][role] for m in SCHEMES for role in ('font', 'heading', 'mono')}):
        raise FontError('Choose only font files used by this Folio.')
    if family in (pack[m]['mono'] for m in SCHEMES) and spacing not in ('100', '110'):
        raise FontError('Choose a fixed-width font for Terminal.')
    return dict(type=kind, family=family, face=face, digest=hashlib.sha256(data).hexdigest())


def _font_files(pack, binaries, terms):
    if not 1 <= len(binaries) <= MAX_FONTS or sum(map(len, binaries)) > 32 * 1024 * 1024:
        raise FontError('Choose up to eight fonts totaling at most 32 MiB.')
    try:
        if not terms.decode('utf-8').strip() or b'\0' in terms:
            raise FontError('Include the copyright and license notices in a text file.')
    except UnicodeError as exc:
        raise FontError('Choose a UTF-8 text file for the font licenses.') from exc
    records = [_font_record(data, pack) for data in binaries]
    if len({f['face'] for f in records}) != len(records):
        raise FontError('Choose each font face only once.')
    if 'fonts' in pack and records != pack['fonts']:
        raise FontError('The font files do not match this Folio.')
    pack['fonts'] = records
    return {TERMS: terms, **dict(zip(_font_names(pack), binaries))}


def activate_fonts(folder):
    """Only this session includes this file. Never change the account's font directories."""
    from xml.sax.saxutils import escape
    target = os.getenv('LUMEN_FOLIO_CONFIG')
    if not target or target != os.getenv('FONTCONFIG_FILE'):
        if folder:
            raise FontError('This session uses a different font configuration. Choose a names-only Folio.')
        return
    from appearance import _atomic_write_bytes
    directory = f'<dir>{escape(str(folder))}</dir>' if folder else ''
    xml = f'<fontconfig><include>fonts.conf</include>{directory}</fontconfig>\n'
    _atomic_write_bytes(Path(target), xml.encode(), '.folio-fonts-')
    import ctypes
    ctypes.CDLL('libfontconfig.so.1').FcInitReinitialize()
    from gi.repository import PangoCairo
    PangoCairo.FontMap.get_default().changed()


def _manifest(data):
    try:
        return _validate(json.loads(data.decode('utf-8')))
    except (RecursionError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError('The Folio description could not be read.') from exc


def _members(pack):
    return [pack[mode]['wallpaper'] for mode in SCHEMES if pack[mode]['wallpaper'] not in WALLPAPERS]


def _unpack(path):
    data = _read(path, MAX_ARCHIVE)
    # Bound central directory processing before zipfile allocates one object per entry.
    end = data[-22:]
    if (end[:4] != b'PK\x05\x06' or end[-2:] != b'\0\0'
            or int.from_bytes(end[12:16], 'little') > 4096 or data[-42:-38] == b'PK\x06\x07'):
        raise ValueError('This file is not a Folio.')
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            for info in archive.infolist():
                limit = (MAX_MANIFEST if info.filename == 'manifest.json' else MAX_TERMS if info.filename == TERMS
                         else MAX_FONT if info.filename.startswith('fonts/') else MAX_IMAGE)
                if (not 0 < info.file_size <= limit or info.orig_filename != info.filename
                        or info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
                        or info.flag_bits & 1 or stat.S_ISLNK(info.external_attr >> 16)):
                    raise ValueError('This Folio contains an unsupported file.')
            pack = _manifest(archive.read('manifest.json'))
            names = _members(pack)
            fonts = _font_names(pack)
            extras = [TERMS, *fonts] if fonts else []
            if sorted(archive.namelist()) != sorted(['manifest.json', *names, *extras]):
                raise ValueError('The files do not match the Folio description.')
            files = {}
            if fonts:
                if sum(archive.getinfo(n).file_size for n in fonts) > MAX_IMAGE:
                    raise FontError('Included fonts exceed 32 MiB.')
                files.update(_font_files(pack, [archive.read(n) for n in fonts], archive.read(TERMS)))
            files.update({name: _png(archive.read(name)) for name in names})
            return pack, files
    except (KeyError, zipfile.BadZipFile, RuntimeError, zlib.error, EOFError) as exc:
        raise ValueError('This Folio could not be opened.') from exc


def _encoded(pack):
    # Preserve the content IDs of existing version 1 documents on reimport.
    manifest = pack.copy()
    for mode in SCHEMES:
        style = manifest[mode] = pack[mode].copy()
        defaults = dict(STUDIO_DEFAULTS, treatment='tinted' if style['tinted'] else 'plain')
        for key, default in defaults.items():
            if style[key] == default:
                del style[key]
    return json.dumps(manifest, sort_keys=True, ensure_ascii=False, separators=(',', ':')).encode()


def _resolve(pack, folder):
    for mode in SCHEMES:
        art = pack[mode]['wallpaper']
        if art not in WALLPAPERS:
            picture = folder / art
            if not picture.is_file():
                raise ValueError('A Folio picture is missing.')
            pack[mode]['wallpaper'] = str(picture)
    return dict(pack, id=folder.name)


class Store:
    """Use an XDG data directory for a login, a private runtime directory for a preview."""

    def __init__(self, root: Path):
        self.root = Path(root).absolute()

    def get(self, id):
        for pack in _collection():
            if id == pack['id']:
                return pack
        if not isinstance(id, str) or not re.fullmatch('[0-9a-f]{64}', id):
            raise ValueError('Choose a Folio from the collection.')
        folder = self.root / id
        return _resolve(_manifest(_read(folder / 'manifest.json', MAX_MANIFEST)), folder)

    def list(self):
        packs = list(_collection())
        if self.root.is_dir():
            for entry in sorted(self.root.iterdir()):
                if re.fullmatch('[0-9a-f]{64}', entry.name):
                    try:
                        packs.append(self.get(entry.name))
                    except (ValueError, OSError):
                        continue  # A damaged document cannot hide the rest of the collection.
        return packs

    def _store(self, pack, files, expected_id=None):
        manifest = _encoded(pack)
        digest = hashlib.sha256(manifest)
        for name in sorted(files):
            digest.update(hashlib.sha256(files[name]).digest())
        key = digest.hexdigest()
        if expected_id is not None and key != expected_id:
            raise ValueError('The Folio changed. Open it again before installing.')
        folder = self.root / key
        if not folder.exists():
            self.root.mkdir(mode=0o700, parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=self.root) as temp:
                stage = Path(temp)
                (stage / 'manifest.json').write_bytes(manifest)
                for name, data in files.items():
                    (stage / name).parent.mkdir(exist_ok=True)
                    (stage / name).write_bytes(data)
                stage.rename(folder)
        return _resolve(pack, folder)

    def save(self, pack, source=None):
        """Stage a new edition. Keep the original until Settings commits the change."""
        clean = _validate(pack, local=True)
        files = {}
        if source is not None:
            original = self.get(source)
            families = {clean[m][role] for m in SCHEMES for role in ('font', 'heading', 'mono')}
            kept = [(face, name) for face, name in zip(original.get('fonts', []), _font_names(original))
                    if face['family'] in families]
            if kept:
                folder = self.root / source
                clean['fonts'] = [face for face, _ in kept]
                files.update(_font_files(clean, [_read(folder / name, MAX_FONT) for _, name in kept],
                                         _read(folder / TERMS, MAX_TERMS)))
        for mode in SCHEMES:
            art = clean[mode]['wallpaper']
            if art not in WALLPAPERS:
                name = f'artwork/{mode}.png'
                files[name] = _png(_read(art, MAX_IMAGE), local=True)
                clean[mode]['wallpaper'] = name
        return self._store(clean, files)

    def delete(self, id):
        from gi.repository import Gio, GLib
        if not isinstance(id, str) or not re.fullmatch('[0-9a-f]{64}', id):
            raise ValueError('Choose an installed Folio.')
        folder = self.root / id
        if folder.is_symlink():
            raise ValueError('The Folio changed. Open it again.')
        self.get(id)
        try:
            Gio.File.new_for_path(str(folder)).trash(None)
        except GLib.Error as exc:
            raise OSError('Could not move this Folio to Trash.') from exc

    def preview(self, path):
        return Store(self.root / '.preview')._store(*_unpack(path))

    def install(self, path, expected_id=None):
        return self._store(*_unpack(path), expected_id=expected_id)

    def font_folder(self, pack):
        if not pack.get('fonts'):
            return None
        folder = self.root / pack['id']
        names = _font_names(pack)
        if (folder / 'fonts').is_symlink() or set((folder / 'fonts').iterdir()) != {folder / n for n in names}:
            raise FontError('The installed fonts changed. Reinstall this Folio.')
        _font_files(pack, [_read(folder / n, MAX_FONT) for n in names], _read(folder / TERMS, MAX_TERMS))
        return folder / 'fonts'

    def export(self, id, path, *, fonts=None, license_path=None, confirmed=False):
        pack = self.get(id)
        path = Path(path)
        if path.suffix.lower() != '.lumenfolio':
            raise ValueError('Save the file with the .lumenfolio extension.')
        clean = _validate(pack, local=True)
        extras = {}
        if fonts or license_path or confirmed:
            if confirmed is not True or not isinstance(fonts, list) or not 1 <= len(fonts) <= MAX_FONTS or not license_path:
                raise FontError('Confirm permission and choose font files and their licenses.')
            extras = _font_files(clean, [_read(f, MAX_FONT) for f in fonts], _read(license_path, MAX_TERMS))
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as target:
            temp = Path(target.name)
        try:
            with zipfile.ZipFile(temp, 'w') as archive:
                for mode in SCHEMES:
                    if clean[mode]['wallpaper'] not in WALLPAPERS:
                        name = f'artwork/{mode}.png'
                        clean[mode]['wallpaper'] = name
                        archive.writestr(name, _png(_read(self.root / id / name, MAX_IMAGE)))
                for name, data in extras.items():
                    archive.writestr(name, data)
                archive.writestr('manifest.json', _encoded(clean))
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)

    def picture(self, path, dark_path=None, style='faithful'):
        if style not in PALETTE_STYLES:
            raise ValueError('Choose a palette treatment.')
        light = str(Path(path).absolute())
        dark = light if dark_path is None else str(Path(dark_path).absolute())
        sources = _palette_sources((light, dark))
        return {mode: _variant(art, **_palette(mode, style, *sources[art]))
                for mode, art in zip(SCHEMES, (light, dark))}

    def palettes(self, pack):
        """Offer palette edits to the current draft without writing to the collection."""
        artwork = [pack[mode]['wallpaper'] for mode in SCHEMES]
        sources = _palette_sources(artwork)
        choices = []
        for style in PALETTE_STYLES:
            choice = deepcopy(pack)
            for mode, art in zip(SCHEMES, artwork):
                choice[mode].update(_palette(mode, style, *sources[art]))
            choices.append(choice)
        return choices


def _palette_sources(artwork):
    return {art: _sample_colors(art) for art in dict.fromkeys(artwork)}


def _sample_colors(art):
    from PIL import Image

    if art in WALLPAPERS:
        from art import wallpaper
        data = io.BytesIO()
        wallpaper(96, 60, art).write_to_png(data)
        image = _decode(data.getvalue())
    else:
        image = _decode(_read(art, MAX_IMAGE), local=True)
    image.thumbnail((96, 96))
    swatches = image.quantize(colors=12, dither=Image.Dither.NONE).convert('RGB').getcolors()
    # Favor broad areas of useful color and discount near-black and near-white.
    points = []
    for count, rgb in swatches:
        light, chroma, hue = _oklch(rgb)
        points.append((math.sqrt(count) * chroma * light * (1 - light), chroma, hue, count))
    _, chroma, hue, _ = max(points)
    if chroma < .008:
        return (0, 0), (0, 0)
    # A second hue needs enough presence in the image and actual hue separation.
    min_area = image.width * image.height * .03
    secondary = max(((score, c, h) for score, c, h, count in points if count >= min_area
                     and c >= .035 and abs(math.remainder(h - hue, math.tau)) >= math.pi / 6),
                    default=None)
    accent = secondary[1:] if secondary else (chroma, hue + math.pi / 6)
    return (chroma, hue), accent


def _palette(mode, style, dominant, alternate):
    chroma, hue = dominant
    dark = mode == 'dark'
    c = min(.16, chroma)
    if style == 'faithful':
        accent_l, paper_l, ink_l = (.81, .225, .965) if dark else (.49, .965, .22)
        accent_c, paper_c, ink_c = c, c / (6 if dark else 8), c / (8 if dark else 4)
        accent_h = hue
    elif style == 'soft':
        accent_l, paper_l, ink_l = (.74, .27, .91) if dark else (.51, .945, .29)
        accent_c, paper_c, ink_c = min(.065, c * .5), c / 11, c / 10
        accent_h = hue
    elif style == 'expressive':
        accent_l, paper_l, ink_l = (.83, .25, .965) if dark else (.47, .96, .24)
        alt_c, accent_h = alternate
        accent_c, paper_c, ink_c = min(.21, alt_c * 1.4), c / 3.5, c / 2.5
    else:  # Contrast keeps the field nearly neutral and gives type the widest tonal range.
        accent_l, paper_l, ink_l = (.88, .155, .99) if dark else (.41, .99, .145)
        accent_c, paper_c, ink_c = min(.14, c), c / 24, c / 32
        accent_h = hue
    return dict(accent=_hex(accent_l, accent_c, accent_h), surface=_hex(paper_l, paper_c, hue),
                ink=_hex(ink_l, ink_c, hue))


# Oklab matrices by Björn Ottosson. Keep the sampled hue while changing lightness.
def _oklch(rgb):
    r, g, b = (v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4
               for v in (channel / 255 for channel in rgb))
    l = (.4122214708*r + .5363325363*g + .0514459929*b) ** (1/3)
    m = (.2119034982*r + .6806995451*g + .1073969566*b) ** (1/3)
    s = (.0883024619*r + .2817188376*g + .6299787005*b) ** (1/3)
    a = 1.9779984951*l - 2.428592205*m + .4505937099*s
    b = .0259040371*l + .7827717662*m - .808675766*s
    return .2104542553*l + .793617785*m - .0040720468*s, math.hypot(a, b), math.atan2(b, a)


def _hex(light, chroma, hue):
    a, b = chroma * math.cos(hue), chroma * math.sin(hue)
    l = (light + .3963377774*a + .2158037573*b) ** 3
    m = (light - .1055613458*a - .0638541728*b) ** 3
    s = (light - .0894841775*a - 1.291485548*b) ** 3
    rgb = (4.0767416621*l - 3.3077115913*m + .2309699292*s,
           -1.2684380046*l + 2.6097574011*m - .3413193965*s,
           -.0041960863*l - .7034186147*m + 1.707614701*s)
    if chroma > .001 and (min(rgb) < 0 or max(rgb) > 1):
        return _hex(light, chroma * .9, hue)
    encoded = (12.92*v if v <= .0031308 else 1.055*v ** (1/2.4) - .055 for v in rgb)
    return '#' + ''.join(f'{round(255 * max(0, min(v, 1))):02X}' for v in encoded)
