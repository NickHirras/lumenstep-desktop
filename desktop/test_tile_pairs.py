# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless Wayland tests for Drag-to-Tile & Saved Named Tile Pairs (W5.2)."""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit']))

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
gi.require_version('Gio', '2.0')
gi.require_version('GLib', '2.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gdk, Gio, GLib, Gtk

from catalog import Pins
from tile_pairs import (
    LAYOUT_PAIR,
    LAYOUT_QUARTERS,
    LAYOUT_STACK,
    LAYOUT_THIRDS,
    TILE_UNIT,
    TilePairsController,
    default_cuts,
    pair_accessible_label,
    pair_key,
    resolve_snap_target,
    tile_box,
)


def _write_app_svg(path: Path, c1: str, c2: str, glyph: str):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        f'<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 32 32">'
        f'<defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1">'
        f'<stop stop-color="{c1}"/><stop offset="1" stop-color="{c2}"/>'
        f'</linearGradient></defs>'
        f'<rect x="1" y="1" width="30" height="30" rx="7" fill="url(#g)"/>'
        f'{glyph}</svg>\n'
    )


def _run_fixture_app(app_id: str, title: str, accent_hex: str, min_width: int = 0):
    """Lightweight Wayland GTK3 fixture window with readable sample content."""
    if not accent_hex.startswith('#'):
        accent_hex = '#' + accent_hex
    GLib.set_prgname(app_id)
    Gdk.set_program_class(app_id)
    win = Gtk.Window(title=title)
    win.set_default_size(max(440, min_width), 340)
    if min_width > 0:
        win.set_size_request(min_width, 280)
    css = Gtk.CssProvider()
    css.load_from_data(f"""
        window {{ background: #f6f8fc; color: #202b43; }}
        .tp-hdr {{ background: {accent_hex}; color: white; padding: 14px 18px; font-weight: bold; font-size: 15px; }}
        .tp-body {{ padding: 18px; font-size: 13px; }}
        .tp-card {{ background: white; border: 1px solid #cbd2e0; border-radius: 10px; padding: 12px 14px; }}
    """.encode())
    Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), css, 820)
    outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
    hdr = Gtk.Label(label=title, xalign=0)
    hdr.get_style_context().add_class('tp-hdr')
    outer.pack_start(hdr, False, False, 0)
    body = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
    body.get_style_context().add_class('tp-body')
    for heading, text in (
        ('Workspace Document', f'Live Wayland window for {title} ({app_id}).'),
        ('Tile Group State', 'Flush shared divider resize and Alt+Tab group switching enabled.'),
    ):
        card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        card.get_style_context().add_class('tp-card')
        card.pack_start(Gtk.Label(label=heading, xalign=0), False, False, 0)
        lbl = Gtk.Label(label=text, xalign=0)
        lbl.set_line_wrap(True)
        card.pack_start(lbl, False, False, 0)
        body.pack_start(card, False, False, 0)
    outer.pack_start(body, True, True, 0)
    win.add(outer)
    win.connect('destroy', Gtk.main_quit)
    win.show_all()
    Gtk.main()


class TilePairsUnitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_snap_zones_corners_and_vacancies(self):
        out_size = (1440, 900)
        work_area = (0, 36, 1440, 784)
        dock_rect = (420, 828, 600, 64)

        # Dock return cancels cleanly.
        self.assertIsNone(resolve_snap_target(600, 850, out_size, work_area, [], dock_rect=dock_rect))
        # Center of empty desktop cancels cleanly.
        self.assertIsNone(resolve_snap_target(720, 420, out_size, work_area, [], dock_rect=dock_rect))

        # Edges -> Side by side / Stacked.
        left = resolve_snap_target(20, 420, out_size, work_area, [], dock_rect=dock_rect)
        self.assertIsNotNone(left)
        self.assertEqual((left.layout, left.cell), (LAYOUT_PAIR, 0))
        self.assertEqual(left.frame, (0, 36, 720, 784))

        right = resolve_snap_target(1420, 420, out_size, work_area, [], dock_rect=dock_rect)
        self.assertEqual((right.layout, right.cell), (LAYOUT_PAIR, 1))
        self.assertEqual(right.frame, (720, 36, 720, 784))

        top = resolve_snap_target(720, 12, out_size, work_area, [], dock_rect=dock_rect)
        self.assertEqual((top.layout, top.cell), (LAYOUT_STACK, 0))

        # Bottom outside dock_rect (dock is 420..1020) and outside left edge zone (0..140) -> Stacked bottom.
        bottom = resolve_snap_target(280, 880, out_size, work_area, [], dock_rect=dock_rect)
        self.assertEqual((bottom.layout, bottom.cell), (LAYOUT_STACK, 1))

        # 32x32 corners take priority -> Quarters.
        tl = resolve_snap_target(10, 10, out_size, work_area, [], dock_rect=dock_rect)
        br = resolve_snap_target(1430, 890, out_size, work_area, [], dock_rect=dock_rect)
        self.assertEqual((tl.layout, tl.cell), (LAYOUT_QUARTERS, 0))
        self.assertEqual((br.layout, br.cell), (LAYOUT_QUARTERS, 3))

        # Complementary vacancy detection with custom 60/40 cut.
        custom_cuts = [3_600_000, 4_000_000, 3_000_000]
        live = [{
            'id': 11, 'app_id': 'AlphaNotes', 'output': 'HEADLESS-1', 'workspace': 0,
            'group_id': 7, 'cell': 0, 'tile_layout': LAYOUT_PAIR,
        }]
        session_tiles = {11: [7, LAYOUT_PAIR, 0, *custom_cuts]}
        vac = resolve_snap_target(
            1000, 420, out_size, work_area, live,
            output_name='HEADLESS-1', session_tiles=session_tiles, dock_rect=dock_rect,
        )
        self.assertIsNotNone(vac)
        self.assertTrue(vac.is_vacancy)
        self.assertEqual((vac.layout, vac.cell, vac.join_group_id), (LAYOUT_PAIR, 1, 7))
        self.assertEqual(vac.cuts, tuple(custom_cuts))
        self.assertEqual(vac.frame, (864, 36, 576, 784))

        # Occupied cell reports error on edge hit.
        occ = resolve_snap_target(
            20, 420, out_size, work_area, live,
            output_name='HEADLESS-1', session_tiles=session_tiles, dock_rect=dock_rect,
        )
        self.assertIsNotNone(occ)
        self.assertEqual(occ.error, 'Occupied')

        # Odd-width 1001 thirds match tile-geometry.h boundaries exactly.
        boxes = [tile_box(LAYOUT_THIRDS, c, default_cuts(LAYOUT_THIRDS), (0, 0, 1001, 600)) for c in range(3)]
        self.assertEqual([(b[0], b[2]) for b in boxes], [(0, 334), (334, 333), (667, 334)])

    def test_pins_pairs_roundtrip_and_accessible_labels(self):
        cfg = self.root / 'lumenstep'
        cfg.mkdir(parents=True)
        dock_file = cfg / 'dock.json'
        dock_file.write_text(json.dumps(['org.lumenstep.editor.desktop']))
        with patch.dict(os.environ, {'XDG_CONFIG_HOME': str(self.root)}):
            pins = Pins(['default.desktop'])
            pins.path = dock_file
            pins.watch_path = dock_file
            pins.reload()
            saved = pins.pin_pair(
                'Alpha Notes + Beta Canvas', LAYOUT_PAIR, [3_600_000, 4_000_000, 3_000_000],
                [{'app': 'alpha.desktop', 'cell': 0}, {'app': 'beta.desktop', 'cell': 1}],
            )
            self.assertEqual(pair_accessible_label(saved), 'Alpha Notes and Beta Canvas tile pair')
            self.assertEqual(pair_accessible_label({'name': 'A + B + C'}), 'A, B, and C tile pair')
            self.assertEqual(pair_accessible_label({'name': 'Studio Split'}), 'Studio Split tile pair')
            self.assertEqual(pair_key(saved['id']), f"pair:{saved['id']}")
            pins.rename_pair(saved['id'], 'Studio Split')
            self.assertEqual(pins.get_pair(saved['id'])['name'], 'Studio Split')
            self.assertTrue(pins.unpin_pair(saved['id']))
            self.assertEqual(json.loads(dock_file.read_text()), ['org.lumenstep.editor.desktop'])

    def test_min_size_fallback_and_launch_timeout_cleanup(self):
        notices = []
        sent = []
        listeners = []

        def fake_snapshot(cb):
            cb([
                {'id': 1, 'app_id': 'Wide', 'output': 'HEADLESS-1', 'workspace': 0,
                 'placement': [999, 900, 720, 10, 10, 600, 400]},
            ])

        desktop = SimpleNamespace(
            layers=None,
            views={},
            preferences=SimpleNamespace(dodge=False, size=48),
            workspaces=SimpleNamespace(active_index=0),
            switcher=SimpleNamespace(
                live_windows=[],
                output_name='HEADLESS-1',
                arrangements=SimpleNamespace(message=None, target=None, update=lambda m: None),
                resolver=SimpleNamespace(
                    resolve_desktop_entry=lambda a, i='': ('wide.desktop', None) if a == 'Wide' else (None, None),
                    display_name=lambda a, t='', i='': a,
                ),
                snapshot_session=fake_snapshot,
                send_command=lambda cmd: sent.append(cmd) or True,
                focus_view=lambda wid: sent.append(f'focus_view {wid}') or True,
                add_windows_listener=lambda cb: listeners.append(cb),
                remove_windows_listener=lambda cb: listeners.remove(cb) if cb in listeners else None,
            ),
            launcher=SimpleNamespace(
                catalog=SimpleNamespace(apps={'wide.desktop': SimpleNamespace(get_display_name=lambda: 'Wide Studio')}),
                pins=SimpleNamespace(get_pair=lambda _pid: None, pairs=[]),
                active_output=lambda: 'HEADLESS-1',
                launch=Mock(),
            ),
        )
        ctrl = TilePairsController(desktop)
        ctrl.show_notice = lambda text: notices.append(text)

        # Narrow display refuses THREE COLUMNS gracefully without crashing.
        desktop.switcher.live_windows = [
            {'id': 1, 'app_id': 'Wide', 'output': 'HEADLESS-1', 'workspace': 0},
        ]
        ctrl._start_placement_job(
            'HEADLESS-1', 0, LAYOUT_THIRDS, tuple(default_cuts(LAYOUT_THIRDS)),
            [{'app_key': 'wide.desktop', 'cell': 0, 'view_id': 1}], [], timeout=0.5,
        )
        deadline = time.monotonic() + 1.0
        while not notices and time.monotonic() < deadline:
            while GLib.MainContext.default().iteration(False):
                pass
            time.sleep(0.01)
        self.assertTrue(any('too narrow' in n.lower() for n in notices), notices)
        self.assertEqual(ctrl._jobs, [])

        # Missing app times out cleanly and removes active job.
        desktop.switcher.live_windows = []
        ctrl._start_placement_job(
            'HEADLESS-1', 0, LAYOUT_PAIR, tuple(default_cuts(LAYOUT_PAIR)),
            [{'app_key': 'wide.desktop', 'cell': 0, 'view_id': 0}], [], timeout=0.15,
        )
        self.assertEqual(len(ctrl._jobs), 1)
        desktop.launcher.launch.assert_called_once_with('wide.desktop')
        deadline = time.monotonic() + 1.0
        while ctrl._jobs and time.monotonic() < deadline:
            while GLib.MainContext.default().iteration(False):
                pass
            time.sleep(0.01)
        self.assertEqual(ctrl._jobs, [])
        self.assertTrue(any('timed out' in n.lower() for n in notices), notices)
        # Late window after timeout must not re-enqueue or send restore_view.
        sent.clear()
        ctrl._on_windows_update([{'id': 55, 'app_id': 'Wide', 'workspace': 0}])
        self.assertEqual(sent, [])
        ctrl.shutdown()


