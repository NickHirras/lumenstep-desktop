# SPDX-License-Identifier: GPL-2.0-or-later
"""Drag-to-tile from Dock/Launcher and Saved Named Tile Pairs ("App Pairs").

Reuses labwc's existing switcher socket (session_windows / restore_view /
focus_view) and overview socket (activate -> tile_focus) with zero compositor
changes.
"""
from __future__ import annotations

from dataclasses import dataclass, field
import os
from pathlib import Path
import time

from gi.repository import Gdk, GLib, Gtk, GtkLayerShell as Layer

TILE_UNIT = 6_000_000
LAYOUT_PAIR = 0
LAYOUT_STACK = 1
LAYOUT_QUARTERS = 2
LAYOUT_WIDE = 3
LAYOUT_NARROW = 4
LAYOUT_THIRDS = 5
LAYOUT_MAIN_LEFT = 6
LAYOUT_MAIN_RIGHT = 7
LAYOUT_FULL = 8

COMPACT_MIN = 320
TILE_EDGE = 8
TILE_CORNER = 32
PANEL_TOP_DEFAULT = 36
DOCK_BOTTOM_DEFAULT = 80
PAIR_KEY_PREFIX = 'pair:'
LAUNCH_TIMEOUT_SECONDS = 8.0
NOTICE_DURATION_MS = 3500
SETTLE_DELAY_MS = 140
VERIFY_DELAY_MS = 180

# Exact mirror of desktop/tile-geometry.h
LAYOUTS: dict[int, tuple[str, tuple[tuple[int, int, int, int, str], ...]]] = {
    LAYOUT_PAIR: ('Side by side', ((0, 0, 1, 2, 'left'), (1, 0, 3, 2, 'right'))),
    LAYOUT_STACK: ('Stacked', ((0, 0, 3, 1, 'top'), (0, 1, 3, 2, 'bottom'))),
    LAYOUT_QUARTERS: ('Quarters', (
        (0, 0, 1, 1, 'top left'), (1, 0, 3, 1, 'top right'),
        (0, 1, 1, 2, 'bottom left'), (1, 1, 3, 2, 'bottom right'),
    )),
    LAYOUT_WIDE: ('Wide and narrow', ((0, 0, 1, 2, 'wide left'), (1, 0, 3, 2, 'right'))),
    LAYOUT_NARROW: ('Narrow and wide', ((0, 0, 1, 2, 'left'), (1, 0, 3, 2, 'wide right'))),
    LAYOUT_THIRDS: ('Three columns', (
        (0, 0, 1, 2, 'left'), (1, 0, 2, 2, 'middle'), (2, 0, 3, 2, 'right'),
    )),
    LAYOUT_MAIN_LEFT: ('Main and two companions', (
        (0, 0, 1, 2, 'left'), (1, 0, 3, 1, 'top right'), (1, 1, 3, 2, 'bottom right'),
    )),
    LAYOUT_MAIN_RIGHT: ('Two companions and main', (
        (0, 0, 1, 1, 'top left'), (1, 0, 3, 2, 'right'), (0, 1, 1, 2, 'bottom left'),
    )),
    LAYOUT_FULL: ('Maximize', ((0, 0, 3, 2, 'whole screen'),)),
}


def pair_key(pair_id: str) -> str:
    return PAIR_KEY_PREFIX + str(pair_id)


def is_pair_key(key: str) -> bool:
    return isinstance(key, str) and key.startswith(PAIR_KEY_PREFIX)


def pair_id_from_key(key: str) -> str | None:
    if not is_pair_key(key):
        return None
    pid = key[len(PAIR_KEY_PREFIX):]
    return pid or None


