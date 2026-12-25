# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline text recognition for scanned PDF pages in Preview, and its helpers for `lumen-mcp`.

- A PDF is read once through a checked descriptor. Poppler and Tesseract only see
  that snapshot, so the original is never written and cannot be swapped midway.
- Page bitmaps go into one private folder, one at a time, and are always removed.
- A PDF that needs a password is refused before anything is drawn. Only Preview,
  where the person has already unlocked it, can pass that password, over stdin.
- `LumenPreview` runs this file as a child process:
    preview_ocr.py --ocr-json PDF        print recognized text, with progress on stderr
    preview_ocr.py --ask-assistant PDF   leave an unsent draft in Assistant
  Its only socket is the local one that Assistant listens on.
"""
from __future__ import annotations

import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import weakref

TIER_READ = 'read'

PREVIEW_BUS = 'org.lumenstep.preview'
LOCKED_MESSAGE = 'This PDF is password-locked. Unlock it in Preview first.'

MAX_PDF_BYTES = 64 * 1024 * 1024
MAX_PAGES = 15
MAX_TEXT_BYTES = 65536
RENDER_DPI = 200
MAX_RENDER_SIDE = 3200
PROBE_SIDE = 96
INK_CONTRAST = 12
TESSERACT_TIMEOUT = 90

_LANGUAGE = re.compile(r'[a-z]{3}(\+[a-z]{3})?')


class LockedPDFError(PermissionError):
    """The PDF cannot be opened without its password."""

    def __init__(self) -> None:
        super().__init__(LOCKED_MESSAGE)


# ============================================================================
# Reading one PDF
# ============================================================================

def _runtime_dir() -> Path:
    from camera_mcp import _runtime_dir as runtime_dir

    return runtime_dir()


def is_locked() -> bool:
    """Whether the desktop session is locked."""
    return (_runtime_dir() / 'locked').exists()


def _read_owned(target: Path, limit: int, too_large: str) -> bytes:
    if target.is_symlink():
        raise ValueError(f'{target.name} is a link. Open the original file.')
    # O_NOFOLLOW settles the race that the friendlier check above leaves open.
    fd = os.open(target, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f'{target.name} is not a regular file.')
        if info.st_uid != os.getuid():
            raise PermissionError(f'{target.name} belongs to another user.')
        data = b'' if info.st_size > limit else handle.read(limit + 1)
    if info.st_size > limit or len(data) > limit:
        raise ValueError(f'{target.name} is larger than {too_large}.')
    return data


def _check_path(path, home_dir: Path | None) -> Path:
    from recall import is_credential_path

    if is_locked():
        raise PermissionError('Session is locked.')
    target = Path(os.path.abspath(Path(path).expanduser()))
    home = home_dir or Path.home()
    if is_credential_path(target, home) or is_credential_path(target.resolve(), home):
        raise PermissionError('Access to credential and key directories is blocked.')
    if target.suffix.lower() != '.pdf':
        raise ValueError(f'{target.name} is not a PDF. Its name must end in .pdf.')
    return target


def _read_pdf(path, home_dir: Path | None) -> tuple[Path, bytes]:
    """Return the absolute path and bytes of a PDF that the person owns."""
    target = _check_path(path, home_dir)
    data = _read_owned(target, MAX_PDF_BYTES, '64 MB')
    if b'%PDF-' not in data[:1024]:
        raise ValueError(f'{target.name} is damaged or is not a PDF.')
    return target, data


def _has_ink(rows, width: int, step: int) -> bool:
    """Whether a low-resolution page shows anything besides one flat color."""
    low, high = 255, 0
    for row in rows:
        used = bytes(row[:width * step])
        if step == 4:  # Cairo leaves a fourth, unused byte in each pixel.
            used = used[0::4] + used[1::4] + used[2::4]
        low, high = min(low, *used), max(high, *used)
        if high - low > INK_CONTRAST:
            return True
    return False


def _anonymous_file(data: bytes):
    """An unnamed copy of the PDF, so its path is never opened again."""
    handle = os.fdopen(os.memfd_create('lumen-preview-ocr', os.MFD_CLOEXEC), 'w+b')
    handle.write(data)
    handle.flush()
    handle.seek(0)
    return handle


class _PopplerDocument:
    """Pages read in this process through GObject Introspection."""

    def __init__(self, data: bytes, password: str | None) -> None:
        import gi
        gi.require_version('Poppler', '0.18')
        gi.require_foreign('cairo')
        from gi.repository import GLib, Poppler

        try:
            # Poppler 25.03 crashes on a wrong password in `new_from_bytes`. This call closes its descriptor itself.
            with _anonymous_file(data) as handle:
                self._document = Poppler.Document.new_from_fd(os.dup(handle.fileno()), password)
        except GLib.Error as error:
            if error.matches(Poppler.error_quark(), Poppler.Error.ENCRYPTED) or b'/Encrypt' in data:
                raise LockedPDFError() from error
            raise ValueError('The PDF is damaged and cannot be read.') from error
        self.page_count = self._document.get_n_pages()

    def text(self, number: int) -> str:
        return self._document.get_page(number - 1).get_text() or ''

    def has_content(self, number: int) -> bool:
        page = self._document.get_page(number - 1)
        if page.get_image_mapping():
            return True
        surface = self._draw(page, PROBE_SIDE, 1.0)
        data, stride = surface.get_data(), surface.get_stride()
        rows = (data[y * stride:(y + 1) * stride] for y in range(surface.get_height()))
        return _has_ink(rows, surface.get_width(), 4)

    def render(self, number: int, path: Path) -> None:
        surface = self._draw(self._document.get_page(number - 1), MAX_RENDER_SIDE, RENDER_DPI / 72)
        with _private_file(path) as handle:
            surface.write_to_png(handle)

    @staticmethod
    def _draw(page, side: int, scale: float):
        import cairo

        width, height = page.get_size()
        scale = min(scale, side / max(width, height, 1))
        surface = cairo.ImageSurface(
            cairo.FORMAT_RGB24, max(1, round(width * scale)), max(1, round(height * scale)))
        context = cairo.Context(surface)
        context.set_source_rgb(1, 1, 1)
        context.paint()
        context.scale(scale, scale)
        page.render(context)
        surface.flush()
        return surface


class _UtilitiesDocument:
    """Pages read with poppler-utils, which see an anonymous copy of the file."""

    def __init__(self, data: bytes, password: str | None) -> None:
        if password:  # It would have to go on a command line that other processes can read.
            raise RuntimeError('Reading an unlocked PDF needs the gir1.2-poppler-0.18 package.')
        self._file = _anonymous_file(data)
        weakref.finalize(self, self._file.close)
        done = self._run('pdfinfo')
        found = re.search(rb'(?m)^Pages:\s*(\d+)', done.stdout)
        if done.returncode or not found:
            if b'password' in done.stderr.lower() or b'/Encrypt' in data:
                raise LockedPDFError()
            raise ValueError('The PDF is damaged and cannot be read.')
        self.page_count = int(found[1])

    def _run(self, tool: str, *options: str, output: str | None = None):
        fd = self._file.fileno()
        command = [tool, *options, f'/proc/self/fd/{fd}', *([output] if output else [])]
        return subprocess.run(command, pass_fds=(fd,), stdin=subprocess.DEVNULL, capture_output=True, timeout=60)

    def _draw(self, number: int, *options: str) -> bytes:
        done = self._run('pdftoppm', '-f', str(number), '-l', str(number), '-singlefile', *options)
        if done.returncode or not done.stdout:
            raise ValueError(f'Page {number} could not be drawn.')
        return done.stdout

    def text(self, number: int) -> str:
        done = self._run('pdftotext', '-enc', 'UTF-8', '-f', str(number), '-l', str(number), output='-')
        return done.stdout.decode('utf-8', 'replace')

    def has_content(self, number: int) -> bool:
        image = self._draw(number, '-gray', '-scale-to', str(PROBE_SIDE))
        header = re.match(rb'P5\s+(\d+)\s+(\d+)\s+\d+\s', image)
        return bool(header) and _has_ink([image[header.end():]], int(header[1]) * int(header[2]), 1)

    def render(self, number: int, path: Path) -> None:
        size = self._run('pdfinfo', '-f', str(number), '-l', str(number))
        points = re.search(rb'size:\s*([\d.]+) x ([\d.]+)', size.stdout)
        longest = max(float(points[1]), float(points[2]), 1) if points else 1
        scale = ['-r', str(RENDER_DPI)]
        if longest * RENDER_DPI / 72 > MAX_RENDER_SIDE or not points:
            scale = ['-scale-to', str(MAX_RENDER_SIDE)]
        with _private_file(path) as handle:
            handle.write(self._draw(number, '-png', *scale))


def _open_document(data: bytes, password: str | None = None):
    try:
        return _PopplerDocument(data, password)
    except (ImportError, ValueError) as error:
        # `gi.require_version` reports a missing library as a ValueError.
        if isinstance(error, ValueError) and 'Namespace' not in str(error):
            raise
    if all(shutil.which(tool) for tool in ('pdfinfo', 'pdftotext', 'pdftoppm')):
        return _UtilitiesDocument(data, password)
    raise RuntimeError('Reading PDF pages needs the gir1.2-poppler-0.18 or poppler-utils package.')


def _embedded_text(document, number: int) -> str:
    """The page's own text layer without padding, control characters or form feeds."""
    text = document.text(number).replace('\x00', '')
    return text.strip() if any(ch.isprintable() and not ch.isspace() for ch in text) else ''


