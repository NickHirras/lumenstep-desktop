# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless Wayland integration tests for Spatial Overview & Trackpad Gestures (W3.1)."""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] != ['unit'])


class OverviewUnitTests(unittest.TestCase):
    def setUp(self):
        sys.path.insert(0, '/desktop')
        import switcher
        self.switcher = switcher
        self.resolver = switcher.AppResolver()

    def test_filter_overview_active_and_cross_workspace_and_excludes_pip(self):
        ws = [
            {'index': 0, 'name': 'Workspace 1', 'windows': 2},
            {'index': 1, 'name': 'Studio', 'windows': 2},
        ]
        windows = [
            {'id': 1, 'app_id': 'LumenEditor', 'title': 'Beta Canvas', 'workspace': 0, 'group_id': 7, 'cell': 1},
            {'id': 2, 'app_id': 'LumenFiles', 'title': 'Alpha Notes', 'workspace': 0, 'group_id': 7, 'cell': 0},
            {'id': 3, 'app_id': 'LumenWatch', 'title': 'Watch — Picture in Picture', 'workspace': 0, 'omnipresent': True, 'pip': True},
            {'id': 4, 'app_id': 'LumenTerminal', 'title': 'Dialog', 'workspace': 0, 'transient': True},
            {'id': 5, 'app_id': 'LumenPreview', 'title': 'Gamma Fullscreen', 'workspace': 1, 'fullscreen': True},
            {'id': 6, 'app_id': 'LumenMail', 'title': 'Delta Docs', 'workspace': 1, 'minimized': True},
        ]
        active = self.switcher.filter_overview_windows(
            windows, ws, active_workspace=0, query='', resolver=self.resolver,
        )
        # Excludes PiP and transient, groups tiled pair sorted by cell ascending
        self.assertEqual([w['id'] for w in active], [2, 1])
        self.assertEqual(active[0]['group_size'], 2)
        self.assertEqual(active[1]['group_pos'], 1)
        self.assertFalse(active[0]['cross_workspace'])

        cross = self.switcher.filter_overview_windows(
            windows, ws, active_workspace=0, query='gamma', resolver=self.resolver,
        )
        self.assertEqual([w['id'] for w in cross], [5])
        self.assertTrue(cross[0]['cross_workspace'])
        self.assertEqual(cross[0]['workspace_name'], 'Studio')
        self.assertTrue(cross[0]['fullscreen'])

        by_app = self.switcher.filter_overview_windows(
            windows, ws, active_workspace=1, query='files', resolver=self.resolver,
        )
        self.assertEqual([w['id'] for w in by_app], [2])
        self.assertTrue(by_app[0]['cross_workspace'])
        self.assertEqual(by_app[0]['workspace_name'], 'Workspace 1')

        # Active workspace matches come before cross-workspace matches
        all_docs = self.switcher.filter_overview_windows(
            [
                {'id': 10, 'app_id': 'LumenEditor', 'title': 'Notes A', 'workspace': 0},
                {'id': 11, 'app_id': 'LumenEditor', 'title': 'Notes B', 'workspace': 1},
            ],
            ws, active_workspace=1, query='notes', resolver=self.resolver,
        )
        self.assertEqual([w['id'] for w in all_docs], [11, 10])

    def test_layout_pairs_stay_on_same_row_and_no_close_all(self):
        ws = [{'index': i, 'name': f'Workspace {i + 1}', 'windows': 1} for i in range(8)]
        items = [
            {'id': 1, 'title': 'Solo', 'app_id': 'LumenMail', 'app_name': 'Mail', 'workspace': 0, 'group_id': 0, 'group_size': 1},
            {'id': 2, 'title': 'Left', 'app_id': 'LumenFiles', 'app_name': 'Files', 'workspace': 0, 'group_id': 9, 'group_size': 2},
            {'id': 3, 'title': 'Right', 'app_id': 'LumenEditor', 'app_name': 'Editor', 'workspace': 0, 'group_id': 9, 'group_size': 2},
            {'id': 4, 'title': 'Extra', 'app_id': 'LumenTerminal', 'app_name': 'Terminal', 'workspace': 0, 'group_id': 0, 'group_size': 1},
        ]
        lay = self.switcher.compute_overview_layout(items, ws, 1600, 1000)
        self.assertFalse(lay['new_pill_enabled'])
        self.assertEqual(len(lay['pill_rects']), 8)
        self.assertEqual(len(lay['card_rects']), 4)
        self.assertEqual(len(lay['group_boxes']), 1)
        self.assertEqual(lay['group_boxes'][0]['label'], 'Paired')
        # Paired cards share identical row y coordinate and do not overlap
        r_left, r_right = lay['card_rects'][1], lay['card_rects'][2]
        self.assertEqual(r_left[1], r_right[1])
        self.assertLess(r_left[0] + r_left[2], r_right[0])
        self.assertNotIn('close_all_rect', lay)

        # Narrow 1024x768 output stays within bounds without overlap
        narrow = self.switcher.compute_overview_layout(items, ws[:2], 1024, 768)
        self.assertTrue(narrow['new_pill_enabled'])
        self.assertEqual(len(narrow['group_boxes']), 1)
        for rect in narrow['card_rects']:
            self.assertGreaterEqual(rect[0], 0)
            self.assertLessEqual(rect[0] + rect[2], 1024)
            self.assertLessEqual(rect[1] + rect[3], 768)


