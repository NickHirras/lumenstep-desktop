# SPDX-License-Identifier: GPL-2.0-or-later
"""Screenshot and screencast service bridge, panel indicator and overlays."""
from __future__ import annotations

from collections import Counter
import colorsys
from concurrent.futures import ThreadPoolExecutor
import csv
import ctypes
from datetime import datetime, timedelta
import errno
from io import BytesIO
import json
import math
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import stat
import struct
import subprocess
import sys
import threading
import time
from urllib.parse import quote, urlsplit
import uuid

import media
from demo_mode import DemoMode
from capture_cli import CaptureServer, target as capture_target
from notifications import CAPTURE

try:
    import gi
    gi.require_version('Gtk', '3.0')
    gi.require_version('Gdk', '3.0')
    gi.require_version('GtkLayerShell', '0.1')
    gi.require_version('Pango', '1.0')
    from gi.repository import Gtk, Gdk, Gio, GLib, GtkLayerShell as Layer, Pango
except (ImportError, ValueError):  # pragma: no cover - headless unit env without GTK
    Gtk = Gdk = Gio = GLib = Layer = Pango = None

try:
    import cairo
except ImportError:  # pragma: no cover
    cairo = None

VALID_MODES = ('selection', 'window', 'screen')
VALID_KINDS = ('screenshot', 'recording', 'inspect')
VALID_DELAYS = (0, 3, 5, 10)
DEFAULT_AUDIO_MONITOR = '@DEFAULT_MONITOR@'
CONFIG_FILE = Path.home() / '.config/lumenstep-capture.json'
INSPECT_MAX_IMAGE_BYTES = 16 * 1024 * 1024
INSPECT_HEX_RE = re.compile(r'^#[0-9A-Fa-f]{6}$')
SCROLL_MAX_HEIGHT = 16000
SCROLL_MAX_PIXELS = 24_000_000
SCROLL_MAX_STEPS = 48
SCROLL_MAX_SECONDS = 25.0
MIN_RECORDING_START_FREE_BYTES = 64 * 1024 * 1024
MIN_RECORDING_CONTINUE_FREE_BYTES = 48 * 1024 * 1024

# Low-latency broadcast microphone AGC chain:
# 1. Sub-bass / desk-thump rumble cut (4th-order 80 Hz Butterworth high-pass)
# 2. Gentle downward expander / noise gate (-43 dBFS, -15 dB floor) so silent
#    coding pauses and light typing never pump background room noise
# 3. Sliding-Gaussian Dynamic Audio Normalizer (+24 dB max gain toward -14 dBFS
#    RMS, thresholded at -40 dBFS with immediate boundary start)
# 4. Soft-knee 3:1 vocal compressor + makeup gain for uniform syllable presence
# 5. True -1.0 dBFS brickwall lookahead safety limiter (level=false)
MIC_AGC_FILTER = (
    'aresample=async=1000:first_pts=0,'
    'highpass=f=80:poles=2,'
    'highpass=f=80:poles=2,'
    'agate=threshold=0.007:ratio=2.8:range=0.18:attack=5:release=220:knee=4,'
    'dynaudnorm=framelen=125:gausssize=7:peak=0.90:maxgain=16:targetrms=0.20:threshold=0.010:altboundary=1,'
    'acompressor=threshold=0.22:ratio=3.0:attack=8:release=140:makeup=1.35:knee=4,'
    'alimiter=limit=0.891:attack=5:release=50:level=false'
)
AUDIO_SYNC_FILTER = 'aresample=async=1000:first_pts=0'

_HYBRID_FLAGS_CACHE: str | None = None


def default_pictures_dir(env=None) -> Path:
    env = os.environ if env is None else env
    explicit = env.get('LUMEN_PICTURES')
    if explicit and explicit.startswith('/'):
        return Path(explicit)
    home = Path(env.get('HOME') or str(Path.home()))
    if shutil.which('xdg-user-dir'):
        try:
            out = subprocess.check_output(
                ['xdg-user-dir', 'PICTURES'], text=True, timeout=2,
                stderr=subprocess.DEVNULL, env=dict(env)
            ).strip()
            if out.startswith('/') and out != str(home):
                return Path(out)
        except (OSError, subprocess.SubprocessError):
            pass
    return home / 'Pictures'


def default_videos_dir(env=None) -> Path:
    env = os.environ if env is None else env
    explicit = env.get('LUMEN_VIDEOS')
    if explicit and explicit.startswith('/'):
        return Path(explicit)
    home = Path(env.get('HOME') or str(Path.home()))
    if shutil.which('xdg-user-dir'):
        try:
            out = subprocess.check_output(
                ['xdg-user-dir', 'VIDEOS'], text=True, timeout=2,
                stderr=subprocess.DEVNULL, env=dict(env)
            ).strip()
            if out.startswith('/') and out != str(home):
                return Path(out)
        except (OSError, subprocess.SubprocessError):
            pass
    return home / 'Videos'


def unique_capture_path(directory: Path, kind: str, now: datetime | None = None) -> Path:
    """Return a non-colliding timestamped PNG or MP4 path inside `directory`."""
    stamp = (now or datetime.now()).strftime('%Y-%m-%d %H-%M-%S')
    prefix = 'Screencast' if kind == 'recording' else 'Screenshot'
    ext = '.mp4' if kind == 'recording' else '.png'
    candidate = directory / f'{prefix} {stamp}{ext}'
    index = 2
    while os.path.lexists(candidate):
        candidate = directory / f'{prefix} {stamp} ({index}){ext}'
        index += 1
    return candidate


def publish_screenshot(part: Path, destination: Path):
    """Publish a completed PNG without replacing a file created during capture."""
    # Both paths share a directory. Linux RENAME_NOREPLACE also works on
    # removable filesystems that cannot hard-link the temporary file.
    rename = ctypes.CDLL(None, use_errno=True).renameat2
    at_fdcwd, no_replace = -100, 1
    if rename(at_fdcwd, os.fsencode(part), at_fdcwd, os.fsencode(destination), no_replace) == 0:
        return
    error = ctypes.get_errno()
    if error not in (errno.EINVAL, errno.EOPNOTSUPP, errno.ENOSYS):
        raise OSError(error, os.strerror(error), destination)
    os.link(part, destination)
    part.unlink()


def clamp_region(region: tuple[int, int, int, int], bounds: tuple[int, int, int, int] | None):
    x, y, w, h = (int(v) for v in region)
    if w < 0:
        x, w = x + w, -w
    if h < 0:
        y, h = y + h, -h
    if bounds:
        bx, by, bw, bh = bounds
        x1 = max(bx, x)
        y1 = max(by, y)
        x2 = min(bx + bw, x + w)
        y2 = min(by + bh, y + h)
        x, y, w, h = x1, y1, max(0, x2 - x1), max(0, y2 - y1)
    return (x, y, w, h)


def rect_intersects(
    a: tuple[float, float, float, float],
    b: tuple[float, float, float, float],
) -> bool:
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    return aw > 0 and ah > 0 and bw > 0 and bh > 0 and ax < bx + bw and ax + aw > bx and ay < by + bh and ay + ah > by


def clamp_region_to_outputs(
    region: tuple[int, int, int, int],
    outputs: list[dict] | None,
) -> tuple[int, int, int, int]:
    """Clamp a global logical region to the bounding box of the outputs it intersects."""
    norm = clamp_region(region, None)
    if not outputs or norm[2] <= 0 or norm[3] <= 0:
        return norm
    hits = [
        o for o in outputs
        if rect_intersects(norm, (o['x'], o['y'], o['width'], o['height']))
    ]
    pool = hits or outputs
    min_x = min(int(o['x']) for o in pool)
    min_y = min(int(o['y']) for o in pool)
    max_x = max(int(o['x']) + int(o['width']) for o in pool)
    max_y = max(int(o['y']) + int(o['height']) for o in pool)
    return clamp_region(norm, (min_x, min_y, max_x - min_x, max_y - min_y))


def region_from_points(
    start: tuple[float, float],
    end: tuple[float, float],
    outputs: list[dict] | None = None,
) -> tuple[int, int, int, int]:
    """Build a normalized global logical region from two global pointer coordinates."""
    x1 = int(round(min(start[0], end[0])))
    y1 = int(round(min(start[1], end[1])))
    x2 = int(round(max(start[0], end[0])))
    y2 = int(round(max(start[1], end[1])))
    return clamp_region_to_outputs((x1, y1, max(0, x2 - x1), max(0, y2 - y1)), outputs)


def primary_output_for_region(
    region: tuple[int, int, int, int],
    outputs: list[dict] | None,
) -> str | None:
    """Return the name of the output with the largest overlap with global `region`."""
    if not outputs:
        return None
    rx, ry, rw, rh = clamp_region(region, None)
    best_name = None
    best_area = 0
    for out in outputs:
        ox, oy, ow, oh = int(out['x']), int(out['y']), int(out['width']), int(out['height'])
        ix = max(0, min(rx + rw, ox + ow) - max(rx, ox))
        iy = max(0, min(ry + rh, oy + oh) - max(ry, oy))
        area = ix * iy
        if area > best_area and out.get('name'):
            best_area = area
            best_name = str(out['name'])
    return best_name


def even_dimensions(width: int, height: int) -> tuple[int, int]:
    w = max(2, int(width) & ~1)
    h = max(2, int(height) & ~1)
    return w, h


def parse_windows_snapshot(path: Path) -> list[dict]:
    """Read visible windows in top-to-bottom stacking order from labwc."""
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return []
    if not isinstance(raw, list):
        return []
    windows = []
    for item in raw:
        if not isinstance(item, dict):
            continue
        app_id = str(item.get('app_id') or '')
        if app_id == 'LumenCapture':
            continue
        try:
            x = int(item['x'])
            y = int(item['y'])
            w = int(item['width'])
            h = int(item['height'])
        except (KeyError, TypeError, ValueError):
            continue
        if w <= 0 or h <= 0:
            continue
        title = str(item.get('title') or app_id or 'Window')
        label = title if (not app_id or app_id.lower() in title.lower()) else f'{app_id} — {title}'
        windows.append({
            'app_id': app_id,
            'title': title,
            'label': label,
            'x': x,
            'y': y,
            'width': w,
            'height': h,
            'active': bool(item.get('active')),
        })
    return windows


def window_at_point(windows: list[dict], x: float, y: float) -> dict | None:
    """Return the topmost window covering global logical point (x, y)."""
    for win in windows:
        if win['x'] <= x < win['x'] + win['width'] and win['y'] <= y < win['y'] + win['height']:
            return win
    return None


def match_window(windows: list[dict], target: dict | None) -> dict | None:
    """Find the closest live window matching `target` (disambiguates identical titles across displays)."""
    if not target or not windows:
        return None
    tx, ty = int(target.get('x', 0)), int(target.get('y', 0))
    tw, th = int(target.get('width', 0)), int(target.get('height', 0))

    def distance(win: dict) -> int:
        return (
            abs(int(win['x']) - tx)
            + abs(int(win['y']) - ty)
            + abs(int(win['width']) - tw)
            + abs(int(win['height']) - th)
        )

    exact_title = [
        w for w in windows
        if w.get('app_id') == target.get('app_id') and w.get('title') == target.get('title')
    ]
    if exact_title:
        return min(exact_title, key=distance)
    same_app = [w for w in windows if target.get('app_id') and w.get('app_id') == target.get('app_id')]
    if same_app:
        return min(same_app, key=distance)
    return None


def discover_webcams(sysfs_root: str | Path = '/sys/class/video4linux') -> list[dict]:
    """Passively enumerate V4L2 video nodes via sysfs without opening hardware."""
    return media.discover_webcams(sysfs_root)


