# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless Wayland integration tests for LumenCapture offline Inspect mode."""
from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] in (['fixture'], ['session']))

import capture
import capture_cli

_HAS_PIL = importlib.util.find_spec('PIL') is not None


def _make_minimal_png(width: int = 640, height: int = 360) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', crc)

    ihdr = struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0)
    raw_row = b'\x00' + (b'\x42\x63\xeb' * width)
    idat = zlib.compress(raw_row * min(height, 4))
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', ihdr) + chunk(b'IDAT', idat) + chunk(b'IEND', b'')


# ---- Minimal ISO/IEC 18004 QR Code encoder (Version 2-L, 25x25, up to 32 bytes) ----

def _gf_mul(a: int, b: int) -> int:
    res = 0
    while b:
        if b & 1:
            res ^= a
        a <<= 1
        if a & 0x100:
            a ^= 0x11D
        b >>= 1
    return res


def _rs_encode(data: list[int], ec_len: int) -> list[int]:
    # Build generator polynomial prod_{i=0..ec_len-1} (x - alpha^i)
    gen = [1]
    alpha = 1
    for _ in range(ec_len):
        nxt = [0] * (len(gen) + 1)
        for j, coef in enumerate(gen):
            nxt[j] ^= coef
            nxt[j + 1] ^= _gf_mul(coef, alpha)
        gen = nxt
        alpha = _gf_mul(alpha, 2)
    buf = data + [0] * ec_len
    for i in range(len(data)):
        factor = buf[i]
        if factor:
            for j in range(1, len(gen)):
                buf[i + j] ^= _gf_mul(gen[j], factor)
    return buf[len(data):]


def _qr_format_bits(ec_bits: int, mask_id: int) -> int:
    data = (ec_bits << 3) | mask_id
    rem = data << 10
    for i in range(14, 9, -1):
        if rem & (1 << i):
            rem ^= 0x537 << (i - 10)
    return ((data << 10) | rem) ^ 0x5412


def make_qr_matrix(payload: str) -> list[list[bool]]:
    """Encode an ASCII/UTF-8 payload (<= 32 bytes) into a scannable Version 2-L QR matrix."""
    raw = payload.encode('utf-8')
    if len(raw) > 32:
        raise ValueError('Version 2-L supports at most 32 bytes')
    bits: list[int] = []

    def push(val: int, count: int):
        for shift in range(count - 1, -1, -1):
            bits.append((val >> shift) & 1)

    push(0b0100, 4)  # Byte mode
    push(len(raw), 8)
    for b in raw:
        push(b, 8)
    max_bits = 34 * 8
    push(0, min(4, max_bits - len(bits)))
    while len(bits) % 8:
        bits.append(0)
    data = [int(''.join(str(x) for x in bits[i:i + 8]), 2) for i in range(0, len(bits), 8)]
    pad_bytes = (0xEC, 0x11)
    idx = 0
    while len(data) < 34:
        data.append(pad_bytes[idx % 2])
        idx += 1
    codewords = data + _rs_encode(data, 10)
    stream = []
    for cw in codewords:
        for shift in range(7, -1, -1):
            stream.append((cw >> shift) & 1)
    stream.extend([0] * 7)  # Version 2 remainder bits

    size = 25
    modules: list[list[int | None]] = [[None] * size for _ in range(size)]
    reserved = [[False] * size for _ in range(size)]

    def set_fn(r: int, c: int, val: int):
        if 0 <= r < size and 0 <= c < size:
            modules[r][c] = val
            reserved[r][c] = True

    def place_finder(r0: int, c0: int):
        for dr in range(-1, 8):
            for dc in range(-1, 8):
                r, c = r0 + dr, c0 + dc
                if not (0 <= r < size and 0 <= c < size):
                    continue
                if 0 <= dr <= 6 and 0 <= dc <= 6:
                    dark = dr in (0, 6) or dc in (0, 6) or (2 <= dr <= 4 and 2 <= dc <= 4)
                    set_fn(r, c, 1 if dark else 0)
                else:
                    set_fn(r, c, 0)

    place_finder(0, 0)
    place_finder(0, size - 7)
    place_finder(size - 7, 0)

    # Alignment pattern at (18, 18)
    for dr in range(-2, 3):
        for dc in range(-2, 3):
            dark = max(abs(dr), abs(dc)) in (0, 2)
            set_fn(18 + dr, 18 + dc, 1 if dark else 0)

    # Timing patterns
    for i in range(8, size - 8):
        set_fn(6, i, 1 if i % 2 == 0 else 0)
        set_fn(i, 6, 1 if i % 2 == 0 else 0)

    # Dark module
    set_fn(size - 8, 8, 1)

    # Reserve format info cells
    for i in range(9):
        if i != 6:
            reserved[8][i] = True
            reserved[i][8] = True
    for i in range(8):
        reserved[8][size - 1 - i] = True
        reserved[size - 1 - i][8] = True

    # Place data bits in upward/downward 2-column zig-zag
    bit_i = 0
    col = size - 1
    upward = True
    while col > 0:
        if col == 6:
            col -= 1
        rows = range(size - 1, -1, -1) if upward else range(size)
        for r in rows:
            for dc in (0, -1):
                c = col + dc
                if not reserved[r][c]:
                    raw_bit = stream[bit_i] if bit_i < len(stream) else 0
                    bit_i += 1
                    # Mask 0: (r + c) % 2 == 0
                    masked = raw_bit ^ (1 if (r + c) % 2 == 0 else 0)
                    modules[r][c] = masked
        upward = not upward
        col -= 2

    # Format info (EC level L = 0b01, Mask = 0)
    fmt = _qr_format_bits(0b01, 0)
    for i in range(15):
        bit = (fmt >> i) & 1
        # Copy 1
        if i < 6:
            modules[i][8] = bit
        elif i < 8:
            modules[i + 1][8] = bit
        else:
            modules[size - 15 + i][8] = bit
        # Copy 2
        if i < 8:
            modules[8][size - 1 - i] = bit
        elif i < 9:
            modules[8][7] = bit
        else:
            modules[8][14 - i] = bit

    return [[bool(cell) for cell in row] for row in modules]