def _page_range(start_page, end_page, page_count: int, default_pages: int = MAX_PAGES) -> range:
    """Clamp a 1-based inclusive request to the document and to 15 pages."""
    if page_count < 1:
        raise ValueError('The PDF has no pages.')
    start = min(max(1, int(start_page or 1)), page_count)
    end = start + default_pages - 1 if end_page is None else int(end_page)
    return range(start, min(max(start, end), start + MAX_PAGES - 1, page_count) + 1)


# ============================================================================
# Recognition
# ============================================================================

@contextmanager
def _private_file(path: Path):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    with os.fdopen(fd, 'wb') as handle:
        yield handle


def _check_language(language) -> str:
    language = str(language or 'eng')
    if not _LANGUAGE.fullmatch(language):
        raise ValueError('Use a language code such as "eng" or "eng+deu".')
    return language


def _fixture_text(number: int) -> str | None:
    """Fixed results for tests: a JSON file with `pages` and `text`, or plain text."""
    path = os.environ.get('LUMEN_PREVIEW_OCR_FIXTURE')
    if not path:
        return os.environ.get('LUMEN_PREVIEW_OCR_TEST_TEXT')
    found = json.loads(Path(path).read_text(encoding='utf-8'))
    pages = found.get('pages', found)
    if isinstance(pages, list):
        pages = {str(page['page']): page['text'] for page in pages}
    return str(pages.get(str(number), found.get('text') or ''))


