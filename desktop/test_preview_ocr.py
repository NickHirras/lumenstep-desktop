# SPDX-License-Identifier: GPL-2.0-or-later
"""Tests for offline PDF text recognition.

`test_preview_ocr.py --fixtures FOLDER` writes the same sample PDFs for preview/test.sh.
"""
import contextlib
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import preview_ocr
from preview_ocr import LOCKED_MESSAGE, PREVIEW_BUS

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    Image = None

FONT = '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'
SCAN_LINES = 'Harbor survey\nReport 4821\nFriday 10:30'
TESSERACT = shutil.which('tesseract') and Image and os.path.exists(FONT)


# Sample PDFs. Each page is ('text', words), ('scan', words), ('ink', '') or ('blank', '').

def rc4(key, data):
    state, j, out = list(range(256)), 0, bytearray()
    for i in range(256):
        j = (j + state[i] + key[i % len(key)]) % 256
        state[i], state[j] = state[j], state[i]
    i = j = 0
    for byte in data:
        i = (i + 1) % 256
        j = (j + state[i]) % 256
        state[i], state[j] = state[j], state[i]
        out.append(byte ^ state[(state[i] + state[j]) % 256])
    return bytes(out)


def scan_bitmap(words):
    """A gray 150 dpi Letter page, as a flatbed scanner would store it."""
    image = Image.new('L', (1275, 1650), 246)
    font = ImageFont.truetype(FONT, 56) if os.path.exists(FONT) else None
    ImageDraw.Draw(image).multiline_text((150, 180), words, 20, font, spacing=40)
    return image


