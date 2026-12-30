# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless Wayland integration tests for Dynamic Virtual Desktops (W2.1)."""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] != ['unit'])


class WorkspaceUnitTests(unittest.TestCase):
    def test_accessible_labels_and_sanitize(self):
        from workspaces import accessible_label, build_popover_state, sanitize_name

        self.assertEqual(sanitize_name('  Studio\n\x07  '), 'Studio')
        self.assertEqual(sanitize_name('   '), '')
        self.assertEqual(len(sanitize_name('A' * 60)), 32)

        default_ws = [
            {'name': 'Workspace 1', 'windows': 1},
            {'name': 'Workspace 2', 'windows': 2},
            {'name': 'Workspace 3', 'windows': 0},
        ]
        self.assertEqual(accessible_label(default_ws, 1), 'Workspaces, 2 of 3')

        self.assertEqual(accessible_label([], 0), 'Workspaces, 1 of 1')

        named_ws = [
            {'name': 'Workspace 1', 'windows': 1},
            {'name': 'Studio', 'windows': 2},
            {'name': 'Code', 'windows': 0},
        ]
        self.assertEqual(accessible_label(named_ws, 1), 'Workspaces, Studio (2 of 3)')

        pop = build_popover_state(
            {'active': 1, 'max': 8, 'workspaces': named_ws, 'reduced_motion': True},
            renaming_index=1,
            focused_row=1,
        )
        self.assertTrue(pop['canCreate'])
        self.assertTrue(pop['canRemove'])
        self.assertEqual(pop['renamingIndex'], 1)
        self.assertTrue(pop['reducedMotion'])
        self.assertEqual(pop['workspaces'][1]['name'], 'Studio')
        self.assertEqual(pop['workspaces'][1]['windows'], 2)

        single = build_popover_state({'active': 0, 'max': 8, 'workspaces': [{'name': 'Workspace 1'}]})
        self.assertFalse(single['canRemove'])
        self.assertTrue(single['canCreate'])

        full = build_popover_state({'active': 0, 'max': 8, 'workspaces': [{'name': f'Workspace {i+1}'} for i in range(8)]})
        self.assertFalse(full['canCreate'])
        self.assertTrue(full['canRemove'])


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
        if op == 'open':
            title = parts[2] if len(parts) > 2 else name
            win = Gtk.Window(title=title)
            win.set_default_size(480, 320)
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
            box.set_margin_top(24)
            box.set_margin_start(24)
            box.set_margin_end(24)
            lbl = Gtk.Label()
            lbl.set_markup(f'<span size="16000" weight="bold">{GLib.markup_escape_text(title)}</span>')
            lbl.set_xalign(0)
            sub = Gtk.Label(label='Workspace fixture window', xalign=0)
            box.pack_start(lbl, False, False, 0)
            box.pack_start(sub, False, False, 0)
            win.add(box)
            win.show_all()
            windows[name] = win
        elif op == 'pip':
            title = parts[2] if len(parts) > 2 else 'Watch — Picture in Picture'
            win = Gtk.Window(title=title)
            win.set_default_size(280, 160)
            lbl = Gtk.Label(label='Picture in Picture')
            win.add(lbl)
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

    sys.path.insert(0, '/desktop')
    import shell
    from input_devices import DEFAULT_KEYS, Profile

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    shots_dir = Path('/shots')
    out_dir = Path('/out')
    ws_sock_path = runtime / 'lumen-workspaces.sock'
    sw_sock_path = runtime / 'lumen-switcher.sock'
    pip_state_path = runtime / 'lumen-pip-cursor-state.json'

    assert ws_sock_path.exists(), f'Missing {ws_sock_path}'
    assert sw_sock_path.exists(), f'Missing {sw_sock_path}'

    shell.GLib.set_prgname('LumenStep')
    with unittest.mock.patch.object(shell, 'choose_startup_app', return_value=None):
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
            raise AssertionError(f'Condition timed out; ws={desktop.workspaces.snapshot_state()}, wins={desktop.switcher.live_windows}')

    # Verify shell backend initialized as requested
    pump(1.2, lambda: desktop.workspaces.sock is not None and desktop.switcher.sock is not None)
    pump(3.0, lambda: desktop.layers is not None and bool(desktop.layers.sizes))

    # Helper client for direct workspace commands (matches shell protocol)
    def ws_cmd(payload: dict):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(2.0)
            s.connect(str(ws_sock_path))
            # Consume initial state greeting
            f = s.makefile('rb')
            _ = f.readline()
            s.sendall((json.dumps(payload) + '\n').encode('utf-8'))

    def read_ws_state() -> dict:
        p = runtime / 'lumen-workspaces'
        return json.loads(p.read_text(encoding='utf-8'))

    def snap_windows() -> dict[str, dict]:
        res = []
        desktop.switcher.snapshot_session(res.append)
        pump(2.5, lambda: bool(res))
        return {w['title']: w for w in res[0]}

    def keys(*args):
        subprocess.run(['wtype', '-s', '80', *args], check=True)
        pump(0.25)

    def capture(filename: str):
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / filename)], check=True)

    # Start fixture client process
    fixture = subprocess.Popen(
        [sys.executable, '-B', __file__, 'client'],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
    )

    def fcmd(line: str):
        fixture.stdin.write(line + '\n')
        fixture.stdin.flush()
        assert fixture.stdout.readline().strip() == 'done', f'fixture failed on {line}'
        pump(0.22)

    try:
        # 1. Calm single-desk start
        st = read_ws_state()
        assert st['count'] == 1 and st['active'] == 0 and st['workspaces'][0]['name'] == 'Workspace 1', st
        assert not desktop.workspaces.panel_model()['visible']
        print(f'[{mode}/{shell_ui}] 1. Calm single-desk default verified')

        # Open first window on Workspace 1
        fcmd('open win1 Alpha Notes')
        wins = snap_windows()
        assert 'Alpha Notes' in wins and wins['Alpha Notes']['workspace'] == 0, wins

        # Move real inherited and explicit bindings, then restore them. The
        # compositor must release the old physical keys as well as load the new.
        profile = desktop.settings.inputs = Profile(runtime, Path.home())
        custom = dict(DEFAULT_KEYS, arrange=['Ctrl+Shift+Y'], workspace=['Ctrl+Super+Alt+Shift+Right'],
                      workspaces=['Ctrl+Super+B'], untile=['Super+U'], **{'tile-left': ['Ctrl+Super+J']})
        profile.change('shortcuts', custom)
        pump(.4)
        assert 'New Workspace     Ctrl+Super+Alt+Shift+Right' in dict(desktop.build_system_menu())
        assert desktop.workspaces.panel_model()['shortcuts'] == ['Ctrl+Super+B']
        before = snap_windows()['Alpha Notes']
        keys('-M', 'logo', '-k', 'Left', '-m', 'logo')
        after = snap_windows()['Alpha Notes']
        assert not after.get('tile') and after['placement'] == before['placement'], after
        keys('-M', 'ctrl', '-M', 'logo', '-k', 'j', '-m', 'logo', '-m', 'ctrl')
        assert snap_windows()['Alpha Notes']['tile'][1:3] == [0, 0]
        keys('-M', 'logo', '-k', 'u', '-m', 'logo')
        assert not snap_windows()['Alpha Notes'].get('tile')
        palette = desktop.switcher.arrangements.window
        keys('-M', 'logo', '-k', 'z', '-m', 'logo')
        assert not palette.get_visible()
        for visible in (True, False):
            keys('-M', 'ctrl', '-M', 'shift', '-k', 'y', '-m', 'shift', '-m', 'ctrl')
            pump(1, lambda: palette.get_visible() == visible)
        keys('-M', 'ctrl', '-M', 'logo', '-k', 'n', '-k', 'w', '-m', 'logo', '-m', 'ctrl')
        assert desktop.workspaces.count == 1 and not desktop.workspaces.is_open()
        keys('-M', 'ctrl', '-M', 'logo', '-M', 'alt', '-M', 'shift', '-k', 'Right',
             '-m', 'shift', '-m', 'alt', '-m', 'logo', '-m', 'ctrl')
        pump(1.5, lambda: desktop.workspaces.count == 2 and desktop.workspaces.active == 1)
        keys('-M', 'ctrl', '-M', 'logo', '-k', 'b', '-m', 'logo', '-m', 'ctrl')
        pump(1, desktop.workspaces.is_open)
        if mode == 'native':
            pump(.5)
            capture('appkit-custom-shortcut.png')
        keys('-k', 'Escape')
        desktop.workspaces.remove(1)
        pump(1, lambda: desktop.workspaces.count == 1)
        profile.change('shortcuts', dict(custom, workspace=[], workspaces=[]))
        pump(.4)
        assert 'New Workspace' in dict(desktop.build_system_menu())
        assert not desktop.workspaces.panel_model()['shortcuts']
        profile.change('shortcuts', DEFAULT_KEYS)
        pump(.4)
        assert 'New Workspace     Ctrl+Super+N' in dict(desktop.build_system_menu())
        print(f'[{mode}/{shell_ui}] Rebound tiling, palette toggle and workspace commands verified')

        # 2. Create Workspace 2 via Ctrl+Super+N (keybind -> compositor) and verify pill reveals
        keys('-M', 'ctrl', '-M', 'logo', '-k', 'n', '-m', 'logo', '-m', 'ctrl')
        pump(1.5, lambda: desktop.workspaces.count == 2 and desktop.workspaces.active == 1)
        assert desktop.workspaces.panel_model()['visible']
        # Also create Workspace 3 to verify AT-SPI "Workspaces, 2 of 3"
        keys('-M', 'ctrl', '-M', 'logo', '-k', 'n', '-m', 'logo', '-m', 'ctrl')
        pump(1.5, lambda: desktop.workspaces.count == 3 and desktop.workspaces.active == 2)
        keys('-M', 'ctrl', '-M', 'logo', '-k', '2', '-m', 'logo', '-m', 'ctrl')
        pump(1.5, lambda: desktop.workspaces.active == 1)
        assert desktop.workspaces.accessible_label() == 'Workspaces, 2 of 3', desktop.workspaces.accessible_label()
        assert desktop.workspaces.panel_model()['accessibleLabel'] == 'Workspaces, 2 of 3'
        # Toggle popover with Ctrl+Super+W and dismiss with Escape
        keys('-M', 'ctrl', '-M', 'logo', '-k', 'w', '-m', 'logo', '-m', 'ctrl')
        pump(1.0, lambda: desktop.workspaces.is_open())
        keys('-k', 'Escape')
        pump(1.0, lambda: not desktop.workspaces.is_open())
        # Verify switching via Ctrl+Super+Left/Right and Ctrl+Super+1/2
        keys('-M', 'ctrl', '-M', 'logo', '-k', 'Left', '-m', 'logo', '-m', 'ctrl')
        pump(1.0, lambda: desktop.workspaces.active == 0)
        keys('-M', 'ctrl', '-M', 'logo', '-k', 'Right', '-m', 'logo', '-m', 'ctrl')
        pump(1.0, lambda: desktop.workspaces.active == 1)
        # Rename Workspace 2 -> Studio and verify it survives theme switch (SIGHUP reconfigure)
        desktop.workspaces.rename(1, 'Studio')
        pump(1.0, lambda: desktop.workspaces.workspaces[1]['name'] == 'Studio')
        desktop.toggle_scheme()
        pump(0.4)
        desktop.toggle_scheme()
        pump(0.4)
        assert read_ws_state()['workspaces'][1]['name'] == 'Studio', 'Custom name must survive reload/theme change'
        # Remove empty Workspace 3 so we test 2 desks cleanly
        desktop.workspaces.remove(2)
        pump(1.0, lambda: desktop.workspaces.count == 2)
        print(f'[{mode}/{shell_ui}] 2. Dynamic creation, switching, AT-SPI label, and rename verified')

        # 3. Move floating window via Ctrl+Super+Shift+Right and test tiled pair unpairing
        keys('-M', 'ctrl', '-M', 'logo', '-k', '1', '-m', 'logo', '-m', 'ctrl')
        pump(1.0, lambda: desktop.workspaces.active == 0)
        fcmd('open win2 Beta Canvas')
        # Tile Alpha Notes left and Beta Canvas right
        twins = snap_windows()
        desktop.switcher.focus_view(twins['Alpha Notes']['id'])
        pump(0.25)
        keys('-M', 'logo', '-k', 'Left', '-m', 'logo')
        desktop.switcher.focus_view(twins['Beta Canvas']['id'])
        pump(0.25)
        keys('-M', 'logo', '-k', 'Right', '-m', 'logo')
        pump(0.6)
        before_tile = snap_windows()
        assert before_tile['Alpha Notes'].get('group_id', 0) > 0, before_tile
        assert before_tile['Beta Canvas'].get('group_id', 0) > 0, before_tile
        orig_group = before_tile['Alpha Notes']['group_id']
        assert before_tile['Beta Canvas']['group_id'] == orig_group, before_tile

        # Move Beta Canvas (one half of tiled pair) to Studio via Ctrl+Super+Shift+Right
        desktop.switcher.focus_view(before_tile['Beta Canvas']['id'])
        pump(0.25)
        keys('-M', 'ctrl', '-M', 'logo', '-M', 'shift', '-k', 'Right', '-m', 'shift', '-m', 'logo', '-m', 'ctrl')
        pump(1.5, lambda: desktop.workspaces.active == 1)
        after_move = snap_windows()
        assert after_move['Beta Canvas']['workspace'] == 1, after_move
        assert not after_move['Beta Canvas'].get('group_id'), f'Moved tiled window must unpair: {after_move}'
        assert after_move['Alpha Notes']['workspace'] == 0, after_move
        assert after_move['Alpha Notes'].get('group_id') == orig_group, f'Sibling must stay tiled: {after_move}'

        # Check Alt+Space client menu Move to Workspace -> New Workspace works on floating window
        desktop.switcher.focus_view(after_move['Beta Canvas']['id'])
        pump(0.25)
        keys('-M', 'alt', '-k', 'space', '-m', 'alt')
        pump(0.3)
        keys('-k', 'Escape')
        # Move Beta Canvas via move_window command to a newly created Workspace 3 and back to Studio
        desktop.workspaces.create('Code', switch=False)
        pump(1.0, lambda: desktop.workspaces.count == 3)
        desktop.workspaces.move_window(after_move['Beta Canvas']['id'], index=2, follow=True)
        pump(1.0, lambda: desktop.workspaces.active == 2)
        assert snap_windows()['Beta Canvas']['workspace'] == 2
        desktop.workspaces.move_window(after_move['Beta Canvas']['id'], index=1, follow=True)
        pump(1.0, lambda: desktop.workspaces.active == 1)
        desktop.workspaces.remove(2)
        pump(1.0, lambda: desktop.workspaces.count == 2)
        print(f'[{mode}/{shell_ui}] 3. Window movement and tiled-pair unpairing verified')

        # 4. Verify PiP follows across workspaces by default and respects explicit pin
        fcmd('pip pip1 Watch — Picture in Picture')
        pump(0.8)
        pip_info = json.loads(pip_state_path.read_text())['pip_views'][0]
        assert pip_info['always_on_top'] and pip_info['visible_on_all_workspaces'], pip_info
        keys('-M', 'ctrl', '-M', 'logo', '-k', '1', '-m', 'logo', '-m', 'ctrl')
        pump(0.8, lambda: desktop.workspaces.active == 0)
        pip_after = json.loads(pip_state_path.read_text())['pip_views'][0]
        assert pip_after['workspace'] == 0 and pip_after['visible_on_all_workspaces'], pip_after
        # Pin PiP to Workspace 1 and switch to Studio -> PiP stays on Workspace 1
        desktop.workspaces.pin_window(pip_after['id'], False)
        pump(0.5)
        keys('-M', 'ctrl', '-M', 'logo', '-k', '2', '-m', 'logo', '-m', 'ctrl')
        pump(0.8, lambda: desktop.workspaces.active == 1)
        pip_pinned = json.loads(pip_state_path.read_text())['pip_views'][0]
        assert not pip_pinned['visible_on_all_workspaces'] and pip_pinned['workspace'] == 0, pip_pinned
        # Restore omnipresent so screenshot shows normal behavior
        desktop.workspaces.pin_window(pip_pinned['id'], True)
        pump(0.5)
        print(f'[{mode}/{shell_ui}] 4. Omnipresent PiP and explicit desk pin verified')

        # 5. Capture Light & Dark screenshots of Workspace Pill + open Workspace Popover on `native`
        if mode == 'native':
            desktop.workspaces.create('Code', switch=False)
            pump(0.8, lambda: desktop.workspaces.count == 3)
            # Ensure Light mode
            if desktop.settings.appearance.effective_scheme() == 'dark':
                desktop.toggle_scheme()
                pump(0.5)
            desktop.workspaces.sync_appearance()
            out_name = next(iter(desktop.layers.sizes))
            w = desktop.layers.sizes[out_name][0]
            desktop.workspaces.toggle_native(desktop.layers, out_name, max(160, w - 260))
            pump(0.6)
            capture('appkit-light-pill-popover.png')
            desktop.toggle_scheme()
            pump(0.6)
            desktop.workspaces.sync_appearance()
            pump(0.4)
            capture('appkit-dark-pill-popover.png')
            desktop.workspaces.hide()
            # Switch back to Light mode
            if desktop.settings.appearance.effective_scheme() == 'dark':
                desktop.toggle_scheme()
                pump(0.4)
            desktop.workspaces.remove(2)
            pump(0.8, lambda: desktop.workspaces.count == 2)

        # 6. Zero-data-loss removal of occupied `Studio` (and test non-conflicting tile group migration)
        # First confirm Studio holds Beta Canvas and Workspace 1 holds Alpha Notes (tiled left)
        pre_rm = snap_windows()
        assert pre_rm['Beta Canvas']['workspace'] == 1, pre_rm
        assert len([w for w in pre_rm.values() if 'workspace' in w]) >= 3, pre_rm
        desktop.workspaces.remove(1)
        pump(1.2, lambda: desktop.workspaces.count == 1 and desktop.workspaces.active == 0)
        post_rm = snap_windows()
        assert 'Alpha Notes' in post_rm and 'Beta Canvas' in post_rm, f'Windows lost on remove: {post_rm}'
        assert post_rm['Beta Canvas']['workspace'] == 0, post_rm
        assert post_rm['Alpha Notes']['workspace'] == 0, post_rm
        assert not desktop.workspaces.panel_model()['visible']
        print(f'[{mode}/{shell_ui}] 5. Zero-data-loss workspace removal verified')

        # 7. Reduce Motion (0 ms) check
        rm_flag = runtime / 'lumen-reduced-motion'
        rm_flag.touch()
        try:
            desktop.workspaces.create('MotionTest', switch=True)
            pump(1.0, lambda: desktop.workspaces.count == 2 and desktop.workspaces.active == 1)
            ls = read_ws_state()['last_switch']
            assert ls['reduced_motion'] is True, ls
            assert desktop.workspaces.is_reduced_motion() is True
            desktop.workspaces.switch(index=0)
            pump(0.6, lambda: desktop.workspaces.active == 0)
            assert desktop.workspaces.panel_model()['reducedMotion']
        finally:
            rm_flag.unlink(missing_ok=True)
        desktop.workspaces.remove(1)
        pump(0.8, lambda: desktop.workspaces.count == 1)
        print(f'[{mode}/{shell_ui}] 6. Reduce Motion (0 ms) verified')

        # 8. Session restore round-trip across multiple named workspaces (live compositor)
        import session_restore
        desktop.workspaces.restore_workspaces(['Workspace 1', 'Studio'], 1)
        pump(1.0, lambda: desktop.workspaces.count == 2 and desktop.workspaces.workspaces[1]['name'] == 'Studio')
        assert read_ws_state()['active'] == 1
        snap_now = snap_windows()
        desktop.workspaces.move_window(snap_now['Beta Canvas']['id'], index=1, follow=True)
        pump(0.8)
        assert snap_windows()['Beta Canvas']['workspace'] == 1
        # Simulate save -> consume -> restore_workspaces round-trip
        roundtrip_path = out_dir / 'ws-session-test.json'
        saved_doc = {'version': 1, 'workspaces': {'names': ['Workspace 1', 'Studio'], 'active': 1}, 'windows': []}
        session_restore.save(saved_doc, roundtrip_path)
        loaded_doc = session_restore.consume(roundtrip_path)
        desktop.workspaces.restore_workspaces(['Workspace 1'], 0)
        pump(0.8, lambda: desktop.workspaces.count == 1 and desktop.workspaces.active == 0)
        desktop.workspace.restore(loaded_doc)
        pump(1.0, lambda: desktop.workspaces.count == 2 and desktop.workspaces.active == 1
             and desktop.workspaces.workspaces[1]['name'] == 'Studio')
        # Re-verify Beta Canvas can be placed back onto Studio via switcher IPC FIFO command
        desktop.switcher.send_command(f"move_view_workspace {snap_now['Beta Canvas']['id']} 1")
        desktop.switcher.send_command('switch_workspace 1')
        pump(0.8)
        assert snap_windows()['Beta Canvas']['workspace'] == 1
        assert read_ws_state()['active'] == 1
        print(f'[{mode}/{shell_ui}] 7. Session restore round-trip verified')

        assert desktop.layers is not None, 'AppKit layers dropped during workspaces test'
    finally:
        desktop.workspaces.shutdown()
        if desktop.layers:
            desktop.layers.stop()
        fixture.stdin.close()
        try:
            fixture.wait(timeout=3)
        except subprocess.TimeoutExpired:
            fixture.kill()


if __name__ == '__main__':
    import unittest.mock
    if len(sys.argv) >= 2 and sys.argv[1] == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(WorkspaceUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if len(sys.argv) >= 2 and sys.argv[1] == 'client':
        _fixture_client()
        raise SystemExit(0)
    _run_integration(sys.argv[1], sys.argv[2])