def default_cuts(layout: int) -> list[int]:
    third = TILE_UNIT // 3
    if layout == LAYOUT_WIDE:
        first = 2 * third
    elif layout in (LAYOUT_NARROW, LAYOUT_THIRDS):
        first = third
    else:
        first = TILE_UNIT // 2
    return [first, 2 * third, TILE_UNIT // 2]


def valid_cuts(layout: int, cuts) -> bool:
    if not (isinstance(cuts, (list, tuple)) and len(cuts) == 3):
        return False
    if not all(type(c) is int and 0 < c < TILE_UNIT for c in cuts):
        return False
    if layout == LAYOUT_THIRDS and cuts[0] >= cuts[1]:
        return False
    return True


def cell_count(layout: int) -> int:
    spec = LAYOUTS.get(layout)
    return len(spec[1]) if spec else 0


def tile_line(length: int, cut: int) -> int:
    return (int(length) * int(cut) + TILE_UNIT // 2) // TILE_UNIT


def tile_box(layout: int, cell: int, cuts, area) -> list[int]:
    ax, ay, aw, ah = [int(v) for v in area]
    spec = LAYOUTS.get(layout)
    if spec is None or not (0 <= cell < len(spec[1])):
        return [ax, ay, aw, ah]
    c = cuts if valid_cuts(layout, cuts) else default_cuts(layout)
    l, t, r, b, _ = spec[1][cell]
    xs = (0, tile_line(aw, c[0]), tile_line(aw, c[1]), aw)
    ys = (0, tile_line(ah, c[2]), ah)
    return [ax + xs[l], ay + ys[t], xs[r] - xs[l], ys[b] - ys[t]]


def cell_norm_box(layout: int, cell: int, cuts) -> list[int]:
    return tile_box(layout, cell, cuts, (0, 0, 1000, 1000))


def boxes_intersect(a, b) -> bool:
    return (a[0] < b[0] + b[2] and b[0] < a[0] + a[2]
            and a[1] < b[1] + b[3] and b[1] < a[1] + a[3])


def default_pair_name(labels) -> str:
    clean = [str(x).strip() for x in labels if str(x).strip()]
    return ' + '.join(clean) if clean else 'Tile Pair'


def pair_accessible_label(pair: dict) -> str:
    name = str(pair.get('name') or '').strip()
    if ' + ' in name:
        parts = [p.strip() for p in name.split(' + ') if p.strip()]
        if len(parts) == 2:
            return f'{parts[0]} and {parts[1]} tile pair'
        if len(parts) >= 3:
            return f"{', '.join(parts[:-1])}, and {parts[-1]} tile pair"
    return f'{name or "App"} tile pair'


def _reduced_motion() -> bool:
    if os.getenv('LUMEN_REDUCED_MOTION', '').lower() in ('yes', '1', 'true'):
        return True
    rt = os.getenv('XDG_RUNTIME_DIR')
    if rt and (Path(rt) / 'lumen-reduced-motion').exists():
        return True
    settings = Gtk.Settings.get_default()
    if settings is not None:
        try:
            if not settings.get_property('gtk-enable-animations'):
                return True
        except Exception:
            pass
    return False


def _point_in_rect(px: float, py: float, r) -> bool:
    return r[0] <= px < r[0] + r[2] and r[1] <= py < r[1] + r[3]


@dataclass(frozen=True)
class SnapTarget:
    layout: int
    cell: int
    cuts: tuple[int, int, int]
    frame: tuple[int, int, int, int]
    label: str
    join_group_id: int = 0
    join_members: tuple[tuple[int, int, str], ...] = ()
    is_vacancy: bool = False
    error: str = ''


def _group_visible_tiled(
    live_windows: list[dict],
    *,
    active_workspace: int,
    output_name: str,
    session_tiles: dict[int, list[int]] | None = None,
) -> tuple[dict[int, dict], list[dict]]:
    groups: dict[int, dict] = {}
    all_tiled: list[dict] = []
    for w in live_windows or ():
        if not isinstance(w, dict):
            continue
        if (w.get('minimized') or w.get('fullscreen') or w.get('maximized')
                or w.get('transient') or int(w.get('parent_id') or 0) != 0):
            continue
        if int(w.get('workspace', 0)) != active_workspace:
            continue
        w_out = str(w.get('output') or '')
        if output_name and w_out and w_out != output_name:
            continue
        gid = int(w.get('group_id') or 0)
        if gid <= 0:
            continue
        wid = int(w.get('id') or 0)
        st = (session_tiles or {}).get(wid)
        if st and len(st) == 6:
            layout = int(st[1])
            cell = int(st[2])
            cuts = tuple(int(c) for c in st[3:6])
        else:
            layout = int(w.get('tile_layout', LAYOUT_PAIR))
            cell = int(w.get('cell', 0))
            cuts = tuple(default_cuts(layout))
        if layout not in LAYOUTS or layout == LAYOUT_FULL:
            continue
        if not valid_cuts(layout, cuts):
            cuts = tuple(default_cuts(layout))
        entry = {
            'id': wid,
            'cell': cell,
            'app_id': str(w.get('app_id') or ''),
            'instance': str(w.get('instance') or ''),
            'title': str(w.get('title') or ''),
            'layout': layout,
            'cuts': cuts,
            'group_id': gid,
            'window': w,
        }
        all_tiled.append(entry)
        g = groups.get(gid)
        if g is None:
            g = {'group_id': gid, 'layout': layout, 'cuts': cuts, 'members': []}
            groups[gid] = g
        g['members'].append(entry)
    return groups, all_tiled


def _make_target(
    layout: int,
    cell: int,
    cuts,
    work_area,
    all_tiled: list[dict],
    *,
    join_group_id: int = 0,
    join_members: tuple[tuple[int, int, str], ...] = (),
    is_vacancy: bool = False,
) -> SnapTarget:
    c_tuple = tuple(int(v) for v in (cuts if valid_cuts(layout, cuts) else default_cuts(layout)))
    frame = tile_box(layout, cell, c_tuple, work_area)
    spec_name, spec_cells = LAYOUTS[layout]
    pos_name = spec_cells[cell][4]
    label = f'{spec_name}, {pos_name}'
    error = ''
    if layout == LAYOUT_THIRDS and not join_group_id and work_area[2] < 3 * COMPACT_MIN:
        error = 'Display too narrow'
    else:
        for other in all_tiled:
            if join_group_id and other['group_id'] == join_group_id:
                if other['cell'] == cell:
                    error = 'Occupied'
                    break
                continue
            other_box = tile_box(other['layout'], other['cell'], other['cuts'], work_area)
            if boxes_intersect(other_box, frame):
                error = 'Occupied'
                break
    return SnapTarget(
        layout=layout,
        cell=cell,
        cuts=c_tuple,
        frame=tuple(frame),
        label=label,
        join_group_id=join_group_id,
        join_members=join_members,
        is_vacancy=is_vacancy,
        error=error,
    )


def _find_join_group(groups: dict[int, dict], layout: int, cell: int) -> dict | None:
    for g in groups.values():
        if g['layout'] != layout:
            continue
        if any(m['cell'] == cell for m in g['members']):
            continue
        return g
    return None


def resolve_snap_target(
    x: float,
    y: float,
    output_size,
    work_area,
    live_windows: list[dict],
    *,
    active_workspace: int = 0,
    output_name: str = '',
    session_tiles: dict[int, list[int]] | None = None,
    dock_rect=None,
    rtl: bool = False,
) -> SnapTarget | None:
    """Resolve an output-local pointer position to a tile snap zone or vacancy."""
    del rtl  # Physical directions stay fixed per docs/hig/tiling.md.
    ow, oh = int(output_size[0]), int(output_size[1])
    if ow <= 0 or oh <= 0:
        return None
    if x < 0 or y < 0 or x >= ow or y >= oh:
        return None
    if dock_rect is not None:
        dx, dy, dw, dh = dock_rect
        if (dx - 8) <= x <= (dx + dw + 8) and (dy - 8) <= y <= (dy + dh + 8):
            return None

    groups, all_tiled = _group_visible_tiled(
        live_windows,
        active_workspace=active_workspace,
        output_name=output_name,
        session_tiles=session_tiles,
    )

    def _join_tuple(g: dict | None) -> tuple[int, tuple[int, int, int] | None, tuple]:
        if g is None:
            return 0, None, ()
        members = tuple((m['id'], m['cell'], m['app_id']) for m in g['members'])
        return g['group_id'], g['cuts'], members

    # 1. 32x32 corner priority -> Quarters.
    left_d = x
    right_d = ow - 1 - x
    top_d = y
    bottom_d = oh - 1 - y
    if min(left_d, right_d) < TILE_CORNER and min(top_d, bottom_d) < TILE_CORNER:
        cell = (1 if right_d < left_d else 0) + 2 * (1 if bottom_d < top_d else 0)
        g = _find_join_group(groups, LAYOUT_QUARTERS, cell)
        gid, cuts, jmembers = _join_tuple(g)
        return _make_target(
            LAYOUT_QUARTERS, cell, cuts or default_cuts(LAYOUT_QUARTERS), work_area, all_tiled,
            join_group_id=gid, join_members=jmembers, is_vacancy=(gid > 0),
        )

    # 2. Complementary vacancy inside an existing live group.
    for g in groups.values():
        layout = g['layout']
        cuts = g['cuts']
        used = {m['cell'] for m in g['members']}
        total = cell_count(layout)
        if len(used) >= total:
            continue
        for c in range(total):
            if c in used:
                continue
            rect = tile_box(layout, c, cuts, work_area)
            if _point_in_rect(x, y, rect):
                gid, _, jmembers = _join_tuple(g)
                cand = _make_target(
                    layout, c, cuts, work_area, all_tiled,
                    join_group_id=gid, join_members=jmembers, is_vacancy=True,
                )
                if not cand.error:
                    return cand

    # 3. Edge snap zones (left/right -> Side by side, top/bottom -> Stacked).
    edge_w = max(TILE_EDGE, min(140, ow // 6))
    top_zone = max(TILE_EDGE, int(work_area[1]) + 36)
    bottom_zone = 48
    layout = cell = None
    if left_d < edge_w:
        layout, cell = LAYOUT_PAIR, 0
    elif right_d < edge_w:
        layout, cell = LAYOUT_PAIR, 1
    elif top_d < top_zone:
        layout, cell = LAYOUT_STACK, 0
    elif bottom_d < bottom_zone:
        layout, cell = LAYOUT_STACK, 1
    if layout is None:
        return None
    g = _find_join_group(groups, layout, cell)
    gid, cuts, jmembers = _join_tuple(g)
    return _make_target(
        layout, cell, cuts or default_cuts(layout), work_area, all_tiled,
        join_group_id=gid, join_members=jmembers, is_vacancy=(gid > 0),
    )


@dataclass
class _PlacementJob:
    job_id: int
    label: int
    output_name: str
    workspace: int
    layout: int
    cuts: tuple[int, int, int]
    slots: list[dict]
    join_members: list[dict]
    deadline: float
    pair_name: str = ''
    settle_timer: int | None = None
    timeout_timer: int | None = None
    verify_timer: int | None = None
    committed: bool = False
    finished: bool = False
    launched_keys: set[str] = field(default_factory=set)
    seen_before: set[int] = field(default_factory=set)


class TilePairsController:
    """Shared controller coordinating Drag-to-Tile and Saved Tile Pairs."""

    def __init__(self, desktop):
        self.desktop = desktop
        self._drag: dict | None = None
        self._jobs: list[_PlacementJob] = []
        self._next_job_id = 0
        self._restore_label = 100_000
        self._session_tiles: dict[int, list[int]] = {}
        self._session_placements: dict[int, list[int]] = {}
        self._output_info: dict[str, tuple[int, int, int]] = {}
        self._notice_timer: int | None = None
        self.last_notice = ''
        self._rename_dialog = None
        self._windows_subscribed = False
        self._last_target: SnapTarget | None = None
        self._sync_generation = 0

    def _ensure_listener(self) -> None:
        if not self._windows_subscribed and getattr(self.desktop, 'switcher', None) is not None:
            self.desktop.switcher.add_windows_listener(self._on_windows_update)
            self._windows_subscribed = True

    def _next_restore_label(self) -> int:
        self._restore_label += 1
        return self._restore_label

    def _active_workspace(self) -> int:
        ws = getattr(self.desktop, 'workspaces', None)
        if ws is not None:
            return int(getattr(ws, 'active_index', 0) or 0)
        return 0

    def _active_output_name(self, preferred: str | None = None) -> str:
        if preferred:
            return preferred
        launcher = getattr(self.desktop, 'launcher', None)
        if launcher is not None:
            out = launcher.active_output()
            if out:
                return out
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and layers.sizes:
            return next(iter(layers.sizes))
        switcher = getattr(self.desktop, 'switcher', None)
        if switcher is not None and switcher.output_name:
            return switcher.output_name
        return ''

    def _output_and_work_area(self, output_name: str) -> tuple[tuple[int, int], tuple[int, int, int, int]]:
        ow, oh = 1280, 800
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and output_name in layers.sizes:
            ow, oh = layers.sizes[output_name]
        else:
            mon = self.desktop.monitor_for_output(output_name) if hasattr(self.desktop, 'monitor_for_output') else None
            if mon is None and getattr(self.desktop, 'views', None):
                mon = next(iter(self.desktop.views))
            if mon is not None:
                geo = mon.get_geometry()
                ow, oh = int(geo.width), int(geo.height)
        top = PANEL_TOP_DEFAULT
        prefs = getattr(self.desktop, 'preferences', None)
        dodge = bool(getattr(prefs, 'dodge', False))
        bottom = 0 if dodge else min(oh // 4, int(getattr(prefs, 'size', 48)) + 32)
        if dodge:
            bottom = 0
        # Prefer live compositor usable area when cached.
        if output_name in self._output_info:
            _, cached_w, cached_h = self._output_info[output_name]
            if 0 < cached_w <= ow and 0 < cached_h <= oh:
                return (ow, oh), (0, top, cached_w, cached_h)
        return (ow, oh), (0, top, max(1, ow), max(1, oh - top - bottom))

    def _cache_session_windows(self, windows: list[dict] | None) -> None:
        if not windows:
            return
        for w in windows:
            if not isinstance(w, dict):
                continue
            wid = int(w.get('id') or 0)
            if wid <= 0:
                continue
            placement = w.get('placement')
            if isinstance(placement, list) and len(placement) == 7:
                self._session_placements[wid] = [int(n) for n in placement]
                out_name = str(w.get('output') or '')
                if out_name:
                    self._output_info[out_name] = (int(placement[0]), int(placement[1]), int(placement[2]))
            tile = w.get('tile')
            if isinstance(tile, list) and len(tile) == 6:
                self._session_tiles[wid] = [int(n) for n in tile]
            else:
                self._session_tiles.pop(wid, None)

    def _refresh_session(self, callback=None) -> None:
        switcher = getattr(self.desktop, 'switcher', None)
        if switcher is None:
            if callback:
                callback(None)
            return

        def _done(windows):
            self._cache_session_windows(windows)
            if callback:
                callback(windows)

        switcher.snapshot_session(_done)

    def desktop_key_for_window(self, win: dict) -> str:
        resolver = self.desktop.switcher.resolver
        app_id = str(win.get('app_id') or '').strip()
        instance = str(win.get('instance') or '').strip()
        dkey, _ = resolver.resolve_desktop_entry(app_id, instance)
        if dkey:
            return dkey
        launcher = getattr(self.desktop, 'launcher', None)
        apps = getattr(getattr(launcher, 'catalog', None), 'apps', {}) if launcher else {}
        if app_id in apps:
            return app_id
        for key, info in apps.items():
            try:
                wm = (info.get_string('StartupWMClass') or '').strip()
            except Exception:
                wm = ''
            if wm and app_id and wm.casefold() == app_id.casefold():
                return key
        return app_id

    def app_display_name(self, app_key: str) -> str:
        launcher = getattr(self.desktop, 'launcher', None)
        if launcher is not None and app_key in launcher.catalog.apps:
            return launcher.catalog.apps[app_key].get_display_name()
        return self.desktop.switcher.resolver.display_name(app_key, '')

    def _window_matches_app(self, win: dict, app_key: str) -> bool:
        if not app_key:
            return False
        key = self.desktop_key_for_window(win)
        if key == app_key or key.casefold() == app_key.casefold():
            return True
        aid = str(win.get('app_id') or '').strip()
        if aid and aid.casefold() == app_key.removesuffix('.desktop').casefold():
            return True
        launcher = getattr(self.desktop, 'launcher', None)
        info = launcher.catalog.apps.get(app_key) if launcher else None
        if info is not None:
            try:
                wm = (info.get_string('StartupWMClass') or '').strip()
            except Exception:
                wm = ''
            if wm and aid and wm.casefold() == aid.casefold():
                return True
        return False

    def _is_eligible_floating(self, win: dict, workspace: int) -> bool:
        if not isinstance(win, dict):
            return False
        if (win.get('transient') or int(win.get('parent_id') or 0) != 0
                or win.get('minimized') or win.get('fullscreen')
                or win.get('unresponsive') or win.get('omnipresent')):
            return False
        if int(win.get('workspace', 0)) != workspace:
            return False
        if int(win.get('group_id') or 0) > 0:
            return False
        return True

    def _arrange_msg(self, output_name: str, *, frame=None, status: str = '',
                     drag_badge: str = '', notice: str = '', error: str = '',
                     commit: bool = False) -> dict:
        if not output_name:
            return {'type': 'arrange', 'commit': commit}
        choices = []
        selected = -1
        if frame is not None:
            choices = [{
                'hit': [0, 0, 0, 0],
                'frame': [int(v) for v in frame],
                'error': error,
                'name': status or 'Tile',
            }]
            selected = 0
        self._sync_generation += 1
        return {
            'type': 'arrange',
            'generation': self._sync_generation,
            'selected': selected,
            'offer': 0,
            'output': output_name,
            'keyboard': 0,
            'status': status,
            'panel': [0, 0, 0, 0],
            'choices': choices,
            'radius': 12,
            'spring': 38.0,
            'settle': 0.0 if _reduced_motion() else 180.0,
            'popover': 0.0 if _reduced_motion() else 140.0,
            'dismiss': 0.0 if _reduced_motion() else 120.0,
            'reorder': 0.0 if _reduced_motion() else 180.0,
            'wash': [0.14, 0.22],
            'drag_badge': drag_badge,
            'notice': notice,
        }

    # --- Drag-from-Dock / Launcher to Tile ---

    def start_drag(self, app_key: str, output_name: str | None = None, *,
                   source: str = 'dock', dock_rect=None) -> None:
        out = self._active_output_name(output_name)
        self._drag = {
            'app_key': app_key,
            'output': out,
            'source': source,
            'dock_rect': dock_rect,
            'target': None,
        }
        self._last_target = None
        self._refresh_session()

    def _drag_badge_text(self, app_key: str, target: SnapTarget) -> str:
        app_name = self.app_display_name(app_key)
        _, pos_cells = LAYOUTS[target.layout]
        pos = pos_cells[target.cell][4].capitalize()
        if target.error:
            return f'{pos}  ·  {target.error}'
        if target.join_members:
            partner_id = target.join_members[0][2]
            partner_name = self.desktop.switcher.resolver.display_name(partner_id, '')
            return f'{app_name}  ·  {pos} (Pair with {partner_name})'
        return f'{app_name}  ·  {pos}'

    def update_drag(self, x: float, y: float, *, output_name: str | None = None,
                    dock_rect=None) -> SnapTarget | None:
        if self._drag is None:
            return None
        out = output_name or self._drag['output'] or self._active_output_name()
        self._drag['output'] = out
        if dock_rect is not None:
            self._drag['dock_rect'] = dock_rect
        out_size, work_area = self._output_and_work_area(out)
        rtl = Gtk.Widget.get_default_direction() == Gtk.TextDirection.RTL
        target = resolve_snap_target(
            x, y, out_size, work_area,
            self.desktop.switcher.live_windows,
            active_workspace=self._active_workspace(),
            output_name=out,
            session_tiles=self._session_tiles,
            dock_rect=self._drag.get('dock_rect'),
            rtl=rtl,
        )
        prev = self._drag.get('target')
        self._drag['target'] = target
        self._last_target = target
        if target != prev:
            self._clear_notice_timer()
            if target is None:
                self.desktop.switcher.arrangements.update({'type': 'arrange'})
            else:
                badge = self._drag_badge_text(self._drag['app_key'], target)
                status = f'{target.label}, unavailable, {target.error}' if target.error else target.label
                self.desktop.switcher.arrangements.update(self._arrange_msg(
                    out, frame=target.frame, status=status, drag_badge=badge, error=target.error,
                ))
        return target

    def cancel_drag(self) -> None:
        had = self._drag is not None
        self._drag = None
        self._last_target = None
        if had and getattr(self.desktop, 'switcher', None) is not None:
            self.desktop.switcher.arrangements.update({'type': 'arrange'})

    def commit_drag(self, x: float | None = None, y: float | None = None) -> bool:
        if self._drag is None:
            return False
        if x is not None and y is not None:
            self.update_drag(x, y)
        drag = self._drag
        self._drag = None
        target = drag.get('target')
        self._last_target = None
        if target is None or target.error:
            self.desktop.switcher.arrangements.update({'type': 'arrange'})
            if target is not None and target.error:
                self.show_notice(f'Cannot tile here: {target.error}')
            return False
        self.desktop.switcher.arrangements.update({'type': 'arrange', 'commit': True})
        self.tile_app_into_target(drag['app_key'], target, output_name=drag['output'])
        return True

    # --- Open Tiled / Pair Beside Active Window (keyboard & context menus) ---

    def active_half_partner(self, exclude_key: str | None = None) -> dict | None:
        ws = self._active_workspace()
        out = self._active_output_name()
        windows = self.desktop.switcher.live_windows
        candidates = []
        for w in windows:
            if (w.get('minimized') or w.get('fullscreen') or w.get('maximized')
                    or w.get('transient') or int(w.get('parent_id') or 0) != 0):
                continue
            if int(w.get('workspace', 0)) != ws:
                continue
            gid = int(w.get('group_id') or 0)
            if gid <= 0:
                continue
            candidates.append(w)
        # Prefer focused tiled window, then MRU order.
        candidates.sort(key=lambda w: (0 if w.get('focused') else 1))
        for w in candidates:
            gid = int(w.get('group_id') or 0)
            siblings = [x for x in candidates if int(x.get('group_id') or 0) == gid]
            st = self._session_tiles.get(int(w.get('id') or 0))
            layout = int(st[1]) if st and len(st) == 6 else int(w.get('tile_layout', LAYOUT_PAIR))
            if layout not in LAYOUTS or layout == LAYOUT_FULL:
                continue
            used = {int(x.get('cell', 0)) for x in siblings}
            total = cell_count(layout)
            if len(used) >= total:
                continue
            vacant = next((c for c in range(total) if c not in used), None)
            if vacant is None:
                continue
            app_key = self.desktop_key_for_window(w)
            if exclude_key and app_key == exclude_key:
                # Allow pairing a second window of the same app only if user explicitly drags.
                continue
            cuts = tuple(int(c) for c in st[3:6]) if st and valid_cuts(layout, st[3:6]) else tuple(default_cuts(layout))
            return {
                'view_id': int(w['id']),
                'app_key': app_key,
                'app_name': self.desktop.switcher.resolver.display_name(
                    w.get('app_id', ''), w.get('title', ''), w.get('instance', ''),
                ),
                'group_id': gid,
                'layout': layout,
                'cell': int(w.get('cell', 0)),
                'vacant_cell': vacant,
                'cuts': cuts,
                'output': str(w.get('output') or out),
                'members': tuple((int(x['id']), int(x.get('cell', 0)), str(x.get('app_id') or '')) for x in siblings),
            }
        return None

    def open_app_tiled(self, app_key: str, layout: int = LAYOUT_PAIR, cell: int = 0, *,
                       output_name: str | None = None) -> None:
        out = self._active_output_name(output_name)
        ws = self._active_workspace()

        def _after_session(_windows):
            _, work_area = self._output_and_work_area(out)
            groups, all_tiled = _group_visible_tiled(
                self.desktop.switcher.live_windows,
                active_workspace=ws,
                output_name=out,
                session_tiles=self._session_tiles,
            )
            g = _find_join_group(groups, layout, cell)
            gid = g['group_id'] if g else 0
            cuts = g['cuts'] if g else tuple(default_cuts(layout))
            jmembers = tuple((m['id'], m['cell'], m['app_id']) for m in g['members']) if g else ()
            target = _make_target(
                layout, cell, cuts, work_area, all_tiled,
                join_group_id=gid, join_members=jmembers, is_vacancy=(gid > 0),
            )
            if target.error:
                self.show_notice(f'Cannot tile here: {target.error}')
                return
            self.tile_app_into_target(app_key, target, output_name=out)

        self._refresh_session(_after_session)

    def pair_beside_active(self, app_key: str, partner: dict | None = None, *,
                           output_name: str | None = None) -> None:
        info = partner or self.active_half_partner(exclude_key=app_key)
        if info is None:
            self.open_app_tiled(app_key, LAYOUT_PAIR, 1, output_name=output_name)
            return
        out = output_name or info.get('output') or self._active_output_name()

        def _after_session(_windows):
            _, work_area = self._output_and_work_area(out)
            st = self._session_tiles.get(info['view_id'])
            cuts = tuple(int(c) for c in st[3:6]) if st and valid_cuts(info['layout'], st[3:6]) else info['cuts']
            target = SnapTarget(
                layout=info['layout'],
                cell=info['vacant_cell'],
                cuts=cuts,
                frame=tuple(tile_box(info['layout'], info['vacant_cell'], cuts, work_area)),
                label=f"{LAYOUTS[info['layout']][0]}, {LAYOUTS[info['layout']][1][info['vacant_cell']][4]}",
                join_group_id=info['group_id'],
                join_members=info['members'],
                is_vacancy=True,
            )
            self.tile_app_into_target(app_key, target, output_name=out)

        self._refresh_session(_after_session)

    def tile_app_into_target(self, app_key: str, target: SnapTarget, *,
                             output_name: str | None = None,
                             timeout: float = LAUNCH_TIMEOUT_SECONDS) -> None:
        out = self._active_output_name(output_name)
        ws = self._active_workspace()
        join_list = [
            {'view_id': int(vid), 'cell': int(c), 'app_key': '', 'app_id': aid}
            for vid, c, aid in target.join_members
        ]
        slots = [{'app_key': app_key, 'cell': int(target.cell), 'view_id': 0}]
        self._start_placement_job(
            out, ws, target.layout, target.cuts, slots, join_list,
            pair_name=self.app_display_name(app_key), timeout=timeout,
        )

    # --- Live Tile Groups & Saved Tile Pairs ---

    def live_tile_groups(self, windows: list[dict] | None = None, *,
                         workspace: int | None = None, output: str | None = None) -> dict[int, list[dict]]:
        feed = self.desktop.switcher.live_windows if windows is None else windows
        groups: dict[int, list[dict]] = {}
        for w in feed or ():
            if not isinstance(w, dict):
                continue
            if w.get('transient') or int(w.get('parent_id') or 0) != 0:
                continue
            if workspace is not None and int(w.get('workspace', 0)) != workspace:
                continue
            if output and str(w.get('output') or '') and str(w.get('output')) != output:
                continue
            gid = int(w.get('group_id') or 0)
            if gid <= 0:
                continue
            groups.setdefault(gid, []).append(w)
        result = {}
        for gid, members in groups.items():
            if 2 <= len(members) <= 3:
                result[gid] = sorted(members, key=lambda m: (int(m.get('cell', 0)), int(m.get('id', 0))))
        return result

    def _pair_sig(self, layout: int, members: list[dict]) -> tuple[int, tuple]:
        return (int(layout), tuple(sorted((m['app'], int(m['cell'])) for m in members)))

    def is_live_group_pinned(self, group_id: int, workspace: int | None = None) -> bool:
        groups = self.live_tile_groups(workspace=workspace)
        members = groups.get(int(group_id))
        if not members:
            return False
        st = self._session_tiles.get(int(members[0].get('id') or 0))
        layout = int(st[1]) if st and len(st) == 6 else int(members[0].get('tile_layout', LAYOUT_PAIR))
        want_members = [{'app': self.desktop_key_for_window(m), 'cell': int(m.get('cell', 0))} for m in members]
        want_sig = self._pair_sig(layout, want_members)
        for pair in getattr(self.desktop.launcher.pins, 'pairs', ()):
            if self._pair_sig(pair['layout'], pair['members']) == want_sig:
                return True
        return False

    def pin_candidate_for_app(self, app_key: str) -> tuple[int, str, list[dict]] | None:
        ws = self._active_workspace()
        groups = self.live_tile_groups(workspace=ws)
        for gid, members in groups.items():
            if any(self._window_matches_app(m, app_key) for m in members):
                labels = [
                    self.desktop.switcher.resolver.display_name(
                        m.get('app_id', ''), m.get('title', ''), m.get('instance', ''),
                    )
                    for m in members
                ]
                return gid, default_pair_name(labels), members
        return None

    def live_group_for_pair(self, pair: dict, windows: list[dict] | None = None) -> tuple[int, list[dict], bool] | None:
        feed = self.desktop.switcher.live_windows if windows is None else windows
        by_ws_group: dict[tuple[int, int], list[dict]] = {}
        for w in feed or ():
            if not isinstance(w, dict) or w.get('transient') or int(w.get('parent_id') or 0) != 0:
                continue
            gid = int(w.get('group_id') or 0)
            if gid <= 0:
                continue
            by_ws_group.setdefault((int(w.get('workspace', 0)), gid), []).append(w)

        want = list(pair.get('members') or ())
        if not want:
            return None
        for (_, gid), members in by_ws_group.items():
            if len(members) != len(want):
                continue
            remaining = list(members)
            exact = True
            for spec in want:
                match = next(
                    (m for m in remaining
                     if int(m.get('cell', -1)) == int(spec['cell'])
                     and self._window_matches_app(m, spec['app'])),
                    None,
                )
                if match is None:
                    exact = False
                    break
                remaining.remove(match)
            if exact:
                focused = any(bool(m.get('focused')) for m in members)
                return gid, sorted(members, key=lambda m: int(m.get('cell', 0))), focused
        return None

    def pin_live_group(self, group_id: int, *, workspace: int | None = None,
                       name: str | None = None, on_done=None,
                       session_windows: list[dict] | None = None) -> None:
        def _commit(swins):
            self._cache_session_windows(swins)
            source = swins if swins is not None else self.desktop.switcher.live_windows
            groups = self.live_tile_groups(source, workspace=workspace)
            members = groups.get(int(group_id))
            if not members:
                if on_done:
                    on_done(None)
                return
            first_tile = members[0].get('tile') or self._session_tiles.get(int(members[0].get('id') or 0))
            if isinstance(first_tile, (list, tuple)) and len(first_tile) == 6:
                layout = int(first_tile[1])
                cuts = [int(c) for c in first_tile[3:6]]
            else:
                layout = int(members[0].get('tile_layout', LAYOUT_PAIR))
                cuts = default_cuts(layout)
            if layout >= LAYOUT_FULL or not valid_cuts(layout, cuts):
                cuts = default_cuts(layout if layout < LAYOUT_FULL else LAYOUT_PAIR)
            saved_members = []
            labels = []
            for m in members:
                t = m.get('tile') or self._session_tiles.get(int(m.get('id') or 0))
                cell = int(t[2]) if isinstance(t, (list, tuple)) and len(t) == 6 else int(m.get('cell', 0))
                app_key = self.desktop_key_for_window(m)
                saved_members.append({'app': app_key, 'cell': cell})
                labels.append(self.app_display_name(app_key))
            pair_name = name or default_pair_name(labels)
            saved = self.desktop.launcher.pins.pin_pair(pair_name, layout, cuts, saved_members)
            if saved is not None:
                self.desktop.launcher._sync_windows(rebuild=True)
                self.show_notice(f"Pinned tile pair: {saved['name']}")
                ov = getattr(self.desktop.switcher, 'overview', None)
                if ov is not None and ov.is_open:
                    ov._refresh_view()
            if on_done:
                on_done(saved)

        if session_windows is not None:
            _commit(session_windows)
        else:
            self._refresh_session(_commit)

    def _raise_live_group(self, members: list[dict]) -> None:
        lead = next((m for m in members if not m.get('minimized')), members[0])
        lead_id = int(lead['id'])
        ov = getattr(self.desktop.switcher, 'overview', None)
        if ov is not None and getattr(ov, 'sock', None) is not None:
            if ov.send_cmd({'cmd': 'activate', 'view_id': lead_id}):
                return
        for m in reversed(members):
            self.desktop.switcher.focus_view(int(m['id']))

    def activate_pair(self, pair_id: str, *, output_name: str | None = None,
                      timeout: float = LAUNCH_TIMEOUT_SECONDS) -> bool:
        pair = self.desktop.launcher.pins.get_pair(pair_id)
        if pair is None:
            return False
        live = self.live_group_for_pair(pair)
        if live is not None:
            _, members, _ = live
            self._raise_live_group(members)
            return True
        out = self._active_output_name(output_name)
        ws = self._active_workspace()
        slots = [
            {'app_key': m['app'], 'cell': int(m['cell']), 'view_id': 0}
            for m in pair['members']
        ]
        self._start_placement_job(
            out, ws, int(pair['layout']), tuple(int(c) for c in pair['cuts']),
            slots, [], pair_name=pair['name'], timeout=timeout,
        )
        return True

    def _start_placement_job(
        self,
        output_name: str,
        workspace: int,
        layout: int,
        cuts: tuple[int, int, int],
        slots: list[dict],
        join_members: list[dict],
        *,
        pair_name: str = '',
        timeout: float = LAUNCH_TIMEOUT_SECONDS,
    ) -> None:
        self._ensure_listener()
        self._next_job_id += 1
        seen_before = {int(w.get('id') or 0) for w in self.desktop.switcher.live_windows}
        job = _PlacementJob(
            job_id=self._next_job_id,
            label=self._next_restore_label(),
            output_name=output_name,
            workspace=workspace,
            layout=layout,
            cuts=cuts,
            slots=slots,
            join_members=join_members,
            deadline=time.monotonic() + max(0.2, float(timeout)),
            pair_name=pair_name,
            seen_before=seen_before,
        )
        self._jobs.append(job)

        def _after_snapshot(swins):
            if job.finished:
                return
            self._cache_session_windows(swins)
            live = self.desktop.switcher.live_windows
            used_ids = {int(m['view_id']) for m in job.join_members}
            missing = []
            for slot in job.slots:
                match = next(
                    (w for w in live
                     if int(w.get('id') or 0) not in used_ids
                     and self._is_eligible_floating(w, job.workspace)
                     and self._window_matches_app(w, slot['app_key'])),
                    None,
                )
                if match is not None:
                    slot['view_id'] = int(match['id'])
                    used_ids.add(slot['view_id'])
                else:
                    missing.append(slot)
            if not missing:
                self._schedule_job_settle(job, delay_ms=10)
                return
            job.timeout_timer = GLib.timeout_add(
                int(max(100, round((job.deadline - time.monotonic()) * 1000))),
                self._on_job_timeout,
                job,
            )
            for slot in missing:
                key = slot['app_key']
                if key in job.launched_keys:
                    continue
                if key not in self.desktop.launcher.catalog.apps:
                    self.show_notice(f'App unavailable: {self.app_display_name(key)}')
                    self._finish_job(job)
                    return
                job.launched_keys.add(key)
                self.desktop.launcher.launch(key)

        self._refresh_session(_after_snapshot)

    def _on_windows_update(self, windows: list[dict]) -> None:
        if not self._jobs:
            return
        for job in list(self._jobs):
            if job.finished or job.committed:
                continue
            used_ids = {int(m['view_id']) for m in job.join_members} | {
                int(s['view_id']) for s in job.slots if s['view_id']
            }
            all_ready = True
            for slot in job.slots:
                if slot['view_id']:
                    continue
                # Prefer freshly mapped windows (not in seen_before), else any eligible free window.
                candidates = [
                    w for w in windows
                    if int(w.get('id') or 0) not in used_ids
                    and not w.get('transient') and int(w.get('parent_id') or 0) == 0
                    and not w.get('unresponsive')
                    and int(w.get('workspace', 0)) == job.workspace
                    and self._window_matches_app(w, slot['app_key'])
                    and (int(w.get('id') or 0) not in job.seen_before or int(w.get('group_id') or 0) == 0)
                ]
                candidates.sort(key=lambda w: (0 if int(w.get('id') or 0) not in job.seen_before else 1, -int(w.get('id') or 0)))
                if candidates:
                    slot['view_id'] = int(candidates[0]['id'])
                    used_ids.add(slot['view_id'])
                else:
                    all_ready = False
            if all_ready and job.settle_timer is None:
                self._schedule_job_settle(job, delay_ms=SETTLE_DELAY_MS)

    def _schedule_job_settle(self, job: _PlacementJob, *, delay_ms: int) -> None:
        if job.finished or job.committed or job.settle_timer is not None:
            return
        job.settle_timer = GLib.timeout_add(delay_ms, self._on_job_settle, job)

    def _on_job_settle(self, job: _PlacementJob) -> bool:
        job.settle_timer = None
        if job.finished or job.committed:
            return False
        self._refresh_session(lambda swins: self._commit_group_placement(job, swins))
        return False

    def _on_job_timeout(self, job: _PlacementJob) -> bool:
        job.timeout_timer = None
        if job.finished:
            return False
        missing = [self.app_display_name(s['app_key']) for s in job.slots if not s['view_id']]
        self._finish_job(job)
        if missing:
            self.show_notice(f"Timed out waiting for {', '.join(missing)}")
        return False

    def _finish_job(self, job: _PlacementJob) -> None:
        job.finished = True
        for attr in ('settle_timer', 'timeout_timer', 'verify_timer'):
            src = getattr(job, attr, None)
            if src is not None:
                GLib.source_remove(src)
                setattr(job, attr, None)
        if job in self._jobs:
            self._jobs.remove(job)

    def _commit_group_placement(self, job: _PlacementJob, session_windows: list[dict] | None) -> None:
        if job.finished or job.committed:
            return
        job.committed = True
        self._cache_session_windows(session_windows)
        if job.timeout_timer is not None:
            GLib.source_remove(job.timeout_timer)
            job.timeout_timer = None

        by_id = {int(w['id']): w for w in (session_windows or self.desktop.switcher.live_windows) if isinstance(w, dict)}
        all_members = [*job.join_members, *job.slots]
        resolved = [m for m in all_members if m.get('view_id') and int(m['view_id']) in by_id]
        if not resolved:
            self._finish_job(job)
            return

        first_win = by_id[int(resolved[0]['view_id'])]
        placement = first_win.get('placement') or self._session_placements.get(int(resolved[0]['view_id']))
        if isinstance(placement, list) and len(placement) == 7:
            out_id, aw, ah = int(placement[0]), int(placement[1]), int(placement[2])
        elif job.output_name in self._output_info:
            out_id, aw, ah = self._output_info[job.output_name]
        else:
            out_id, aw, ah = 0, 1280, 720

        if job.layout == LAYOUT_THIRDS and aw < 3 * COMPACT_MIN:
            names = ', '.join(self.app_display_name(s['app_key']) for s in job.slots if s.get('app_key'))
            self._finish_job(job)
            self.show_notice(f'{names or "Tile pair"} opened floating — display is too narrow for three columns')
            return

        switcher = self.desktop.switcher
        placed_ids: list[tuple[int, str]] = []
        # Untile all participating windows first so changing split ratios or
        # layouts can never trigger a transient self-overlap in labwc's occupied().
        if len(resolved) > 1:
            for m in resolved:
                wid = int(m['view_id'])
                win = by_id[wid]
                wp = win.get('placement') or self._session_placements.get(wid)
                if isinstance(wp, list) and len(wp) == 7:
                    bx, by, bw, bh = int(wp[3]), int(wp[4]), max(1, int(wp[5])), max(1, int(wp[6]))
                else:
                    bx, by, bw, bh = 80, 60, max(320, aw // 2), max(240, ah // 2)
                if win.get('tile') or win.get('group_id'):
                    switcher.send_command(
                        f'restore_view {wid} {out_id} {aw} {ah} {bx} {by} {bw} {bh} 0 0'
                    )
        for m in resolved:
            wid = int(m['view_id'])
            win = by_id[wid]
            if win.get('minimized'):
                switcher.send_command(f'minimize_view {wid}')
            if int(win.get('workspace', 0)) != job.workspace:
                switcher.send_command(f'move_view_workspace {wid} {job.workspace}')
            wp = win.get('placement') or self._session_placements.get(wid)
            if isinstance(wp, list) and len(wp) == 7:
                bx, by, bw, bh = int(wp[3]), int(wp[4]), max(1, int(wp[5])), max(1, int(wp[6]))
            else:
                bx, by, bw, bh = 80, 60, max(320, aw // 2), max(240, ah // 2)
            args = [
                wid, out_id, aw, ah, bx, by, bw, bh, 0, 0,
                job.label, job.layout, int(m['cell']),
                job.cuts[0], job.cuts[1], job.cuts[2],
            ]
            switcher.send_command('restore_view ' + ' '.join(map(str, args)))
            placed_ids.append((wid, m.get('app_key') or str(win.get('app_id') or '')))

        for wid, _ in placed_ids:
            switcher.focus_view(wid)

        def _verify_min_size():
            job.verify_timer = None
            if job.finished:
                return False
            def _checked(swins):
                self._cache_session_windows(swins)
                smap = {int(w['id']): w for w in (swins or ()) if isinstance(w, dict)}
                untiled_names = []
                for wid, akey in placed_ids:
                    w = smap.get(wid)
                    if w is not None and not w.get('tile'):
                        untiled_names.append(self.app_display_name(akey))
                self._finish_job(job)
                if untiled_names:
                    label = ', '.join(dict.fromkeys(untiled_names))
                    self.show_notice(f'{label} opened floating — minimum window size does not fit this tile')
            self._refresh_session(_checked)
            return False

        job.verify_timer = GLib.timeout_add(VERIFY_DELAY_MS, _verify_min_size)

    # --- Rename, Reorder, Remove ---

    def rename_pair(self, pair_id: str, new_name: str) -> bool:
        ok = self.desktop.launcher.pins.rename_pair(pair_id, new_name)
        if ok:
            self.desktop.launcher._sync_windows(rebuild=True)
        return ok

    def unpin_pair(self, pair_id: str) -> bool:
        ok = self.desktop.launcher.pins.unpin_pair(pair_id)
        if ok:
            self.desktop.launcher._sync_windows(rebuild=True)
            ov = getattr(self.desktop.switcher, 'overview', None)
            if ov is not None and ov.is_open:
                ov._refresh_view()
        return ok

    def reorder_pair(self, pair_id: str, target_pair_id: str) -> bool:
        ok = self.desktop.launcher.pins.reorder_pair(pair_id, target_pair_id)
        if ok:
            self.desktop.launcher._sync_windows(rebuild=True)
        return ok

    def prompt_rename_pair(self, pair_id: str) -> None:
        pair = self.desktop.launcher.pins.get_pair(pair_id)
        if pair is None:
            return
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            pal = self.desktop.settings.appearance.effective_palette()
            out_name = self._active_output_name()
            layers.send(
                'launcherPairRename',
                show=True,
                pairId=pair['id'],
                name=pair['name'],
                output=out_name,
                dark=pal['scheme'] == 'dark',
                bg=(*pal['menu_bg'], 1),
                cardBg=(*pal['card_bg'], 1),
                border=(*pal['menu_border'], 1),
                ink=(*pal['fg_primary'], 1),
                muted=(*pal['fg_secondary'], 1),
                accent=(*pal['accent_outline'], 1),
                accentFg=(*pal['accent_fg'], 1),
            )
            return
        self._open_gtk_rename_dialog(pair)

    def _open_gtk_rename_dialog(self, pair: dict) -> None:
        if self._rename_dialog is not None:
            self._rename_dialog.destroy()
            self._rename_dialog = None
        dialog = Gtk.Dialog(modal=True, use_header_bar=0)
        self._rename_dialog = dialog
        Layer.init_for_window(dialog)
        Layer.set_namespace(dialog, 'lumenstep-pair-rename')
        Layer.set_layer(dialog, Layer.Layer.TOP)
        Layer.set_keyboard_mode(dialog, Layer.KeyboardMode.EXCLUSIVE)
        mon = self.desktop.launcher.target()
        if mon is not None:
            Layer.set_monitor(dialog, mon)
        dialog.set_title('Rename Tile Pair')
        dialog.set_decorated(False)
        dialog.set_resizable(False)
        card = dialog.get_content_area()
        card.set_spacing(10)
        card.set_margin_top(16)
        card.set_margin_bottom(12)
        card.set_margin_start(18)
        card.set_margin_end(18)
        heading = Gtk.Label(label='Rename Tile Pair', xalign=0)
        entry = Gtk.Entry()
        entry.set_text(pair['name'])
        entry.set_activates_default(True)
        entry.set_width_chars(28)
        card.pack_start(heading, False, False, 0)
        card.pack_start(entry, False, False, 0)
        dialog.add_button('Cancel', Gtk.ResponseType.CANCEL)
        save_btn = dialog.add_button('Save', Gtk.ResponseType.ACCEPT)
        save_btn.set_can_default(True)
        dialog.set_default_response(Gtk.ResponseType.ACCEPT)

        def _respond(widget, response):
            new_name = entry.get_text().strip()
            if self._rename_dialog is widget:
                self._rename_dialog = None
            widget.destroy()
            if response == Gtk.ResponseType.ACCEPT and new_name:
                self.rename_pair(pair['id'], new_name)

        dialog.connect('response', _respond)
        dialog.show_all()
        entry.grab_focus()
        entry.select_region(0, -1)

    # --- Accessible Notice & Lifecycle ---

    def _clear_notice_timer(self) -> None:
        if self._notice_timer is not None:
            GLib.source_remove(self._notice_timer)
            self._notice_timer = None

    def show_notice(self, text: str) -> None:
        self.last_notice = str(text or '')
        self._clear_notice_timer()
        arr = getattr(getattr(self.desktop, 'switcher', None), 'arrangements', None)
        if arr is None or not self.last_notice:
            return
        if arr.message and (arr.message.get('panel', [0, 0, 0, 0])[2] or arr.target):
            return
        out = self._active_output_name()
        if not out:
            return
        arr.update(self._arrange_msg(out, status=self.last_notice, notice=self.last_notice))

        def _dismiss():
            self._notice_timer = None
            if arr.message and arr.message.get('notice') == self.last_notice:
                arr.update({'type': 'arrange'})
            return False

        self._notice_timer = GLib.timeout_add(NOTICE_DURATION_MS, _dismiss)

    def sync_appearance(self) -> None:
        arr = getattr(getattr(self.desktop, 'switcher', None), 'arrangements', None)
        if arr is not None and arr.message:
            arr.fixed.queue_draw()

    def shutdown(self) -> None:
        self.cancel_drag()
        self._clear_notice_timer()
        for job in list(self._jobs):
            self._finish_job(job)
        if self._rename_dialog is not None:
            self._rename_dialog.destroy()
            self._rename_dialog = None
        if self._windows_subscribed and getattr(self.desktop, 'switcher', None) is not None:
            self.desktop.switcher.remove_windows_listener(self._on_windows_update)
            self._windows_subscribed = False