def _fixture_client():
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import GLib, Gtk

    windows = {}

    def on_cmd(*_):
        line = sys.stdin.readline()
        if not line:
            Gtk.main_quit()
            return False
        parts = line.strip().split(' ', 2)
        op = parts[0]
        name = parts[1] if len(parts) > 1 else ''
        if op in ('open', 'fullscreen'):
            title = parts[2] if len(parts) > 2 else name
            win = Gtk.Window(title=title)
            win.set_default_size(520, 340)
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
            box.set_margin_top(24)
            box.set_margin_start(24)
            box.set_margin_end(24)
            lbl = Gtk.Label()
            lbl.set_markup(f'<span size="16000" weight="bold">{GLib.markup_escape_text(title)}</span>')
            lbl.set_xalign(0)
            box.pack_start(lbl, False, False, 0)
            sub = Gtk.Label(label='Overview gesture fixture window', xalign=0)
            box.pack_start(sub, False, False, 0)
            win.add(box)
            if op == 'fullscreen':
                win.fullscreen()
            win.show_all()
            windows[name] = win
        elif op == 'close':
            win = windows.pop(name, None)
            if win:
                win.destroy()
        elif op == 'focus':
            win = windows.get(name)
            if win:
                win.present()
        print('done', flush=True)
        return True

    GLib.io_add_watch(sys.stdin, GLib.IO_IN, on_cmd)
    Gtk.main()


