# SPDX-License-Identifier: GPL-2.0-or-later
"""Media device discovery, audio/webcam state, and top-panel Media Controls popover."""
from __future__ import annotations

import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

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


def audio_devices(kind: str, *, runner=command) -> dict:
    """List PulseAudio/PipeWire sinks or microphone sources (excluding monitors)."""
    if kind not in ('sink', 'source'):
        raise ValueError(f'Unknown audio device kind: {kind}')
    default = runner('pactl', 'get-default-' + kind)
    available = []
    for item in json.loads(runner('pactl', '--format=json', 'list', kind + 's')):
        name = item['name']
        if kind == 'source' and is_monitor(item):
            continue
        vol_map = item.get('volume') or {}
        raw_vol = max((v.get('value', 0) for v in vol_map.values()), default=0)
        percent = max(0, min(100, round(raw_vol * 100 / 65536)))
        available.append(dict(
            id=name,
            **_route(item),
            index=item.get('index'),
            volume=percent,
            mute=bool(item.get('mute')),
        ))
    _distinguish(available)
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
    if action == 'volume' and isinstance(value, (int, float)) and not isinstance(value, bool):
        level = int(round(value))
        if 0 <= level <= 100:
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


def is_ir_camera(name: str) -> bool:
    """Identify biometric infrared sensors that should not be selected as webcams."""
    return bool(re.search(r'\b(?:IR|Infrared)\b', name or '', re.IGNORECASE))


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
        try:
            raw_name = (entry / 'name').read_text(encoding='utf-8').strip()
        except OSError:
            raw_name = entry.name
        if is_ir_camera(raw_name):
            continue
        name = clean_webcam_name(raw_name)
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
        devices = list(group.get('devices') or [])
        selected = group.get('selected')
        selected_id = selected['id'] if selected else None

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

        for device in devices:
            active = device['id'] == selected_id
            item = Gtk.Button()
            item.get_style_context().add_class('media-device-row')
            if active:
                item.get_style_context().add_class('active')
            item.device_id = device['id']
            item.set_sensitive(device.get('available', True))
            title = device['label'] if item.get_sensitive() else 'Offline · ' + device['label']
            item.get_accessible().set_name(title + (', selected' if active else ''))
            row_box = Gtk.Box(spacing=8)
            check = _symbolic_icon('object-select')
            check.set_opacity(1.0 if active else 0.0)
            name = Gtk.Label(label=title, xalign=0)
            name.set_ellipsize(Pango.EllipsizeMode.END)
            name.set_max_width_chars(28)
            row_box.pack_start(check, False, False, 0)
            row_box.pack_start(name, True, True, 0)
            item.add(row_box)
            item.connect('clicked', lambda _, did=device['id']: self._choose(did))
            self.list_box.pack_start(item, False, False, 0)

        self.list_box.show_all()
        if self.expanded and focused:
            self._focus(focused)


class MediaPopover:
    """Top-panel Media Controls popover: Output, Input, and Webcam selection + volume & mute."""

    def __init__(self, anchor, *, on_volume, on_mute, on_device, on_settings, on_test=None, on_playing=None):
        self.anchor = anchor
        self.on_volume = on_volume
        self.on_mute = on_mute
        self.on_device = on_device
        self.on_settings = on_settings
        self.updating = False
        self.dragging = {}
        self.confirmed = {}
        self.muted_state: dict[str, bool] = {'sink': False, 'source': False}

        self.popover = Gtk.Popover.new(anchor)
        self.popover.set_position(Gtk.PositionType.BOTTOM)
        self.popover.set_constrain_to(Gtk.PopoverConstraint.NONE)
        self.popover.get_style_context().add_class('media-popover')
        self.popover.connect('closed', self._on_closed)
        self.popover.connect('key-press-event', self._on_key_press)

        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10, margin=14)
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
        self.test_button.set_tooltip_text('Measure peaks for up to 9 seconds. Nothing is saved or played.')
        self.test_row.pack_start(self.test_button, False, False, 0)
        self.signal = Gtk.LevelBar.new_for_interval(0, 1)
        self.signal.set_valign(Gtk.Align.CENTER)
        self.signal.set_size_request(120, 16)
        self.signal.connect('draw', self._draw_signal)
        self.last_peak = self.hold = self.peak = 0
        self.signal.get_accessible().set_name('Microphone signal')
        self.test_row.pack_start(self.signal, True, True, 0)
        self.test_row.show_all()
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

        scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 1)
        scale.set_draw_value(False)
        scale.set_hexpand(True)
        scale.set_size_request(150, 32)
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
            if text.isdecimal() and int(text) <= 100:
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
        level = max(0, min(100, round(scale.get_value())))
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

    def step_output_volume(self, delta: int):
        scale = self.scales['sink']
        if not scale.get_sensitive():
            return
        target = max(0, min(100, round(scale.get_value()) + delta))
        scale.set_value(target)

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
            source = data.get('source') or {}
            testing = bool(source.get('testing'))
            self.test_row.set_visible(bool(source.get('can_test')))
            self.test_button.set_label('Stop test' if testing else 'Test microphone')
            self.test_button.set_sensitive(testing or (self.input_scale.get_sensitive() and not self.muted_state['source']))
            self.signal.set_visible(testing)
            if not testing:
                self.signal.set_value(0)
                self.last_peak = self.hold = self.peak = 0
            self.webcam_picker.update(cam_group, fallback_icon='camera-disabled')
        finally:
            self.updating = False