def discover_outputs() -> list[dict]:
    """Query enabled Wayland outputs via wlr-randr."""
    if not shutil.which('wlr-randr'):
        return []
    try:
        raw = subprocess.check_output(
            ['wlr-randr', '--json'], text=True, timeout=3,
            stderr=subprocess.DEVNULL, env=dict(os.environ, LC_ALL='C.UTF-8')
        )
        items = json.loads(raw)
        outputs = []
        for item in items:
            if not item.get('enabled'):
                continue
            pos = item.get('position') or {}
            modes = item.get('modes') or []
            current = next((m for m in modes if m.get('current')), modes[0] if modes else {})
            raw_scale = float(item.get('scale') or 1.0)
            scale_num = max(1, round(raw_scale * 120))
            scale = scale_num / 120.0
            pw = int(current.get('width') or 0)
            ph = int(current.get('height') or 0)
            transform = str(item.get('transform') or 'normal')
            if '90' in transform or '270' in transform:
                pw, ph = ph, pw
            lw = max(1, (pw * 120) // scale_num if (pw * 120) % scale_num == 0 else round((pw * 120) / scale_num)) if pw else 0
            lh = max(1, (ph * 120) // scale_num if (ph * 120) % scale_num == 0 else round((ph * 120) / scale_num)) if ph else 0
            name = str(item.get('name') or '')
            if name and lw > 0 and lh > 0:
                outputs.append({
                    'name': name,
                    'x': int(pos.get('x') or 0),
                    'y': int(pos.get('y') or 0),
                    'width': lw,
                    'height': lh,
                    'scale': scale,
                    'label': f'{name} ({lw} × {lh})',
                })
        return outputs
    except (OSError, subprocess.SubprocessError, ValueError, TypeError):
        return []


def sample_color(region, outputs):
    """Read exactly one logical pixel without cursor, file or clipboard."""
    x, y, w, h = region
    if (w, h) != (1, 1) or not any(o['x'] <= x < o['x'] + o['width'] and
                                  o['y'] <= y < o['y'] + o['height'] for o in outputs):
        raise ValueError('Invalid sample point')
    if discover_outputs() != outputs:
        raise ValueError('Display layout changed')
    data = subprocess.check_output(['grim', '-s', '1', '-g', f'{x},{y} 1x1', '-t', 'ppm', '-'], timeout=3)
    if not re.fullmatch(rb'P6\s+1\s+1\s+255\s...', data, re.DOTALL):
        raise ValueError('Expected one RGB pixel')
    return '#' + data[-3:].hex().upper()


def is_safe_http_url(value: str) -> bool:
    """Allow only clean http:// and https:// URLs with no control chars or whitespace."""
    if not isinstance(value, str) or not value or len(value) > 4096:
        return False
    if any(ord(ch) < 0x20 or ord(ch) == 0x7f or ch.isspace() for ch in value):
        return False
    try:
        parts = urlsplit(value)
    except ValueError:
        return False
    return parts.scheme.lower() in ('http', 'https') and bool(parts.netloc)


def normalize_ocr_text(raw: str) -> str:
    """Clean Tesseract output while preserving readable line structure."""
    if not raw:
        return ''
    cleaned = raw.replace('\x0c', '').replace('\r\n', '\n').replace('\r', '\n')
    lines = [line.rstrip(' \t') for line in cleaned.split('\n')]
    collapsed: list[str] = []
    blank_run = 0
    for line in lines:
        if not line.strip():
            blank_run += 1
            if blank_run <= 1 and collapsed:
                collapsed.append('')
        else:
            blank_run = 0
            collapsed.append(line)
    while collapsed and not collapsed[-1].strip():
        collapsed.pop()
    return '\n'.join(collapsed).strip('\n')


def extract_lookup_term(text: str) -> str:
    """Extract a concise search term from selected or recognized OCR text."""
    if not isinstance(text, str):
        return ''
    s = text.strip()
    if not s:
        return ''
    first_line = next((ln.strip() for ln in s.splitlines() if ln.strip()), '')
    if not first_line:
        return ''
    tokens = first_line.split()
    candidate = tokens[0] if len(s.splitlines()) > 1 or len(tokens) > 3 else first_line
    candidate = candidate.strip('.,;:!?"\'()[]{}<>`~')
    if not candidate:
        candidate = first_line.strip('.,;:!?"\'()[]{}<>`~')
    return candidate[:64].strip()


def create_private_temp_png(runtime_dir: Path) -> Path:
    """Atomically create a 0600 temporary PNG placeholder inside `runtime_dir`."""
    runtime_dir = Path(runtime_dir)
    runtime_dir.mkdir(parents=True, exist_ok=True)
    for _ in range(16):
        path = runtime_dir / f'.lumen-inspect-{os.urandom(8).hex()}.png'
        try:
            fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            os.close(fd)
            return path
        except FileExistsError:
            continue
    raise OSError(errno.EEXIST, 'Could not allocate private inspect buffer')


def _read_exact(stream, size: int) -> bytes:
    buf = bytearray()
    while len(buf) < size:
        chunk = stream.read(size - len(buf))
        if not chunk:
            break
        buf.extend(chunk)
    return bytes(buf)


def _capture_single_screencopy_png(
    dest_path: Path,
    *,
    helper_path: Path,
    region: tuple[int, int, int, int] | None,
    output_name: str | None,
    timeout: float = 6.0,
) -> bool:
    """Capture one cursor-free frame using `lumen-screencopy` directly into `dest_path` (0600)."""
    from PIL import Image

    probe_cmd = build_screencopy_command(
        helper_path, pointer=False, fps=10, region=region, output_name=output_name, probe=True
    )
    probe_raw = subprocess.check_output(
        probe_cmd, text=True, timeout=timeout, stderr=subprocess.DEVNULL
    ).strip()
    w_s, h_s, pixfmt = probe_raw.split()
    w, h = int(w_s), int(h_s)
    if w < 1 or h < 1 or w > 16384 or h > 16384 or w * h > 24_000_000:
        return False
    raw_modes = {
        'bgr0': ('RGBA', 'BGRX'),
        'rgb0': ('RGBA', 'RGBX'),
        'abgr': ('RGBA', 'ABGR'),
        'argb': ('RGBA', 'ARGB'),
    }
    if pixfmt not in raw_modes:
        return False
    cap_cmd = build_screencopy_command(
        helper_path, pointer=False, fps=10, region=region, output_name=output_name, probe=False
    )
    expected = w * h * 4
    proc = subprocess.Popen(
        cap_cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
    )
    try:
        assert proc.stdout is not None
        raw = _read_exact(proc.stdout, expected)
    finally:
        if proc.poll() is None:
            try:
                proc.send_signal(signal.SIGINT)
                proc.wait(timeout=2)
            except (OSError, subprocess.TimeoutExpired):
                proc.kill()
                proc.wait(timeout=2)
        if proc.stdout:
            try:
                proc.stdout.close()
            except OSError:
                pass
    if len(raw) != expected:
        return False
    _, raw_mode = raw_modes[pixfmt]
    if raw_mode in ('BGRX', 'RGBX'):
        img = Image.frombytes('RGB', (w, h), raw, 'raw', raw_mode)
    elif raw_mode == 'ABGR':
        # memory bytes: [pad/a, b, g, r] -> swap into RGB
        img = Image.frombytes('RGBA', (w, h), raw, 'raw', 'RGBA')
        _, b, g, r = img.split()
        img = Image.merge('RGB', (r, g, b))
    else:
        # memory bytes: [pad/a, r, g, b]
        img = Image.frombytes('RGBA', (w, h), raw, 'raw', 'RGBA')
        _, r, g, b = img.split()
        img = Image.merge('RGB', (r, g, b))
    fd = os.open(dest_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'wb') as out:
        img.save(out, format='PNG')
    os.chmod(dest_path, 0o600)
    return dest_path.is_file() and dest_path.stat().st_size > 0


def capture_inspect_png(
    dest_path: Path,
    *,
    mode: str,
    region: tuple[int, int, int, int] | None,
    output_name: str | None,
    outputs: list[dict] | None,
    helper_path: Path | None = None,
    timeout: float = 10.0,
) -> None:
    """Capture a private cursor-free PNG for offline inspection, never touching ~/Pictures."""
    dest_path = Path(dest_path)
    single_output = output_name
    can_use_screencopy = False
    if helper_path is not None and Path(helper_path).is_file() and os.access(helper_path, os.X_OK):
        if region is None:
            can_use_screencopy = bool(single_output or (outputs and len(outputs) == 1))
            if not single_output and outputs and len(outputs) == 1:
                single_output = outputs[0]['name']
        elif outputs:
            rx, ry, rw, rh = region
            corners = [(px, py) for px in (rx, rx + rw - 1) for py in (ry, ry + rh - 1)]
            host = next(
                (o for o in outputs if all(
                    o['x'] <= px < o['x'] + o['width'] and o['y'] <= py < o['y'] + o['height']
                    for px, py in corners
                )),
                None,
            )
            if host is not None:
                single_output = host['name']
                can_use_screencopy = True

    if can_use_screencopy:
        try:
            if _capture_single_screencopy_png(
                dest_path,
                helper_path=Path(helper_path),
                region=region,
                output_name=single_output,
                timeout=min(timeout, 6.0),
            ):
                return
        except (OSError, ValueError, subprocess.SubprocessError):
            pass

    cmd = build_grim_command(
        dest_path, mode=mode, pointer=False, region=region, output_name=output_name
    )
    res = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=timeout)
    if res.returncode != 0 or not dest_path.is_file() or dest_path.stat().st_size == 0:
        raise RuntimeError((res.stderr or 'Screen capture failed.').strip())
    os.chmod(dest_path, 0o600)


def extract_image_colors(image_path: Path) -> dict:
    """Return image dimensions, center pixel hex, and exact dominant RGB hex swatch."""
    from PIL import Image

    with Image.open(image_path) as src:
        rgb = src.convert('RGB')
        width, height = rgb.size
        cx, cy = max(0, width // 2), max(0, height // 2)
        cr, cg, cb = rgb.getpixel((cx, cy))
        center_hex = f'#{cr:02X}{cg:02X}{cb:02X}'
        sample = rgb
        max_dim = max(width, height)
        if max_dim > 160:
            scale = 160.0 / max_dim
            sw = max(1, int(round(width * scale)))
            sh = max(1, int(round(height * scale)))
            resample = getattr(Image, 'Resampling', Image).NEAREST
            sample = rgb.resize((sw, sh), resample)
        pixels = list(sample.getdata())

    total = len(pixels)
    if not total:
        return {'width': width, 'height': height, 'center_hex': center_hex, 'dominant_hex': center_hex}

    exact_counts: Counter[tuple[int, int, int]] = Counter(pixels)
    bucket_counts: Counter[tuple[int, int, int]] = Counter()
    bucket_exact: dict[tuple[int, int, int], Counter[tuple[int, int, int]]] = {}
    for px in pixels:
        r, g, b = px
        key = (r >> 4, g >> 4, b >> 4)
        bucket_counts[key] += 1
        bucket_exact.setdefault(key, Counter())[px] += 1

    chromatic_buckets = []
    min_chromatic = max(1, math.ceil(total * 0.04))
    for key, count in bucket_counts.items():
        if count < min_chromatic:
            continue
        rep_r, rep_g, rep_b = bucket_exact[key].most_common(1)[0][0]
        _, sat, val = colorsys.rgb_to_hsv(rep_r / 255.0, rep_g / 255.0, rep_b / 255.0)
        if sat >= 0.25 and val >= 0.15:
            chromatic_buckets.append((count, (rep_r, rep_g, rep_b)))

    if chromatic_buckets:
        chromatic_buckets.sort(key=lambda item: item[0], reverse=True)
        dr, dg, db = chromatic_buckets[0][1]
    else:
        dr, dg, db = exact_counts.most_common(1)[0][0]
    dominant_hex = f'#{dr:02X}{dg:02X}{db:02X}'
    return {
        'width': width,
        'height': height,
        'center_hex': center_hex,
        'dominant_hex': dominant_hex,
    }


def _run_tesseract(image_path: Path, psm: int, timeout: float) -> str:
    env = dict(os.environ, LC_ALL='C.UTF-8', OMP_THREAD_LIMIT='2')
    res = subprocess.run(
        ['tesseract', str(image_path), 'stdout', '-l', 'eng', '--psm', str(psm), '--oem', '1'],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=timeout,
        env=env,
    )
    if res.returncode != 0:
        return ''
    return normalize_ocr_text(res.stdout)


def extract_ocr_text(image_path: Path, *, timeout: float = 12.0) -> str:
    """Run local offline Tesseract OCR on `image_path` with dark-mode and scale normalization."""
    if not shutil.which('tesseract'):
        return ''
    from PIL import Image, ImageOps, ImageStat

    image_path = Path(image_path)
    prep_path = create_private_temp_png(image_path.parent)
    try:
        with Image.open(image_path) as src:
            gray = src.convert('L')
            w, h = gray.size
            if min(w, h) < 900 and max(w, h) < 1800:
                factor = min(2.0, 2400.0 / max(1, max(w, h)))
                if factor > 1.05:
                    nw = max(1, int(round(w * factor)))
                    nh = max(1, int(round(h * factor)))
                    resample = getattr(Image, 'Resampling', Image).LANCZOS
                    gray = gray.resize((nw, nh), resample)
            mean_luma = ImageStat.Stat(gray).mean[0]
            if mean_luma < 96.0:
                gray = ImageOps.invert(gray)
            gray = ImageOps.expand(gray, border=16, fill=255)
            fd = os.open(prep_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, 'wb') as out:
                gray.save(out, format='PNG')
        text = _run_tesseract(prep_path, 3, timeout)
        if not text:
            text = _run_tesseract(prep_path, 6, timeout)
        # Tesseract often inserts blank lines between spaced UI headings/rows;
        # compact pure single-line spacing so recognized cards read cleanly.
        if '\n\n' in text:
            blocks = [b for b in text.split('\n\n') if b.strip()]
            if blocks and all('\n' not in b.strip() and len(b.strip()) <= 80 for b in blocks):
                text = '\n'.join(b.strip() for b in blocks)
        return text
    except (OSError, subprocess.SubprocessError, ValueError):
        return ''
    finally:
        prep_path.unlink(missing_ok=True)


def _parse_zbar_xml(xml_text: str) -> list[dict]:
    if not xml_text or not xml_text.strip():
        return []
    try:
        from defusedxml import ElementTree as ET
    except ImportError:  # pragma: no cover - fallback when defusedxml unavailable
        from xml.etree import ElementTree as ET
    try:
        root = ET.fromstring(xml_text)
    except Exception:
        return []
    seen: set[tuple[str, str]] = set()
    codes: list[dict] = []
    for elem in root.iter():
        tag = elem.tag.split('}')[-1]
        if tag != 'symbol':
            continue
        sym_type = str(elem.attrib.get('type') or 'CODE').strip() or 'CODE'
        data_el = next((c for c in elem if c.tag.split('}')[-1] == 'data'), None)
        payload = (data_el.text or '').strip() if data_el is not None else ''
        if not payload or (sym_type, payload) in seen:
            continue
        seen.add((sym_type, payload))
        codes.append({
            'type': sym_type,
            'data': payload,
            'is_url': is_safe_http_url(payload),
        })
    return codes


def _run_zbarimg(image_path: Path, timeout: float) -> list[dict]:
    res = subprocess.run(
        ['zbarimg', '--quiet', '--xml', str(image_path)],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if res.returncode == 4:
        return []
    if res.returncode not in (0,):
        return []
    return _parse_zbar_xml(res.stdout)


def extract_barcodes(image_path: Path, *, timeout: float = 8.0) -> list[dict]:
    """Decode QR codes and barcodes locally using `zbarimg`."""
    if not shutil.which('zbarimg'):
        return []
    image_path = Path(image_path)
    try:
        codes = _run_zbarimg(image_path, timeout)
        if codes:
            return codes
    except (OSError, subprocess.SubprocessError):
        return []

    # Retry once with a quiet white margin (and gentle upscale for tiny crops).
    from PIL import Image, ImageOps

    padded_path = create_private_temp_png(image_path.parent)
    try:
        with Image.open(image_path) as src:
            rgb = src.convert('RGB')
            w, h = rgb.size
            if min(w, h) < 400:
                resample = getattr(Image, 'Resampling', Image).NEAREST
                rgb = rgb.resize((w * 2, h * 2), resample)
            rgb = ImageOps.expand(rgb, border=24, fill=(255, 255, 255))
            fd = os.open(padded_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, 'wb') as out:
                rgb.save(out, format='PNG')
        return _run_zbarimg(padded_path, timeout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return []
    finally:
        padded_path.unlink(missing_ok=True)


def default_drafts_dir(env=None) -> Path:
    """Return private `$XDG_STATE_HOME/lumenstep/drafts` directory for local scratch drafts."""
    env = os.environ if env is None else env
    explicit = (env.get('XDG_STATE_HOME') or '').strip()
    if explicit and explicit.startswith('/'):
        base = Path(explicit)
    else:
        home = Path(env.get('HOME') or str(Path.home()))
        base = home / '.local/state'
    return base / 'lumenstep/drafts'


_SMART_MONTHS: dict[str, int] = {
    'jan': 1, 'january': 1, 'feb': 2, 'february': 2, 'mar': 3, 'march': 3,
    'apr': 4, 'april': 4, 'may': 5, 'jun': 6, 'june': 6, 'jul': 7, 'july': 7,
    'aug': 8, 'august': 8, 'sep': 9, 'sept': 9, 'september': 9,
    'oct': 10, 'october': 10, 'nov': 11, 'november': 11, 'dec': 12, 'december': 12,
}
_SMART_WEEKDAYS: dict[str, int] = {
    'monday': 0, 'tuesday': 1, 'wednesday': 2, 'thursday': 3,
    'friday': 4, 'saturday': 5, 'sunday': 6,
}
_SMART_NON_EMAIL_EXTS: frozenset[str] = frozenset({
    'png', 'jpg', 'jpeg', 'gif', 'webp', 'svg', 'ico', 'avif', 'bmp', 'tiff',
    'pdf', 'css', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'py', 'pyc', 'm', 'mm',
    'c', 'cc', 'cpp', 'h', 'hpp', 'rs', 'go', 'java', 'json', 'xml', 'yaml',
    'yml', 'toml', 'ini', 'cfg', 'lock', 'so', 'dylib', 'dll', 'exe', 'o', 'a',
})
_SMART_URL_RE = re.compile(r'https?://[^\s<>"\'\x00-\x1f\x7f]{3,2048}', re.IGNORECASE)
_SMART_EMAIL_RE = re.compile(
    r'(?<![A-Za-z0-9._%+\-/])([A-Za-z0-9._%+\-]{1,64}@[A-Za-z0-9.\-]{1,190}\.[A-Za-z]{2,24})(?![A-Za-z0-9._%+\-:])'
)
_SMART_ERROR_PATTERNS: tuple[re.Pattern[str], ...] = (
    re.compile(r'Traceback \(most recent call last\):', re.IGNORECASE),
    re.compile(r'File "[^"\n]{1,240}", line \d+'),
    re.compile(r'\bSegmentation fault\b', re.IGNORECASE),
    re.compile(r'\b(?:SIGSEGV|SIGABRT)\b'),
    re.compile(r'\bPANIC\b'),
    re.compile(r'\b(?:panic:\s*\S|kernel panic\b|panicked at\b)', re.IGNORECASE),
    re.compile(r'(?:^|\n|\s)(?:fatal\s+)?error(?:\[[A-Z0-9]+\])?:\s*\S', re.IGNORECASE),
    re.compile(r'\bundefined reference to\b', re.IGNORECASE),
    re.compile(
        r'(?:[A-Z][A-Za-z0-9_.]*(?:Error|Exception)\b(?:\s*:|\s+at\b|\s+in\b)|\bException\s*:\s*\S|(?i:\bUnhandled\s+exception\b))'
    ),
)
_SMART_ISO_DATE_RE = re.compile(r'(?<!\d)((?:19|20)\d{2})-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])(?!\d)')
_SMART_SLASH_DATE_RE = re.compile(r'(?<![\d/])(0?[1-9]|1[0-2])/(0?[1-9]|[12]\d|3[01])/((?:19|20)\d{2})(?![\d/])')
_SMART_MONTH_NAMES_PAT = (
    r'Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|'
    r'Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?'
)
_SMART_MONTH_FIRST_RE = re.compile(
    rf'\b({_SMART_MONTH_NAMES_PAT})\.?\s+(\d{{1,2}})(?:st|nd|rd|th)?(?:,?\s*((?:19|20)\d{{2}}))?\b',
    re.IGNORECASE,
)
_SMART_DAY_FIRST_RE = re.compile(
    rf'\b(\d{{1,2}})(?:st|nd|rd|th)?\s+({_SMART_MONTH_NAMES_PAT})\.?(?:,?\s*((?:19|20)\d{{2}}))?\b',
    re.IGNORECASE,
)
_SMART_REL_DAY_RE = re.compile(
    r'\b(Today|Tomorrow|Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)\b',
    re.IGNORECASE,
)
_SMART_TIME_AFTER_RE = re.compile(
    r'^(?:\s*[,—–\-]?\s*(?:T|\bat\b)?\s*)(?:(\d{1,2}):(\d{2})(?::\d{2})?\s*(am|pm)?\b|(?:at\s+)?(\d{1,2})\s*(am|pm)\b)',
    re.IGNORECASE,
)
_SMART_MD_SEP_CELL_RE = re.compile(r'^:?-{2,}:?$')


def _clean_url_candidate(raw_url: str) -> str:
    cand = raw_url.strip()
    while cand and cand[-1] in '.,;:!?\'">]}':
        cand = cand[:-1]
    while cand.endswith(')') and cand.count(')') > cand.count('('):
        cand = cand[:-1]
    if not is_safe_http_url(cand):
        return ''
    try:
        host = (urlsplit(cand).hostname or '').lower()
    except ValueError:
        return ''
    if not host:
        return ''
    if host == 'localhost':
        return cand
    parts = host.split('.')
    if len(parts) == 4 and all(p.isdigit() and 0 <= int(p) <= 255 for p in parts):
        return cand
    if (
        len(parts) >= 2
        and all(p and not p.startswith('-') and not p.endswith('-') for p in parts)
        and len(parts[-1]) >= 2
        and parts[-1].isalpha()
    ):
        return cand
    return ''


def _is_valid_inspect_email(addr: str) -> bool:
    if not isinstance(addr, str) or not addr or len(addr) > 254:
        return False
    if any(ch.isspace() or ord(ch) < 32 or ord(ch) == 0x7f for ch in addr):
        return False
    if '..' in addr or addr.count('@') != 1:
        return False
    local, domain = addr.split('@', 1)
    if not local or not domain or local.startswith('.') or local.endswith('.'):
        return False
    if re.search(r'@\d+x$', '@' + local.rsplit('@', 1)[-1], re.IGNORECASE) or re.search(r'^\d+x$', domain.split('.')[0], re.IGNORECASE):
        return False
    labels = domain.split('.')
    if len(labels) < 2:
        return False
    if not all(lbl and not lbl.startswith('-') and not lbl.endswith('-') for lbl in labels):
        return False
    tld = labels[-1].lower()
    if len(tld) < 2 or not tld.isalpha() or tld in _SMART_NON_EMAIL_EXTS:
        return False
    if local.lower() == 'git' and domain.lower() in ('github.com', 'gitlab.com', 'bitbucket.org'):
        return False
    return bool(re.fullmatch(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,24}', addr))


def _extract_time_after_match(tail: str) -> int | None:
    m = _SMART_TIME_AFTER_RE.match(tail or '')
    if not m:
        return None
    if m.group(1) is not None:
        hour = int(m.group(1))
        minute = int(m.group(2))
        mer = (m.group(3) or '').lower()
    else:
        hour = int(m.group(4))
        minute = 0
        mer = (m.group(5) or '').lower()
    if not 0 <= minute < 60:
        return None
    if mer:
        if not 1 <= hour <= 12:
            return None
        if mer == 'pm' and hour != 12:
            hour += 12
        elif mer == 'am' and hour == 12:
            hour = 0
    elif not 0 <= hour < 24:
        return None
    return hour * 60 + minute


def _detect_calendar_draft(masked_text: str, ref: datetime) -> dict | None:
    for raw_line in masked_text.splitlines()[:120]:
        line = raw_line.strip()[:240]
        if not line:
            continue

        m = _SMART_ISO_DATE_RE.search(line)
        if m:
            y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
            try:
                dt = datetime(y, mo, d)
            except ValueError:
                dt = None
            if dt is not None:
                minute = _extract_time_after_match(line[m.end():])
                return _build_calendar_action(dt.strftime('%Y-%m-%d'), minute)

        m = _SMART_SLASH_DATE_RE.search(line)
        if m:
            mo, d, y = int(m.group(1)), int(m.group(2)), int(m.group(3))
            try:
                dt = datetime(y, mo, d)
            except ValueError:
                dt = None
            if dt is not None:
                minute = _extract_time_after_match(line[m.end():])
                return _build_calendar_action(dt.strftime('%Y-%m-%d'), minute)

        m = _SMART_MONTH_FIRST_RE.search(line)
        if m:
            mo = _SMART_MONTHS.get(m.group(1).lower().rstrip('.'))
            d = int(m.group(2))
            has_year = bool(m.group(3))
            y = int(m.group(3)) if has_year else ref.year
            if mo:
                try:
                    dt = datetime(y, mo, d)
                except ValueError:
                    dt = None
                if dt is not None:
                    if not has_year and dt.date() < ref.date():
                        try:
                            dt = datetime(y + 1, mo, d)
                        except ValueError:
                            pass
                    minute = _extract_time_after_match(line[m.end():])
                    return _build_calendar_action(dt.strftime('%Y-%m-%d'), minute)

        m = _SMART_DAY_FIRST_RE.search(line)
        if m:
            d = int(m.group(1))
            mo = _SMART_MONTHS.get(m.group(2).lower().rstrip('.'))
            has_year = bool(m.group(3))
            y = int(m.group(3)) if has_year else ref.year
            if mo:
                try:
                    dt = datetime(y, mo, d)
                except ValueError:
                    dt = None
                if dt is not None:
                    if not has_year and dt.date() < ref.date():
                        try:
                            dt = datetime(y + 1, mo, d)
                        except ValueError:
                            pass
                    minute = _extract_time_after_match(line[m.end():])
                    return _build_calendar_action(dt.strftime('%Y-%m-%d'), minute)

        for rm in _SMART_REL_DAY_RE.finditer(line):
            minute = _extract_time_after_match(line[rm.end():])
            if minute is None:
                continue
            word = rm.group(1).lower()
            if word == 'today':
                target_date = ref.date()
            elif word == 'tomorrow':
                target_date = ref.date() + timedelta(days=1)
            else:
                delta = (_SMART_WEEKDAYS[word] - ref.weekday()) % 7
                if delta == 0:
                    delta = 7
                target_date = ref.date() + timedelta(days=delta)
            return _build_calendar_action(target_date.strftime('%Y-%m-%d'), minute)

    return None


def _build_calendar_action(date_iso: str, minute: int | None) -> dict:
    time_str = f'{minute // 60:02d}:{minute % 60:02d}' if minute is not None else ''
    acc = f'New Event… ({date_iso} {time_str})' if time_str else f'New Event… ({date_iso})'
    return {
        'kind': 'calendar_draft',
        'label': 'New Event…',
        'date': date_iso,
        'time': time_str,
        'minute': minute,
        'accessibility_label': acc,
    }


def _extract_table_rows(sample: str) -> list[list[str]] | None:
    lines = [ln.strip() for ln in sample.splitlines()[:250]]

    # 1. Pipe-delimited tables (`|`)
    pipe_run: list[list[str]] = []
    best_pipe: list[list[str]] = []
    for ln in lines:
        if '|' in ln:
            inner = ln.strip('|').strip()
            cells = [c.strip() for c in (ln[1:-1] if (ln.startswith('|') and ln.endswith('|')) else ln).split('|')]
            if inner and all(_SMART_MD_SEP_CELL_RE.match(c) for c in cells if c):
                continue
            if 2 <= len(cells) <= 24 and any(cells):
                pipe_run.append(cells)
                continue
        if len(pipe_run) >= 2 and len(pipe_run) > len(best_pipe):
            best_pipe = list(pipe_run)
        pipe_run.clear()
    if len(pipe_run) >= 2 and len(pipe_run) > len(best_pipe):
        best_pipe = list(pipe_run)
    if len(best_pipe) >= 2:
        col_counts = Counter(len(r) for r in best_pipe)
        mode_cols, freq = col_counts.most_common(1)[0]
        if mode_cols >= 2 and (freq >= 2 or all(abs(len(r) - mode_cols) <= 1 for r in best_pipe)):
            return best_pipe

    # 2. Tab-delimited tables (`\t`)
    raw_lines = [ln.strip('\r ') for ln in sample.splitlines()[:250]]
    tab_run: list[list[str]] = []
    best_tab: list[list[str]] = []
    for ln in raw_lines:
        if '\t' in ln:
            cells = [c.strip() for c in re.split(r'\t+', ln.strip()) if c.strip() != '' or ln.count('\t') >= 1]
            cells = [c.strip() for c in re.split(r'\t+', ln.strip())]
            if 2 <= len(cells) <= 24 and sum(1 for c in cells if c) >= 2:
                tab_run.append(cells)
                continue
        if len(tab_run) >= 2 and len(tab_run) > len(best_tab):
            best_tab = list(tab_run)
        tab_run.clear()
    if len(tab_run) >= 2 and len(tab_run) > len(best_tab):
        best_tab = list(tab_run)
    if len(best_tab) >= 2:
        return best_tab

    # 3. Multi-space aligned columns (`2+ spaces`)
    space_run: list[list[str]] = []
    best_space: list[list[str]] = []
    code_prefixes = ('traceback', 'file "', '//', '/*', '#include', '#import', 'def ', 'class ', 'return ')
    for ln in lines:
        low = ln.lower()
        if (
            ln
            and '  ' in ln
            and not low.startswith(code_prefixes)
            and not ln.endswith((';', '{', '}'))
            and '{' not in ln
            and '}' not in ln
        ):
            cells = [c.strip() for c in re.split(r' {2,}', ln) if c.strip()]
            if (
                2 <= len(cells) <= 16
                and all(len(c) <= 52 for c in cells)
                and sum(len(c.split()) for c in cells) <= len(cells) * 4
                and not any(c.endswith(('.', '!', '?')) and len(c.split()) >= 4 for c in cells)
            ):
                space_run.append(cells)
                continue
        if len(space_run) >= 2 and len(space_run) > len(best_space):
            best_space = list(space_run)
        space_run.clear()
    if len(space_run) >= 2 and len(space_run) > len(best_space):
        best_space = list(space_run)
    if len(best_space) >= 2:
        col_counts = Counter(len(r) for r in best_space)
        mode_cols, freq = col_counts.most_common(1)[0]
        if mode_cols >= 2 and freq >= 2 and all(2 <= len(r) <= mode_cols + 1 for r in best_space):
            return best_space

    # 4. Comma-separated CSV rows (`,`)
    csv_run: list[list[str]] = []
    best_csv: list[list[str]] = []
    for ln in lines:
        if (
            ln
            and ',' in ln
            and not ln.endswith((',', ';', '{', '}', ':', '.', '!', '?'))
            and not any(tok in ln for tok in ('{', '}', 'def ', 'function ', '=>', '=='))
        ):
            try:
                parsed = next(csv.reader([ln]))
            except (csv.Error, StopIteration):
                parsed = []
            cells = [c.strip() for c in parsed]
            if (
                2 <= len(cells) <= 20
                and all(0 < len(c) <= 40 and len(c.split()) <= 4 for c in cells)
                and (not csv_run or len(cells) == len(csv_run[0]))
            ):
                csv_run.append(cells)
                continue
        if len(csv_run) >= 2 and len(csv_run) > len(best_csv):
            best_csv = list(csv_run)
        csv_run.clear()
    if len(csv_run) >= 2 and len(csv_run) > len(best_csv):
        best_csv = list(csv_run)
    if len(best_csv) >= 2:
        return best_csv

    return None


def _format_table_action(rows: list[list[str]]) -> dict:
    num_cols = max(len(r) for r in rows)
    norm_rows: list[list[str]] = []
    for r in rows[:200]:
        padded = [r[i].replace('\n', ' ').strip() if i < len(r) else '' for i in range(num_cols)]
        norm_rows.append(padded)
    esc = [[c.replace('|', '\\|') for c in r] for r in norm_rows]
    md_lines = [
        '| ' + ' | '.join(c if c else ' ' for c in esc[0]) + ' |',
        '| ' + ' | '.join('---' for _ in range(num_cols)) + ' |',
    ]
    for r in esc[1:]:
        md_lines.append('| ' + ' | '.join(r) + ' |')
    markdown_str = '\n'.join(md_lines) + '\n'
    tsv_str = '\n'.join('\t'.join(r) for r in norm_rows) + '\n'
    return {
        'kind': 'table_editor',
        'label': 'Open Table in Editor',
        'rows': len(norm_rows),
        'columns': num_cols,
        'markdown': markdown_str,
        'tsv': tsv_str,
        'accessibility_label': f'Open Table in Editor ({len(norm_rows)} rows, {num_cols} columns)',
    }


def classify_inspect_actions(
    ocr_text: str,
    codes: list[dict] | None = None,
    *,
    now: datetime | None = None,
) -> list[dict]:
    """Classify up to 3 deterministic offline smart actions from OCR text in 0 ms."""
    if not isinstance(ocr_text, str) or not ocr_text.strip():
        return []
    raw_window = ocr_text[:32768].replace('\r\n', '\n').replace('\r', '\n')
    sample = ''.join(ch for ch in raw_window if ch in ('\n', '\t') or ord(ch) >= 32)
    if not sample.strip():
        return []

    qr_urls: set[str] = set()
    if isinstance(codes, (list, tuple)):
        for c in codes:
            if isinstance(c, dict):
                d = str(c.get('data') or '').strip()
                if d:
                    qr_urls.add(d)
                    qr_urls.add(d.rstrip('/'))

    first_url = ''
    url_spans: list[tuple[int, int]] = []
    for m in _SMART_URL_RE.finditer(sample):
        url_spans.append(m.span())
        if not first_url:
            cleaned = _clean_url_candidate(m.group(0))
            if cleaned and cleaned not in qr_urls and cleaned.rstrip('/') not in qr_urls:
                first_url = cleaned

    if url_spans:
        chars = list(sample)
        for s_idx, e_idx in url_spans:
            for k in range(s_idx, e_idx):
                if chars[k] != '\n':
                    chars[k] = ' '
        masked = ''.join(chars)
    else:
        masked = sample

    actions: list[dict] = []

    # 1. Stack traces, compiler diagnostics, crashes & panics -> Explain Error…
    if any(pat.search(sample) for pat in _SMART_ERROR_PATTERNS):
        actions.append({
            'kind': 'explain_error',
            'label': 'Explain Error…',
            'error_text': sample.strip()[:4000],
            'accessibility_label': 'Explain Error… in Assistant',
        })

    # 2. Explicit dates & times -> New Event… (Calendar local draft)
    ref_dt = now or datetime.now().astimezone()
    cal_action = _detect_calendar_draft(masked, ref_dt)
    if cal_action is not None:
        actions.append(cal_action)

    # 3. Email address -> Compose Mail… (unsent Mail draft)
    for em in _SMART_EMAIL_RE.finditer(masked):
        addr = em.group(1)
        if _is_valid_inspect_email(addr):
            actions.append({
                'kind': 'mail_draft',
                'label': 'Compose Mail…',
                'email': addr,
                'accessibility_label': f'Compose Mail… ({addr})',
            })
            break

    # 4. Multi-column tabular rows -> Open Table in Editor
    if len(actions) < 3:
        table_rows = _extract_table_rows(sample)
        if table_rows is not None:
            actions.append(_format_table_action(table_rows))

    # 5. HTTP(S) URL in OCR text (not already surfaced via ZBar QR) -> Open Link…
    if len(actions) < 3 and first_url:
        actions.append({
            'kind': 'open_url',
            'label': 'Open Link…',
            'url': first_url,
            'accessibility_label': f'Open Link… ({first_url})',
        })

    return actions[:3]


def inspect_summary_announcement(result: dict) -> str:
    """Build a concise screen-reader and status summary for an Inspect result."""
    text_val = str(result.get('text') or '')
    line_count = sum(1 for line in text_val.splitlines() if line.strip())
    codes = result.get('codes') or []
    code_count = len(codes)
    parts = []
    if line_count:
        noun = 'line' if line_count == 1 else 'lines'
        parts.append(f'{line_count} {noun} of text')
    if code_count:
        all_qr = all(str(c.get('type') or '').upper().startswith('QR') for c in codes)
        if all_qr:
            noun = 'QR code' if code_count == 1 else 'QR codes'
        else:
            noun = 'code' if code_count == 1 else 'codes'
        parts.append(f'{code_count} {noun}')
    if parts:
        return 'Recognized ' + ' and '.join(parts)
    dom = result.get('dominant_hex') or ''
    if dom:
        return f'No text or codes detected. Dominant color {dom}'
    return 'No text or codes detected'


def inspect_image(image_path: Path, *, ocr_timeout: float = 12.0, qr_timeout: float = 8.0) -> dict:
    """Run 100% offline color, OCR and QR/barcode inspection on `image_path`."""
    image_path = Path(image_path)
    colors = extract_image_colors(image_path)
    text = extract_ocr_text(image_path, timeout=ocr_timeout)
    codes = extract_barcodes(image_path, timeout=qr_timeout)
    smart_actions = classify_inspect_actions(text, codes)
    result = {
        'text': text,
        'codes': codes,
        'smart_actions': smart_actions,
        'dominant_hex': colors['dominant_hex'],
        'center_hex': colors['center_hex'],
        'width': colors['width'],
        'height': colors['height'],
    }
    result['summary'] = inspect_summary_announcement(result)
    return result


def resolve_window_target(
    window_id: str,
    windows: list[dict],
    switcher_windows: list[dict] | None = None,
) -> dict | None:
    """Resolve a visible window by 'active', switcher ID, index, app_id, title or label."""
    if not isinstance(window_id, str) or not windows:
        return None
    token = window_id.strip()
    if not token:
        return None
    low = token.lower()
    if low in ('active', 'focused'):
        return next((w for w in windows if w.get('active')), windows[0] if windows else None)
    if token.isdigit():
        num = int(token)
        if switcher_windows:
            sw = next((w for w in switcher_windows if int(w.get('id', -1)) == num), None)
            if sw is not None:
                matched = match_window(windows, {
                    'app_id': sw.get('app_id', ''),
                    'title': sw.get('title', ''),
                    'x': sw.get('x', 0),
                    'y': sw.get('y', 0),
                    'width': sw.get('width', 0),
                    'height': sw.get('height', 0),
                })
                if matched is not None:
                    return matched
        if 0 <= num < len(windows):
            return windows[num]
    for field in ('app_id', 'title', 'label'):
        hit = next((w for w in windows if str(w.get(field) or '').lower() == low), None)
        if hit is not None:
            return hit
    return None


def copy_text_to_clipboard(text: str, *, timeout: float = 5.0) -> bool:
    """Publish UTF-8 text via wl-copy without keeping stdout/stderr pipes open."""
    wl_copy = '/usr/bin/wl-copy' if os.access('/usr/bin/wl-copy', os.X_OK) else shutil.which('wl-copy')
    if not wl_copy or not isinstance(text, str) or not text:
        return False
    try:
        subprocess.run(
            [wl_copy, '--type', 'text/plain;charset=utf-8'],
            input=text.encode('utf-8'),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=timeout,
            check=True,
        )
        return True
    except (OSError, subprocess.SubprocessError):
        return False


def copy_png_bytes_to_clipboard(data: bytes, *, timeout: float = 8.0) -> bool:
    """Publish PNG image bytes via wl-copy without keeping stdout/stderr pipes open."""
    wl_copy = '/usr/bin/wl-copy' if os.access('/usr/bin/wl-copy', os.X_OK) else shutil.which('wl-copy')
    if not wl_copy or not data:
        return False
    try:
        subprocess.run(
            [wl_copy, '--type', 'image/png'],
            input=data,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=timeout,
            check=True,
        )
        return True
    except (OSError, subprocess.SubprocessError):
        return False


def choose_window_scroll_point(
    win_rect: tuple[int, int, int, int],
    host_output: dict | None,
    pick_point: tuple[int, int] | None = None,
    *,
    rtl: bool = False,
) -> tuple[int, int]:
    """Choose a logical (x, y) point inside `win_rect` (and `host_output`) to deliver wheel scroll."""
    wx, wy, ww, wh = (int(v) for v in win_rect)
    ix, iy, iw, ih = wx, wy, ww, wh
    if host_output:
        ox, oy = int(host_output['x']), int(host_output['y'])
        ow, oh = int(host_output['width']), int(host_output['height'])
        x1, y1 = max(wx, ox), max(wy, oy)
        x2, y2 = min(wx + ww, ox + ow), min(wy + wh, oy + oh)
        if x2 - x1 >= 16 and y2 - y1 >= 16:
            ix, iy, iw, ih = x1, y1, x2 - x1, y2 - y1

    pad_x = min(24, max(4, iw // 6))
    top_clear = min(max(56, ih // 5), max(8, ih // 2))
    bot_clear = min(24, max(4, ih // 6))
    min_x, max_x = ix + pad_x, max(ix + pad_x, ix + iw - pad_x - 1)
    min_y = min(iy + ih - 4, iy + top_clear)
    max_y = max(min_y, iy + ih - bot_clear - 1)

    if pick_point is not None:
        px, py = int(pick_point[0]), int(pick_point[1])
        if wx <= px < wx + ww and wy <= py < wy + wh:
            cx = max(min_x, min(max_x, px))
            # Keep clicks in the bottom third (e.g. a split bottom terminal pane),
            # otherwise nudge into the upper third so newly revealed lower strips stay cursor/hover-free.
            if py <= iy + int(ih * 0.68):
                cy = max(min_y, min(max_y, min(py, iy + int(round(ih * 0.32)))))
            else:
                cy = max(min_y, min(max_y, py))
            return (cx, cy)

    # 0.58 (0.42 in RTL) lands inside the primary content column across 1-pane,
    # 2-pane sidebar, 2-pane trailing-inspector, and 3-pane Mail/Reader layouts;
    # 0.30 vertical placement keeps hover highlights out of newly revealed lower strips.
    frac_x = 0.42 if rtl else 0.58
    sx = max(min_x, min(max_x, ix + int(round(iw * frac_x))))
    sy = max(min_y, min(max_y, iy + int(round(ih * 0.30))))
    return (sx, sy)


def detect_scroll_shift(
    img_a,
    img_b,
    *,
    expected_dy: int | None = None,
) -> tuple[int, int, int, float]:
    """Detect vertical upward content shift `dy` (in pixels) from `img_a` to `img_b`.

    Returns `(dy, first_changed_row, static_bottom_rows, error_score)`.
    Returns `dy == 0` when the window did not scroll or content is uncorrelated.
    """
    from PIL import Image, ImageChops

    if img_a.size != img_b.size:
        return (0, 0, 0, 999.0)
    w, h = img_a.size
    mx = min(max(20, w // 25), w // 4)
    inner_w = w - 2 * mx
    if inner_w < 24 or h < 48:
        return (0, 0, 0, 999.0)

    resample_bi = getattr(Image, 'Resampling', Image).BILINEAR
    resample_box = getattr(Image, 'Resampling', Image).BOX
    sw = min(44, inner_w)
    sa = img_a.crop((mx, 0, w - mx, h)).convert('L').resize((sw, h), resample_bi)
    sb = img_b.crop((mx, 0, w - mx, h)).convert('L').resize((sw, h), resample_bi)

    d0 = ImageChops.difference(sa, sb).resize((1, h), resample_box).tobytes()
    changed_rows = [y for y, val in enumerate(d0) if val > 2]
    if len(changed_rows) < 3:
        return (0, 0, 0, 0.0)

    first_chg = changed_rows[0]
    last_chg = changed_rows[-1]
    static_bottom = h - 1 - last_chg
    span = last_chg + 1 - first_chg
    if span < 14:
        return (0, first_chg, static_bottom, 0.0)

    # Subtract per-row mean luminance so uniform row hover/selection washes cancel out!
    sa_mean = sa.resize((1, h), resample_box).resize((sw, h), getattr(Image, 'Resampling', Image).NEAREST)
    sb_mean = sb.resize((1, h), resample_box).resize((sw, h), getattr(Image, 'Resampling', Image).NEAREST)
    da_struct = ImageChops.difference(sa, sa_mean)
    db_struct = ImageChops.difference(sb, sb_mean)

    # Horizontal gradients are also invariant to uniform row hover/selection washes.
    ga = ImageChops.difference(sa.crop((0, 0, sw - 1, h)), sa.crop((1, 0, sw, h)))
    gb = ImageChops.difference(sb.crop((0, 0, sw - 1, h)), sb.crop((1, 0, sw, h)))
    eb_rows = gb.resize((1, h), resample_box).tobytes()
    eb_prefix = [0]
    for val in eb_rows:
        eb_prefix.append(eb_prefix[-1] + val)

    w_ramp = list(range(256))
    w_clamp = [min(i, 24) for i in range(256)]
    min_oh = min(14, max(8, span // 6))
    max_dy = min(int(h * 0.85), span - min_oh)
    if max_dy < 4:
        return (0, first_chg, static_bottom, 0.0)

    hg0 = ImageChops.difference(
        gb.crop((0, first_chg, sw - 1, last_chg + 1)),
        ga.crop((0, first_chg, sw - 1, last_chg + 1)),
    ).histogram()
    hs0 = ImageChops.difference(
        db_struct.crop((0, first_chg, sw, last_chg + 1)),
        da_struct.crop((0, first_chg, sw, last_chg + 1)),
    ).histogram()
    err0 = (
        sum(map(int.__mul__, w_ramp, hg0)) / ((sw - 1) * span)
        + sum(map(int.__mul__, w_clamp, hs0)) / (sw * span)
    )

    best_dy = 0
    best_score = 1e9
    best_raw = 1e9
    for dy in range(4, max_dy + 1):
        oh = span - dy
        hg = ImageChops.difference(
            gb.crop((0, first_chg, sw - 1, first_chg + oh)),
            ga.crop((0, first_chg + dy, sw - 1, first_chg + dy + oh)),
        ).histogram()
        hs = ImageChops.difference(
            db_struct.crop((0, first_chg, sw, first_chg + oh)),
            da_struct.crop((0, first_chg + dy, sw, first_chg + dy + oh)),
        ).histogram()
        err_g = sum(map(int.__mul__, w_ramp, hg)) / ((sw - 1) * oh)
        err_s = sum(map(int.__mul__, w_clamp, hs)) / (sw * oh)
        energy = (eb_prefix[first_chg + oh] - eb_prefix[first_chg]) / oh
        raw = err_g + err_s
        # Prefer larger overlap spans over tiny tail coincidences when raw errors tie.
        overlap_penalty = 0.35 * (1.0 - (oh / float(span)))
        score = ((err_g * 1.5 + err_s * 0.8) / max(1.0, min(8.0, energy * 0.5 + 0.5))) + overlap_penalty
        if expected_dy and abs(dy - expected_dy) > 4:
            score += min(0.18, abs(dy - expected_dy) * 0.0005)
        if score < best_score:
            best_score = score
            best_dy = dy
            best_raw = raw

    if best_dy < 4 or best_raw > 14.5 or (err0 > 0 and best_raw >= err0 * 0.78):
        return (0, first_chg, static_bottom, best_raw)

    # Full-resolution horizontal gradient + structural RGB refinement (+/- 3 px)
    rw = min(220, inner_w)
    ra = img_a.crop((mx, 0, w - mx, h))
    rb = img_b.crop((mx, 0, w - mx, h))
    if inner_w > rw:
        ra = ra.resize((rw, h), resample_bi)
        rb = rb.resize((rw, h), resample_bi)
    rga = ImageChops.difference(ra.crop((0, 0, rw - 1, h)), ra.crop((1, 0, rw, h)))
    rgb_grad = ImageChops.difference(rb.crop((0, 0, rw - 1, h)), rb.crop((1, 0, rw, h)))
    fine_dy = best_dy
    fine_err = 1e9
    w_clamp_rgb = w_clamp * 3
    for dy in range(max(4, best_dy - 3), min(max_dy, best_dy + 3) + 1):
        oh = span - dy
        hg_rgb = ImageChops.difference(
            rgb_grad.crop((0, first_chg, rw - 1, first_chg + oh)),
            rga.crop((0, first_chg + dy, rw - 1, first_chg + dy + oh)),
        ).histogram()
        hc_rgb = ImageChops.difference(
            rb.crop((0, first_chg, rw, first_chg + oh)),
            ra.crop((0, first_chg + dy, rw, first_chg + dy + oh)),
        ).histogram()
        err_rgb = (
            sum(map(int.__mul__, w_clamp_rgb, hg_rgb)) / ((rw - 1) * oh * 3.0) * 1.4
            + sum(map(int.__mul__, w_clamp_rgb, hc_rgb)) / (rw * oh * 3.0) * 0.4
        )
        if expected_dy and abs(dy - expected_dy) > 2:
            err_rgb += min(0.08, abs(dy - expected_dy) * 0.0002)
        if err_rgb < fine_err:
            fine_err = err_rgb
            fine_dy = dy

    if fine_err > 11.5:
        return (0, first_chg, static_bottom, fine_err)
    return (fine_dy, first_chg, static_bottom, fine_err)


def frames_settled(img_a, img_b) -> bool:
    """Return True once smooth-scroll or lazy repaint motion between two samples has stopped."""
    from PIL import Image, ImageChops

    if img_a.size != img_b.size:
        return False
    w, h = img_a.size
    mx = min(max(16, w // 25), w // 4)
    if w - 2 * mx < 16 or h < 16:
        return True
    resample = getattr(Image, 'Resampling', Image).BILINEAR
    sw, sh = min(48, w - 2 * mx), min(240, h)
    sa = img_a.crop((mx, 0, w - mx, h)).convert('L').resize((sw, sh), resample)
    sb = img_b.crop((mx, 0, w - mx, h)).convert('L').resize((sw, sh), resample)
    hist = ImageChops.difference(sa, sb).histogram()
    total = sw * sh
    mean_diff = sum(i * c for i, c in enumerate(hist)) / max(1, total)
    changed_px = sum(hist[9:])
    return mean_diff < 0.75 and changed_px <= max(6, int(total * 0.015))


class ScrollStitcher:
    """Incrementally stitch scrolled window frames while preserving top/bottom chrome once."""

    def __init__(
        self,
        first_frame,
        *,
        scale: float = 1.0,
        max_height: int = SCROLL_MAX_HEIGHT,
        max_pixels: int = SCROLL_MAX_PIXELS,
    ):
        self.first_rgb = first_frame.convert('RGB')
        self.width, self.height = self.first_rgb.size
        self.scale = max(1.0, float(scale))
        self.max_height = max(
            self.height,
            min(int(max_height), max(self.height, int(max_pixels) // max(1, self.width))),
        )
        # Exclude 12-unit rounded bottom window corners from interior seams.
        self.corner_guard = max(12, min(self.height // 6, int(math.ceil(14.0 * self.scale))))
        self.prev_frame = self.first_rgb
        self.second_rgb = None
        self.first_dy = 0
        self.strips: list = []
        self.emitted_y = self.height
        self.min_bottom = self.corner_guard
        self.top_header = 0
        self.last_dy: int | None = None
        self.frame_count = 1
        self.total_scrolled = 0
        self.reached_limit = False

    @property
    def current_height(self) -> int:
        return min(self.max_height, self.height + self.total_scrolled)

    @property
    def usable_viewport_height(self) -> int:
        return max(80, self.height - self.top_header - self.min_bottom)

    def add_frame(self, next_frame) -> int:
        """Align and append `next_frame`. Returns pixel shift `dy` (`0` if not scrolled)."""
        rgb = next_frame.convert('RGB')
        if rgb.size != (self.width, self.height):
            return 0
        dy, first_chg, raw_bottom, _ = detect_scroll_shift(
            self.prev_frame, rgb, expected_dy=self.last_dy
        )
        if dy <= 0:
            return 0

        h = self.height
        max_footer = int(h * 0.24)
        cand_bottom = max(self.corner_guard, min(raw_bottom, max_footer))
        top_guard = min(int(h * 0.35), first_chg)

        if not self.strips:
            self.second_rgb = rgb
            self.first_dy = dy
            self.min_bottom = cand_bottom
            self.top_header = top_guard
            cut_prev = max(top_guard + 8, h - self.min_bottom)
            self.strips.append(self.prev_frame.crop((0, 0, self.width, cut_prev)))
            self.emitted_y = cut_prev
        else:
            self.min_bottom = max(self.corner_guard, min(self.min_bottom, cand_bottom))
            self.top_header = min(self.top_header, top_guard)

        cut_curr = max(top_guard + 8, h - self.min_bottom)
        if self.emitted_y < top_guard + dy:
            bridge_end = min(h - self.corner_guard, top_guard + dy)
            if bridge_end > self.emitted_y:
                self.strips.append(self.prev_frame.crop((0, self.emitted_y, self.width, bridge_end)))
                self.emitted_y = bridge_end

        start_y = max(top_guard, self.emitted_y - dy)
        if cut_curr > start_y:
            self.strips.append(rgb.crop((0, start_y, self.width, cut_curr)))
            self.emitted_y = cut_curr

        self.prev_frame = rgb
        self.last_dy = dy
        self.frame_count += 1
        self.total_scrolled += dy
        if self.height + self.total_scrolled >= self.max_height:
            self.reached_limit = True
        return dy

    def finalize(self):
        """Compose the final RGB image with top header once, scrolled body, and bottom chrome once."""
        from PIL import Image

        if not self.strips:
            return self.prev_frame.copy()

        tail = (
            self.prev_frame.crop((0, self.emitted_y, self.width, self.height))
            if self.emitted_y < self.height
            else None
        )
        tail_h = tail.height if tail is not None else 0
        body_h = sum(s.height for s in self.strips)
        total_h = min(self.max_height, body_h + tail_h)
        body_budget = max(0, total_h - tail_h)

        out = Image.new('RGB', (self.width, total_h))
        y = 0
        for strip in self.strips:
            if y >= body_budget:
                break
            rem = body_budget - y
            part = strip if strip.height <= rem else strip.crop((0, 0, self.width, rem))
            out.paste(part, (0, y))
            y += part.height
        if tail is not None and tail_h > 0 and y < total_h:
            part = tail if tail.height <= total_h - y else tail.crop((0, tail.height - (total_h - y), self.width, tail.height))
            out.paste(part, (0, y))
        self._clean_scrollbar_gutters(out, total_h, tail_h)
        return out

    def _clean_scrollbar_gutters(self, out_img, total_h: int, tail_h: int) -> None:
        """Replace repeated scrollbar thumbs and stepper arrows with one continuous track."""
        from PIL import Image, ImageChops

        (void_tail := tail_h)  # keep signature uniform
        del void_tail
        if self.second_rgb is None or self.first_dy <= 0 or self.frame_count < 2:
            return
        w, h = self.width, self.height
        max_sb = min(w // 8, max(16, int(math.ceil(24.0 * self.scale))))
        # Probe strictly inside the middle 56% of the window so headers, toolbars and footers never trigger.
        probe_y1 = max(int(h * 0.22), self.top_header + 20)
        probe_y2 = min(int(h * 0.78), h - self.min_bottom - 20)
        if probe_y2 - probe_y1 < 48:
            return

        resample_box = getattr(Image, 'Resampling', Image).BOX

        for x_start, x_end, border_side in ((w - max_sb, w, 'right'), (0, max_sb, 'left')):
            band_w = x_end - x_start
            if band_w < 6:
                continue
            f0_band = self.first_rgb.crop((x_start, 0, x_end, h))
            last_band = self.prev_frame.crop((x_start, 0, x_end, h))

            # A real scrollbar gutter changes between the first frame (thumb near top)
            # and the final frame (thumb near bottom) inside the middle probe zone.
            fl_diff = ImageChops.difference(
                f0_band.crop((0, probe_y1, band_w, probe_y2)),
                last_band.crop((0, probe_y1, band_w, probe_y2)),
            ).convert('L')
            col_change = fl_diff.resize((band_w, 1), resample_box).tobytes()
            # Also check columns that violated upward content shift on Step 1
            dy = self.first_dy
            oh = max(16, min(h - probe_y1 - dy, probe_y2 - probe_y1))
            f1_band = self.second_rgb.crop((x_start, 0, x_end, h))
            shifted_diff = ImageChops.difference(
                f1_band.crop((0, probe_y1, band_w, probe_y1 + oh)),
                f0_band.crop((0, probe_y1 + dy, band_w, probe_y1 + dy + oh)),
            ).convert('L')
            col_shift_err = shifted_diff.resize((band_w, 1), resample_box).tobytes()

            bad_cols = [
                cx for cx in range(band_w)
                if col_shift_err[cx] >= 3 and (col_change[cx] >= 2 or col_shift_err[cx] >= 6)
            ]
            if not bad_cols:
                continue

            # Preserve the outermost 1px window border untouched.
            if border_side == 'right':
                c_min = max(0, min(bad_cols) - 2)
                c_max = min(band_w - 1, max(bad_cols) + 3)
            else:
                c_min = max(1, min(bad_cols) - 2)
                c_max = min(band_w, max(bad_cols) + 3)
            row_w = c_max - c_min
            if row_w < 3:
                continue

            # Sample empty track rows from the lower middle of first_rgb and upper middle of prev_frame.
            stride = row_w * 3
            mid_y = h // 2
            samples: list[bytes] = []
            for src_band, sy1, sy2 in ((f0_band, mid_y, probe_y2), (last_band, probe_y1, mid_y)):
                if sy2 <= sy1:
                    continue
                raw = src_band.crop((c_min, sy1, c_max, sy2)).tobytes()
                for off in range(0, len(raw), stride):
                    samples.append(raw[off:off + stride])
            if len(samples) < 12:
                continue
            mode_row, mode_count = Counter(samples).most_common(1)[0]
            if mode_count < len(samples) * 0.45:
                continue

            def _row_matches_track(band_bytes: bytes, y_idx: int) -> bool:
                off = y_idx * stride
                row = band_bytes[off:off + stride]
                return max(abs(a - b) for a, b in zip(row, mode_row)) <= 6

            f0_bytes = f0_band.crop((c_min, 0, c_max, h)).tobytes()
            last_bytes = last_band.crop((c_min, 0, c_max, h)).tobytes()

            # Walk upward in last_frame (thumb is at bottom, so upper track is clean) to stop right below top stepper/toolbar.
            start_up = next((y for y in range(mid_y, probe_y1 - 1, -1) if _row_matches_track(last_bytes, y)), -1)
            if start_up < 0:
                continue
            clean_top_y = start_up
            while clean_top_y > 1 and _row_matches_track(last_bytes, clean_top_y - 1):
                clean_top_y -= 1

            # Walk downward in first_frame (thumb is at top, so lower track is clean) to stop right above bottom stepper/footer.
            start_dn = next((y for y in range(mid_y, probe_y2) if _row_matches_track(f0_bytes, y)), -1)
            if start_dn < 0:
                continue
            clean_bot_y = start_dn
            while clean_bot_y + 1 < h - 1 and _row_matches_track(f0_bytes, clean_bot_y + 1):
                clean_bot_y += 1

            clean_bot_offset = h - 1 - clean_bot_y
            out_y1 = clean_top_y
            out_y2 = total_h - clean_bot_offset
            if out_y2 <= out_y1 + 16:
                continue

            fill_h = out_y2 - out_y1
            track_patch = Image.frombytes('RGB', (row_w, fill_h), mode_row * fill_h)
            out_img.paste(track_patch, (x_start + c_min, out_y1))


class WaylandVirtualPointer:
    """Minimal pure-Python zwlr_virtual_pointer_v1 client scoped to one Wayland output."""

    def __init__(self, output_name: str | None, out_width: int, out_height: int, env=None):
        env = os.environ if env is None else env
        display = env.get('WAYLAND_DISPLAY') or ''
        runtime = env.get('XDG_RUNTIME_DIR') or ''
        if not display:
            raise OSError('WAYLAND_DISPLAY is not set')
        sock_path = Path(display) if display.startswith('/') else Path(runtime) / display
        self.out_w = max(1, int(out_width))
        self.out_h = max(1, int(out_height))
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(4.0)
        self.sock.connect(str(sock_path))
        self._buf = bytearray()
        self._next_id = 2
        self._mgr_id = 0
        self._ptr_id = 0
        self._bound_outputs: list[tuple[int, int]] = []
        try:
            self._setup(output_name)
        except Exception:
            self.close()
            raise

    def _alloc_id(self) -> int:
        oid = self._next_id
        self._next_id += 1
        return oid

    def _send(self, obj: int, opcode: int, payload: bytes = b''):
        hdr = struct.pack('=II', obj, ((8 + len(payload)) << 16) | (opcode & 0xffff))
        self.sock.sendall(hdr + payload)

    @staticmethod
    def _pack_str(s: str) -> bytes:
        raw = s.encode('utf-8') + b'\x00'
        pad = (4 - (len(raw) & 3)) & 3
        return struct.pack('=I', len(raw)) + raw + (b'\x00' * pad)

    def _recv_exact(self, n: int) -> bytes:
        while len(self._buf) < n:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise EOFError('Wayland socket closed')
            self._buf.extend(chunk)
        out = bytes(self._buf[:n])
        del self._buf[:n]
        return out

    def _sync(self, on_event=None):
        cb_id = self._alloc_id()
        self._send(1, 0, struct.pack('=I', cb_id))  # wl_display.sync
        while True:
            hdr = self._recv_exact(8)
            obj, size_op = struct.unpack('=II', hdr)
            size = size_op >> 16
            op = size_op & 0xffff
            data = self._recv_exact(max(0, size - 8))
            if obj == 1 and op == 0:
                raise OSError('Wayland protocol error on virtual pointer')
            if obj == cb_id and op == 0:
                break
            if on_event is not None:
                on_event(obj, op, data)

    def _registry_bind(self, reg_id: int, name: int, iface: str, version: int) -> int:
        new_id = self._alloc_id()
        payload = struct.pack('=I', name) + self._pack_str(iface) + struct.pack('=II', version, new_id)
        self._send(reg_id, 0, payload)
        return new_id

    def _setup(self, output_name: str | None):
        reg_id = self._alloc_id()
        self._send(1, 1, struct.pack('=I', reg_id))  # wl_display.get_registry
        vp_global: tuple[int, int] | None = None
        out_globals: list[tuple[int, int]] = []

        def on_reg(obj: int, op: int, data: bytes):
            nonlocal vp_global
            if obj != reg_id or op != 0 or len(data) < 12:
                return
            g_name, slen = struct.unpack_from('=II', data, 0)
            iface = data[8:8 + max(0, slen - 1)].decode('utf-8', 'replace')
            ver_off = 8 + ((slen + 3) & ~3)
            if ver_off + 4 > len(data):
                return
            ver, = struct.unpack_from('=I', data, ver_off)
            if iface == 'zwlr_virtual_pointer_manager_v1':
                vp_global = (g_name, ver)
            elif iface == 'wl_output':
                out_globals.append((g_name, ver))

        self._sync(on_reg)
        if vp_global is None:
            raise OSError('Compositor does not expose zwlr_virtual_pointer_manager_v1')

        mgr_ver = min(2, max(1, vp_global[1]))
        self._mgr_id = self._registry_bind(reg_id, vp_global[0], 'zwlr_virtual_pointer_manager_v1', mgr_ver)

        target_out_id = 0
        if output_name and mgr_ver >= 2 and out_globals:
            out_names: dict[int, str] = {}
            for g_name, g_ver in out_globals:
                bver = min(4, max(1, g_ver))
                oid = self._registry_bind(reg_id, g_name, 'wl_output', bver)
                self._bound_outputs.append((oid, bver))

            def on_out(obj: int, op: int, data: bytes):
                # wl_output.name is event opcode 4 (since v4)
                if op == 4 and any(oid == obj for oid, _ in self._bound_outputs) and len(data) >= 4:
                    slen, = struct.unpack_from('=I', data, 0)
                    out_names[obj] = data[4:4 + max(0, slen - 1)].decode('utf-8', 'replace')

            self._sync(on_out)
            for oid, _ in self._bound_outputs:
                if out_names.get(oid) == output_name:
                    target_out_id = oid
                    break

        self._ptr_id = self._alloc_id()
        if target_out_id and mgr_ver >= 2:
            # create_virtual_pointer_with_output(seat=0, output=target_out_id, id=ptr_id)
            self._send(self._mgr_id, 2, struct.pack('=III', 0, target_out_id, self._ptr_id))
        else:
            # create_virtual_pointer(seat=0, id=ptr_id)
            self._send(self._mgr_id, 0, struct.pack('=II', 0, self._ptr_id))
        self._sync()

    def move_local(self, lx: int, ly: int):
        if not self._ptr_id:
            return
        now = int(time.monotonic() * 1000) & 0xffffffff
        cx = max(0, min(self.out_w - 1, int(lx)))
        cy = max(0, min(self.out_h - 1, int(ly)))
        self._send(self._ptr_id, 1, struct.pack('=IIIII', now, cx, cy, self.out_w, self.out_h))
        self._send(self._ptr_id, 4)  # frame
        self._sync()

    def wheel_down(self, notches: int = 4, step_delay: float = 0.008):
        if not self._ptr_id or notches <= 0:
            return
        delta = (256 * 15) & 0xffffffff
        for idx in range(int(notches)):
            now = int(time.monotonic() * 1000) & 0xffffffff
            self._send(self._ptr_id, 5, struct.pack('=I', 0))  # axis_source(WHEEL=0)
            self._send(self._ptr_id, 7, struct.pack('=IIIi', now, 0, delta, 1))  # axis_discrete
            self._send(self._ptr_id, 4)  # frame
            if idx + 1 < notches and step_delay > 0:
                time.sleep(step_delay)
        self._sync()

    def close(self):
        if getattr(self, 'sock', None) is None:
            return
        try:
            if self._ptr_id:
                self._send(self._ptr_id, 8)  # zwlr_virtual_pointer_v1.destroy
                self._ptr_id = 0
            if self._mgr_id:
                self._send(self._mgr_id, 1)  # zwlr_virtual_pointer_manager_v1.destroy
                self._mgr_id = 0
            for oid, bver in self._bound_outputs:
                if bver >= 3:
                    self._send(oid, 0)  # wl_output.release
            self._bound_outputs.clear()
        except OSError:
            pass
        try:
            self.sock.close()
        except OSError:
            pass
        self.sock = None


def capture_region_rgb_frame(region: tuple[int, int, int, int], *, timeout: float = 5.0):
    """Capture a cursor-free RGB PIL Image of global logical `region` in memory via PPM."""
    from PIL import Image

    x, y, w, h = (int(v) for v in region)
    raw = subprocess.check_output(
        ['grim', '-g', f'{x},{y} {w}x{h}', '-t', 'ppm', '-'],
        stdin=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        timeout=timeout,
    )
    with Image.open(BytesIO(raw)) as im:
        return im.convert('RGB')


def discover_audio_sources() -> dict:
    """Query PulseAudio/PipeWire monitors (device audio) and microphones."""
    info = {
        'device_id': None, 'device_label': '',
        'mic_id': None, 'mic_label': '',
        'devices': [], 'mics': [],
    }
    if not shutil.which('pactl'):
        return info
    env = dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1')
    try:
        raw = subprocess.check_output(
            ['pactl', '--format=json', 'list', 'sources'],
            text=True, timeout=3, stderr=subprocess.DEVNULL, env=env
        )
        sources = json.loads(raw)
    except (OSError, subprocess.SubprocessError, ValueError):
        return info

    def _run_pactl(*args):
        try:
            return subprocess.check_output(
                ['pactl', *args], text=True, timeout=2, stderr=subprocess.DEVNULL, env=env
            ).strip()
        except (OSError, subprocess.SubprocessError):
            return ''

    default_sink = _run_pactl('get-default-sink')
    default_source = _run_pactl('get-default-source')

    sources = [s for s in sources if isinstance(s, dict) and isinstance(s.get('name'), str) and s['name']]
    monitors = [s for s in sources if media.is_monitor(s)]
    mics = [s for s in sources if not media.is_monitor(s)]

    monitor_entries = media.audio_entries(monitors)
    mic_entries = media.audio_entries(mics)
    info['devices'] = monitor_entries
    info['mics'] = mic_entries

    preferred_mon = next(
        (d for d in monitor_entries if default_sink and d['id'] == default_sink + '.monitor' and d.get('available', True)),
        None,
    )
    if preferred_mon:
        info['device_id'] = preferred_mon['id']
        info['device_label'] = preferred_mon['label']

    preferred_mic = next(
        (d for d in mic_entries if default_source and d['id'] == default_source and d.get('available', True)),
        None,
    )
    if preferred_mic:
        info['mic_id'] = preferred_mic['id']
        info['mic_label'] = preferred_mic['label']

    return info


def sync_recording_monitor_output(ff_pid: int, *, env=None) -> bool:
    """Keep `ff_pid`'s monitor capture stream on the active default sink.

    PipeWire (`pipewire-pulse`) migrates `@DEFAULT_MONITOR@` automatically,
    whereas classic PulseAudio pins `@DEFAULT_MONITOR@` at stream creation when
    a default microphone is set. Moving only monitor `source-output` streams
    makes mid-recording output switches seamless on both servers without
    disturbing microphone capture.
    """
    if not ff_pid or not shutil.which('pactl'):
        return False
    run_env = dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1') if env is None else env
    try:
        default_sink = subprocess.check_output(
            ['pactl', 'get-default-sink'],
            text=True, timeout=2, stderr=subprocess.DEVNULL, env=run_env,
        ).strip()
        if not default_sink:
            return False
        raw_sources = subprocess.check_output(
            ['pactl', '--format=json', 'list', 'sources'],
            text=True, timeout=3, stderr=subprocess.DEVNULL, env=run_env,
        )
        raw_outputs = subprocess.check_output(
            ['pactl', '--format=json', 'list', 'source-outputs'],
            text=True, timeout=3, stderr=subprocess.DEVNULL, env=run_env,
        )
        sources = json.loads(raw_sources)
        outputs = json.loads(raw_outputs)
    except (OSError, subprocess.SubprocessError, ValueError):
        return False

    target_name = f'{default_sink}.monitor'
    src_by_idx: dict[int, dict] = {}
    target_exists = False
    for src in sources:
        if not isinstance(src, dict):
            continue
        idx = src.get('index')
        if type(idx) is int:
            src_by_idx[idx] = src
        if src.get('name') == target_name and media.is_monitor(src):
            target_exists = True
    if not target_exists:
        return False

    moved = False
    for item in outputs:
        if not isinstance(item, dict):
            continue
        props = item.get('properties') or {}
        if str(props.get('application.process.id') or '') != str(ff_pid):
            continue
        cur_src = src_by_idx.get(item.get('source'))
        if cur_src is None or not media.is_monitor(cur_src):
            continue
        if cur_src.get('name') == target_name:
            continue
        so_idx = item.get('index')
        if type(so_idx) is int:
            res = subprocess.run(
                ['pactl', 'move-source-output', str(so_idx), target_name],
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL, timeout=2, env=run_env, check=False,
            )
            if res.returncode == 0:
                moved = True
    return moved


def ffmpeg_hybrid_movflags(ffmpeg_bin: str = 'ffmpeg') -> str:
    """Return FFmpeg movflags for crash-safe Hybrid MP4 (FFmpeg 7.1+ hybrid_fragmented)."""
    global _HYBRID_FLAGS_CACHE
    if _HYBRID_FLAGS_CACHE is not None and ffmpeg_bin == 'ffmpeg':
        return _HYBRID_FLAGS_CACHE
    flags = '+frag_keyframe+empty_moov+default_base_moof'
    try:
        out = subprocess.check_output(
            [ffmpeg_bin, '-hide_banner', '-h', 'muxer=mp4'],
            text=True, timeout=4, stderr=subprocess.STDOUT
        )
        if 'hybrid_fragmented' in out:
            flags = '+hybrid_fragmented'
    except (OSError, subprocess.SubprocessError):
        pass
    if ffmpeg_bin == 'ffmpeg':
        _HYBRID_FLAGS_CACHE = flags
    return flags


def build_grim_command(
    output_path: str | Path,
    *,
    mode: str,
    pointer: bool,
    region: tuple[int, int, int, int] | None = None,
    output_name: str | None = None,
) -> list[str]:
    cmd = ['grim']
    if pointer:
        cmd.append('-c')
    if mode in ('selection', 'window') and region is not None:
        x, y, w, h = (int(v) for v in region)
        cmd.extend(['-g', f'{x},{y} {w}x{h}'])
    elif mode == 'screen' and output_name:
        cmd.extend(['-o', output_name])
    cmd.append(str(output_path))
    return cmd


def note_area_png(region, outputs, locked):
    """Read only the confirmed area, in memory. A changed target needs a fresh pick."""
    changed = 'The display changed. Select the screen area again.'
    if locked() or not region or outputs != discover_outputs():
        raise ValueError(changed)
    try:
        _, region = capture_target(dict(command='screenshot', region=list(region)), outputs)
    except ValueError:
        raise ValueError(changed)
    scale = max(out['scale'] for out in outputs)
    too_large = 'This image is too large for Notes. Select a smaller area.'
    width, height = (math.ceil(value * scale) for value in region[2:])
    if max(width, height) > 16384 or width * height > 24_000_000:
        raise ValueError(too_large)
    cmd = build_grim_command('-', mode='selection', pointer=False, region=region)
    if locked():
        raise ValueError(changed)
    png = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, timeout=10)
    if len(png) > 16 * 1024 * 1024:
        raise ValueError(too_large)
    if not png.startswith(b'\x89PNG\r\n\x1a\n') or locked() or outputs != discover_outputs():
        raise ValueError(changed)
    return png


def build_screencopy_command(
    helper_path: str | Path,
    *,
    pointer: bool,
    fps: int = 30,
    region: tuple[int, int, int, int] | None = None,
    output_name: str | None = None,
    probe: bool = False,
    inhibit_idle: bool = False,
) -> list[str]:
    cmd = [str(helper_path), '--cursor', '1' if pointer else '0', '--fps', str(int(fps))]
    if output_name:
        cmd.extend(['--output', output_name])
    if region is not None:
        x, y, w, h = (int(v) for v in region)
        cmd.extend(['--region', f'{x},{y},{w},{h}'])
    if inhibit_idle and not probe:
        cmd.append('--inhibit-idle')
    if probe:
        cmd.append('--probe')
    return cmd


def format_recording_elapsed(elapsed_seconds: int) -> str:
    """Format elapsed recording seconds as MM:SS under 1 hour and H:MM:SS at 1h+."""
    total = max(0, int(elapsed_seconds))
    hh, rem = divmod(total, 3600)
    mm, ss = divmod(rem, 60)
    if hh > 0:
        return f'{hh}:{mm:02d}:{ss:02d}'
    return f'{mm:02d}:{ss:02d}'


def estimate_mic_meter_peak(
    raw_peak: float,
    *,
    agc_enabled: bool,
    gain_state: float = 6.0,
) -> tuple[float, float]:
    """Map a raw linear mic peak [0..1] to the displayed meter peak and updated AGC gain.

    When `agc_enabled` is True, mirrors the broadcast AGC gate (-43 dBFS), up-to-16x
    speech normalization, and -1 dBFS brickwall limiter so live meters and panel
    voice-activity bars match the normalized level recorded into the MP4.
    """
    sample = max(0.0, min(1.0, float(raw_peak)))
    gain = max(1.0, min(16.0, float(gain_state)))
    if not agc_enabled:
        return sample, gain
    if sample < 0.007:
        # Below noise gate: suppress background hiss/rumble without updating speech gain.
        return sample * 0.22, gain
    desired_gain = max(1.0, min(16.0, 0.72 / max(0.010, sample)))
    # Fast downward reduction on loud bursts; smooth upward recovery on quiet voices.
    alpha = 0.45 if desired_gain < gain else 0.14
    gain = max(1.0, min(16.0, gain + alpha * (desired_gain - gain)))
    boosted = sample * gain
    if boosted > 0.72:
        boosted = 0.72 + 0.171 * math.tanh((boosted - 0.72) / 0.22)
    return max(0.0, min(0.891, boosted)), gain


def free_disk_bytes(directory: Path) -> int | None:
    """Return available non-superuser bytes on `directory`'s filesystem, or None if unknown."""
    try:
        st = os.statvfs(directory)
        if st.f_blocks <= 0:
            return None
        return int(st.f_bavail) * int(st.f_frsize)
    except OSError:
        return None


def build_ffmpeg_command(
    output_path: str | Path,
    *,
    width: int,
    height: int,
    pixfmt: str = 'bgr0',
    fps: int = 30,
    device_audio: str | None = None,
    mic_audio: str | None = None,
    mic_agc: bool = True,
    webcam_device: str | None = None,
    hybrid_flags: str = '+hybrid_fragmented',
    ffmpeg_bin: str = 'ffmpeg',
) -> list[str]:
    """Build an FFmpeg command producing a crash-safe Hybrid MP4 from raw screencopy stdin."""
    cmd = [
        ffmpeg_bin, '-hide_banner', '-loglevel', 'warning', '-n',
        '-thread_queue_size', '16',
        '-f', 'rawvideo',
        '-pixel_format', pixfmt,
        '-video_size', f'{int(width)}x{int(height)}',
        '-framerate', str(int(fps)),
        '-i', 'pipe:0',
    ]

    next_idx = 1
    webcam_idx = None
    if webcam_device:
        webcam_idx = next_idx
        next_idx += 1
        if webcam_device == 'testsrc2':
            cmd.extend(['-f', 'lavfi', '-i', f'testsrc2=size=320x240:rate={int(fps)}'])
        else:
            cmd.extend([
                '-thread_queue_size', '32',
                '-f', 'v4l2',
                '-video_size', '640x480', '-i', webcam_device,
            ])

    dev_audio_idx = None
    mic_audio_idx = None
    if device_audio:
        dev_audio_idx = next_idx
        next_idx += 1
        cmd.extend(['-thread_queue_size', '1024', '-f', 'pulse', '-i', device_audio])
    if mic_audio:
        mic_audio_idx = next_idx
        next_idx += 1
        cmd.extend(['-thread_queue_size', '1024', '-f', 'pulse', '-i', mic_audio])

    even_w, even_h = even_dimensions(width, height)
    filters = []
    if webcam_idx is not None:
        pip_w = max(160, min(320, int(even_w * 0.22))) & ~1
        filters.append(f'[0:v]scale={even_w}:{even_h},setsar=1[base]')
        filters.append(
            f'[{webcam_idx}:v]scale={pip_w}:-2:force_original_aspect_ratio=decrease,'
            f'pad=iw+6:ih+6:3:3:color=0x161d2e[cam]'
        )
        filters.append('[base][cam]overlay=W-w-16:H-h-16:eof_action=pass,format=yuv420p[vout]')
        video_map = '[vout]'
    else:
        filters.append(f'[0:v]scale={even_w}:{even_h},format=yuv420p[vout]')
        video_map = '[vout]'

    audio_map = None
    mic_chain = MIC_AGC_FILTER if mic_agc else AUDIO_SYNC_FILTER
    if dev_audio_idx is not None and mic_audio_idx is not None:
        filters.append(f'[{dev_audio_idx}:a]{AUDIO_SYNC_FILTER}[sysa]')
        filters.append(f'[{mic_audio_idx}:a]{mic_chain}[mica]')
        # Disable amix's default 1/N (-6 dB) attenuation so normalized voice keeps full
        # broadcast loudness alongside system audio, guarded by a -1 dBFS master limiter.
        filters.append(
            '[sysa][mica]amix=inputs=2:duration=longest:dropout_transition=0:'
            'weights=0.85 1:normalize=0,'
            'alimiter=limit=0.891:attack=5:release=50:level=false[aout]'
        )
        audio_map = '[aout]'
    elif mic_audio_idx is not None:
        filters.append(f'[{mic_audio_idx}:a]{mic_chain}[aout]')
        audio_map = '[aout]'
    elif dev_audio_idx is not None:
        filters.append(f'[{dev_audio_idx}:a]{AUDIO_SYNC_FILTER}[aout]')
        audio_map = '[aout]'

    cmd.extend(['-filter_complex', ';'.join(filters)])
    cmd.extend(['-map', video_map])
    if audio_map is not None:
        cmd.extend(['-map', audio_map])

    # The desktop video runner can provide a known H.264-capable VA-API node.
    # Keep the generic path available on machines without a hardware encoder.
    if device := os.getenv('LUMEN_VIDEO_DEVICE'):
        cmd[1:1] = ['-vaapi_device', device]
        graph = cmd.index('-filter_complex') + 1
        cmd[graph] = cmd[graph].replace('format=yuv420p[vout]', 'format=nv12,hwupload[vout]')
        cmd.extend(['-c:v', 'h264_vaapi', '-qp', '20', '-g', str(max(1, int(fps))), '-bf', '0'])
    else:
        cmd.extend([
            '-c:v', 'libx264', '-threads', '6',
            '-preset', 'veryfast',
            '-tune', 'zerolatency',
            '-crf', '22',
            '-pix_fmt', 'yuv420p',
            '-g', str(max(1, int(fps))),
            '-keyint_min', str(max(1, int(fps))),
            '-sc_threshold', '0',
        ])
    if audio_map is not None:
        cmd.extend(['-c:a', 'aac', '-b:a', '160k', '-ac', '2', '-ar', '48000'])
    else:
        cmd.append('-an')

    if webcam_idx is not None or dev_audio_idx is not None or mic_audio_idx is not None:
        # Stop muxing cleanly as soon as the screen video stream (pipe:0) ends.
        cmd.append('-shortest')

    cmd.extend([
        '-movflags', hybrid_flags,
        '-frag_duration', '2000000',
        '-flush_packets', '1',
        '-f', 'mp4',
        str(output_path),
    ])
    return cmd


def play_shutter_sound(wav_path: Path) -> bool:
    """Play the camera shutter sound asynchronously without failing headless sessions."""
    if not wav_path.is_file():
        return False
    for player in ('paplay', 'pw-play', 'aplay'):
        binary = shutil.which(player)
        if not binary:
            continue
        try:
            subprocess.Popen(
                [binary, str(wav_path)],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return True
        except OSError:
            continue
    return False


def usable_recording(path: Path) -> bool:
    """Only a movie with a readable video track and positive duration/frames may become the last capture."""
    try:
        if not path.is_file() or path.stat().st_size <= 0:
            return False
        raw = subprocess.check_output([
            'ffprobe', '-v', 'error', '-select_streams', 'v:0',
            '-show_entries', 'format=duration:stream=codec_type,duration,nb_frames',
            '-of', 'json', str(path),
        ], stderr=subprocess.DEVNULL, text=True, timeout=12)
        info = json.loads(raw)
        streams = info.get('streams') or []
        if not streams:
            return False
        v0 = streams[0]
        for cand in (v0.get('duration'), (info.get('format') or {}).get('duration')):
            if cand not in (None, 'N/A', ''):
                try:
                    if float(cand) > 0:
                        return True
                except (TypeError, ValueError):
                    pass
        nb = v0.get('nb_frames')
        return nb not in (None, 'N/A', '') and int(nb) > 0
    except (OSError, ValueError, TypeError, subprocess.SubprocessError):
        return False


def joining_files(out_path: Path) -> tuple[Path, Path]:
    """What `concat_recording_segments` writes beside the recording while it works."""
    return out_path.with_name(f'.{out_path.stem}.concat.txt'), out_path.with_name(f'.{out_path.stem}.merged.mp4')


def concat_recording_segments(
    segments: list[Path],
    out_path: Path,
    *,
    ffmpeg_bin: str = 'ffmpeg',
) -> bool:
    """Losslessly concatenate paused recording segments into out_path without re-encoding."""
    existing = [p for p in segments if p.is_file() and p.stat().st_size > 0]
    if not existing:
        return False
    if len(existing) == 1:
        if existing[0] != out_path:
            try:
                existing[0].replace(out_path)
            except OSError:
                return False
        return usable_recording(out_path)

    list_path, merged_tmp = joining_files(out_path)
    try:
        lines = []
        for seg in existing:
            escaped = str(seg.resolve()).replace("'", "'\\''")
            lines.append(f"file '{escaped}'\n")
        list_path.write_text(''.join(lines), encoding='utf-8')
        res = subprocess.run(
            [
                ffmpeg_bin, '-hide_banner', '-loglevel', 'warning', '-y',
                '-f', 'concat', '-safe', '0', '-i', str(list_path),
                '-c', 'copy',
                '-movflags', '+faststart',
                str(merged_tmp),
            ],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=180,
            check=False,
            preexec_fn=_end_with_shell,
        )
        if res.returncode != 0 or not usable_recording(merged_tmp):
            return False
        merged_tmp.replace(out_path)
        for seg in existing:
            if seg != out_path:
                seg.unlink(missing_ok=True)
        return True
    except (OSError, subprocess.SubprocessError):
        return False
    finally:
        list_path.unlink(missing_ok=True)
        if merged_tmp.exists() and merged_tmp != out_path:
            merged_tmp.unlink(missing_ok=True)


def reveal_recording_segments(segments: list[Path], out_path: Path) -> list[Path]:
    """Give the parts of a recording that could not be joined names a person can find.

    Joining needs as much room again as the recording. When the disk is what ran out,
    the parts stay where they are and only stop being hidden files.
    """
    kept = []
    for segment in segments:
        if not segment.is_file() or segment.stat().st_size == 0:
            continue
        if segment != out_path:
            number = len(kept) + 1
            target = out_path.with_name(f'{out_path.stem} (part {number}).mp4')
            while os.path.lexists(target):
                number += 1
                target = out_path.with_name(f'{out_path.stem} (part {number}).mp4')
            try:
                segment.rename(target)
            except OSError:
                continue
            segment = target
        kept.append(segment)
    return kept


_LIBC = ctypes.CDLL(None, use_errno=True)


def _end_with_shell():
    """Runs in the recorder before it starts. It must not outlive the shell and its stop button."""
    _LIBC.prctl(1, signal.SIGINT)   # PR_SET_PDEATHSIG


WEBCAM_PRESET_WIDTHS = (176, 240, 336)
WEBCAM_MIN_WIDTH = 128
WEBCAM_MAX_WIDTH = 480
WEBCAM_CORNER_HIT = 16
WEBCAM_FRAME_W = 640
WEBCAM_FRAME_H = 480
WEBCAM_FRAME_BYTES = WEBCAM_FRAME_W * WEBCAM_FRAME_H * 4


def webcam_card_rect(
    target_rect: tuple[int, int, int, int],
    pos: tuple[float, float],
    width: int,
    *,
    top_inset: int = 16,
    margin: int = 16,
) -> tuple[int, int, int, int]:
    """Compute a clamped 4:3 webcam card rectangle inside `target_rect`."""
    tx, ty, tw, th = (int(v) for v in target_rect)
    max_w_by_w = max(80, tw - 2 * margin)
    max_w_by_h = max(80, int(((th - top_inset - margin) * 4) // 3))
    max_w = max(80, min(WEBCAM_MAX_WIDTH, max_w_by_w, max_w_by_h))
    min_w = min(WEBCAM_MIN_WIDTH, max_w)
    bw = max(min_w, min(max_w, int(round(width))))
    bh = max(60, int(round(bw * 3 / 4)))
    fx = max(0.0, min(1.0, float(pos[0])))
    fy = max(0.0, min(1.0, float(pos[1])))
    avail_w = max(0, tw - 2 * margin - bw)
    avail_h = max(0, th - top_inset - margin - bh)
    bx = tx + margin + int(round(fx * avail_w))
    by = ty + top_inset + int(round(fy * avail_h))
    return (bx, by, bw, bh)


def webcam_pos_from_rect(
    target_rect: tuple[int, int, int, int],
    card_rect: tuple[int, int, int, int],
    *,
    top_inset: int = 16,
    margin: int = 16,
) -> tuple[float, float]:
    """Normalize a card's position inside `target_rect` to `[0.0..1.0]`."""
    tx, ty, tw, th = (int(v) for v in target_rect)
    bx, by, bw, bh = (int(v) for v in card_rect)
    avail_w = max(0, tw - 2 * margin - bw)
    avail_h = max(0, th - top_inset - margin - bh)
    fx = 1.0 if avail_w == 0 else max(0.0, min(1.0, (bx - (tx + margin)) / avail_w))
    fy = 1.0 if avail_h == 0 else max(0.0, min(1.0, (by - (ty + top_inset)) / avail_h))
    return (fx, fy)


def webcam_resize_corner(
    corner: str,
    anchor_rect: tuple[int, int, int, int],
    pointer_xy: tuple[float, float],
    target_rect: tuple[int, int, int, int],
    *,
    top_inset: int = 16,
    margin: int = 16,
) -> tuple[int, int, int, int]:
    """Resize a 4:3 card from `corner` ('nw', 'ne', 'sw', 'se') keeping the opposite corner fixed."""
    ax, ay, aw, ah = (int(v) for v in anchor_rect)
    px, py = float(pointer_xy[0]), float(pointer_xy[1])
    tx, ty, tw, th = (int(v) for v in target_rect)
    fx = ax + aw if 'w' in corner else ax
    fy = ay + ah if 'n' in corner else ay
    raw_w = (fx - px) if 'w' in corner else (px - fx)
    raw_h = (fy - py) if 'n' in corner else (py - fy)
    raw_w = max(raw_w, raw_h * 4.0 / 3.0)
    avail_x = (fx - (tx + margin)) if 'w' in corner else ((tx + tw - margin) - fx)
    avail_y = (fy - (ty + top_inset)) if 'n' in corner else ((ty + th - margin) - fy)
    max_w = max(80, min(WEBCAM_MAX_WIDTH, int(avail_x), int(avail_y * 4.0 / 3.0)))
    min_w = min(WEBCAM_MIN_WIDTH, max_w)
    bw = max(min_w, min(max_w, int(round(raw_w))))
    bh = max(60, int(round(bw * 3 / 4)))
    bx = fx - bw if 'w' in corner else fx
    by = fy - bh if 'n' in corner else fy
    return (int(bx), int(by), int(bw), int(bh))


def next_webcam_preset_width(current_w: int) -> int:
    """Step through Compact (176), Medium (240), and Large (336) presets."""
    for preset in WEBCAM_PRESET_WIDTHS:
        if current_w < preset - 12:
            return preset
    return WEBCAM_PRESET_WIDTHS[0]


def webcam_ffmpeg_command(device: str, *, retry_no_size: bool = False) -> list[str]:
    """Build an FFmpeg command emitting raw 640x480 BGRA frames for the live webcam card."""
    if device == 'testsrc2':
        return [
            'ffmpeg', '-hide_banner', '-loglevel', 'error', '-re',
            '-f', 'lavfi', '-i', f'testsrc2=size={WEBCAM_FRAME_W}x{WEBCAM_FRAME_H}:rate=24',
            '-f', 'rawvideo', '-pix_fmt', 'bgra', 'pipe:1',
        ]
    if device in ('testsrc2:alt', 'smptebars'):
        return [
            'ffmpeg', '-hide_banner', '-loglevel', 'error', '-re',
            '-f', 'lavfi', '-i', f'smptebars=size={WEBCAM_FRAME_W}x{WEBCAM_FRAME_H}:rate=24',
            '-f', 'rawvideo', '-pix_fmt', 'bgra', 'pipe:1',
        ]
    cmd = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-fflags', 'nobuffer', '-flags', 'low_delay', '-f', 'v4l2']
    if not retry_no_size:
        cmd.extend(['-video_size', f'{WEBCAM_FRAME_W}x{WEBCAM_FRAME_H}'])
    cmd.extend([
        '-i', device,
        '-vf', f'scale={WEBCAM_FRAME_W}:{WEBCAM_FRAME_H}:force_original_aspect_ratio=increase,crop={WEBCAM_FRAME_W}:{WEBCAM_FRAME_H}',
        '-threads', '2',
        '-f', 'rawvideo', '-pix_fmt', 'bgra', 'pipe:1',
    ])
    return cmd


def load_preferences(personal: bool, path: Path = CONFIG_FILE) -> dict:
    defaults = {
        'mode': 'screen',
        'kind': 'screenshot',
        'pointer': True, 'sound': True,
        'clipboard': True,
        'inspectAutoCopy': False,
        'deviceAudio': False,
        'micAudio': False,
        'micAgc': True,
        'webcam': False,
        'micAudioSource': '',
        'webcamDevice': '',
        'webcamWidth': 240,
        'webcamPos': [1.0, 1.0],
        'delay': 0,
        'picturesDir': str(default_pictures_dir()),
        'videosDir': str(default_videos_dir()),
    }
    if not personal:
        return defaults
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
        if not isinstance(data, dict):
            return defaults
    except (OSError, ValueError):
        return defaults
    if data.get('mode') in VALID_MODES:
        defaults['mode'] = data['mode']
    if data.get('kind') in VALID_KINDS:
        defaults['kind'] = data['kind']
    for key in ('pointer', 'sound', 'clipboard', 'inspectAutoCopy', 'deviceAudio', 'micAudio', 'micAgc', 'webcam'):
        if isinstance(data.get(key), bool):
            defaults[key] = data[key]
    for key in ('micAudioSource', 'webcamDevice'):
        val = data.get(key)
        if isinstance(val, str):
            defaults[key] = val.strip()
    width = data.get('webcamWidth')
    if isinstance(width, int) and not isinstance(width, bool):
        defaults['webcamWidth'] = max(WEBCAM_MIN_WIDTH, min(WEBCAM_MAX_WIDTH, width))
    pos = data.get('webcamPos')
    if (isinstance(pos, (list, tuple)) and len(pos) == 2
            and all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in pos)):
        defaults['webcamPos'] = [max(0.0, min(1.0, float(pos[0]))), max(0.0, min(1.0, float(pos[1])))]
    if data.get('delay') in VALID_DELAYS:
        defaults['delay'] = data['delay']
    for key in ('picturesDir', 'videosDir'):
        val = data.get(key)
        if isinstance(val, str) and val.startswith('/'):
            defaults[key] = val
    return defaults


def save_preferences(personal: bool, prefs: dict, path: Path = CONFIG_FILE) -> None:
    if not personal:
        return
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        pos = prefs.get('webcamPos') or [1.0, 1.0]
        payload = {
            'mode': prefs['mode'],
            'kind': prefs['kind'],
            'pointer': bool(prefs['pointer']),
            'sound': bool(prefs['sound']),
            'clipboard': bool(prefs['clipboard']),
            'inspectAutoCopy': bool(prefs.get('inspectAutoCopy', False)),
            'deviceAudio': bool(prefs['deviceAudio']),
            'micAudio': bool(prefs['micAudio']),
            'micAgc': bool(prefs.get('micAgc', True)),
            'webcam': bool(prefs['webcam']),
            'micAudioSource': str(prefs.get('micAudioSource') or ''),
            'webcamDevice': str(prefs.get('webcamDevice') or ''),
            'webcamWidth': max(WEBCAM_MIN_WIDTH, min(WEBCAM_MAX_WIDTH, int(prefs.get('webcamWidth', 240)))),
            'webcamPos': [max(0.0, min(1.0, float(pos[0]))), max(0.0, min(1.0, float(pos[1])))],
            'delay': int(prefs['delay']),
            'picturesDir': str(prefs['picturesDir']),
            'videosDir': str(prefs['videosDir']),
        }
        path.write_text(json.dumps(payload, indent=2) + '\n', encoding='utf-8')
    except OSError:
        pass


def draw_tray_icon(ctx, width: int, height: int, state: str, countdown: int = 0, pulse: bool = False, aperture: float = 0.0):
    """Draw the crisp monochrome idle icon, countdown badge, or red recording icon."""
    if cairo is None:
        return
    cx, cy = width / 2.0, height / 2.0
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)

    if state in ('saved', 'error'):
        ctx.set_source_rgb(1, 1, 1)
        ctx.set_line_width(2.4)
        if state == 'saved':
            ctx.move_to(cx-7, cy)
            ctx.line_to(cx-2, cy+5)
            ctx.line_to(cx+7, cy-5)
        else:
            ctx.arc(cx, cy, 9, 0, math.tau)
            ctx.stroke()
            ctx.move_to(cx, cy-5)
            ctx.line_to(cx, cy+1)
            ctx.move_to(cx, cy+5)
            ctx.line_to(cx, cy+5)
        ctx.stroke()
        return

    if state == 'countdown':
        r = min(width, height) * 0.44
        ctx.set_source_rgba(0.92, 0.22, 0.22, 1.0)
        ctx.arc(cx, cy, r, 0, math.tau)
        ctx.fill()
        label = str(max(1, int(countdown)))
        ctx.select_font_face('Google Sans Flex', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
        ctx.set_font_size(11.5 if len(label) == 1 else 9.5)
        ext = ctx.text_extents(label)
        ctx.set_source_rgba(1.0, 1.0, 1.0, 1.0)
        ctx.move_to(cx - (ext.width / 2.0 + ext.x_bearing), cy - (ext.height / 2.0 + ext.y_bearing))
        ctx.show_text(label)
        return

    if state == 'recording':
        r = min(width, height) * 0.44
        alpha = 0.88 if pulse else 1.0
        ctx.set_source_rgba(0.92, 0.19, 0.19, alpha)
        ctx.arc(cx, cy, r, 0, math.tau)
        ctx.fill()
        # Crisp white stop square so clicking clearly stops recording
        sq = 6.5
        ctx.set_source_rgba(1.0, 1.0, 1.0, 0.98)
        ctx.rectangle(cx - sq / 2.0, cy - sq / 2.0, sq, sq)
        ctx.fill()
        return

    # Idle or brief screenshot capture flash (red when capturing, white when idle)
    if state == 'capturing':
        ctx.set_source_rgba(0.95, 0.24, 0.24, 1.0)
    else:
        ctx.set_source_rgba(1.0, 1.0, 1.0, 0.96)

    # Compact 18x18 camera outline centered in allocation
    ox, oy = cx - 9.0, cy - 9.0
    ctx.set_line_width(1.55)
    # Camera body rounded rect with top prism bump
    ctx.move_to(ox + 2.5, oy + 5.5)
    ctx.line_to(ox + 5.8, oy + 5.5)
    ctx.line_to(ox + 7.1, oy + 3.5)
    ctx.line_to(ox + 10.9, oy + 3.5)
    ctx.line_to(ox + 12.2, oy + 5.5)
    ctx.line_to(ox + 15.5, oy + 5.5)
    ctx.arc(ox + 15.5, oy + 7.0, 1.5, -math.pi / 2, 0)
    ctx.line_to(ox + 17.0, oy + 13.5)
    ctx.arc(ox + 15.5, oy + 13.5, 1.5, 0, math.pi / 2)
    ctx.line_to(ox + 2.5, oy + 15.0)
    ctx.arc(ox + 2.5, oy + 13.5, 1.5, math.pi / 2, math.pi)
    ctx.line_to(ox + 1.0, oy + 7.0)
    ctx.arc(ox + 2.5, oy + 7.0, 1.5, math.pi, 3 * math.pi / 2)
    ctx.close_path()
    ctx.stroke()
    # Lens circle (winks smoothly when shutter aperture spring fires)
    lens_r = 2.8 * max(0.38, 1.0 - 0.56 * max(0.0, min(1.15, float(aperture))))
    ctx.new_sub_path()
    ctx.arc(ox + 9.0, oy + 10.2, lens_r, 0, math.tau)
    ctx.stroke()


def draw_recording_mic_icon(ctx, width: int, height: int, level_step: int = 0, muted: bool = False):
    """Draw the recording mic control icon. Never uses red (g < 90) so stop-button detection stays exact."""
    if cairo is None:
        return
    cx, cy = width / 2.0, height / 2.0
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    if muted:
        # Warm amber (#F59F00) clearly indicates mute without colliding with red stop pixels.
        ctx.set_source_rgba(245 / 255.0, 159 / 255.0, 0.0, 0.98)
        mx = cx
    else:
        ctx.set_source_rgba(1.0, 1.0, 1.0, 0.96)
        mx = cx - 4.0

    # Mic capsule
    ctx.set_line_width(1.5)
    ctx.arc(mx, cy - 3.5, 2.7, math.pi, 0)
    ctx.line_to(mx + 2.7, cy + 0.5)
    ctx.arc(mx, cy + 0.5, 2.7, 0, math.pi)
    ctx.close_path()
    ctx.fill()

    # Cradle arc + stem
    ctx.new_sub_path()
    ctx.arc(mx, cy + 0.5, 5.0, 0, math.pi)
    ctx.stroke()
    ctx.move_to(mx, cy + 5.5)
    ctx.line_to(mx, cy + 8.0)
    ctx.move_to(mx - 2.6, cy + 8.0)
    ctx.line_to(mx + 2.6, cy + 8.0)
    ctx.stroke()

    if muted:
        ctx.set_line_width(1.8)
        ctx.move_to(mx - 6.5, cy - 6.5)
        ctx.line_to(mx + 6.5, cy + 6.5)
        ctx.stroke()
        return

    # 3 subtle vertical voice-level bars to the right of the mic
    step = max(0, min(4, int(level_step)))
    heights = (4.5, 8.0, 12.0)
    for idx, bar_h in enumerate(heights):
        lit = step > idx
        if lit:
            ctx.set_source_rgba(64 / 255.0, 192 / 255.0, 87 / 255.0, 0.96)
        else:
            ctx.set_source_rgba(1.0, 1.0, 1.0, 0.25)
        bx = cx + 2.6 + idx * 3.1
        by = cy + 6.0 - bar_h
        ctx.rectangle(bx, by, 2.0, bar_h)
        ctx.fill()


def draw_recording_cam_icon(ctx, width: int, height: int, hidden: bool = False):
    """Draw the recording webcam toggle icon. Never uses red (g < 90)."""
    if cairo is None:
        return
    cx, cy = width / 2.0, height / 2.0
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    if hidden:
        ctx.set_source_rgba(245 / 255.0, 159 / 255.0, 0.0, 0.98)
    else:
        ctx.set_source_rgba(1.0, 1.0, 1.0, 0.96)

    # Video camera body rounded rect + lens cone
    bx, by, bw, bh, r = cx - 8.5, cy - 5.0, 11.5, 10.0, 2.0
    ctx.new_sub_path()
    ctx.arc(bx + bw - r, by + r, r, -math.pi / 2, 0)
    ctx.arc(bx + bw - r, by + bh - r, r, 0, math.pi / 2)
    ctx.arc(bx + r, by + bh - r, r, math.pi / 2, math.pi)
    ctx.arc(bx + r, by + r, r, math.pi, 3 * math.pi / 2)
    ctx.close_path()
    ctx.set_line_width(1.55)
    ctx.stroke()

    ctx.move_to(bx + bw + 0.5, cy - 1.8)
    ctx.line_to(cx + 8.0, cy - 4.5)
    ctx.line_to(cx + 8.0, cy + 4.5)
    ctx.line_to(bx + bw + 0.5, cy + 1.8)
    ctx.close_path()
    ctx.stroke()

    if hidden:
        ctx.set_line_width(1.8)
        ctx.move_to(cx - 8.5, cy - 7.0)
        ctx.line_to(cx + 8.5, cy + 7.0)
        ctx.stroke()
    else:
        ctx.set_source_rgba(64 / 255.0, 192 / 255.0, 87 / 255.0, 0.98)
        ctx.new_sub_path()
        ctx.arc(bx + 3.2, by + 3.2, 1.6, 0, math.tau)
        ctx.fill()


def draw_private_icon(ctx, width: int, height: int):
    """Draw a crossed-out eye: private content is hidden from the shared screen."""
    if cairo is None:
        return
    cx, cy = width / 2.0, height / 2.0
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.96)
    ctx.set_line_width(1.55)
    ctx.move_to(cx - 8.5, cy)
    ctx.curve_to(cx - 4.5, cy - 6.5, cx + 4.5, cy - 6.5, cx + 8.5, cy)
    ctx.curve_to(cx + 4.5, cy + 6.5, cx - 4.5, cy + 6.5, cx - 8.5, cy)
    ctx.close_path()
    ctx.stroke()
    ctx.arc(cx, cy, 2.4, 0, math.tau)
    ctx.stroke()
    ctx.set_line_width(1.8)
    ctx.move_to(cx - 7.0, cy - 7.0)
    ctx.line_to(cx + 7.0, cy + 7.0)
    ctx.stroke()


def draw_recording_pause_icon(ctx, width: int, height: int, paused: bool = False):
    """Draw the recording pause/resume control icon. Never uses red (g < 90)."""
    if cairo is None:
        return
    cx, cy = width / 2.0, height / 2.0
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    if paused:
        # Warm amber (#F59F00) Resume play triangle — matches Muted / Cam off palette.
        ctx.set_source_rgba(245 / 255.0, 159 / 255.0, 0.0, 0.98)
        ctx.move_to(cx - 4.2, cy - 6.0)
        ctx.line_to(cx + 6.2, cy)
        ctx.line_to(cx - 4.2, cy + 6.0)
        ctx.close_path()
        ctx.fill()
        return

    # Crisp white double pause bars
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.96)
    bar_w, bar_h, gap = 3.2, 11.4, 3.0
    left_x = cx - gap / 2.0 - bar_w
    right_x = cx + gap / 2.0
    top_y = cy - bar_h / 2.0
    r = 1.1
    for bx in (left_x, right_x):
        ctx.new_sub_path()
        ctx.arc(bx + bar_w - r, top_y + r, r, -math.pi / 2, 0)
        ctx.arc(bx + bar_w - r, top_y + bar_h - r, r, 0, math.pi / 2)
        ctx.arc(bx + r, top_y + bar_h - r, r, math.pi / 2, math.pi)
        ctx.arc(bx + r, top_y + r, r, math.pi, 3 * math.pi / 2)
        ctx.close_path()
        ctx.fill()


class WebcamStage:
    """Borderless 4:3 Wayland rounded-card webcam preview and live recorded PiP."""

    def __init__(self, on_geometry_changed):
        self.on_geometry_changed = on_geometry_changed
        self.monitor = None
        self.monitor_rect = (0, 0, 1600, 1000)
        self.local_target = (0, 0, 1600, 1000)
        self.top_inset = 48
        self.norm_pos = (1.0, 1.0)
        self.card_width = 240
        self.card_rect = webcam_card_rect(self.local_target, self.norm_pos, self.card_width, top_inset=self.top_inset)
        self.device = None
        self.visible = False
        self.dragging = False
        self.resizing = None
        self.drag_offset = (0.0, 0.0)
        self.resize_anchor = self.card_rect
        self._lock = threading.Lock()
        self._front_buf = bytearray(WEBCAM_FRAME_BYTES)
        self._draw_buf = bytearray(WEBCAM_FRAME_BYTES)
        self._draw_surface = (
            cairo.ImageSurface.create_for_data(
                self._draw_buf, cairo.FORMAT_ARGB32, WEBCAM_FRAME_W, WEBCAM_FRAME_H, WEBCAM_FRAME_W * 4
            )
            if cairo is not None else None
        )
        self._has_frame = False
        self._redraw_pending = False
        self._stream_gen = 0
        self._stop_event = threading.Event()
        self._proc = None
        self._thread = None

        self.win = Gtk.Window()
        Layer.init_for_window(self.win)
        Layer.set_namespace(self.win, 'lumenstep-webcam-stage')
        Layer.set_layer(self.win, Layer.Layer.TOP)
        Layer.set_exclusive_zone(self.win, -1)
        Layer.set_keyboard_mode(self.win, Layer.KeyboardMode.NONE)
        for edge in (Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT):
            Layer.set_anchor(self.win, edge, True)
        self.win.set_app_paintable(True)
        visual = self.win.get_screen().get_rgba_visual()
        if visual:
            self.win.set_visual(visual)
        self.win.add_events(
            Gdk.EventMask.BUTTON_PRESS_MASK
            | Gdk.EventMask.BUTTON_RELEASE_MASK
            | Gdk.EventMask.POINTER_MOTION_MASK
            | Gdk.EventMask.LEAVE_NOTIFY_MASK
        )
        self.win.connect('draw', self._draw)
        self.win.connect('realize', lambda *_: self._update_input_shape(full=False))
        self.win.connect('button-press-event', self._press)
        self.win.connect('motion-notify-event', self._motion)
        self.win.connect('button-release-event', self._release)

    def configure(self, *, device: str | None, target_rect: tuple[int, int, int, int],
                  width: int, pos: tuple[float, float], visible: bool):
        self.card_width = max(WEBCAM_MIN_WIDTH, min(WEBCAM_MAX_WIDTH, int(width)))
        self.norm_pos = (max(0.0, min(1.0, float(pos[0]))), max(0.0, min(1.0, float(pos[1]))))
        self._bind_target(target_rect)
        if device != self.device:
            self._stop_stream()
            self.device = device
            if device:
                self._start_stream(device)
        if visible and device:
            if not self.visible:
                self.visible = True
                self.win.show_all()
            self._update_input_shape(full=self.dragging or bool(self.resizing))
            self.win.queue_draw()
        else:
            if self.visible:
                self.visible = False
                self.dragging = False
                self.resizing = None
                self.win.hide()

    def set_visible_only(self, visible: bool):
        if visible and self.device:
            if not self.visible:
                self.visible = True
                self.win.show_all()
            self._update_input_shape(full=self.dragging or bool(self.resizing))
            self.win.queue_draw()
        elif self.visible:
            self.visible = False
            self.dragging = False
            self.resizing = None
            self.win.hide()

    def stop(self):
        self.visible = False
        self.dragging = False
        self.resizing = None
        self.device = None
        self._stop_stream()
        if self._draw_surface is not None:
            try:
                self._draw_surface.finish()
            except Exception:
                pass
            self._draw_surface = None
        try:
            self.win.hide()
            self.win.destroy()
        except Exception:
            pass

    def card_rect_global(self) -> tuple[int, int, int, int]:
        mx, my, _, _ = self.monitor_rect
        bx, by, bw, bh = self.card_rect
        return (mx + bx, my + by, bw, bh)

    def _bind_target(self, target_rect: tuple[int, int, int, int]):
        display = Gdk.Display.get_default()
        tx, ty, tw, th = (int(v) for v in target_rect)
        cx, cy = tx + tw // 2, ty + th // 2
        chosen = None
        if display is not None:
            for i in range(display.get_n_monitors()):
                mon = display.get_monitor(i)
                geo = mon.get_geometry()
                if geo.x <= cx < geo.x + geo.width and geo.y <= cy < geo.y + geo.height:
                    chosen = mon
                    break
            if chosen is None and display.get_n_monitors() > 0:
                chosen = display.get_primary_monitor() or display.get_monitor(0)
        if chosen is not None:
            geo = chosen.get_geometry()
            self.monitor_rect = (int(geo.x), int(geo.y), int(geo.width), int(geo.height))
            if chosen is not self.monitor:
                self.monitor = chosen
                Layer.set_monitor(self.win, chosen)
        mx, my, mw, mh = self.monitor_rect
        lx1 = max(0, tx - mx)
        ly1 = max(0, ty - my)
        lx2 = min(mw, tx + tw - mx)
        ly2 = min(mh, ty + th - my)
        if lx2 - lx1 >= 120 and ly2 - ly1 >= 90:
            self.local_target = (lx1, ly1, lx2 - lx1, ly2 - ly1)
        else:
            self.local_target = (0, 0, mw, mh)
        self.top_inset = max(12, 48 - self.local_target[1])
        self.card_rect = webcam_card_rect(self.local_target, self.norm_pos, self.card_width, top_inset=self.top_inset)

    def _update_input_shape(self, full: bool = False):
        if cairo is None or not self.win.get_realized():
            return
        if full:
            self.win.input_shape_combine_region(None)
            return
        bx, by, bw, bh = self.card_rect
        pad = 2
        rect = cairo.RectangleInt(max(0, bx - pad), max(0, by - pad), bw + 2 * pad, bh + 2 * pad)
        self.win.input_shape_combine_region(cairo.Region(rect))

    def _corner_at(self, x: float, y: float) -> str | None:
        bx, by, bw, bh = self.card_rect
        hit = WEBCAM_CORNER_HIT
        west = x <= bx + hit
        east = x >= bx + bw - hit
        north = y <= by + hit
        south = y >= by + bh - hit
        if north and west:
            return 'nw'
        if north and east:
            return 'ne'
        if south and west:
            return 'sw'
        if south and east:
            return 'se'
        return None

    def _set_cursor(self, name: str):
        win = self.win.get_window()
        if not win:
            return
        try:
            cursor = Gdk.Cursor.new_from_name(self.win.get_display(), name)
            win.set_cursor(cursor)
        except Exception:
            pass

    def _queue_union(self, old_rect, new_rect):
        pad = 14
        x1 = max(0, min(old_rect[0], new_rect[0]) - pad)
        y1 = max(0, min(old_rect[1], new_rect[1]) - pad)
        x2 = max(old_rect[0] + old_rect[2], new_rect[0] + new_rect[2]) + pad
        y2 = max(old_rect[1] + old_rect[3], new_rect[1] + new_rect[3]) + pad
        self.win.queue_draw_area(x1, y1, max(1, x2 - x1), max(1, y2 - y1))

    def _press(self, _widget, event):
        if event.button != 1:
            return False
        bx, by, bw, bh = self.card_rect
        if not (bx <= event.x <= bx + bw and by <= event.y <= by + bh):
            return False
        if event.type == Gdk.EventType._2BUTTON_PRESS:
            old = self.card_rect
            self.card_width = next_webcam_preset_width(self.card_width)
            self.card_rect = webcam_card_rect(self.local_target, self.norm_pos, self.card_width, top_inset=self.top_inset)
            self.norm_pos = webcam_pos_from_rect(self.local_target, self.card_rect, top_inset=self.top_inset)
            self._update_input_shape(full=False)
            self._queue_union(old, self.card_rect)
            self.on_geometry_changed(self.card_width, self.norm_pos)
            return True
        corner = self._corner_at(event.x, event.y)
        if corner:
            self.resizing = corner
            self.resize_anchor = self.card_rect
        else:
            self.dragging = True
            self.drag_offset = (event.x - bx, event.y - by)
            self._set_cursor('grabbing')
        self._update_input_shape(full=True)
        return True

    def _motion(self, _widget, event):
        if self.resizing:
            old = self.card_rect
            self.card_rect = webcam_resize_corner(
                self.resizing, self.resize_anchor, (event.x, event.y),
                self.local_target, top_inset=self.top_inset,
            )
            self.card_width = self.card_rect[2]
            self.norm_pos = webcam_pos_from_rect(self.local_target, self.card_rect, top_inset=self.top_inset)
            self._queue_union(old, self.card_rect)
            return True
        if self.dragging:
            old = self.card_rect
            _, _, bw, bh = old
            tx, ty, tw, th = self.local_target
            nx = max(tx + 16, min(tx + tw - 16 - bw, int(round(event.x - self.drag_offset[0]))))
            ny = max(ty + self.top_inset, min(ty + th - 16 - bh, int(round(event.y - self.drag_offset[1]))))
            self.card_rect = (nx, ny, bw, bh)
            self.norm_pos = webcam_pos_from_rect(self.local_target, self.card_rect, top_inset=self.top_inset)
            self._queue_union(old, self.card_rect)
            return True
        corner = self._corner_at(event.x, event.y)
        if corner in ('nw', 'se'):
            self._set_cursor('nwse-resize')
        elif corner in ('ne', 'sw'):
            self._set_cursor('nesw-resize')
        else:
            self._set_cursor('grab')
        return True

    def _release(self, _widget, event):
        if event.button != 1 or (not self.dragging and not self.resizing):
            return False
        self.dragging = False
        self.resizing = None
        self._set_cursor('grab')
        self._update_input_shape(full=False)
        self.win.queue_draw()
        self.on_geometry_changed(self.card_width, self.norm_pos)
        return True

    def _start_stream(self, device: str):
        self._stream_gen += 1
        gen = self._stream_gen
        self._stop_event = threading.Event()
        stop_ev = self._stop_event
        with self._lock:
            self._has_frame = False
        t = threading.Thread(target=self._reader_loop, args=(device, gen, stop_ev), daemon=True)
        self._thread = t
        t.start()

    def _stop_stream(self):
        self._stream_gen += 1
        self._stop_event.set()
        proc = self._proc
        self._proc = None
        if proc and proc.poll() is None:
            try:
                proc.terminate()
            except OSError:
                pass
            try:
                proc.wait(timeout=0.5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()

    def _reader_loop(self, device: str, gen: int, stop_ev: threading.Event):
        is_synthetic = device in ('testsrc2', 'testsrc2:alt', 'smptebars')
        attempts = (False,) if is_synthetic else (False, True)
        buf = bytearray(WEBCAM_FRAME_BYTES)
        mv = memoryview(buf)
        while not stop_ev.is_set() and gen == self._stream_gen:
            delivered_any = False
            for retry_no_size in attempts:
                if stop_ev.is_set() or gen != self._stream_gen:
                    return
                cmd = webcam_ffmpeg_command(device, retry_no_size=retry_no_size)
                try:
                    proc = subprocess.Popen(
                        cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
                    )
                except OSError:
                    return
                self._proc = proc
                frames = 0
                try:
                    while not stop_ev.is_set() and gen == self._stream_gen:
                        got = 0
                        while got < WEBCAM_FRAME_BYTES and not stop_ev.is_set():
                            chunk = proc.stdout.readinto(mv[got:])
                            if not chunk:
                                break
                            got += chunk
                        if got < WEBCAM_FRAME_BYTES:
                            break
                        frames += 1
                        with self._lock:
                            if gen != self._stream_gen:
                                break
                            self._front_buf, buf = buf, self._front_buf
                            mv = memoryview(buf)
                            self._has_frame = True
                            need_draw = not self._redraw_pending
                            if need_draw:
                                self._redraw_pending = True
                        if need_draw:
                            GLib.idle_add(self._redraw_card, gen)
                finally:
                    if self._proc is proc:
                        self._proc = None
                    if proc.poll() is None:
                        try:
                            proc.terminate()
                            proc.wait(timeout=0.4)
                        except (OSError, subprocess.TimeoutExpired):
                            proc.kill()
                            proc.wait()
                    try:
                        proc.stdout.close()
                    except OSError:
                        pass
                if frames > 0:
                    delivered_any = True
                    break
                if stop_ev.is_set():
                    return
            # Recover automatically from transient USB UVC resets during multi-hour recordings
            # while avoiding spin loops if the camera was physically unplugged.
            if stop_ev.is_set() or gen != self._stream_gen or is_synthetic:
                return
            if not delivered_any or not os.path.exists(device):
                return
            stop_ev.wait(0.5)

    def _redraw_card(self, gen: int):
        with self._lock:
            self._redraw_pending = False
        if gen != self._stream_gen or not self.visible:
            return False
        bx, by, bw, bh = self.card_rect
        self.win.queue_draw_area(max(0, bx - 12), max(0, by - 12), bw + 24, bh + 24)
        return False

    @staticmethod
    def _rounded_rect(ctx, x: float, y: float, w: float, h: float, r: float):
        r = min(r, w / 2.0, h / 2.0)
        ctx.new_sub_path()
        ctx.arc(x + w - r, y + r, r, -math.pi / 2, 0)
        ctx.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
        ctx.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
        ctx.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
        ctx.close_path()

    def _draw(self, _widget, ctx):
        ctx.set_operator(cairo.OPERATOR_SOURCE)
        ctx.set_source_rgba(0, 0, 0, 0)
        ctx.paint()
        if not self.visible:
            return True
        ctx.set_operator(cairo.OPERATOR_OVER)
        bx, by, bw, bh = self.card_rect
        radius = 16.0

        # Soft ambient shadow matching LumenStep raised overlays
        for spread, dy, alpha in ((6, 5, 0.10), (3, 3, 0.14), (1, 1, 0.18)):
            self._rounded_rect(ctx, bx - spread, by - spread + dy, bw + 2 * spread, bh + 2 * spread, radius + spread)
            ctx.set_source_rgba(0.05, 0.08, 0.15, alpha)
            ctx.fill()

        with self._lock:
            has_frame = self._has_frame and self._draw_surface is not None
            if has_frame:
                self._draw_buf[:] = self._front_buf

        ctx.save()
        self._rounded_rect(ctx, bx, by, bw, bh, radius)
        ctx.clip()
        if has_frame and self._draw_surface is not None:
            self._draw_surface.mark_dirty()
            ctx.translate(bx, by)
            ctx.scale(bw / float(WEBCAM_FRAME_W), bh / float(WEBCAM_FRAME_H))
            ctx.set_source_surface(self._draw_surface, 0, 0)
            ctx.get_source().set_filter(cairo.FILTER_BILINEAR)
            ctx.paint()
        else:
            ctx.set_source_rgba(22 / 255.0, 29 / 255.0, 46 / 255.0, 0.96)
            ctx.rectangle(bx, by, bw, bh)
            ctx.fill()
            ctx.translate(bx, by)
            draw_recording_cam_icon(ctx, bw, bh, hidden=False)
        ctx.restore()

        # Subtle hairline border — zero overlaid buttons or chrome
        self._rounded_rect(ctx, bx + 0.5, by + 0.5, bw - 1, bh - 1, radius - 0.5)
        ctx.set_source_rgba(1.0, 1.0, 1.0, 0.24)
        ctx.set_line_width(1.0)
        ctx.stroke()
        self._rounded_rect(ctx, bx - 0.5, by - 0.5, bw + 1, bh + 1, radius + 0.5)
        ctx.set_source_rgba(15 / 255.0, 23 / 255.0, 42 / 255.0, 0.36)
        ctx.set_line_width(1.0)
        ctx.stroke()
        return True


class Capture:
    """Panel tray indicator, Print Screen listener, overlays, and capture orchestrator."""

    def __init__(self, desktop, root: Path, theme: str):
        self.desktop = desktop
        self.root = Path(root)
        self.theme = theme
        self.personal = 'LUMEN_PERSONAL' in os.environ
        self.installed = 'LUMEN_INSTALLED' in os.environ
        self.runtime = Path(os.environ.get('XDG_RUNTIME_DIR', os.getenv('LUMEN_RUN', '/tmp')))
        self.out = Path(os.getenv('LUMEN_OUT', '/out'))

        config = Path(os.getenv('XDG_CONFIG_HOME', Path.home() / '.config'))
        self.demo = DemoMode(self, config / 'lumenstep-demo.json' if self.personal else None)
        self.prefs = load_preferences(self.personal)
        self.state = 'idle'
        self.error = False
        self.feedback_timer = 0
        self.pending_timer = 0
        self.preparing = None
        self.deadline = 0.0
        self.inputs = {}
        self.stopped = False
        self.reopen = False
        self.countdown_left = 0
        self.countdown_timer = 0
        self.elapsed_timer = 0
        self.record_started_at = 0.0

        self.selected_region: tuple[int, int, int, int] | None = None
        self.selected_window: dict | None = None
        self.selected_window_point: tuple[int, int] | None = None
        self.scroll_window = False
        self.scroll_frames = 0
        self._scroll_stop_event = threading.Event()
        self._scroll_abort_event = threading.Event()
        self._pending_save_detail = ''
        self.selected_output: str | None = None
        self.windows: list[dict] = []
        self.outputs: list[dict] = []
        self.audio = {'device_id': None, 'device_label': '', 'mic_id': None, 'mic_label': '', 'devices': [], 'mics': []}
        self.webcams: list[dict] = []
        self.camera = None
        self.checking_audio = False
        self.status_note = ''
        self.last_saved = ''
        self.last_identity = None
        self.last_inspect: dict | None = None
        self.last_inspect_png: bytes | None = None
        self.inspect_seq = 0
        self._inspect_gen = 0
        self._inspect_running = 0
        self.copy_error = ''

        self._starting_capture = False
        self.recording_mic_muted = False
        self.source_mic_muted = False
        self.recording_webcam_hidden = False
        self.mic_level = 0.0
        self.mic_level_step = 0
        self._mic_agc_gain = 6.0
        self._mic_last_time = 0.0
        self._mic_last_panel_push = 0.0
        self.mic_proc = None
        self.mic_target = None
        self.mic_timer = 0
        self.webcam_stage = None

        self.process = None
        self.channel = None
        self.overlay = None
        self.screencopy_proc = None
        self.ffmpeg_proc = None
        self.audio_follow_proc = None
        self.active_record_path: Path | None = None
        self._record_spec: dict | None = None
        self._record_segments: list[Path] = []
        self._record_elapsed_base = 0.0
        self._record_segment_started_at = 0.0
        self._pause_done: threading.Event | None = None
        self._pause_ok = True
        self._resuming_recording = False
        self._resume_prompt_mode: str | None = None
        self._last_disk_check = 0.0
        self._low_disk_notice = ''
        self._finishing: tuple[list[Path], Path] | None = None
        self._opening = None
        self.pool = ThreadPoolExecutor(max_workers=2)
        self.display_pool = ThreadPoolExecutor(max_workers=1)

        # Panel indicator near the clock alongside Sound/Network/Tray

        # Monitor Print Screen trigger file (works in installed, preview, and nested sessions)
        self.trigger_file = self.out / 'show-capture'
        self.trigger_monitor = None
        try:
            self.trigger_monitor = Gio.File.new_for_path(str(self.trigger_file)).monitor_file(
                Gio.FileMonitorFlags.NONE, None
            )
            self.trigger_monitor.connect('changed', self._check_trigger_file)
        except GLib.Error:
            GLib.timeout_add(300, self._poll_trigger_file)
        else:
            GLib.idle_add(self._check_trigger_file)
        self.lock_monitor = None
        try:
            self.lock_monitor = Gio.File.new_for_path(str(self.lock_path())).monitor_file(0, None)
            self.lock_monitor.connect('changed', self._lock_changed)
        except GLib.Error:
            pass  # The recording watchdog checks the same marker.
        self.cli = None
        try:
            self.cli = CaptureServer(self, GLib)
        except (OSError, ValueError) as exc:
            print(f'Capture command unavailable: {exc}', file=sys.stderr)

    def lock_path(self):
        return Path(os.getenv('LUMEN_RUN') or self.runtime) / 'locked'

    def locked(self):
        return self.lock_path().exists()

    def _clear_inspect_state(self, *, publish: bool = False):
        had = self.last_inspect is not None or self.last_inspect_png is not None
        self.last_inspect = None
        self.last_inspect_png = None
        self._inspect_summarizing = False
        self._inspect_gen += 1
        if had:
            self.inspect_seq += 1
        if publish and self.channel:
            self.publish()

    def _lock_changed(self, monitor, file, other, event):
        if event == Gio.FileMonitorEvent.CREATED or self.locked():
            self.restore_privacy()
            self._starting_capture = False
            self._dismiss_resume_prompt()
            self._scroll_abort_event.set()
            self._scroll_stop_event.set()
            self._clear_inspect_state(publish=True)
            self._sync_live_previews()
            if self.state in ('recording', 'paused'):
                self.stop_recording()
            elif self.state == 'scrolling':
                self.status_note = ''
                self.error = False
            elif self.state == 'inspecting' or (self.state == 'capturing' and self._inspect_running):
                self.status_note = ''
                self.error = False
                self._set_state('idle')
            elif self.preparing or self.pending_timer or self.state == 'countdown' or self.overlay:
                self.on_trigger()

    def _helper_binary(self) -> Path:
        candidates = [
            self.root / 'opt/lumen/lumen-screencopy',
            Path('/opt/lumen/lumen-screencopy'),
        ]
        for path in candidates:
            if path.is_file() and os.access(path, os.X_OK):
                return path
        return candidates[0]

    def _check_trigger_file(self, *_):
        if self.trigger_file.exists():
            self.trigger_file.unlink(missing_ok=True)
            self.on_trigger()

    def _poll_trigger_file(self):
        self._check_trigger_file()
        return True

    def _effective_mic_muted(self) -> bool:
        return bool(self.recording_mic_muted or self.source_mic_muted)

    def mic_indicator(self):
        muted = self._effective_mic_muted()
        caption = 'Muted' if muted else ''
        title = 'Unmute recording microphone' if muted else 'Mute recording microphone'
        return self.mic_level_step, muted, caption, title

    def cam_indicator(self):
        hidden = bool(self.recording_webcam_hidden)
        caption = 'Cam off' if hidden else ''
        title = 'Show webcam in recording' if hidden else 'Hide webcam in recording'
        return hidden, caption, title

    def pause_indicator(self):
        paused = (self.state == 'paused')
        caption = 'Resume' if paused else ''
        title = 'Resume recording' if paused else 'Pause recording'
        return paused, caption, title

    def _recording_elapsed_seconds(self) -> int:
        base = float(getattr(self, '_record_elapsed_base', 0.0))
        if self.state == 'recording':
            started = float(getattr(self, '_record_segment_started_at', 0.0) or self.record_started_at)
            return max(0, int(base + max(0.0, time.monotonic() - started)))
        if self.state == 'paused':
            return max(0, int(base))
        return 0

    def indicator(self):
        """Same stop target and status on every output."""
        if self.state == 'recording':
            elapsed = self._recording_elapsed_seconds()
            clock = format_recording_elapsed(elapsed)
            if 'deviceAudio' in self.inputs:
                return 'recording', f'{clock}  Audio', f'Stop recording · {clock} (Print Screen)'
            return 'recording', clock, f'Stop recording · {clock} (Print Screen)'
        if self.state == 'paused':
            elapsed = self._recording_elapsed_seconds()
            clock = format_recording_elapsed(elapsed)
            return 'recording', f'{clock} · Paused', f'Stop paused recording · {clock} (Print Screen)'
        if self.state == 'scrolling':
            frames = max(1, int(self.scroll_frames))
            noun = 'frame' if frames == 1 else 'frames'
            return 'recording', f'Scroll · {frames}', f'Stop scrolling screenshot · {frames} {noun} (Print Screen)'
        if self.state == 'countdown':
            verb = (
                'Recording' if self.prefs['kind'] == 'recording'
                else 'Scrolling screenshot' if (self.prefs['kind'] == 'screenshot' and self.scroll_window)
                else 'Screenshot'
            )
            return 'countdown', 'Cancel', f'{verb} in {self.countdown_left} s · Cancel (Print Screen)'
        if self.state == 'saving':
            return 'idle', 'Saving…', 'Saving recording'
        if self.state == 'inspecting':
            return 'capturing', 'Inspecting…', 'Inspecting screen offline'
        if self.state == 'capturing':
            return 'capturing', '', 'Taking screenshot'
        if self.preparing:
            return 'idle', 'Cancel', 'Preparing recording · Cancel (Print Screen)'
        if self.state in ('pending', 'picking'):
            return 'idle', '', 'Cancel capture (Print Screen)'
        if self.error:
            return 'error', '', 'Capture needs attention (Print Screen)'
        if self.feedback_timer:
            return 'saved', '', 'Capture saved (Print Screen)'
        return 'idle', '', 'Screenshots & Recording (Print Screen)'

    def _update_indicator_tooltip(self):
        layers = getattr(self.desktop, "layers", None)
        if layers:
            layers.panel.changed()

    def restore_privacy(self):
        self.demo.revoke()
        self.desktop.notifications.poll()

    def show_private(self):
        if self.demo.show():
            self.desktop.notifications.poll()

    def toggle_private(self):
        (self.restore_privacy if self.demo.visible() else self.show_private)()

    def _set_state(self, state: str, countdown: int = 0):
        self.state = state
        if state == 'recording':
            self.demo.started()
        elif state not in ('pending', 'picking', 'countdown'):
            # Pausing ends the exception too. Resume starts a new segment.
            self.demo.end_recording()
        if self.cli:
            self.cli.changed(state)
        if state == "idle" and self.reopen:
            self.reopen = False
            if not self.stopped and not self.locked():
                self.show_dialog()
        if alerts := getattr(self.desktop, 'notifications', None):
            alerts.poll()
        self.countdown_left = countdown
        if 'LUMEN_SESSION_TEST' in os.environ:
            print(f'Capture state -> {state} {countdown}', flush=True)
        if self.elapsed_timer:
            GLib.source_remove(self.elapsed_timer)
            self.elapsed_timer = 0
        if state == 'recording':
            now = time.monotonic()
            self.record_started_at = now
            self._record_segment_started_at = now
            self.elapsed_timer = GLib.timeout_add(1000, self._elapsed_tick)
        self._update_indicator_tooltip()
        # Publish lightweight state file for diagnostics/tests
        try:
            (self.runtime / 'lumen-capture-state').write_text(
                f'{state} {countdown}\n', encoding='utf-8'
            )
        except OSError:
            pass

    def _elapsed_tick(self):
        self._update_indicator_tooltip()
        return True

    def _end_feedback(self):
        self.feedback_timer = 0
        self._update_indicator_tooltip()
        return False

    @staticmethod
    def _identity(path):
        try:
            info = path.stat(follow_symlinks=False)
            if stat.S_ISREG(info.st_mode) and info.st_size:
                return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns
        except OSError:
            pass
        return None

    def _copy_file(self, path, identity):
        if not identity or self._identity(path) != identity or self.stopped or self.locked():
            return False
        helper = self.root / 'copy-capture' if self.installed else Path('/desktop/copy-capture')
        try:
            subprocess.run([helper, path], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=10, check=True)
            return True
        except (OSError, subprocess.SubprocessError):
            return False

    def _saved(self, saved: Path, detail: str = ''):
        self.copy_error = ''
        self._pending_save_detail = detail
        self.last_identity = self._identity(saved)
        if not self.prefs['clipboard']:
            self._finish_saved(saved)
            return
        # The CLI waits for ownership before returning a path. Keep a second
        # capture out of this interval, without blocking the panel's run loop.
        self._set_state('saving')
        def done(future):
            if future.exception() or not future.result():
                self.copy_error = 'Saved, but could not copy. Use Copy to try again.'
            self._finish_saved(saved)
        self.pool.submit(self._copy_file, saved, self.last_identity).add_done_callback(
            lambda f: GLib.idle_add(done, f))

    def _finish_saved(self, saved: Path):
        self.last_saved = str(saved)
        detail = getattr(self, '_pending_save_detail', '')
        low_disk = getattr(self, '_low_disk_notice', '')
        self._pending_save_detail = ''
        self._low_disk_notice = ''
        saved_msg = f'Saved {saved.name}' + (f' · {detail}' if detail else '')
        self.status_note = low_disk or self.copy_error or saved_msg
        self.error = bool(low_disk)
        self.selected_region = None
        self.selected_window = None
        self.selected_window_point = None
        self.scroll_window = False
        self.scroll_frames = 0
        self._starting_capture = False
        self.recording_mic_muted = False
        self.recording_webcam_hidden = False
        self.inputs = {}
        if self.feedback_timer:
            GLib.source_remove(self.feedback_timer)
        self.feedback_timer = GLib.timeout_add(1500, self._end_feedback)
        self._set_state('idle')
        self._sync_live_previews()
        self.publish()
        self._tell_saved(saved)

    def _tell_saved(self, saved: Path):
        """The panel has closed and the picture is nowhere on the screen: say where it went."""
        store = getattr(self.desktop, 'notifications', None)
        if store is None:
            return
        store.clear_notice('capture:saved')  # One entry, for the latest.
        folder = saved.parent.name or str(saved.parent)
        kind = 'Recording' if saved.suffix.lower() == '.mp4' else 'Screenshot'
        store.shell_notice('capture:saved', source=CAPTURE, summary=f'{kind} saved in {folder}', body=saved.name,
                           action='Show in Files', opens=lambda: self._show_saved(saved))

    def _show_saved(self, saved: Path):
        if saved.is_file():
            self._reveal(saved)
        else:
            self.desktop.settings.error(f'“{saved.name}” is no longer in {saved.parent.name or saved.parent}.')

    def _failed(self, reason):
        self._pending_save_detail = ''
        self.status_note = reason
        self.error = True
        self.selected_window_point = None
        self.scroll_frames = 0
        self._starting_capture = False
        self.recording_mic_muted = False
        self.recording_webcam_hidden = False
        self.inputs = {}
        self._set_state('idle')
        self._sync_live_previews()
        self.publish()

    def _last_action(self, key: str, path: Path):
        if self.locked() or not self.last_identity or self._identity(path) != self.last_identity:
            self._failed('Capture changed or unavailable. Check the save folder.')
            return
        if key == 'copyLast':
            identity = self.last_identity
            def done(future):
                if self.last_identity != identity or self.state != 'idle':
                    return
                self.error = bool(future.exception() or not future.result())
                self.status_note = ('Could not copy. Check the file and try again.' if self.error
                                    else 'Recording file copied.' if path.suffix == '.mp4' else 'Image copied.')
                self.publish()
            self.pool.submit(self._copy_file, path, identity).add_done_callback(
                lambda f: GLib.idle_add(done, f))
            return
        try:
            if key == 'editLast':
                video = path.suffix == '.mp4'
                app = 'LumenClip' if video else 'LumenPreview'
                binary = self.root / 'opt' / (app + '.app') / app
                args = [path] if video else ['-Document', path, '-Markup', 'YES']
                env = dict(os.environ)
                if self.installed:
                    env['GNUSTEP_CONFIG_FILE'] = str(self.root / 'runtime.conf')
                subprocess.Popen([binary, *args, '-GSBackend', 'libgnustep-wayland', '-GSTheme', self.theme,
                                  '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
                                  '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle'], env=env,
                                 stdin=subprocess.DEVNULL)
            elif key == 'revealLast':
                self._reveal(path)
            else:
                return
        except OSError:
            self._failed('Cannot open the capture. Check that the app is installed.')
            return
        self.close_dialog()

    def _reveal(self, path):
        fm = getattr(self.desktop, 'file_manager', None)
        if fm is not None and fm.reveal_path(path):
            return
        # Fallback when the D-Bus file manager bridge is unavailable.
        request = self.lock_path().parent / 'lumen-reveal.json'
        tmp = request.with_suffix('.' + os.urandom(8).hex())
        stamp = time.time()
        data = json.dumps({'path': str(path), 'time': stamp})
        try:
            with tmp.open('x') as stream:
                stream.write(data)
            tmp.replace(request)
        finally:
            tmp.unlink(missing_ok=True)
        def expire():
            try:
                if request.read_text() == data:
                    request.unlink()
            except OSError:
                pass
            return False
        GLib.timeout_add_seconds(10, expire)
        self.desktop.open('Files')

    def _after_unmap(self, milliseconds, callback):
        def ready():
            self.pending_timer = 0
            callback()
            return False

        self._set_state('pending')
        self.pending_timer = GLib.timeout_add(milliseconds, ready)

    def on_trigger(self):
        """Handle app tray icon press or Print Screen key press."""
        if self.state in ('capturing', 'inspecting', 'saving'):
            # The file may be visible while its clipboard owner is starting.
            # Remember a request to review it, never launch a second capture.
            self.reopen = True
            return
        if self.state in ('recording', 'paused'):
            self.stop_recording()
            return
        if self.state == 'scrolling':
            self.stop_scrolling()
            return
        if self.state == 'countdown':
            self.cancel_countdown()
            return
        if self.overlay is not None:
            self.overlay._finish(None)
            return
        if self.preparing:
            self.preparing.cancel()
            self.preparing = None
            self._starting_capture = False
            self.inputs = {}
            self._set_state('idle')
            self._sync_live_previews()
            return
        if self.pending_timer:
            GLib.source_remove(self.pending_timer)
            self.pending_timer = 0
            self._starting_capture = False
            self.inputs = {}
            self._set_state('idle')
            self._sync_live_previews()
            return
        if self.state == 'idle' and not self.locked():
            if self.feedback_timer:
                GLib.source_remove(self.feedback_timer)
                self._end_feedback()
            self.show_dialog()

    def cancel_countdown(self):
        if self.countdown_timer:
            GLib.source_remove(self.countdown_timer)
            self.countdown_timer = 0
        self._starting_capture = False
        self.inputs = {}
        self._set_state('idle', 0)
        self._sync_live_previews()
        self.status_note = 'Capture cancelled.'
        self.publish()

    def with_outputs(self, then):
        """Ask for the displays away from the panel's loop, then go on with what they are."""
        future = self.display_pool.submit(discover_outputs)
        future.add_done_callback(lambda f: f.cancelled() or GLib.idle_add(then, f))
        return future

    def _refresh_environment(self, outputs=None):
        self.windows = parse_windows_snapshot(self.runtime / 'lumen-windows')
        if outputs is not None:
            self.outputs = outputs
        self.webcams = discover_webcams()
        self.camera = self._active_webcam()
        if self.selected_window:
            fresh = match_window(self.windows, self.selected_window)
            self.selected_window = fresh if fresh and fresh['title'] == self.selected_window['title'] else None
        if self.selected_output and not any(o['name'] == self.selected_output for o in self.outputs):
            self.selected_output = None

    def show_dialog(self):
        if self.stopped or self.locked() or self._opening:
            return
        if self.channel and self.process and self.process.poll() is None:
            self.publish()
            subprocess.Popen(['wlrctl', 'toplevel', 'focus', 'app_id:LumenCapture'])
            return
        if self.channel:
            self._closed(self.channel)
        self._opening = self.with_outputs(self._open_dialog)

    def _open_dialog(self, future):
        if self._opening is not future:
            return
        self._opening = None
        if self.stopped or self.locked():
            return
        self._refresh_environment(future.result())
        self.audio = dict(device_id=None, mic_id=None, device_label='Checking…', mic_label='Checking…',
                          devices=[], mics=[])
        self.checking_audio = True
        env = dict(os.environ)
        if self.installed:
            env['GNUSTEP_CONFIG_FILE'] = str(self.root / 'runtime.conf')
        binary = self.root / 'opt/LumenCapture.app/LumenCapture'
        if not binary.is_file():
            binary = Path('/opt/LumenCapture.app/LumenCapture')
        with_child, child = socket.socketpair()
        with child:
            self.process = subprocess.Popen(
                [str(binary), '-GSBackend', 'libgnustep-wayland',
                 '-GSTheme', self.theme, '-GSSuppressAppIcon', 'YES'],
                env=env, stdin=child
            )
        self.channel = with_child
        threading.Thread(target=self._listen, args=(with_child,), daemon=True).start()
        self.publish()
        self._sync_live_previews()

        def audio_ready(future):
            if with_child is self.channel:
                self.checking_audio = False
                self.audio = future.result()
                self._sync_live_previews()
                self.publish()

        self.pool.submit(discover_audio_sources).add_done_callback(lambda f: GLib.idle_add(audio_ready, f))

    def close_dialog(self):
        self._opening = None
        if self.channel:
            try:
                self.channel.sendall(b'{"quit":true}\n')
            except OSError:
                pass
            self._closed(self.channel)
        if self.process and self.process.poll() is None:
            try:
                self.process.terminate()
            except OSError:
                pass

    def _listen(self, channel):
        try:
            with channel.makefile('rb') as inp:
                while line := inp.readline(65537):
                    if len(line) > 65536:
                        break
                    GLib.idle_add(self._dispatch, channel, json.loads(line))
        except (OSError, ValueError):
            pass
        finally:
            GLib.idle_add(self._closed, channel)

    def _closed(self, channel):
        try:
            channel.close()
        except OSError:
            pass
        if self.channel is channel:
            self.demo.review = None
            self.channel = None
            if self.process:
                self.process.poll()
            if not self._starting_capture:
                self._sync_live_previews()

    def _active_webcam(self) -> dict | None:
        preferred = None
        settings_obj = getattr(self.desktop, 'settings', None)
        if settings_obj is not None:
            preferred = getattr(settings_obj, 'selected_webcam', None)
        if preferred is None:
            preferred = media.load_selected_webcam(self.personal)
        return media.select_preferred_webcam(self.webcams, preferred)

    def _mic_peak_binary(self) -> Path | None:
        for candidate in (self.root / 'mic-peak', Path('/usr/lib/lumenstep/mic-peak')):
            if candidate.is_file() and os.access(candidate, os.X_OK):
                return candidate
        return None

    def _recording_target_rect(self) -> tuple[int, int, int, int]:
        mode = self.prefs.get('mode', 'screen')
        if mode == 'selection' and self.selected_region:
            return clamp_region_to_outputs(self.selected_region, self.outputs)
        if mode == 'window' and self.selected_window:
            w = self.selected_window
            return clamp_region_to_outputs((w['x'], w['y'], w['width'], w['height']), self.outputs)
        if self.selected_output:
            match = next((o for o in self.outputs if o['name'] == self.selected_output), None)
            if match:
                return (match['x'], match['y'], match['width'], match['height'])
        if self.outputs:
            first = self.outputs[0]
            return (first['x'], first['y'], first['width'], first['height'])
        return (0, 0, 1600, 1000)

    def _on_webcam_geometry_changed(self, width: int, pos: tuple[float, float]):
        self.prefs['webcamWidth'] = max(WEBCAM_MIN_WIDTH, min(WEBCAM_MAX_WIDTH, int(width)))
        self.prefs['webcamPos'] = [max(0.0, min(1.0, float(pos[0]))), max(0.0, min(1.0, float(pos[1])))]
        save_preferences(self.personal, self.prefs)

    def _system_audio_status(self, audio=None) -> tuple[bool, str]:
        audio = self.audio if audio is None else audio
        if audio.get('device_id'):
            label = audio.get('device_label') or ''
            tip = f'Captures active output ({label})' if label else 'Captures active audio output'
            return True, tip
        if self.checking_audio:
            return False, 'Checking…'
        return False, 'No audio output detected'

    def _resolve_device_group(self, kind: str, audio=None, webcams=None) -> dict:
        audio = self.audio if audio is None else audio
        webcams = self.webcams if webcams is None else webcams
        if kind == 'micAudio':
            entries = [d for d in (audio.get('mics') or []) if d.get('available', True)]
            override = self.prefs.get('micAudioSource') or ''
            default_id = audio.get('mic_id')
            default_label = audio.get('mic_label') or ''
            empty_label = 'No microphone'
            id_key = 'id'
        elif kind == 'webcam':
            entries = list(webcams or [])
            override = self.prefs.get('webcamDevice') or ''
            if override and not any(d.get('device') == override for d in entries) and media.is_ir_webcam_device(override):
                override = ''
            default_cam = self._active_webcam() if webcams is None else media.select_preferred_webcam(webcams, None)
            default_id = default_cam['device'] if default_cam else None
            default_label = default_cam['name'] if default_cam else ''
            empty_label = 'No webcam detected'
            id_key = 'device'

        else:
            raise ValueError(f'Unsupported device selector group: {kind}')

        if kind != 'webcam' and self.checking_audio and not entries and not override:
            return dict(
                choices=['Checking…'], index=0, choices_available=False,
                resolved=None, entry=None, label='Checking…', missing_override=False, entries=[],
            )

        if not entries and not override:
            if default_id:
                label = f'Default ({default_label})' if default_label else f'Default ({default_id})'
                return dict(
                    choices=[label], index=0, choices_available=True,
                    resolved=default_id, entry=None, label=default_label or default_id,
                    missing_override=False, entries=[],
                )
            return dict(
                choices=[empty_label], index=0, choices_available=False,
                resolved=None, entry=None, label=empty_label, missing_override=False, entries=[],
            )

        first = (
            f'Default ({default_label})' if default_id and default_label
            else f'Default ({default_id})' if default_id
            else 'Default (None selected)'
        )
        choices = [first] + [d.get('label') or d.get('name') or d[id_key] for d in entries]
        missing_override = False
        if not override:
            index = 0
            if kind == 'webcam':
                entry = next((d for d in entries if d[id_key] == default_id), default_cam if default_id else None)
                resolved = entry
                label = entry['name'] if entry else empty_label
            else:
                entry = next((d for d in entries if d[id_key] == default_id), None)
                resolved = default_id
                label = default_label or empty_label
        else:
            pos = next((i for i, d in enumerate(entries) if d[id_key] == override), None)
            if pos is not None:
                index = pos + 1
                entry = entries[pos]
                resolved = entry if kind == 'webcam' else entry[id_key]
                label = entry.get('label') or entry.get('name') or entry[id_key]
            else:
                short = Path(override).name if override.startswith('/dev/') else override.rsplit('.', 1)[-1]
                choices.append(f'Unavailable ({short})')
                index = len(choices) - 1
                entry = None
                resolved = None
                label = f'Unavailable ({short})'
                missing_override = True

        return dict(
            choices=choices, index=index, choices_available=True,
            resolved=resolved, entry=entry, label=label,
            missing_override=missing_override, entries=entries,
        )

    def _stop_mic_monitor(self):
        if self.mic_timer:
            GLib.source_remove(self.mic_timer)
            self.mic_timer = 0
        proc = self.mic_proc
        self.mic_proc = None
        self.mic_target = None
        if proc:
            try:
                if proc.poll() is None:
                    proc.kill()
                if proc.stdout:
                    proc.stdout.close()
            except OSError:
                pass
            self.pool.submit(proc.wait)
        self.mic_level = 0.0
        self.mic_level_step = 0
        self.source_mic_muted = False

    def _send_mic_peak(self, sample: float):
        if not self.channel:
            return
        payload = json.dumps({
            'micPeak': round(max(0.0, min(1.0, float(sample))), 3),
            'micMuted': self._effective_mic_muted(),
        }).encode('utf-8') + b'\n'
        try:
            self.channel.sendall(payload)
        except OSError:
            self._closed(self.channel)

    def _start_mic_monitor(self, mic_id: str, mic_index: int):
        target = (mic_id, mic_index)
        if self.mic_proc and self.mic_target == target and self.mic_proc.poll() is None:
            return
        self._stop_mic_monitor()
        helper = self._mic_peak_binary()
        if not helper or self.locked() or self.stopped:
            return
        try:
            proc = subprocess.Popen(
                [str(helper), mic_id, str(mic_index), str(self.runtime), '--monitor'],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, bufsize=0,
            )
        except OSError:
            return
        os.set_blocking(proc.stdout.fileno(), False)
        self.mic_proc = proc
        self.mic_target = target
        self._mic_last_time = time.monotonic()

        def poll_peak():
            if self.mic_proc is not proc:
                self.mic_timer = 0
                return False
            try:
                chunk = proc.stdout.read(256)
            except (BlockingIOError, InterruptedError):
                chunk = None
            except OSError:
                chunk = b''
            if chunk == b'':
                self.mic_timer = 0
                self._stop_mic_monitor()
                return False
            now = time.monotonic()
            sample = None
            if chunk:
                prev_muted = self.source_mic_muted
                for byte in chunk:
                    if byte == 0xFF:
                        self.source_mic_muted = True
                        sample = 0.0
                    else:
                        self.source_mic_muted = False
                        val = byte / 254.0
                        sample = val if sample is None else max(sample, val)
                if prev_muted != self.source_mic_muted and self.state == 'recording':
                    self._update_indicator_tooltip()
            if sample is not None and not self._effective_mic_muted():
                agc_on = (
                    bool(self.inputs.get('micAgc', True))
                    if self.state == 'recording'
                    else bool(self.prefs.get('micAgc', True))
                )
                sample, self._mic_agc_gain = estimate_mic_meter_peak(
                    sample, agc_enabled=agc_on, gain_state=self._mic_agc_gain,
                )
            decay = (now - self._mic_last_time) * (1000.0 / 650.0)
            self._mic_last_time = now
            if self._effective_mic_muted():
                self.mic_level = 0.0
            elif sample is not None:
                self.mic_level = max(sample, self.mic_level - decay)
            else:
                self.mic_level = max(0.0, self.mic_level - decay)
            if self.channel and (sample is not None):
                self._send_mic_peak(0.0 if self._effective_mic_muted() else sample)
            if self.state == 'recording':
                step = 0 if self._effective_mic_muted() else min(4, int(self.mic_level * 4.99))
                if step != self.mic_level_step and (now - self._mic_last_panel_push >= 0.1 or step == 0):
                    self.mic_level_step = step
                    self._mic_last_panel_push = now
                    self._update_indicator_tooltip()
            return True

        self.mic_timer = GLib.timeout_add(40, poll_peak)

    def _sync_live_previews(self):
        if self.stopped or self.locked():
            self._stop_mic_monitor()
            if self.webcam_stage:
                self.webcam_stage.stop()
                self.webcam_stage = None
            return
        in_capture = self.state in ('pending', 'countdown', 'recording') or self._starting_capture
        dialog_rec = self.channel is not None and self.prefs.get('kind') == 'recording'

        # Microphone monitor
        want_mic = False
        mic_entry = None
        if in_capture and 'micAudio' in self.inputs:
            mic_id = self.inputs['micAudio']
            mic_entry = next((d for d in (self.audio.get('mics') or []) if d['id'] == mic_id), None)
            want_mic = mic_entry is not None
        elif dialog_rec and self.prefs.get('micAudio') and not self.checking_audio:
            mic_group = self._resolve_device_group('micAudio')
            mic_entry = mic_group['entry']
            want_mic = mic_entry is not None

        if want_mic and mic_entry is not None and type(mic_entry.get('index')) is int:
            self._start_mic_monitor(mic_entry['id'], mic_entry['index'])
            if mic_entry.get('mute') and self.mic_target == (mic_entry['id'], mic_entry['index']):
                self.source_mic_muted = True
        else:
            self._stop_mic_monitor()

        # Live webcam rounded card
        want_cam = False
        cam_device = None
        if in_capture and 'webcam' in self.inputs:
            cam_info = self.inputs['webcam']
            cam_device = cam_info.get('device') if isinstance(cam_info, dict) else None
            want_cam = bool(cam_device)
        elif dialog_rec and self.prefs.get('webcam'):
            cam_group = self._resolve_device_group('webcam')
            cam_info = cam_group['resolved']
            cam_device = cam_info.get('device') if isinstance(cam_info, dict) else None
            want_cam = bool(cam_device)

        can_stage = (Layer is not None and Gdk is not None and Gdk.Display.get_default() is not None)
        if want_cam and can_stage:
            if self.webcam_stage is None:
                self.webcam_stage = WebcamStage(self._on_webcam_geometry_changed)
            show_now = (self.state != 'picking') and not (self.state == 'recording' and self.recording_webcam_hidden)
            self.webcam_stage.configure(
                device=cam_device,
                target_rect=self._recording_target_rect(),
                width=self.prefs.get('webcamWidth', 240),
                pos=tuple(self.prefs.get('webcamPos') or (1.0, 1.0)),
                visible=show_now,
            )
        elif self.webcam_stage is not None:
            self.webcam_stage.stop()
            self.webcam_stage = None

    def _unmute_selected_mic(self):
        mic_group = self._resolve_device_group('micAudio')
        mic_id = mic_group['resolved']
        if not mic_id or not shutil.which('pactl'):
            return
        env = dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1')

        def work():
            subprocess.run(
                ['pactl', 'set-source-mute', mic_id, '0'],
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL, timeout=3, env=env, check=False,
            )
            return discover_audio_sources()

        def done(future):
            if not future.exception():
                self.audio = future.result()
                self.source_mic_muted = False
                self._sync_live_previews()
                self.publish()

        self.pool.submit(work).add_done_callback(lambda f: GLib.idle_add(done, f))

    def _apply_recording_mic_mute(self, ff_pid: int, mic_id: str, target_mute: bool, *, retries: int = 1):
        if not shutil.which('pactl') or ff_pid is None:
            return
        env = dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1')
        mic_entry = next((d for d in (self.audio.get('mics') or []) if d['id'] == mic_id), None)
        mic_idx = mic_entry.get('index') if mic_entry else None
        unmute_source = (not target_mute)

        def work():
            if unmute_source:
                subprocess.run(
                    ['pactl', 'set-source-mute', mic_id, '0'],
                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL, timeout=3, env=env, check=False,
                )
            resolved_mic_idx = mic_idx
            monitor_indices: set[int] = set()
            if resolved_mic_idx is None:
                try:
                    raw_src = subprocess.check_output(
                        ['pactl', '--format=json', 'list', 'sources'],
                        text=True, timeout=3, stderr=subprocess.DEVNULL, env=env,
                    )
                    for src in json.loads(raw_src):
                        if not isinstance(src, dict):
                            continue
                        idx = src.get('index')
                        if type(idx) is int:
                            if media.is_monitor(src):
                                monitor_indices.add(idx)
                            elif src.get('name') == mic_id:
                                resolved_mic_idx = idx
                except (OSError, subprocess.SubprocessError, ValueError):
                    pass
            for attempt in range(max(1, int(retries))):
                try:
                    raw = subprocess.check_output(
                        ['pactl', '--format=json', 'list', 'source-outputs'],
                        text=True, timeout=3, stderr=subprocess.DEVNULL, env=env,
                    )
                    outputs = json.loads(raw)
                except (OSError, subprocess.SubprocessError, ValueError):
                    return
                applied = False
                for item in outputs:
                    if not isinstance(item, dict):
                        continue
                    props = item.get('properties') or {}
                    pid = str(props.get('application.process.id') or '')
                    if pid != str(ff_pid):
                        continue
                    src_idx = item.get('source')
                    if src_idx in monitor_indices:
                        continue
                    if resolved_mic_idx is not None and src_idx != resolved_mic_idx:
                        continue
                    so_idx = item.get('index')
                    if type(so_idx) is int:
                        subprocess.run(
                            ['pactl', 'set-source-output-mute', str(so_idx), '1' if target_mute else '0'],
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, timeout=3, env=env, check=False,
                        )
                        applied = True
                if applied or attempt + 1 >= retries:
                    return
                time.sleep(0.15)

        self.pool.submit(work)

    def toggle_recording_mic_mute(self):
        if self.state != 'recording' or 'micAudio' not in self.inputs:
            return
        mic_id = self.inputs['micAudio']
        target_mute = not self._effective_mic_muted()
        self.recording_mic_muted = target_mute
        if not target_mute:
            self.source_mic_muted = False
        else:
            self.mic_level = 0.0
            self.mic_level_step = 0
        self._update_indicator_tooltip()
        ff_pid = self.ffmpeg_proc.pid if self.ffmpeg_proc else None
        if ff_pid is not None:
            self._apply_recording_mic_mute(ff_pid, mic_id, target_mute)

    def toggle_recording_webcam(self):
        if self.state != 'recording' or 'webcam' not in self.inputs:
            return
        self.recording_webcam_hidden = not self.recording_webcam_hidden
        if self.webcam_stage is not None:
            self.webcam_stage.set_visible_only(not self.recording_webcam_hidden)
        self._update_indicator_tooltip()

    def _snapshot(self) -> dict:
        win_index = -1
        if self.selected_window:
            for i, w in enumerate(self.windows):
                if w == self.selected_window:
                    win_index = i
                    break
        out_names = [o['label'] for o in self.outputs]
        if self.prefs['kind'] in ('screenshot', 'inspect') and len(out_names) > 1:
            out_names.insert(0, 'All displays')
        out_index = 0
        if self.selected_output:
            for i, o in enumerate(self.outputs, len(out_names)-len(self.outputs)):
                if o['name'] == self.selected_output:
                    out_index = i
                    break
        region_text = ''
        if self.selected_region:
            rx, ry, rw, rh = self.selected_region
            region_text = f'{rw} × {rh} at ({rx}, {ry})'
        dev_available, dev_label = self._system_audio_status()
        mic_group = self._resolve_device_group('micAudio')
        cam_group = self._resolve_device_group('webcam')
        mic_muted = self._effective_mic_muted()
        if not mic_muted and mic_group.get('entry') and self.mic_target != (mic_group['entry']['id'], mic_group['entry'].get('index')):
            mic_muted = bool(mic_group['entry'].get('mute'))
        return {
            'error': self.error,
            'checkingAudio': self.checking_audio,
            'mode': self.prefs['mode'],
            'kind': self.prefs['kind'],
            'scroll': bool(self.scroll_window and self.prefs['kind'] == 'screenshot' and self.prefs['mode'] == 'window'),
            'pointer': bool(self.prefs['pointer']),
            'sound': bool(self.prefs['sound']),
            'clipboard': bool(self.prefs['clipboard']),
            'inspectAutoCopy': bool(self.prefs.get('inspectAutoCopy', False)),
            'clipboardAvailable': bool(shutil.which('wl-copy')),
            'tesseractAvailable': bool(shutil.which('tesseract')),
            'zbarAvailable': bool(shutil.which('zbarimg')),
            'inspecting': self.state == 'inspecting',
            'inspectSeq': self.inspect_seq,
            'inspectHasImage': bool(self.last_inspect_png),
            'inspect': self.last_inspect,
            'inspectAssistantReady': bool(getattr(self.desktop, 'assistant', None) is not None),
            'deviceAudio': bool(self.prefs['deviceAudio']),
            'micAudio': bool(self.prefs['micAudio']),
            'micAgc': bool(self.prefs.get('micAgc', True)),
            'webcam': bool(self.prefs['webcam']),
            'delay': int(self.prefs['delay']),
            'picturesDir': self.prefs['picturesDir'],
            'videosDir': self.prefs['videosDir'],
            'regionText': region_text,
            'hasRegion': self.selected_region is not None,
            'windows': [w['label'] for w in self.windows],
            'windowIndex': win_index,
            'outputs': out_names or ['No display available'],
            'outputIndex': out_index,
            'deviceAudioAvailable': dev_available,
            'deviceAudioLabel': dev_label,
            'micAudioAvailable': bool(mic_group['resolved']),
            'micAudioLabel': mic_group['label'],
            'micAudioChoices': mic_group['choices'],
            'micAudioIndex': mic_group['index'],
            'micAudioChoicesAvailable': mic_group['choices_available'],
            'micMuted': mic_muted,
            'webcamAvailable': bool(cam_group['resolved']),
            'webcamLabel': cam_group['label'],
            'webcamChoices': cam_group['choices'],
            'webcamIndex': cam_group['index'],
            'webcamChoicesAvailable': cam_group['choices_available'],
            'state': self.state,
            'note': self.status_note,
            'lastSaved': self.last_saved,
        }

    def publish(self):
        if not self.channel:
            return
        payload = json.dumps(self._snapshot()).encode('utf-8') + b'\n'
        try:
            self.channel.sendall(payload)
        except OSError:
            self._closed(self.channel)

    def _dispatch(self, channel, message):
        if channel is not self.channel or not isinstance(message, list) or len(message) != 2:
            return
        key, value = message
        if key == 'cancel' and self.state == 'inspecting':
            self._inspect_gen += 1
            self.status_note = 'Inspection cancelled.'
            self.error = False
            self._set_state('idle')
            self.close_dialog()
            return
        if self.state != 'idle':
            return
        if self.error:
            self.error = False
            self._update_indicator_tooltip()
        self.status_note = ''
        if key in ('editLast', 'copyLast', 'revealLast'):
            if self.last_saved and value == self.last_saved and Path(value).is_file():
                self._last_action(key, Path(value))
            else:
                self._failed('Capture unavailable. Check the save folder.')
            return
        if key == 'configureDemo':
            self.desktop.settings.show('privacy')
            return
        if key == 'reviewDemo' and self.prefs['kind'] == 'recording':
            try:
                review = self.demo.request()
                channel.sendall(json.dumps(dict(demoReview=review)).encode() + b'\n')
            except ValueError as exc:
                self.status_note = str(exc)
                self.publish()
            except OSError:
                self._closed(channel)
            return
        if key == 'confirmDemo':
            if self.prefs['kind'] == 'recording' and self.demo.confirm(value):
                self._begin_requested_capture()
                if self.state == 'idle':
                    self.demo.revoke()
            else:
                self.status_note = 'Privacy changed. Review Demo Mode again.'
                self.publish()
            return
        self.demo.review = None
        if key == 'cancelDemo':
            return
        if key == 'mode' and value in VALID_MODES:
            self.prefs['mode'] = value
            if value != 'window':
                self.scroll_window = False
                self.selected_window_point = None
            save_preferences(self.personal, self.prefs)
        elif key == 'kind' and value in VALID_KINDS:
            self.prefs['kind'] = value
            if value != 'screenshot':
                self.scroll_window = False
            save_preferences(self.personal, self.prefs)
        elif key == 'scroll':
            want_scroll = bool(value)
            self.scroll_window = want_scroll
            if want_scroll:
                if self.prefs['kind'] != 'screenshot':
                    self.prefs['kind'] = 'screenshot'
                if self.prefs['mode'] != 'window':
                    self.prefs['mode'] = 'window'
                    save_preferences(self.personal, self.prefs)
        elif key in ('pointer', 'sound', 'clipboard', 'inspectAutoCopy', 'deviceAudio', 'micAudio', 'micAgc', 'webcam'):
            self.prefs[key] = bool(value)
            save_preferences(self.personal, self.prefs)
        elif key == 'inspectCopyText':
            payload = value if isinstance(value, str) and value else (self.last_inspect or {}).get('text', '')
            self._copy_inspect_text(payload, 'Recognized text copied.', 'Nothing to copy.')
            return
        elif key == 'inspectCopyHex':
            hex_val = value if isinstance(value, str) and INSPECT_HEX_RE.match(value) else (self.last_inspect or {}).get('dominant_hex', '')
            self._copy_inspect_text(hex_val.upper() if hex_val else '', f'Copied {hex_val.upper()}.', 'No color swatch to copy.')
            return
        elif key == 'inspectCopyCode':
            codes = (self.last_inspect or {}).get('codes') or []
            if type(value) is int and 0 <= value < len(codes):
                entry = codes[value]
                label = 'Link copied.' if entry.get('is_url') else 'Code copied.'
                self._copy_inspect_text(entry.get('data', ''), label, 'No code to copy.')
            return
        elif key == 'inspectOpenLink':
            codes = (self.last_inspect or {}).get('codes') or []
            if type(value) is int and 0 <= value < len(codes):
                self._open_inspect_link(str(codes[value].get('data') or ''))
            return
        elif key == 'inspectLookup':
            raw = value if isinstance(value, str) and value.strip() else (self.last_inspect or {}).get('text', '')
            self._lookup_inspect_term(raw)
            return
        elif key == 'inspectOpenEditor':
            raw = value if isinstance(value, str) and value else (self.last_inspect or {}).get('text', '')
            self._open_inspect_in_editor(raw)
            return
        elif key == 'inspectAssistant':
            raw = value if isinstance(value, str) and value else (self.last_inspect or {}).get('text', '')
            self._open_inspect_in_assistant(raw)
            return
        elif key == 'inspectSmartAction':
            if type(value) is int:
                self._execute_inspect_smart_action(value)
            return
        elif key in ('inspectSmart0', 'inspectSmart1', 'inspectSmart2'):
            self._execute_inspect_smart_action(int(key[-1]))
            return
        elif key == 'inspectSamplePixel':
            self._sample_inspect_pixel()
            return
        elif key == 'inspectCopyImage':
            self._copy_inspect_image()
            return
        elif key == 'inspectSaveImage':
            self._save_inspect_image()
            return
        elif key == 'inspectClear':
            self._clear_inspect_state(publish=False)
            self.status_note = 'Cleared inspection result.'
            self.publish()
            return
        elif key in ('micAudioIndex', 'webcamIndex') and type(value) is int:
            kind_key = key[:-5]
            pref_key = {'micAudio': 'micAudioSource', 'webcam': 'webcamDevice'}[kind_key]
            id_key = 'device' if kind_key == 'webcam' else 'id'
            group = self._resolve_device_group(kind_key)
            if value == 0:
                self.prefs[pref_key] = ''
                save_preferences(self.personal, self.prefs)
            elif 1 <= value <= len(group['entries']):
                self.prefs[pref_key] = group['entries'][value - 1][id_key]
                save_preferences(self.personal, self.prefs)
        elif key == 'unmuteMic':
            self._unmute_selected_mic()
            return
        elif key == 'delay' and value in VALID_DELAYS:
            self.prefs['delay'] = int(value)
            save_preferences(self.personal, self.prefs)
        elif key == 'windowIndex' and isinstance(value, int):
            self.selected_window_point = None
            if value == -1:
                self.selected_window = None
            elif 0 <= value < len(self.windows):
                self.selected_window = self.windows[value]
        elif key == 'outputIndex' and isinstance(value, int):
            if self.prefs['kind'] == 'recording' or len(self.outputs) <= 1:
                value += 1
            if value == 0:
                self.selected_output = None
            elif 1 <= value <= len(self.outputs):
                self.selected_output = self.outputs[value - 1]['name']
        elif key == 'clearRegion':
            self.selected_region = None
        elif key == 'picturesDir' and isinstance(value, str) and value.startswith('/'):
            self.prefs['picturesDir'] = value
            save_preferences(self.personal, self.prefs)
        elif key == 'videosDir' and isinstance(value, str) and value.startswith('/'):
            self.prefs['videosDir'] = value
            save_preferences(self.personal, self.prefs)
        elif key == 'pickRegion':
            self._start_interactive_pick('selection', auto_capture=False)
            return
        elif key == 'pickWindow':
            self._start_interactive_pick('window', auto_capture=False)
            return
        elif key == 'start':
            self._begin_requested_capture()
            return
        elif key == 'cancel':
            self.close_dialog()
            return
        self._sync_live_previews()
        self.publish()

    def _open_picker(self, mode, windows, outputs, done, *, allow_scroll: bool = False, scroll: bool = False):
        layers = self.desktop.layers
        if layers.recovering or not outputs or {o['name'] for o in outputs} != layers.sizes.keys():
            # The selection coordinates belong to the captured output snapshot.
            # A modeset or renderer restart invalidates it. Never pick blindly.
            self.overlay = None
            GLib.idle_add(done, None)
            return
        self.overlay = layers.controls.start_pick(
            mode, windows, outputs, done, allow_scroll=allow_scroll, scroll=scroll
        )

    def can_pick_note_area(self):
        return self.state == 'idle' and not (self.channel or self._opening or self.preparing or self.overlay)

    def note(self, kind):
        """Shortcuts and Actions share the native picker, cancellation and lock handling."""
        from opening import Opening
        import notes_mcp

        if self.stopped or self.locked():
            return
        if not notes_mcp.installed():
            self.desktop.settings.error('Install Notes to use this command.')
            return
        opening = Opening(self.desktop, self.lock_path())
        if kind in ('quick', 'clipboard'):
            opening.note_capture(kind, 'Clipboard' if kind == 'clipboard' else 'Quick Note')
            return
        if kind != 'area':
            return
        if not self.can_pick_note_area():
            self.desktop.settings.error('Finish the current screen capture before selecting an area for Notes.')
            return

        def captured(future):
            if self.stopped or self.preparing is not future:
                return
            self.preparing = None
            self._set_state('idle')
            if self.locked():
                return
            error = future.exception()
            if error:
                self.desktop.settings.error(str(error) if isinstance(error, ValueError) else
                                            'Could not capture the screen. Select the area again.')
            else:
                opening.note_capture('image', 'Screen area', png=future.result())

        def displays_ready(future):
            if self.stopped or self.preparing is not future:
                return
            self.preparing = None
            outputs = future.result()
            if self.locked() or not outputs:
                self._set_state('idle')
                if not self.locked():
                    self.desktop.settings.error('Could not find the display. Try selecting an area again.')
                return

            def picked(region):
                self.overlay = None
                if self.stopped:
                    return
                if region is None or self.locked():
                    self._set_state('idle')
                    return

                def read_area():
                    self.preparing = self.pool.submit(note_area_png, region, outputs, self.locked)
                    self.preparing.add_done_callback(lambda f: GLib.idle_add(captured, f))

                self._after_unmap(180, read_area)

            self._set_state('picking')
            self._open_picker('selection', [], outputs, picked)

        self._set_state('pending')
        self.preparing = self.with_outputs(displays_ready)

    def pick_color(self, outputs):
        # Keep the input grab while reading. Even with grim's cursor flag off,
        # a software cursor can otherwise become part of the sampled pixel.
        def ready(future):
            if self.stopped or self.preparing is not future:
                return False
            self.preparing = None
            if not self.locked():
                if future.exception():
                    self.cli.color_reply = {'error': 'Could not sample this display. Try again.'}
                else:
                    self.cli.color_reply = {'color': future.result()}
            self.overlay._finish(None)
            return False

        def picked(region):
            if self.stopped:
                return
            if region is None:
                self.overlay = None
                if self.pending_timer or self.preparing:
                    self.on_trigger()
                else:
                    self._set_state('idle')
                return
            if self.state != 'picking':
                return
            if self.locked() or self.cli.owner not in self.cli.clients:
                self.overlay._finish(None)
                return

            def read_pixel():
                if self.locked():
                    self.overlay._finish(None)
                    return
                self.preparing = self.pool.submit(sample_color, region, outputs)
                self.preparing.add_done_callback(lambda f: GLib.idle_add(ready, f))

            self._after_unmap(80, read_pixel)

        self._set_state('picking')
        self._open_picker('color', [], outputs, picked)

    def _start_interactive_pick(self, pick_mode: str, *, auto_capture: bool):
        if auto_capture:
            self._starting_capture = True
        self.close_dialog()

        def open_overlay():
            self._set_state('picking')
            if self.webcam_stage is not None:
                self.webcam_stage.set_visible_only(False)
            self.windows = parse_windows_snapshot(self.runtime / 'lumen-windows')
            can_scroll = (pick_mode == 'window' and self.prefs.get('kind') == 'screenshot')

            def on_picked(result):
                picker = self.overlay
                self.overlay = None
                if self.stopped:
                    return
                if result is None:
                    self._starting_capture = False
                    self._set_state('idle')
                    self.show_dialog()
                    return
                if pick_mode == 'selection':
                    self.selected_region = result
                else:
                    self.selected_window = result
                    self.selected_window_point = getattr(picker, 'pick_point', None)
                    if can_scroll and picker is not None and hasattr(picker, 'scroll'):
                        self.scroll_window = bool(picker.scroll)
                if auto_capture:
                    self._sync_live_previews()
                    # Wait for the overlay surface to unmap before grabbing pixels.
                    self._after_unmap(180, self._schedule_or_execute)
                else:
                    self._set_state('idle')
                    self.show_dialog()
            self._open_picker(
                pick_mode,
                self.windows,
                self.outputs,
                on_picked,
                allow_scroll=can_scroll,
                scroll=bool(self.scroll_window and can_scroll),
            )
            return False

        self._after_unmap(140, open_overlay)

    def _enabled_inputs(self, audio, camera):
        result = {}
        if self.prefs.get('deviceAudio'):
            if audio.get('device_id'):
                result['deviceAudio'] = DEFAULT_AUDIO_MONITOR
        if self.prefs.get('micAudio'):
            override = self.prefs.get('micAudioSource') or ''
            if override:
                found = next(
                    (d['id'] for d in (audio.get('mics') or []) if d['id'] == override and d.get('available', True)),
                    None,
                )
                result['micAudio'] = found
            elif audio.get('mic_id'):
                result['micAudio'] = audio['mic_id']
        if self.prefs.get('webcam'):
            override = self.prefs.get('webcamDevice') or ''
            if override:
                found = next((c for c in (self.webcams or []) if c.get('device') == override), None)
                result['webcam'] = found
            elif camera:
                result['webcam'] = camera
        return result

    def _begin_requested_capture(self):
        if self.prefs['kind'] == 'recording':
            if self.checking_audio:
                self.status_note = 'Checking audio inputs. Try again in a moment.'
                self.publish()
                return
            for kind_key, noun in (
                ('micAudio', 'microphone'),
                ('webcam', 'webcam'),
            ):
                if self.prefs.get(kind_key):
                    grp = self._resolve_device_group(kind_key)
                    if grp['missing_override']:
                        self.error = True
                        self.status_note = f'Selected {noun} is unavailable. Choose another {noun}.'
                        self.publish()
                        return
            self.inputs = {k: v for k, v in self._enabled_inputs(self.audio, self._active_webcam()).items() if v}
        else:
            self.inputs = {}
        if not self.outputs:
            self._failed('No display found. Reopen capture after connecting one.')
            return
        mode = self.prefs['mode']
        if mode == 'selection' and self.selected_region is None:
            self._start_interactive_pick('selection', auto_capture=True)
            return
        if mode == 'window' and self.selected_window is None:
            if self.windows:
                self._start_interactive_pick('window', auto_capture=True)
                return
            self.status_note = 'No open windows found to capture.'
            self.publish()
            return
        self._starting_capture = self.prefs['kind'] == 'recording'
        self.close_dialog()
        self._sync_live_previews()
        # Allow the dialog to close cleanly before capturing pixels.
        self._after_unmap(180, self._schedule_or_execute)

    def _schedule_or_execute(self):
        delay = int(self.prefs['delay'])
        if delay > 0:
            self._set_state('countdown', delay)
            self.deadline = time.monotonic() + delay
            self.countdown_timer = GLib.timeout_add(100, self._countdown_tick)
        else:
            self._execute_capture()
        return False

    def _countdown_tick(self):
        if self.state != 'countdown':
            self.countdown_timer = 0
            return False
        left = math.ceil(self.deadline - time.monotonic())
        if left == self.countdown_left:
            return True
        if left <= 0:
            self.countdown_timer = 0
            self._execute_capture()
            return False
        self._set_state('countdown', left)
        return True

    def _resolve_target_region(self) -> tuple[tuple[int, int, int, int] | None, str | None]:
        mode = self.prefs['mode']
        if mode == 'selection':
            if not self.selected_region:
                return None, None
            region = clamp_region_to_outputs(self.selected_region, self.outputs)
            return (region if region[2] >= 2 and region[3] >= 2 else None), None
        if mode == 'window':
            # Re-read live window position right before capture in case it moved.
            live = parse_windows_snapshot(self.runtime / 'lumen-windows')
            target = self.selected_window
            if target:
                fresh = match_window(live, target)
                target = fresh if fresh and fresh['title'] == target['title'] else None
            if not target:
                return None, None
            region = clamp_region_to_outputs(
                (target['x'], target['y'], target['width'], target['height']),
                self.outputs,
            )
            return (region if region[2] >= 2 and region[3] >= 2 else None), None
        if self.prefs['kind'] == 'recording' or len(self.outputs) == 1:
            return None, self.selected_output or self.outputs[0]['name']
        return None, self.selected_output

    def _execute_capture(self):
        if self.stopped or self.locked():
            self._set_state('idle')
            return
        self._set_state('pending')
        self.preparing = self.with_outputs(self._capture_target)

    def _capture_target(self, future):
        if self.preparing is not future:
            return
        self.preparing = None
        if self.stopped or self.locked():
            self._set_state('idle')
            return
        if self.outputs != future.result():
            self.selected_region = None
            self.selected_output = None
            self._failed('Displays changed. Choose the target again.')
            return
        region, output = self._resolve_target_region()
        if self.prefs['mode'] != 'screen' and (not region or not primary_output_for_region(region, self.outputs)):
            self.selected_region = self.selected_window = None
            self._failed('Target unavailable. Choose another window or area.')
            return
        # Commit removal of private previews before the first captured frame.
        if alerts := getattr(self.desktop, 'notifications', None):
            alerts.stop_cue()
            alerts.hide()
            Gdk.Display.get_default().sync()
        try:
            if self.prefs['kind'] == 'screenshot':
                if self.prefs['mode'] == 'window' and getattr(self, 'scroll_window', False) is True:
                    self._take_scrolling_screenshot(region)
                else:
                    self._take_screenshot(region, output)
            elif self.prefs['kind'] == 'inspect':
                self._run_inspect(region, output)
            else:
                self._start_recording(region, output)
        except OSError:
            self._failed('Cannot write to the save folder. Choose another folder.')

    def stop_scrolling(self):
        """Request an immediate graceful stop of the active scrolling screenshot."""
        if self.state == 'scrolling':
            self._scroll_stop_event.set()

    def _on_scroll_progress(self, frames: int):
        if self.state == 'scrolling':
            self.scroll_frames = max(1, int(frames))
            self._update_indicator_tooltip()
        return False

    def _take_scrolling_screenshot(self, region):
        target_win = dict(self.selected_window) if self.selected_window else None
        if not target_win or not region:
            self._failed('Target window unavailable. Choose another window.')
            return
        pick_point = self.selected_window_point
        outputs = list(self.outputs)
        target_dir = Path(self.prefs['picturesDir'])
        target_dir.mkdir(parents=True, exist_ok=True)
        out_path = unique_capture_path(target_dir, 'screenshot')
        tmp_path = out_path.with_name('.' + out_path.name + '.' + os.urandom(8).hex() + '.part')
        shutter_wav = Path(__file__).with_name('shutter.wav') if self.prefs['sound'] else None
        win_snap_path = self.runtime / 'lumen-windows'

        self.scroll_frames = 1
        self._scroll_stop_event = threading.Event()
        self._scroll_abort_event = threading.Event()
        stop_ev = self._scroll_stop_event
        abort_ev = self._scroll_abort_event
        self._set_state('scrolling')

        def worker():
            try:
                live = parse_windows_snapshot(win_snap_path)
                matched = match_window(live, target_win)
                if not matched or matched.get('title') != target_win.get('title'):
                    raise RuntimeError('Target window closed before capture started.')
                win_rect = clamp_region_to_outputs(
                    (matched['x'], matched['y'], matched['width'], matched['height']),
                    outputs,
                )
                if min(win_rect[2], win_rect[3]) < 48:
                    raise RuntimeError('Window is too small for scrolling capture.')
                host_name = primary_output_for_region(win_rect, outputs)
                host_out = next((o for o in outputs if o['name'] == host_name), None)
                if host_out is None:
                    raise RuntimeError('Target display unavailable.')
                out_scale = float(host_out.get('scale') or 1.0)

                sx, sy = choose_window_scroll_point(win_rect, host_out, pick_point)
                # Ensure target window is unobstructed at the scroll point before starting.
                top_at_scroll = window_at_point(live, sx, sy)
                if top_at_scroll != matched and shutil.which('wlrctl'):
                    specs = []
                    if matched.get('app_id'):
                        specs.append(f"app_id:{matched['app_id']}")
                    if matched.get('title'):
                        specs.append(f"title:{matched['title']}")
                    if specs:
                        subprocess.run(
                            ['wlrctl', 'toplevel', 'focus', *specs],
                            stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL,
                            timeout=2,
                            check=False,
                        )
                        time.sleep(0.14)
                        live = parse_windows_snapshot(win_snap_path)
                        refreshed = match_window(live, matched)
                        if refreshed and refreshed.get('title') == matched.get('title'):
                            matched = refreshed
                            win_rect = clamp_region_to_outputs(
                                (matched['x'], matched['y'], matched['width'], matched['height']),
                                outputs,
                            )
                            sx, sy = choose_window_scroll_point(win_rect, host_out, pick_point)

                if abort_ev.is_set() or self.locked() or self.stopped:
                    return None

                vp = None
                try:
                    vp = WaylandVirtualPointer(
                        host_out['name'], int(host_out['width']), int(host_out['height'])
                    )
                    # Park pointer outside the window before Frame 0 so software-cursor
                    # backends and hover states never appear in the initial frame.
                    ow, oh_out = int(host_out['width']), int(host_out['height'])
                    ox, oy = int(host_out['x']), int(host_out['y'])
                    corners = ((0, 0), (ow - 1, 0), (0, oh_out - 1), (ow - 1, oh_out - 1))
                    park_lx, park_ly = next(
                        (
                            (cx, cy) for cx, cy in corners
                            if not (win_rect[0] <= ox + cx < win_rect[0] + win_rect[2]
                                    and win_rect[1] <= oy + cy < win_rect[1] + win_rect[3])
                        ),
                        (max(0, min(ow - 1, win_rect[0] + win_rect[2] - 2 - ox)),
                         max(0, min(oh_out - 1, win_rect[1] + 2 - oy))),
                    )
                    vp.move_local(park_lx, park_ly)
                    time.sleep(0.03)

                    first_frame = capture_region_rgb_frame(win_rect)
                    stitcher = ScrollStitcher(first_frame, scale=out_scale)
                    started = time.monotonic()
                    stopped_early = False

                    vp.move_local(sx - ox, sy - oy)
                    notches = 4
                    tried_alt_column = False

                    for step in range(1, SCROLL_MAX_STEPS + 1):
                        if stop_ev.is_set():
                            stopped_early = not abort_ev.is_set()
                            break
                        if abort_ev.is_set() or self.locked() or self.stopped:
                            return None
                        if time.monotonic() - started >= SCROLL_MAX_SECONDS:
                            break

                        live_now = parse_windows_snapshot(win_snap_path)
                        cur_win = match_window(live_now, matched)
                        if not cur_win:
                            break
                        cur_rect = clamp_region_to_outputs(
                            (cur_win['x'], cur_win['y'], cur_win['width'], cur_win['height']),
                            outputs,
                        )
                        if any(abs(cur_rect[k] - win_rect[k]) > 3 for k in range(4)):
                            break

                        vp.wheel_down(notches)
                        time.sleep(0.095)
                        if abort_ev.is_set() or self.locked() or self.stopped:
                            return None
                        cand1 = capture_region_rgb_frame(win_rect)
                        time.sleep(0.055)
                        cand2 = capture_region_rgb_frame(win_rect)
                        for _ in range(4):
                            if stop_ev.is_set() or abort_ev.is_set() or frames_settled(cand1, cand2):
                                break
                            cand1 = cand2
                            time.sleep(0.050)
                            cand2 = capture_region_rgb_frame(win_rect)

                        dy = stitcher.add_frame(cand2)
                        if dy == 0 and step == 1 and pick_point is None and not tried_alt_column and win_rect[2] >= 480:
                            tried_alt_column = True
                            alt_sx = max(
                                win_rect[0] + 24,
                                min(win_rect[0] + win_rect[2] - 24, win_rect[0] + int(win_rect[2] * 0.32)),
                            )
                            if abs(alt_sx - sx) >= 40:
                                sx = alt_sx
                                vp.move_local(sx - int(host_out['x']), sy - int(host_out['y']))
                                vp.wheel_down(notches)
                                time.sleep(0.095)
                                cand1 = capture_region_rgb_frame(win_rect)
                                time.sleep(0.055)
                                cand2 = capture_region_rgb_frame(win_rect)
                                dy = stitcher.add_frame(cand2)

                        if dy <= 0:
                            break

                        GLib.idle_add(self._on_scroll_progress, stitcher.frame_count)
                        if stitcher.reached_limit:
                            break

                        usable_h = stitcher.usable_viewport_height
                        if dy < usable_h * 0.24 and notches < 9:
                            notches = min(9, max(notches + 1, int(round(notches * (usable_h * 0.40) / max(1, dy)))))
                        elif dy > usable_h * 0.64 and notches > 1:
                            notches = max(1, int(round(notches * (usable_h * 0.42) / max(1, dy))))
                finally:
                    if vp is not None:
                        vp.close()

                if abort_ev.is_set() or self.locked() or self.stopped:
                    return None

                final_img = stitcher.finalize()
                fd = os.open(tmp_path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
                with os.fdopen(fd, 'wb') as out_stream:
                    final_img.save(out_stream, format='PNG')
                if not tmp_path.is_file() or tmp_path.stat().st_size == 0:
                    raise RuntimeError('Empty stitched screenshot')
                if abort_ev.is_set() or self.locked() or self.stopped:
                    tmp_path.unlink(missing_ok=True)
                    return None
                publish_screenshot(tmp_path, out_path)
                if shutter_wav:
                    play_shutter_sound(shutter_wav)

                if stitcher.frame_count <= 1:
                    detail = 'Window did not scroll'
                elif stitcher.reached_limit:
                    detail = f'Stitched {stitcher.frame_count} frames ({final_img.width} × {final_img.height}, max height)'
                elif stopped_early:
                    detail = f'Stopped at {stitcher.frame_count} frames ({final_img.width} × {final_img.height})'
                else:
                    detail = f'Stitched {stitcher.frame_count} frames ({final_img.width} × {final_img.height})'
                return (out_path, detail)
            except Exception:
                tmp_path.unlink(missing_ok=True)
                raise

        def done(future):
            if self.stopped or abort_ev.is_set() or self.locked():
                self.scroll_frames = 0
                if self.state != 'idle':
                    self._set_state('idle')
                return
            if future.exception():
                self._failed('Scrolling screenshot failed. Check the window and save folder.')
                return
            res = future.result()
            if not res:
                self.scroll_frames = 0
                self._set_state('idle')
                return
            saved_path, detail = res
            self._saved(saved_path, detail=detail)

        self.pool.submit(worker).add_done_callback(lambda f: GLib.idle_add(done, f))

    def _take_screenshot(self, region, output_name):
        self._set_state('capturing')
        mode = self.prefs['mode']
        pointer = bool(self.prefs['pointer'])
        target_dir = Path(self.prefs['picturesDir'])
        target_dir.mkdir(parents=True, exist_ok=True)
        out_path = unique_capture_path(target_dir, 'screenshot')
        tmp_path = out_path.with_name('.' + out_path.name + '.' + os.urandom(8).hex() + '.part')
        cmd = build_grim_command(
            tmp_path, mode=mode, pointer=pointer, region=region, output_name=output_name
        )
        shutter_wav = Path(__file__).with_name('shutter.wav') if self.prefs['sound'] else None

        def worker():
            try:
                res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
                if res.returncode != 0 or not tmp_path.is_file():
                    raise RuntimeError((res.stderr or 'Screenshot capture failed.').strip())
                if not tmp_path.stat().st_size:
                    raise RuntimeError('Empty screenshot')
                publish_screenshot(tmp_path, out_path)
            except Exception:
                tmp_path.unlink(missing_ok=True)
                raise
            if shutter_wav:
                play_shutter_sound(shutter_wav)
            return out_path

        def done(future):
            if future.exception():
                self._failed('Screenshot failed. Check the target and save folder.')
            else:
                self._saved(future.result())

        self.pool.submit(worker).add_done_callback(lambda f: GLib.idle_add(done, f))

    def _copy_inspect_text(self, text: str, ok_note: str, empty_note: str):
        if not text:
            self.status_note = empty_note
            self.publish()
            return
        seq = self.inspect_seq

        def done(future):
            if self.inspect_seq != seq or self.locked():
                return
            ok = not future.exception() and bool(future.result())
            self.error = not ok
            self.status_note = ok_note if ok else 'Could not copy. Check that wl-copy is available.'
            self.publish()

        self.pool.submit(copy_text_to_clipboard, text).add_done_callback(lambda f: GLib.idle_add(done, f))

    def _copy_inspect_image(self):
        png_bytes = self.last_inspect_png
        if not png_bytes:
            self.status_note = 'No inspected image to copy.'
            self.publish()
            return
        seq = self.inspect_seq

        def done(future):
            if self.inspect_seq != seq or self.locked():
                return
            ok = not future.exception() and bool(future.result())
            self.error = not ok
            self.status_note = 'Inspected image copied.' if ok else 'Could not copy image.'
            self.publish()

        self.pool.submit(copy_png_bytes_to_clipboard, png_bytes).add_done_callback(lambda f: GLib.idle_add(done, f))

    def _save_inspect_image(self):
        png_bytes = self.last_inspect_png
        if not png_bytes or self.locked():
            self.status_note = 'No inspected image to save.'
            self.publish()
            return
        try:
            target_dir = Path(self.prefs['picturesDir'])
            target_dir.mkdir(parents=True, exist_ok=True)
            out_path = unique_capture_path(target_dir, 'screenshot')
            part = out_path.with_name('.' + out_path.name + '.' + os.urandom(8).hex() + '.part')
            fd = os.open(part, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
            try:
                with os.fdopen(fd, 'wb') as stream:
                    stream.write(png_bytes)
                publish_screenshot(part, out_path)
            except Exception:
                part.unlink(missing_ok=True)
                raise
            self.last_saved = str(out_path)
            self.last_identity = self._identity(out_path)
            self.error = False
            self.status_note = f'Saved {out_path.name}'
        except OSError:
            self.error = True
            self.status_note = 'Cannot write to the save folder. Choose another folder.'
        self.publish()

    def _open_inspect_link(self, url: str):
        if self.locked():
            return
        if not is_safe_http_url(url):
            self.error = True
            self.status_note = 'Blocked unsafe link scheme. Only http and https links can be opened.'
            self.publish()
            return
        opener = None
        for candidate in (self.root / 'bin/xdg-open', Path('/usr/lib/lumenstep/bin/xdg-open')):
            if candidate.is_file() and os.access(candidate, os.X_OK):
                opener = [str(candidate), '--', url]
                break
        if opener is None and shutil.which('gio'):
            opener = ['gio', 'open', '--', url]
        elif opener is None and shutil.which('xdg-open'):
            opener = ['xdg-open', url]
        if opener is None:
            self.error = True
            self.status_note = 'No web browser available to open this link.'
            self.publish()
            return
        try:
            subprocess.Popen(
                opener,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            self.error = False
            self.status_note = 'Opened link in browser.'
        except OSError:
            self.error = True
            self.status_note = 'Could not open link in browser.'
        self.publish()

    def _lookup_inspect_term(self, raw_text: str):
        term = extract_lookup_term(raw_text)
        if not term:
            self.status_note = 'Select a word or recognize text first.'
            self.publish()
            return
        # Dictionary takes the word itself. A word starred there is kept with the others.
        import reference_mcp

        reference_mcp.activate_reference_outcome(
            reference_mcp.dictionary_outcome(term), is_locked=self.locked,
            perform=getattr(getattr(self.desktop, 'mcp', None), '_dbus_app_mcp_perform', lambda *_args: None),
            launch=lambda _app, args: self._launch_desktop_app(
                'Dictionary', 'opt/LumenDictionary.app/LumenDictionary', args, 'Dictionary is not installed.'))

    def _open_inspect_in_editor(self, raw_text: str):
        if not raw_text:
            self.status_note = 'No recognized text to open.'
            self.publish()
            return
        self._open_draft(raw_text, f'Inspect {datetime.now():%Y-%m-%d %H-%M-%S}', '.txt')

    def _open_draft(self, text: str, stem: str, suffix: str):
        """Open the text in Editor as a private draft, which is still there after signing out."""
        folder = default_drafts_dir()
        target = folder / f'{stem} {os.urandom(2).hex()}{suffix}'
        try:
            folder.mkdir(parents=True, exist_ok=True)
            os.chmod(folder, 0o700)
            fd = os.open(target, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            with os.fdopen(fd, 'w', encoding='utf-8') as out:
                out.write(text)
        except OSError as error:
            print('Draft not saved:', error, file=sys.stderr, flush=True)
            self.error = True
            self.status_note = 'The text could not be saved for Editor. Check that there is free space.'
            self.publish()
            return
        self._launch_desktop_app('Editor', 'opt/LumenEditor.app/LumenEditor', [str(target)], 'Editor is not installed.')

    def _open_inspect_in_assistant(self, raw_text: str):
        if self.locked():
            return
        inspect_info = self.last_inspect or {}
        source = (
            raw_text
            if isinstance(raw_text, str) and raw_text.strip()
            else (inspect_info.get('text') or '')
        ).strip()
        png_bytes = self.last_inspect_png
        if not source and not png_bytes:
            self.status_note = 'Inspect a screen area first.'
            self.publish()
            return
        assistant = getattr(self.desktop, 'assistant', None)
        if assistant is None or not (hasattr(assistant, 'stage_inspect_attachment') or hasattr(assistant, 'show')):
            self.error = True
            self.status_note = 'Assistant is unavailable in this session.'
            self.publish()
            return
        width = int(inspect_info.get('width') or 0)
        height = int(inspect_info.get('height') or 0)
        region_label = f'{width}×{height}' if (width > 0 and height > 0) else ''
        try:
            if hasattr(assistant, 'stage_inspect_attachment'):
                assistant.stage_inspect_attachment(
                    png_bytes=png_bytes,
                    ocr_text=source,
                    width=width,
                    height=height,
                    region_label=region_label,
                )
            else:
                title = f'Screen Inspect ({region_label})' if region_label else 'Screen Inspect OCR'
                assistant.show(attachment={'kind': 'image' if png_bytes else 'ocr', 'title': title, 'text': source})
        except (ValueError, RuntimeError, OSError) as exc:
            self.error = True
            self.status_note = str(exc) if isinstance(exc, ValueError) else 'Could not open this capture in Assistant.'
            self.publish()
            return
        self.close_dialog()

    def _launch_desktop_app(self, app_name: str, binary_rel: str, args: list[str], fail_note: str) -> bool:
        if hasattr(self.desktop, 'open'):
            try:
                self.desktop.open(app_name, args=args)
                self.close_dialog()
                return True
            except Exception:
                pass
        binary = self.root / binary_rel
        if not binary.is_file():
            binary = Path('/') / binary_rel
        if not binary.is_file():
            self.error = True
            self.status_note = fail_note
            self.publish()
            return False
        env = dict(os.environ)
        if self.installed:
            env['GNUSTEP_CONFIG_FILE'] = str(self.root / 'runtime.conf')
        try:
            subprocess.Popen(
                [str(binary), *args, '-GSBackend', 'libgnustep-wayland', '-GSTheme', self.theme,
                 '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
                 '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle'],
                env=env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            self.close_dialog()
            return True
        except OSError:
            self.error = True
            self.status_note = fail_note
            self.publish()
            return False

    def _execute_inspect_smart_action(self, index: int):
        if self.locked():
            return
        actions = (self.last_inspect or {}).get('smart_actions') or []
        if type(index) is not int or not 0 <= index < len(actions):
            return
        action = actions[index]
        if not isinstance(action, dict):
            return
        kind = str(action.get('kind') or '')

        if kind == 'calendar_draft':
            date_val = str(action.get('date') or '').strip()
            if not re.fullmatch(r'\d{4}-\d{2}-\d{2}', date_val):
                self.error = True
                self.status_note = 'Could not resolve date for Calendar draft.'
                self.publish()
                return
            uri = f'lumen-calendar-draft:new?date={quote(date_val)}'
            minute = action.get('minute')
            if type(minute) is int and 0 <= minute < 1440:
                uri += f'&minute={minute}'
            self._launch_desktop_app(
                'Calendar',
                'opt/LumenCalendar.app/LumenCalendar',
                [uri],
                'Calendar is not installed.',
            )
            return

        if kind == 'mail_draft':
            addr = str(action.get('email') or '').strip()
            if not _is_valid_inspect_email(addr):
                self.error = True
                self.status_note = 'Invalid email address for Mail draft.'
                self.publish()
                return
            uri = f'mailto:{quote(addr)}'
            self._launch_desktop_app(
                'Mail',
                'opt/LumenMail.app/LumenMail',
                [uri],
                'Mail is not installed.',
            )
            return

        if kind == 'table_editor':
            md_text = str(action.get('markdown') or '')
            if not md_text.strip():
                self.status_note = 'No table found to open.'
                self.publish()
                return
            self._open_draft(md_text, f'Table {datetime.now():%Y-%m-%d %H-%M-%S}', '.md')
            return

        if kind == 'open_url':
            self._open_inspect_link(str(action.get('url') or ''))
            return

        if kind == 'explain_error':
            err_text = str(action.get('error_text') or (self.last_inspect or {}).get('text') or '').strip()
            if not err_text:
                self.status_note = 'No error excerpt to attach.'
                self.publish()
                return
            assistant = getattr(self.desktop, 'assistant', None)
            if assistant is None or not hasattr(assistant, 'show'):
                self.error = True
                self.status_note = 'Assistant is unavailable in this session.'
                self.publish()
                return
            self.close_dialog()
            assistant.show(
                prompt='Explain this error and how to fix it:',
                attachment={
                    'id': f'att-{uuid.uuid4().hex[:8]}',
                    'kind': 'terminal_error',
                    'title': 'Inspected Error',
                    'text': err_text,
                },
                auto_send=False,
            )
            return

    def _sample_inspect_pixel(self):
        if self.locked() or not self.outputs:
            self._failed('No display found to sample.')
            return
        outputs = list(self.outputs)
        self.close_dialog()

        def open_sampler():
            self._set_state('picking')

            def ready(future):
                if self.stopped or self.preparing is not future:
                    return False
                self.preparing = None
                if not self.locked():
                    if future.exception():
                        self.error = True
                        self.status_note = 'Could not sample this display. Try again.'
                    else:
                        hex_val = future.result()
                        if self.last_inspect is None:
                            self.last_inspect = {
                                'text': '',
                                'codes': [],
                                'smart_actions': [],
                                'dominant_hex': hex_val,
                                'center_hex': hex_val,
                                'width': 1,
                                'height': 1,
                                'summary': f'Sampled color {hex_val}',
                            }
                            self.inspect_seq += 1
                        else:
                            updated = dict(self.last_inspect)
                            updated['dominant_hex'] = hex_val
                            updated['center_hex'] = hex_val
                            updated['summary'] = f'Sampled color {hex_val}'
                            self.last_inspect = updated
                        self.error = False
                        self.status_note = f'Sampled color {hex_val}'
                if self.overlay is not None:
                    self.overlay._finish(None)
                else:
                    self._set_state('idle')
                    self.show_dialog()
                return False

            def picked(region):
                if self.stopped:
                    return
                if region is None:
                    self.overlay = None
                    if self.pending_timer:
                        GLib.source_remove(self.pending_timer)
                        self.pending_timer = 0
                    if self.preparing:
                        self.preparing.cancel()
                        self.preparing = None
                    self._set_state('idle')
                    if not self.locked():
                        self.show_dialog()
                    return
                if self.state != 'picking' or self.locked():
                    if self.overlay is not None:
                        self.overlay._finish(None)
                    return

                def read_pixel():
                    if self.locked():
                        if self.overlay is not None:
                            self.overlay._finish(None)
                        return
                    self.preparing = self.pool.submit(sample_color, region, outputs)
                    self.preparing.add_done_callback(lambda f: GLib.idle_add(ready, f))

                self._after_unmap(80, read_pixel)

            self._open_picker('color', [], outputs, picked)
            return False

        self._after_unmap(140, open_sampler)

    def _run_inspect(self, region, output_name):
        gen = self._inspect_gen + 1
        self._inspect_gen = self._inspect_running = gen
        mode = self.prefs['mode']
        outputs = list(self.outputs)
        helper = self._helper_binary()
        auto_copy = bool(self.prefs.get('inspectAutoCopy', False))
        self._set_state('capturing')

        def enter_inspecting():
            if gen != self._inspect_gen or self.stopped or self.locked():
                return False
            self._set_state('inspecting')
            self.status_note = 'Analyzing selection offline…'
            self.error = False
            self.show_dialog()
            return False

        def worker():
            tmp_path = create_private_temp_png(self.runtime)
            try:
                capture_inspect_png(
                    tmp_path,
                    mode=mode,
                    region=region,
                    output_name=output_name,
                    outputs=outputs,
                    helper_path=helper,
                )
                raw_size = tmp_path.stat().st_size
                png_bytes = tmp_path.read_bytes() if raw_size <= INSPECT_MAX_IMAGE_BYTES else None
                GLib.idle_add(enter_inspecting)
                result = inspect_image(tmp_path)
                copied_note = ''
                copy_failed = False
                if auto_copy and result.get('text') and gen == self._inspect_gen and not self.locked():
                    if copy_text_to_clipboard(result['text']):
                        copied_note = ' · Text copied.'
                    else:
                        copied_note = ' · Could not copy text.'
                        copy_failed = True
                return result, png_bytes, copied_note, copy_failed
            finally:
                tmp_path.unlink(missing_ok=True)

        def done(future):
            if self._inspect_running == gen:
                self._inspect_running = 0
            if gen != self._inspect_gen or self.stopped:
                return
            if self.locked():
                self._clear_inspect_state(publish=False)
                self._set_state('idle')
                return
            if future.exception():
                self._failed('Inspect failed. Check the target and try again.')
                self.show_dialog()
                return
            result, png_bytes, copied_note, copy_failed = future.result()
            self.last_inspect = result
            self.last_inspect_png = png_bytes
            self.inspect_seq += 1
            self.selected_region = None
            self.selected_window = None
            self.error = copy_failed
            self.status_note = result['summary'] + copied_note
            self._set_state('idle')
            if not self.channel:
                self.show_dialog()
            else:
                self.publish()

        self.pool.submit(worker).add_done_callback(lambda f: GLib.idle_add(done, f))

    def run_cli_inspect(self, *, mode: str, region, output_name, outputs, copy: bool, on_done):
        """Run offline inspection for `lumen-capture inspect` without touching UI prefs or ~/Pictures."""
        if self.stopped or self.locked():
            on_done({'error': 'Session locked. Unlock before using capture.'})
            return
        if alerts := getattr(self.desktop, 'notifications', None):
            alerts.stop_cue()
            alerts.hide()
            if Gdk is not None and Gdk.Display.get_default() is not None:
                Gdk.Display.get_default().sync()
        gen = self._inspect_gen + 1
        self._inspect_gen = self._inspect_running = gen
        helper = self._helper_binary()
        self._set_state('capturing')

        def enter_inspecting():
            if gen == self._inspect_gen and self.state == 'capturing' and not self.stopped and not self.locked():
                self._set_state('inspecting')
            return False

        def worker():
            tmp_path = create_private_temp_png(self.runtime)
            try:
                capture_inspect_png(
                    tmp_path,
                    mode=mode,
                    region=region,
                    output_name=output_name,
                    outputs=outputs,
                    helper_path=helper,
                )
                GLib.idle_add(enter_inspecting)
                result = inspect_image(tmp_path)
                reply = {
                    'text': result['text'],
                    'codes': result['codes'],
                    'smart_actions': result.get('smart_actions', []),
                    'dominant_hex': result['dominant_hex'],
                    'width': result['width'],
                    'height': result['height'],
                }
                if copy:
                    to_copy = result['text'] or (result['codes'][0]['data'] if result['codes'] else result['dominant_hex'])
                    if gen != self._inspect_gen or self.locked():
                        return {'error': 'Session locked. Unlock before using capture.'}
                    if to_copy and not copy_text_to_clipboard(to_copy):
                        reply['error'] = 'Inspected, but could not copy to clipboard.'
                return reply
            finally:
                tmp_path.unlink(missing_ok=True)

        def done(future):
            if self._inspect_running == gen:
                self._inspect_running = 0
            if gen == self._inspect_gen:
                self._set_state('idle')
            if gen != self._inspect_gen or self.locked():
                on_done({'error': 'Session locked. Unlock before using capture.'})
            elif future.exception():
                print('Inspect failed:', future.exception(), file=sys.stderr, flush=True)
                on_done({'error': 'Inspect failed. Check the target and try again.'})
            else:
                on_done(future.result())

        self.pool.submit(worker).add_done_callback(lambda f: GLib.idle_add(done, f))

    def _start_recording(self, region, output_name):
        helper = self._helper_binary()
        if not helper.is_file() or not shutil.which('ffmpeg'):
            self._failed('Recording tools unavailable. Check the desktop installation.')
            return

        if region is not None and output_name is None:
            output_name = primary_output_for_region(region, self.outputs)
        pointer = bool(self.prefs['pointer'])
        fps = 30

        # Probe and query defaults off the shell thread. No sensor is opened
        # until the user's exact choices have been checked on the main loop.
        probe = build_screencopy_command(
            helper, pointer=pointer, fps=fps, region=region, output_name=output_name, probe=True
        )
        check_audio = self.prefs['deviceAudio'] or self.prefs['micAudio']

        def prepare():
            flags = ffmpeg_hybrid_movflags()
            audio = discover_audio_sources() if check_audio else self.audio
            raw = subprocess.check_output(probe, text=True, timeout=5, stderr=subprocess.PIPE)
            w, h, pixfmt = raw.strip().split()
            return int(w), int(h), pixfmt, flags, audio, discover_outputs()

        def ready(future):
            if self.stopped or future is not self.preparing:
                return
            self.preparing = None
            if future.exception():
                self._failed('Cannot record this target. Choose another display or area.')
                return
            width, height, pixfmt, flags, audio, outputs = future.result()
            if self.locked() or outputs != self.outputs or region != self._resolve_target_region()[0]:
                self._failed('Target changed. Review the display or area.')
                return
            self.webcams = discover_webcams()
            fresh_enabled = {k: v for k, v in self._enabled_inputs(audio, self._active_webcam()).items() if v}
            if self.inputs != fresh_enabled:
                self._failed('Recording inputs changed. Review audio and webcam before starting.')
                return
            try:
                self._launch_recording(helper, region, output_name, pointer, fps, width, height, pixfmt, flags)
            except OSError:
                self._failed('Cannot write to the save folder. Choose another folder.')

        self.preparing = self.pool.submit(prepare)
        self._set_state('pending')
        self.preparing.add_done_callback(lambda f: GLib.idle_add(ready, f))

    def _start_recording_segment(self, spec: dict, seg_path: Path, *, append_log: bool = False) -> bool:
        sc_cmd = build_screencopy_command(
            spec['helper'], pointer=spec['pointer'], fps=spec['fps'],
            region=spec['region'], output_name=spec['output_name'],
            probe=False, inhibit_idle=True,
        )
        ff_cmd = build_ffmpeg_command(
            seg_path,
            width=spec['width'],
            height=spec['height'],
            pixfmt=spec['pixfmt'],
            fps=spec['fps'],
            device_audio=spec['device_audio'],
            mic_audio=spec['mic_audio'],
            mic_agc=spec['mic_agc'],
            webcam_device=spec['webcam_device'],
            hybrid_flags=spec['hybrid_flags'],
        )
        self.out.mkdir(parents=True, exist_ok=True)
        log_path = self.out / 'capture-recording.log'
        try:
            log_file = log_path.open('a' if append_log else 'w')
            self.screencopy_proc = subprocess.Popen(
                sc_cmd, stdout=subprocess.PIPE, stderr=log_file, preexec_fn=_end_with_shell
            )
            self.ffmpeg_proc = subprocess.Popen(
                ff_cmd, stdin=self.screencopy_proc.stdout,
                stdout=log_file, stderr=log_file,
                start_new_session=True      # It finishes the file by itself after signing out.
            )
            if self.screencopy_proc.stdout:
                self.screencopy_proc.stdout.close()
            log_file.close()
        except OSError:
            sc, self.screencopy_proc = self.screencopy_proc, None
            if sc:      # Nothing has been recorded yet.
                sc.kill()
                sc.wait()
            return False
        if spec['device_audio'] == DEFAULT_AUDIO_MONITOR:
            self._start_audio_output_follower(self.ffmpeg_proc)
        return True

    def _launch_recording(self, helper, region, output_name, pointer, fps, width, height, pixfmt, hybrid_flags):
        target_dir = Path(self.prefs['videosDir'])
        target_dir.mkdir(parents=True, exist_ok=True)
        avail_bytes = free_disk_bytes(target_dir)
        if avail_bytes is not None and avail_bytes < MIN_RECORDING_START_FREE_BYTES:
            self._failed('Not enough free disk space in the save folder.')
            return

        device_audio = self.inputs.get('deviceAudio')
        mic_audio = self.inputs.get('micAudio')
        mic_agc = bool(self.prefs.get('micAgc', True))
        if mic_audio:
            self.inputs['micAgc'] = mic_agc
        self.recording_mic_muted = False
        self.recording_webcam_hidden = False
        self.mic_level = 0.0
        self.mic_level_step = 0
        self._mic_agc_gain = 6.0
        self._low_disk_notice = ''
        self._last_disk_check = time.monotonic()
        self._record_elapsed_base = 0.0
        self._record_segment_started_at = 0.0
        self._pause_done = None
        self._pause_ok = True
        self._resuming_recording = False
        # When WebcamStage is active on Wayland, lumen-screencopy captures the
        # live rounded card directly — avoiding V4L2 device-busy errors and
        # supporting live drag, resize, and hide/show during recording.
        use_stage = ('webcam' in self.inputs and Layer is not None and Gdk is not None and Gdk.Display.get_default() is not None)
        webcam_device = None if use_stage else (self.inputs.get('webcam') or {}).get('device')

        out_path = unique_capture_path(target_dir, 'recording')
        out_entry = next((o for o in (self.outputs or []) if o.get('name') == output_name), None)
        output_label = (out_entry or {}).get('label') or output_name or 'Recorded display'
        mic_entry = next((m for m in (self.audio.get('mics') or []) if m.get('id') == mic_audio), None)
        mic_label = (mic_entry or {}).get('label') or mic_audio or ''
        cam_entry = self.inputs.get('webcam') if isinstance(self.inputs.get('webcam'), dict) else None
        webcam_label = (cam_entry or {}).get('label') or (cam_entry or {}).get('name') or (cam_entry or {}).get('device') or ''
        spec = {
            'helper': helper,
            'region': region,
            'output_name': output_name,
            'output_label': output_label,
            'pointer': pointer,
            'fps': fps,
            'width': width,
            'height': height,
            'pixfmt': pixfmt,
            'hybrid_flags': hybrid_flags,
            'device_audio': device_audio,
            'mic_audio': mic_audio,
            'mic_label': mic_label,
            'mic_agc': mic_agc,
            'webcam_device': webcam_device,
            'webcam_label': webcam_label,
            'out_path': out_path,
        }

        if not self._start_recording_segment(spec, out_path, append_log=False):
            self._failed('Cannot start recording. Check inputs and the save folder.')
            return

        self.active_record_path = out_path
        self._record_spec = spec
        self._record_segments = [out_path]
        self._starting_capture = False
        self._set_state('recording', 0)
        self._sync_live_previews()
        GLib.timeout_add(400, self._watch_recording)

    def toggle_recording_pause(self):
        if self.state == 'recording':
            self.pause_recording()
        elif self.state == 'paused':
            self.resume_recording()

    def pause_recording(self):
        if self.state != 'recording' or self._resuming_recording:
            return
        started = float(self._record_segment_started_at or self.record_started_at)
        self._record_elapsed_base += max(0.0, time.monotonic() - started)
        self._stop_audio_output_follower()
        sc = self.screencopy_proc
        ff = self.ffmpeg_proc
        self.screencopy_proc = None
        self.ffmpeg_proc = None
        if sc and sc.poll() is None:
            try:
                sc.send_signal(signal.SIGINT)
            except OSError:
                pass
        done_ev = threading.Event()
        self._pause_done = done_ev
        self._pause_ok = True
        self._set_state('paused', 0)
        self._sync_live_previews()

        def finish_segment():
            ok = False
            try:
                if sc and sc.poll() is None:
                    try:
                        sc.wait(timeout=4)
                    except subprocess.TimeoutExpired:
                        sc.kill()
                        sc.wait()
                if ff and ff.poll() is None:
                    try:
                        ff.wait(timeout=30)
                    except subprocess.TimeoutExpired:
                        try:
                            ff.send_signal(signal.SIGINT)
                            ff.wait(timeout=15)
                        except (OSError, subprocess.TimeoutExpired):
                            ff.kill()
                            ff.wait()
                ok = bool(sc and sc.returncode == 0 and ff and ff.returncode == 0)
            except Exception:
                ok = False
            self._pause_ok = ok
            done_ev.set()

        threading.Thread(target=finish_segment, name='lumen-capture-pause', daemon=True).start()

    def _dismiss_resume_prompt(self):
        self._resume_prompt_mode = None
        layers = getattr(self.desktop, 'layers', None)
        dialogs = getattr(layers, 'dialogs', None) if layers is not None else None
        if dialogs is not None:
            dialogs.hide('captureResume')

    def _check_resume_inputs(self, spec: dict, *, skip_webcam_check: bool = False) -> dict:
        """Verify that the display, microphone, and webcam used by a paused recording are still connected."""
        missing_display = None
        missing_mic = None
        missing_webcam = None

        outputs = discover_outputs()
        out_name = spec.get('output_name')
        region = spec.get('region')
        if out_name:
            if not any(o.get('name') == out_name for o in outputs):
                missing_display = spec.get('output_label') or out_name
        elif region is not None:
            rx, ry, rw, rh = (int(v) for v in region)
            corners = ((rx, ry), (rx + rw - 1, ry), (rx, ry + rh - 1), (rx + rw - 1, ry + rh - 1))
            covered = any(
                all(o['x'] <= px < o['x'] + o['width'] and o['y'] <= py < o['y'] + o['height'] for px, py in corners)
                for o in outputs
            )
            if not covered:
                missing_display = spec.get('output_label') or 'Recorded display'

        mic_id = spec.get('mic_audio')
        if mic_id:
            audio = discover_audio_sources()
            mic_match = next(
                (m for m in (audio.get('mics') or []) if m.get('id') == mic_id and m.get('available', True)),
                None,
            )
            if mic_match is None:
                missing_mic = spec.get('mic_label') or mic_id

        if not skip_webcam_check and 'webcam' in self.inputs:
            cam_info = self.inputs.get('webcam')
            cam_dev = cam_info.get('device') if isinstance(cam_info, dict) else None
            if cam_dev and not str(cam_dev).startswith('testsrc2'):
                cams = discover_webcams()
                if not any(c.get('device') == cam_dev or c.get('id') == cam_dev for c in cams):
                    missing_webcam = spec.get('webcam_label') or cam_dev

        return {
            'missing_display': missing_display,
            'missing_mic': missing_mic,
            'missing_webcam': missing_webcam,
        }

    def _show_resume_recovery_dialog(self, missing: dict):
        clock = format_recording_elapsed(self._recording_elapsed_seconds())
        m_disp = missing.get('missing_display')
        m_mic = missing.get('missing_mic')
        m_cam = missing.get('missing_webcam')
        blocking = bool(m_disp or m_mic)

        if blocking:
            parts = []
            if m_disp:
                parts.append(f'display ({m_disp})')
            if m_mic:
                parts.append(f'microphone ({m_mic})')
            if m_cam:
                parts.append(f'webcam ({m_cam})')
            if len(parts) == 1:
                listed = f'The {parts[0]}'
                verb = 'is'
                pronoun = 'it'
            elif len(parts) == 2:
                listed = f'The {parts[0]} and {parts[1]}'
                verb = 'are'
                pronoun = 'them'
            else:
                listed = f'The {parts[0]}, {parts[1]}, and {parts[2]}'
                verb = 'are'
                pronoun = 'them'
            if len(parts) > 1:
                title = 'Recording devices disconnected'
            elif m_disp:
                title = 'Recorded display disconnected'
            else:
                title = 'Recording microphone disconnected'
            body = (
                f'{listed} {verb} no longer connected. Reconnect {pronoun} to continue '
                f'recording, or stop now to save the {clock} already recorded.'
            )
            self._resume_prompt_mode = 'blocking'
            primary, secondary, tertiary = 'Stop & Save', 'Keep Paused', None
        else:
            title = 'Recording webcam disconnected'
            body = (
                f'The webcam ({m_cam}) is no longer connected. Reconnect it to keep the '
                f'webcam inset, resume without it, or stop now to save the {clock} already recorded.'
            )
            self._resume_prompt_mode = 'webcam_only'
            primary, secondary, tertiary = 'Resume Without Cam', 'Keep Paused', 'Stop & Save'

        self.status_note = body
        layers = getattr(self.desktop, 'layers', None)
        dialogs = getattr(layers, 'dialogs', None) if layers is not None else None
        if dialogs is not None:
            dialogs.offer_capture_resume(
                title, body, primary=primary, secondary=secondary, tertiary=tertiary
            )

    def answer_resume_prompt(self, action: str):
        mode = self._resume_prompt_mode
        self._resume_prompt_mode = None
        if self.state != 'paused' or not mode:
            return
        if mode == 'blocking':
            if action == 'primary':
                self.stop_recording(interrupted=False)
            return
        if mode == 'webcam_only':
            if action == 'brief':
                self.stop_recording(interrupted=False)
            elif action == 'primary':
                self.inputs.pop('webcam', None)
                if self._record_spec is not None:
                    self._record_spec['webcam_device'] = None
                self.resume_recording(skip_webcam_check=True)

    def resume_recording(self, *, skip_webcam_check: bool = False):
        if self.state != 'paused' or self._resuming_recording or not self._record_spec or self.locked():
            return
        self._dismiss_resume_prompt()
        self._resuming_recording = True
        pause_ev = self._pause_done
        spec_snapshot = dict(self._record_spec)

        def wait_and_check():
            if pause_ev is not None:
                pause_ev.wait(timeout=35)
            missing = self._check_resume_inputs(spec_snapshot, skip_webcam_check=skip_webcam_check)
            GLib.idle_add(finish_resume, missing)

        def finish_resume(missing):
            self._resuming_recording = False
            if self.stopped or self.state != 'paused' or not self._record_spec:
                return False
            if self.locked():
                self.stop_recording()
                return False
            if not self._pause_ok:
                self.stop_recording(interrupted=True)
                return False
            if missing.get('missing_display') or missing.get('missing_mic') or missing.get('missing_webcam'):
                self._show_resume_recovery_dialog(missing)
                return False
            spec = self._record_spec
            out_path = spec['out_path']
            avail = free_disk_bytes(out_path.parent)
            if avail is not None and avail < MIN_RECORDING_CONTINUE_FREE_BYTES:
                self._low_disk_notice = (
                    f'Low disk space — stopped early and saved {out_path.name}.'
                )
                self.stop_recording(interrupted=False)
                return False
            seg_idx = len(self._record_segments)
            seg_path = out_path.with_name(f'.{out_path.stem}.part{seg_idx:03d}.mp4')
            if not self._start_recording_segment(spec, seg_path, append_log=True):
                self.stop_recording(interrupted=True)
                return False
            self._record_segments.append(seg_path)
            self._pause_done = None
            self._last_disk_check = time.monotonic()
            self._set_state('recording', 0)
            self._sync_live_previews()
            if self.recording_mic_muted and spec.get('mic_audio') and self.ffmpeg_proc:
                self._apply_recording_mic_mute(
                    self.ffmpeg_proc.pid, spec['mic_audio'], True, retries=8
                )
            GLib.timeout_add(400, self._watch_recording)
            return False

        threading.Thread(target=wait_and_check, name='lumen-capture-resume', daemon=True).start()

    def _stop_audio_output_follower(self):
        wake = getattr(self, '_audio_follow_wake', None)
        if wake is not None:
            wake.set()
        proc = getattr(self, 'audio_follow_proc', None)
        self.audio_follow_proc = None
        if proc:
            try:
                if proc.poll() is None:
                    proc.kill()
                if proc.stdout:
                    proc.stdout.close()
            except OSError:
                pass
            try:
                proc.wait(timeout=1)
            except (OSError, subprocess.TimeoutExpired):
                pass

    def _start_audio_output_follower(self, ff_proc):
        self._stop_audio_output_follower()
        if ff_proc is None or not shutil.which('pactl'):
            return
        env = dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1')
        try:
            sub = subprocess.Popen(
                ['pactl', 'subscribe'],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                bufsize=1,
                env=env,
            )
        except OSError:
            return
        self.audio_follow_proc = sub
        wake_ev = threading.Event()
        self._audio_follow_wake = wake_ev
        ff_pid = ff_proc.pid

        def debounced_worker():
            while self.audio_follow_proc is sub and ff_proc.poll() is None:
                if not wake_ev.wait():
                    break
                time.sleep(0.12)
                wake_ev.clear()
                if self.audio_follow_proc is not sub or ff_proc.poll() is not None:
                    break
                sync_recording_monitor_output(ff_pid, env=env)

        def reader():
            try:
                assert sub.stdout is not None
                for line in sub.stdout:
                    if self.audio_follow_proc is not sub or ff_proc.poll() is not None:
                        break
                    if 'on server' in line or 'on source-output' in line or 'on sink' in line:
                        wake_ev.set()
            except (OSError, ValueError):
                pass
            finally:
                wake_ev.set()
                try:
                    if sub.poll() is None:
                        sub.kill()
                    if sub.stdout:
                        sub.stdout.close()
                    sub.wait(timeout=1)
                except (OSError, subprocess.TimeoutExpired):
                    pass

        threading.Thread(target=debounced_worker, name='lumen-capture-audio-sync', daemon=True).start()
        threading.Thread(target=reader, name='lumen-capture-audio-follow', daemon=True).start()

    def _watch_recording(self):
        if self.state != 'recording':
            return False
        if self.locked():
            self.stop_recording()
            return False
        if self.ffmpeg_proc and self.ffmpeg_proc.poll() is not None:
            self.stop_recording(interrupted=True)
            return False
        if self.screencopy_proc and self.screencopy_proc.poll() is not None:
            self.stop_recording(interrupted=True)
            return False
        now = time.monotonic()
        if self.active_record_path and (now - self._last_disk_check) >= 5.0:
            self._last_disk_check = now
            avail = free_disk_bytes(self.active_record_path.parent)
            if avail is not None and avail < MIN_RECORDING_CONTINUE_FREE_BYTES:
                self._low_disk_notice = (
                    f'Low disk space — stopped early and saved {self.active_record_path.name}.'
                )
                self.stop_recording(interrupted=False)
                return False
        return True

    def _leave_recording(self):
        """The session ends now. ffmpeg writes the end of the file on its own once the pictures stop."""
        self._stop_audio_output_follower()
        sc = self.screencopy_proc
        self.screencopy_proc = self.ffmpeg_proc = None
        if sc and sc.poll() is None:
            try:
                sc.send_signal(signal.SIGINT)
            except OSError:
                pass
        # There is no time to join the parts of a paused recording. Joining stops
        # with the shell, so give them names a person can find.
        segments, out_path = self._finishing or (self._record_segments, self.active_record_path)
        self._finishing = None
        self._record_segments = []
        if out_path and len(segments) > 1:
            reveal_recording_segments(segments, out_path)
            for leftover in joining_files(out_path):
                leftover.unlink(missing_ok=True)

    def save_recording_then(self, ready, seconds=10):
        """Stop and save a recording before the computer restarts, but never wait for good."""
        self.stop_recording()
        deadline = time.monotonic() + seconds

        def check():
            if self._finishing and not self.stopped and time.monotonic() < deadline:
                return True
            self._leave_recording()
            ready()
            return False

        if check():
            GLib.timeout_add(100, check)

    def stop_recording(self, interrupted=False):
        if 'LUMEN_SESSION_TEST' in os.environ:
            print(f'Capture stop_recording called (state={self.state})', flush=True)
        if self.state not in ('recording', 'paused'):
            return
        self._dismiss_resume_prompt()
        was_paused = (self.state == 'paused')
        self._stop_audio_output_follower()
        sc = self.screencopy_proc
        ff = self.ffmpeg_proc
        self.screencopy_proc = None
        self.ffmpeg_proc = None
        pause_ev = self._pause_done if was_paused else None
        if not was_paused:
            if sc and sc.poll() is None:
                try:
                    sc.send_signal(signal.SIGINT)
                except OSError:
                    pass
            else:
                interrupted = True
        out_path = self.active_record_path
        segments = list(self._record_segments) if self._record_segments else ([out_path] if out_path else [])
        self.active_record_path = None
        self._finishing = segments, out_path
        self._record_spec = None
        self._record_segments = []
        self._record_elapsed_base = 0.0
        self._record_segment_started_at = 0.0
        self._pause_done = None
        self._resuming_recording = False
        self._set_state('saving')
        self._sync_live_previews()

        def finalize():
            saved, note = None, ''
            try:
                if was_paused:
                    if pause_ev is not None:
                        pause_ev.wait(timeout=35)
                    seg_ok = (not interrupted) and bool(self._pause_ok)
                else:
                    if sc and sc.poll() is None:
                        try:
                            sc.wait(timeout=4)
                        except subprocess.TimeoutExpired:
                            sc.kill()
                            sc.wait()
                    if ff and ff.poll() is None:
                        try:
                            # Multi-hour Hybrid MP4 recordings can write a multi-MB trailing moov
                            # index and flush page-cache buffers; allow generous EOF finalization.
                            ff.wait(timeout=30)
                        except subprocess.TimeoutExpired:
                            try:
                                ff.send_signal(signal.SIGINT)
                                ff.wait(timeout=15)
                            except (OSError, subprocess.TimeoutExpired):
                                ff.kill()
                                ff.wait()
                    seg_ok = bool(not interrupted and ff and ff.returncode == 0 and sc and sc.returncode == 0)
                if seg_ok and out_path:
                    if len(segments) <= 1:
                        if usable_recording(out_path):
                            saved = out_path
                    elif concat_recording_segments(segments, out_path):
                        saved = out_path
                    elif parts := reveal_recording_segments(segments, out_path):
                        saved = parts[0]
                        note = f'in {len(parts)} parts, which could not be joined'
                elif out_path and segments:
                    # If a later resumed segment was interrupted, salvage earlier completed
                    # segments cleanly into out_path and drop any empty trailing fragment.
                    valid_segs = [s for s in segments if usable_recording(s)]
                    for s in segments:
                        if s not in valid_segs and s != out_path:
                            s.unlink(missing_ok=True)
                    note = 'interrupted — saved completed portion'
                    if valid_segs and concat_recording_segments(valid_segs, out_path):
                        saved = out_path
                    elif parts := reveal_recording_segments(valid_segs, out_path):
                        saved = parts[0]
            except Exception as exc:
                print('Could not finish the recording:', exc, file=sys.stderr, flush=True)
                saved = None
            GLib.idle_add(done, saved, note)

        def done(saved, note):
            self._finishing = None
            if saved:
                self._saved(saved, detail=note)
            else:
                self._low_disk_notice = ''
                self._failed('Recording incomplete. Check the save folder for a recoverable file.')
            return False

        # Finalize on a dedicated thread so queued pactl / clipboard tasks on self.pool
        # can never delay stopping or saving a multi-hour recording.
        threading.Thread(target=finalize, name='lumen-capture-finalize', daemon=True).start()

    def shutdown(self):
        self.demo.revoke()
        self.stopped = True
        self._scroll_abort_event.set()
        self._scroll_stop_event.set()
        if self.lock_monitor:
            self.lock_monitor.cancel()
        if self.cli:
            self.cli.shutdown()
            self.cli = None
        if self.pending_timer:
            GLib.source_remove(self.pending_timer)
        if self.countdown_timer:
            GLib.source_remove(self.countdown_timer)
            self.countdown_timer = 0
        if self.overlay is not None:
            self.overlay._finish(None)
        self._dismiss_resume_prompt()
        self._leave_recording()
        self._starting_capture = False
        self._stop_mic_monitor()
        if self.webcam_stage is not None:
            self.webcam_stage.stop()
            self.webcam_stage = None
        self._clear_inspect_state(publish=False)
        self.close_dialog()
