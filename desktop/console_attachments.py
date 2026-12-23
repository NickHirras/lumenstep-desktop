# SPDX-License-Identifier: GPL-2.0-or-later
"""User-selected local context. Review text or an explicitly selected image."""
import hashlib
from io import BytesIO
import json
import os
from pathlib import Path
import re
import shlex
import stat
import tempfile
from urllib.parse import unquote, urlsplit

from capture_cli import LIMIT

_TEXT = {'.txt', '.md', '.markdown', '.rst', '.csv', '.tsv', '.json', '.log'}
_IMAGES = {'.png': 'PNG', '.jpg': 'JPEG', '.jpeg': 'JPEG'}
_TITLES = {'ocr': 'Image text (local OCR)', 'text': 'UTF-8 document'}
_TEXT_LIMIT = 8192
_CHANGED = 'Attachment changed. Remove it and review the file again.'
_UNAVAILABLE = 'Choose a readable regular file without links.'
_INVALID = 'Choose a UTF-8 text document or a PNG or JPEG image.'


def dropped_path(text):
    """Recognize one local file reference without opening it or running a shell."""
    value = text.strip()
    if not value or not value.isprintable():
        return None
    try:
        if value.startswith(("'", '"')) or '\\' in value:
            value, = shlex.split(value)
        if value.startswith('file:'):
            uri = urlsplit(value)
            if (uri.netloc not in ('', 'localhost') or uri.query or uri.fragment
                    or re.search('%(?![0-9a-fA-F]{2})', uri.path)):
                return None
            value = unquote(uri.path, errors='strict')
        if (value.startswith(('/', '~/')) and value.isprintable()
                and Path(value).suffix.lower() in _TEXT | _IMAGES.keys()):
            return value
    except ValueError:
        pass
    return None


def _read(path):
    """Pin each component and check the file type before opening for data."""
    from lumen_mcp import is_protected_credential_path

    ext = path.suffix.lower()
    if ext in _IMAGES:
        from capture import INSPECT_MAX_IMAGE_BYTES
        limit = INSPECT_MAX_IMAGE_BYTES
    elif ext in _TEXT:
        limit = _TEXT_LIMIT
    else:
        raise ValueError(_INVALID)
    if (not path.is_absolute() or '..' in path.parts or not str(path).isprintable()
            or any(part.startswith('.') for part in path.parts)):
        raise ValueError('Choose a visible document or image outside private folders.')
    try:
        if (is_protected_credential_path(path) or path.name.lower() in (
                'auth.json', 'credentials.json', 'lumenstep-mcp.json', 'lumenstep-assistant.json')):
            raise ValueError('Cannot attach a protected file in Safe Mode.')
        fd = os.open('/', os.O_PATH | os.O_DIRECTORY)
        try:
            for part in path.parts[1:]:
                child = os.open(part, os.O_PATH | os.O_NOFOLLOW, dir_fd=fd)
                os.close(fd)
                fd = child
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                raise ValueError(_UNAVAILABLE)
            if not 0 < info.st_size <= limit:
                raise ValueError('Choose a nonempty document up to 8 KiB or an image up to 16 MiB.')
            with open(f'/proc/self/fd/{fd}', 'rb') as source:
                raw = source.read(limit + 1)
            if len(raw) != info.st_size or info.st_ctime_ns != os.fstat(fd).st_ctime_ns:
                raise ValueError(_CHANGED)
            return raw, (info.st_dev, info.st_ino, info.st_ctime_ns)
        finally:
            os.close(fd)
    except (OSError, RuntimeError):
        raise ValueError(_UNAVAILABLE) from None


def _validate_image(image):
    from capture import SCROLL_MAX_HEIGHT, SCROLL_MAX_PIXELS
    if (max(image.size) > SCROLL_MAX_HEIGHT or image.width * image.height > SCROLL_MAX_PIXELS
            or getattr(image, 'is_animated', False)):
        raise ValueError('Choose a still image up to 24 megapixels and 16,000 pixels per side.')