def _tesseract(image: Path, language: str) -> str:
    from capture import normalize_ocr_text

    if not shutil.which('tesseract'):
        raise RuntimeError('Text recognition needs the tesseract-ocr package.')
    try:
        done = subprocess.run(
            ['nice', '-n', '15', 'tesseract', str(image), 'stdout', '-l', language, '--psm', '3',
             '--dpi', str(RENDER_DPI)],
            stdin=subprocess.DEVNULL, capture_output=True, timeout=TESSERACT_TIMEOUT,
            env={**os.environ, 'LC_ALL': 'C.UTF-8', 'OMP_THREAD_LIMIT': '2'})
    except subprocess.TimeoutExpired as error:
        raise RuntimeError('Text recognition took too long on this page.') from error
    if done.returncode:
        if b'loading language' in done.stderr or b'traineddata' in done.stderr:
            raise RuntimeError(f'Text recognition for “{language}” is not installed.')
        raise RuntimeError('Text recognition failed on this page.')
    return normalize_ocr_text(done.stdout.decode('utf-8', 'replace'))


def _recognize(document, number: int, language: str) -> str:
    fixed = _fixture_text(number)
    if fixed is not None:
        return fixed.strip()
    runtime = _runtime_dir()
    # The folder is 0700. Leaving this block for any reason, SIGTERM included, removes it.
    with tempfile.TemporaryDirectory(prefix='lumen-preview-ocr-',
                                     dir=runtime if os.access(runtime, os.W_OK) else None) as folder:
        image = Path(folder) / 'page.png'
        document.render(number, image)
        return _tesseract(image, language)


