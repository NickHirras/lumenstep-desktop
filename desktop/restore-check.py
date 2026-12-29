# SPDX-License-Identifier: GPL-2.0-or-later
"""Run only inside desktop/restore-test's offline, disposable seat."""
import json
import os
from pathlib import Path
import subprocess
import time

import shell
from session_exit import blocked_window
from session_restore import STATE, app_layout

phase = os.environ['PHASE']
assert os.environ.get('WLR_BACKENDS') == 'headless' and Path.home() == Path('/home/lumen')
shell.GLib.set_prgname("LumenStep")
if phase == 'crash':
    shell.session_restore.CHECKPOINT_SECONDS = 2
desktop = shell.Desktop()


def wait(seconds, condition=None):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        while shell.Gtk.events_pending():
            shell.Gtk.main_iteration_do(False)
        if condition and condition():
            return
        time.sleep(.02)
    if condition:
        raise AssertionError(desktop.switcher.live_windows)


def snapshot():
    result = []
    desktop.switcher.snapshot_session(result.append)
    wait(2, lambda: result)
    return {w['app_id']: w for w in result[0]}


def capture(name):
    subprocess.run(['grim', '-o', 'HEADLESS-1', f'/out/{name}.png'], check=True)


def keys(*args):
    subprocess.Popen(['wtype', '-s', '150', *args])
    wait(.8)


def display(*args):
    subprocess.run(['wlr-randr', '--output', 'HEADLESS-2', *args], check=True)
    wait(1.5)
    return snapshot()


if phase == 'crash':
    wait(.6)
    subprocess.run(['wlrctl', 'pointer', 'move', '2000', '0'], check=True)
    for name in ('Files', 'Terminal', 'Editor'):
        desktop.open(name)
        wait(1)
    windows = snapshot()
    for app, flags in [('LumenFiles', '1 0'), ('LumenEditor', '0 1')]:
        win = windows[app]
        desktop.switcher.send_command(f"restore_view {win['id']} " + ' '.join(map(str, win['placement'])) + ' ' + flags)
    wait(.8)
    original = snapshot()
    target = original['LumenTerminal']['placement'][0]
    assert all(w['placement'][0] == target for w in original.values()), original
    away = display('--off')
    for app, win in away.items():
        assert win['placement'][0] != target, away
        assert win['return_placement'] == original[app]['placement'], (away, original)
    capture('disconnected')
    back = display('--on', '--custom-mode', '1280x800', '--pos', '0,0',
                   '--output', 'HEADLESS-1', '--pos', '1280,0')
    for app, win in back.items():
        assert win['placement'] == original[app]['placement'], (back, original)
        assert 'return_placement' not in win
    assert back['LumenFiles']['maximized'] and back['LumenEditor']['minimized']
    subprocess.run(['grim', '/out/reconnected.png'], check=True)
    away = display('--off', '--output', 'HEADLESS-1', '--pos', '0,0')
    desktop.switcher.focus_view(away['LumenTerminal']['id'])
    wait(.3)
    keys('-k', 'F10')
    moved = snapshot()
    assert 'return_placement' not in moved['LumenTerminal'], moved
    back = display('--on', '--custom-mode', '1280x800', '--pos', '1600,0')
    assert back['LumenTerminal']['placement'] == moved['LumenTerminal']['placement'], back
    assert back['LumenFiles']['placement'][0] == target, back
    display('--off')
    wait(3)
    # Periodic checkpoints must survive a crash without any logout handshake.
    assert desktop.leaving.pending is None
    state = json.loads(STATE.read_text())
    assert state['checkpoint'] and len(state['windows']) == 3, state
    for win in state['windows']:
        assert (win['placement'][0] == target) == (win['app'] != 'Terminal'), state
    print('Verified live reconnection and checkpoint')
    os._exit(0)  # No logout or shell shutdown hooks.