def render_qr_png(payload: str, dest: Path, *, scale: int = 7, quiet: int = 4) -> Path:
    from PIL import Image

    mat = make_qr_matrix(payload)
    n = len(mat)
    side = (n + 2 * quiet) * scale
    img = Image.new('RGB', (side, side), (255, 255, 255))
    px = img.load()
    for r, row in enumerate(mat):
        for c, dark in enumerate(row):
            if not dark:
                continue
            x0 = (c + quiet) * scale
            y0 = (r + quiet) * scale
            for dy in range(scale):
                for dx in range(scale):
                    px[x0 + dx, y0 + dy] = (0, 0, 0)
    img.save(dest, format='PNG')
    return dest


def render_synthetic_inspect_card(dest: Path, qr_url: str = 'https://lumenstep.org/docs') -> Path:
    from PIL import Image, ImageDraw, ImageFont

    img = Image.new('RGB', (720, 380), (255, 255, 255))
    draw = ImageDraw.Draw(img)
    font_candidates = [
        '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',
        '/usr/share/fonts/truetype/liberation2/LiberationSans-Bold.ttf',
    ]
    font_path = next((p for p in font_candidates if Path(p).is_file()), None)
    title_font = ImageFont.truetype(font_path, 26) if font_path else ImageFont.load_default()
    body_font = ImageFont.truetype(font_path.replace('-Bold', '') if font_path and Path(font_path.replace('-Bold', '')).is_file() else font_path, 20) if font_path else ImageFont.load_default()

    draw.text((28, 36), 'LumenStep Offline Inspect', fill=(24, 32, 48), font=title_font)
    draw.text((28, 92), 'Local OCR keeps pixels private', fill=(32, 43, 67), font=body_font)
    draw.text((28, 134), 'Zero cloud uploads ever', fill=(32, 43, 67), font=body_font)

    # Solid #4263EB swatch block (~7.2% of image area)
    draw.rectangle((28, 194, 178, 344), fill=(0x42, 0x63, 0xEB))

    # Real scannable QR code on right side
    qr_tmp = dest.with_name(dest.stem + '-qr.png')
    try:
        render_qr_png(qr_url, qr_tmp, scale=6, quiet=4)
        with Image.open(qr_tmp) as qr_img:
            img.paste(qr_img, (480, 140))
    finally:
        qr_tmp.unlink(missing_ok=True)
    img.save(dest, format='PNG')
    return dest


# ---- Unit Tests ----

