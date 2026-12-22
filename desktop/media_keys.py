# SPDX-License-Identifier: GPL-2.0-or-later
"""Hardware media/function key bridge, MPRIS2 playback control, and themed Wayland OSD."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import socket
import subprocess
import time

try:
    import cairo
except ImportError:  # pragma: no cover - headless unit env without pycairo
    cairo = None

try:
    import gi
    gi.require_version('Gtk', '3.0')
    gi.require_version('Gdk', '3.0')
    gi.require_version('GtkLayerShell', '0.1')
    gi.require_version('PangoCairo', '1.0')
    from gi.repository import Gdk, Gio, GLib, Gtk, GtkLayerShell as Layer, Pango, PangoCairo
except (ImportError, ValueError):  # pragma: no cover - headless unit env without GTK
    Gdk = Gio = GLib = Gtk = Layer = Pango = PangoCairo = None

from appearance import DEFAULT_ACCENT, DEFAULT_FONT_FAMILY, compute_palette
import power


def _run_command(*args, timeout: int = 5) -> str:
    return subprocess.check_output(
        args,
        text=True,
        errors='replace',
        timeout=timeout,
        stderr=subprocess.PIPE,
        env=dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1'),
    ).strip()


def _audio_devices(kind: str, *, runner=_run_command) -> dict:
    """List PulseAudio/PipeWire sinks or microphone sources (excluding monitors)."""
    default = runner('pactl', 'get-default-' + kind)
    available = []
    for item in json.loads(runner('pactl', '--format=json', 'list', kind + 's')):
        name = item['name']
        if kind == 'source' and (
            name.endswith('.monitor')
            or item.get('properties', {}).get('device.class') == 'monitor'
            or item.get('monitor_of_sink') not in (None, 'n/a', 4294967295)
        ):
            continue
        vol_map = item.get('volume') or {}
        raw_vol = max((v.get('value', 0) for v in vol_map.values()), default=0)
        percent = max(0, min(100, round(raw_vol * 100 / 65536)))
        available.append(dict(
            id=name,
            label=item.get('description') or name,
            volume=percent,
            mute=bool(item.get('mute')),
        ))
    selected = next((d for d in available if d['id'] == default), None)
    return dict(devices=available, selected=selected)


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


def _sound_tooltip(data: dict) -> str:
    vol = data.get('volume')
    if vol is None:
        return 'Sound unavailable'
    if data.get('mute') or not vol:
        return 'Sound: Muted'
    return f'Sound: {vol}%'

VOLUME_STEP = 5
FINE_STEP = 1
BRIGHTNESS_STEP = 5
KBD_STEP = 10
OSD_TIMEOUT_MS = 1600
OPTIMISTIC_TTL = 2.5
BRIGHTNESS_REPEAT_DEBOUNCE_MS = 35
DISPLAYS_SETTINGS_PAGE = 3

OSD_WIDTH = 284
OSD_HEIGHT = 74
OSD_RADIUS = 18
SHADOW_TOP = 14
SHADOW_SIDE = 22
SHADOW_BOTTOM = 24
OSD_PAD_X = 18
ICON_SIZE = 26
BAR_HEIGHT = 6

VALID_ACTIONS = frozenset({
    'now-playing',
    'volume-up',
    'volume-up-fine',
    'volume-down',
    'volume-down-fine',
    'volume-mute',
    'mic-mute',
    'brightness-up',
    'brightness-up-fine',
    'brightness-down',
    'brightness-down-fine',
    'kbd-brightness-up',
    'kbd-brightness-down',
    'kbd-brightness-toggle',
    'media-play-pause',
    'media-pause',
    'media-stop',
    'media-next',
    'media-prev',
    'display-settings',
})


@dataclass(frozen=True)
class OsdState:
    icon: str
    title: str
    value_text: str = ''
    level: float | None = None
    muted: bool = False
    subtitle: str = ''


def _rgb(color: tuple[int, int, int]) -> tuple[float, float, float]:
    return (color[0] / 255.0, color[1] / 255.0, color[2] / 255.0)


def _rounded_rect(ctx, x: float, y: float, w: float, h: float, r: float) -> None:
    r = max(0.0, min(r, w / 2.0, h / 2.0))
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    ctx.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    ctx.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    ctx.close_path()


def step_volume(current: int, muted: bool, delta: int) -> tuple[int, bool]:
    """Compute next (volume_percent, muted) for a volume key press."""
    base = max(0, min(100, int(round(current))))
    if delta > 0:
        new_vol = max(0, min(100, base + delta))
        if muted:
            if new_vol == 0:
                new_vol = min(100, delta)
            return new_vol, False
        return new_vol, False
    new_vol = max(0, min(100, base + delta))
    return new_vol, bool(muted)


def step_brightness(current_percent: int, delta: int, *, maximum: int = 100) -> int:
    """Compute next display brightness percentage (1..100), guaranteeing motion on coarse hardware."""
    base = max(1, min(100, int(round(current_percent))))
    step = int(delta)
    if abs(step) > 1 and maximum > 0 and maximum < 20:
        min_step = math.ceil(100 / maximum)
        step = max(step, min_step) if step > 0 else -max(abs(step), min_step)
    return max(1, min(100, base + step))


def step_kbd_backlight(
    current_percent: int,
    raw: int,
    maximum: int,
    direction: str,
    last_nonzero: int = 100,
) -> tuple[int, int]:
    """Compute next (percent, last_nonzero) for a keyboard backlight key press."""
    remembered = max(1, min(100, int(last_nonzero or 100)))
    cur = max(0, min(100, int(round(current_percent))))
    if direction == 'toggle':
        if cur > 0:
            return 0, cur
        return remembered, remembered

    if maximum > 0 and maximum <= 10:
        cur_raw = max(0, min(maximum, int(raw)))
        next_raw = cur_raw + (1 if direction == 'up' else -1)
        next_raw = max(0, min(maximum, next_raw))
        next_pct = 0 if next_raw == 0 else max(1, min(100, round(next_raw * 100 / maximum)))
    else:
        delta = KBD_STEP if direction == 'up' else -KBD_STEP
        next_pct = max(0, min(100, cur + delta))

    return next_pct, (next_pct if next_pct > 0 else remembered)


def select_mpris_player(players: list[dict], preferred: str | None = None) -> dict | None:
    """Pick the best MPRIS2 player to receive a playback key event."""
    def priority(player):
        status = player.get('status')
        rank = {'Playing': 0, 'Paused': 1}.get(status, 2)
        recent = player.get('started', 0) if rank == 0 else int(player.get('bus_name') == preferred)
        return rank, -recent, player.get('bus_name', '')

    return min((p for p in players if p.get('can_control', True)), key=priority, default=None)


def format_mpris_subtitle(player: dict) -> str:
    """Build a concise OSD subtitle from MPRIS metadata or player identity."""
    title = (player.get('title') or '').strip()
    artist = (player.get('artist') or '').strip()
    identity = (player.get('identity') or '').strip()
    if title and artist:
        return f'{artist} — {title}'
    return title or identity


class MprisController:
    """Lightweight MPRIS2 session-bus client using Gio.DBus (no external playerctl dependency)."""

    PREFIX = 'org.mpris.MediaPlayer2.'
    OBJ_PATH = '/org/mpris/MediaPlayer2'
    PLAYER_IFACE = 'org.mpris.MediaPlayer2.Player'
    ROOT_IFACE = 'org.mpris.MediaPlayer2'
    PROPS_IFACE = 'org.freedesktop.DBus.Properties'

    def __init__(self, *, bus_getter=None, timeout_ms: int = 500):
        self._bus_getter = bus_getter
        self._timeout_ms = timeout_ms
        self._last_bus_name: str | None = None
        self._started = {}
        self.pinned = None
        self._watch = None
        if Gio is not None and GLib is not None and bus_getter is None:
            bus = self._bus()
            if bus:
                token = bus.signal_subscribe(None, self.PROPS_IFACE, 'PropertiesChanged',
                    self.OBJ_PATH, self.PLAYER_IFACE, Gio.DBusSignalFlags.NONE, self._changed)
                self._watch = (bus, token)

    def _changed(self, bus, sender, path, interface, signal, params):
        status = params.unpack()[1].get('PlaybackStatus')
        if status == 'Playing':
            self._started.setdefault(sender, time.monotonic_ns())
        elif status:
            self._started.pop(sender, None)

    def shutdown(self):
        if self._watch:
            bus, token = self._watch
            bus.signal_unsubscribe(token)
            self._watch = None

    def _bus(self):
        if self._bus_getter is not None:
            return self._bus_getter()
        if Gio is None:
            return None
        try:
            return Gio.bus_get_sync(Gio.BusType.SESSION, None)
        except GLib.Error:
            return None

    def _call(self, bus, dest: str, path: str, iface: str, method: str, params=None):
        return bus.call_sync(
            dest, path, iface, method, params, None,
            Gio.DBusCallFlags.NONE, self._timeout_ms, None,
        )

    def discover_players(self) -> list[dict]:
        bus = self._bus()
        if bus is None:
            return []
        try:
            res = self._call(
                bus, 'org.freedesktop.DBus', '/org/freedesktop/DBus',
                'org.freedesktop.DBus', 'ListNames',
            )
            names = sorted(n for n in res.unpack()[0] if n.startswith(self.PREFIX))
        except Exception:
            return []

        players: list[dict] = []
        for bus_name in names:
            try:
                owner = self._call(bus, 'org.freedesktop.DBus', '/org/freedesktop/DBus',
                    'org.freedesktop.DBus', 'GetNameOwner', GLib.Variant('(s)', (bus_name,))).unpack()[0]
                props_var = self._call(
                    bus, owner, self.OBJ_PATH, self.PROPS_IFACE, 'GetAll',
                    GLib.Variant('(s)', (self.PLAYER_IFACE,)),
                )
                props = props_var.unpack()[0]
            except Exception:
                continue

            identity = ''
            try:
                id_var = self._call(
                    bus, owner, self.OBJ_PATH, self.PROPS_IFACE, 'Get',
                    GLib.Variant('(ss)', (self.ROOT_IFACE, 'Identity')),
                )
                val = id_var.unpack()[0]
                if isinstance(val, str):
                    identity = val
            except Exception:
                pass

            meta = props.get('Metadata') or {}
            if not isinstance(meta, dict):
                continue
            title = meta.get('xesam:title') if isinstance(meta.get('xesam:title'), str) else ''
            raw_artist = meta.get('xesam:artist')
            if isinstance(raw_artist, (list, tuple)):
                artist = ', '.join(str(a).strip() for a in raw_artist if str(a).strip())
            elif isinstance(raw_artist, str):
                artist = raw_artist.strip()
            else:
                artist = ''

            players.append({
                'bus_name': bus_name, 'owner': owner, 'started': self._started.get(owner, 0),
                'capabilities': props,
                'status': str(props.get('PlaybackStatus') or 'Stopped'),
                'can_control': bool(props.get('CanControl', True)),
                'title': title,
                'artist': artist,
                'identity': identity or bus_name[len(self.PREFIX):].split('.')[0].capitalize(),
            })
        return players

    def choose(self, players):
        if self.pinned:
            for player in players:
                if player.get('owner') == self.pinned and player['can_control']:
                    return player
            self.pinned = None
        return select_mpris_player(players, preferred=self._last_bus_name)

    def control(self, action: str) -> OsdState:
        pinned = self.pinned
        players = self.discover_players()
        target = self.choose(players)
        if pinned and (not target or target.get('owner') != pinned):
            return OsdState(icon='media-playback-start', title='Player unavailable', muted=True)
        if target is None:
            icon_map = {
                'media-play-pause': 'media-playback-start',
                'media-pause': 'media-playback-pause',
                'media-stop': 'media-playback-stop',
                'media-next': 'media-skip-forward',
                'media-prev': 'media-skip-backward',
            }
            return OsdState(
                icon=icon_map.get(action, 'media-playback-start'),
                title='Media',
                subtitle='No active media player',
                muted=True,
            )

        status = target['status']
        if action == 'media-play-pause':
            method = 'PlayPause'
            if status == 'Playing':
                icon, title = 'media-playback-pause', 'Paused'
            else:
                icon, title = 'media-playback-start', 'Playing'
        elif action == 'media-pause':
            method, icon, title = 'Pause', 'media-playback-pause', 'Paused'
        elif action == 'media-stop':
            method, icon, title = 'Stop', 'media-playback-stop', 'Stopped'
        elif action == 'media-next':
            method, icon, title = 'Next', 'media-skip-forward', 'Next Track'
        elif action == 'media-prev':
            method, icon, title = 'Previous', 'media-skip-backward', 'Previous Track'
        else:
            return OsdState(icon='media-playback-start', title='Media', muted=True)

        capability = {'Next': 'CanGoNext', 'Previous': 'CanGoPrevious', 'Pause': 'CanPause',
                      'PlayPause': 'CanPause' if status == 'Playing' else 'CanPlay'}.get(method)
        if capability and not target.get('capabilities', {}).get(capability, True):
            return OsdState(icon=icon, title='Unavailable', subtitle=format_mpris_subtitle(target), muted=True)

        bus = self._bus()
        if bus is None:
            return OsdState(icon=icon, title=title, subtitle='Session bus unavailable', muted=True)

        try:
            self._call(bus, target.get('owner', target['bus_name']), self.OBJ_PATH, self.PLAYER_IFACE, method)
            self._last_bus_name = target['bus_name']
        except Exception:
            return OsdState(icon=icon, title=title, subtitle='Player did not respond', muted=True)

        return OsdState(
            icon=icon,
            title=title,
            subtitle=format_mpris_subtitle(target),
        )


def _draw_fallback_icon(ctx, icon_name: str, x: float, y: float, size: float, rgba) -> None:
    """Minimal geometric Cairo fallback if Gtk.IconTheme cannot load a symbolic icon."""
    ctx.save()
    ctx.set_source_rgba(*rgba)
    ctx.set_line_width(2.0)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    cx, cy = x + size / 2.0, y + size / 2.0
    if 'brightness' in icon_name:
        r = size * 0.22
        ctx.arc(cx, cy, r, 0, math.tau)
        ctx.fill()
        for idx in range(8):
            ang = idx * math.pi / 4.0
            ctx.move_to(cx + math.cos(ang) * (r + 3.0), cy + math.sin(ang) * (r + 3.0))
            ctx.line_to(cx + math.cos(ang) * (r + 5.8), cy + math.sin(ang) * (r + 5.8))
            ctx.stroke()
    elif 'microphone' in icon_name:
        _rounded_rect(ctx, cx - 3.5, y + 3.0, 7.0, 12.0, 3.5)
        ctx.fill()
        ctx.arc(cx, y + 12.0, 6.5, 0, math.pi)
        ctx.stroke()
        ctx.move_to(cx, y + 18.5)
        ctx.line_to(cx, y + 22.5)
        ctx.stroke()
        if 'muted' in icon_name:
            ctx.move_to(x + 4.0, y + 4.0)
            ctx.line_to(x + size - 4.0, y + size - 4.0)
            ctx.stroke()
    elif 'media-playback-pause' in icon_name:
        _rounded_rect(ctx, cx - 6.0, y + 5.0, 4.0, size - 10.0, 1.5)
        ctx.fill()
        _rounded_rect(ctx, cx + 2.0, y + 5.0, 4.0, size - 10.0, 1.5)
        ctx.fill()
    elif 'media-playback-start' in icon_name:
        ctx.move_to(cx - 5.0, y + 5.0)
        ctx.line_to(cx + 8.0, cy)
        ctx.line_to(cx - 5.0, y + size - 5.0)
        ctx.close_path()
        ctx.fill()
    else:
        # Speaker cone
        ctx.move_to(x + 4.0, cy - 3.5)
        ctx.line_to(x + 9.0, cy - 3.5)
        ctx.line_to(x + 14.5, y + 5.0)
        ctx.line_to(x + 14.5, y + size - 5.0)
        ctx.line_to(x + 9.0, cy + 3.5)
        ctx.line_to(x + 4.0, cy + 3.5)
        ctx.close_path()
        ctx.fill()
        if 'muted' in icon_name:
            ctx.move_to(x + 17.5, cy - 3.5)
            ctx.line_to(x + 23.0, cy + 3.5)
            ctx.move_to(x + 23.0, cy - 3.5)
            ctx.line_to(x + 17.5, cy + 3.5)
            ctx.stroke()
        else:
            ctx.arc(x + 15.0, cy, 4.5, -0.7, 0.7)
            ctx.stroke()
            ctx.arc(x + 15.0, cy, 8.0, -0.7, 0.7)
            ctx.stroke()
    ctx.restore()


def _load_symbolic_surface(icon_name: str, size: int, scale: int, rgba):
    """Render an Adwaita symbolic icon tinted to the exact RGBA foreground color."""
    if Gtk is None or Gdk is None:
        return None
    theme = Gtk.IconTheme.get_default()
    if theme is None:
        return None
    full_name = icon_name if icon_name.endswith('-symbolic') else f'{icon_name}-symbolic'
    info = theme.lookup_icon_for_scale(
        full_name, size, max(1, scale),
        Gtk.IconLookupFlags.FORCE_SYMBOLIC | Gtk.IconLookupFlags.FORCE_SIZE,
    )
    if info is None:
        return None
    fg = Gdk.RGBA(rgba[0], rgba[1], rgba[2], rgba[3])
    try:
        pixbuf, _ = info.load_symbolic(fg, fg, fg, fg)
    except GLib.Error:
        return None
    if pixbuf is None:
        return None
    surf = Gdk.cairo_surface_create_from_pixbuf(pixbuf, max(1, scale), None)
    return surf


def render_osd(
    ctx,
    state: OsdState,
    *,
    scheme: str = 'light',
    accent: str = DEFAULT_ACCENT,
    tinted: bool = False,
    palette: dict | None = None,
    font_family: str = DEFAULT_FONT_FAMILY,
    scale: int = 1,
) -> None:
    """Render the frosted-glass LumenStep media OSD pill onto a Cairo context."""
    if palette is None:
        palette = compute_palette(scheme, accent, tinted)
    is_dark = palette.get('scheme', scheme) == 'dark'
    fg_primary = _rgb(palette.get('fg_primary') or ((239, 243, 251) if is_dark else (25, 34, 55)))
    fg_secondary = _rgb(palette.get('fg_secondary') or ((168, 180, 204) if is_dark else (89, 103, 130)))
    surface_rgb = _rgb(palette.get('card_bg') or ((30, 36, 48) if is_dark else (250, 251, 255)))
    border_rgb = _rgb(palette.get('card_border') or ((64, 74, 96) if is_dark else (203, 211, 224)))
    accent_rgb = _rgb(palette.get('accent') or (22, 108, 228))

    cx = float(SHADOW_SIDE)
    cy = float(SHADOW_TOP)
    cw = float(OSD_WIDTH)
    ch = float(OSD_HEIGHT)

    ctx.save()
    ctx.set_operator(cairo.OPERATOR_CLEAR)
    ctx.paint()
    ctx.set_operator(cairo.OPERATOR_OVER)

    # Soft layered drop shadow matching switcher.py and unresponsive.py.
    shadows = (
        (12, 9, 0.04 if not is_dark else 0.13),
        (7, 5, 0.06 if not is_dark else 0.17),
        (3, 2, 0.075 if not is_dark else 0.21),
    )
    for spread, dy, alpha in shadows:
        _rounded_rect(
            ctx,
            cx - spread, cy - spread + dy,
            cw + 2 * spread, ch + 2 * spread,
            OSD_RADIUS + spread * 0.4,
        )
        ctx.set_source_rgba(0.03, 0.05, 0.10, alpha)
        ctx.fill()

    # Frosted-glass pill body.
    _rounded_rect(ctx, cx, cy, cw, ch, OSD_RADIUS)
    grad = cairo.LinearGradient(0, cy, 0, cy + ch)
    if is_dark:
        grad.add_color_stop_rgba(0, *surface_rgb, 0.92)
        grad.add_color_stop_rgba(1, *surface_rgb, 0.96)
    else:
        grad.add_color_stop_rgba(0, *surface_rgb, 0.95)
        grad.add_color_stop_rgba(1, *surface_rgb, 0.92)
    ctx.set_source(grad)
    ctx.fill_preserve()

    # Outer crisp rim.
    ctx.set_line_width(1.0)
    if is_dark:
        ctx.set_source_rgba(1.0, 1.0, 1.0, 0.14)
    else:
        ctx.set_source_rgba(*border_rgb, 0.72)
    ctx.stroke()

    # Inner highlight hairline.
    _rounded_rect(ctx, cx + 1.0, cy + 1.0, cw - 2.0, ch - 2.0, OSD_RADIUS - 1.0)
    ctx.set_line_width(1.0)
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.08 if is_dark else 0.55)
    ctx.stroke()

    # Symbolic icon on left.
    icon_rgba = (*fg_secondary, 0.85) if state.muted else (*fg_primary, 0.96)
    ix = cx + OSD_PAD_X
    iy = cy + (ch - ICON_SIZE) / 2.0
    icon_surf = _load_symbolic_surface(state.icon, ICON_SIZE, scale, icon_rgba)
    if icon_surf is not None:
        ctx.save()
        ctx.translate(ix, iy)
        ctx.set_source_surface(icon_surf, 0, 0)
        ctx.paint()
        ctx.restore()
    else:
        _draw_fallback_icon(ctx, state.icon, ix, iy, float(ICON_SIZE), icon_rgba)

    # Content region to the right of the icon.
    tx = ix + ICON_SIZE + 14.0
    tw = cx + cw - OSD_PAD_X - tx
    top_y = cy + 16.0

    # Title label (left) and optional value label (right).
    val_w = 0.0
    if state.value_text and PangoCairo is not None:
        v_layout = PangoCairo.create_layout(ctx)
        v_layout.set_font_description(Pango.FontDescription(f'{font_family} Medium 12.5px'))
        v_layout.set_text(state.value_text, -1)
        _, v_ext = v_layout.get_pixel_extents()
        val_w = float(v_ext.width) + 8.0
        ctx.set_source_rgba(*fg_secondary, 0.94)
        ctx.move_to(tx + tw - v_ext.width, top_y + 0.5)
        PangoCairo.show_layout(ctx, v_layout)

    if PangoCairo is not None:
        t_layout = PangoCairo.create_layout(ctx)
        t_layout.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 13px'))
        t_layout.set_width(int(max(20.0, tw - val_w) * Pango.SCALE))
        t_layout.set_ellipsize(Pango.EllipsizeMode.END)
        t_layout.set_text(state.title, -1)
        ctx.set_source_rgba(*fg_primary, 0.98)
        ctx.move_to(tx, top_y)
        PangoCairo.show_layout(ctx, t_layout)

    # Progress bar or subtitle on the lower row.
    if state.level is not None:
        bar_y = cy + ch - 22.0
        _rounded_rect(ctx, tx, bar_y, tw, BAR_HEIGHT, BAR_HEIGHT / 2.0)
        if is_dark:
            ctx.set_source_rgba(1.0, 1.0, 1.0, 0.14)
        else:
            ctx.set_source_rgba(0.08, 0.14, 0.26, 0.12)
        ctx.fill()

        frac = max(0.0, min(1.0, float(state.level)))
        if frac > 0.0:
            fill_w = max(float(BAR_HEIGHT), tw * frac)
            _rounded_rect(ctx, tx, bar_y, fill_w, BAR_HEIGHT, BAR_HEIGHT / 2.0)
            if state.muted:
                ctx.set_source_rgba(*fg_secondary, 0.45)
            else:
                ctx.set_source_rgba(*accent_rgb, 0.96)
            ctx.fill()
    elif state.subtitle and PangoCairo is not None:
        s_layout = PangoCairo.create_layout(ctx)
        s_layout.set_font_description(Pango.FontDescription(f'{font_family} 12px'))
        s_layout.set_width(int(tw * Pango.SCALE))
        s_layout.set_ellipsize(Pango.EllipsizeMode.END)
        s_layout.set_text(state.subtitle, -1)
        ctx.set_source_rgba(*fg_secondary, 0.92)
        ctx.move_to(tx, cy + ch - 29.0)
        PangoCairo.show_layout(ctx, s_layout)

    ctx.restore()


class MediaOsd:
    """Click-through, non-focusing Wayland layer-shell OSD pill."""

    def __init__(self, desktop, surface_factory, *, timeout_ms: int = OSD_TIMEOUT_MS):
        self.desktop = desktop
        self.timeout_ms = timeout_ms
        self.state: OsdState | None = None
        self._hide_timer: int = 0
        self.surface_w = OSD_WIDTH + 2 * SHADOW_SIDE
        self.surface_h = OSD_HEIGHT + SHADOW_TOP + SHADOW_BOTTOM

        edge = Layer.Edge
        self.window = surface_factory('osd', Layer.Layer.OVERLAY, [edge.BOTTOM])
        Layer.set_exclusive_zone(self.window, -1)
        Layer.set_keyboard_mode(self.window, Layer.KeyboardMode.NONE)
        Layer.set_margin(self.window, edge.BOTTOM, 104)
        self.window.set_app_paintable(True)
        self.window.set_decorated(False)
        self.window.set_resizable(False)
        self.window.set_accept_focus(False)
        self.window.set_size_request(self.surface_w, self.surface_h)
        self.window.connect('realize', self._make_click_through)
        self.window.connect('map', self._make_click_through)

        self.area = Gtk.DrawingArea()
        self.area.set_size_request(self.surface_w, self.surface_h)
        self.area.connect('draw', self._on_draw)
        self.window.add(self.area)
        self.area.show()

    def _make_click_through(self, *_):
        if cairo is None:
            return
        empty = cairo.Region()
        self.window.input_shape_combine_region(empty)
        gdk_win = self.window.get_window()
        if gdk_win is not None:
            gdk_win.input_shape_combine_region(empty, 0, 0)

    def _theme_params(self) -> dict:
        settings = getattr(self.desktop, 'settings', None)
        appearance = getattr(settings, 'appearance', None)
        if appearance is not None:
            state = appearance.state
            scheme = appearance.effective_scheme()
            accent = state.get('accent', DEFAULT_ACCENT)
            tinted = bool(state.get('tinted', False))
            font_family = state.get('font_family', DEFAULT_FONT_FAMILY)
            return dict(scheme=scheme, accent=accent, tinted=tinted, font_family=font_family)
        return dict(scheme='light', accent=DEFAULT_ACCENT, tinted=False, font_family=DEFAULT_FONT_FAMILY)

    def _on_draw(self, widget, ctx):
        if self.state is None:
            return False
        scale = max(1, widget.get_scale_factor())
        params = self._theme_params()
        render_osd(ctx, self.state, scale=scale, **params)
        return True

    def show(self, state: OsdState) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers:
            layers.show_osd(state, self.timeout_ms)
            return
        self.state = state
        if self._hide_timer:
            GLib.source_remove(self._hide_timer)
            self._hide_timer = 0
        if not self.window.get_visible():
            self.window.show()
            self._make_click_through()
        self.area.queue_draw()
        if self.timeout_ms > 0:
            self._hide_timer = GLib.timeout_add(self.timeout_ms, self._on_timeout)

    def _on_timeout(self) -> bool:
        self._hide_timer = 0
        self.hide()
        return False

    def hide(self) -> None:
        if self._hide_timer:
            GLib.source_remove(self._hide_timer)
            self._hide_timer = 0
        if self.window.get_visible():
            self.window.hide()

    def shutdown(self) -> None:
        self.hide()
        self.window.destroy()


class MediaKeys:
    """Listens on a private Unix datagram socket for media key events and dispatches actions."""

    def __init__(
        self,
        desktop,
        surface_factory,
        *,
        runtime: Path | None = None,
        socket_path: Path | None = None,
        sysfs: Path | None = None,
        audio_enabled: bool | None = None,
        power_enabled: bool | None = None,
        audio_runner=None,
        seat_sender=None,
        mpris: MprisController | None = None,
        osd=None,
        state_file: Path | None = None,
    ):
        self.desktop = desktop
        self.settings = desktop.settings
        self.runtime = Path(runtime) if runtime is not None else Path(
            os.getenv('LUMEN_RUN', os.environ.get('XDG_RUNTIME_DIR', '/tmp'))
        )
        env_sock = os.getenv('LUMEN_MEDIA_KEYS_SOCK', '').strip()
        if socket_path is not None:
            self.socket_path = Path(socket_path)
        elif env_sock:
            self.socket_path = Path(env_sock)
        else:
            self.socket_path = self.runtime / 'media-keys.sock'

        self.sysfs = Path(sysfs) if sysfs is not None else Path(
            os.getenv('LUMEN_POWER_SYSFS', str(power.SYS_ROOT))
        )
        self.audio_enabled = (
            bool(audio_enabled) if audio_enabled is not None
            else bool(os.getenv('LUMEN_MEDIA_KEYS_AUDIO') == '1' or (
                'LUMEN_PERSONAL' in os.environ
                and 'LUMEN_LOGIN' in os.environ
                and ('LUMEN_INSTALLED' in os.environ or 'PULSE_SERVER' in os.environ)
            ))
        )
        self.power_enabled = (
            bool(power_enabled) if power_enabled is not None
            else bool(os.getenv('LUMEN_MEDIA_KEYS_POWER') == '1' or (
                'LUMEN_PERSONAL' in os.environ and 'LUMEN_LOGIN' in os.environ
            ))
        )
        self._audio_runner = audio_runner or _run_command
        self._seat_sender = seat_sender or (
            lambda payload: power.send_seat_control(payload, self.runtime)
        )
        self.mpris = mpris or MprisController()
        from now_playing import NowPlaying
        self.playing = NowPlaying(self)
        self.osd = osd if osd is not None else (
            MediaOsd(desktop, surface_factory) if surface_factory is not None else None
        )
        env_state = os.getenv('LUMEN_MEDIA_KEYS_STATE', '').strip()
        self._state_file = state_file or (Path(env_state) if env_state else None)

        self._pool = ThreadPoolExecutor(max_workers=2)
        self._sock: socket.socket | None = None
        self._io_watch: int | None = None

        # Optimistic state to keep rapid key repeats smooth and monotonic.
        self._opt_sink: tuple[int, bool, float] | None = None
        self._opt_mic_mute: tuple[bool, float] | None = None
        self._opt_brightness: tuple[int, float] | None = None
        self._opt_kbd: tuple[int, float] | None = None
        self._last_nonzero_kbd: int = 100

        # In-flight coalescing for audio and seat brightness commands.
        self._audio_inflight = False
        self._pending_sink_cmd: tuple[str, int, bool] | None = None
        self._pending_mic_cmd: tuple[str, bool] | None = None
        self._brightness_timer: int = 0
        self._pending_brightness: int | None = None
        self._kbd_timer: int = 0
        self._pending_kbd: int | None = None
        self._power_refresh_timer: int = 0
        self._last_brightness_sent: float = 0.0
        self._last_kbd_sent: float = 0.0

        self.last_action: str | None = None
        self.last_osd: OsdState | None = None
        self._bind_socket()

    def _bind_socket(self) -> None:
        self.socket_path.parent.mkdir(parents=True, exist_ok=True)
        try:
            self.socket_path.unlink(missing_ok=True)
        except OSError:
            pass
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        sock.bind(str(self.socket_path))
        os.chmod(self.socket_path, 0o600)
        sock.setblocking(False)
        self._sock = sock
        if GLib is not None:
            self._io_watch = GLib.io_add_watch(
                sock.fileno(), GLib.IO_IN, self._on_socket_readable,
            )

    def _on_socket_readable(self, _fd, _cond) -> bool:
        if self._sock is None:
            return False
        while True:
            try:
                raw = self._sock.recv(128)
            except BlockingIOError:
                break
            except OSError:
                break
            action = raw.decode('ascii', errors='ignore').strip()
            if action:
                self.handle(action)
        return True

    def _show_osd(self, state: OsdState) -> None:
        self.last_osd = state
        if self.osd is not None:
            self.osd.show(state)
        if self._state_file is not None:
            try:
                payload = {
                    'action': self.last_action,
                    'icon': state.icon,
                    'title': state.title,
                    'value_text': state.value_text,
                    'level': state.level,
                    'muted': state.muted,
                    'subtitle': state.subtitle,
                }
                self._state_file.write_text(json.dumps(payload), encoding='utf-8')
            except OSError:
                pass

    def handle(self, action: str) -> bool:
        """Handle one validated media-key action."""
        if action not in VALID_ACTIONS:
            return False
        self.last_action = action

        if action == 'volume-up':
            self._handle_volume_step(VOLUME_STEP)
        elif action == 'volume-up-fine':
            self._handle_volume_step(FINE_STEP)
        elif action == 'volume-down':
            self._handle_volume_step(-VOLUME_STEP)
        elif action == 'volume-down-fine':
            self._handle_volume_step(-FINE_STEP)
        elif action == 'volume-mute':
            self._handle_volume_mute()
        elif action == 'mic-mute':
            self._handle_mic_mute()
        elif action == 'brightness-up':
            self._handle_brightness_step(BRIGHTNESS_STEP)
        elif action == 'brightness-up-fine':
            self._handle_brightness_step(FINE_STEP)
        elif action == 'brightness-down':
            self._handle_brightness_step(-BRIGHTNESS_STEP)
        elif action == 'brightness-down-fine':
            self._handle_brightness_step(-FINE_STEP)
        elif action == 'kbd-brightness-up':
            self._handle_kbd_backlight('up')
        elif action == 'kbd-brightness-down':
            self._handle_kbd_backlight('down')
        elif action == 'kbd-brightness-toggle':
            self._handle_kbd_backlight('toggle')
        elif action == 'now-playing':
            self.playing.show()
        elif action.startswith('media-'):
            self._handle_mpris(action)
        elif action == 'display-settings':
            self.settings.show(DISPLAYS_SETTINGS_PAGE)
        return True

    # ---- Audio volume & mute ----

    def _current_sink_state(self) -> tuple[str, int | None, bool]:
        data = self.settings.data or {}
        sink = (data.get('sink') or {}).get('selected')
        target = sink['id'] if sink and sink.get('id') else '@DEFAULT_SINK@'
        now = time.monotonic()
        if self._opt_sink is not None and (now - self._opt_sink[2]) < OPTIMISTIC_TTL:
            return target, self._opt_sink[0], self._opt_sink[1]
        vol = sink['volume'] if sink and sink.get('volume') is not None else data.get('volume')
        mute = bool(sink['mute']) if sink else bool(data.get('mute'))
        return target, vol, mute

    def _apply_optimistic_sink(self, volume: int, muted: bool) -> None:
        self._opt_sink = (volume, muted, time.monotonic())
        data = self.settings.data
        data['volume'] = volume
        data['mute'] = muted
        sink = (data.get('sink') or {}).get('selected')
        if isinstance(sink, dict):
            sink['volume'] = volume
            sink['mute'] = muted
        self.settings.revision += 1
        sound_btn = getattr(self.settings, 'sound', None)
        if sound_btn is not None and Gtk is not None:
            icon_name = volume_icon_name(volume, muted, kind='sink') + '-symbolic'
            sound_btn.set_image(Gtk.Image.new_from_icon_name(icon_name, Gtk.IconSize.MENU))
            sound_btn.set_tooltip_text(_sound_tooltip(data))
        popover = getattr(self.settings, 'media_popover', None)
        if popover is not None:
            popover.update(data)
        else:
            sliders = getattr(self.settings, 'sliders', None)
            mutes = getattr(self.settings, 'mutes', None)
            if sliders is not None or mutes is not None:
                prev_updating = getattr(self.settings, 'updating', False)
                self.settings.updating = True
                try:
                    for s in sliders or ():
                        s.set_value(volume)
                    for m in mutes or ():
                        m.set_active(muted)
                finally:
                    self.settings.updating = prev_updating
        if getattr(self.settings, 'channel', None):
            self.settings.publish()

    def _handle_volume_step(self, delta: int) -> None:
        if not self.audio_enabled:
            self._show_osd(OsdState(
                icon='audio-volume-muted',
                title='Volume',
                subtitle='Audio unavailable in this session',
                muted=True,
            ))
            return

        target, vol, muted = self._current_sink_state()
        if vol is None:
            # First press before initial audio probe completed: query live or nudge @DEFAULT_SINK@.
            self._nudge_unknown_sink(delta)
            return

        new_vol, new_muted = step_volume(vol, muted, delta)
        self._apply_optimistic_sink(new_vol, new_muted)
        self._enqueue_audio_cmd(sink=(target, new_vol, new_muted, True))
        self._show_osd(OsdState(
            icon=volume_icon_name(new_vol, new_muted, kind='sink'),
            title='Volume',
            value_text='Muted' if new_muted else f'{new_vol}%',
            level=new_vol / 100.0,
            muted=new_muted or new_vol == 0,
        ))

    def _handle_volume_mute(self) -> None:
        if not self.audio_enabled:
            self._show_osd(OsdState(
                icon='audio-volume-muted',
                title='Volume',
                subtitle='Audio unavailable in this session',
                muted=True,
            ))
            return

        target, vol, muted = self._current_sink_state()
        if vol is None:
            self._nudge_unknown_sink(None)
            return

        new_muted = not muted
        self._apply_optimistic_sink(vol, new_muted)
        self._enqueue_audio_cmd(sink=(target, vol, new_muted, False))
        self._show_osd(OsdState(
            icon=volume_icon_name(vol, new_muted, kind='sink'),
            title='Volume',
            value_text='Muted' if new_muted else f'{vol}%',
            level=vol / 100.0,
            muted=new_muted or vol == 0,
        ))

    def _nudge_unknown_sink(self, delta: int | None) -> None:
        def work():
            try:
                info = _audio_devices('sink', runner=self._audio_runner)
                selected = info.get('selected')
                if not selected:
                    return None
                if delta is None:
                    new_vol, new_muted = selected['volume'], not selected['mute']
                else:
                    new_vol, new_muted = step_volume(selected['volume'], selected['mute'], delta)
                self._audio_runner('pactl', 'set-sink-mute', selected['id'], '1' if new_muted else '0')
                if delta is not None:
                    self._audio_runner('pactl', 'set-sink-volume', selected['id'], f'{new_vol}%')
                return (selected['id'], new_vol, new_muted)
            except (OSError, subprocess.SubprocessError, ValueError, KeyError):
                return None

        def done(fut):
            result = fut.result()
            if result is None:
                self._show_osd(OsdState(
                    icon='audio-volume-muted',
                    title='Volume',
                    subtitle='No audio output available',
                    muted=True,
                ))
                return
            target_id, new_vol, new_muted = result
            self._apply_optimistic_sink(new_vol, new_muted)
            if delta is not None and not new_muted and new_vol > 0:
                play_fb = getattr(self.settings, 'play_output_feedback', None)
                if callable(play_fb):
                    play_fb('volume', sink_id=target_id, volume=new_vol, muted=new_muted)
            self._show_osd(OsdState(
                icon=volume_icon_name(new_vol, new_muted, kind='sink'),
                title='Volume',
                value_text='Muted' if new_muted else f'{new_vol}%',
                level=new_vol / 100.0,
                muted=new_muted or new_vol == 0,
            ))
            self.settings.refresh_once()

        fut = self._pool.submit(work)
        if GLib is not None:
            fut.add_done_callback(lambda f: GLib.idle_add(done, f))
        else:
            done(fut)

    def _current_source_state(self) -> tuple[str, int | None, bool]:
        data = self.settings.data or {}
        source = (data.get('source') or {}).get('selected')
        target = source['id'] if source and source.get('id') else '@DEFAULT_SOURCE@'
        vol = source['volume'] if source and source.get('volume') is not None else data.get('input_volume')
        now = time.monotonic()
        if self._opt_mic_mute is not None and (now - self._opt_mic_mute[1]) < OPTIMISTIC_TTL:
            return target, vol, self._opt_mic_mute[0]
        mute = bool(source['mute']) if source else bool(data.get('input_mute'))
        return target, vol, mute

    def _apply_optimistic_mic(self, muted: bool) -> None:
        self._opt_mic_mute = (muted, time.monotonic())
        data = self.settings.data
        data['input_mute'] = muted
        source = (data.get('source') or {}).get('selected')
        if isinstance(source, dict):
            source['mute'] = muted
        self.settings.revision += 1
        popover = getattr(self.settings, 'media_popover', None)
        if popover is not None:
            popover.update(data)
        sound_btn = getattr(self.settings, 'sound', None)
        if sound_btn is not None:
            sound_btn.set_tooltip_text(_sound_tooltip(data))
        if getattr(self.settings, 'channel', None):
            self.settings.publish()

    def _handle_mic_mute(self) -> None:
        if not self.audio_enabled:
            self._show_osd(OsdState(
                icon='microphone-sensitivity-muted',
                title='Microphone',
                subtitle='Audio unavailable in this session',
                muted=True,
            ))
            return

        target, vol, muted = self._current_source_state()
        if vol is None and target == '@DEFAULT_SOURCE@':
            self._nudge_unknown_source()
            return

        new_muted = not muted
        self._apply_optimistic_mic(new_muted)
        self._enqueue_audio_cmd(mic=(target, new_muted))
        level = min(1.0, max(0.0, vol / 100.0)) if vol is not None else None
        self._show_osd(OsdState(
            icon=volume_icon_name(vol if vol is not None else 100, new_muted, kind='source'),
            title='Microphone',
            value_text='Muted' if new_muted else 'On',
            level=level,
            muted=new_muted,
            subtitle='' if level is not None else ('Microphone muted' if new_muted else 'Microphone active'),
        ))

    def _nudge_unknown_source(self) -> None:
        def work():
            try:
                info = _audio_devices('source', runner=self._audio_runner)
                selected = info.get('selected')
                if not selected:
                    return None
                new_muted = not bool(selected['mute'])
                self._audio_runner('pactl', 'set-source-mute', selected['id'], '1' if new_muted else '0')
                return (selected['volume'], new_muted)
            except (OSError, subprocess.SubprocessError, ValueError, KeyError):
                return None

        def done(fut):
            result = fut.result()
            if result is None:
                self._show_osd(OsdState(
                    icon='microphone-sensitivity-muted',
                    title='Microphone',
                    subtitle='No microphone available',
                    muted=True,
                ))
                return
            vol, new_muted = result
            self._apply_optimistic_mic(new_muted)
            self._show_osd(OsdState(
                icon=volume_icon_name(vol, new_muted, kind='source'),
                title='Microphone',
                value_text='Muted' if new_muted else 'On',
                level=vol / 100.0,
                muted=new_muted,
            ))
            self.settings.refresh_once()

        fut = self._pool.submit(work)
        if GLib is not None:
            fut.add_done_callback(lambda f: GLib.idle_add(done, f))
        else:
            done(fut)

    def _enqueue_audio_cmd(self, *, sink=None, mic=None) -> None:
        if sink is not None:
            self._pending_sink_cmd = sink
        if mic is not None:
            self._pending_mic_cmd = mic
        if not self._audio_inflight:
            self._flush_audio()

    def _flush_audio(self) -> None:
        sink_cmd = self._pending_sink_cmd
        mic_cmd = self._pending_mic_cmd
        self._pending_sink_cmd = None
        self._pending_mic_cmd = None
        if sink_cmd is None and mic_cmd is None:
            self._audio_inflight = False
            self.settings.refresh_once()
            return

        self._audio_inflight = True

        def work():
            sink_ok = False
            if sink_cmd is not None:
                target, vol, muted = sink_cmd[:3]
                try:
                    self._audio_runner('pactl', 'set-sink-mute', target, '1' if muted else '0')
                    self._audio_runner('pactl', 'set-sink-volume', target, f'{vol}%')
                    sink_ok = True
                except (OSError, subprocess.SubprocessError):
                    pass
            if mic_cmd is not None:
                target, muted = mic_cmd
                try:
                    self._audio_runner('pactl', 'set-source-mute', target, '1' if muted else '0')
                except (OSError, subprocess.SubprocessError):
                    pass
            return sink_ok

        def finish(fut):
            sink_ok = not fut.exception() and bool(fut.result())
            if self._pending_sink_cmd is not None or self._pending_mic_cmd is not None:
                self._flush_audio()
            else:
                self._audio_inflight = False
                if sink_ok and sink_cmd is not None and len(sink_cmd) >= 4 and sink_cmd[3]:
                    target, vol, muted, _ = sink_cmd
                    if not muted and vol > 0:
                        play_fb = getattr(self.settings, 'play_output_feedback', None)
                        if callable(play_fb):
                            play_fb('volume', sink_id=target, volume=vol, muted=muted)
                self.settings.refresh_once()

        fut = self._pool.submit(work)
        if GLib is not None:
            fut.add_done_callback(lambda f: GLib.idle_add(finish, f))
        else:
            fut.result()
            finish(fut)

    # ---- Screen & keyboard brightness ----

    def _handle_brightness_step(self, delta: int) -> None:
        bl = power.read_backlight(self.sysfs)
        if bl is None:
            self._show_osd(OsdState(
                icon='display-brightness',
                title='Brightness',
                subtitle='No controllable display backlight',
                muted=True,
            ))
            return

        if not self.power_enabled:
            self._show_osd(OsdState(
                icon='display-brightness',
                title='Brightness',
                value_text=f"{bl['percent']}%",
                subtitle='Requires a personal login session',
                muted=True,
            ))
            return

        now = time.monotonic()
        if self._opt_brightness is not None and (now - self._opt_brightness[1]) < OPTIMISTIC_TTL:
            current = self._opt_brightness[0]
        else:
            current = bl['percent']

        new_percent = step_brightness(current, delta, maximum=bl['max'])
        self._opt_brightness = (new_percent, now)
        self._schedule_brightness_send(new_percent)
        self._show_osd(OsdState(
            icon='display-brightness',
            title='Brightness',
            value_text=f'{new_percent}%',
            level=new_percent / 100.0,
        ))

    def _schedule_brightness_send(self, percent: int) -> None:
        self._pending_brightness = percent
        now = time.monotonic()
        elapsed_ms = (now - self._last_brightness_sent) * 1000.0
        if GLib is None or (not self._brightness_timer and elapsed_ms >= BRIGHTNESS_REPEAT_DEBOUNCE_MS):
            self._send_pending_brightness()
            return
        if self._brightness_timer:
            GLib.source_remove(self._brightness_timer)
        self._brightness_timer = GLib.timeout_add(
            BRIGHTNESS_REPEAT_DEBOUNCE_MS, self._send_pending_brightness,
        )

    def _send_pending_brightness(self) -> bool:
        self._brightness_timer = 0
        percent = self._pending_brightness
        self._pending_brightness = None
        if percent is None:
            return False
        self._last_brightness_sent = time.monotonic()
        try:
            self._seat_sender(f'brightness {percent}'.encode('ascii'))
        except OSError:
            pass
        self._schedule_power_publish()
        return False

    def _handle_kbd_backlight(self, direction: str) -> None:
        kbd = power.read_kbd_backlight(self.sysfs)
        if kbd is None or not self.power_enabled:
            return

        now = time.monotonic()
        if self._opt_kbd is not None and (now - self._opt_kbd[1]) < OPTIMISTIC_TTL:
            current_pct = self._opt_kbd[0]
            current_raw = round(kbd['max'] * current_pct / 100)
        else:
            current_pct = kbd['percent']
            current_raw = kbd['raw']

        new_pct, remembered = step_kbd_backlight(
            current_pct, current_raw, kbd['max'], direction, self._last_nonzero_kbd,
        )
        self._last_nonzero_kbd = remembered
        self._opt_kbd = (new_pct, now)
        self._schedule_kbd_send(new_pct)
        self._show_osd(OsdState(
            icon='keyboard-brightness',
            title='Keyboard',
            value_text='Off' if new_pct == 0 else f'{new_pct}%',
            level=new_pct / 100.0,
            muted=new_pct == 0,
        ))

    def _schedule_kbd_send(self, percent: int) -> None:
        self._pending_kbd = percent
        now = time.monotonic()
        elapsed_ms = (now - self._last_kbd_sent) * 1000.0
        if GLib is None or (not self._kbd_timer and elapsed_ms >= BRIGHTNESS_REPEAT_DEBOUNCE_MS):
            self._send_pending_kbd()
            return
        if self._kbd_timer:
            GLib.source_remove(self._kbd_timer)
        self._kbd_timer = GLib.timeout_add(
            BRIGHTNESS_REPEAT_DEBOUNCE_MS, self._send_pending_kbd,
        )

    def _send_pending_kbd(self) -> bool:
        self._kbd_timer = 0
        percent = self._pending_kbd
        self._pending_kbd = None
        if percent is None:
            return False
        self._last_kbd_sent = time.monotonic()
        try:
            self._seat_sender(f'kbd-brightness {percent}'.encode('ascii'))
        except OSError:
            pass
        return False

    def _schedule_power_publish(self) -> None:
        if GLib is None:
            if getattr(self.settings, 'channel', None):
                self.settings.publish()
            return
        if self._power_refresh_timer:
            GLib.source_remove(self._power_refresh_timer)
        self._power_refresh_timer = GLib.timeout_add(250, self._publish_settings)

    def _publish_settings(self) -> bool:
        self._power_refresh_timer = 0
        if getattr(self.settings, 'channel', None):
            self.settings.publish()
        return False

    # ---- MPRIS media playback ----

    def _handle_mpris(self, action: str) -> None:
        locked = self.runtime / 'locked'
        if locked.exists() and self.playing.preference.exists():
            return

        def done(fut):
            try:
                state = fut.result()
            except Exception:
                state = OsdState(
                    icon='media-playback-start',
                    title='Media',
                    subtitle='No active media player',
                    muted=True,
                )
            if not locked.exists():
                self._show_osd(state)

        fut = self._pool.submit(self.mpris.control, action)
        if GLib is not None:
            fut.add_done_callback(lambda f: GLib.idle_add(done, f))
        else:
            done(fut)

    # ---- Lifecycle ----

    def shutdown(self) -> None:
        if self._io_watch is not None and GLib is not None:
            GLib.source_remove(self._io_watch)
            self._io_watch = None
        for attr in ('_brightness_timer', '_kbd_timer', '_power_refresh_timer'):
            src = getattr(self, attr)
            if src and GLib is not None:
                GLib.source_remove(src)
                setattr(self, attr, 0)
        if self._sock is not None:
            try:
                self._sock.close()
            except OSError:
                pass
            self._sock = None
        try:
            self.socket_path.unlink(missing_ok=True)
        except OSError:
            pass
        if self.osd is not None:
            self.osd.shutdown()
        self.playing.close()
        if isinstance(self.mpris, MprisController):
            self.mpris.shutdown()
        self._pool.shutdown(wait=False)