elif phase == 'recover':
    wait(.8)
    assert STATE.exists() and desktop.workspace.prompt_state is not None
    assert not desktop.switcher.live_windows
    capture('recovery-prompt')
    keys('-k', 'Return')
    wait(1, lambda: not STATE.exists() and desktop.workspace.prompt_state is None)
    capture('recovery')
    wait(6)
    away = snapshot()
    assert set(away) == {'LumenEditor', 'LumenTerminal', 'LumenFiles'}, away
    local = away['LumenTerminal']['placement'][0]
    back = display('--on', '--custom-mode', '1440x900', '--pos', '1600,0')
    assert back['LumenTerminal']['placement'][0] == local, back
    for app in ('LumenFiles', 'LumenEditor'):
        assert back[app]['placement'][0] == away[app]['return_placement'][0] != local, back
    assert back['LumenFiles']['maximized'] and back['LumenEditor']['minimized']
    subprocess.run(['grim', '/out/recovered.png'], check=True)
    desktop.workspace.checkpoint()
    wait(3, STATE.exists)
    desktop.preferences.update('startup', desktop.preferences.startups.index('None'))
    assert not STATE.exists() and not desktop.workspace.timer
    desktop.switcher.shutdown()
elif phase == 'save':
    wait(.6)
    desktop.settings.show('lock')
    wait(1.5)
    capture('settings')
    subprocess.run(['wlrctl', 'toplevel', 'close', 'app_id:LumenSettings'], check=True)
    wait(.5)
    for name in ('Files', 'Terminal', 'Editor'):
        distance = '2000' if name == 'Terminal' else '-2000'
        subprocess.run(['wlrctl', 'pointer', 'move', distance, '0'], check=True)
        wait(.2)
        desktop.open(name)
        wait(1)
        if name == 'Terminal':
            # Terminal never blocks logout, restart or shutdown for a running
            # foreground process; it checkpoints its private layout and proceeds.
            wait(3, lambda: any(w['app_id'] == 'LumenTerminal' for w in desktop.switcher.live_windows))
            terminal = snapshot()['LumenTerminal']
            def ready_terminal():
                blocker, participants = blocked_window([terminal])
                return not blocker and terminal['pid'] in participants
            wait(3, ready_terminal)
            keys('-d', '15', 'cd Documents', '-k', 'Return')
            keys('-M', 'ctrl', '-M', 'shift', '-k', 't', '-m', 'shift', '-m', 'ctrl')
            keys('-M', 'ctrl', '-M', 'shift', '-k', 'd', '-m', 'shift', '-m', 'ctrl')
            keys('-d', '12', 'sleep 60', '-k', 'Return')
            wait(.5)
            blocker, participants = blocked_window([terminal])
            assert blocker is None and terminal['pid'] in participants, (blocker, participants)
            blocker, _ = blocked_window([terminal], participants)
            assert blocker is None, blocker
        if name == 'Files':
            keys('-M', 'ctrl', '-k', 't', '-m', 'ctrl')
            keys('-M', 'ctrl', '-k', 'l', '-m', 'ctrl', '-s', '150', 'Projects', '-k', 'Return')
    windows = snapshot()
    print(list(windows))
    # Terminal opened on the second display. Maximize Files and minimize Editor.
    for aid, win in windows.items():
        box = win['placement']
        if aid == 'LumenTerminal':
            continue
        desktop.switcher.send_command(f"restore_view {win['id']} " + ' '.join(map(str, box)) +
                                      (' 1 0' if aid == 'LumenFiles' else ' 0 1'))
    wait(.8)
    before = snapshot()
    assert before['LumenTerminal']['placement'][0] != before['LumenFiles']['placement'][0]

    # The dialog defaults to Cancel, lists the running Terminal command inline,
    # and returns focus without a snapshot when cancelled.
    for key in ('Return', 'Escape'):
        desktop.logout()
        wait(2, lambda: 'logout' in desktop.layers.dialogs.visible)
        assert any(j['command'] == 'sleep' and j['tab'] == 2 for j in desktop.leaving.terminal_jobs), desktop.leaving.terminal_jobs
        if key == 'Return':
            wait(.3)
            capture('logout-terminal-job')
        keys('-k', 'Shift_L', '-s', '150', '-k', key)
        assert desktop.leaving.pending is None and not STATE.exists(), (key, desktop.leaving.pending, STATE.exists())
        assert set(snapshot()) == set(before)

    # Turning off the setting hides the inline Terminal warning (Option 1 behavior).
    desktop.preferences.update('session.terminalWarning', False)
    desktop.logout()
    wait(2, lambda: 'logout' in desktop.layers.dialogs.visible)
    assert desktop.leaving.terminal_jobs == (), desktop.leaving.terminal_jobs
    wait(.3)
    capture('logout-warning-off')
    keys('-k', 'Shift_L', '-s', '150', '-k', 'Escape')
    assert desktop.leaving.pending is None
    desktop.preferences.update('session.terminalWarning', True)

    # Activating Show via keyboard cancels logout and jumps to Terminal.
    desktop.switcher.focus_view(before['LumenFiles']['id'])
    wait(.3)
    desktop.logout()
    wait(2, lambda: 'logout' in desktop.layers.dialogs.visible)
    assert desktop.leaving.terminal_jobs, 'Expected running sleep command in logout dialog'
    keys('-k', 'Shift_L', '-s', '150', '-k', 'Tab', '-s', '150', '-k', 'Tab', '-s', '150', '-k', 'Return')
    wait(2, lambda: desktop.leaving.pending is None and snapshot()['LumenTerminal']['focused'])
    assert not STATE.exists()

    # Confirming Log Out still proceeds in one click even with sleep running.
    desktop.logout()
    wait(2, lambda: 'logout' in desktop.layers.dialogs.visible)
    capture('logout')
    subprocess.Popen(['wtype', '-k', 'Shift_L', '-s', '150', '-k', 'Tab', '-s', '150', '-k', 'Return'])
    shell.Gtk.main()
    assert desktop.leaving.revisions, 'No native session participants replied'
    assert before['LumenEditor']['pid'] in desktop.leaving.revisions
    assert before['LumenTerminal']['pid'] in desktop.leaving.revisions
    state = json.loads(STATE.read_text())

    assert len(state['windows']) == 3 and len(state['terminal'][0]['tabs']) == 2
    assert len(state['files']) == 2 and len(state['files'][1]['history']) > 1, state
    assert len(state['terminal'][0]['tabs'][1]['panes']) == 2
    Path('/out/state.json').write_bytes(STATE.read_bytes())
