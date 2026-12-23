# SPDX-License-Identifier: GPL-2.0-or-later
"""Media device discovery, audio/webcam state, and top-panel Media Controls popover."""
from __future__ import annotations

import array
import ctypes
from functools import lru_cache
import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import threading
import time
import wave

try:
    import gi
    gi.require_version('Gtk', '3.0')
    gi.require_version('Gdk', '3.0')
    from gi.repository import Gtk, Gdk, GLib, Pango
except (ImportError, ValueError):  # pragma: no cover - headless unit env without GTK
    Gtk = Gdk = GLib = Pango = None


def config_path(env=None) -> Path:
    env = os.environ if env is None else env
    base = env.get('XDG_CONFIG_HOME')
    if base and base.startswith('/'):
        return Path(base) / 'lumenstep-media.json'
    home = Path(env.get('HOME') or str(Path.home()))
    return home / '.config' / 'lumenstep-media.json'


def command(*args, timeout=5):
    return subprocess.check_output(
        args,
        text=True,
        errors='replace',
        timeout=timeout,
        stderr=subprocess.PIPE,
        env=dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1'),
    ).strip()


class PulseQueries:
    """Share read-only pactl replies while the subscription is delivering events."""

    def __init__(self):
        self._lock = threading.Lock()
        self._replies = None

    def subscription(self, connected):
        with self._lock:
            self._replies = {} if connected else None

    def invalidate(self):
        with self._lock:
            if self._replies is not None:
                self._replies = {}

    def read(self, *args, timeout=5):
        # Never memoize commands that change state or retain recording metadata.
        if args not in (
            ('pactl', 'get-default-sink'), ('pactl', 'get-default-source'),
            ('pactl', '--format=json', 'list', 'sinks'),
            ('pactl', '--format=json', 'list', 'sources'),
            ('pactl', '--format=json', 'list', 'source-outputs'),
        ):
            raise ValueError('Expected a PulseAudio device query')
        now = time.monotonic()
        with self._lock:
            replies = self._replies
            if replies is not None and args in replies:
                expires, reply = replies[args]
                if now < expires:
                    return reply
        reply = command(*args, timeout=timeout)
        if replies is None or not reply:
            return reply
        if args[1] == '--format=json':
            rows = json.loads(reply)
            if not isinstance(rows, list) or (args[-1] == 'source-outputs' and rows):
                return reply
        with self._lock:
            # An event during the query replaces the dictionary. Never refill
            # the new one with a reply from before the change.
            if self._replies is replies:
                replies[args] = (now + 15, reply)
        return reply


def _route(item):
    """Use the active Pulse port, never the order of connectors or displays."""
    props = item.get('properties') or {}
    active = item.get('active_port') or ''
    if isinstance(active, dict):
        active = active.get('name', '')
    port = next((p for p in item.get('ports') or [] if p.get('name') == active), {})
    mon = is_monitor(item)
    description = item.get('description') or props.get('node.description') or item['name']
    if mon:
        description = re.sub(r'^Monitor of\s+', '', description, flags=re.I)
    label = description
    port_title = port.get('description') or ''
    product = (port.get('properties') or {}).get('device.product.name')
    profile = props.get('device.profile.name') or item['name'].rsplit('.', 1)[-1]
    hdmi = re.search(r'hdmi-output-(\d+)', active)
    extra = re.search(r'hdmi-[\w-]*extra(\d+)', profile)
    port_number = re.search(r'(?:HDMI|DisplayPort)\s*([0-9]+)', port_title)
    if hdmi or extra or profile.startswith('hdmi-') or 'HDMI' in port_title:
        # Pulse numbers hdmi-output-0 and hdmi-stereo-extra1 from zero.
        # These are audio routes, not necessarily physical HDMI sockets.
        number = int(port_number.group(1)) if port_number else 1
        if hdmi or extra:
            number = int((hdmi or extra).group(1)) + 1
        route = f'HDMI / DP {number}'
        if not product:
            product = props.get('alsa.name') or props.get('api.alsa.pcm.name')
        if product and re.match(r'^(?:HDMI|DisplayPort|DP)(?:\s*\d+)?$', product, re.I):
            product = None
        label = f'{route} · {product}' if product else route
    elif port_title and port_title.lower() in ('speakers', 'headphones', 'internal microphone'):
        label = re.sub(r'\s+(?:Analog Stereo|Digital Stereo|Stereo|Mono)$', '', description)
        if port_title.lower() not in label.lower():
            label = f'{port_title} · {label}'
    elif mon:
        label = re.sub(r'\s+(?:Analog Stereo|Digital Stereo|Stereo|Mono)$', '', description)
    else:
        label = re.sub(r'\s+Analog Stereo$', '', description)
    return dict(label=label, available=port.get('availability') not in
                ('no', 'not available', 'unavailable'))


def _distinguish(devices):
    # Keep a distinguishing prefix even when the UI only fits a few words.
    # Sort IDs for fallback numbering so a reordered poll keeps its labels.
    groups = {}
    for device in devices:
        groups.setdefault(device['label'][:22].casefold(), []).append(device)
    for group in groups.values():
        if len(group) < 2:
            continue
        for index, device in enumerate(sorted(group, key=lambda d: d['id']), 1):
            key, label = device['id'], device['label']
            if len(label) + len(key) < 21:
                device['label'] = f'{label} ({key})'
            else:
                device['label'] = f'{index} · {label}'


def is_monitor(item: dict) -> bool:
    return (item['name'].endswith('.monitor')
            or (item.get('properties') or {}).get('device.class') == 'monitor'
            or item.get('monitor_of_sink') not in (None, 'n/a', 4294967295, '4294967295'))


def audio_entries(items: list[dict]) -> list[dict]:
    """Return full normalized audio entries with the same labels as Sound settings."""
    devices = [
        dict(id=item['name'], index=item.get('index'), mute=bool(item.get('mute')), **_route(item))
        for item in items
    ]
    _distinguish(devices)
    return devices


def audio_labels(items: list[dict]) -> dict[str, str]:
    """Map filtered pactl JSON items to the same labels as Sound settings."""
    return {d['id']: d['label'] for d in audio_entries(items)}


def parse_channel_map(raw) -> list[str]:
    """Normalize a PulseAudio/PipeWire channel_map string or sequence."""
    if isinstance(raw, str):
        parts = [p.strip().lower() for p in re.split(r'[,\s]+', raw) if p.strip()]
    elif isinstance(raw, (list, tuple)):
        parts = [str(p).strip().lower() for p in raw if str(p).strip()]
    else:
        parts = []
    return parts or ['front-left', 'front-right']


def _natural_sort_key(text: str) -> list:
    return [int(part) if part.isdigit() else part.casefold() for part in re.split(r'(\d+)', text or '')]


def sort_devices_for_display(devices: list[dict], selected_id: str | None = None) -> list[dict]:
    """Keep available (and currently selected) routes at the top in stable order,
    and group unplugged hardware ports below them sorted naturally by label."""
    active: list[dict] = []
    unplugged: list[dict] = []
    for device in devices:
        if device.get('available', True) or (selected_id and device.get('id') == selected_id):
            active.append(device)
        else:
            unplugged.append(device)
    unplugged.sort(key=lambda d: (_natural_sort_key(d.get('label') or ''), d.get('id') or ''))
    return active + unplugged


MAX_OUTPUT_VOLUME = 100
MAX_INPUT_VOLUME = 150
UNITY_INPUT_VOLUME = 100


def max_volume_for_kind(kind: str) -> int:
    """Return the maximum configurable percentage (100% for output, 150% boost for input)."""
    return MAX_INPUT_VOLUME if kind == 'source' else MAX_OUTPUT_VOLUME


