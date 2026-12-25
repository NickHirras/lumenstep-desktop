# SPDX-License-Identifier: GPL-2.0-or-later
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import camera_mcp
from camera_mcp import CAMERA_BUS, WEBCAM_REFUSAL

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    Image = None

FONT = '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'


def photo(path, size=(320, 200), *, text='', exif=None, **options):
    """Write a white page with optional crisp text and EXIF values."""
    path.parent.mkdir(parents=True, exist_ok=True)
    image = Image.new('RGB', size, 'white')
    if text:
        ImageDraw.Draw(image).multiline_text((40, 40), text, 'black', ImageFont.truetype(FONT, 44), spacing=20)
    if exif:
        data = Image.Exif()
        for tag, value in exif.items():
            data[tag] = value
        options['exif'] = data
    image.save(path, **options)
    return path


class AssistantSocket:
    """Accept one request the way the broker does: a large state line, then read to EOF."""

    def __init__(self, path):
        self.requests = []
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(str(path))
        self.server.listen(1)
        self.server.settimeout(10)
        self.thread = threading.Thread(target=self._serve, daemon=True)
        self.thread.start()

    def _serve(self):
        with contextlib.suppress(OSError):
            peer, _ = self.server.accept()
            with peer:
                peer.sendall(b'{"state":"' + b'x' * 500_000 + b'"}\n')
                received = b''.join(iter(lambda: peer.recv(65536), b''))
            self.requests += [json.loads(line) for line in received.splitlines()]

    def close(self):
        self.thread.join(10)
        self.server.close()


class Bridge:
    """Stand in for the broker's app bridge and record what reaches Camera."""

    def __init__(self, context=None, reply=None):
        self.context, self.reply = context, reply
        self.performed, self.launched = [], []

    def perform(self, bus, operation, args):
        self.performed.append((bus, operation, args))
        return self.reply(args) if callable(self.reply) else self.reply

    def options(self):
        return {'get_context': lambda bus: self.context if bus == CAMERA_BUS else None,
                'perform': self.perform, 'launch': self.launched.append}