def _run_integration(mode: str, shell_ui: str) -> None:
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gtk
    from PIL import Image

    sys.path.insert(0, '/desktop')
    import shell

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    shots_dir = Path('/shots')
    ov_sock_path = runtime / 'lumen-overview.sock'
    ov_state_path = runtime / 'lumen-overview-state.json'
    ov_ui_path = runtime / 'lumen-overview-ui.json'
    ws_sock_path = runtime / 'lumen-workspaces.sock'
    sw_sock_path = runtime / 'lumen-switcher.sock'

    assert ov_sock_path.exists(), f'Missing {ov_sock_path}'
    assert ws_sock_path.exists(), f'Missing {ws_sock_path}'
    assert sw_sock_path.exists(), f'Missing {sw_sock_path}'

    shell.GLib.set_prgname('LumenStep')
    with unittest.mock.patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    pointer = subprocess.Popen(
        [sys.executable, '/desktop/pointer.py'],
        stdin=subprocess.PIPE, text=True,
    )
    fixture = subprocess.Popen(
        [sys.executable, '-B', __file__, 'client'],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
    )

    def pump(seconds: float = 0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while Gtk.events_pending():
                Gtk.main_iteration_do(False)
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.015)
        if cond is not None:
            raise AssertionError(
                f'Timed out; ov={read_ov_state()}, ws={desktop.workspaces.snapshot_state()}, '
                f'wins={desktop.switcher.live_windows}'
            )

    def read_ov_state() -> dict:
        if not ov_state_path.exists():
            return {}
        return json.loads(ov_state_path.read_text(encoding='utf-8'))

    def read_ov_ui() -> dict:
        if not ov_ui_path.exists():
            return {}
        return json.loads(ov_ui_path.read_text(encoding='utf-8'))

    def ov_cmd(payload: dict):
        # Reuse the shell's persistent socket so rapid synthetic gestures stay ordered.
        assert desktop.switcher.overview.send_cmd(payload), f'Failed to send {payload}'

    def send_swipe(fingers: int, steps: list[tuple[float, float, int]], *, cancelled: bool = False, preview=None):
        t_ms = int(time.monotonic() * 1000) & 0xffffffff
        ov_cmd({'cmd': 'gesture', 'event': 'swipe_begin', 'fingers': fingers, 'time_msec': t_ms})
        pump(0.04)
        mid_states = []
        for dx, dy, dt_ms in steps:
            t_ms = (t_ms + dt_ms) & 0xffffffff
            ov_cmd({'cmd': 'gesture', 'event': 'swipe_update', 'fingers': fingers, 'dx': dx, 'dy': dy, 'time_msec': t_ms})
            pump(max(0.02, dt_ms / 1000.0))
            mid_states.append(read_ov_state().get('gesture', {}))
        if preview and mode == 'native':
            pump(.25)
            capture(preview)
        t_ms = (t_ms + 8) & 0xffffffff
        ov_cmd({'cmd': 'gesture', 'event': 'swipe_end', 'fingers': fingers, 'cancelled': cancelled, 'time_msec': t_ms})
        return mid_states

    def snap_windows() -> dict[str, dict]:
        res = []
        desktop.switcher.snapshot_session(res.append)
        pump(2.5, lambda: bool(res))
        return {w['title']: w for w in res[0]}

    def fcmd(line: str):
        fixture.stdin.write(line + '\n')
        fixture.stdin.flush()
        assert fixture.stdout.readline().strip() == 'done', f'fixture failed on {line}'
        pump(0.25)

    def keys(*args):
        subprocess.run(['wtype', '-s', '70', *args], check=True)
        pump(0.28)

    def ptr(msg: str, wait: float = 0.03):
        pointer.stdin.write(msg + '\n')
        pointer.stdin.flush()
        pump(wait)

    def drag_pointer(x0: float, y0: float, x1: float, y1: float, steps: int = 8):
        ptr(f'{int(round(x0))} {int(round(y0))}', 0.06)
        ptr('down', 0.06)
        for i in range(1, steps + 1):
            t = i / float(steps)
            cx = x0 + (x1 - x0) * t
            cy = y0 + (y1 - y0) * t
            ptr(f'{int(round(cx))} {int(round(cy))}', 0.035)
        ptr('up', 0.08)

    def capture(filename: str):
        out = shots_dir / filename
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(out)], check=True)
        im = Image.open(out).convert('RGB')
        assert im.size == (1600, 1000), im.size
        colors = im.getcolors(maxcolors=2000000)
        assert colors is None or len(colors) > 300, f'Blank screenshot {filename}'

    try:
        pump(1.5, lambda: (
            desktop.workspaces.sock is not None
            and desktop.switcher.sock is not None
            and desktop.switcher.overview.sock is not None
        ))
        pump(3.5, lambda: desktop.layers is not None and bool(desktop.layers.sizes))

        # Verify socket permissions are strictly 0600
        assert (ov_sock_path.stat().st_mode & 0o777) == 0o600

        # 1. Open 4 windows across 2 workspaces (tiled pair on Workspace 1; fullscreen + normal on Workspace 2)
        fcmd('open win1 Alpha Notes')
        fcmd('open win2 Beta Canvas')
        wins = snap_windows()
        desktop.switcher.focus_view(wins['Alpha Notes']['id'])
        pump(0.2)
        keys('-M', 'logo', '-k', 'Left', '-m', 'logo')
        desktop.switcher.focus_view(wins['Beta Canvas']['id'])
        pump(0.2)
        keys('-M', 'logo', '-k', 'Right', '-m', 'logo')
        pump(0.5)
        tiled = snap_windows()
        orig_group = tiled['Alpha Notes'].get('group_id', 0)
        assert orig_group > 0 and tiled['Beta Canvas'].get('group_id') == orig_group, tiled

        desktop.workspaces.create('Studio', switch=True)
        pump(1.2, lambda: desktop.workspaces.count == 2 and desktop.workspaces.active == 1)
        fcmd('fullscreen win3 Gamma Fullscreen')
        fcmd('open win4 Delta Docs')
        pump(0.3)

        # Return to Workspace 1 and focus Alpha Notes
        keys('-M', 'ctrl', '-M', 'logo', '-k', '1', '-m', 'logo', '-m', 'ctrl')
        pump(1.0, lambda: desktop.workspaces.active == 0)
        wmap = snap_windows()
        desktop.switcher.focus_view(wmap['Alpha Notes']['id'])
        pump(0.25)
        assert snap_windows()['Alpha Notes']['focused'], 'Alpha Notes should be focused before swipe'
        print(f'[{mode}/{shell_ui}] 1. Fixture windows & tiled pair ready')

        def shown():
            return read_ov_state()['overview']['desktop']

        def pinch(scale, fingers=4):
            for i, event in enumerate(('pinch_begin', 'pinch_update', 'pinch_end')):
                ov_cmd(dict(cmd='gesture', event=event, time_msec=100 + 40 * i,
                            fingers=fingers, scale=scale))
            pump(0.45)

        up, down = [(0., -28., 35)] * 3, [(0., 28., 35)] * 3
        before = snap_windows()
        if mode == 'native':
            capture('windows.png')
        send_swipe(3, down + up)
        pump(0.4)
        assert not shown()
        send_swipe(3, [(0., 48., 100)], cancelled=True, preview='desktop-preview.png')
        pump(0.4)
        assert not shown()
        send_swipe(3, down)
        pump(0.55)
        assert shown(), read_ov_state()
        if mode == 'native':
            capture('desktop.png')
        send_swipe(3, up)
        pump(0.55)
        assert not shown() and snap_windows() == before, snap_windows()
        keys('-M', 'ctrl', '-M', 'logo', '-k', 'd', '-m', 'logo', '-m', 'ctrl')
        assert shown()
        keys('-k', 'Escape')
        assert not shown() and snap_windows()['Alpha Notes']['focused']
        pinch(1.4, 2)
        assert not shown()
        pinch(1.2)
        assert shown()
        # The first pinch brings the tiled windows back. Only the next opens All Apps.
        pinch(.65)
        assert not shown() and desktop.layers.launcher.search is None
        assert snap_windows() == before, snap_windows()
        pinch(.65)
        assert desktop.layers.launcher.search is not None
        keys('-k', 'Escape')
        assert desktop.layers.launcher.search is None
        # Send discrete events from a real Wayland virtual pointer. A finger
        # axis with the same modifier must stay with the client.
        with subprocess.Popen(['wtype', '-M', 'logo', '-s', '2400', '-m', 'logo']) as modifier:
            pump(.25)
            ptr('finger-down', .1)
            ptr('finger-stop')
            assert not shown()
            ptr('wheel-down', .2)
            assert shown()
            ptr('wheel-up', .25)
            assert not shown() and desktop.layers.launcher.search is None
            pump(.45)
            ptr('wheel-up', .45)
            assert desktop.layers.launcher.search is not None
            ptr('wheel-down', .35)
            assert desktop.layers.launcher.search is None and not shown()
            assert modifier.wait(timeout=2) == 0
        pump(.3)
        assert desktop.layers.launcher.search is None
        prefs = runtime / 'lumen-touch-settings.json'
        original = prefs.read_bytes() if prefs.exists() else None
        try:
            prefs.write_text(json.dumps({'pad.swipeDown': False, 'pad.pinchApps': False}))
            send_swipe(3, down)
            pinch(.65)
            assert not shown() and desktop.layers.launcher.search is None
        finally:
            if original is None:
                prefs.unlink()
            else:
                prefs.write_bytes(original)
        # Right-click the grid in the real Dock and activate its second item.
        for label in ('Show Desktop', 'Restore Windows'):
            launcher = desktop.layers.launcher
            slots = len(launcher.keys()) + len(launcher.apps._transient_order) + 3  # grid, Settings and Trash
            x = 800 - (slots - 1) * (desktop.preferences.size + 16) / 2
            ptr(f'{round(x)} 958', .15)
            ptr('rdown')
            ptr('rup', .3)
            assert [row['title'] for row in launcher.menu_rows] == ['All Apps', label], launcher.menu_rows
            if mode == 'native' and label == 'Show Desktop':
                capture('dock-menu.png')
            keys('-k', 'Down', '-k', 'Return')
            pump(.35)
            assert shown() == (label == 'Show Desktop'), read_ov_state()
        ptr('100 100')
        assert snap_windows()['Alpha Notes']['focused']
        motion = runtime / 'lumen-reduced-motion'
        motion.touch()
        try:
            send_swipe(3, [(0., 20., 18)])
            pump(.15)
            assert shown(), 'short deliberate flick should commit'
            keys('-k', 'Escape')
            assert not shown()
        finally:
            motion.unlink()
        print(f'[{mode}/{shell_ui}] Desktop restore, reversal, flick, shortcut, wheel, Dock and pinch verified')

        # 2. 3-finger swipe up -> Spatial Overview opens with paired tiles grouped
        send_swipe(3, [(0.0, -28.0, 20), (0.0, -28.0, 20), (0.0, -28.0, 20)])
        pump(1.5, lambda: read_ov_state().get('overview', {}).get('open') is True
             and read_ov_ui().get('open') is True)
        ui = read_ov_ui()
        assert ui['backend'] == shell_ui, ui
        assert len(ui['items']) == 2, ui
        assert len(ui['layout']['group_boxes']) == 1, ui['layout']
        if mode == 'native':
            pump(0.45)
            capture(f'{shell_ui}-light-overview.png')

        launcher = desktop.layers.launcher
        send_swipe(3, up, preview='apps-preview.png')
        pump(1.5, lambda: launcher.search is not None and not read_ov_ui()['open'])
        pump(0.4)
        if mode == 'native':
            capture('all-apps.png')
        send_swipe(3, down + up)
        pump(.2)
        assert launcher.search is not None and not read_ov_ui()['open']
        send_swipe(3, down)
        pump(1.5, lambda: launcher.search is None and read_ov_ui()['open'])
        pump(0.25)

        # 3-finger swipe down -> closes Overview restoring focus to Alpha Notes
        send_swipe(3, [(0.0, 28.0, 20), (0.0, 28.0, 20), (0.0, 28.0, 20)])
        pump(1.5, lambda: read_ov_state().get('overview', {}).get('open') is False
             and read_ov_ui().get('open') is False)
        pump(0.25)
        assert snap_windows()['Alpha Notes']['focused'], 'Focus must restore to Alpha Notes after swipe down'
        print(f'[{mode}/{shell_ui}] 2. 3-finger swipe up/down & focus restore verified')

        # 3. Super+Tab -> open Overview, type-to-filter across desks, Escape unwind, Return activate
        keys('-M', 'logo', '-k', 'Tab', '-m', 'logo')
        pump(1.5, lambda: read_ov_state().get('overview', {}).get('open') is True
             and read_ov_ui().get('open') is True)
        pump(0.25)
        keys('Gamma')
        pump(1.2, lambda: read_ov_ui().get('query', '').lower() == 'gamma'
             and len(read_ov_ui().get('items', [])) == 1)
        matched = read_ov_ui()['items'][0]
        assert matched['title'] == 'Gamma Fullscreen', matched
        assert matched['cross_workspace'] is True and matched['workspace'] == 1, matched
        assert matched['workspace_name'] == 'Studio' and matched['fullscreen'] is True, matched

        if mode == 'native':
            pump(0.35)
            capture(f'{shell_ui}-light-search.png')
            desktop.toggle_scheme()
            pump(0.55)
            capture(f'{shell_ui}-dark-search.png')
            keys('-k', 'Escape')
            pump(0.8, lambda: read_ov_ui().get('query') == '' and read_ov_ui().get('open') is True)
            pump(0.4)
            capture(f'{shell_ui}-dark-overview.png')
            desktop.toggle_scheme()
            pump(0.55)
        else:
            keys('-k', 'Escape')
            pump(0.8, lambda: read_ov_ui().get('query') == '' and read_ov_ui().get('open') is True)

        # Re-type Gamma and press Return -> switches to Workspace 2 & focuses Gamma Fullscreen
        keys('Gamma')
        pump(1.2, lambda: len(read_ov_ui().get('items', [])) == 1 and read_ov_ui()['items'][0]['title'] == 'Gamma Fullscreen')
        keys('-k', 'Return')
        pump(1.5, lambda: read_ov_state().get('overview', {}).get('open') is False
             and desktop.workspaces.active == 1)
        pump(0.3)
        after_ret = snap_windows()
        assert after_ret['Gamma Fullscreen']['focused'], after_ret
        print(f'[{mode}/{shell_ui}] 3. Super+Tab, cross-desk search, Escape unwind & Return activation verified')

        # 4. Safeguard + Cross-workspace drag-and-drop (unpairing tiled sibling) + Delete
        keys('-M', 'ctrl', '-M', 'logo', '-k', '1', '-m', 'logo', '-m', 'ctrl')
        pump(1.0, lambda: desktop.workspaces.active == 0)
        keys('-M', 'logo', '-k', 'Tab', '-m', 'logo')
        pump(1.5, lambda: read_ov_ui().get('open') is True and len(read_ov_ui().get('items', [])) == 2)
        ui = read_ov_ui()
        beta_idx = next(i for i, it in enumerate(ui['items']) if it['title'] == 'Beta Canvas')
        br = ui['layout']['card_rects'][beta_idx]
        bx, by = br[0] + br[2] / 2.0, br[1] + br[3] / 2.0

        # Upward flick / empty-space drop MUST NOT close Beta Canvas
        drag_pointer(bx, by, bx, 18.0, steps=6)
        pump(0.35)
        assert read_ov_ui().get('open') is True, 'Empty-space drop must keep Overview open'
        assert 'Beta Canvas' in snap_windows(), 'Upward drag must never close a window'

        # Drag Beta Canvas onto Studio pill (pill index 1)
        pr1 = ui['layout']['pill_rects'][1]
        drag_pointer(bx, by, pr1[0] + pr1[2] / 2.0, pr1[1] + pr1[3] / 2.0, steps=10)
        pump(1.5, lambda: snap_windows()['Beta Canvas']['workspace'] == 1)
        after_drag = snap_windows()
        assert not after_drag['Beta Canvas'].get('group_id'), f'Moved tiled window must unpair: {after_drag}'
        assert after_drag['Alpha Notes']['workspace'] == 0, after_drag
        assert after_drag['Alpha Notes'].get('group_id') == orig_group, f'Sibling must stay tiled: {after_drag}'

        # Drag onto + New Workspace pill and test Delete closes only highlighted window
        ov_cmd({'cmd': 'close', 'restore_focus': True})
        pump(0.8, lambda: not read_ov_ui().get('open'))
        fcmd('open win5 Echo Scratch')
        keys('-M', 'logo', '-k', 'Tab', '-m', 'logo')
        pump(1.5, lambda: read_ov_ui().get('open') is True
             and any(it['title'] == 'Echo Scratch' for it in read_ov_ui().get('items', [])))
        ui2 = read_ov_ui()
        echo_idx = next(i for i, it in enumerate(ui2['items']) if it['title'] == 'Echo Scratch')
        er = ui2['layout']['card_rects'][echo_idx]
        nr = ui2['layout']['new_pill_rect']
        drag_pointer(er[0] + er[2] / 2.0, er[1] + er[3] / 2.0, nr[0] + nr[2] / 2.0, nr[1] + nr[3] / 2.0, steps=10)
        pump(1.5, lambda: desktop.workspaces.count == 3 and snap_windows()['Echo Scratch']['workspace'] == 2)
        # Switch Overview to Workspace 3 by clicking pill 2 and press Delete to close ONLY Echo Scratch
        ui3 = read_ov_ui()
        pr2 = ui3['layout']['pill_rects'][2]
        ptr(f'{int(round(pr2[0] + pr2[2] / 2.0))} {int(round(pr2[1] + pr2[3] / 2.0))}', 0.05)
        ptr('down', 0.05)
        ptr('up', 0.12)
        pump(1.2, lambda: read_ov_ui().get('active_workspace') == 2
             and [it['title'] for it in read_ov_ui().get('items', [])] == ['Echo Scratch'])
        keys('-k', 'Delete')
        pump(1.5, lambda: 'Echo Scratch' not in snap_windows())
        surviving = snap_windows()
        for keep in ('Alpha Notes', 'Beta Canvas', 'Gamma Fullscreen', 'Delta Docs'):
            assert keep in surviving, f'{keep} unexpectedly closed: {surviving}'
        ov_cmd({'cmd': 'close', 'restore_focus': True})
        pump(0.8, lambda: not read_ov_ui().get('open'))
        desktop.workspaces.remove(2)
        pump(1.0, lambda: desktop.workspaces.count == 2)
        desktop.workspaces.switch(index=0)
        pump(0.8, lambda: desktop.workspaces.active == 0)
        print(f'[{mode}/{shell_ui}] 4. Drag-and-drop unpairing, + New Workspace drop, safeguard & Delete verified')

        # 5. 4-finger horizontal trackpad swipes
        # (a) Boundary rubber-band swipe right at Workspace 1
        mids = send_swipe(4, [(45.0, 0.0, 20), (45.0, 0.0, 20), (45.0, 0.0, 20)])
        assert mids and 0.0 < mids[-1]['offset'] < 1600.0 * 0.18 + 1.0, mids
        pump(1.5, lambda: read_ov_state()['gesture']['mode'] == 'idle')
        g = read_ov_state()['gesture']
        assert g['outcome'] == 'rebound' and g['active_workspace'] == 0, g

        # (b) Sub-threshold slow swipe left (< 22%, low velocity) -> rebounds
        mids = send_swipe(4, [(-40.0, 0.0, 120), (-40.0, 0.0, 120), (-40.0, 0.0, 120), (-40.0, 0.0, 120)])
        assert mids and abs(mids[-1]['offset'] - (-160.0)) < 2.0, mids
        pump(1.5, lambda: read_ov_state()['gesture']['mode'] == 'idle')
        g = read_ov_state()['gesture']
        assert g['outcome'] == 'rebound' and g['active_workspace'] == 0, g

        # (c) Full swipe left (> 25%) -> 1:1 tracking and spatialSlow commit to Workspace 2
        mids = send_swipe(4, [(-110.0, 0.0, 25), (-110.0, 0.0, 25), (-110.0, 0.0, 25), (-110.0, 0.0, 25)])
        assert mids and abs(mids[-1]['offset'] - (-440.0)) < 2.0, mids
        pump(1.5, lambda: read_ov_state()['gesture']['mode'] == 'idle'
             and read_ov_state()['gesture']['active_workspace'] == 1)
        g = read_ov_state()['gesture']
        assert g['outcome'] == 'commit' and g['settle_ms'] > 0, g

        # (d) Fast short flick right (>= 550 units/s) -> commits back to Workspace 1
        send_swipe(4, [(40.0, 0.0, 16), (40.0, 0.0, 16), (40.0, 0.0, 16)])
        pump(1.5, lambda: read_ov_state()['gesture']['mode'] == 'idle'
             and read_ov_state()['gesture']['active_workspace'] == 0)
        g = read_ov_state()['gesture']
        assert g['outcome'] == 'commit' and g['last_vx'] >= 550.0, g

        # (e) Reduce Motion (0 ms) check
        rm_flag = runtime / 'lumen-reduced-motion'
        rm_flag.touch()
        try:
            mids = send_swipe(4, [(-220.0, 0.0, 25), (-220.0, 0.0, 25)])
            assert mids and mids[-1]['offset'] == 0.0, mids
            pump(0.8, lambda: read_ov_state()['gesture']['mode'] == 'idle'
                 and read_ov_state()['gesture']['active_workspace'] == 1)
            g = read_ov_state()['gesture']
            assert g['outcome'] == 'commit' and g['settle_ms'] == 0 and g['last_reduced_motion'] is True, g
        finally:
            rm_flag.unlink(missing_ok=True)
        print(f'[{mode}/{shell_ui}] 5. 4-finger boundary, rebound, full, flick & Reduce Motion swipes verified')

        assert desktop.layers is not None, 'AppKit layers dropped during overview-gestures test'
    finally:
        desktop.switcher.shutdown()
        desktop.workspaces.shutdown()
        if desktop.layers:
            desktop.layers.stop()
        pointer.stdin.close()
        fixture.stdin.close()
        for proc in (pointer, fixture):
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()


if __name__ == '__main__':
    if len(sys.argv) >= 2 and sys.argv[1] == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(OverviewUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if len(sys.argv) >= 2 and sys.argv[1] == 'client':
        _fixture_client()
        raise SystemExit(0)
    _run_integration(sys.argv[1], sys.argv[2])