class MicAutoLeveler:
    """Speech-gated closed-loop microphone gain calibrator for PulseAudio/PipeWire cubic volume.

    Waits for sustained voiced activity above ambient room noise (ignoring silence and
    isolated 1-2 frame clicks), then adjusts `0..150%` cubic source gain so speech peaks
    land cleanly near `TARGET_PEAK` (~68% / -3.3 dBFS) without clipping or cranking hiss.
    """

    TARGET_PEAK = 0.68
    BAND_LOW = 0.50
    BAND_HIGH = 0.82
    CLIP_PEAK = 0.92
    MIN_GAIN = 15
    MAX_GAIN = MAX_INPUT_VOLUME
    MIN_START_GAIN = 80
    LOW_START_THRESHOLD = 35
    SETTLE_SECONDS = 0.22
    WINDOW_VOICED = 6
    MIN_FINISH_VOICED = 12
    MAX_VOICED = 36

    def __init__(self, initial_volume: int):
        self.initial_volume = max(0, min(self.MAX_GAIN, int(round(initial_volume))))
        self.current_volume = (
            self.MIN_START_GAIN if self.initial_volume < self.LOW_START_THRESHOLD else self.initial_volume
        )
        self.started_with_lift = self.current_volume != self.initial_volume
        self.noise_samples: list[float] = []
        self.noise_floor = 0.015
        self.window_peaks: list[float] = []
        self.total_voiced = 0
        self.adjustments = 0
        self.settle_until = 0.0
        self.done = False

    def seed_volume(self, now: float = 0.0) -> int | None:
        """Return an initial probe gain write if the slider started near zero, else None."""
        if self.started_with_lift:
            self.settle_until = now + self.SETTLE_SECONDS
            return self.current_volume
        return None

    @property
    def speech_gate(self) -> float:
        return max(0.022, min(0.055, self.noise_floor * 2.4))

    def observe(self, raw_byte: int, now: float) -> int | None:
        """Process one 0..255 peak sample at monotonic `now`. Returns a new gain % when adjusted."""
        if self.done:
            return None
        peak = max(0.0, min(1.0, float(raw_byte) / 255.0))
        if now < self.settle_until:
            return None

        # Fast anti-clip backoff on hot inputs even mid-syllable
        if peak >= self.CLIP_PEAK and self.current_volume > self.MIN_GAIN:
            self.total_voiced += 1
            self.window_peaks.clear()
            next_vol = max(self.MIN_GAIN, int(round(self.current_volume * 0.85)))
            if next_vol != self.current_volume:
                self.current_volume = next_vol
                self.adjustments += 1
                self.settle_until = now + self.SETTLE_SECONDS
                return next_vol

        gate = self.speech_gate
        if peak < gate:
            # Update ambient noise floor slowly from sub-gate room tone
            if peak <= 0.045 and len(self.noise_samples) < 45:
                self.noise_samples.append(peak)
                ordered = sorted(self.noise_samples)
                median = ordered[len(ordered) // 2]
                self.noise_floor = max(0.010, min(0.030, median))
            return None

        self.total_voiced += 1
        self.window_peaks.append(peak)
        if len(self.window_peaks) < self.WINDOW_VOICED:
            return None

        ordered = sorted(self.window_peaks)
        p85_idx = min(len(ordered) - 1, max(0, int(math.floor(0.85 * (len(ordered) - 1)))))
        p85 = max(0.015, ordered[p85_idx])
        self.window_peaks.clear()

        in_band = self.BAND_LOW <= p85 <= self.BAND_HIGH
        at_ceiling = self.current_volume >= self.MAX_GAIN and p85 < self.BAND_LOW
        at_floor = self.current_volume <= self.MIN_GAIN and p85 > self.BAND_HIGH
        if self.total_voiced >= self.MIN_FINISH_VOICED and (in_band or at_ceiling or at_floor):
            self.done = True
            return None

        # PulseAudio/PipeWire software volume scales linear amplitude cubically: gain = (pct / 100)^3.
        base_vol = max(self.MIN_GAIN, self.current_volume)
        cubic_ratio = (self.TARGET_PEAK / p85) ** (1.0 / 3.0)
        ideal = base_vol * cubic_ratio
        blended = base_vol + 0.78 * (ideal - base_vol)
        next_vol = max(self.MIN_GAIN, min(self.MAX_GAIN, int(round(blended))))

        if self.total_voiced >= self.MAX_VOICED:
            self.done = True
            if abs(next_vol - self.current_volume) >= 2:
                self.current_volume = next_vol
                self.adjustments += 1
                return next_vol
            return None

        if abs(next_vol - self.current_volume) >= 2:
            self.current_volume = next_vol
            self.adjustments += 1
            self.settle_until = now + self.SETTLE_SECONDS
            return next_vol

        if self.total_voiced >= self.MIN_FINISH_VOICED:
            self.done = True
        return None

    def finish_on_timeout(self) -> tuple[int | None, str]:
        """Handle end-of-window timeout. Never leave a silent room boosted."""
        if self.total_voiced < 4:
            revert = self.initial_volume if self.current_volume != self.initial_volume else None
            self.current_volume = self.initial_volume
            return revert, 'No speech detected · Speak to auto-level'
        return None, ''


def audio_devices(kind: str, *, runner=command) -> dict:
    """List PulseAudio/PipeWire sinks or microphone sources (excluding monitors)."""
    if kind not in ('sink', 'source'):
        raise ValueError(f'Unknown audio device kind: {kind}')
    default = runner('pactl', 'get-default-' + kind)
    cap = max_volume_for_kind(kind)
    available = []
    for item in json.loads(runner('pactl', '--format=json', 'list', kind + 's')):
        name = item['name']
        if kind == 'source' and is_monitor(item):
            continue
        vol_map = item.get('volume') or {}
        raw_vol = max((v.get('value', 0) for v in vol_map.values()), default=0)
        percent = max(0, min(cap, round(raw_vol * 100 / 65536)))
        entry = dict(
            id=name,
            **_route(item),
            index=item.get('index'),
            volume=percent,
            mute=bool(item.get('mute')),
        )
        if kind == 'sink':
            entry['channel_map'] = parse_channel_map(item.get('channel_map'))
        available.append(entry)
    _distinguish(available)
    available = sort_devices_for_display(available, default)
    selected = next((d for d in available if d['id'] == default), None)
    return dict(devices=available, selected=selected)


def audio_request(data: dict, key: str, value) -> tuple[str, ...]:
    """Validate and build a pactl command for sink/source device, volume, or mute."""
    kind, action = key.split('.', 1)
    if kind not in ('sink', 'source'):
        raise ValueError(f'Unsupported audio key: {key}')
    group = data.get(kind) or {}
    devices = group.get('devices') or []
    if action == 'device':
        if not any(d['id'] == value and d.get('available', True) for d in devices):
            raise ValueError(f'Unknown {kind} device: {value}')
        return 'pactl', 'set-default-' + kind, str(value)
    selected = group.get('selected')
    if not selected or not selected.get('available', True):
        raise ValueError(f'No selected {kind} device')
    name = selected['id']
    cap = max_volume_for_kind(kind)
    if action == 'volume' and isinstance(value, (int, float)) and not isinstance(value, bool):
        level = int(round(value))
        if 0 <= level <= cap:
            return 'pactl', f'set-{kind}-volume', name, f'{level}%'
    if action == 'mute' and value in (0, 1, False, True):
        return 'pactl', f'set-{kind}-mute', name, '1' if value else '0'
    raise ValueError(f'Invalid audio action or value: {key}={value!r}')


def clean_webcam_name(raw: str) -> str:
    """Strip duplicated/truncated UVC product suffixes (e.g. 'Foo: Foo' or 'Foo: Fo')."""
    text = (raw or '').strip()
    if ': ' in text:
        head, tail = text.split(': ', 1)
        head, tail = head.strip(), tail.strip()
        if head and tail and (head.casefold().startswith(tail.casefold()) or tail.casefold().startswith(head.casefold())):
            return head
    return text


def _read_sysfs_text(path: Path) -> str:
    try:
        return path.read_text(encoding='utf-8', errors='replace').strip()
    except OSError:
        return ''


def is_ir_camera(name: str) -> bool:
    """Identify biometric infrared sensors that should not be selected as webcams."""
    return bool(re.search(r'\b(?:IR|Infrared)\b', name or '', re.IGNORECASE))


def is_ir_webcam_node(entry: Path) -> bool:
    """Passively detect infrared V4L2 nodes, including composite UVC interfaces
    whose 31-byte V4L2 card `name` truncates the function suffix."""
    interface_name = _read_sysfs_text(entry / 'device' / 'interface')
    if interface_name and is_ir_camera(interface_name):
        return True
    raw_name = _read_sysfs_text(entry / 'name')
    if is_ir_camera(raw_name):
        return True
    if not interface_name:
        dev_link = entry / 'device'
        try:
            if dev_link.is_symlink():
                usb_product = _read_sysfs_text(dev_link.resolve().parent / 'product')
                if is_ir_camera(usb_product):
                    return True
        except OSError:
            pass
    return False


def is_ir_webcam_device(
    device_path: str,
    sysfs_root: str | Path = '/sys/class/video4linux',
) -> bool:
    """Return True if a `/dev/videoN` path corresponds to an infrared V4L2 node."""
    if not isinstance(device_path, str) or not device_path.startswith('/'):
        return False
    node = Path(device_path).name
    if not re.fullmatch(r'video\d+', node):
        return False
    entry = Path(sysfs_root) / node
    return entry.is_dir() and is_ir_webcam_node(entry)


def discover_webcams(
    sysfs_root: str | Path = '/sys/class/video4linux',
    *,
    dev_root: str | Path = '/dev',
    env=None,
) -> list[dict]:
    """Passively enumerate V4L2 video capture nodes via sysfs without opening hardware."""
    env = os.environ if env is None else env
    override = env.get('LUMEN_CAPTURE_WEBCAM_DEVICE', '').strip()
    if override:
        label = Path(override).name or override
        return [{'id': override, 'device': override, 'name': label, 'label': label}]
    test_list = env.get('LUMEN_MEDIA_TEST_WEBCAMS', '').strip()
    if test_list:
        try:
            parsed = json.loads(test_list)
            if isinstance(parsed, list):
                found = []
                for item in parsed:
                    if isinstance(item, dict) and item.get('device'):
                        dev_id = str(item['device'])
                        explicit = item.get('name') or item.get('label')
                        label = str(explicit) if explicit else clean_webcam_name(Path(dev_id).name)
                        found.append({'id': dev_id, 'device': dev_id, 'name': label, 'label': label})
                return found
        except ValueError:
            pass
    if env.get('LUMEN_CAPTURE_TEST_WEBCAM') == '1':
        return [{'id': 'testsrc2', 'device': 'testsrc2', 'name': 'Test Webcam', 'label': 'Test Webcam'}]

    root = Path(sysfs_root)
    if not root.is_dir():
        return []
    dev_dir = Path(dev_root)
    raw_found = []

    def sort_key(path: Path):
        m = re.fullmatch(r'video(\d+)', path.name)
        return (int(m.group(1)), path.name) if m else (10**9, path.name)

    for entry in sorted(root.iterdir(), key=sort_key):
        if not re.fullmatch(r'video\d+', entry.name):
            continue
        dev = dev_dir / entry.name
        if not dev.exists() or not os.access(dev, os.R_OK):
            continue
        # On V4L2 multi-node cameras, index 0 is the primary capture stream;
        # metadata-only companion nodes typically have index > 0.
        try:
            idx_text = (entry / 'index').read_text(encoding='utf-8').strip()
            if idx_text.isdigit() and int(idx_text) != 0:
                continue
        except OSError:
            pass
        raw_name = _read_sysfs_text(entry / 'name') or entry.name
        if is_ir_webcam_node(entry):
            continue
        name = clean_webcam_name(raw_name)
        if len(raw_name) >= 31 and ': ' not in raw_name:
            dev_link = entry / 'device'
            try:
                if dev_link.is_symlink():
                    usb_product = _read_sysfs_text(dev_link.resolve().parent / 'product')
                    if usb_product and usb_product.casefold().startswith(raw_name.casefold()):
                        name = usb_product
            except OSError:
                pass
        raw_found.append({'device': str(dev), 'node': entry.name, 'name': name or entry.name})

    # Disambiguate identical hardware names (e.g. dual USB cameras) cleanly.
    counts: dict[str, int] = {}
    for item in raw_found:
        counts[item['name']] = counts.get(item['name'], 0) + 1
    found = []
    for item in raw_found:
        label = item['name']
        if counts[label] > 1 and len(label)>18:
            label = f"{item['node']} · {label}"
        elif counts[label] > 1:
            label = f"{label} ({item['node']})"
        found.append({
            'id': item['device'],
            'device': item['device'],
            'name': label,
            'label': label,
        })
    return found


def load_selected_webcam(personal: bool, path: Path | None = None, *, env=None) -> str | None:
    if not personal:
        return None
    target = path or config_path(env)
    try:
        raw = json.loads(target.read_text(encoding='utf-8'))
        if isinstance(raw, dict):
            val = raw.get('webcam')
            if isinstance(val, str) and val.strip():
                return val.strip()
    except (OSError, ValueError):
        pass
    return None


def save_selected_webcam(personal: bool, device_id: str, path: Path | None = None, *, env=None) -> None:
    if not personal or not isinstance(device_id, str) or not device_id.strip():
        return
    target = path or config_path(env)
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        existing = {}
        try:
            loaded = json.loads(target.read_text(encoding='utf-8'))
            if isinstance(loaded, dict):
                existing = loaded
        except (OSError, ValueError):
            pass
        existing['webcam'] = device_id.strip()
        payload = (json.dumps(existing, indent=2) + '\n').encode('utf-8')
        fd, tmp_name = tempfile.mkstemp(prefix='.lumenstep-media-', dir=str(target.parent))
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, 'wb') as fh:
                fh.write(payload)
            os.replace(tmp_name, target)
        except OSError:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
    except OSError:
        pass


