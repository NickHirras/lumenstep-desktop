# SPDX-License-Identifier: GPL-2.0-or-later
"""User-selected local context. Review text or an explicitly selected image."""
from contextlib import contextmanager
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

SOURCE_SUFFIXES = frozenset('''
    .py .pyi .c .h .m .mm .cc .cpp .hpp .cs .java .go .rs .swift .kt .rb .php .lua
    .sh .bash .zsh .js .mjs .jsx .ts .tsx .css .html .xml .sql .json .yaml .yml .toml
    .diff .patch
'''.split())
_TEXT = SOURCE_SUFFIXES | {'.txt', '.md', '.markdown', '.rst', '.csv', '.tsv', '.log'}
_IMAGES = {'.png': 'PNG', '.jpg': 'JPEG', '.jpeg': 'JPEG'}
_TITLES = {'ocr': 'Image text (local OCR)', 'text': 'UTF-8 document'}
_TEXT_LIMIT = 8192
_PREVIEW_LIMIT = 128 * 1024
_CHANGED = 'Attachment changed. Remove it and review the file again.'
_UNAVAILABLE = 'Choose a readable regular file without links.'
_INVALID = 'Choose a UTF-8 text document or a PNG or JPEG image.'


def previewable(path):
    """Check format only. Opening a file still requires the usual safety and size checks."""
    return Path(path).suffix.lower() == '.pdf' or attachable(path)


def attachable(path):
    """A local preview alone never makes a new format eligible for chat."""
    ext = Path(path).suffix.lower()
    return ext in _TEXT or ext in _IMAGES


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
                and attachable(value)):
            return value
    except ValueError:
        pass
    return None


_PRIVATE_NAME = re.compile(
    r'credential|password|passwd|secret|oauth|cookie|(?:^|[._-])(?:token|auth|api[_-]?key)(?:[._-]|$)'
    r'|^id_(?:rsa|ecdsa|ed25519|dsa)|^(?:keyrings|shadow|gshadow|lumenstep-(?:assistant|mcp)\.json)$'
    r'|\.(?:key|pem|p12|pfx|kdbx|env|jks|gpg)$', re.I)


def safe_path(path):
    """Cheap name check for listings. The reader separately pins and validates the file."""
    from terminal_mcp import redact_terminal_scrollback

    path = Path(path)
    if path.anchor != '/' or not str(path).isprintable():
        return False
    if len(path.parts) > 1 and path.parts[1] in ('dev', 'proc', 'sys', 'run'):
        return False
    if any(part.startswith('.') or _PRIVATE_NAME.search(part) for part in path.parts):
        return False
    return redact_terminal_scrollback(str(path)) == str(path)


@contextmanager
def _pinned(path):
    """Check each component without ever opening a pipe, device or link for data."""
    from console_storage import file_parent
    from terminal_mcp import is_credential_path

    try:
        if not safe_path(path) or is_credential_path(path, Path.home()):
            raise ValueError('Choose a visible file outside private or credential folders.')
        with file_parent(path) as (folder, _):
            fd = os.open(path.name, os.O_PATH | os.O_NOFOLLOW, dir_fd=folder)
            try:
                info = os.fstat(fd)
                if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                    raise ValueError(_UNAVAILABLE)
                yield fd, info
            finally:
                os.close(fd)
    except (OSError, RuntimeError):
        raise ValueError(_UNAVAILABLE) from None


def file_identity(info):
    return info.st_dev, info.st_ino, info.st_ctime_ns, info.st_size, info.st_mtime_ns


def check_identity(path, identity):
    with _pinned(path) as (_, info):
        if file_identity(info) != identity:
            raise ValueError('File changed. Preview it again.')


def _read(path, *, preview=False, expected=None):
    ext = path.suffix.lower()
    if ext in _IMAGES or (preview and ext == '.pdf'):
        from capture import INSPECT_MAX_IMAGE_BYTES
        limit = INSPECT_MAX_IMAGE_BYTES
    elif ext in _TEXT:
        limit = _PREVIEW_LIMIT if preview else _TEXT_LIMIT
    else:
        raise ValueError(_INVALID)
    with _pinned(path) as (fd, info):
        identity = file_identity(info)
        if expected is not None and expected not in (identity, identity[:3]):
            raise ValueError('File changed. Preview it again.')
        if not 0 < info.st_size <= limit:
            if ext == '.pdf':
                raise ValueError('Choose a nonempty PDF up to 16 MiB.')
            size = (_PREVIEW_LIMIT if preview else _TEXT_LIMIT) // 1024
            raise ValueError(f'Choose a nonempty document up to {size} KiB or an image up to 16 MiB.')
        with open(f'/proc/self/fd/{fd}', 'rb') as source:
            raw = source.read(limit + 1)
        if len(raw) != info.st_size or identity != file_identity(os.fstat(fd)):
            raise ValueError('File changed. Review it again.')
        return raw, identity


def _image(raw, ext):
    from PIL import Image
    from capture import SCROLL_MAX_HEIGHT, SCROLL_MAX_PIXELS
    from console_preview_worker import still

    try:
        clean, _ = still(raw, _IMAGES[ext], SCROLL_MAX_HEIGHT, SCROLL_MAX_PIXELS)
        output = BytesIO()
        clean.save(output, 'JPEG', quality=90)
        from console_image import MAX_BYTES
        if output.tell() > MAX_BYTES:
            raise ValueError('Use a smaller image or crop.')
        from console_image_view import thumbnail
        pixels = output.getvalue()
        return dict(kind='image', title=f'Image · {clean.width}×{clean.height} JPEG',
                    size=len(pixels), pixels=pixels, preview=thumbnail(pixels))
    except (OSError, SyntaxError, Image.DecompressionBombError):
        raise ValueError('Cannot read this image. Choose a valid PNG or JPEG.') from None


def _ocr(raw, ext):
    from PIL import Image
    from capture import extract_ocr_text, SCROLL_MAX_HEIGHT, SCROLL_MAX_PIXELS
    from console_preview_worker import validate_image

    try:
        with Image.open(BytesIO(raw), formats=[_IMAGES[ext]]) as image:
            # OCR adds a border. Limit both dimensions for very thin inputs.
            validate_image(image, SCROLL_MAX_HEIGHT, SCROLL_MAX_PIXELS)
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


def _document(raw):
    from terminal_mcp import redact_terminal_scrollback

    try:
        text = raw.decode('utf-8-sig').replace('\r\n', '\n').replace('\r', '\n')
    except UnicodeDecodeError:
        raise ValueError(_INVALID) from None
    if not all(c.isprintable() or c in '\n\t' for c in text):
        raise ValueError('Choose text without hidden or control characters.')
    if redact_terminal_scrollback(text) != text:
        raise ValueError('This file may contain credentials. Choose another file.')
    return text.expandtabs(4)


def preview(path, *, number=1, expected=None):
    """Return local display data only. Sending still requires a fresh attachment review."""
    raw, identity = _read(path, preview=True, expected=expected)
    ext = path.suffix.lower()
    if ext in _IMAGES or ext == '.pdf':
        from console_preview_worker import render
        fmt = _IMAGES.get(ext, 'PDF')
        image, original, count, text = render(raw, fmt, number)
        if text:
            _document(text)
        item = dict(kind='pdf' if ext == '.pdf' else 'image', format=fmt, image=image,
                    original=original, pages=count, size=len(raw))
    else:
        item = dict(kind='text', text=_document(raw), size=len(raw))
    check_identity(path, identity)
    return item, identity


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
        text = _document(raw)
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