def _read_pages(document, pages: range, *, wants_ocr, language: str, cite: bool = False, progress=None):
    """Read each page until the text budget runs out. Return the rows and whether text was cut.

    `wants_ocr(embedded_text)` decides whether a page that shows something is recognized.
    """
    from lumen_mcp import _bound_utf8_text

    rows: list[dict] = []
    left = MAX_TEXT_BYTES
    for done, number in enumerate(pages, 1):
        if left <= 0:
            return rows, True
        text = _embedded_text(document, number)
        visible = bool(text) or document.has_content(number)
        recognize = visible and wants_ocr(text)
        scanned = visible and not text
        if recognize:
            text = _recognize(document, number, language)
        citation = f'[Page {number}]'
        if cite:
            text = f'{citation}\n{text}' if text else citation
        text, cut = _bound_utf8_text(text, left)
        left -= len(text.encode('utf-8'))
        rows.append({'page': number, 'citation': citation, 'text': text, 'ocr': recognize, 'scanned': scanned})
        if progress:
            progress(done, len(pages))
        if cut:
            return rows, True
    return rows, False


def _result(target: Path, document, pages: range, rows: list[dict], **extra) -> dict:
    return {'ok': True, 'path': str(target), 'filename': target.name, 'page_count': document.page_count,
            'start_page': pages[0], 'end_page': rows[-1]['page'], **extra, 'pages': rows}


def inspect_pdf_pages(path, start_page: int = 1, end_page: int | None = None, *,
                      home_dir: Path | None = None) -> dict:
    """Report which pages show content but hold no selectable text. Recognizes nothing."""
    target, data = _read_pdf(path, home_dir)
    document = _open_document(data)
    pages = _page_range(start_page, end_page, document.page_count)
    rows = []
    for number in pages:
        has_text = bool(_embedded_text(document, number))
        rows.append({'page': number, 'has_text': has_text,
                     'scanned': not has_text and document.has_content(number)})
    return _result(target, document, pages, rows, scanned_pages=[row['page'] for row in rows if row['scanned']])


def is_scanned_pdf_page(path, page: int = 1, *, home_dir: Path | None = None) -> bool:
    return inspect_pdf_pages(path, page, page, home_dir=home_dir)['pages'][0]['scanned']


def ocr_pdf_pages(path, *, start_page: int = 1, end_page: int | None = None, language: str = 'eng',
                  only_empty_pages: bool = False, home_dir: Path | None = None, password: str | None = None,
                  progress=None) -> dict:
    """Recognize up to 15 pages on this computer. Blank pages are skipped.

    With `only_empty_pages`, a page that has selectable text returns that text instead.
    """
    language = _check_language(language)
    target, data = _read_pdf(path, home_dir)
    document = _open_document(data, password)
    pages = _page_range(start_page, end_page, document.page_count)
    rows, truncated = _read_pages(document, pages, language=language, progress=progress,
                                  wants_ocr=lambda text: not (text and only_empty_pages))
    return _result(target, document, pages, rows, truncated=truncated,
                   ocr_pages_count=sum(row['ocr'] for row in rows))


def read_pdf_pages_with_ocr_fallback(path, *, start_page: int = 1, end_page: int | None = None,
                                     ocr_fallback: bool = False, language: str = 'eng',
                                     home_dir: Path | None = None) -> dict:
    """Read selectable text as `preview_read_pdf_pages` does, recognizing scanned pages on request.

    Page text starts with its `[Page N]` citation and the default is 5 pages, as in that tool.
    """
    language = _check_language(language)
    target, data = _read_pdf(path, home_dir)
    document = _open_document(data)
    pages = _page_range(start_page, end_page, document.page_count, default_pages=5)
    rows, truncated = _read_pages(document, pages, language=language, cite=True,
                                  wants_ocr=lambda text: ocr_fallback and not text)
    return _result(target, document, pages, rows, truncated=truncated,
                   ocr_used=any(row['ocr'] for row in rows),
                   scanned_pages_detected=any(row['scanned'] for row in rows))