@unittest.skipUnless(Image, 'Pillow is not installed')
class CameraMCPTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve() / 'home'
        self.runtime = self.home.parent / 'run'
        self.pictures = self.home / 'Pictures'
        self.pictures.mkdir(parents=True)
        self.runtime.mkdir(mode=0o700)
        environment = {k: v for k, v in os.environ.items()
                       if not k.startswith(('LUMEN_CAMERA_', 'LUMEN_ASSISTANT', 'LUMEN_PERSONAL'))}
        environment.update(HOME=str(self.home), LUMEN_RUN=str(self.runtime))
        patch = mock.patch.dict(os.environ, environment, clear=True)
        patch.start()
        self.addCleanup(patch.stop)

    def extract(self, path):
        return camera_mcp.extract_photo_text_and_codes(path, home_dir=self.home)

    def call(self, name, args=None, bridge=None, **options):
        bridge = bridge or Bridge()
        options.setdefault('check_path', Path)
        return camera_mcp.dispatch_camera_mcp_tool(name, args, home_dir=self.home, **bridge.options(), **options)

    # Reading one photo

    def test_fixture_reports_upright_size_and_leaves_the_folder_alone(self):
        source = photo(self.pictures / 'turned.jpg', (300, 200), exif={0x0112: 6})
        before = source.read_bytes()
        os.environ['LUMEN_CAMERA_OCR_TEST_TEXT'] = 'Whiteboard'
        self.assertEqual(self.extract(source), {
            'ok': True, 'path': str(source), 'width': 200, 'height': 300, 'text': 'Whiteboard',
            'truncated': False, 'codes': [], 'ocr_available': True})
        fixture = self.home / 'fixture.json'
        fixture.write_text(json.dumps({'text': 'Menu', 'codes': [
            {'type': 'QR-Code', 'data': 'https://example.org', 'is_url': True}]}))
        os.environ['LUMEN_CAMERA_OCR_FIXTURE'] = str(fixture)
        found = self.extract(source)
        self.assertEqual((found['text'], found['codes'][0]['data']), ('Menu', 'https://example.org'))
        self.assertEqual(source.read_bytes(), before)
        self.assertEqual([p.name for p in self.pictures.iterdir()], ['turned.jpg'])

    def test_long_text_is_bounded(self):
        source = photo(self.pictures / 'long.png')
        os.environ['LUMEN_CAMERA_OCR_TEST_TEXT'] = 'x' * (camera_mcp.MAX_TEXT_CHARS + 5)
        found = self.extract(source)
        self.assertEqual((len(found['text']), found['truncated']), (camera_mcp.MAX_TEXT_CHARS, True))

    def test_only_owned_regular_photos_are_read(self):
        os.environ['LUMEN_CAMERA_OCR_TEST_TEXT'] = 'secret'
        real = photo(self.pictures / 'real.png')
        link = self.pictures / 'link.png'
        link.symlink_to(real)
        fifo = self.pictures / 'pipe.png'
        os.mkfifo(fifo)
        folder = self.pictures / 'folder.png'
        folder.mkdir()
        notes = self.pictures / 'notes.txt'
        notes.write_text('hello')
        damaged = self.pictures / 'damaged.png'
        damaged.write_bytes(b'not a picture')
        for path in (link, fifo, folder, notes, damaged):
            with self.subTest(path.name), self.assertRaises((OSError, ValueError)):
                self.extract(path)
        with self.assertRaises(FileNotFoundError):
            self.extract(self.pictures / 'missing.png')
        with self.assertRaises(PermissionError):
            self.extract(photo(self.home / '.ssh/key.png'))
        (self.pictures / 'keys').symlink_to(self.home / '.ssh')
        with self.assertRaises(PermissionError):
            self.extract(self.pictures / 'keys/key.png')
        with mock.patch.object(camera_mcp.os, 'getuid', return_value=os.getuid() + 1), self.assertRaises(PermissionError):
            self.extract(real)

    def test_size_limits_apply_before_decoding(self):
        source = photo(self.pictures / 'big.png')
        os.environ['LUMEN_CAMERA_OCR_TEST_TEXT'] = 'x'
        with mock.patch.object(camera_mcp, 'MAX_PHOTO_PIXELS', 1000), self.assertRaisesRegex(ValueError, 'too many pixels'):
            self.extract(source)
        os.truncate(source, camera_mcp.MAX_PHOTO_BYTES + 1)
        with self.assertRaisesRegex(ValueError, 'larger than 25 MB'):
            self.extract(source)

    def test_missing_recognizers_are_an_error_not_an_empty_photo(self):
        source = photo(self.pictures / 'page.png')
        with mock.patch.object(camera_mcp.shutil, 'which', return_value=None), \
                self.assertRaisesRegex(RuntimeError, 'tesseract-ocr'):
            self.extract(source)

    @unittest.skipUnless(shutil.which('tesseract') and os.path.exists(FONT), 'Tesseract or DejaVu is not installed')
    def test_tesseract_reads_every_format(self):
        for name in ('page.png', 'page.jpg', 'page.webp', 'page.tiff'):
            with self.subTest(name):
                found = self.extract(photo(self.pictures / name, (1000, 300), text='Launch review\nFriday 10:30'))
                self.assertIn('Launch review', found['text'])
                self.assertIn('10:30', found['text'])

    @unittest.skipUnless(shutil.which('zbarimg'), 'ZBar is not installed')
    def test_zbar_reads_a_code(self):
        source = ean13(self.pictures / 'code.png', '4006381333931')
        self.assertIn('4006381333931', [code['data'] for code in self.extract(source)['codes']])

    # Command line used by LumenCamera

    def run_cli(self, *args, **environment):
        done = subprocess.run([sys.executable, '-B', camera_mcp.__file__, *args], capture_output=True, text=True,
                              timeout=30, env={**os.environ, **environment})
        return done.returncode, json.loads(done.stdout)

    def test_command_line_always_prints_json(self):
        source = photo(self.pictures / 'page.png')
        code, found = self.run_cli('--extract-json', str(source), LUMEN_CAMERA_OCR_TEST_TEXT='Café')
        self.assertEqual((code, found['ok'], found['text']), (0, True, 'Café'))
        code, found = self.run_cli('--extract-json', str(self.pictures / 'gone.png'))
        self.assertEqual((code, found['ok']), (1, False))
        self.assertIn('no longer there', found['error'])

    def test_no_internet_socket_is_opened(self):
        source = photo(self.pictures / 'page.png', (600, 200), text='Local')

        def refuse(family=socket.AF_INET, *_, **__):
            raise AssertionError(f'opened a socket: {family}')
        with mock.patch.object(socket, 'socket', refuse):
            if not shutil.which('tesseract') and not shutil.which('zbarimg'):
                os.environ['LUMEN_CAMERA_OCR_TEST_TEXT'] = 'Local'
            self.assertTrue(self.extract(source)['ok'])

    # Assistant hand-off

    def test_assistant_gets_an_unsent_private_copy_without_metadata(self):
        source = photo(self.pictures / 'plan.jpg', (3000, 1500), exif={0x0110: 'Private Camera'})
        os.environ['LUMEN_CAMERA_OCR_TEST_TEXT'] = 'Ship on Friday'
        assistant = AssistantSocket(self.runtime / 'lumen-assistant.sock')
        self.assertTrue(camera_mcp.stage_photo_in_assistant(source, home_dir=self.home)['staged'])
        assistant.close()
        (request,) = assistant.requests
        self.assertEqual((request['op'], request['auto_send'], request['new_thread']), ('stage_attachment', False, True))
        self.assertIn('plan.jpg', request['prompt'])
        attached = request['attachment']
        copy = Path(attached['image_path'])
        self.assertEqual(attached['sha256'], hashlib.sha256(copy.read_bytes()).hexdigest())
        self.assertEqual((attached['text'], attached['width'], attached['height']), ('Ship on Friday', 2048, 1024))
        self.assertEqual(stat.S_IMODE(copy.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(copy.parent.stat().st_mode), 0o700)
        self.assertEqual(copy.parent.parent, self.runtime / 'lumen-assistant-preview')
        self.assertTrue(copy.name.startswith('inspect-'))
        self.assertEqual(list(copy.parent.iterdir()), [copy])
        with Image.open(copy) as staged:
            self.assertFalse(dict(staged.getexif()))

    def test_a_failed_hand_off_leaves_no_copy(self):
        source = photo(self.pictures / 'plan.png')
        os.environ['LUMEN_CAMERA_OCR_TEST_TEXT'] = 'Plan'
        with self.assertRaisesRegex(RuntimeError, 'not running'):
            camera_mcp.stage_photo_in_assistant(source, home_dir=self.home)
        self.assertEqual(list((self.runtime / 'lumen-assistant-preview').iterdir()), [])

    # Library

    def seed_library(self):
        photos = [
            photo(self.pictures / 'Trips/lake.jpg', (400, 300), exif={0x0110: 'Pixel 9', 0x0132: '2026:07:04 09:15:00'}),
            photo(self.pictures / 'receipt.png', (200, 500), exif={0x010E: 'Coffee order'}),
            photo(self.home / 'LumenStep/Pictures/scan.tiff'),
        ]
        for age, path in enumerate(photos):
            os.utime(path, (1_790_000_000 - age * 1000,) * 2)
        photo(self.pictures / '.hidden/secret.png')
        (self.pictures / 'alias.png').symlink_to(photos[1])
        (self.pictures / 'Loop').symlink_to(self.pictures)
        (self.pictures / 'readme.txt').write_text('no')
        return photos

    def test_library_lists_newest_first_and_searches_metadata(self):
        self.seed_library()
        find = lambda **options: [row['name'] for row in camera_mcp.list_library_photos(self.home, **options)]
        self.assertEqual(find(), ['lake.jpg', 'receipt.png', 'scan.tiff'])
        self.assertEqual(find(limit=1), ['lake.jpg'])
        for query, expected in (('trips', 'lake.jpg'), ('pixel', 'lake.jpg'), ('2026-07-04', 'lake.jpg'),
                                ('coffee', 'receipt.png'), ('SCAN', 'scan.tiff')):
            self.assertEqual(find(query=query), [expected], query)
        self.assertEqual(find(query='secret'), [])
        lake = camera_mcp.list_library_photos(self.home)[0]
        self.assertEqual((lake['width'], lake['height'], lake['date'], lake['camera_model']),
                         (400, 300, '2026-07-04 09:15', 'Pixel 9'))
        self.assertFalse([key for key in lake if 'gps' in key.lower() or 'location' in key.lower()])

    def test_library_stays_inside_allowed_folders_in_safe_mode(self):
        self.seed_library()
        find = lambda **options: [row['name'] for row in camera_mcp.list_library_photos(self.home, **options)]
        self.assertEqual(find(allowed_roots=[]), [])
        self.assertEqual(find(allowed_roots=[self.pictures / 'Trips']), ['lake.jpg'])
        self.assertEqual(len(find(allowed_roots=[], full_access=True)), 3)

    def test_listing_does_not_decode_pixels(self):
        self.seed_library()
        with mock.patch('PIL.ImageFile.ImageFile.load', side_effect=AssertionError('decoded')):
            self.assertEqual(camera_mcp.list_library_photos(self.home)[0]['width'], 400)

    # Tools

    def test_every_tool_is_refused_while_locked(self):
        for tool in camera_mcp.CAMERA_MCP_TOOLS:
            with self.subTest(tool['name']), self.assertRaisesRegex(PermissionError, 'Session is locked'):
                self.call(tool['name'], {}, is_locked=lambda: True)

    def test_webcam_requests_never_reach_camera(self):
        bridge = Bridge(context={'view_mode': 'grid'}, reply={'ok': True})
        for args in ({'mode': 'webcam'}, {'path': '/dev/video0'}, {'query': 'Webcam'}, {'name': 'webcam'},
                     {'name': 'a.png', 'start_webcam': True}, {'query': 'x', 'capture': 1}):
            with self.subTest(args):
                self.assertEqual(self.call('camera_open_photo', args, bridge), {'ok': False, 'error': WEBCAM_REFUSAL})
        refused = camera_mcp.activate_camera_outcome({'action': 'open_camera', 'path': '/dev/video0'}, **bridge.options())
        self.assertEqual(refused['error'], WEBCAM_REFUSAL)
        self.assertEqual((bridge.performed, bridge.launched), ([], []))
        self.assertNotIn('webcam', json.dumps([t['inputSchema'] for t in camera_mcp.CAMERA_MCP_TOOLS]).lower())

    def test_open_photo_uses_the_running_app_or_starts_it(self):
        lake, receipt, _ = self.seed_library()
        closed = Bridge()
        self.assertTrue(self.call('camera_open_photo', {'path': str(lake)}, closed)['launched'])
        self.assertEqual(closed.launched, [['-SelectPhoto', str(lake)]])
        running = Bridge(context={'view_mode': 'grid'}, reply={'ok': True, 'view_mode': 'loupe'})
        self.assertEqual(self.call('camera_open_photo', {'path': str(lake)}, running)['name'], 'lake.jpg')
        self.assertEqual(running.performed, [(CAMERA_BUS, 'open_photo', {'path': str(lake)})])
        # Camera does not have it open, so the library supplies the path.
        missing = Bridge(context={}, reply=lambda a: {'ok': True} if 'path' in a else {'ok': False, 'not_found': True})
        self.assertEqual(self.call('camera_open_photo', {'query': 'coffee'}, missing)['path'], str(receipt))
        self.assertFalse(self.call('camera_open_photo', {'name': 'nothing.png'})['ok'])
        self.assertFalse(self.call('camera_open_photo', {'path': str(lake)}, Bridge(context={}))['ok'])
        with self.assertRaises(ValueError):
            self.call('camera_open_photo', {})

    def test_paths_go_through_the_callers_safe_mode_check(self):
        lake = self.seed_library()[0]

        def deny(path):
            raise PermissionError(f'{path} is outside')
        for tool in ('camera_open_photo', 'camera_extract_text'):
            with self.subTest(tool), self.assertRaises(PermissionError):
                self.call(tool, {'path': str(lake)}, check_path=deny)
        focused = Bridge(context={'focused_photo': {'path': str(lake)}})
        with self.assertRaises(PermissionError):
            self.call('camera_extract_text', {}, focused, check_path=deny)
        os.environ['LUMEN_CAMERA_OCR_TEST_TEXT'] = 'Lake'
        self.assertEqual(self.call('camera_extract_text', {}, focused)['text'], 'Lake')

    def test_outcomes_offer_photos_camera_can_show(self):
        lake = self.seed_library()[0]
        offer = camera_mcp.outcomes_for_camera_mcp_tool
        (chip,) = offer('camera_open_photo', {}, {'ok': True, 'path': str(lake)})
        self.assertEqual((chip['label'], chip['action'], chip['app']), ('Open lake.jpg in Camera', 'open_camera', 'Camera'))
        self.assertEqual(offer('camera_extract_text', {}, {'ok': True, 'path': '/p/a.webp'}), [])
        self.assertEqual(offer('camera_open_photo', {}, {'ok': False, 'path': str(lake)}), [])
        listed = self.call('camera_list_photos', {})
        self.assertEqual(offer('camera_list_photos', {}, listed), [])
        self.assertEqual(len(offer('camera_list_photos', {'query': 'lake'}, listed)), 3)
        bridge = Bridge()
        self.assertTrue(camera_mcp.activate_camera_outcome(chip, **bridge.options())['ok'])
        self.assertEqual(bridge.launched, [['-SelectPhoto', str(lake)]])
        with self.assertRaisesRegex(RuntimeError, 'locked'):
            camera_mcp.activate_camera_outcome(chip, is_locked=lambda: True, **bridge.options())
        lake.unlink()
        self.assertFalse(camera_mcp.activate_camera_outcome(chip, **bridge.options())['ok'])


def ean13(path, digits, module=4):
    """Draw an EAN-13 barcode, since the test image has no code generator."""
    left = '0001101 0011001 0010011 0111101 0100011 0110001 0101111 0111011 0110111 0001011'.split()
    right = [''.join('10'[int(bit)] for bit in code) for code in left]
    parity = 'LLLLLL LLGLGG LLGGLG LLGGGL LGLLGG LGGLLG LGGGLL LGLGLG LGLGGL LGGLGL'.split()[int(digits[0])]
    bars = '101'
    for digit, side in zip(digits[1:7], parity):
        bars += left[int(digit)] if side == 'L' else right[int(digit)][::-1]
    bars += '01010' + ''.join(right[int(digit)] for digit in digits[7:]) + '101'
    image = Image.new('RGB', ((len(bars) + 24) * module, 220), 'white')
    draw = ImageDraw.Draw(image)
    for index, bar in enumerate(bars):
        if bar == '1':
            x = (index + 12) * module
            draw.rectangle((x, 20, x + module - 1, 200), 'black')
    image.save(path)
    return path


if __name__ == '__main__':
    unittest.main()