def select_preferred_webcam(devices: list[dict], preferred: str | None) -> dict | None:
    if not devices:
        return None
    if preferred:
        match = next((d for d in devices if d.get('device') == preferred or d.get('id') == preferred), None)
        if match:
            return match
    return devices[0]


def webcam_devices(
    preferred: str | None = None,
    *,
    personal: bool = True,
    sysfs_root: str | Path = '/sys/class/video4linux',
    dev_root: str | Path = '/dev',
    path: Path | None = None,
    env=None,
) -> dict:
    """Return discovered webcams and the active selection in the same schema as audio_devices."""
    devices = discover_webcams(sysfs_root, dev_root=dev_root, env=env)
    chosen = preferred if preferred is not None else load_selected_webcam(personal, path=path, env=env)
    selected = select_preferred_webcam(devices, chosen)
    return dict(devices=devices, selected=selected)


def apply_pipewire_default_webcam(device_path: str, *, runner=command, which=shutil.which) -> bool:
    """Best-effort: ask WirePlumber to set the matching PipeWire Video/Source node as default."""
    if not device_path or not which('pw-dump') or not which('wpctl'):
        return False
    try:
        objects = json.loads(runner('pw-dump'))
    except (OSError, subprocess.SubprocessError, ValueError):
        return False
    if not isinstance(objects, list):
        return False
    for obj in objects:
        if not isinstance(obj, dict) or obj.get('type') != 'PipeWire:Interface:Node':
            continue
        props = (obj.get('info') or {}).get('props') or {}
        if props.get('media.class') != 'Video/Source':
            continue
        if props.get('api.v4l2.path') == device_path and isinstance(obj.get('id'), int):
            try:
                runner('wpctl', 'set-default', str(obj['id']))
                return True
            except (OSError, subprocess.SubprocessError):
                return False
    return False


# ---------------------------------------------------------------------------
# Output notification chimes and multi-channel musical + voiceover speaker test
# ---------------------------------------------------------------------------

SPEAKER_SAMPLE_RATE = 48000
SPEAKER_STEP_DURATION = 1.42
SPEAKER_FINALE_DURATION = 2.28

_VOICE_OFFSETS: dict[str, tuple[int, int]] = {
    'left': (0, 27654),
    'right': (31494, 59856),
    'front-left': (63696, 101748),
    'front-center': (105588, 148806),
    'front-right': (152646, 191728),
    'side-right': (195568, 235596),
    'rear-right': (239436, 278714),
    'rear-center': (282554, 325028),
    'rear-left': (328868, 367080),
    'side-left': (370920, 413060),
    'lfe': (416900, 455162),
    'all': (459002, 503896),
}

_SURROUND_TOUR: tuple[tuple[str, str], ...] = (
    ('front-left', 'Front left'),
    ('front-center', 'Front center'),
    ('front-right', 'Front right'),
    ('side-right', 'Side right'),
    ('rear-right', 'Rear right'),
    ('rear-center', 'Rear center'),
    ('rear-left', 'Rear left'),
    ('side-left', 'Side left'),
    ('lfe', 'Subwoofer'),
)

_STEP_CHORDS: tuple[tuple[float, float, float], ...] = (
    (261.63, 392.00, 659.25),  # Cmaj (C4, G4, E5)
    (349.23, 523.25, 880.00),  # Fmaj (F4, C5, A5)
    (293.66, 440.00, 739.99),  # Dmaj (D4, A4, F#5)
    (329.63, 493.88, 783.99),  # Em7  (E4, B4, G5)
    (392.00, 587.33, 987.77),  # Gmaj (G4, D5, B5)
    (440.00, 659.25, 1046.50), # Am7  (A4, E5, C6)
    (349.23, 523.25, 783.99),  # Fadd9(F4, C5, G5)
    (293.66, 440.00, 659.25),  # Dadd9(D4, A4, E5)
)


class _SfInfo(ctypes.Structure):
    _fields_ = [
        ('frames', ctypes.c_int64),
        ('samplerate', ctypes.c_int),
        ('channels', ctypes.c_int),
        ('format', ctypes.c_int),
        ('sections', ctypes.c_int),
        ('seekable', ctypes.c_int),
    ]


@lru_cache(maxsize=2)
def _load_voice_bank(voice_path: str | None = None) -> tuple[int, memoryview] | None:
    """Decode desktop/speaker-voices.oga once via libsndfile.so.1."""
    path = Path(voice_path) if voice_path else Path(__file__).with_name('speaker-voices.oga')
    if not path.is_file():
        return None
    try:
        sf = ctypes.CDLL('libsndfile.so.1')
        sf.sf_open.argtypes = [ctypes.c_char_p, ctypes.c_int, ctypes.POINTER(_SfInfo)]
        sf.sf_open.restype = ctypes.c_void_p
        sf.sf_readf_float.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_float), ctypes.c_int64]
        sf.sf_readf_float.restype = ctypes.c_int64
        sf.sf_close.argtypes = [ctypes.c_void_p]
        sf.sf_close.restype = ctypes.c_int

        info = _SfInfo()
        handle = sf.sf_open(str(path).encode('utf-8'), 0x10, ctypes.byref(info))
        if not handle:
            return None
        try:
            total = max(0, int(info.frames)) * max(1, int(info.channels))
            if total <= 0 or info.channels != 1:
                return None
            buf = (ctypes.c_float * total)()
            read = int(sf.sf_readf_float(handle, buf, int(info.frames)))
        finally:
            sf.sf_close(handle)
        if read <= 0:
            return None
        arr = array.array('f', bytes(buf))
        if len(arr) > read:
            del arr[read:]
        return int(info.samplerate), memoryview(arr)
    except (OSError, ValueError, TypeError):
        return None