def _atspi_names():
    import gi as _gi
    _gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi
    Atspi.init()

    def walk(obj):
        yield obj
        for i in range(obj.get_child_count()):
            ch = obj.get_child_at_index(i)
            if ch:
                yield from walk(ch)

    return [o.get_name() for o in walk(Atspi.get_desktop(0)) if o.get_name()]


def _wait_atspi(substr: str, timeout: float = 6.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        proc = subprocess.Popen(
            ['python3', '-B', __file__, 'atspi', substr],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        while proc.poll() is None:
            while GLib.MainContext.default().iteration(False):
                pass
            time.sleep(0.02)
        if proc.returncode == 0:
            return
        time.sleep(0.1)
    raise AssertionError(f'AT-SPI label containing {substr!r} not found')


def _run_shell_integration(shell_ui: str):
    import shell

    shots_dir = Path('/shots')
    out_dir = Path('/out')
    home = Path(os.environ['HOME'])
    cfg_dir = home / '.config' / 'lumenstep'
    apps_dir = home / '.local' / 'share' / 'applications'
    icons_dir = home / '.local' / 'share' / 'icons' / 'hicolor' / 'scalable' / 'apps'
    cfg_dir.mkdir(parents=True, exist_ok=True)
    apps_dir.mkdir(parents=True, exist_ok=True)
    icons_dir.mkdir(parents=True, exist_ok=True)

    # Create 3 real GTK3 Wayland fixture apps + crisp SVG icons.
    fixtures = [
        ('alpha-notes.desktop', 'AlphaNotes', 'Alpha Notes', '#38bdf8', '#2563eb', 0,
         '<path d="M8 9h16M8 15h12M8 21h9" stroke="white" stroke-width="2.4" stroke-linecap="round"/>'),
        ('beta-canvas.desktop', 'BetaCanvas', 'Beta Canvas', '#f472b6', '#be185d', 0,
         '<rect x="7" y="8" width="18" height="16" rx="3" stroke="white" stroke-width="2.2" fill="none"/>'
         '<circle cx="13" cy="14" r="2.2" fill="white"/><path d="M8 22l6-5 5 4 5-5" stroke="white" stroke-width="2" fill="none"/>'),
        ('wide-studio.desktop', 'WideStudio', 'Wide Studio', '#fbbf24', '#d97706', 1100,
         '<path d="M6 11h20v10H6zM11 11v10M21 11v10" stroke="white" stroke-width="2" fill="none"/>'),
    ]
    desktop_infos = {}
    for dkey, app_id, label, c1, c2, min_w, glyph in fixtures:
        icon_name = dkey.removesuffix('.desktop')
        _write_app_svg(icons_dir / f'{icon_name}.svg', c1, c2, glyph)
        dpath = apps_dir / dkey
        dpath.write_text(
            '[Desktop Entry]\n'
            'Type=Application\n'
            f'Name={label}\n'
            f'Exec=python3 -B /desktop/test_tile_pairs.py app {app_id} "{label}" {c2.lstrip("#")} {min_w}\n'
            f'Icon={icon_name}\n'
            f'StartupWMClass={app_id}\n'
        )
        info = Gio.DesktopAppInfo.new_from_filename(str(dpath))
        assert info is not None, dpath
        desktop_infos[dkey] = info

    theme = Gtk.IconTheme.get_default()
    if theme is not None:
        theme.append_search_path(str(home / '.local' / 'share' / 'icons'))

    os.environ['LUMEN_DOCK_PERSIST'] = '1'
    os.environ['XDG_CURRENT_DESKTOP'] = 'LumenStep'

    def pump(seconds: float = 0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while GLib.MainContext.default().iteration(False):
                pass
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.015)
        if cond is not None:
            raise AssertionError(f'[{shell_ui}] Timed out waiting for condition')

    def capture(filename: str):
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / filename)], check=True)

    def session_list():
        box = {'done': False, 'wins': []}
        desktop.switcher.snapshot_session(lambda ws: box.update(done=True, wins=ws or []))
        pump(3.0, lambda: box['done'])
        return box['wins']

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    try:
        if shell_ui == 'appkit':
            pump(6.0, lambda: desktop.layers is not None and bool(desktop.layers.sizes))
            out_name = next(iter(desktop.layers.sizes))
        else:
            assert desktop.layers is None
            pump(0.5)
            out_name = 'HEADLESS-1'

        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
            pump(0.35)

        # Register real Gio.DesktopAppInfo fixture apps into catalog & Dock pins.
        desktop.switcher.resolver.clear_cache()
        for dkey, info in desktop_infos.items():
            desktop.launcher.catalog.apps[dkey] = info
        desktop.launcher.pins.order = ['alpha-notes.desktop', 'beta-canvas.desktop', 'wide-studio.desktop']
        desktop.launcher.pins._has_explicit_apps = True
        desktop.launcher.pins.pairs = []
        desktop.launcher.pins._write(desktop.launcher.pins.order.copy(), [])
        desktop.launcher._sync_windows(rebuild=True)
        pump(0.45)

        tp = desktop.tile_pairs
        dock_rect = (420, 828, 600, 64)

        # 1. Escape drag cancellation -> preview renders, Escape dismisses, ZERO launch!
        tp.start_drag('alpha-notes.desktop', output_name=out_name, source='dock', dock_rect=dock_rect)
        t_left = tp.update_drag(30, 420, output_name=out_name, dock_rect=dock_rect)
        assert t_left is not None and (t_left.layout, t_left.cell) == (LAYOUT_PAIR, 0), t_left
        pump(0.25)
        assert desktop.switcher.arrangements.target is not None
        tp.cancel_drag()
        pump(0.35)
        assert not [w for w in session_list() if w.get('app_id') == 'AlphaNotes']
        print(f'[{shell_ui}] 1. Drag-to-tile preview + Escape cancellation verified (zero launch)')

        # 2. Keyboard Open Tiled -> Left Half on Alpha Notes.
        alpha_menu = desktop.launcher.menu_items('alpha-notes.desktop', context=True)
        left_action = next(fn for ident, _, fn in alpha_menu if ident == 'tile-left')
        left_action()
        pump(6.0, lambda: any(w.get('app_id') == 'AlphaNotes' and w.get('group_id', 0) > 0
                              for w in desktop.switcher.live_windows))
        swins = session_list()
        alpha_win = next(w for w in swins if w.get('app_id') == 'AlphaNotes')
        assert alpha_win['tile'][1:3] == [LAYOUT_PAIR, 0], alpha_win
        print(f'[{shell_ui}] 2. Keyboard Open Tiled · Left Half placed Alpha Notes ({alpha_win["tile"]})')

        # 3. Verify Pair Beside Active Window menu entry on Beta Canvas, show Drag-from-Dock preview in Light & Dark.
        beta_menu = desktop.launcher.menu_items('beta-canvas.desktop', context=True)
        assert any(ident == 'tile-pair-beside' and 'Alpha Notes' in lbl for ident, lbl, _ in beta_menu), beta_menu

        tp.start_drag('beta-canvas.desktop', output_name=out_name, source='dock', dock_rect=dock_rect)
        t_right = tp.update_drag(1100, 420, output_name=out_name, dock_rect=dock_rect)
        assert t_right is not None and t_right.is_vacancy and t_right.join_group_id > 0, t_right
        pump(0.35)
        capture(f'{shell_ui}-drag-preview-light.png')
        desktop.toggle_scheme()
        pump(0.35)
        capture(f'{shell_ui}-drag-preview-dark.png')
        desktop.toggle_scheme()
        pump(0.25)

        # Drop Beta Canvas onto Right Half vacancy -> forms live compositor tile group!
        assert tp.commit_drag(1100, 420) is True
        pump(6.0, lambda: (
            (a := next((w for w in desktop.switcher.live_windows if w.get('app_id') == 'AlphaNotes'), None))
            and (b := next((w for w in desktop.switcher.live_windows if w.get('app_id') == 'BetaCanvas'), None))
            and a.get('group_id', 0) > 0 and a.get('group_id') == b.get('group_id')
        ))
        swins = session_list()
        alpha_win = next(w for w in swins if w.get('app_id') == 'AlphaNotes')
        beta_win = next(w for w in swins if w.get('app_id') == 'BetaCanvas')
        assert alpha_win['tile'][0] == beta_win['tile'][0] > 0
        # Verify flush shared boundary!
        assert alpha_win['client'][0] + alpha_win['client'][2] == beta_win['client'][0], (alpha_win, beta_win)
        print(f'[{shell_ui}] 3. Drag-to-tile drop formed live tile group {alpha_win["tile"][0]} with flush edge')

        # 4. Apply custom 60/40 divider split (cut[0] = 3_600_000) via restore_view, open Spatial Overview!
        cuts_60_40 = [3_600_000, 4_000_000, 3_000_000]
        oid, aw, ah = alpha_win['placement'][0], alpha_win['placement'][1], alpha_win['placement'][2]
        # Untile/restore via fresh group label; send BetaCanvas first so AlphaNotes never overlaps BetaCanvas's old 50/50 frame.
        for cell_idx, win in ((1, beta_win), (0, alpha_win)):
            p = win['placement']
            cmd = (
                f"restore_view {win['id']} {oid} {aw} {ah} {p[3]} {p[4]} {p[5]} {p[6]} 0 0 9001 {LAYOUT_PAIR} {cell_idx} "
                f"{cuts_60_40[0]} {cuts_60_40[1]} {cuts_60_40[2]}"
            )
            desktop.switcher.send_command(cmd)
        pump(0.45)
        swins = session_list()
        alpha_win = next(w for w in swins if w.get('app_id') == 'AlphaNotes')
        beta_win = next(w for w in swins if w.get('app_id') == 'BetaCanvas')
        assert alpha_win['tile'][3] == 3_600_000, (alpha_win, beta_win)
        assert alpha_win['client'][0] + alpha_win['client'][2] == beta_win['client'][0]

        # Open Spatial Overview -> verify Paired container + Pin Pair pill button -> capture Light & Dark.
        ov = desktop.switcher.overview
        if ov.sock is not None:
            ov.send_cmd({'cmd': 'open'})
        else:
            ov._handle_overview_msg({'open': True, 'output': out_name, 'active_workspace': 0})
        pump(3.0, lambda: ov.is_open and ov.layout and len(ov.layout.get('group_boxes', ())) == 1)
        gb = ov.layout['group_boxes'][0]
        assert gb['label'] == 'Paired' and gb['pin_label'] == 'Pin Pair', gb
        pump(0.55)
        capture(f'{shell_ui}-overview-pin-pair-light.png')
        desktop.toggle_scheme()
        pump(0.45)
        capture(f'{shell_ui}-overview-pin-pair-dark.png')
        desktop.toggle_scheme()
        pump(0.3)

        # Confirm Dock context menu also offers Pin Tile Pair to Dock.
        grouped_menu = desktop.launcher.menu_items('alpha-notes.desktop', context=True)
        assert any(ident == 'tile-pin-pair' and 'Alpha Notes + Beta Canvas' in lbl for ident, lbl, _ in grouped_menu), grouped_menu

        # Trigger Pin Pair from Spatial Overview!
        ov._pin_group(gb['group_id'], workspace=gb.get('workspace', 0))
        dock_json = cfg_dir / 'dock.json'
        pump(3.0, lambda: len(desktop.launcher.pins.pairs) == 1)
        saved_pair = desktop.launcher.pins.pairs[0]
        assert saved_pair['cuts'][0] == 3_600_000, saved_pair
        assert saved_pair['name'] == 'Alpha Notes + Beta Canvas', saved_pair
        saved_json = json.loads(dock_json.read_text())
        assert saved_json['pairs'][0]['cuts'][0] == 3_600_000, saved_json

        # Close Overview and verify Dock AT-SPI label!
        if ov.sock is not None:
            ov.send_cmd({'cmd': 'close', 'restore_focus': True})
        else:
            ov._hide_now()
        pump(2.0, lambda: not ov.is_open)
        pump(0.4)
        _wait_atspi('Alpha Notes and Beta Canvas tile pair')
        print(f'[{shell_ui}] 4. Pinned 60/40 Tile Pair + AT-SPI "Alpha Notes and Beta Canvas tile pair" verified')

        # 5. Close both windows -> click/activate pinned Tile Pair -> auto-launch & restore exact 60/40 split!
        for w in (alpha_win, beta_win):
            desktop.switcher.close_view(w['id'])
        pump(4.0, lambda: not any(w.get('app_id') in ('AlphaNotes', 'BetaCanvas') for w in desktop.switcher.live_windows))
        assert tp.activate_pair(saved_pair['id'], output_name=out_name) is True
        pump(8.0, lambda: (
            (a := next((w for w in desktop.switcher.live_windows if w.get('app_id') == 'AlphaNotes'), None))
            and (b := next((w for w in desktop.switcher.live_windows if w.get('app_id') == 'BetaCanvas'), None))
            and a.get('group_id', 0) > 0 and a.get('group_id') == b.get('group_id')
        ))
        pump(0.45)
        swins = session_list()
        alpha2 = next(w for w in swins if w.get('app_id') == 'AlphaNotes')
        beta2 = next(w for w in swins if w.get('app_id') == 'BetaCanvas')
        assert alpha2['tile'][0] == beta2['tile'][0] > 0
        assert alpha2['tile'][3] == 3_600_000 and beta2['tile'][3] == 3_600_000, (alpha2, beta2)
        assert alpha2['client'][0] + alpha2['client'][2] == beta2['client'][0], (alpha2, beta2)

        # Verify re-activating raises existing group with zero duplicate windows!
        count_before = len([w for w in swins if w.get('app_id') in ('AlphaNotes', 'BetaCanvas')])
        assert tp.activate_pair(saved_pair['id'], output_name=out_name) is True
        pump(0.5)
        swins_after = session_list()
        assert len([w for w in swins_after if w.get('app_id') in ('AlphaNotes', 'BetaCanvas')]) == count_before

        # Capture restored 60/40 split-screen app pair + Dock Tile Pair context menu (Light & Dark)!
        pk = pair_key(saved_pair['id'])
        if shell_ui == 'gtk':
            view = next(iter(desktop.views.values()))
            desktop.launcher.popup(view, pk, context=True)
            pump(0.45)
            capture(f'{shell_ui}-pair-restored-menu-light.png')
            desktop.toggle_scheme()
            pump(0.45)
            desktop.launcher.popup(view, pk, context=True)
            pump(0.35)
            capture(f'{shell_ui}-pair-restored-menu-dark.png')
            desktop.toggle_scheme()
            desktop.launcher.close_menu()
        else:
            desktop.layers.launcher.menu(pk, {'output': out_name, 'offset': 210, 'bottom': 80}, context=True)
            pump(0.45)
            capture(f'{shell_ui}-pair-restored-menu-light.png')
            desktop.toggle_scheme()
            pump(0.45)
            desktop.layers.launcher.menu(pk, {'output': out_name, 'offset': 210, 'bottom': 80}, context=True)
            pump(0.35)
            capture(f'{shell_ui}-pair-restored-menu-dark.png')
            desktop.toggle_scheme()
            desktop.layers.launcher.close_menu()
        print(f'[{shell_ui}] 5. Closed & relaunched pinned Tile Pair into exact 60/40 group + no duplicate on re-click')

        # Close Alpha & Beta before testing min-size fallback.
        for w in (alpha2, beta2):
            desktop.switcher.close_view(w['id'])
        pump(4.0, lambda: not any(w.get('app_id') in ('AlphaNotes', 'BetaCanvas') for w in desktop.switcher.live_windows))

        # 6. Minimum-size fallback: Wide Studio (min_width=1100) into 720px Left Half floats with notice!
        tp.last_notice = ''
        tp.open_app_tiled('wide-studio.desktop', LAYOUT_PAIR, 0, output_name=out_name)
        pump(6.0, lambda: 'floating' in tp.last_notice.lower())
        swins = session_list()
        wide_win = next(w for w in swins if w.get('app_id') == 'WideStudio')
        assert 'tile' not in wide_win, wide_win
        desktop.switcher.close_view(wide_win['id'])
        pump(3.0, lambda: not any(w.get('app_id') == 'WideStudio' for w in desktop.switcher.live_windows))
        print(f'[{shell_ui}] 6. Minimum-size fallback floated Wide Studio with notice: {tp.last_notice}')

        # 7. Rename Tile Pair + Reduce Motion (0 ms) + Remove Tile Pair from Dock.
        assert tp.rename_pair(saved_pair['id'], 'Studio Split') is True
        pump(0.35)
        _wait_atspi('Studio Split tile pair')
        assert json.loads(dock_json.read_text())['pairs'][0]['name'] == 'Studio Split'

        os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
        try:
            tp.start_drag('alpha-notes.desktop', output_name=out_name, source='dock', dock_rect=dock_rect)
            tp.update_drag(30, 420, output_name=out_name, dock_rect=dock_rect)
            assert desktop.switcher.arrangements.animate is False
            assert desktop.switcher.arrangements.frame == desktop.switcher.arrangements.target
            tp.cancel_drag()
        finally:
            os.environ.pop('LUMEN_REDUCED_MOTION', None)

        assert tp.unpin_pair(saved_pair['id']) is True
        pump(0.3)
        assert desktop.launcher.pins.pairs == []
        print(f'[{shell_ui}] 7. Rename, Reduce Motion (0 ms), and Remove Tile Pair verified')

        if shell_ui == 'appkit':
            assert desktop.layers is not None
    finally:
        for w in list(desktop.switcher.live_windows):
            if w.get('app_id') in ('AlphaNotes', 'BetaCanvas', 'WideStudio'):
                desktop.switcher.close_view(w['id'])
        pump(0.3)
        desktop.tile_pairs.shutdown()
        desktop.launcher.shutdown()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'unit'
    if mode == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(TilePairsUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if mode == 'app':
        _run_fixture_app(sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5]))
    elif mode == 'atspi':
        target = sys.argv[2]
        names = _atspi_names()
        raise SystemExit(0 if any(target in n for n in names) else 1)
    elif mode == 'shell':
        _run_shell_integration(sys.argv[2])
    else:
        raise SystemExit(f'Unknown mode: {mode}')
