# SPDX-License-Identifier: GPL-2.0-or-later
"""Screenshot and screencast service bridge, panel indicator and overlays."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import json
import math
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import threading
import time
import media

try:
    import gi
    gi.require_version('Gtk', '3.0')
    gi.require_version('Gdk', '3.0')
    gi.require_version('GtkLayerShell', '0.1')
    from gi.repository import Gtk, Gdk, Gio, GLib, GtkLayerShell as Layer
except (ImportError, ValueError):  # pragma: no cover - headless unit env without GTK
    Gtk = Gdk = Gio = GLib = Layer = None

try:
    import cairo
except ImportError:  # pragma: no cover
    cairo = None

VALID_MODES = ('selection', 'window', 'screen')
VALID_KINDS = ('screenshot', 'recording')
VALID_DELAYS = (0, 3, 5, 10)
CONFIG_FILE = Path.home() / '.config/lumenstep-capture.json'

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
    while candidate.exists():
        candidate = directory / f'{prefix} {stamp} ({index}){ext}'
        index += 1
    return candidate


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


def discover_audio_sources() -> dict:
    """Query PulseAudio/PipeWire default monitor (device audio) and microphone."""
    info = {
        'device_id': None, 'device_label': '',
        'mic_id': None, 'mic_label': '',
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

    def is_monitor(src):
        name = str(src.get('name') or '')
        return (
            name.endswith('.monitor')
            or (src.get('properties') or {}).get('device.class') == 'monitor'
            or src.get('monitor_of_sink') not in (None, 'n/a', 4294967295)
        )

    monitors = [s for s in sources if is_monitor(s)]
    mics = [s for s in sources if not is_monitor(s)]

    preferred_mon = next((s for s in monitors if s.get('name') == default_sink + '.monitor'), None)
    if not preferred_mon and monitors:
        preferred_mon = monitors[0]
    if preferred_mon:
        info['device_id'] = preferred_mon.get('name')
        info['device_label'] = preferred_mon.get('description') or preferred_mon.get('name') or ''

    preferred_mic = next((s for s in mics if s.get('name') == default_source), None)
    if not preferred_mic and mics:
        preferred_mic = mics[0]
    if preferred_mic:
        info['mic_id'] = preferred_mic.get('name')
        info['mic_label'] = preferred_mic.get('description') or preferred_mic.get('name') or ''

    return info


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


def build_screencopy_command(
    helper_path: str | Path,
    *,
    pointer: bool,
    fps: int = 30,
    region: tuple[int, int, int, int] | None = None,
    output_name: str | None = None,
    probe: bool = False,
) -> list[str]:
    cmd = [str(helper_path), '--cursor', '1' if pointer else '0', '--fps', str(int(fps))]
    if output_name:
        cmd.extend(['--output', output_name])
    if region is not None:
        x, y, w, h = (int(v) for v in region)
        cmd.extend(['--region', f'{x},{y},{w},{h}'])
    if probe:
        cmd.append('--probe')
    return cmd


def build_ffmpeg_command(
    output_path: str | Path,
    *,
    width: int,
    height: int,
    pixfmt: str = 'bgr0',
    fps: int = 30,
    device_audio: str | None = None,
    mic_audio: str | None = None,
    webcam_device: str | None = None,
    hybrid_flags: str = '+hybrid_fragmented',
    ffmpeg_bin: str = 'ffmpeg',
) -> list[str]:
    """Build an FFmpeg command producing a crash-safe Hybrid MP4 from raw screencopy stdin."""
    cmd = [
        ffmpeg_bin, '-hide_banner', '-loglevel', 'warning', '-y',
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
                '-f', 'v4l2',
                '-video_size', '640x480', '-i', webcam_device,
            ])

    audio_indices = []
    if device_audio:
        audio_indices.append(next_idx)
        next_idx += 1
        cmd.extend(['-f', 'pulse', '-i', device_audio])
    if mic_audio:
        audio_indices.append(next_idx)
        next_idx += 1
        cmd.extend(['-f', 'pulse', '-i', mic_audio])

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
    if len(audio_indices) == 2:
        a0, a1 = audio_indices
        filters.append(
            f'[{a0}:a][{a1}:a]amix=inputs=2:duration=longest:dropout_transition=0[aout]'
        )
        audio_map = '[aout]'
    elif len(audio_indices) == 1:
        audio_map = f'{audio_indices[0]}:a'

    cmd.extend(['-filter_complex', ';'.join(filters)])
    cmd.extend(['-map', video_map])
    if audio_map is not None:
        cmd.extend(['-map', audio_map])

    cmd.extend([
        '-c:v', 'libx264',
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

    if webcam_idx is not None or audio_indices:
        # Stop muxing cleanly as soon as the screen video stream (pipe:0) ends.
        cmd.append('-shortest')

    cmd.extend([
        '-movflags', hybrid_flags,
        '-frag_duration', '1000000',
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


def send_notification(title: str, body: str, icon_name: str = 'camera-photo-symbolic') -> None:
    if Gio is None or GLib is None:
        return
    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        bus.call(
            'org.freedesktop.Notifications',
            '/org/freedesktop/Notifications',
            'org.freedesktop.Notifications',
            'Notify',
            GLib.Variant('(susssasa{sv}i)', (
                'LumenStep Capture', 0, icon_name, title, body, [], {}, 4500
            )),
            None,
            Gio.DBusCallFlags.NO_AUTO_START,
            1000,
            None,
            None,
        )
    except (GLib.Error, OSError):
        pass


def load_preferences(personal: bool, path: Path = CONFIG_FILE) -> dict:
    defaults = {
        'mode': 'screen',
        'kind': 'screenshot',
        'pointer': True,
        'clipboard': True,
        'deviceAudio': False,
        'micAudio': False,
        'webcam': False,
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
    for key in ('pointer', 'clipboard', 'deviceAudio', 'micAudio', 'webcam'):
        if isinstance(data.get(key), bool):
            defaults[key] = data[key]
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
        payload = {
            'mode': prefs['mode'],
            'kind': prefs['kind'],
            'pointer': bool(prefs['pointer']),
            'clipboard': bool(prefs['clipboard']),
            'deviceAudio': bool(prefs['deviceAudio']),
            'micAudio': bool(prefs['micAudio']),
            'webcam': bool(prefs['webcam']),
            'delay': int(prefs['delay']),
            'picturesDir': str(prefs['picturesDir']),
            'videosDir': str(prefs['videosDir']),
        }
        path.write_text(json.dumps(payload, indent=2) + '\n', encoding='utf-8')
    except OSError:
        pass


class CaptureOverlay:
    """Fullscreen Wayland layer-shell overlay across all monitors for area and window picking."""

    def __init__(self, mode: str, windows: list[dict], on_done, outputs: list[dict] | None = None):
        self.mode = mode  # 'selection' or 'window'
        self.windows = windows
        self.outputs = list(outputs or [])
        self.on_done = on_done
        self.finished = False
        self.dragging = False
        self.start = (0.0, 0.0)
        self.current = (0.0, 0.0)
        self.hovered_window = None
        self.surfaces: list[dict] = []
        self._display = Gdk.Display.get_default() if Gdk is not None else None
        self._display_signals: list[int] = []

        monitors = []
        if self._display is not None:
            monitors = [self._display.get_monitor(i) for i in range(self._display.get_n_monitors())]
            self._display_signals.append(self._display.connect('monitor-added', self._on_monitor_added))
            self._display_signals.append(self._display.connect('monitor-removed', self._on_monitor_removed))

        if monitors:
            for idx, monitor in enumerate(monitors):
                self._add_surface(monitor, exclusive=(idx == 0))
        else:
            self._add_surface(None, exclusive=True)

    @property
    def win(self):
        return self.surfaces[0]['win'] if self.surfaces else None

    def _add_surface(self, monitor, *, exclusive: bool):
        win = Gtk.Window()
        Layer.init_for_window(win)
        Layer.set_namespace(win, 'lumenstep-capture-overlay')
        if monitor is not None:
            Layer.set_monitor(win, monitor)
        Layer.set_layer(win, Layer.Layer.OVERLAY)
        Layer.set_exclusive_zone(win, -1)
        # Only one layer surface may hold exclusive keyboard focus in labwc;
        # giving EXCLUSIVE to multiple surfaces causes focus oscillation.
        Layer.set_keyboard_mode(
            win,
            Layer.KeyboardMode.EXCLUSIVE if exclusive else Layer.KeyboardMode.NONE,
        )
        for edge in (Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT):
            Layer.set_anchor(win, edge, True)
        win.set_app_paintable(True)
        visual = win.get_screen().get_rgba_visual()
        if visual:
            win.set_visual(visual)

        win.add_events(
            Gdk.EventMask.BUTTON_PRESS_MASK
            | Gdk.EventMask.BUTTON_RELEASE_MASK
            | Gdk.EventMask.POINTER_MOTION_MASK
            | Gdk.EventMask.ENTER_NOTIFY_MASK
            | Gdk.EventMask.KEY_PRESS_MASK
        )
        win.connect('draw', self._draw, monitor)
        win.connect('button-press-event', self._press, monitor)
        win.connect('motion-notify-event', self._motion, monitor)
        win.connect('enter-notify-event', self._motion, monitor)
        win.connect('button-release-event', self._release, monitor)
        win.connect('key-press-event', self._key)
        win.connect('realize', self._realize)
        win.show_all()
        self.surfaces.append({'win': win, 'monitor': monitor, 'exclusive': exclusive})

    def _on_monitor_added(self, _display, monitor):
        if self.finished:
            return
        if any(s['monitor'] == monitor for s in self.surfaces):
            return
        has_exclusive = any(s['exclusive'] for s in self.surfaces)
        self._add_surface(monitor, exclusive=not has_exclusive)

    def _on_monitor_removed(self, _display, monitor):
        if self.finished:
            return
        removed = [s for s in self.surfaces if s['monitor'] == monitor]
        if not removed:
            return
        was_exclusive = any(s['exclusive'] for s in removed)
        self.surfaces = [s for s in self.surfaces if s['monitor'] != monitor]
        for entry in removed:
            entry['win'].hide()
            entry['win'].destroy()
        if was_exclusive and self.surfaces:
            self.surfaces[0]['exclusive'] = True
            Layer.set_keyboard_mode(self.surfaces[0]['win'], Layer.KeyboardMode.EXCLUSIVE)

    def _monitor_geometry(self, monitor, widget=None) -> tuple[int, int, int, int]:
        if monitor is not None:
            geo = monitor.get_geometry()
            return (int(geo.x), int(geo.y), int(geo.width), int(geo.height))
        width = widget.get_allocated_width() if widget is not None else 0
        height = widget.get_allocated_height() if widget is not None else 0
        return (0, 0, width, height)

    def _event_global(self, monitor, event) -> tuple[float, float]:
        mx, my, _, _ = self._monitor_geometry(monitor)
        return (mx + float(event.x), my + float(event.y))

    def _output_bounds(self) -> list[dict]:
        bounds = []
        for entry in self.surfaces:
            mon = entry['monitor']
            if mon is not None:
                mx, my, mw, mh = self._monitor_geometry(mon)
                if mw > 0 and mh > 0:
                    bounds.append({'x': mx, 'y': my, 'width': mw, 'height': mh})
        return bounds or self.outputs

    def _queue_draw_all(self):
        for entry in self.surfaces:
            entry['win'].queue_draw()

    def _realize(self, widget):
        cursor_name = 'crosshair' if self.mode == 'selection' else 'pointer'
        try:
            cursor = Gdk.Cursor.new_from_name(widget.get_display(), cursor_name)
            if cursor and widget.get_window():
                widget.get_window().set_cursor(cursor)
        except Exception:
            pass

    def _finish(self, result):
        if self.finished:
            return
        self.finished = True
        if self._display is not None:
            for sig in self._display_signals:
                self._display.disconnect(sig)
            self._display_signals.clear()
        windows = [entry['win'] for entry in self.surfaces]
        self.surfaces.clear()
        for win in windows:
            win.hide()

        def cleanup():
            for win in windows:
                win.destroy()
            self.on_done(result)
            return False

        GLib.idle_add(cleanup)

    def _key(self, _widget, event):
        if event.keyval == Gdk.KEY_Escape:
            self._finish(None)
            return True
        if self.mode == 'window' and event.keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter) and self.hovered_window:
            self._finish(self.hovered_window)
            return True
        return False

    def _press(self, _widget, event, monitor):
        if event.button == 3:
            self._finish(None)
            return True
        if event.button != 1:
            return False
        gx, gy = self._event_global(monitor, event)
        if self.mode == 'window':
            self.hovered_window = window_at_point(self.windows, gx, gy)
            self.dragging = True
            self._queue_draw_all()
            return True
        self.dragging = True
        self.start = (gx, gy)
        self.current = (gx, gy)
        self._queue_draw_all()
        return True

    def _motion(self, _widget, event, monitor):
        gx, gy = self._event_global(monitor, event)
        if self.mode == 'window':
            hit = window_at_point(self.windows, gx, gy)
            if hit != self.hovered_window:
                self.hovered_window = hit
                self._queue_draw_all()
        elif self.dragging:
            self.current = (gx, gy)
            self._queue_draw_all()
        return True

    def _release(self, _widget, event, monitor):
        if not self.dragging or event.button != 1:
            return False
        self.dragging = False
        gx, gy = self._event_global(monitor, event)
        if self.mode == 'window':
            hit = window_at_point(self.windows, gx, gy) or self.hovered_window
            self._finish(hit)
            return True
        self.current = (gx, gy)
        region = region_from_points(self.start, self.current, self._output_bounds())
        if region[2] >= 8 and region[3] >= 8:
            self._finish(region)
        else:
            self._queue_draw_all()
        return True

    def _draw_pill(self, ctx, text: str, cx: float, cy: float, max_w: float, max_h: float):
        ctx.select_font_face('Inter', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
        ctx.set_font_size(13)
        ext = ctx.text_extents(text)
        pw = ext.width + 24
        ph = 30
        px = max(12.0, min(max_w - pw - 12.0, cx - pw / 2)) if max_w > pw + 24 else 12.0
        py = max(12.0, min(max_h - ph - 12.0, cy - ph / 2)) if max_h > ph + 24 else 12.0
        r = 15
        ctx.new_sub_path()
        ctx.arc(px + pw - r, py + r, r, -math.pi / 2, 0)
        ctx.arc(px + pw - r, py + ph - r, r, 0, math.pi / 2)
        ctx.arc(px + r, py + ph - r, r, math.pi / 2, math.pi)
        ctx.arc(px + r, py + r, r, math.pi, 3 * math.pi / 2)
        ctx.close_path()
        ctx.set_source_rgba(0.08, 0.11, 0.20, 0.88)
        ctx.fill_preserve()
        ctx.set_source_rgba(1, 1, 1, 0.25)
        ctx.set_line_width(1)
        ctx.stroke()
        ctx.set_source_rgba(1, 1, 1, 0.96)
        ctx.move_to(px + 12, py + 20)
        ctx.show_text(text)

    def _owns_pill(self, rect: tuple[float, float, float, float], monitor, width: int, height: int) -> bool:
        if len(self.surfaces) <= 1:
            return True
        gx, gy, gw, gh = rect
        cx, cy = gx + gw / 2.0, gy + gh / 2.0
        mx, my, _, _ = self._monitor_geometry(monitor)
        if mx <= cx < mx + width and my <= cy < my + height:
            return True
        # If the global center lies in dead space between outputs, let the first
        # intersecting monitor surface draw the pill once.
        for entry in self.surfaces:
            ex, ey, ew, eh = self._monitor_geometry(entry['monitor'], entry['win'])
            if ex <= cx < ex + ew and ey <= cy < ey + eh:
                return False
        for entry in self.surfaces:
            ex, ey, ew, eh = self._monitor_geometry(entry['monitor'], entry['win'])
            if rect_intersects(rect, (ex, ey, ew, eh)):
                return entry['monitor'] == monitor
        return False

    def _draw(self, widget, ctx, monitor):
        width = widget.get_allocated_width()
        height = widget.get_allocated_height()
        mx, my, _, _ = self._monitor_geometry(monitor, widget)
        ctx.set_operator(cairo.OPERATOR_SOURCE)
        ctx.set_source_rgba(0.05, 0.08, 0.16, 0.44)
        ctx.paint()

        rect = None
        pill = None
        if self.mode == 'selection' and self.dragging:
            gx = min(self.start[0], self.current[0])
            gy = min(self.start[1], self.current[1])
            gw = abs(self.current[0] - self.start[0])
            gh = abs(self.current[1] - self.start[1])
            if gw >= 2 and gh >= 2:
                rect = (gx, gy, gw, gh)
                pill = f'{int(round(gw))} × {int(round(gh))}'
        elif self.mode == 'window' and self.hovered_window:
            w = self.hovered_window
            rect = (w['x'], w['y'], w['width'], w['height'])
            pill = f"{w['label']}  ·  {w['width']} × {w['height']}"

        if rect and rect_intersects(rect, (mx, my, width, height)):
            gx, gy, gw, gh = rect
            x = gx - mx
            y = gy - my
            w = gw
            h = gh
            ctx.set_operator(cairo.OPERATOR_CLEAR)
            ctx.rectangle(x, y, w, h)
            ctx.fill()
            ctx.set_operator(cairo.OPERATOR_OVER)
            # Crisp white + Lumen blue highlight frame
            ctx.set_source_rgba(0.24, 0.56, 0.98, 0.95)
            ctx.set_line_width(2.5)
            ctx.rectangle(x + 1, y + 1, max(1, w - 2), max(1, h - 2))
            ctx.stroke()
            ctx.set_source_rgba(1, 1, 1, 0.92)
            ctx.set_line_width(1.2)
            ctx.rectangle(x + 3, y + 3, max(1, w - 6), max(1, h - 6))
            ctx.stroke()
            # Corner handles in selection mode
            if self.mode == 'selection' and w >= 24 and h >= 24:
                ctx.set_source_rgba(1, 1, 1, 0.96)
                for hx in (x, x + w):
                    for hy in (y, y + h):
                        ctx.arc(hx, hy, 4.5, 0, math.tau)
                        ctx.fill()
            if pill and self._owns_pill(rect, monitor, width, height):
                vy = max(0.0, y)
                cy = vy - 22 if vy >= 96 else vy + 24
                if cy > height - 24:
                    cy = vy + 24
                self._draw_pill(ctx, pill, x + w / 2.0, cy, width, height)

        ctx.set_operator(cairo.OPERATOR_OVER)
        hint = (
            'Drag to select an area  ·  Esc to cancel'
            if self.mode == 'selection'
            else 'Click a window to capture  ·  Esc to cancel'
        )
        self._draw_pill(ctx, hint, width / 2, 54, width, height)
        return True


def draw_tray_icon(ctx, width: int, height: int, state: str, countdown: int = 0, pulse: bool = False):
    """Draw the crisp monochrome idle icon, countdown badge, or red recording icon."""
    if cairo is None:
        return
    cx, cy = width / 2.0, height / 2.0
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)

    if state == 'countdown':
        r = min(width, height) * 0.44
        ctx.set_source_rgba(0.92, 0.22, 0.22, 1.0)
        ctx.arc(cx, cy, r, 0, math.tau)
        ctx.fill()
        label = str(max(1, int(countdown)))
        ctx.select_font_face('Inter', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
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
    # Lens circle
    ctx.new_sub_path()
    ctx.arc(ox + 9.0, oy + 10.2, 2.8, 0, math.tau)
    ctx.stroke()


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

        self.prefs = load_preferences(self.personal)
        self.state = 'idle'  # idle | countdown | capturing | recording
        self.countdown_left = 0
        self.countdown_timer = 0
        self.pulse_timer = 0
        self.pulse_phase = False
        self.record_started_at = 0.0

        self.selected_region: tuple[int, int, int, int] | None = None
        self.selected_window: dict | None = None
        self.selected_output: str | None = None
        self.windows: list[dict] = []
        self.outputs: list[dict] = []
        self.audio = {'device_id': None, 'device_label': '', 'mic_id': None, 'mic_label': ''}
        self.webcams: list[dict] = []
        self.status_note = ''
        self.last_saved = ''

        self.process = None
        self.channel = None
        self.overlay = None
        self.screencopy_proc = None
        self.ffmpeg_proc = None
        self.active_record_path: Path | None = None
        self.pool = ThreadPoolExecutor(max_workers=1)

        # Panel indicator near the clock alongside Sound/Network/Tray
        self.indicators = []

        # Monitor Print Screen trigger file (works in installed, preview, and nested sessions)
        self.trigger_file = self.out / 'show-capture'
        self.trigger_monitor = None
        try:
            self.trigger_monitor = Gio.File.new_for_path(str(self.trigger_file)).monitor_file(
                Gio.FileMonitorFlags.NONE, None
            )
            self.trigger_monitor.connect('changed', self._check_trigger_file)
        except GLib.Error:
            pass
        GLib.timeout_add(300, self._poll_trigger_file)

    def _helper_binary(self) -> Path:
        candidates = [
            self.root / 'opt/lumen/lumen-screencopy',
            Path('/opt/lumen/lumen-screencopy'),
        ]
        for path in candidates:
            if path.is_file() and os.access(path, os.X_OK):
                return path
        return candidates[0]

    def _shutter_wav(self) -> Path:
        for path in (
            self.root / 'desktop/shutter.wav',
            self.root / 'opt/lumen/shutter.wav',
            Path('/opt/lumen/shutter.wav'),
            Path('/desktop/shutter.wav'),
            Path(__file__).with_name('shutter.wav'),
        ):
            if path.is_file():
                return path
        target = self.runtime / 'lumen-shutter.wav'
        try:
            import shutter
            shutter.synthesize_shutter(target)
        except Exception:
            pass
        return target

    def _check_trigger_file(self, *_):
        if self.trigger_file.exists():
            self.trigger_file.unlink(missing_ok=True)
            self.on_trigger()

    def _poll_trigger_file(self):
        self._check_trigger_file()
        return True

    def attach(self, bar):
        button = Gtk.Button()
        button.set_name('capture-indicator')
        button.get_style_context().add_class('indicator')
        button.get_accessible().set_name('Screenshot & Recording')
        icon_image = Gtk.Image()
        button.add(icon_image)
        button.connect('clicked', lambda *_: self.on_trigger())
        bar.pack_end(button, False, False, 0)
        self.indicators.append(button)
        button.connect('destroy', lambda b: self.indicators.remove(b))
        button.connect('notify::scale-factor', lambda b, _: self._render_icon(b))
        self._update_indicator_tooltip()

    def _render_indicator_icon(self):
        for button in self.indicators:
            self._render_icon(button)

    def _render_icon(self, button):
        if cairo is None:
            return
        scale = max(1, button.get_scale_factor())
        size = 22
        surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, size * scale, size * scale)
        surf.set_device_scale(scale, scale)
        ctx = cairo.Context(surf)
        draw_tray_icon(ctx, size, size, self.state, self.countdown_left, self.pulse_phase)
        button.get_child().set_from_surface(surf)

    def _update_indicator_tooltip(self):
        for button in self.indicators:
            self._update_button(button)
        layers = getattr(self.desktop, "layers", None)
        if layers:
            layers.panel.changed()

    def _update_button(self, button):
        ctx = button.get_style_context()
        if self.state == 'recording':
            ctx.add_class('recording')
            elapsed = max(0, int(time.monotonic() - self.record_started_at))
            mm, ss = divmod(elapsed, 60)
            button.set_tooltip_text(f'Recording {mm}:{ss:02d} — Click to stop')
        elif self.state == 'countdown':
            ctx.add_class('recording')
            button.set_tooltip_text(f'Capturing in {self.countdown_left}s — Click to cancel')
        elif self.state == 'capturing':
            ctx.add_class('recording')
            button.set_tooltip_text('Capturing screenshot…')
        else:
            ctx.remove_class('recording')
            button.set_tooltip_text('Screenshot & Screen Recording (Print Screen)')
        self._render_icon(button)

    def _set_state(self, state: str, countdown: int = 0):
        self.state = state
        if alerts := getattr(self.desktop, 'notifications', None):
            alerts.poll()
        self.countdown_left = countdown
        if 'LUMEN_SESSION_TEST' in os.environ:
            print(f'Capture state -> {state} {countdown}', flush=True)
        if self.pulse_timer:
            GLib.source_remove(self.pulse_timer)
            self.pulse_timer = 0
        if state == 'recording':
            self.record_started_at = time.monotonic()
            self.pulse_phase = False
            self.pulse_timer = GLib.timeout_add(700, self._pulse_tick)
        self._update_indicator_tooltip()
        # Publish lightweight state file for diagnostics/tests
        try:
            (self.runtime / 'lumen-capture-state').write_text(
                f'{state} {countdown}\n', encoding='utf-8'
            )
        except OSError:
            pass

    def _pulse_tick(self):
        if self.state != 'recording':
            self.pulse_timer = 0
            return False
        self.pulse_phase = not self.pulse_phase
        self._update_indicator_tooltip()
        return True

    def on_trigger(self):
        """Handle app tray icon press or Print Screen key press."""
        if self.state == 'recording':
            self.stop_recording()
            return
        if self.state == 'countdown':
            self.cancel_countdown()
            return
        if self.state == 'capturing':
            return
        if self.overlay is not None:
            self.overlay._finish(None)
            return
        self.show_dialog()

    def cancel_countdown(self):
        if self.countdown_timer:
            GLib.source_remove(self.countdown_timer)
            self.countdown_timer = 0
        self._set_state('idle', 0)
        self.status_note = 'Capture cancelled.'
        self.publish()

    def _refresh_environment(self):
        self.windows = parse_windows_snapshot(self.runtime / 'lumen-windows')
        self.outputs = discover_outputs()
        self.audio = discover_audio_sources()
        self.webcams = discover_webcams()
        if self.selected_window:
            self.selected_window = match_window(self.windows, self.selected_window)
        if self.selected_output and not any(o['name'] == self.selected_output for o in self.outputs):
            self.selected_output = None

    def show_dialog(self):
        self._refresh_environment()
        if self.channel and self.process and self.process.poll() is None:
            self.publish()
            subprocess.Popen(['wlrctl', 'toplevel', 'focus', 'app_id:LumenCapture'])
            return
        if self.channel:
            self._closed(self.channel)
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

    def close_dialog(self):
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
            self.channel = None
            if self.process:
                self.process.poll()

    def _active_webcam(self) -> dict | None:
        preferred = None
        settings_obj = getattr(self.desktop, 'settings', None)
        if settings_obj is not None:
            preferred = getattr(settings_obj, 'selected_webcam', None)
        if preferred is None:
            preferred = media.load_selected_webcam(self.personal)
        return media.select_preferred_webcam(self.webcams, preferred)

    def _snapshot(self) -> dict:
        win_index = -1
        if self.selected_window:
            for i, w in enumerate(self.windows):
                if w == self.selected_window:
                    win_index = i
                    break
        out_names = ['All displays'] + [o['label'] for o in self.outputs]
        out_index = 0
        if self.selected_output:
            for i, o in enumerate(self.outputs, 1):
                if o['name'] == self.selected_output:
                    out_index = i
                    break
        region_text = ''
        if self.selected_region:
            rx, ry, rw, rh = self.selected_region
            region_text = f'{rw} × {rh} at ({rx}, {ry})'
        active_cam = self._active_webcam()
        return {
            'mode': self.prefs['mode'],
            'kind': self.prefs['kind'],
            'pointer': bool(self.prefs['pointer']),
            'clipboard': bool(self.prefs['clipboard']),
            'clipboardAvailable': bool(shutil.which('wl-copy')),
            'deviceAudio': bool(self.prefs['deviceAudio']),
            'micAudio': bool(self.prefs['micAudio']),
            'webcam': bool(self.prefs['webcam']),
            'delay': int(self.prefs['delay']),
            'picturesDir': self.prefs['picturesDir'],
            'videosDir': self.prefs['videosDir'],
            'regionText': region_text,
            'hasRegion': self.selected_region is not None,
            'windows': [w['label'] for w in self.windows],
            'windowIndex': win_index,
            'outputs': out_names,
            'outputIndex': out_index,
            'deviceAudioAvailable': bool(self.audio['device_id']),
            'deviceAudioLabel': self.audio['device_label'] or 'No audio output detected',
            'micAudioAvailable': bool(self.audio['mic_id']),
            'micAudioLabel': self.audio['mic_label'] or 'No microphone detected',
            'webcamAvailable': bool(active_cam),
            'webcamLabel': active_cam['name'] if active_cam else 'No webcam detected',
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
        self.status_note = ''
        if key == 'mode' and value in VALID_MODES:
            self.prefs['mode'] = value
            save_preferences(self.personal, self.prefs)
        elif key == 'kind' and value in VALID_KINDS:
            self.prefs['kind'] = value
            save_preferences(self.personal, self.prefs)
        elif key in ('pointer', 'clipboard', 'deviceAudio', 'micAudio', 'webcam'):
            self.prefs[key] = bool(value)
            save_preferences(self.personal, self.prefs)
        elif key == 'delay' and value in VALID_DELAYS:
            self.prefs['delay'] = int(value)
            save_preferences(self.personal, self.prefs)
        elif key == 'windowIndex' and isinstance(value, int):
            if 0 <= value < len(self.windows):
                self.selected_window = self.windows[value]
        elif key == 'outputIndex' and isinstance(value, int):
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
        self.publish()

    def _start_interactive_pick(self, pick_mode: str, *, auto_capture: bool):
        self._refresh_environment()
        self.close_dialog()

        def open_overlay():
            self.windows = parse_windows_snapshot(self.runtime / 'lumen-windows')
            def on_picked(result):
                self.overlay = None
                if result is None:
                    self.show_dialog()
                    return
                if pick_mode == 'selection':
                    self.selected_region = result
                else:
                    self.selected_window = result
                if auto_capture:
                    # Wait for the overlay surface to unmap before grabbing pixels.
                    GLib.timeout_add(180, self._schedule_or_execute)
                else:
                    self.show_dialog()
            layers = getattr(self.desktop, 'layers', None)
            if layers and self.outputs and {o['name'] for o in self.outputs} == layers.sizes.keys():
                self.overlay = layers.controls.start_pick(pick_mode, self.windows, self.outputs, on_picked)
            else:
                self.overlay = CaptureOverlay(pick_mode, self.windows, on_picked, outputs=self.outputs)
            return False

        GLib.timeout_add(140, open_overlay)

    def _begin_requested_capture(self):
        mode = self.prefs['mode']
        if mode == 'selection' and self.selected_region is None:
            self._start_interactive_pick('selection', auto_capture=True)
            return
        if mode == 'window' and self.selected_window is None:
            self._refresh_environment()
            if self.windows:
                self._start_interactive_pick('window', auto_capture=True)
                return
            self.status_note = 'No open windows found to capture.'
            self.publish()
            return
        self.close_dialog()
        # Allow the dialog to close cleanly before capturing pixels.
        GLib.timeout_add(180, self._schedule_or_execute)

    def _schedule_or_execute(self):
        delay = int(self.prefs['delay'])
        if delay > 0:
            self._set_state('countdown', delay)
            self.countdown_timer = GLib.timeout_add_seconds(1, self._countdown_tick)
        else:
            self._execute_capture()
        return False

    def _countdown_tick(self):
        if self.state != 'countdown':
            self.countdown_timer = 0
            return False
        self.countdown_left -= 1
        if self.countdown_left <= 0:
            self.countdown_timer = 0
            self._execute_capture()
            return False
        self._set_state('countdown', self.countdown_left)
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
                if fresh:
                    target = fresh
            if not target:
                return None, None
            region = clamp_region_to_outputs(
                (target['x'], target['y'], target['width'], target['height']),
                self.outputs,
            )
            return (region if region[2] >= 2 and region[3] >= 2 else None), None
        return None, self.selected_output

    def _execute_capture(self):
        # Commit removal of private previews before the first captured frame.
        if alerts := getattr(self.desktop, 'notifications', None):
            alerts.stop_cue()
            alerts.hide()
            Gdk.Display.get_default().sync()
        if self.prefs['kind'] == 'screenshot':
            self._take_screenshot()
        else:
            self._start_recording()

    def _take_screenshot(self):
        self._set_state('capturing', 0)
        mode = self.prefs['mode']
        pointer = bool(self.prefs['pointer'])
        region, output_name = self._resolve_target_region()
        target_dir = Path(self.prefs['picturesDir'])
        target_dir.mkdir(parents=True, exist_ok=True)
        out_path = unique_capture_path(target_dir, 'screenshot')
        tmp_path = out_path.with_name('.' + out_path.name + '.part')
        cmd = build_grim_command(
            tmp_path, mode=mode, pointer=pointer, region=region, output_name=output_name
        )
        shutter_wav = self._shutter_wav()
        clipboard = self.prefs['clipboard']

        def worker():
            try:
                res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
                if res.returncode != 0 or not tmp_path.is_file():
                    raise RuntimeError((res.stderr or 'Screenshot capture failed.').strip())
                os.replace(tmp_path, out_path)
            except Exception:
                tmp_path.unlink(missing_ok=True)
                raise
            play_shutter_sound(shutter_wav)
            if clipboard and shutil.which('wl-copy'):
                try:
                    with out_path.open('rb') as fp:
                        subprocess.Popen(
                            ['wl-copy', '--type', 'image/png'],
                            stdin=fp, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
                        )
                except OSError:
                    pass
            return out_path

        def done(future):
            self._set_state('idle', 0)
            if future.exception():
                self.status_note = f'Screenshot failed: {future.exception()}'
                send_notification('Screenshot failed', str(future.exception()), 'dialog-error-symbolic')
            else:
                saved = future.result()
                self.last_saved = str(saved)
                self.status_note = f'Saved {saved.name}'
                self.selected_region = None
                self.selected_window = None
                send_notification('Screenshot saved', str(saved), 'camera-photo-symbolic')
            self.publish()

        self.pool.submit(worker).add_done_callback(lambda f: GLib.idle_add(done, f))

    def _start_recording(self):
        helper = self._helper_binary()
        if not helper.is_file():
            self._set_state('idle', 0)
            self.status_note = 'Screen capture helper is not installed.'
            send_notification('Recording failed', self.status_note, 'dialog-error-symbolic')
            self.publish()
            return
        if not shutil.which('ffmpeg'):
            self._set_state('idle', 0)
            self.status_note = 'FFmpeg is required for screen recordings.'
            send_notification('Recording failed', self.status_note, 'dialog-error-symbolic')
            self.publish()
            return

        region, output_name = self._resolve_target_region()
        if region is not None and output_name is None:
            output_name = primary_output_for_region(region, self.outputs)
        pointer = bool(self.prefs['pointer'])
        fps = 30

        # Probe actual pixel dimensions and format from Wayland screencopy
        probe_cmd = build_screencopy_command(
            helper, pointer=pointer, fps=fps, region=region, output_name=output_name, probe=True
        )
        try:
            probe_out = subprocess.check_output(probe_cmd, text=True, timeout=5, stderr=subprocess.PIPE).strip()
            pw_s, ph_s, pixfmt = probe_out.split()
            width, height = int(pw_s), int(ph_s)
        except (OSError, subprocess.SubprocessError, ValueError) as exc:
            self._set_state('idle', 0)
            self.status_note = f'Could not start recording: {exc}'
            send_notification('Recording failed', self.status_note, 'dialog-error-symbolic')
            self.publish()
            return

        self._refresh_environment()
        device_audio = self.audio['device_id'] if self.prefs['deviceAudio'] else None
        mic_audio = self.audio['mic_id'] if self.prefs['micAudio'] else None
        active_cam = self._active_webcam()
        webcam_device = active_cam['device'] if (self.prefs['webcam'] and active_cam) else None

        target_dir = Path(self.prefs['videosDir'])
        target_dir.mkdir(parents=True, exist_ok=True)
        out_path = unique_capture_path(target_dir, 'recording')
        hybrid_flags = ffmpeg_hybrid_movflags()

        sc_cmd = build_screencopy_command(
            helper, pointer=pointer, fps=fps, region=region, output_name=output_name, probe=False
        )
        ff_cmd = build_ffmpeg_command(
            out_path,
            width=width,
            height=height,
            pixfmt=pixfmt,
            fps=fps,
            device_audio=device_audio,
            mic_audio=mic_audio,
            webcam_device=webcam_device,
            hybrid_flags=hybrid_flags,
        )

        log_path = self.out / 'capture-recording.log'
        try:
            log_file = log_path.open('w')
            self.screencopy_proc = subprocess.Popen(
                sc_cmd, stdout=subprocess.PIPE, stderr=log_file
            )
            self.ffmpeg_proc = subprocess.Popen(
                ff_cmd, stdin=self.screencopy_proc.stdout,
                stdout=log_file, stderr=log_file
            )
            if self.screencopy_proc.stdout:
                self.screencopy_proc.stdout.close()
            log_file.close()
        except OSError as exc:
            self._cleanup_recording_procs()
            self._set_state('idle', 0)
            self.status_note = f'Could not start recording: {exc}'
            self.publish()
            return

        self.active_record_path = out_path
        self._set_state('recording', 0)
        GLib.timeout_add(400, self._watch_recording)

    def _watch_recording(self):
        if self.state != 'recording':
            return False
        if self.ffmpeg_proc and self.ffmpeg_proc.poll() is not None:
            self.stop_recording()
            return False
        if self.screencopy_proc and self.screencopy_proc.poll() is not None:
            self.stop_recording()
            return False
        return True

    def _cleanup_recording_procs(self):
        sc = self.screencopy_proc
        ff = self.ffmpeg_proc
        self.screencopy_proc = None
        self.ffmpeg_proc = None
        if sc and sc.poll() is None:
            try:
                sc.send_signal(signal.SIGINT)
            except OSError:
                pass
            try:
                sc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                sc.kill()
                sc.wait()
        if ff and ff.poll() is None:
            try:
                ff.wait(timeout=6)
            except subprocess.TimeoutExpired:
                try:
                    ff.send_signal(signal.SIGINT)
                    ff.wait(timeout=4)
                except (OSError, subprocess.TimeoutExpired):
                    ff.kill()
                    ff.wait()

    def stop_recording(self):
        if 'LUMEN_SESSION_TEST' in os.environ:
            print(f'Capture stop_recording called (state={self.state})', flush=True)
        if self.state != 'recording' and not self.ffmpeg_proc and not self.screencopy_proc:
            return
        out_path = self.active_record_path
        self.active_record_path = None
        sc = self.screencopy_proc
        ff = self.ffmpeg_proc
        self.screencopy_proc = None
        self.ffmpeg_proc = None

        def finalize():
            if sc and sc.poll() is None:
                try:
                    sc.send_signal(signal.SIGINT)
                except OSError:
                    pass
                try:
                    sc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    sc.kill()
                    sc.wait()
            if ff and ff.poll() is None:
                try:
                    ff.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    try:
                        ff.send_signal(signal.SIGINT)
                        ff.wait(timeout=4)
                    except (OSError, subprocess.TimeoutExpired):
                        ff.kill()
                        ff.wait()
            return out_path

        def done(future):
            self._set_state('idle', 0)
            saved = future.result() if not future.exception() else None
            if saved and saved.is_file() and saved.stat().st_size > 0:
                self.last_saved = str(saved)
                self.status_note = f'Saved {saved.name}'
                self.selected_region = None
                self.selected_window = None
                send_notification('Screen recording saved', str(saved), 'camera-video-symbolic')
            else:
                self.status_note = 'Screen recording ended without a saved video.'
                send_notification('Recording incomplete', self.status_note, 'dialog-warning-symbolic')
            self.publish()

        self.pool.submit(finalize).add_done_callback(lambda f: GLib.idle_add(done, f))

    def shutdown(self):
        if self.countdown_timer:
            GLib.source_remove(self.countdown_timer)
            self.countdown_timer = 0
        if self.overlay is not None:
            self.overlay._finish(None)
        self._cleanup_recording_procs()
        self.close_dialog()
