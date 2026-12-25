# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline photo text for Camera, and its helpers for `lumen-mcp`.

- Photos are read once through a checked descriptor. Tesseract and ZBar only see a
  private copy, so nothing is ever written beside an original or onto a card.
- Listing reads image headers, never full bitmaps, and never reports GPS data.
- There is no webcam operation here. Requests that name one are refused.
- `LumenCamera` runs this file as a child process:
    camera_mcp.py --extract-json PHOTO    print recognized text and codes
    camera_mcp.py --ask-assistant PHOTO   also leave an unsent draft in Assistant
  Its only socket is the local one that Assistant listens on.
"""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import heapq
import io
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import socket
import stat
import sys
import tempfile
import time

TIER_READ = 'read'
TIER_DRAFT = 'draft'

CAMERA_BUS = 'org.lumenstep.camera'
WEBCAM_REFUSAL = 'Webcam hardware cannot be controlled via MCP.'

MAX_PHOTO_BYTES = 25 * 1024 * 1024
MAX_PHOTO_PIXELS = 120_000_000
MAX_SCAN_SIDE = 4096
MAX_STAGED_SIDE = 2048
MAX_TEXT_CHARS = 65536
MAX_FOLDERS = 2000
MAX_FILES = 20_000
MAX_METADATA_READS = 400
MAX_LISTED = 100

_FORMATS = {'.png': 'PNG', '.jpg': 'JPEG', '.jpeg': 'JPEG', '.webp': 'WEBP', '.tif': 'TIFF', '.tiff': 'TIFF'}
# AppKit has no WebP decoder here, so Camera can read these but not show them.
_CAMERA_SUFFIXES = frozenset(_FORMATS) - {'.webp'}
_EXIF_CAPTION, _EXIF_MODEL, _EXIF_ORIENTATION = 0x010E, 0x0110, 0x0112
_EXIF_DATE, _EXIF_IFD, _EXIF_ORIGINAL_DATE = 0x0132, 0x8769, 0x9003


# ============================================================================
# Reading one photo
# ============================================================================

def _read_photo(path, home_dir: Path | None) -> tuple[Path, bytes]:
    """Return the absolute path and bytes of a photo that the person owns."""
    from recall import is_credential_path

    target = Path(os.path.abspath(Path(path).expanduser()))
    home = home_dir or Path.home()
    if is_credential_path(target, home) or is_credential_path(target.resolve(), home):
        raise PermissionError('Access to credential and key directories is blocked.')
    if target.suffix.lower() not in _FORMATS:
        raise ValueError('Choose a PNG, JPEG, WebP or TIFF photo.')
    if target.is_symlink():
        raise ValueError(f'{target.name} is a link. Open the original photo.')
    # O_NOFOLLOW settles the race that the friendlier check above leaves open.
    fd = os.open(target, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f'{target.name} is not a regular file.')
        if info.st_uid != os.getuid():
            raise PermissionError(f'{target.name} belongs to another user.')
        if info.st_size > MAX_PHOTO_BYTES:
            raise ValueError(f'{target.name} is larger than 25 MB.')
        data = handle.read(MAX_PHOTO_BYTES + 1)
    if len(data) > MAX_PHOTO_BYTES:
        raise ValueError(f'{target.name} is larger than 25 MB.')
    return target, data


def _upright_size(image) -> tuple[int, int]:
    width, height = image.size
    turned = image.getexif().get(_EXIF_ORIENTATION) in (5, 6, 7, 8)
    return (height, width) if turned else (width, height)


def _decode(name: str, data: bytes, side: int):
    """Decode upright RGB on white, no larger than `side`. Return it with the full size."""
    from PIL import Image, ImageOps

    try:
        image = Image.open(io.BytesIO(data), formats=sorted(set(_FORMATS.values())))
        if image.size[0] * image.size[1] > MAX_PHOTO_PIXELS:
            raise ValueError(f'{name} has too many pixels to read.')
        size = _upright_size(image)
        image.draft('RGB', (side, side))  # JPEG only: decode at a reduced scale
        image = ImageOps.exif_transpose(image)
        image.thumbnail((side, side))
        if image.has_transparency_data:
            image = image.convert('RGBA')
            page = Image.new('RGB', image.size, 'white')
            page.paste(image, mask=image.getchannel('A'))
            image = page
        return image.convert('RGB'), size
    except (OSError, SyntaxError, Image.DecompressionBombError) as error:
        raise ValueError(f'{name} is damaged or is not a photo.') from error


def _save_private_png(image, path: Path, **options) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    with os.fdopen(fd, 'wb') as handle:
        image.save(handle, format='PNG', **options)


def _fixture() -> dict | None:
    """Fixed results for tests: a JSON file with `text` and `codes`, or plain text."""
    path = os.environ.get('LUMEN_CAMERA_OCR_FIXTURE')
    if path:
        found = json.loads(Path(path).read_text(encoding='utf-8'))
        return {'text': str(found.get('text') or ''), 'codes': list(found.get('codes') or ())}
    text = os.environ.get('LUMEN_CAMERA_OCR_TEST_TEXT')
    return {'text': text, 'codes': []} if text is not None else None


def _recognize(image) -> dict:
    found = _fixture()
    if found is not None:
        return {**found, 'ocr_available': True}
    readable = bool(shutil.which('tesseract'))
    if not readable and not shutil.which('zbarimg'):
        raise RuntimeError('Text recognition needs the tesseract-ocr and zbar-tools packages.')
    from capture import extract_barcodes, extract_ocr_text

    # The capture helpers put working files beside their input, so give them a private folder.
    with tempfile.TemporaryDirectory(prefix='lumen-camera-') as folder:
        copy = Path(folder) / 'photo.png'
        _save_private_png(image, copy, compress_level=1)
        return {'text': extract_ocr_text(copy), 'codes': extract_barcodes(copy), 'ocr_available': readable}


def _extract(path, home_dir: Path | None) -> tuple[dict, bytes]:
    target, data = _read_photo(path, home_dir)
    image, (width, height) = _decode(target.name, data, MAX_SCAN_SIDE)
    found = _recognize(image)
    text = found['text']
    return {
        'ok': True, 'path': str(target), 'width': width, 'height': height,
        'text': text[:MAX_TEXT_CHARS], 'truncated': len(text) > MAX_TEXT_CHARS,
        'codes': found['codes'], 'ocr_available': found['ocr_available'],
    }, data


def extract_photo_text_and_codes(path: Path, *, home_dir: Path | None = None) -> dict:
    """Read text, QR codes and barcodes from one local photo without any network access."""
    return _extract(path, home_dir)[0]


# ============================================================================
# Handing a photo to Assistant
# ============================================================================

def _assistant_stage_root(home_dir: Path) -> Path:
    """Folders where the broker removes a staged image once its draft is discarded."""
    if os.environ.get('LUMEN_PERSONAL'):
        return home_dir / 'LumenStep/Assistant'
    return _runtime_dir() / 'lumen-assistant-preview'


def _runtime_dir() -> Path:
    return Path(os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
                or f'/tmp/lumen-runtime-{os.getuid()}')


def _send_to_assistant(message: dict) -> None:
    override = os.environ.get('LUMEN_ASSISTANT_SOCKET')
    path = Path(override) if override else _runtime_dir() / 'lumen-assistant.sock'
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
            peer.settimeout(5)
            peer.connect(str(path))
            peer.sendall((json.dumps(message, ensure_ascii=False) + '\n').encode('utf-8', 'replace'))
            peer.shutdown(socket.SHUT_WR)
            try:  # The broker writes its state first. Closing early would drop the request.
                while peer.recv(65536):
                    pass
            except TimeoutError:
                pass
    except OSError as error:
        raise RuntimeError('Assistant is not running. Open it and try again.') from error


def stage_photo_in_assistant(path: Path, *, home_dir: Path | None = None) -> dict:
    """Leave a private copy and its recognized text in Assistant as an unsent draft.

    The copy is a fresh PNG, so the original's location and camera metadata stay behind.
    """
    home = home_dir or Path.home()
    result, data = _extract(path, home)
    name = Path(result['path']).name
    image, _ = _decode(name, data, MAX_STAGED_SIDE)
    token = secrets.token_hex(6)
    root = _assistant_stage_root(home)
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    # The broker shares the image's folder with the thread, so it must hold nothing else.
    folder = root / f'camera-{token}'
    folder.mkdir(mode=0o700)
    staged = folder / f'inspect-{token}.png'
    try:
        _save_private_png(image, staged)
        text = '\n\n'.join(filter(None, (
            result['text'], '\n'.join(f"{c['type']}: {c['data']}" for c in result['codes']))))
        _send_to_assistant({
            'op': 'stage_attachment', 'new_thread': True, 'auto_send': False,
            'prompt': f'Describe “{name}” and pull out any dates, names and action items.',
            'attachment': {
                'id': f'att-{token}', 'kind': 'image', 'title': name, 'image_path': str(staged),
                'width': image.width, 'height': image.height,
                'size_bytes': staged.stat().st_size, 'text': text, 'sha256': hashlib.sha256(staged.read_bytes()).hexdigest(),
            },
        })
    except BaseException:
        shutil.rmtree(folder, ignore_errors=True)
        raise
    return {**result, 'staged': True}


# ============================================================================
# Listing the photo library
# ============================================================================

def _library_roots(home_dir: Path) -> list[Path]:
    configured = [os.environ.get(key) for key in ('LUMEN_CAMERA_LIBRARY_DIR', 'LUMEN_CAMERA_SOURCE')]
    folders = [Path(p).expanduser() for p in configured if p]
    folders += [home_dir / 'Pictures', home_dir / 'LumenStep/Pictures']
    roots: list[Path] = []
    for folder in folders:
        folder = folder.resolve()
        if folder.is_dir() and not any(folder == root or root in folder.parents for root in roots):
            roots.append(folder)
    return roots


def _within(path: Path, roots: list[Path]) -> bool:
    return any(path == root or root in path.parents for root in roots)


def _find_photos(roots: list[Path], allowed: list[Path] | None, home_dir: Path):
    """Yield (modified, path, size) for photos in visible folders. Links are never followed."""
    from recall import is_credential_path

    folders = files = 0
    seen: set[str] = set()
    for root in roots:
        for folder, names, entries in os.walk(root, followlinks=False):
            folders += 1
            here = Path(folder)
            if folder in seen or folders > MAX_FOLDERS or is_credential_path(here, home_dir):
                names.clear()
                continue
            seen.add(folder)
            names[:] = sorted(n for n in names if not n.startswith('.'))
            if allowed is not None and not _within(here, allowed):
                continue  # an allowed folder may still sit further down
            for entry in entries:
                if entry.startswith('.') or Path(entry).suffix.lower() not in _FORMATS:
                    continue
                files += 1
                if files > MAX_FILES:
                    return
                path = here / entry
                try:
                    info = path.lstat()
                except OSError:
                    continue
                if stat.S_ISREG(info.st_mode):
                    yield info.st_mtime, str(path), info.st_size


def _text(value) -> str:
    return ' '.join(str(value or '').replace('\x00', ' ').split())[:200]


def _photo_row(path: Path, size: int, modified: float) -> dict:
    """Describe a photo from its header. Pillow decodes no pixels until they are asked for."""
    from PIL import Image

    row = {'name': path.name, 'path': str(path), 'width': 0, 'height': 0, 'size_bytes': size,
           'modified': datetime.fromtimestamp(modified).strftime('%Y-%m-%d %H:%M'),
           'date': '', 'camera_model': '', 'caption': ''}
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
        with os.fdopen(fd, 'rb') as handle, Image.open(handle, formats=sorted(set(_FORMATS.values()))) as image:
            row['width'], row['height'] = _upright_size(image)
            exif = image.getexif()
            taken = _text(exif.get_ifd(_EXIF_IFD).get(_EXIF_ORIGINAL_DATE) or exif.get(_EXIF_DATE))
            if re.match(r'\d{4}:\d\d:\d\d \d\d:\d\d', taken):
                row['date'] = taken[:10].replace(':', '-') + taken[10:16]
            row['camera_model'] = _text(exif.get(_EXIF_MODEL))
            row['caption'] = _text(exif.get(_EXIF_CAPTION))
    except Exception:  # A damaged header still leaves a file worth naming.
        pass
    return row


def list_library_photos(home_dir: Path, *, query: str = '', limit: int = 25,
                        allowed_roots: list[Path] | None = None, full_access: bool = False) -> list[dict]:
    """Return the newest matching photos. Safe Mode passes `allowed_roots` to stay inside them."""
    limit = max(1, min(MAX_LISTED, int(limit)))
    home_dir = Path(home_dir)
    roots, allowed = _library_roots(home_dir), None
    if allowed_roots is not None and not full_access:
        allowed = [Path(root).expanduser().resolve() for root in allowed_roots]
    found = heapq.nlargest(MAX_FILES, _find_photos(roots, allowed, home_dir))
    words = str(query or '').casefold().split()
    rows, reads = [], 0
    for modified, path, size in found:
        photo = Path(path)
        root = next(r for r in roots if r in photo.parents)
        named = ' '.join((*photo.relative_to(root).parts, time.strftime('%Y-%m-%d', time.localtime(modified))))
        by_name = all(word in named.casefold() for word in words)
        if not by_name:
            if reads == MAX_METADATA_READS:
                continue
            reads += 1
        row = _photo_row(photo, size, modified)
        if not by_name:
            described = ' '.join((named, row['date'], row['camera_model'], row['caption'])).casefold()
            if not all(word in described for word in words):
                continue
        rows.append(row)
        if len(rows) == limit:
            break
    return rows


# ============================================================================
# Desktop MCP tools
# ============================================================================

def _schema(properties: dict | None = None, required: list[str] | None = None) -> dict:
    return {'type': 'object', 'properties': properties or {}, 'required': required or [],
            'additionalProperties': False}


CAMERA_MCP_TOOLS: list[dict] = [
    {
        'name': 'camera_get_active_window',
        'tier': TIER_READ,
        'description': 'Inspect the open Camera window: view mode, photo source, photo and selection counts, and the '
                       'focused photo with its size, date, camera and any text already read from it. Never sees the webcam.',
        'inputSchema': _schema(),
    },
    {
        'name': 'camera_list_photos',
        'tier': TIER_READ,
        'description': 'List photos in the Pictures library, newest first, with size, date taken, camera and caption. '
                       'Works when Camera is closed. Location data is left out.',
        'inputSchema': _schema({
            'query': {'type': 'string', 'description': 'Words from the file name, folder, date, camera or caption.'},
            'limit': {'type': 'integer', 'description': f'Maximum photos to return, 1 to {MAX_LISTED} (default 25).'},
        }),
    },
    {
        'name': 'camera_extract_text',
        'tier': TIER_READ,
        'description': 'Read text, QR codes and barcodes from a local PNG, JPEG, WebP or TIFF photo on this computer. '
                       'Up to 25 MB. Without a path, reads the photo focused in Camera.',
        'inputSchema': _schema({
            'path': {'type': 'string', 'description': 'Photo path inside allowed folders.'},
        }),
    },
    {
        'name': 'camera_open_photo',
        'tier': TIER_DRAFT,
        'description': 'Show one saved photo in Camera at full size. Give a path, or a name or words to find it by. '
                       'Cannot open, use or stop the webcam.',
        'inputSchema': _schema({
            'path': {'type': 'string', 'description': 'Photo path inside allowed folders.'},
            'name': {'type': 'string', 'description': 'Exact file name, such as IMG_0412.JPG.'},
            'query': {'type': 'string', 'description': 'Words from the file name, folder, date, camera or caption.'},
        }),
    },
]


def _asks_for_webcam(args: dict) -> bool:
    """Catch webcam requests hidden in extra arguments as well as device paths."""
    if any(re.search(r'web_?cam|capture|record|frame', str(key), re.I) for key in args):
        return True
    if str(args.get('path') or '').startswith('/dev/'):
        return True
    return any(str(args.get(key) or '').strip().casefold() == 'webcam'
               for key in ('mode', 'view_mode', 'view', 'action', 'operation', 'source', 'name', 'query'))


def _openable(path: Path) -> bool:
    return path.suffix.lower() in _CAMERA_SUFFIXES and path.is_file() and not path.is_symlink()


def _show_in_camera(path: Path, *, perform, launch, running: bool) -> dict:
    if not _openable(path):
        return {'ok': False, 'error': f'Camera cannot open {path.name}.'}
    if running:
        result = perform(CAMERA_BUS, 'open_photo', {'path': str(path)})
        if not isinstance(result, dict):
            return {'ok': False, 'error': 'Camera did not respond. Try again.'}
        return {**result, 'path': str(path), 'name': path.name}
    launch(['-SelectPhoto', str(path)])
    return {'ok': True, 'path': str(path), 'name': path.name, 'launched': True}


def _open_photo(args: dict, *, find, check_path, context, perform, launch) -> dict:
    if _asks_for_webcam(args):
        return {'ok': False, 'error': WEBCAM_REFUSAL}
    path, name, query = (str(args.get(key) or '').strip() for key in ('path', 'name', 'query'))
    running = context is not None
    if path:
        return _show_in_camera(check_path(path), perform=perform, launch=launch, running=running)
    if not name and not query:
        raise ValueError('Give a path, a name or words to search for.')
    if running:  # The photo may be on a card or in a folder that only Camera has open.
        result = perform(CAMERA_BUS, 'open_photo', {'name': name, 'query': query})
        if not isinstance(result, dict):
            return {'ok': False, 'error': 'Camera did not respond. Try again.'}
        if not result.get('not_found'):
            return result
    rows = [row for row in find(name or query) if _openable(Path(row['path']))]
    if name:
        rows = [row for row in rows if name.casefold() in (row['name'].casefold(), Path(row['name']).stem.casefold())]
    if not rows:
        return {'ok': False, 'error': f'No photo matches “{name or query}”.'}
    return _show_in_camera(Path(rows[0]['path']), perform=perform, launch=launch, running=running)


def dispatch_camera_mcp_tool(name: str, args: dict | None, *, home_dir: Path, check_path, get_context, perform, launch,
                             full_access: bool = False, allowed_roots: list[Path] | None = None,
                             is_locked=lambda: False) -> dict:
    """Run one Camera tool.

    `check_path(path)` applies the caller's Safe Mode rules and returns a `Path`.
    `get_context(bus)` and `perform(bus, operation, args)` reach the live app and
    return None when it is not running. `launch(argv)` starts Camera.
    """
    if is_locked():
        raise PermissionError('Session is locked.')
    args = dict(args or {})
    if name == 'camera_get_active_window':
        return get_context(CAMERA_BUS) or {'running': False}
    if name == 'camera_list_photos':
        limit = args.get('limit')
        rows = list_library_photos(home_dir, query=args.get('query') or '', limit=25 if limit is None else limit,
                                   allowed_roots=allowed_roots, full_access=full_access)
        return {'ok': True, 'count': len(rows), 'photos': rows}
    if name == 'camera_extract_text':
        path = args.get('path')
        if not path:
            focused = (get_context(CAMERA_BUS) or {}).get('focused_photo') or {}
            path = focused.get('path')
        if not path:
            raise ValueError('Give a photo path, or select a photo in Camera first.')
        return extract_photo_text_and_codes(check_path(path), home_dir=home_dir)
    if name == 'camera_open_photo':
        return _open_photo(
            args, check_path=check_path, context=get_context(CAMERA_BUS), perform=perform, launch=launch,
            find=lambda words: list_library_photos(home_dir, query=words, limit=MAX_LISTED,
                                                   allowed_roots=allowed_roots, full_access=full_access))
    raise ValueError(f'Unknown Camera tool: {name}')


def _outcome(path: str, query: str = '') -> dict:
    name = Path(path).name
    return {'label': f'Open {name} in Camera', 'action': 'open_camera', 'app': 'Camera',
            'path': path, 'query': query or name, 'icon': 'document'}


def outcomes_for_camera_mcp_tool(name: str, args: dict | None, result: dict) -> list[dict]:
    """One-click follow-ups for a finished call. Only offer photos that Camera can show."""
    if not isinstance(result, dict) or result.get('ok') is False:
        return []
    query = str((args or {}).get('query') or '').strip()
    paths: list[str] = []
    if name in ('camera_extract_text', 'camera_open_photo'):
        paths = [str(result.get('path') or '')]
    elif name == 'camera_list_photos' and query:
        paths = [str(row.get('path') or '') for row in result.get('photos') or ()]
    return [_outcome(path, query) for path in paths if path and Path(path).suffix.lower() in _CAMERA_SUFFIXES][:3]


def activate_camera_outcome(outcome: dict, *, get_context, perform, launch, is_locked=lambda: False) -> dict:
    """Open the photo behind an `open_camera` chip that the person clicked."""
    if is_locked():
        raise RuntimeError('Session is locked.')
    if not isinstance(outcome, dict) or outcome.get('action') != 'open_camera':
        return {'ok': False, 'error': 'Invalid outcome action.'}
    if _asks_for_webcam(outcome):
        return {'ok': False, 'error': WEBCAM_REFUSAL}
    path = Path(str(outcome.get('path') or ''))
    if not path.is_absolute() or not path.is_file():
        return {'ok': False, 'error': f"{path.name or 'The photo'} is no longer at that location."}
    result = _show_in_camera(path, perform=perform, launch=launch, running=get_context(CAMERA_BUS) is not None)
    return {**result, 'action': 'open_camera'}


# ============================================================================
# Child process for LumenCamera
# ============================================================================

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description='Read text and codes from a photo on this computer.')
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument('--extract-json', metavar='PHOTO')
    action.add_argument('--ask-assistant', metavar='PHOTO')
    options = parser.parse_args(argv)
    # Camera cancels with SIGTERM. Unwinding stops the recognizer and removes the private copy.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        if options.ask_assistant:
            result = stage_photo_in_assistant(Path(options.ask_assistant))
        else:
            result = extract_photo_text_and_codes(Path(options.extract_json))
    except FileNotFoundError:
        result = {'ok': False, 'error': 'The photo is no longer there. Rescan the source.'}
    except (OSError, RuntimeError, ValueError) as error:
        result = {'ok': False, 'error': str(error)}
    print(json.dumps(result))
    return 0 if result['ok'] else 1


if __name__ == '__main__':
    sys.exit(main())