# ============================================================================
# Handing recognized text to Assistant
# ============================================================================

def stage_text_in_assistant(path, *, page: int | None = None, text: str | None = None,
                            home_dir: Path | None = None) -> dict:
    """Leave recognized text in Assistant as an unsent draft with a private Markdown attachment.

    Without `text`, recognizes `page`, or up to 15 pages when `page` is not given either.
    """
    from camera_mcp import _assistant_stage_root, _send_to_assistant
    from lumen_mcp import _bound_utf8_text

    target = _check_path(path, home_dir)
    if text is None:
        found = ocr_pdf_pages(target, start_page=page or 1, end_page=page, only_empty_pages=page is None,
                              home_dir=home_dir)
        text = '\n\n'.join(f"## Page {row['page']}\n\n{row['text']}" if page is None else row['text']
                           for row in found['pages'] if row['text'])
        first, last = found['start_page'], found['end_page']
        where = str(first) if first == last else f'{first}–{last}'
    else:
        where = str(page or 1)
    text = _bound_utf8_text(text.replace('\x00', '').strip(), MAX_TEXT_BYTES)[0]
    if not text:
        raise ValueError('There is no recognized text to send to Assistant.')
    body = f'# {target.name} — Page {where}\n\n{text}\n'
    token = secrets.token_hex(6)
    # The broker only reads and cleans up attachments inside this root.
    root = _assistant_stage_root(home_dir or Path.home())
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    folder = root / f'preview-ocr-{token}'
    folder.mkdir(mode=0o700)
    staged = folder / f'attach-{token}.md'
    lines = len(body.splitlines())
    try:
        data = body.encode('utf-8', 'replace')
        with _private_file(staged) as handle:
            handle.write(data)
        _send_to_assistant({
            'op': 'stage_attachment', 'new_thread': True, 'auto_send': False,
            'prompt': f'Summarize or answer questions about the recognized text from {target.name} (p. {where}):',
            'attachment': {
                'id': f'att-{token}', 'kind': 'file', 'file_kind': 'text', 'title': f'{target.stem} p. {where}.md',
                'label': f'{target.stem} p. {where} · {lines} lines', 'lines': lines,
                'file_path': str(staged), 'size_bytes': len(data), 'source': 'ocr',
                'sha256': hashlib.sha256(data).hexdigest(),
            },
        })
    except BaseException:
        shutil.rmtree(folder, ignore_errors=True)
        raise
    return {'ok': True, 'staged': True, 'path': str(target), 'filename': target.name, 'page': where}


# ============================================================================
# Desktop MCP tools
# ============================================================================

PREVIEW_OCR_MCP_TOOLS: list[dict] = [
    {
        'name': 'preview_ocr_pdf_pages',
        'tier': TIER_READ,
        'description': 'Recognize text on scanned pages of a local PDF, on this computer and without a network. Returns '
                       'text per page with [Page N] citations, up to 15 pages and 64 KiB per call. Works when Preview is '
                       'closed. Refuses password-locked PDFs. Try preview_read_pdf_pages first for selectable text.',
        'inputSchema': {
            'type': 'object',
            'properties': {
                'path': {'type': 'string', 'description': 'PDF path inside allowed folders. Defaults to the PDF open in Preview.'},
                'start_page': {'type': 'integer', 'description': '1-based first page (default 1).'},
                'end_page': {'type': 'integer', 'description': '1-based last page, at most 14 after the first (default: as many as allowed).'},
                'language': {'type': 'string', 'description': 'Tesseract language such as "eng" or "eng+deu" (default "eng").'},
                'only_empty_pages': {'type': 'boolean', 'description': 'Recognize only pages without selectable text and return the existing text of the others (default false).'},
            },
            'required': [],
            'additionalProperties': False,
        },
    },
]