def _voice_clip(key: str, sample_rate: int = SPEAKER_SAMPLE_RATE, *, voice_path: str | None = None) -> array.array:
    span = _VOICE_OFFSETS.get(key)
    bank = _load_voice_bank(voice_path)
    if not span or not bank:
        return array.array('f')
    bank_sr, view = bank
    start, end = span
    if start < 0 or end > len(view) or start >= end:
        return array.array('f')
    clip = array.array('f', view[start:end])
    if bank_sr == sample_rate:
        return clip
    out_len = max(1, int(round(len(clip) * sample_rate / bank_sr)))
    ratio = (len(clip) - 1) / max(1, out_len - 1)
    out = array.array('f', [0.0]) * out_len
    for i in range(out_len):
        pos = i * ratio
        idx = int(pos)
        frac = pos - idx
        nxt = min(len(clip) - 1, idx + 1)
        out[i] = clip[idx] * (1.0 - frac) + clip[nxt] * frac
    return out


def _add_bell_note(
    buf: array.array,
    sample_rate: int,
    start_s: float,
    dur_s: float,
    freq: float,
    amp: float,
    *,
    decay: float = 3.8,
    warmth: float = 0.24,
) -> None:
    """Synthesize one warm Rhodes/marimba note into mono float buffer using a fast 2D phasor."""
    n_total = len(buf)
    i0 = max(0, int(round(start_s * sample_rate)))
    n = min(n_total - i0, int(round(dur_s * sample_rate)))
    if n <= 4 or freq <= 0.0 or amp <= 0.0:
        return
    attack = max(4, int(round(0.008 * sample_rate)))
    release = max(8, int(round(0.028 * sample_rate)))
    w1 = math.tau * freq / sample_rate
    c1, s1 = math.cos(w1), math.sin(w1)
    c2, s2 = math.cos(2.0 * w1), math.sin(2.0 * w1)
    c3, s3 = math.cos(3.0 * w1), math.sin(3.0 * w1)
    r1, im1 = 1.0, 0.0
    r2, im2 = 1.0, 0.0
    r3, im3 = 1.0, 0.0
    d1 = math.exp(-decay / sample_rate)
    d2 = math.exp(-(decay * 2.1) / sample_rate)
    d3 = math.exp(-(decay * 3.4) / sample_rate)
    e1 = 1.0
    e2 = warmth
    e3 = warmth * 0.30
    pi_over_att = math.pi / attack
    inv_rel = 1.0 / release
    rel_start = n - release

    for k in range(n):
        sample = e1 * im1 + e2 * im2 + e3 * im3
        if k < attack:
            sample *= 0.5 * (1.0 - math.cos(pi_over_att * k))
        if k >= rel_start:
            sample *= (n - k) * inv_rel
        buf[i0 + k] += amp * sample
        r1, im1 = r1 * c1 - im1 * s1, r1 * s1 + im1 * c1
        r2, im2 = r2 * c2 - im2 * s2, r2 * s2 + im2 * c2
        r3, im3 = r3 * c3 - im3 * s3, r3 * s3 + im3 * c3
        e1 *= d1
        e2 *= d2
        e3 *= d3


def _atomic_write_bytes(path: Path, data: bytes) -> Path:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(dir=str(path.parent), prefix=f'.{path.stem}-', suffix=path.suffix)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, 'wb') as handle:
            handle.write(data)
        os.replace(tmp_name, path)
    except Exception:
        Path(tmp_name).unlink(missing_ok=True)
        raise
    return path


def sys_byteorder_big() -> bool:
    return struct.pack('=h', 1) != struct.pack('<h', 1)


def build_output_feedback_wav(kind: str = 'volume', sample_rate: int = SPEAKER_SAMPLE_RATE) -> bytes:
    """Synthesize a crisp notification blip for volume changes or output switching."""
    device_switch = (kind == 'device')
    duration = 0.44 if device_switch else 0.17
    frames = max(1, int(round(duration * sample_rate)))
    left = array.array('f', [0.0]) * frames
    right = array.array('f', [0.0]) * frames

    if device_switch:
        # 40 ms silent wake-up lead-in for HDMI/DP & USB DACs, then warm D5 -> A5 fifth.
        _add_bell_note(left, sample_rate, 0.040, 0.22, 587.33, 0.34, decay=11.0, warmth=0.22)
        _add_bell_note(right, sample_rate, 0.040, 0.22, 587.33, 0.26, decay=11.0, warmth=0.22)
        _add_bell_note(left, sample_rate, 0.150, 0.28, 739.99, 0.16, decay=9.5, warmth=0.18)
        _add_bell_note(right, sample_rate, 0.150, 0.28, 739.99, 0.16, decay=9.5, warmth=0.18)
        _add_bell_note(left, sample_rate, 0.150, 0.28, 880.00, 0.26, decay=8.5, warmth=0.20)
        _add_bell_note(right, sample_rate, 0.150, 0.28, 880.00, 0.34, decay=8.5, warmth=0.20)
    else:
        # Tactile, subtle glass/marimba droplet at G5 + soft D6 harmonic.
        _add_bell_note(left, sample_rate, 0.005, 0.16, 783.99, 0.32, decay=22.0, warmth=0.20)
        _add_bell_note(right, sample_rate, 0.006, 0.16, 783.99, 0.32, decay=22.0, warmth=0.20)
        _add_bell_note(left, sample_rate, 0.005, 0.12, 1174.66, 0.10, decay=30.0, warmth=0.10)
        _add_bell_note(right, sample_rate, 0.006, 0.12, 1174.66, 0.10, decay=30.0, warmth=0.10)

    pcm = array.array('h', [0]) * (frames * 2)
    for i in range(frames):
        lv = max(-0.92, min(0.92, left[i]))
        rv = max(-0.92, min(0.92, right[i]))
        pcm[i * 2] = int(round(lv * 32767.0))
        pcm[i * 2 + 1] = int(round(rv * 32767.0))
    if sys_byteorder_big():
        pcm.byteswap()
    out = io.BytesIO()
    with wave.open(out, 'wb') as wf:
        wf.setnchannels(2)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(pcm.tobytes())
    return out.getvalue()


def ensure_output_feedback_wav(runtime_dir: str | Path, kind: str = 'volume') -> Path:
    tag = 'device' if kind == 'device' else 'volume'
    wav_path = Path(runtime_dir) / f'output-feedback-{tag}.wav'
    if not wav_path.is_file():
        _atomic_write_bytes(wav_path, build_output_feedback_wav(tag))
    return wav_path


def build_speaker_test_plan(channel_map=None) -> list[dict]:
    """Build the ordered spatial speaker tour for a sink's channel_map."""
    channels = parse_channel_map(channel_map)
    n_ch = len(channels)
    raw_steps: list[tuple[str, str, list[int], float]] = []

    if n_ch == 1:
        raw_steps.append(('all', 'All speakers', [0], SPEAKER_FINALE_DURATION))
    elif channels == ['front-left', 'front-right']:
        raw_steps.append(('left', 'Left', [0], SPEAKER_STEP_DURATION))
        raw_steps.append(('right', 'Right', [1], SPEAKER_STEP_DURATION))
        raw_steps.append(('all', 'All speakers', [0, 1], SPEAKER_FINALE_DURATION))
    else:
        visited: set[int] = set()
        for ch_name, label in _SURROUND_TOUR:
            matches = [idx for idx, c in enumerate(channels) if c == ch_name]
            if matches:
                visited.update(matches)
                raw_steps.append((ch_name, label, matches, SPEAKER_STEP_DURATION))
        for idx, ch_name in enumerate(channels):
            if idx not in visited:
                pretty = ch_name.replace('-', ' ').capitalize()
                raw_steps.append(('', pretty, [idx], SPEAKER_STEP_DURATION))
        raw_steps.append(('all', 'All speakers', list(range(n_ch)), SPEAKER_FINALE_DURATION))

    cursor = 0.0
    plan: list[dict] = []
    for voice_key, label, target_channels, dur in raw_steps:
        plan.append({
            'voice_key': voice_key,
            'label': label,
            'channels': target_channels,
            'start': round(cursor, 4),
            'duration': dur,
        })
        cursor += dur
    return plan


def _mix_voice_with_ducking(
    bed: array.array,
    voice: array.array,
    sample_rate: int,
    voice_start_s: float,
    *,
    voice_gain: float = 0.80,
    duck_gain: float = 0.36,
) -> None:
    """Sidechain-duck a mono musical bed smoothly while adding a mono voiceover clip."""
    if not voice:
        return
    v_start = max(0, int(round(voice_start_s * sample_rate)))
    v_len = min(len(voice), max(0, len(bed) - v_start))
    if v_len <= 0:
        return
    ramp = max(1, int(round(0.045 * sample_rate)))
    d_start = max(0, v_start - ramp)
    d_end = min(len(bed), v_start + v_len + ramp)
    for idx in range(d_start, d_end):
        if idx < v_start:
            frac = (v_start - idx) / ramp
            g = duck_gain + (1.0 - duck_gain) * frac
        elif idx >= v_start + v_len:
            frac = (idx - (v_start + v_len)) / ramp
            g = duck_gain + (1.0 - duck_gain) * frac
        else:
            g = duck_gain
        bed[idx] *= g
    for k in range(v_len):
        bed[v_start + k] += voice[k] * voice_gain