else:
    wait(.8)
    if phase == 'skip':
        assert STATE.exists() and desktop.workspace.prompt_state is not None
        assert not desktop.switcher.live_windows
        keys('-k', 'Escape')
        wait(1, lambda: not STATE.exists() and desktop.workspace.prompt_state is None)
        assert desktop.workspace.timer is not None
        wait(2)
        assert not desktop.switcher.live_windows
    else:
        if phase == 'restore':
            assert STATE.exists() and desktop.workspace.prompt_state is not None
            assert not desktop.switcher.live_windows
            capture('welcome-back')
            keys('-k', 'Return')
            wait(1, lambda: not STATE.exists() and desktop.workspace.prompt_state is None)
        else:
            # Always restore previous session consumes and launches immediately.
            assert not STATE.exists() and desktop.workspace.prompt_state is None
        capture('launch')
        wait(6)
        windows = snapshot()
        print(list(windows))
        assert set(windows) == {'LumenEditor', 'LumenTerminal', 'LumenFiles'}
        assert windows['LumenFiles']['maximized']
        assert windows['LumenEditor']['minimized']
        saved = json.loads(Path('/out/state.json').read_text())
        layout = next(w['placement'] for w in saved['windows'] if w['app'] == 'Files')
        actual = windows['LumenFiles']['placement']
        assert actual[0] == layout[0]
        for i in range(3, 7):
            axis = 1 if i % 2 else 2
            assert actual[i] == layout[i] * actual[axis] // layout[axis], (actual, layout)
        log = Path('/out/Files.log').read_text()
        assert 'tabs=2 active=2' in log and 'Files: Projects,' in log, log
        terminal = app_layout('Terminal', windows['LumenTerminal']['pid'])

        assert len(terminal[0]['tabs']) == 2 and len(terminal[0]['tabs'][1]['panes']) == 2
        assert terminal[0]['tabs'][0]['panes'][0]['cwd'].endswith('/Documents')
        for w in windows.values():
            _, width, height, x, y, _, _ = w['placement']
            assert 0 <= x < width and 0 <= y < height
        assert windows['LumenTerminal']['focused'], windows
        capture('workspace' if phase == 'restore' else 'workspace-small')
        desktop.switcher.focus_view(windows['LumenFiles']['id'])
        wait(.4)
        capture('restored' if phase == 'restore' else 'resized')
        history = app_layout('Files', windows['LumenFiles']['pid'])
        assert history == saved['files'], history
    desktop.switcher.shutdown()
assert desktop.layers and not desktop.layers.recovering, 'AppKit helper unavailable'
print('Verified', phase)