def _image(raw, ext):
    from PIL import Image, ImageOps

    try:
        with Image.open(BytesIO(raw), formats=[_IMAGES[ext]]) as image:
            _validate_image(image)
            image.thumbnail((1568, 1568), Image.Resampling.LANCZOS)
            rgba = ImageOps.exif_transpose(image).convert('RGBA')
        clean = Image.new('RGB', rgba.size, 'white')
        clean.paste(rgba, mask=rgba.getchannel('A'))
        output = BytesIO()
        clean.save(output, 'JPEG', quality=90)
        from console_image import MAX_BYTES
        if output.tell() > MAX_BYTES:
            raise ValueError('Use a smaller image or crop.')
        # Derive the terminal preview from the exact re-encoded bytes.
        with Image.open(BytesIO(output.getvalue())) as preview:
            preview.thumbnail((42, 18))
            preview = preview.resize((preview.width, max(1, preview.height // 2)))
            rows = []
            for y in range(preview.height):
                row = []
                for x in range(preview.width):
                    rgb = preview.getpixel((x, y))
                    r, g, b = ((0, 2, 3, 5)[v // 64] for v in rgb)
                    tone = 16 + 36*r + 6*g + b
                    shade = ' ·░▒▓█'[sum(rgb) // 128]
                    row.append((f'pixel-{tone}', shade))
                rows.append(tuple(row))
        return dict(kind='image', title=f'Image · {clean.width}×{clean.height} JPEG',
                    size=output.tell(), pixels=output.getvalue(), preview=rows)
    except (OSError, SyntaxError, Image.DecompressionBombError):
        raise ValueError('Cannot read this image. Choose a valid PNG or JPEG.') from None


def _ocr(raw, ext):
    from PIL import Image
    from capture import extract_ocr_text

    try:
        with Image.open(BytesIO(raw), formats=[_IMAGES[ext]]) as image:
            # OCR adds a border. Limit both dimensions for very thin inputs.
            _validate_image(image)
            image.verify()
        # OCR operates on the pinned bytes, never a second lookup of the source path.
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / ('image' + ext)
            source.write_bytes(raw)
            text = extract_ocr_text(source, timeout=3.0)
    except (OSError, SyntaxError, Image.DecompressionBombError):
        raise ValueError('Cannot read this image. Choose a valid PNG or JPEG.') from None
    if not text:
        raise ValueError('No text found. Try a clearer screenshot or a smaller crop.')
    return text


def _validate(text):
    if not isinstance(text, str) or not text.strip() or not all(c.isprintable() or c == '\n' for c in text):
        raise ValueError('Choose readable text without hidden or control characters.')
    if len(text.encode()) > _TEXT_LIMIT:
        raise ValueError('Use up to 8 KiB of text. Try a shorter document or smaller crop.')
    if re.search(r'<\s*/?\s*attached_context\b', text, re.I):
        raise ValueError('The document contains reserved attachment markup.')
    if re.search(r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----', text):
        raise ValueError('Cannot attach a private key in Safe Mode.')


def _token(raw, identity, item):
    if 'pixels' in item:
        item = dict(item, pixels=hashlib.sha256(item['pixels']).hexdigest())
    frozen = json.dumps([identity, item], sort_keys=True).encode()
    return hashlib.sha256(hashlib.sha256(raw).digest() + frozen).hexdigest()


def review(path, *, image=False):
    """Keep local OCR as the default for screenshots."""
    path = Path(path).expanduser().absolute()
    raw, identity = _read(path)
    ext = path.suffix.lower()
    if image:
        if ext not in _IMAGES:
            raise ValueError('Choose a PNG or JPEG, or press Tab for text.')
        item = dict(name=path.name, path=str(path), **_image(raw, ext))
        item['token'] = _token(raw, identity, item)
        return item
    if ext in _IMAGES:
        kind = 'ocr'
        text = _ocr(raw, ext)
    else:
        kind = 'text'
        try:
            text = raw.decode('utf-8-sig').replace('\r\n', '\n').replace('\r', '\n').expandtabs(4)
        except UnicodeDecodeError:
            raise ValueError(_INVALID) from None
    _validate(text)
    item = dict(name=path.name, path=str(path), size=len(raw), kind=kind, title=_TITLES[kind], text=text)
    item['token'] = _token(raw, identity, item)
    return item


def confirm(item, prompt=''):
    """Recheck identity and content, including the frozen OCR result, before sending."""
    fields = item.copy()
    token = fields.pop('token', None)
    raw, identity = _read(Path(fields['path']))
    if token != _token(raw, identity, fields):
        raise ValueError(_CHANGED)
    if fields['kind'] == 'image':
        return fields['pixels']
    payload = json.dumps([fields['kind'], fields['text']], ensure_ascii=False)
    # Leave room for the command, thread ID and review revision on the wire.
    if len(json.dumps([prompt, payload], ensure_ascii=False).encode()) + 256 > LIMIT:
        raise ValueError('Shorten the message or attachment before sending.')
    return payload


def unpack(payload):
    """Broker side. Only allow text and a fixed label. No paths or grants."""
    try:
        pair = json.loads(payload)
    except (ValueError, RecursionError):
        raise ValueError(_INVALID) from None
    if (not isinstance(pair, list) or len(pair) != 2 or not isinstance(pair[0], str)
            or pair[0] not in _TITLES):
        raise ValueError(_INVALID)
    kind, text = pair
    _validate(text)
    return dict(kind=kind, title=_TITLES[kind], text=text)