def build_speaker_test_wav(
    channel_map=None,
    sample_rate: int = SPEAKER_SAMPLE_RATE,
    *,
    voice_path: str | None = None,
) -> tuple[bytes, list[dict]]:
    """Render an N-channel WAV walking through each speaker with warm music + voiceover."""
    channels = parse_channel_map(channel_map)
    n_ch = len(channels)
    plan = build_speaker_test_plan(channels)
    total_dur = sum(step['duration'] for step in plan)
    total_frames = max(1, int(round(total_dur * sample_rate)))
    ch_buffers = [array.array('f', [0.0]) * total_frames for _ in range(n_ch)]

    for step_idx, step in enumerate(plan):
        frame0 = int(round(step['start'] * sample_rate))
        n_frames = min(total_frames - frame0, int(round(step['duration'] * sample_rate)))
        if n_frames <= 0:
            continue
        voice = _voice_clip(step['voice_key'], sample_rate, voice_path=voice_path)

        if step['voice_key'] == 'all':
            full_range = [i for i, c in enumerate(channels) if c != 'lfe'] or list(range(n_ch))
            left_set = {i for i in full_range if 'left' in channels[i]}
            right_set = {i for i in full_range if 'right' in channels[i]}

            base_bed = array.array('f', [0.0]) * n_frames
            _add_bell_note(base_bed, sample_rate, 0.04, 1.25, 261.63, 0.20, decay=2.2, warmth=0.22)
            _add_bell_note(base_bed, sample_rate, 0.06, 1.25, 392.00, 0.18, decay=2.2, warmth=0.20)
            _add_bell_note(base_bed, sample_rate, 0.08, 1.25, 493.88, 0.13, decay=2.5, warmth=0.18)
            _add_bell_note(base_bed, sample_rate, 1.38, 0.86, 261.63, 0.22, decay=2.6, warmth=0.22)
            _add_bell_note(base_bed, sample_rate, 1.38, 0.86, 392.00, 0.20, decay=2.6, warmth=0.20)
            _add_bell_note(base_bed, sample_rate, 1.38, 0.86, 659.25, 0.19, decay=3.0, warmth=0.18)
            _add_bell_note(base_bed, sample_rate, 1.44, 0.80, 1046.50, 0.22, decay=3.4, warmth=0.16)
            _mix_voice_with_ducking(base_bed, voice, sample_rate, 0.10, voice_gain=0.76, duck_gain=0.40)

            left_extra = array.array('f', [0.0]) * n_frames
            right_extra = array.array('f', [0.0]) * n_frames
            center_extra = array.array('f', [0.0]) * n_frames
            _add_bell_note(left_extra, sample_rate, 0.94, 0.72, 523.25, 0.24, decay=4.2, warmth=0.22)
            _add_bell_note(right_extra, sample_rate, 1.09, 0.68, 659.25, 0.24, decay=4.2, warmth=0.22)
            _add_bell_note(left_extra, sample_rate, 1.24, 0.64, 783.99, 0.18, decay=4.2, warmth=0.20)
            _add_bell_note(right_extra, sample_rate, 1.24, 0.64, 783.99, 0.22, decay=4.2, warmth=0.20)
            _add_bell_note(center_extra, sample_rate, 0.94, 0.72, 523.25, 0.16, decay=4.2, warmth=0.20)
            _add_bell_note(center_extra, sample_rate, 1.09, 0.68, 659.25, 0.16, decay=4.2, warmth=0.20)
            _add_bell_note(center_extra, sample_rate, 1.24, 0.64, 783.99, 0.20, decay=4.2, warmth=0.20)

            scale = 1.0 if len(full_range) <= 2 else max(0.62, 1.15 / math.sqrt(len(full_range)))
            for ch in full_range:
                dst = ch_buffers[ch]
                extra = left_extra if ch in left_set else right_extra if ch in right_set else center_extra
                for k in range(n_frames):
                    dst[frame0 + k] += (base_bed[k] + extra[k]) * scale

            for ch, ch_name in enumerate(channels):
                if ch_name == 'lfe':
                    lfe_bed = array.array('f', [0.0]) * n_frames
                    _add_bell_note(lfe_bed, sample_rate, 0.06, 1.10, 65.41, 0.34, decay=2.0, warmth=0.30)
                    _add_bell_note(lfe_bed, sample_rate, 1.38, 0.84, 65.41, 0.42, decay=2.4, warmth=0.30)
                    dst = ch_buffers[ch]
                    for k in range(n_frames):
                        dst[frame0 + k] += lfe_bed[k]
        elif step['voice_key'] == 'lfe':
            mono = array.array('f', [0.0]) * n_frames
            _add_bell_note(mono, sample_rate, 0.04, 0.65, 55.00, 0.46, decay=2.2, warmth=0.38)
            _add_bell_note(mono, sample_rate, 0.56, 0.80, 65.41, 0.50, decay=2.0, warmth=0.35)
            _mix_voice_with_ducking(mono, voice, sample_rate, 0.18, voice_gain=0.78, duck_gain=0.52)
            for ch in step['channels']:
                dst = ch_buffers[ch]
                for k in range(n_frames):
                    dst[frame0 + k] += mono[k]
        else:
            f1, f2, f3 = _STEP_CHORDS[step_idx % len(_STEP_CHORDS)]
            mono = array.array('f', [0.0]) * n_frames
            _add_bell_note(mono, sample_rate, 0.03, 1.24, f1, 0.24, decay=2.4, warmth=0.25)
            _add_bell_note(mono, sample_rate, 0.09, 1.18, f2, 0.22, decay=2.6, warmth=0.22)
            _add_bell_note(mono, sample_rate, 0.16, 0.96, f3, 0.25, decay=3.4, warmth=0.18)
            _add_bell_note(mono, sample_rate, 0.98, 0.38, f3, 0.16, decay=5.0, warmth=0.16)
            _mix_voice_with_ducking(mono, voice, sample_rate, 0.22, voice_gain=0.82, duck_gain=0.34)
            for ch in step['channels']:
                dst = ch_buffers[ch]
                for k in range(n_frames):
                    dst[frame0 + k] += mono[k]

    pcm = array.array('h', [0]) * (total_frames * n_ch)
    for ch in range(n_ch):
        src = ch_buffers[ch]
        for i in range(total_frames):
            val = src[i]
            if val:
                if val > 0.93:
                    val = 0.93
                elif val < -0.93:
                    val = -0.93
                pcm[i * n_ch + ch] = int(round(val * 32767.0))
    if sys_byteorder_big():
        pcm.byteswap()
    out = io.BytesIO()
    with wave.open(out, 'wb') as wf:
        wf.setnchannels(n_ch)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(pcm.tobytes())
    return out.getvalue(), plan


def ensure_speaker_test_wav(runtime_dir: str | Path, channel_map=None) -> tuple[Path, list[dict]]:
    channels = parse_channel_map(channel_map)
    plan = build_speaker_test_plan(channels)
    digest = hashlib.sha1(','.join(channels).encode('utf-8')).hexdigest()[:10]
    wav_path = Path(runtime_dir) / f'speaker-test-{len(channels)}ch-{digest}.wav'
    if not wav_path.is_file():
        data, plan = build_speaker_test_wav(channels)
        _atomic_write_bytes(wav_path, data)
    return wav_path, plan


def output_test_player(*, which=shutil.which) -> tuple[str, str] | None:
    """Return `(kind, binary)` for a sink-pinned audio player (`paplay` or `pw-play`)."""
    for player in ('paplay', 'pw-play'):
        binary = which(player)
        if binary:
            return player, binary
    return None


def output_playback_command(
    sink_id: str,
    wav_path: str | Path,
    *,
    channel_map=None,
    stream_name: str = 'Test Speakers',
    which=shutil.which,
) -> list[str] | None:
    """Build a sink-pinned command line for `paplay` or `pw-play` (never unpinned ALSA)."""
    if not sink_id:
        return None
    found = output_test_player(which=which)
    if not found:
        return None
    player, binary = found
    channels = parse_channel_map(channel_map) if channel_map else None
    if player == 'paplay':
        cmd = [
            binary,
            '--client-name=LumenStep Sound',
            f'--stream-name={stream_name}',
            f'--device={sink_id}',
        ]
        if channels:
            cmd.append(f"--channel-map={','.join(channels)}")
        cmd.append(str(wav_path))
        return cmd
    cmd = [
        binary,
        '--media-role=Test',
        f'--target={sink_id}',
    ]
    if channels:
        cmd.extend(['--channels', str(len(channels)), '--channel-map', ','.join(channels)])
    cmd.append(str(wav_path))
    return cmd