def dispatch_preview_ocr_mcp_tool(name: str, args: dict | None, *, home_dir: Path, check_path, get_context,
                                  is_locked=is_locked) -> dict:
    """Run one tool.

    `check_path(path)` applies the caller's Safe Mode rules and returns a `Path`.
    `get_context(bus)` reaches the live app and returns None when it is not running.
    """
    if is_locked():
        raise PermissionError('Session is locked.')
    if name != 'preview_ocr_pdf_pages':
        raise ValueError(f'Unknown Preview tool: {name}')
    args = dict(args or {})
    path = str(args.get('path') or '').strip()
    if not path:
        active = get_context(PREVIEW_BUS) or {}
        if active.get('locked'):
            raise LockedPDFError()
        path = active.get('path') if active.get('kind') == 'pdf' else ''
    if not path:
        raise ValueError('Give a PDF path, or open a PDF in Preview first.')
    return ocr_pdf_pages(check_path(path), start_page=args.get('start_page') or 1, end_page=args.get('end_page'),
                         language=args.get('language') or 'eng', only_empty_pages=args.get('only_empty_pages') is True,
                         home_dir=home_dir)


def outcomes_for_preview_ocr_mcp_tool(name: str, args: dict | None, result: dict) -> list[dict]:
    """Offer the first page that was read, in Preview."""
    if name != 'preview_ocr_pdf_pages' or not isinstance(result, dict) or not result.get('ok'):
        return []
    path, pages = str(result.get('path') or ''), result.get('pages') or []
    if not path or not pages:
        return []
    page = int(pages[0]['page'])
    return [{'label': f'Open p. {page} in Preview', 'action': 'open_preview', 'app': 'Preview',
             'path': path, 'page': page, 'icon': 'document'}]


# ============================================================================
# Child process for LumenPreview
# ============================================================================

def _report_progress(done: int, total: int) -> None:
    print(f'progress {done}/{total}', file=sys.stderr, flush=True)


def _supplied_text(source: str) -> str:
    limit = 2 * MAX_TEXT_BYTES
    data = sys.stdin.buffer.read(limit) if source == '-' else _read_owned(Path(source), limit, '128 KB')
    return data.decode('utf-8', 'replace')


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description='Recognize text in scanned PDF pages on this computer.')
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument('--ocr-json', metavar='PDF')
    action.add_argument('--ask-assistant', metavar='PDF')
    parser.add_argument('--start-page', type=int, default=1)
    parser.add_argument('--end-page', type=int)
    parser.add_argument('--lang', default='eng')
    parser.add_argument('--only-empty-pages', action='store_true')
    parser.add_argument('--password-stdin', action='store_true', help='read the password of an unlocked PDF')
    parser.add_argument('--page', type=int, help='page for --ask-assistant')
    parser.add_argument('--text-file', metavar='FILE', help='text that is already recognized, or - for stdin')
    options = parser.parse_args(argv)
    # Preview cancels with SIGTERM. Unwinding stops the recognizer and removes the page bitmap.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        if options.ask_assistant:
            text = _supplied_text(options.text_file) if options.text_file else None
            result = stage_text_in_assistant(options.ask_assistant, page=options.page, text=text)
        else:
            password = sys.stdin.buffer.read(4096).decode('utf-8') if options.password_stdin else None
            result = ocr_pdf_pages(options.ocr_json, start_page=options.start_page, end_page=options.end_page,
                                   language=options.lang, only_empty_pages=options.only_empty_pages,
                                   password=password or None, progress=_report_progress)
            result['full_text'] = '\n\n'.join(row['text'] for row in result['pages'] if row['text'])
    except FileNotFoundError:
        result = {'ok': False, 'error': 'The PDF is no longer there. Open it again.'}
    except LockedPDFError as error:
        result = {'ok': False, 'locked': True, 'error': str(error)}
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        result = {'ok': False, 'error': str(error)}
    print(json.dumps(result))
    return 0 if result['ok'] else 1


if __name__ == '__main__':
    sys.exit(main())