class CaptureInspectUnitTests(unittest.TestCase):
    def test_safe_http_url_validation(self):
        self.assertTrue(capture.is_safe_http_url('https://lumenstep.org/docs'))
        self.assertTrue(capture.is_safe_http_url('http://example.com:8080/path?a=1'))
        for bad in (
            '',
            'javascript:alert(1)',
            'file:///etc/passwd',
            'data:text/html,<script>',
            'ftp://example.com/file',
            'https://example.com/has space',
            'https://example.com/\nnewline',
            'https://',
            'not-a-url',
        ):
            self.assertFalse(capture.is_safe_http_url(bad), f'Should reject {bad!r}')

    def test_normalize_ocr_and_lookup_term(self):
        raw = '\n  LumenStep Offline  \r\n\r\n\r\nLine two   \n\x0c'
        self.assertEqual(capture.normalize_ocr_text(raw), '  LumenStep Offline\n\nLine two')
        self.assertEqual(capture.extract_lookup_term('  "luminous",  '), 'luminous')
        self.assertEqual(capture.extract_lookup_term('First line\nSecond line'), 'First')
        self.assertEqual(capture.extract_lookup_term('   '), '')

    def test_private_temp_png_permissions(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = capture.create_private_temp_png(Path(tmp))
            try:
                mode = stat.S_IMODE(p.lstat().st_mode)
                self.assertEqual(mode, 0o600)
            finally:
                p.unlink(missing_ok=True)

    @unittest.skipUnless(_HAS_PIL, 'Pillow required')
    def test_extract_image_colors(self):
        from PIL import Image

        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            solid = d / 'solid.png'
            Image.new('RGB', (120, 80), (0x42, 0x63, 0xEB)).save(solid)
            res = capture.extract_image_colors(solid)
            self.assertEqual(res['dominant_hex'], '#4263EB')
            self.assertEqual(res['center_hex'], '#4263EB')
            self.assertEqual((res['width'], res['height']), (120, 80))

            neutral = d / 'neutral.png'
            Image.new('RGB', (120, 80), (0x20, 0x24, 0x2C)).save(neutral)
            res_n = capture.extract_image_colors(neutral)
            self.assertEqual(res_n['dominant_hex'], '#20242C')

            mixed = d / 'mixed.png'
            im = Image.new('RGB', (400, 300), (255, 255, 255))
            im.paste(Image.new('RGB', (120, 120), (0x42, 0x63, 0xEB)), (20, 140))
            im.save(mixed)
            self.assertEqual(capture.extract_image_colors(mixed)['dominant_hex'], '#4263EB')

    def test_preferences_inspect_roundtrip(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / 'capture.json'
            prefs = capture.load_preferences(True, cfg)
            self.assertFalse(prefs['inspectAutoCopy'])
            prefs.update(kind='inspect', inspectAutoCopy=True)
            capture.save_preferences(True, prefs, cfg)
            loaded = capture.load_preferences(True, cfg)
            self.assertEqual(loaded['kind'], 'inspect')
            self.assertTrue(loaded['inspectAutoCopy'])
            # Preview ignores disk config
            preview = capture.load_preferences(False, cfg)
            self.assertEqual(preview['kind'], 'screenshot')
            self.assertFalse(preview['inspectAutoCopy'])

    def test_resolve_window_target(self):
        wins = [
            {'app_id': 'LumenEditor', 'title': 'Notes.md', 'label': 'LumenEditor — Notes.md',
             'x': 100, 'y': 80, 'width': 640, 'height': 480, 'active': False},
            {'app_id': 'InspectTarget', 'title': 'Inspect Target', 'label': 'InspectTarget — Inspect Target',
             'x': 80, 'y': 90, 'width': 680, 'height': 360, 'active': True},
        ]
        self.assertEqual(capture.resolve_window_target('active', wins)['app_id'], 'InspectTarget')
        self.assertEqual(capture.resolve_window_target('lumeneditor', wins)['app_id'], 'LumenEditor')
        self.assertEqual(capture.resolve_window_target('0', wins)['app_id'], 'LumenEditor')
        sw = [{'id': 77, 'app_id': 'LumenEditor', 'title': 'Notes.md', 'x': 100, 'y': 80, 'width': 640, 'height': 480}]
        self.assertEqual(capture.resolve_window_target('77', wins, sw)['app_id'], 'LumenEditor')
        self.assertIsNone(capture.resolve_window_target('Missing', wins))

    def test_cli_region_parser(self):
        self.assertEqual(capture_cli.parse_region_arg(['10,20,300,200']), [10, 20, 300, 200])
        self.assertEqual(capture_cli.parse_region_arg(['10', '20', '300', '200']), [10, 20, 300, 200])
        for bad in (['10,20,300'], ['a,b,c,d'], ['10', '20']):
            with self.assertRaises(ValueError):
                capture_cli.parse_region_arg(bad)

    def test_summary_announcement(self):
        self.assertEqual(
            capture.inspect_summary_announcement({
                'text': 'Line one\nLine two\nLine three',
                'codes': [{'type': 'QR-Code', 'data': 'https://lumenstep.org/docs', 'is_url': True}],
                'dominant_hex': '#4263EB',
            }),
            'Recognized 3 lines of text and 1 QR code',
        )
        self.assertEqual(
            capture.inspect_summary_announcement({'text': '', 'codes': [], 'dominant_hex': '#4263EB'}),
            'No text or codes detected. Dominant color #4263EB',
        )

    def test_classify_inspect_actions_dates_emails_tables_urls_and_errors(self):
        from datetime import datetime

        fixed_now = datetime(2026, 12, 23, 9, 30)

        # 1. Dates & times -> calendar_draft (New Event…)
        iso_acts = capture.classify_inspect_actions('Architecture review on 2026-12-28', [], now=fixed_now)
        self.assertEqual(len(iso_acts), 1)
        self.assertEqual(iso_acts[0]['kind'], 'calendar_draft')
        self.assertEqual(iso_acts[0]['label'], 'New Event…')
        self.assertEqual(iso_acts[0]['date'], '2026-12-28')
        self.assertIsNone(iso_acts[0]['minute'])

        jan_acts = capture.classify_inspect_actions('Design sync Jan 15 at 2:30 PM in Room B', [], now=fixed_now)
        self.assertEqual(jan_acts[0]['kind'], 'calendar_draft')
        self.assertEqual(jan_acts[0]['date'], '2027-01-15')
        self.assertEqual(jan_acts[0]['time'], '14:30')
        self.assertEqual(jan_acts[0]['minute'], 14 * 60 + 30)

        rel_acts = capture.classify_inspect_actions('Standup Tomorrow 14:00', [], now=fixed_now)
        self.assertEqual(rel_acts[0]['kind'], 'calendar_draft')
        self.assertEqual(rel_acts[0]['date'], '2026-12-24')
        self.assertEqual(rel_acts[0]['minute'], 840)

        # 2. Emails -> mail_draft (Compose Mail…), rejecting @2x assets & git@ remotes
        mail_acts = capture.classify_inspect_actions('Reach release-team@lumenstep.org for feedback', [], now=fixed_now)
        self.assertEqual(len(mail_acts), 1)
        self.assertEqual(mail_acts[0]['kind'], 'mail_draft')
        self.assertEqual(mail_acts[0]['label'], 'Compose Mail…')
        self.assertEqual(mail_acts[0]['email'], 'release-team@lumenstep.org')
        self.assertEqual(capture.classify_inspect_actions('Asset banner@2x.png git@github.com:org/repo', [], now=fixed_now), [])

        # 3. Tables (pipe, tab, 2+ spaces, CSV) -> table_editor (Open Table in Editor)
        for sample, exp_rows, exp_cols in (
            ('| Host | CPU | RAM |\n| --- | --- | --- |\n| z16 | 11% | 4.2 GB |', 2, 3),
            ('Quarter\tRevenue\tMargin\nQ3\t$120k\t32%\nQ4\t$148k\t36%', 3, 3),
            ('PID   COMMAND    MEM\n1024  labwc      48M\n1088  python3    29M', 3, 3),
            ('Service,Port,Status\ncupsd,631,active\nsshd,22,active', 3, 3),
        ):
            t_acts = capture.classify_inspect_actions(sample, [], now=fixed_now)
            t_hit = next((a for a in t_acts if a['kind'] == 'table_editor'), None)
            self.assertIsNotNone(t_hit, f'Expected table_editor for {sample!r}, got {t_acts}')
            self.assertEqual(t_hit['label'], 'Open Table in Editor')
            self.assertEqual((t_hit['rows'], t_hit['columns']), (exp_rows, exp_cols))
            self.assertIn('| --- |', t_hit['markdown'])

        # 4. HTTP(S) URLs -> open_url only when not already decoded via ZBar QR code
        url_text = 'Read the guide at https://lumenstep.org/docs/hig.'
        u_acts = capture.classify_inspect_actions(url_text, [], now=fixed_now)
        self.assertEqual(len(u_acts), 1)
        self.assertEqual(u_acts[0]['kind'], 'open_url')
        self.assertEqual(u_acts[0]['label'], 'Open Link…')
        self.assertEqual(u_acts[0]['url'], 'https://lumenstep.org/docs/hig')
        qr_dup = [{'type': 'QR-Code', 'data': 'https://lumenstep.org/docs/hig', 'is_url': True}]
        self.assertEqual(capture.classify_inspect_actions(url_text, qr_dup, now=fixed_now), [])

        # 5. Stack traces, compiler diagnostics, crashes & panics -> explain_error
        for err_sample in (
            'Traceback (most recent call last):\n  File "shell.py", line 88\nKeyError: "output"',
            'desktop/LumenCapture.m:412:9: error: use of undeclared identifier',
            'Segmentation fault (core dumped)',
            'java.lang.NullPointerException: target is null',
            'PANIC: unrecoverable compositor frame state',
        ):
            e_acts = capture.classify_inspect_actions(err_sample, [], now=fixed_now)
            self.assertEqual(e_acts[0]['kind'], 'explain_error', f'Failed on {err_sample!r}')
            self.assertEqual(e_acts[0]['label'], 'Explain Error…')

        # Cap at 3 actions when all 5 categories appear in one region
        combo = (
            'Traceback (most recent call last):\n'
            'ValueError: failed on 2026-12-28 14:00\n'
            'Owner: ops@lumenstep.org\n'
            '| ColA | ColB |\n| 1 | 2 |\n'
            'See https://lumenstep.org/status'
        )
        capped = capture.classify_inspect_actions(combo, [], now=fixed_now)
        self.assertEqual(len(capped), 3)
        self.assertEqual([a['kind'] for a in capped], ['explain_error', 'calendar_draft', 'mail_draft'])

    def test_classify_inspect_actions_adversarial_and_malformed(self):
        self.assertEqual(capture.classify_inspect_actions('', []), [])
        self.assertEqual(capture.classify_inspect_actions(None, None), [])  # type: ignore[arg-type]
        self.assertEqual(capture.classify_inspect_actions('   \n\x00\x07\x1b  ', [None, 42, {}]), [])  # type: ignore[list-item]

        # Reject unsafe schemes, invalid dates, and ordinary prose
        adversarial = (
            'Today we discussed trial and error with no exceptions, comma after comma, without panic.\n'
            'Bad links: javascript:alert(1) file:///etc/passwd data:text/html,<script>\n'
            'Invalid dates: 2026-02-30 and 99/99/2026'
        )
        self.assertEqual(capture.classify_inspect_actions(adversarial, []), [])

        # Bounded runtime (< 50 ms) on 200 KB pathological string
        huge = ('A  B  ' * 5000 + '\n') * 7
        t0 = time.monotonic()
        res = capture.classify_inspect_actions(huge, [])
        elapsed_ms = (time.monotonic() - t0) * 1000.0
        self.assertLess(elapsed_ms, 50.0)
        self.assertLessEqual(len(res), 3)

    def test_smart_action_execution_and_image_only_assistant_handoff(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            state_home = base / 'state'
            run_dir = base / 'run'
            run_dir.mkdir(parents=True, exist_ok=True)

            chart_png = _make_minimal_png(640, 360)

            class StubAssistant:
                def __init__(self):
                    self.staged = []
                    self.shown = []

                def stage_inspect_attachment(self, **kwargs):
                    self.staged.append(kwargs)
                    return {'ok': True}

                def show(self, **kwargs):
                    self.shown.append(kwargs)
                    return True

            class StubDesktop:
                def __init__(self):
                    self.opened = []
                    self.assistant = StubAssistant()

                def open(self, app_name, args=None):
                    self.opened.append((app_name, list(args or ())))

            ctrl = capture.Capture.__new__(capture.Capture)
            ctrl.desktop = StubDesktop()
            ctrl.root = base
            ctrl.theme = ''
            ctrl.installed = False
            ctrl.personal = True
            ctrl.runtime = run_dir
            ctrl.channel = None
            ctrl.process = None
            ctrl.error = False
            ctrl.status_note = ''
            ctrl.locked = lambda: False
            ctrl.publish = lambda: None
            ctrl.close_dialog = lambda: None

            # 1. Image-only Inspect handoff (0 OCR characters, valid cropped PNG)
            ctrl.last_inspect = {
                'text': '',
                'codes': [],
                'smart_actions': [],
                'dominant_hex': '#4263EB',
                'center_hex': '#4263EB',
                'width': 640,
                'height': 360,
                'summary': 'No text or codes detected. Dominant color #4263EB',
            }
            ctrl.last_inspect_png = chart_png
            ctrl._open_inspect_in_assistant('')
            self.assertEqual(len(ctrl.desktop.assistant.staged), 1)
            staged_call = ctrl.desktop.assistant.staged[0]
            self.assertEqual(staged_call['png_bytes'], chart_png)
            self.assertEqual(staged_call['ocr_text'], '')
            self.assertEqual((staged_call['width'], staged_call['height']), (640, 360))
            self.assertEqual(staged_call['region_label'], '640×360')

            with patch.object(ctrl.desktop.assistant, 'stage_inspect_attachment',
                              side_effect=ValueError('Remove an attachment first.')), patch.object(ctrl, 'close_dialog') as close:
                ctrl._open_inspect_in_assistant('')
                close.assert_not_called()
                self.assertEqual(ctrl.status_note, 'Remove an attachment first.')
                self.assertTrue(ctrl.error)

            # 2. Smart actions dispatch locally without leaking unrelated text or auto-sending
            smart = capture.classify_inspect_actions(
                'Traceback (most recent call last):\nValueError: bad on 2026-12-28 at 14:30\nContact dev@lumenstep.org',
                [],
            )
            table_act = capture.classify_inspect_actions('| Metric | Value |\n| FPS | 60 |', [])[0]
            ctrl.last_inspect['smart_actions'] = [*smart, table_act]

            with patch.dict(os.environ, {'XDG_STATE_HOME': str(state_home)}):
                # index 0: explain_error -> opens Assistant draft without auto-sending
                ctrl._execute_inspect_smart_action(0)
                self.assertEqual(len(ctrl.desktop.assistant.shown), 1)
                err_call = ctrl.desktop.assistant.shown[0]
                self.assertEqual(err_call['prompt'], 'Explain this error and how to fix it:')
                self.assertFalse(err_call['auto_send'])
                self.assertEqual(err_call['attachment']['kind'], 'terminal_error')

                # index 1: calendar_draft -> local Calendar draft URI with date+minute only
                ctrl._execute_inspect_smart_action(1)
                self.assertEqual(
                    ctrl.desktop.opened[-1],
                    ('Calendar', ['lumen-calendar-draft:new?date=2026-12-28&minute=870']),
                )

                # index 2: mail_draft -> unsent Mail draft
                ctrl._execute_inspect_smart_action(2)
                self.assertEqual(ctrl.desktop.opened[-1], ('Mail', ['mailto:dev%40lumenstep.org']))

                # index 3: table_editor -> 0600 Markdown file in $XDG_STATE_HOME/lumenstep/drafts/
                ctrl._execute_inspect_smart_action(3)
                app_name, ed_args = ctrl.desktop.opened[-1]
                self.assertEqual(app_name, 'Editor')
                draft_file = Path(ed_args[0])
                self.assertTrue(draft_file.is_file())
                self.assertEqual(draft_file.parent, state_home / 'lumenstep/drafts')
                self.assertEqual(stat.S_IMODE(draft_file.lstat().st_mode), 0o600)
                self.assertIn('| Metric | Value |', draft_file.read_text(encoding='utf-8'))

                # 3. Recognized text is a draft that is still there after signing out, not a file of this session
                ctrl._open_inspect_in_editor('Gate B12, 14:30')
                app_name, ed_args = ctrl.desktop.opened[-1]
                draft_file = Path(ed_args[0])
                self.assertEqual((app_name, draft_file.parent), ('Editor', state_home / 'lumenstep/drafts'))
                self.assertEqual(draft_file.read_text(encoding='utf-8'), 'Gate B12, 14:30')
                self.assertEqual(stat.S_IMODE(draft_file.lstat().st_mode), 0o600)

                # 4. Look Up gives Dictionary the word, so what is starred there is kept
                ctrl._lookup_inspect_term('luminous')
                self.assertEqual(ctrl.desktop.opened[-1], ('Dictionary', ['-Define', 'luminous']))
                self.assertEqual(list(run_dir.iterdir()), [])

    @unittest.skipUnless(_HAS_PIL and shutil.which('tesseract') and shutil.which('zbarimg'), 'Pillow/tesseract/zbarimg required')
    def test_offline_inspect_image_ocr_qr_and_color(self):
        with tempfile.TemporaryDirectory() as tmp:
            card = Path(tmp) / 'inspect-card.png'
            render_synthetic_inspect_card(card, 'https://lumenstep.org/docs')
            result = capture.inspect_image(card)
            text_low = result['text'].lower()
            self.assertIn('lumenstep', text_low, result)
            self.assertIn('offline', text_low, result)
            self.assertIn('private', text_low, result)
            self.assertIn('uploads', text_low, result)
            self.assertEqual(result['dominant_hex'], '#4263EB', result)
            self.assertEqual((result['width'], result['height']), (720, 380))
            self.assertIsInstance(result['smart_actions'], list)
            urls = [c['data'] for c in result['codes'] if c.get('is_url')]
            self.assertIn('https://lumenstep.org/docs', urls, result)
            self.assertIn('QR code', result['summary'])


# ---- Headless Wayland Fixture & Session Integration Tests ----

def _fixture_window(qr_path: str):
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import GdkPixbuf, Gtk, GLib

    GLib.set_prgname('InspectTarget')
    win = Gtk.Window(title='InspectTarget')
    win.set_default_size(720, 380)
    win.set_resizable(False)
    win.override_background_color(Gtk.StateFlags.NORMAL, _gdk_rgba(1.0, 1.0, 1.0, 1.0))

    root = Gtk.Fixed()
    win.add(root)

    # Crisp white canvas with exact #4263EB color block
    area = Gtk.DrawingArea()
    area.set_size_request(720, 380)

    def draw(_w, ctx):
        ctx.set_source_rgb(1.0, 1.0, 1.0)
        ctx.paint()
        # Solid #4263EB block (150x150 = ~8.2% of window area)
        ctx.set_source_rgb(0x42 / 255.0, 0x63 / 255.0, 0xEB / 255.0)
        ctx.rectangle(28, 196, 150, 150)
        ctx.fill()
        ctx.set_source_rgb(0x18 / 255.0, 0x20 / 255.0, 0x30 / 255.0)
        ctx.select_font_face('DejaVu Sans', 0, 1)
        ctx.set_font_size(25)
        ctx.move_to(28, 62)
        ctx.show_text('LumenStep Offline Inspect')
        ctx.select_font_face('DejaVu Sans', 0, 0)
        ctx.set_font_size(20)
        ctx.move_to(28, 110)
        ctx.show_text('Local OCR keeps pixels private')
        ctx.move_to(28, 148)
        ctx.show_text('Zero cloud uploads ever')
        return False

    area.connect('draw', draw)
    root.put(area, 0, 0)

    pix = GdkPixbuf.Pixbuf.new_from_file(qr_path)
    img = Gtk.Image.new_from_pixbuf(pix)
    root.put(img, 480, 140)

    win.show_all()
    win.connect('destroy', Gtk.main_quit)
    Gtk.main()


def _gdk_rgba(r, g, b, a):
    from gi.repository import Gdk
    c = Gdk.RGBA()
    c.red, c.green, c.blue, c.alpha = r, g, b, a
    return c


def _virtual_pointer():
    import socket
    import struct

    sock = socket.socket(socket.AF_UNIX)
    sock.connect(os.path.join(os.environ['XDG_RUNTIME_DIR'], os.environ['WAYLAND_DISPLAY']))

    def send(obj, opcode, *words):
        sock.sendall(struct.pack(f'={len(words) + 2}I', obj, (8 + 4 * len(words)) << 16 | opcode, *words))

    send(1, 1, 2)
    send(1, 0, 3)
    iface = b'zwlr_virtual_pointer_manager_v1\0'
    while True:
        obj, hdr = struct.unpack('=II', sock.recv(8, socket.MSG_WAITALL))
        data = sock.recv((hdr >> 16) - 8, socket.MSG_WAITALL)
        if obj == 3:
            break
        if obj == 2 and data[8:8 + len(iface)] == iface:
            name, = struct.unpack_from('=I', data)
            padded = iface.ljust((len(iface) + 3) & ~3, b'\0')
            send(2, 0, name, len(iface), *struct.unpack(f'={len(padded) // 4}I', padded), 1, 4)
            send(4, 0, 0, 5)

    def move(x, y):
        now = int(time.monotonic() * 1000) & 0xffffffff
        send(5, 1, now, int(x), int(y), 1600, 1000)
        send(5, 4)

    def button(down):
        now = int(time.monotonic() * 1000) & 0xffffffff
        send(5, 2, now, 0x110, 1 if down else 0)
        send(5, 4)

    return sock, move, button


def _run_session():
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gtk
    from unittest.mock import patch as mock_patch

    sys.path.insert(0, '/desktop')
    import shell

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    shots_dir = Path('/shots')
    out_dir = Path('/out')
    home = Path(os.environ['HOME'])
    pics = home / 'Pictures'
    pics.mkdir(parents=True, exist_ok=True)
    for existing in list(pics.iterdir()):
        if existing.is_file():
            existing.unlink()

    qr_path = out_dir / 'fixture-qr.png'
    render_qr_png('https://lumenstep.org/docs', qr_path, scale=6, quiet=4)

    shell.GLib.set_prgname('LumenStep')
    with mock_patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    def pump(seconds: float = 0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while Gtk.events_pending():
                Gtk.main_iteration_do(False)
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.02)
        if cond is not None:
            raise AssertionError(f'Condition timed out; state={desktop.capture.state}, note={desktop.capture.status_note}')

    def run_cli(*args, expect_rc: int = 0):
        cmd = ['/usr/bin/lumen-capture', *args]
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        deadline = time.monotonic() + 30
        while proc.poll() is None and time.monotonic() < deadline:
            pump(0.05)
        if proc.poll() is None:
            proc.kill()
            raise AssertionError(f'CLI timed out: {args}')
        stdout, stderr = proc.communicate(timeout=2)
        assert proc.returncode == expect_rc, f'{args} rc={proc.returncode} out={stdout!r} err={stderr!r}'
        return stdout, stderr

    def read_clipboard() -> str:
        res = subprocess.run(['wl-paste', '-n'], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=4)
        assert res.returncode == 0, res.stderr
        return res.stdout

    def snap_windows() -> list[dict]:
        p = runtime / 'lumen-windows'
        return json.loads(p.read_text(encoding='utf-8')) if p.is_file() else []

    def crop_window(app_id: str, dest: Path):
        wins = snap_windows()
        w = next(x for x in wins if x['app_id'] == app_id)
        pad = 12
        gx = max(0, w['x'] - pad)
        gy = max(0, w['y'] - pad)
        gw = min(1600 - gx, w['width'] + 2 * pad)
        gh = min(1000 - gy, w['height'] + 2 * pad)
        subprocess.run(['grim', '-g', f'{gx},{gy} {gw}x{gh}', str(dest)], check=True)

    pump(0.8, lambda: desktop.capture.cli is not None)
    sock, move, button = _virtual_pointer()
    fixture = subprocess.Popen([sys.executable, '-B', __file__, 'fixture', str(qr_path)])

    try:
        pump(5.0, lambda: any(w['app_id'] == 'InspectTarget' for w in snap_windows()))
        pump(0.5)
        target_win = next(w for w in snap_windows() if w['app_id'] == 'InspectTarget')
        print(f'[inspect-test] Fixture window at {target_win}', flush=True)

        # 1. CLI: lumen-capture inspect --window InspectTarget --json
        stdout, _ = run_cli('inspect', '--window', 'InspectTarget', '--json')
        data = json.loads(stdout)
        print(f'[inspect-test] CLI --window JSON: {data}', flush=True)
        assert 'lumenstep' in data['text'].lower(), data
        assert 'offline' in data['text'].lower(), data
        assert 'private' in data['text'].lower(), data
        assert 'uploads' in data['text'].lower(), data
        assert any(c['data'] == 'https://lumenstep.org/docs' and c['is_url'] for c in data['codes']), data
        assert 'smart_actions' in data and isinstance(data['smart_actions'], list), data
        assert data['dominant_hex'] == '#4263EB', data
        assert data['width'] >= 680 and data['height'] >= 360, data
        assert not list(pics.iterdir()), f'CLI inspect must not save to Pictures: {list(pics.iterdir())}'
        assert not list(runtime.glob('.lumen-inspect-*')), 'Temp inspect files leaked!'

        # 2. CLI: comma-separated --region X,Y,W,H --copy with plain-text stdout
        rx, ry, rw, rh = target_win['x'], target_win['y'], target_win['width'], target_win['height']
        plain_out, _ = run_cli('inspect', '--region', f'{rx},{ry},{rw},{rh}', '--copy')
        assert 'lumenstep' in plain_out.lower(), plain_out
        pump(0.2)
        clip = read_clipboard()
        assert 'lumenstep' in clip.lower(), repr(clip)

        # 3. CLI: --output HEADLESS-1 --json and missing --window rejection
        out_json, _ = run_cli('inspect', '--output', 'HEADLESS-1', '--json')
        out_data = json.loads(out_json)
        assert out_data['width'] == 1600 and out_data['height'] == 1000, out_data
        assert any(c['data'] == 'https://lumenstep.org/docs' for c in out_data['codes']), out_data
        err_out, _ = run_cli('inspect', '--window', 'NoSuchWindow', '--json', expect_rc=1)
        assert 'error' in json.loads(err_out), err_out
        print('[inspect-test] 1-3. CLI inspect (--window, --region comma + --copy, --output, invalid) PASSED', flush=True)

        # 4. Interactive UI: open via Print Screen, switch to Inspect with 'I', inspect InspectTarget window
        subprocess.run(['wtype', '-k', 'Print'], check=True)
        pump(4.0, lambda: desktop.capture.channel is not None and any(w['app_id'] == 'LumenCapture' for w in snap_windows()))
        pump(0.5)
        subprocess.run(['wtype', '-k', 'i'], check=True)
        pump(2.0, lambda: desktop.capture.prefs['kind'] == 'inspect')
        subprocess.run(['wtype', '-k', '2'], check=True)
        pump(2.0, lambda: desktop.capture.prefs['mode'] == 'window')
        pump(0.4)
        # Start window picker with Return and click the InspectTarget window
        subprocess.run(['wtype', '-k', 'Return'], check=True)
        pump(3.0, lambda: desktop.capture.state == 'picking')
        pump(0.3)
        move(target_win['x'] + target_win['width'] // 2, target_win['y'] + target_win['height'] // 2)
        pump(0.2)
        button(True)
        pump(0.08)
        button(False)

        pump(12.0, lambda: desktop.capture.last_inspect is not None and desktop.capture.state == 'idle')
        pump(0.6, lambda: desktop.capture.channel is not None and any(w['app_id'] == 'LumenCapture' for w in snap_windows()))
        res = desktop.capture.last_inspect
        print(f'[inspect-test] UI inspect result: {res}', flush=True)
        assert 'lumenstep' in res['text'].lower(), res
        assert any(c['data'] == 'https://lumenstep.org/docs' and c['is_url'] for c in res['codes']), res
        assert res['dominant_hex'] == '#4263EB', res
        assert 'Recognized' in desktop.capture.status_note and 'QR code' in desktop.capture.status_note, desktop.capture.status_note
        assert not list(pics.iterdir()), f'UI inspect must not save to Pictures: {list(pics.iterdir())}'
        assert not list(runtime.glob('.lumen-inspect-*')), 'Temp inspect files leaked after UI inspect!'

        # Capture Light mode screenshots after spring animations settle and cursor parks clear
        move(20, 20)
        pump(0.6)
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / 'capture-inspect-light.png')], check=True)
        crop_window('LumenCapture', shots_dir / 'capture-inspect-dialog-light.png')
        print('[inspect-test] 4. Interactive Window inspect & Light screenshots PASSED', flush=True)

        # 5. Exercise Copy Hex, Copy Link, and Copy Text via actual button clicks inside LumenCapture
        cw = next(w for w in snap_windows() if w['app_id'] == 'LumenCapture')
        # Header = 48, margin x = 16, delay ends at 236, secGap = 12 -> optionsY = 248, cardY = 284, rowY = 292
        def click_at(x, y):
            move(x, y)
            pump(0.08)
            button(True)
            pump(0.08)
            button(False)
            pump(0.45)

        click_at(cw['x'] + 164, cw['y'] + 48 + 292 + 16)
        assert read_clipboard().strip() == '#4263EB', repr(read_clipboard())
        # Copy Link: codeY = 292 + 36 = 328; btnEnd = 16 + 488 - 4 = 500; OpenLink = 94; CopyLink = 90
        click_at(cw['x'] + 500 - 94 - 4 - 45, cw['y'] + 48 + 328 + 18)
        assert read_clipboard().strip() == 'https://lumenstep.org/docs', repr(read_clipboard())
        # Copy Text: actY = 284 + 228 - 8 - 32 = 472; Copy Text at x = 16 + 8 + 48 = 72
        click_at(cw['x'] + 72, cw['y'] + 48 + 472 + 16)
        assert 'lumenstep' in read_clipboard().lower(), repr(read_clipboard())
        print('[inspect-test] 5. Copy Hex, Copy Link, and Copy Text buttons PASSED', flush=True)

        # 6. Close and reopen -> session memory preserves result card
        subprocess.run(['wtype', '-k', 'Escape'], check=True)
        pump(2.0, lambda: desktop.capture.channel is None)
        subprocess.run(['wtype', '-k', 'Print'], check=True)
        pump(3.0, lambda: desktop.capture.channel is not None and any(w['app_id'] == 'LumenCapture' for w in snap_windows()))
        pump(0.5)
        assert desktop.capture.last_inspect is not None

        # 7. Switch to Dark mode and capture Dark screenshots
        desktop.toggle_scheme()
        move(20, 20)
        pump(0.8)
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / 'capture-inspect-dark.png')], check=True)
        crop_window('LumenCapture', shots_dir / 'capture-inspect-dialog-dark.png')
        desktop.toggle_scheme()
        pump(0.5)
        print('[inspect-test] 6-7. Session memory & Dark screenshots PASSED', flush=True)

        # 8. Look Up opens Dictionary at the word and leaves no file with it behind
        desktop.capture._lookup_inspect_term('luminous')
        pump(2.0, lambda: any(w['app_id'] == 'LumenDictionary' for w in snap_windows()))
        assert any(w['app_id'] == 'LumenDictionary' for w in snap_windows())
        assert not (runtime / 'lumen-dict-lookup.plist').exists()
        subprocess.run(['wlrctl', 'toplevel', 'close', 'app_id:LumenDictionary'], check=False)
        pump(0.8)
        print('[inspect-test] 8. Dictionary Look Up PASSED', flush=True)

        # 9. Region inspection via drag + Reduce Motion mode toggles
        rm_flag = runtime / 'lumen-reduced-motion'
        rm_flag.touch()
        try:
            subprocess.run(['wtype', '-k', 'Print'], check=True)
            pump(3.0, lambda: desktop.capture.channel is not None)
            pump(0.4)
            subprocess.run(['wtype', '-k', 's'], check=True)
            pump(0.2)
            subprocess.run(['wtype', '-k', 'r'], check=True)
            pump(0.2)
            subprocess.run(['wtype', '-k', 'i'], check=True)
            pump(0.2)
            subprocess.run(['wtype', '-k', '1'], check=True)
            pump(0.3)
            assert desktop.capture.prefs['kind'] == 'inspect' and desktop.capture.prefs['mode'] == 'selection'
            subprocess.run(['wtype', '-k', 'Return'], check=True)
            pump(3.0, lambda: desktop.capture.state == 'picking')
            pump(0.3)
            move(rx + 12, ry + 12)
            button(True)
            pump(0.08)
            move(rx + rw - 12, ry + rh - 12)
            pump(0.15)
            button(False)
            pump(12.0, lambda: desktop.capture.state == 'idle' and desktop.capture.channel is not None)
            assert 'lumenstep' in (desktop.capture.last_inspect or {}).get('text', '').lower()
            assert not list(pics.iterdir()), 'Region inspect must not write to Pictures!'
        finally:
            rm_flag.unlink(missing_ok=True)
        print('[inspect-test] 9. Region drag inspect & Reduce Motion PASSED', flush=True)

        # 10. Screen-lock clears session memory immediately
        lock_file = runtime / 'locked'
        lock_file.touch()
        try:
            pump(1.5, lambda: desktop.capture.last_inspect is None and desktop.capture.last_inspect_png is None)
        finally:
            lock_file.unlink(missing_ok=True)
        desktop.capture.close_dialog()
        pump(0.4)
        print('[inspect-test] 10. Screen-lock memory clear PASSED', flush=True)

        # Check logs for unexpected errors
        labwc_log = out_dir / 'labwc.log'
        if labwc_log.is_file():
            content = labwc_log.read_text(encoding='utf-8', errors='replace')
            for needle in ('Traceback', 'Gtk-CRITICAL', 'unrecognized selector'):
                assert needle not in content, f'Found {needle!r} in labwc.log:\n{content[-1200:]}'
    finally:
        desktop.capture.shutdown()
        sock.close()
        fixture.terminate()
        try:
            fixture.wait(timeout=3)
        except subprocess.TimeoutExpired:
            fixture.kill()


if __name__ == '__main__':
    if len(sys.argv) >= 2 and sys.argv[1] == 'unit':
        res = unittest.TextTestRunner(verbosity=2).run(
            unittest.defaultTestLoader.loadTestsFromTestCase(CaptureInspectUnitTests)
        )
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if len(sys.argv) >= 3 and sys.argv[1] == 'fixture':
        _fixture_window(sys.argv[2])
        raise SystemExit(0)
    if len(sys.argv) >= 2 and sys.argv[1] == 'session':
        _run_session()
        raise SystemExit(0)
    unittest.main()