def volume_icon_name(volume, muted: bool, *, kind: str = 'sink') -> str:
    """Choose a symbolic icon name reflecting volume level and mute state."""
    if kind == 'source':
        if muted or volume is None or volume <= 0:
            return 'microphone-sensitivity-muted'
        if volume <= 33:
            return 'microphone-sensitivity-low'
        if volume <= 66:
            return 'microphone-sensitivity-medium'
        return 'microphone-sensitivity-high'
    if muted or volume is None or volume <= 0:
        return 'audio-volume-muted'
    if volume <= 33:
        return 'audio-volume-low'
    if volume <= 66:
        return 'audio-volume-medium'
    return 'audio-volume-high'


def format_tooltip(data: dict) -> str:
    """Format a concise multi-line tooltip summarizing Output, Input, and Webcam state."""
    lines = []
    sink = (data.get('sink') or {}).get('selected')
    vol = data.get('volume')
    mute = bool(data.get('mute'))
    if vol is None and not sink:
        lines.append('Output: Unavailable')
    elif mute:
        name = f" ({sink['label']})" if sink else ''
        lines.append(f'Output: Muted{name}')
    else:
        name = f" ({sink['label']})" if sink else ''
        lines.append(f'Output: {vol}%{name}')

    source = (data.get('source') or {}).get('selected')
    if source:
        if source.get('mute'):
            lines.append(f"Input: Muted ({source['label']})")
        else:
            lines.append(f"Input: {source['volume']}% ({source['label']})")

    cam = (data.get('webcam') or {}).get('selected')
    if cam:
        lines.append(f"Webcam: {cam['label']}")

    return '\n'.join(lines) if lines else 'Media controls'


def _symbolic_icon(name: str, size=None):
    size = Gtk.IconSize.MENU if size is None else size
    return Gtk.Image.new_from_icon_name(name + '-symbolic', size)


class _DevicePicker:
    """Inline Wayland-safe collapsible device selector (no nested xdg_popup menus)."""

    def __init__(self, kind: str, icon_name: str, empty_text: str, on_select, on_expand):
        self.kind = kind
        self.icon_name = icon_name
        self.empty_text = empty_text
        self.on_select = on_select
        self.on_expand = on_expand
        self.devices: list[dict] = []
        self.selected_id: str | None = None
        self.expanded = False

        self.box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)

        self.button = Gtk.Button()
        self.button.get_style_context().add_class('media-selector')
        self.button.get_accessible().set_name(f'Select {kind} device')
        self.button.connect('clicked', self._toggle)

        btn_row = Gtk.Box(spacing=8)
        self.icon = _symbolic_icon(icon_name)
        self.label = Gtk.Label(label=empty_text, xalign=0)
        self.label.set_ellipsize(Pango.EllipsizeMode.END)
        self.label.set_max_width_chars(22)
        self.chevron = _symbolic_icon('pan-down')
        self.chevron.set_no_show_all(True)
        self.title = {'sink': 'Output', 'source': 'Input', 'webcam': 'Webcam'}[kind]
        self.caption = Gtk.Label(label=self.title, xalign=0)
        self.caption.get_style_context().add_class('media-section-title')
        text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        text.pack_start(self.caption, False, False, 0)
        text.pack_start(self.label, False, False, 0)
        if kind == 'webcam':
            self.icon.set_size_request(40, -1)
            btn_row.pack_start(self.icon, False, False, 0)
        btn_row.pack_start(text, True, True, 0)
        btn_row.pack_end(self.chevron, False, False, 0)
        self.button.add(btn_row)
        self.box.pack_start(self.button, False, False, 0)

        self.revealer = Gtk.Revealer()
        self.revealer.set_transition_type(Gtk.RevealerTransitionType.SLIDE_DOWN)
        from notifications import TOKENS
        animate = (Gtk.Settings.get_default().get_property('gtk-enable-animations')
                   and os.getenv('LUMEN_REDUCED_MOTION', '').lower() not in ('yes', '1', 'true'))
        self.revealer.set_transition_duration(TOKENS['motion']['value'][0] if animate else 0)

        self.scroller = Gtk.ScrolledWindow()
        self.scroller.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        self.scroller.set_propagate_natural_height(True)
        self.scroller.set_max_content_height(6 * TOKENS['size']['row'])
        self.scroller.get_style_context().add_class('media-device-scroll')

        self.list_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        self.list_box.get_style_context().add_class('media-device-list')
        self.scroller.add(self.list_box)
        self.revealer.add(self.scroller)
        self.box.pack_start(self.revealer, False, False, 0)

    def _toggle(self, *_):
        if not self.devices:
            return
        self.set_expanded(not self.expanded)
        if self.expanded and self.on_expand:
            self.on_expand(self)
            self._focus(self.selected_id)

    def _focus(self, key):
        rows = [row for row in self.list_box.get_children() if row.get_sensitive()]
        if rows:
            next((row for row in rows if row.device_id == key), rows[0]).grab_focus()

    def set_expanded(self, expanded: bool):
        if not expanded and self.expanded:
            self.button.grab_focus()
        self.expanded = bool(expanded and self.devices)
        self.revealer.set_reveal_child(self.expanded)
        self.chevron.set_from_icon_name(
            'pan-up-symbolic' if self.expanded else 'pan-down-symbolic',
            Gtk.IconSize.MENU,
        )

    def _choose(self, device_id: str):
        self.set_expanded(False)
        self.on_select(self.kind, device_id)

    def update(self, group: dict | None, *, fallback_icon: str | None = None):
        group = group or {}
        selected = group.get('selected')
        selected_id = selected['id'] if selected else None
        devices = sort_devices_for_display(list(group.get('devices') or []), selected_id)

        if selected:
            self.label.set_text(selected['label'])
            self.icon.set_from_icon_name(self.icon_name + '-symbolic', Gtk.IconSize.MENU)
        elif devices:
            self.label.set_text('Select a device')
            self.icon.set_from_icon_name(self.icon_name + '-symbolic', Gtk.IconSize.MENU)
        else:
            self.label.set_text(self.empty_text)
            self.icon.set_from_icon_name((fallback_icon or self.icon_name) + '-symbolic', Gtk.IconSize.MENU)

        status = group.get('error')
        if not status and selected:
            status = 'Offline' if not selected.get('available', True) else 'Muted' if selected.get('mute') else ''
        self.caption.set_text(f'{self.title} · {status}' if status else self.title)
        self.button.get_accessible().set_name(f'{self.caption.get_text()}, {self.label.get_text()}')
        has_devices = bool(devices)
        self.button.set_sensitive(has_devices)
        self.chevron.set_visible(has_devices)
        if not has_devices and self.expanded:
            self.set_expanded(False)

        signature = [(d['id'], d['label'], d.get('available', True)) for d in devices]
        prev_signature = [(d['id'], d['label'], d.get('available', True)) for d in self.devices]
        if signature == prev_signature and selected_id == self.selected_id:
            return

        focused = next((row.device_id for row in self.list_box.get_children() if row.has_focus()), None)
        self.devices = devices
        self.selected_id = selected_id
        for child in list(self.list_box.get_children()):
            self.list_box.remove(child)
            child.destroy()

        saw_available = False
        marked_separator = False
        for device in devices:
            active = device['id'] == selected_id
            avail = device.get('available', True)
            item = Gtk.Button()
            ctx = item.get_style_context()
            ctx.add_class('media-device-row')
            if active:
                ctx.add_class('active')
            item.device_id = device['id']
            item.set_sensitive(avail)
            if avail:
                saw_available = True
            else:
                ctx.add_class('unplugged')
                if saw_available and not marked_separator:
                    ctx.add_class('unplugged-first')
                    marked_separator = True
            title = device['label']
            acc_name = title + (', selected' if active else '') if avail else f'{title}, Unplugged'
            item.get_accessible().set_name(acc_name)
            row_box = Gtk.Box(spacing=8)
            check = _symbolic_icon('object-select')
            check.set_opacity(1.0 if active else 0.0)
            name = Gtk.Label(label=title, xalign=0)
            name.set_ellipsize(Pango.EllipsizeMode.END)
            name.set_max_width_chars(22 if not avail else 28)
            row_box.pack_start(check, False, False, 0)
            row_box.pack_start(name, True, True, 0)
            if not avail:
                badge = Gtk.Label(label='Unplugged')
                badge.get_style_context().add_class('media-unplugged-pill')
                row_box.pack_end(badge, False, False, 0)
            item.add(row_box)
            item.connect('clicked', lambda _, did=device['id']: self._choose(did))
            self.list_box.pack_start(item, False, False, 0)

        self.list_box.show_all()
        if self.expanded and focused:
            self._focus(focused)