def write_pdf(path, *pages, password=None, owner_only=False):
    """Write a small PDF by hand. `password` applies the standard 40-bit encryption."""
    streams, bodies = {}, {1: b'<< /Type /Catalog /Pages 2 0 R >>',
                           3: b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'}
    kids, number = [], 4
    for kind, words in pages:
        page, content, picture = number, number + 1, number + 2
        number += 3
        kids.append(b'%d 0 R' % page)
        resources = b'/Font << /F1 3 0 R >>'
        if kind == 'text':
            shown = words.replace('(', r'\(').replace(')', r'\)').encode('latin-1')
            streams[content] = (b'', b'BT /F1 18 Tf 72 700 Td (' + shown + b') Tj ET')
        elif kind == 'scan':
            image = scan_bitmap(words)
            streams[picture] = (b'/Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceGray '
                                b'/BitsPerComponent 8 /Filter /FlateDecode' % image.size, zlib.compress(image.tobytes()))
            streams[content] = (b'', b'q 612 0 0 792 0 0 cm /Im0 Do Q')
            resources += b' /XObject << /Im0 %d 0 R >>' % picture
        else:
            streams[content] = (b'', b'0 g 100 300 300 200 re f' if kind == 'ink' else b'')
        bodies[page] = (b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents %d 0 R /Resources << %s >> >>'
                        % (content, resources))
    bodies[2] = b'<< /Type /Pages /Count %d /Kids [%s] >>' % (len(kids), b' '.join(kids))
    trailer, seal = b'', lambda number, data: data
    if password:
        pad = bytes.fromhex('28BF4E5E4E758A4164004E56FFFA01082E2E00B6D0683E802F0CA9FE6453697A')
        opens = b'' if owner_only else password.encode()
        padded, identity = (opens + pad)[:32], b'lumen-ocr-sample'
        owner = rc4(hashlib.md5((password.encode() + pad)[:32]).digest()[:5], padded)
        key = hashlib.md5(padded + owner + struct.pack('<i', -4) + identity).digest()[:5]
        bodies[number] = (b'<< /Filter /Standard /V 1 /R 2 /P -4 /O <%s> /U <%s> >>'
                          % (owner.hex().encode(), rc4(key, pad).hex().encode()))
        trailer = b' /Encrypt %d 0 R /ID [<%s> <%s>]' % (number, identity.hex().encode(), identity.hex().encode())

        def seal(number, data):
            return rc4(hashlib.md5(key + struct.pack('<I', number)[:3] + b'\0\0').digest()[:10], data)
    for number, (entries, data) in streams.items():
        data = seal(number, data)
        bodies[number] = b'<< %s /Length %d >>\nstream\n%s\nendstream' % (entries, len(data), data)
    out, offsets = bytearray(b'%PDF-1.4\n'), {}
    for number in sorted(bodies):
        offsets[number] = len(out)
        out += b'%d 0 obj\n%s\nendobj\n' % (number, bodies[number])
    start, size = len(out), max(bodies) + 1
    out += b'xref\n0 %d\n0000000000 65535 f \n' % size
    for number in range(1, size):
        out += b'%010d 00000 n \n' % offsets[number] if number in offsets else b'0000000000 65535 f \n'
    out += b'trailer\n<< /Size %d /Root 1 0 R%s >>\nstartxref\n%d\n%%%%EOF\n' % (size, trailer, start)
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(out)
    return path


def write_fixtures(folder):
    """The PDFs that Preview's own tests open."""
    folder = Path(folder)
    write_pdf(folder / 'Scanned.pdf', ('scan', SCAN_LINES), ('text', 'Typed appendix'), ('blank', ''), ('ink', ''),
              ('scan', 'Second sheet\nPier seven'))
    write_pdf(folder / 'Locked.pdf', ('scan', 'Private page'), password='open sesame')


def can_read_pdfs():
    with tempfile.TemporaryDirectory() as folder:
        try:
            preview_ocr.inspect_pdf_pages(write_pdf(Path(folder) / 'probe.pdf', ('blank', '')))
        except RuntimeError:
            return False
    return True


@unittest.skipUnless(Image and can_read_pdfs(), 'Pillow and Poppler are needed')
class PreviewOCRTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve() / 'home'
        self.documents = self.home / 'Documents'
        self.documents.mkdir(parents=True)
        self.runtime = self.home.parent / 'run'
        self.runtime.mkdir(mode=0o700)
        environment = {k: v for k, v in os.environ.items()
                       if not k.startswith(('LUMEN_PREVIEW_OCR_', 'LUMEN_ASSISTANT', 'LUMEN_PERSONAL'))}
        environment.update(HOME=str(self.home), LUMEN_RUN=str(self.runtime), XDG_RUNTIME_DIR=str(self.runtime))
        patch = mock.patch.dict(os.environ, environment, clear=True)
        patch.start()
        self.addCleanup(patch.stop)

    def tearDown(self):
        self.assertEqual(self.leftovers(), [], 'page bitmaps were left behind')

    def leftovers(self):
        return [str(path) for root in {self.runtime, Path(tempfile.gettempdir())}
                for path in root.glob('lumen-preview-ocr-*')]

    def pdf(self, name, *pages, **options):
        return write_pdf(self.documents / name, *pages, **options)

    def mixed(self):
        return self.pdf('mixed.pdf', ('text', 'Typed page'), ('scan', SCAN_LINES), ('blank', ''), ('ink', ''))

    def fake(self, text='Recognized'):
        os.environ['LUMEN_PREVIEW_OCR_TEST_TEXT'] = text

    # Finding scanned pages

    def test_only_pages_with_content_and_no_text_are_scanned(self):
        source = self.mixed()
        found = preview_ocr.inspect_pdf_pages(source)
        self.assertEqual(found['scanned_pages'], [2, 4])
        self.assertEqual([page['has_text'] for page in found['pages']], [True, False, False, False])
        self.assertTrue(preview_ocr.is_scanned_pdf_page(source, 2))
        self.assertFalse(preview_ocr.is_scanned_pdf_page(source, 3))

    def test_both_poppler_paths_agree(self):
        data = self.mixed().read_bytes()
        backends = []
        with contextlib.suppress(ImportError, ValueError):
            backends.append(preview_ocr._PopplerDocument(data, None))
        if shutil.which('pdftoppm'):
            backends.append(preview_ocr._UtilitiesDocument(data, None))
        for document in backends:
            with self.subTest(type(document).__name__):
                self.assertEqual(document.page_count, 4)
                self.assertEqual(preview_ocr._embedded_text(document, 1), 'Typed page')
                self.assertEqual([document.has_content(n) for n in (1, 2, 3, 4)], [True, True, False, True])
                image = self.documents / f'{type(document).__name__}.png'
                document.render(2, image)
                self.assertEqual(stat.S_IMODE(image.stat().st_mode), 0o600)
                with Image.open(image) as page:
                    self.assertEqual(page.size, (1700, 2200))
                with mock.patch.object(preview_ocr, 'MAX_RENDER_SIDE', 500):
                    document.render(2, image.with_suffix('.small.png'))
                with Image.open(image.with_suffix('.small.png')) as page:
                    self.assertEqual(max(page.size), 500)

    # Reading with and without recognition

    def test_fixture_text_replaces_recognition(self):
        self.fake('  Harbor survey  ')
        found = preview_ocr.ocr_pdf_pages(self.mixed())
        self.assertEqual({k: v for k, v in found.items() if k != 'pages'}, {
            'ok': True, 'path': str(self.documents / 'mixed.pdf'), 'filename': 'mixed.pdf', 'page_count': 4,
            'start_page': 1, 'end_page': 4, 'truncated': False, 'ocr_pages_count': 3})
        self.assertEqual(found['pages'][1], {
            'page': 2, 'citation': '[Page 2]', 'text': 'Harbor survey', 'ocr': True, 'scanned': True})
        self.assertEqual(found['pages'][2], {
            'page': 3, 'citation': '[Page 3]', 'text': '', 'ocr': False, 'scanned': False})
        found = preview_ocr.ocr_pdf_pages(self.mixed(), only_empty_pages=True)
        self.assertEqual([(page['text'], page['ocr']) for page in found['pages'][:2]],
                         [('Typed page', False), ('Harbor survey', True)])

    def test_fixture_file_gives_each_page_its_text(self):
        source = self.pdf('scans.pdf', ('scan', 'a'), ('scan', 'b'), ('scan', 'c'))
        fixture = self.home / 'fixture.json'
        os.environ['LUMEN_PREVIEW_OCR_FIXTURE'] = str(fixture)
        for data in ({'pages': {'1': 'one', '2': 'two'}, 'text': 'other'},
                     {'pages': [{'page': 1, 'text': 'one'}, {'page': 2, 'text': 'two'}], 'text': 'other'},
                     {'1': 'one', '2': 'two', 'text': 'other'}):
            fixture.write_text(json.dumps(data))
            self.assertEqual([page['text'] for page in preview_ocr.ocr_pdf_pages(source)['pages']],
                             ['one', 'two', 'other'])

    def test_fallback_recognizes_scanned_pages_only_when_asked(self):
        source = self.mixed()
        with mock.patch.object(preview_ocr, '_recognize', side_effect=AssertionError('recognized')):
            found = preview_ocr.read_pdf_pages_with_ocr_fallback(source)
        self.assertEqual((found['ocr_used'], found['scanned_pages_detected']), (False, True))
        self.assertEqual([page['text'] for page in found['pages']],
                         ['[Page 1]\nTyped page', '[Page 2]', '[Page 3]', '[Page 4]'])
        self.fake()
        found = preview_ocr.read_pdf_pages_with_ocr_fallback(source, ocr_fallback=True)
        self.assertTrue(found['ocr_used'])
        self.assertEqual([page['ocr'] for page in found['pages']], [False, True, False, True])
        self.assertEqual(found['pages'][1]['text'], '[Page 2]\nRecognized')
        typed = preview_ocr.read_pdf_pages_with_ocr_fallback(source, end_page=1, ocr_fallback=True)
        self.assertEqual((typed['ocr_used'], typed['scanned_pages_detected']), (False, False))

    def test_page_ranges_are_clamped(self):
        source = self.pdf('long.pdf', *[('ink', '')] * 20)
        self.fake('x')
        span = lambda **options: (lambda r: (r['start_page'], r['end_page'], len(r['pages'])))(
            preview_ocr.ocr_pdf_pages(source, **options))
        self.assertEqual(span(), (1, 15, 15))
        self.assertEqual(span(start_page=3, end_page=20), (3, 17, 15))
        self.assertEqual(span(start_page=-4, end_page=2), (1, 2, 2))
        self.assertEqual(span(start_page=9, end_page=2), (9, 9, 1))
        self.assertEqual(span(start_page=99), (20, 20, 1))
        self.assertEqual(len(preview_ocr.read_pdf_pages_with_ocr_fallback(source)['pages']), 5)

    def test_text_budget_is_shared_and_stops_recognition(self):
        source = self.pdf('long.pdf', *[('ink', '')] * 4)
        self.fake('é' * 20_000)
        found = preview_ocr.ocr_pdf_pages(source)
        self.assertTrue(found['truncated'])
        self.assertEqual((found['end_page'], found['ocr_pages_count']), (2, 2))
        self.assertLessEqual(sum(len(page['text'].encode()) for page in found['pages']), preview_ocr.MAX_TEXT_BYTES)

    # Refusals

    def test_locked_pdfs_are_never_drawn_or_recognized(self):
        self.fake('secret')
        source = self.pdf('locked.pdf', ('scan', 'Private'), password='open sesame')
        for read in (preview_ocr.ocr_pdf_pages, preview_ocr.inspect_pdf_pages, preview_ocr.stage_text_in_assistant,
                     lambda path: preview_ocr.read_pdf_pages_with_ocr_fallback(path, ocr_fallback=True)):
            with mock.patch.object(preview_ocr, '_recognize', side_effect=AssertionError('recognized')), \
                    self.assertRaises(PermissionError) as raised:
                read(source)
            self.assertEqual(str(raised.exception), LOCKED_MESSAGE)

    def test_locked_pdfs_are_refused_by_poppler_utils_too(self):
        if not shutil.which('pdfinfo'):
            self.skipTest('poppler-utils is not installed')
        data = self.pdf('locked.pdf', ('scan', 'Private'), password='open sesame').read_bytes()
        with self.assertRaises(preview_ocr.LockedPDFError):
            preview_ocr._UtilitiesDocument(data, None)

    def test_a_pdf_that_opens_without_its_owner_password_is_read(self):
        self.fake()
        source = self.pdf('restricted.pdf', ('scan', 'Shared'), password='owner', owner_only=True)
        self.assertEqual(preview_ocr.ocr_pdf_pages(source)['pages'][0]['text'], 'Recognized')

    def test_only_owned_regular_pdfs_are_read(self):
        self.fake('secret')
        real = self.pdf('real.pdf', ('scan', 'x'))
        link = self.documents / 'link.pdf'
        link.symlink_to(real)
        os.mkfifo(self.documents / 'pipe.pdf')
        (self.documents / 'folder.pdf').mkdir()
        (self.documents / 'fake.pdf').write_text('not a PDF')
        (self.documents / 'cut.pdf').write_bytes(real.read_bytes()[:60])
        shutil.copy(real, self.documents / 'real.txt')
        for name in ('link.pdf', 'pipe.pdf', 'folder.pdf', 'fake.pdf', 'cut.pdf', 'real.txt'):
            with self.subTest(name), self.assertRaises((OSError, ValueError)):
                preview_ocr.ocr_pdf_pages(self.documents / name)
        with self.assertRaises(FileNotFoundError):
            preview_ocr.ocr_pdf_pages(self.documents / 'gone.pdf')
        with mock.patch.object(preview_ocr.os, 'getuid', return_value=os.getuid() + 1), \
                self.assertRaises(PermissionError):
            preview_ocr.ocr_pdf_pages(real)
        with real.open('ab') as handle:
            handle.truncate(preview_ocr.MAX_PDF_BYTES + 1)
        with self.assertRaisesRegex(ValueError, 'larger than 64 MB'):
            preview_ocr.ocr_pdf_pages(real)

    def test_credential_paths_are_blocked_directly_and_through_links(self):
        self.fake('secret')
        write_pdf(self.home / '.ssh/key.pdf', ('scan', 'x'))
        (self.documents / 'keys').symlink_to(self.home / '.ssh')
        for path in (self.home / '.ssh/key.pdf', self.documents / 'keys/key.pdf'):
            with self.subTest(path), self.assertRaisesRegex(PermissionError, 'credential'):
                preview_ocr.ocr_pdf_pages(path)

    def test_nothing_is_read_while_the_session_is_locked(self):
        self.fake()
        source = self.mixed()
        (self.runtime / 'locked').write_text('1\n')
        with self.assertRaisesRegex(PermissionError, 'Session is locked'):
            preview_ocr.ocr_pdf_pages(source)

    def test_language_cannot_carry_other_arguments(self):
        source = self.mixed()
        for language in ('English', 'eng;ls', '--help', 'eng+', '../eng', 'eng+deu+fra', 'eng\n'):
            with self.subTest(language), self.assertRaisesRegex(ValueError, 'language'):
                preview_ocr.ocr_pdf_pages(source, language=language)

    # Real recognition

    @unittest.skipUnless(TESSERACT, 'Tesseract or DejaVu is not installed')
    def test_tesseract_reads_a_scanned_page_offline(self):
        def refuse(*_, **__):
            raise AssertionError('opened a socket')
        seen = []
        draw = preview_ocr._tesseract

        def watch(image, language):
            seen.append((stat.S_IMODE(image.stat().st_mode), stat.S_IMODE(image.parent.stat().st_mode),
                         image.parent.parent))
            return draw(image, language)
        source = self.mixed()
        before = source.read_bytes()
        with mock.patch.object(socket, 'socket', refuse), mock.patch.object(preview_ocr, '_tesseract', watch):
            found = preview_ocr.ocr_pdf_pages(source, start_page=2, end_page=2)
        for words in SCAN_LINES.splitlines():
            self.assertIn(words, found['pages'][0]['text'])
        self.assertEqual(seen, [(0o600, 0o700, self.runtime)])
        self.assertEqual(source.read_bytes(), before)

    @unittest.skipUnless(TESSERACT, 'Tesseract or DejaVu is not installed')
    def test_a_missing_language_is_named(self):
        with self.assertRaisesRegex(RuntimeError, 'xyz'):
            preview_ocr.ocr_pdf_pages(self.mixed(), start_page=2, end_page=2, language='xyz')

    def test_missing_tesseract_is_an_error_not_an_empty_page(self):
        which = shutil.which
        with mock.patch.object(preview_ocr.shutil, 'which', lambda tool: None if tool == 'tesseract' else which(tool)), \
                self.assertRaisesRegex(RuntimeError, 'tesseract-ocr'):
            preview_ocr.ocr_pdf_pages(self.mixed(), start_page=2, end_page=2)

    # Command line used by LumenPreview

    def run_cli(self, *args, stdin=None, **environment):
        done = subprocess.run([sys.executable, '-B', preview_ocr.__file__, *map(str, args)], capture_output=True,
                              input=stdin, text=True, timeout=60, env={**os.environ, **environment})
        return done.returncode, json.loads(done.stdout), done.stderr

    def test_command_line_prints_json_and_progress(self):
        source = self.pdf('scans.pdf', ('scan', 'a'), ('scan', 'b'))
        code, found, log = self.run_cli('--ocr-json', source, '--start-page', 1, '--end-page', 2,
                                        LUMEN_PREVIEW_OCR_TEST_TEXT='Café')
        self.assertEqual((code, found['ok'], found['full_text']), (0, True, 'Café\n\nCafé'))
        self.assertIn('progress 1/2\nprogress 2/2\n', log)
        code, found, _ = self.run_cli('--ocr-json', self.documents / 'gone.pdf')
        self.assertEqual((code, found['ok']), (1, False))
        self.assertIn('no longer there', found['error'])

    def test_command_line_takes_a_password_only_on_stdin(self):
        source = self.pdf('locked.pdf', ('scan', 'Private'), password='open sesame')
        code, found, _ = self.run_cli('--ocr-json', source, LUMEN_PREVIEW_OCR_TEST_TEXT='x')
        self.assertEqual((code, found), (1, {'ok': False, 'locked': True, 'error': LOCKED_MESSAGE}))
        try:
            preview_ocr._PopplerDocument(b'%PDF-', None)
        except ImportError:
            self.skipTest('Poppler introspection is not installed')
        except ValueError as error:
            if 'Namespace' in str(error):
                self.skipTest('Poppler introspection is not installed')
        for password, expected in (('wrong', 1), ('open sesame', 0)):
            code, found, _ = self.run_cli('--ocr-json', source, '--password-stdin', stdin=password,
                                          LUMEN_PREVIEW_OCR_TEST_TEXT='x')
            self.assertEqual(code, expected, found)

    def test_sigterm_stops_the_recognizer_and_removes_the_bitmap(self):
        tools = self.home / 'bin'
        tools.mkdir()
        started = self.home / 'started'
        fake = tools / 'tesseract'
        fake.write_text(f'#!/bin/sh\necho $$ > {started}.new\nmv {started}.new {started}\nexec sleep 60\n')
        fake.chmod(0o755)
        child = subprocess.Popen(
            [sys.executable, '-B', preview_ocr.__file__, '--ocr-json', str(self.pdf('scan.pdf', ('scan', 'x')))],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, env={**os.environ, 'PATH': f"{tools}:{os.environ['PATH']}"})
        limit = time.monotonic() + 20
        while not started.exists() and time.monotonic() < limit:
            time.sleep(0.02)
        recognizer = int(started.read_text())
        self.assertEqual(len(self.leftovers()), 1)
        child.send_signal(signal.SIGTERM)
        output, _ = child.communicate(timeout=10)
        self.assertEqual((child.returncode, output), (143, b''))
        self.assertEqual(self.leftovers(), [])
        with self.assertRaises(ProcessLookupError):
            os.kill(recognizer, 0)

    # Assistant hand-off

    def assistant(self):
        from test_camera_mcp import AssistantSocket
        return AssistantSocket(self.runtime / 'lumen-assistant.sock')

    def test_assistant_gets_an_unsent_private_markdown_file(self):
        source = self.mixed()
        assistant = self.assistant()
        code, found, _ = self.run_cli('--ask-assistant', source, '--page', 2, '--text-file', '-', stdin='Harbor survey\n')
        assistant.close()
        self.assertEqual((code, found['staged']), (0, True), found)
        (request,) = assistant.requests
        self.assertEqual((request['op'], request['auto_send'], request['new_thread']), ('stage_attachment', False, True))
        self.assertEqual(request['prompt'],
                         'Summarize or answer questions about the recognized text from mixed.pdf (p. 2):')
        attached = request['attachment']
        staged = Path(attached['file_path'])
        self.assertEqual(staged.read_text(), '# mixed.pdf — Page 2\n\nHarbor survey\n')
        self.assertEqual((attached['kind'], attached['file_kind'], attached['size_bytes']),
                         ('file', 'text', staged.stat().st_size))
        self.assertEqual((stat.S_IMODE(staged.stat().st_mode), stat.S_IMODE(staged.parent.stat().st_mode)), (0o600, 0o700))
        # The broker refuses staged files with any other name or parent.
        self.assertTrue(staged.name.startswith('attach-') and staged.suffix == '.md')
        self.assertEqual(staged.parent.parent, self.runtime / 'lumen-assistant-preview')

    def test_the_broker_accepts_the_staged_file(self):
        from assistant_broker import AssistantBroker
        self.fake('Harbor survey')
        assistant = self.assistant()
        preview_ocr.stage_text_in_assistant(self.mixed(), home_dir=self.home)
        assistant.close()
        (request,) = assistant.requests
        self.assertIn('(p. 1–4)', request['prompt'])
        broker = AssistantBroker.__new__(AssistantBroker)
        broker.home_dir, broker.runtime_dir = self.home, self.runtime
        att = request['attachment']
        self.assertEqual(att['source'], 'ocr')
        text = broker._read_staged_text(att)
        Path(att['file_path']).write_text('Different document')
        with self.assertRaisesRegex(ValueError, 'changed'):
            broker._read_staged_text(att)
        self.assertIn('## Page 1\n\nTyped page\n\n## Page 2\n\nHarbor survey', text)

    def test_a_failed_hand_off_leaves_no_copy(self):
        with self.assertRaisesRegex(RuntimeError, 'not running'):
            preview_ocr.stage_text_in_assistant(self.mixed(), page=2, text='Plan')
        self.assertEqual(list((self.runtime / 'lumen-assistant-preview').iterdir()), [])
        with self.assertRaisesRegex(ValueError, 'no recognized text'):
            preview_ocr.stage_text_in_assistant(self.mixed(), page=2, text=' \n')

    # Tools

    def call(self, args=None, context=None, **options):
        options.setdefault('check_path', Path)
        return preview_ocr.dispatch_preview_ocr_mcp_tool(
            'preview_ocr_pdf_pages', args, home_dir=self.home,
            get_context=lambda bus: context if bus == PREVIEW_BUS else None, **options)

    def test_tool_reads_a_path_or_the_pdf_open_in_preview(self):
        self.fake()
        source = str(self.mixed())
        found = self.call({'path': source, 'start_page': 2, 'end_page': 2})
        self.assertEqual(found['pages'][0]['text'], 'Recognized')
        self.assertEqual(self.call(context={'path': source, 'kind': 'pdf', 'locked': False})['path'], source)
        with self.assertRaisesRegex(PermissionError, 'password-locked'):
            self.call(context={'path': source, 'kind': 'pdf', 'locked': True})
        for context in (None, {'path': '/tmp/a.png', 'kind': 'image'}):
            with self.assertRaisesRegex(ValueError, 'open a PDF'):
                self.call(context=context)

    def test_tool_obeys_the_lock_and_the_callers_path_check(self):
        self.fake()
        source = str(self.mixed())
        with self.assertRaisesRegex(PermissionError, 'Session is locked'):
            self.call({'path': source}, is_locked=lambda: True)

        def deny(path):
            raise PermissionError(f'{path} is outside')
        for args, context in (({'path': source}, None), ({}, {'path': source, 'kind': 'pdf'})):
            with self.assertRaisesRegex(PermissionError, 'outside'):
                self.call(args, context, check_path=deny)
        with self.assertRaises(ValueError):
            preview_ocr.dispatch_preview_ocr_mcp_tool('preview_other', {}, home_dir=self.home, check_path=Path,
                                                      get_context=lambda bus: None)

    def test_schema_and_outcome(self):
        (tool,) = preview_ocr.PREVIEW_OCR_MCP_TOOLS
        self.assertEqual((tool['name'], tool['tier']), ('preview_ocr_pdf_pages', preview_ocr.TIER_READ))
        self.assertEqual(set(tool['inputSchema']['properties']),
                         {'path', 'start_page', 'end_page', 'language', 'only_empty_pages'})
        self.fake()
        found = self.call({'path': str(self.mixed()), 'start_page': 2})
        outcomes = lambda result: preview_ocr.outcomes_for_preview_ocr_mcp_tool(tool['name'], {}, result)
        self.assertEqual(outcomes(found), [{'label': 'Open p. 2 in Preview', 'action': 'open_preview', 'app': 'Preview',
                                            'path': found['path'], 'page': 2, 'icon': 'document'}])
        self.assertEqual(outcomes({'ok': False}), [])


if __name__ == '__main__':
    if sys.argv[1:2] == ['--fixtures']:
        write_fixtures(sys.argv[2])
    else:
        unittest.main()