class MediaPopover:
    """Top-panel Media Controls popover: Output, Input, and Webcam selection + volume & mute."""

    def __init__(
        self,
        anchor,
        *,
        on_volume,
        on_mute,
        on_device,
        on_settings,
        on_test=None,
        on_auto_level=None,
        on_cancel_auto_level=None,
        on_test_output=None,
        on_playing=None,
        on_captions=None,
    ):
        self.anchor = anchor
        self.on_volume = on_volume
        self.on_mute = on_mute
        self.on_device = on_device
        self.on_settings = on_settings
        self.on_auto_level = on_auto_level
        self.on_cancel_auto_level = on_cancel_auto_level
        self.on_captions = on_captions
        self.captions_enabled = False
        self.auto_leveling = False
        self.updating = False
        self.dragging = {}
        self.confirmed = {}
        self.muted_state: dict[str, bool] = {'sink': False, 'source': False}

        from appearance import panel_popover
        self.popover = panel_popover(anchor)
        self.popover.get_style_context().add_class('media-popover')
        self.popover.connect('closed', self._on_closed)
        self.popover.connect('key-press-event', self._on_key_press)

        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        root.set_size_request(320, -1)
        self.popover.add(root)

        self.pickers: dict[str, _DevicePicker] = {}
        self.scales: dict[str, Gtk.Scale] = {}
        self.mute_buttons: dict[str, Gtk.Button] = {}
        self.mute_icons: dict[str, Gtk.Image] = {}

        # 1. Output (speakers / headphones)
        self._build_audio_section(
            root,
            kind='sink',
            title='Output',
            device_icon='audio-speakers',
            mute_icon='audio-volume-high',
            empty_text='No output available',
        )

        self.output_test_row = Gtk.Box(spacing=8)
        self.output_test_button = Gtk.Button(label='Test speakers')
        self.output_test_button.get_style_context().add_class('media-test-btn')
        self.output_test_button.connect('clicked', lambda *_: on_test_output and on_test_output())
        self.output_test_button.set_tooltip_text(
            'Plays a musical voiceover tour across each speaker channel.'
        )
        self.output_test_row.pack_start(self.output_test_button, True, True, 0)
        self.output_test_row.show_all()
        self.output_test_row.set_no_show_all(True)
        root.pack_start(self.output_test_row, False, False, 0)

        root.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 0)

        # 2. Input (microphone)
        self._build_audio_section(
            root,
            kind='source',
            title='Input',
            device_icon='audio-input-microphone',
            mute_icon='microphone-sensitivity-high',
            empty_text='No microphone available',
        )

        self.test_row = Gtk.Box(spacing=8)
        self.test_button = Gtk.Button(label='Test microphone')
        self.test_button.get_style_context().add_class('media-test-btn')
        self.test_button.connect('clicked', lambda *_: on_test and on_test())
        self.test_button.set_tooltip_text('Measure peaks for up to 9 seconds. Nothing is saved, played, or adjusted.')
        self.test_row.pack_start(self.test_button, True, True, 0)
        self.auto_level_button = Gtk.Button(label='Auto-level')
        self.auto_level_button.get_style_context().add_class('media-test-btn')
        self.auto_level_button.connect('clicked', lambda *_: self.on_auto_level and self.on_auto_level())
        self.auto_level_button.set_tooltip_text('Speak normally to calibrate microphone input gain automatically.')
        self.auto_level_button.set_no_show_all(True)
        self.test_row.pack_start(self.auto_level_button, False, False, 0)
        self.signal = Gtk.LevelBar.new_for_interval(0, 1)
        self.signal.set_valign(Gtk.Align.CENTER)
        self.signal.set_size_request(120, 16)
        self.signal.connect('draw', self._draw_signal)
        self.last_peak = self.hold = self.peak = 0
        self.signal.get_accessible().set_name('Microphone signal')
        self.test_row.pack_start(self.signal, True, True, 0)
        self.test_row.show_all()
        self.auto_level_button.show()
        self.test_row.set_no_show_all(True)
        self.signal.set_no_show_all(True)
        root.pack_start(self.test_row, False, False, 0)
        root.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 0)

        self.webcam_picker = _DevicePicker(
            'webcam', 'camera-web', 'No webcam detected', self._select_device, self._accordion
        )
        self.pickers['webcam'] = self.webcam_picker
        root.pack_start(self.webcam_picker.box, False, False, 0)

        root.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 0)

        # Live Captions toggle row (Super+Shift+C)
        self.captions_button = Gtk.ToggleButton()
        self.captions_button.get_style_context().add_class('media-settings-btn')
        self.captions_button.get_style_context().add_class('media-captions-btn')
        cap_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        cap_icon = _symbolic_icon('media-view-subtitles')
        self.captions_title_label = Gtk.Label(label='Live Captions', xalign=0)
        self.captions_status_label = Gtk.Label(label='Off · Super+Shift+C', xalign=1)
        self.captions_status_label.get_style_context().add_class('media-section-title')
        cap_box.pack_start(cap_icon, False, False, 0)
        cap_box.pack_start(self.captions_title_label, True, True, 0)
        cap_box.pack_end(self.captions_status_label, False, False, 0)
        self.captions_button.add(cap_box)
        self.captions_button.set_tooltip_text('Toggle On-Device Live Captions (Super+Shift+C)')
        self.captions_button.get_accessible().set_name('Live Captions, Off')
        self.captions_button.connect('toggled', self._on_captions_toggled)
        root.pack_start(self.captions_button, False, False, 0)

        root.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 0)

        # Settings footer
        self.settings_button = Gtk.Button(label='Sound settings…')
        self.settings_button.set_image(_symbolic_icon('preferences-system'))
        self.settings_button.set_always_show_image(True)
        self.settings_button.get_style_context().add_class('media-settings-btn')
        self.settings_button.get_style_context().add_class('media-footer-outlined')
        self.settings_button.connect('clicked', self._settings)
        footer = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        if on_playing:
            playing = Gtk.Button(label='Now Playing')
            playing.set_image(_symbolic_icon('audio-x-generic'))
            playing.set_always_show_image(True)
            playing.get_style_context().add_class('media-settings-btn')
            playing.get_style_context().add_class('media-now-playing-btn')
            playing.connect('clicked', lambda *_: (self.popdown(), on_playing()))
            footer.pack_start(playing, True, True, 0)
            self.settings_button.set_label('Settings…')
        footer.pack_start(self.settings_button, True, True, 0)
        root.pack_start(footer, False, False, 0)

        # Convenient aliases for tests and callers
        self.output_scale = self.scales['sink']
        self.input_scale = self.scales['source']
        self.output_mute_btn = self.mute_buttons['sink']
        self.input_mute_btn = self.mute_buttons['source']
        self.output_picker = self.pickers['sink']
        self.input_picker = self.pickers['source']
        self.update({})

    def _build_audio_section(self, parent, *, kind, title, device_icon, mute_icon, empty_text):
        section = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)

        header = Gtk.Box(spacing=8)
        picker = _DevicePicker(kind, device_icon, empty_text, self._select_device, self._accordion)
        picker.box.remove(picker.button)
        mute_btn = Gtk.Button()
        mute_btn.get_style_context().add_class('media-mute')
        mute_btn.get_accessible().set_name(f'Mute {title.lower()}')
        m_icon = _symbolic_icon(mute_icon)
        mute_btn.set_size_request(44, 44)
        mute_btn.add(m_icon)
        mute_btn.connect('clicked', lambda _, k=kind: self._toggle_mute(k))
        header.pack_start(mute_btn, False, False, 0)
        header.pack_start(picker.button, True, True, 0)
        section.pack_start(header, False, False, 0)

        max_vol = max_volume_for_kind(kind)
        scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, max_vol, 1)
        scale.set_draw_value(False)
        scale.set_hexpand(True)
        scale.set_size_request(150, 32)
        if max_vol > UNITY_INPUT_VOLUME:
            scale.add_mark(UNITY_INPUT_VOLUME, Gtk.PositionType.BOTTOM, None)
        scale.get_accessible().set_name('Output volume' if kind == 'sink' else 'Input gain')
        scale.connect('value-changed', lambda w, k=kind: self._scale_changed(k, w))
        scale.connect('button-press-event', self._press, kind)
        scale.connect('button-release-event', self._release, kind)
        value = Gtk.Entry(width_chars=3, max_length=3, xalign=1)
        value.set_input_purpose(Gtk.InputPurpose.DIGITS)
        def restore(*_):
            value.set_text(str(round(scale.get_value())) if scale.get_sensitive() else '–')
            return False
        def apply(*_):
            text = value.get_text()
            if text.isdecimal() and int(text) <= max_vol:
                scale.set_value(int(text))
                scale.grab_focus()
            restore()
        scale.connect('value-changed', restore)
        scale.connect('notify::sensitive', restore)
        value.connect('activate', apply)
        value.connect('focus-out-event', restore)
        restore()
        value.get_accessible().set_name(f'{title} percent')
        scale.bind_property('sensitive', value, 'sensitive')
        line = Gtk.Box(spacing=4)
        line.pack_start(scale, True, True, 0)
        line.pack_start(value, False, False, 0)
        line.pack_start(Gtk.Label(label='%'), False, False, 0)
        section.pack_start(line, False, False, 0)

        section.pack_start(picker.box, False, False, 0)

        self.scales[kind] = scale
        self.mute_buttons[kind] = mute_btn
        self.mute_icons[kind] = m_icon
        self.pickers[kind] = picker
        parent.pack_start(section, False, False, 0)

    def _settings(self, *_):
        self.popdown()
        self.on_settings()

    def _on_captions_toggled(self, btn):
        if self.updating:
            return
        self.captions_enabled = bool(btn.get_active())
        if callable(self.on_captions):
            self.on_captions()

    def _accordion(self, opened: _DevicePicker):
        for picker in self.pickers.values():
            if picker is not opened and picker.expanded:
                picker.set_expanded(False)

    def _on_key_press(self, _, event):
        if event.keyval == Gdk.KEY_Escape:
            if self.dragging:
                for kind in self.dragging:
                    self.dragging[kind] = None
                    self.scales[kind].set_value(self.confirmed[kind])
                return True
            if self.auto_leveling and self.on_cancel_auto_level:
                self.on_cancel_auto_level()
                return True
            for picker in self.pickers.values():
                if picker.expanded:
                    picker.set_expanded(False)
                    return True
            self.popdown()
            return True
        return False

    def _on_closed(self, *_):
        for kind in self.dragging:
            self.scales[kind].set_value(self.confirmed[kind])
        self.dragging.clear()
        self.anchor.set_has_tooltip(True)
        for picker in self.pickers.values():
            if picker.expanded:
                picker.set_expanded(False)

    def _set_mute_visual(self, kind: str, muted: bool, volume):
        self.muted_state[kind] = bool(muted)
        btn = self.mute_buttons[kind]
        ctx = btn.get_style_context()
        if muted:
            ctx.add_class('muted')
            btn.set_tooltip_text(f"Unmute {'output' if kind == 'sink' else 'microphone'}")
            btn.get_accessible().set_name(f"Unmute {'output' if kind == 'sink' else 'input'}")
        else:
            ctx.remove_class('muted')
            btn.set_tooltip_text(f"Mute {'output' if kind == 'sink' else 'microphone'}")
            btn.get_accessible().set_name(f"Mute {'output' if kind == 'sink' else 'input'}")
        self.mute_icons[kind].set_from_icon_name(
            volume_icon_name(volume, muted, kind=kind) + '-symbolic',
            Gtk.IconSize.MENU,
        )
        scale_ctx = self.scales[kind].get_style_context()
        if muted:
            scale_ctx.add_class('muted')
        else:
            scale_ctx.remove_class('muted')

    def _toggle_mute(self, kind: str):
        if self.updating or not self.mute_buttons[kind].get_sensitive():
            return
        new_muted = not self.muted_state[kind]
        self._set_mute_visual(kind, new_muted, round(self.scales[kind].get_value()))
        self.on_mute(kind, new_muted)

    def _scale_changed(self, kind: str, scale):
        if self.updating or not scale.get_sensitive():
            return
        level = max(0, min(max_volume_for_kind(kind), round(scale.get_value())))
        self.mute_icons[kind].set_from_icon_name(
            volume_icon_name(level, self.muted_state[kind], kind=kind) + '-symbolic',
            Gtk.IconSize.MENU,
        )
        if kind not in self.dragging:
            self.on_volume(kind, level)

    def _press(self, scale, event, kind):
        self.dragging[kind] = self.pickers[kind].selected_id
        return False

    def _release(self, scale, event, kind):
        device = self.dragging.pop(kind, None)
        if device and device == self.pickers[kind].selected_id:
            self.on_volume(kind, round(scale.get_value()))
        else:
            self.updating = True
            scale.set_value(self.confirmed[kind])
            self.updating = False
        return False

    def show_peak(self, value):
        from notifications import TOKENS
        now = time.monotonic()
        sample = value / 255
        rate = 1000 / TOKENS['media']['peakDecayMs']
        level = max(sample, self.signal.get_value() - (now-self.last_peak)*rate)
        if sample >= self.peak:
            self.peak = sample
            self.hold = now + TOKENS['media']['peakHoldMs']/1000
        elif now > self.hold:
            self.peak = max(level, self.peak - (now-max(self.last_peak, self.hold))*rate)
        self.last_peak = now
        animate = self.input_picker.revealer.get_transition_duration()
        self.signal.set_value(level if animate else sample)
        self.signal.queue_draw()

    def _draw_signal(self, widget, context):
        from notifications import TOKENS
        count = TOKENS['media']['levelTicks']
        width = widget.get_allocated_width() / count
        h = max(4, widget.get_allocated_height())
        cell_w = max(1.5, int(width) - 2)
        r = min(2.0, cell_w / 2.0, h / 2.0)
        color = widget.get_style_context().get_color(Gtk.StateFlags.NORMAL)
        for i in range(count):
            held = i < self.peak * count <= i + 1
            alpha = 1 if held else .82 if i < widget.get_value() * count else .15
            context.set_source_rgba(color.red, color.green, color.blue, alpha)
            x = round(i * width)
            context.new_sub_path()
            context.arc(x + cell_w - r, r, r, -math.pi / 2, 0)
            context.arc(x + cell_w - r, h - r, r, 0, math.pi / 2)
            context.arc(x + r, h - r, r, math.pi / 2, math.pi)
            context.arc(x + r, r, r, math.pi, 3 * math.pi / 2)
            context.close_path()
            context.fill()
        return True

    def _select_device(self, kind: str, device_id: str):
        if (self.updating or not any(d['id'] == device_id and d.get('available', True)
                                    for d in self.pickers[kind].devices)):
            return
        self.on_device(kind, device_id)

    def popup(self):
        self.anchor.set_has_tooltip(False)
        display = self.anchor.get_display()
        if display is not None:
            Gtk.Tooltip.trigger_tooltip_query(display)
        self.popover.show_all()
        monitor = self.anchor.get_display().get_monitor_at_window(self.anchor.get_window())
        if monitor:
            space = monitor.get_geometry().height - self.popover.get_preferred_height()[1] - 64
            for picker in self.pickers.values():
                picker.scroller.set_max_content_height(max(36, min(216, space)))
        self.popover.popup()

    def popdown(self):
        self.popover.popdown()

    def update(self, data: dict):
        self.updating = True
        try:
            for kind in ('sink', 'source'):
                group = data.get(kind) or {}
                selected = group.get('selected')
                has_selected = selected is not None and selected.get('available', True)
                volume = selected['volume'] if has_selected else None
                muted = bool(selected['mute']) if has_selected else False

                self.confirmed[kind] = volume or 0
                scale = self.scales[kind]
                btn = self.mute_buttons[kind]
                for control in (scale, btn):
                    control.set_sensitive(has_selected)
                    control.set_opacity(1.0 if has_selected else 0.45)
                if kind in self.dragging and (not has_selected or self.dragging[kind] != selected['id']):
                    self.dragging[kind] = None
                if not self.dragging.get(kind):
                    scale.set_value(volume or 0)
                self._set_mute_visual(kind, muted, volume)
                self.pickers[kind].update(group)

            cam_group = data.get('webcam') or {}
            sink = data.get('sink') or {}
            sink_testing = bool(sink.get('testing'))
            sink_stage = (sink.get('test_stage') or '').strip()
            sink_run_label = f'Stop test · {sink_stage}' if sink_stage else 'Stop test'
            self.output_test_row.set_visible(bool(sink.get('can_test')))
            self.output_test_button.set_label(sink_run_label if sink_testing else 'Test speakers')
            self.output_test_button.set_sensitive(
                sink_testing or (self.output_scale.get_sensitive() and not self.muted_state['sink'])
            )

            source = data.get('source') or {}
            testing = bool(source.get('testing'))
            auto_leveling = bool(source.get('auto_leveling')) and testing
            self.auto_leveling = auto_leveling
            can_run = self.input_scale.get_sensitive() and not self.muted_state['source']
            self.test_row.set_visible(bool(source.get('can_test')))
            self.test_button.set_label(
                'Stop · Speak…' if auto_leveling else ('Stop test' if testing else 'Test microphone')
            )
            self.test_row.set_child_packing(self.test_button, not testing, not testing, 0, Gtk.PackType.START)
            self.test_button.set_sensitive(testing or can_run)
            self.auto_level_button.set_visible(bool(source.get('can_test')) and not testing)
            self.auto_level_button.set_sensitive(can_run)
            self.signal.set_visible(testing)
            if not testing:
                self.signal.set_value(0)
                self.last_peak = self.hold = self.peak = 0
            self.webcam_picker.update(cam_group, fallback_icon='camera-disabled')
            cap_info = data.get('captions') if isinstance(data.get('captions'), dict) else {}
            cap_on = bool(cap_info.get('enabled', False))
            cap_sub = str(cap_info.get('subtitle') or ('On · System Audio' if cap_on else 'Off · Super+Shift+C'))
            self.captions_enabled = cap_on
            self.captions_button.set_active(cap_on)
            self.captions_status_label.set_text(cap_sub)
            self.captions_button.get_accessible().set_name(f'Live Captions, {cap_sub}')
        finally:
            self.updating = False
