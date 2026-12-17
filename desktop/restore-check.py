# SPDX-License-Identifier: GPL-2.0-or-later
"""Run only inside desktop/restore-test's offline, disposable seat."""
import json
import os
from pathlib import Path
import subprocess
import time

import shell
from session_restore import STATE, app_layout

phase = os.environ['PHASE']
assert os.environ.get('WLR_BACKENDS') == 'headless' and Path.home() == Path('/home/lumen')
shell.GLib.set_prgname("LumenStep")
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


if phase == 'save':
    wait(.6)
    desktop.settings.show(7)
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
            keys('-d', '15', 'cd Documents', '-k', 'Return')
            keys('-M', 'ctrl', '-M', 'shift', '-k', 't', '-m', 'shift', '-m', 'ctrl')
            keys('-M', 'ctrl', '-M', 'shift', '-k', 'd', '-m', 'shift', '-m', 'ctrl')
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
                                      (' 1 0' if aid == 'GWorkspace' else ' 0 1'))
    wait(.8)
    before = snapshot()
    assert before['LumenTerminal']['placement'][0] != before['GWorkspace']['placement'][0]

    def accept():
        capture('logout')
        dialog = next(w for w in shell.Gtk.Window.list_toplevels() if isinstance(w, shell.Gtk.MessageDialog))
        dialog.response(shell.Gtk.ResponseType.ACCEPT)
        return False

    shell.GLib.timeout_add(600, accept)
    shell.GLib.timeout_add(100, desktop.logout)
    shell.Gtk.main()
    state = json.loads(STATE.read_text())

    assert len(state['windows']) == 3 and len(state['terminal'][0]['tabs']) == 2
    assert len(state['files']) == 2 and len(state['files'][1]['history']) > 1, state
    assert len(state['terminal'][0]['tabs'][1]['panes']) == 2
    Path('/out/state.json').write_bytes(STATE.read_bytes())
else:
    wait(.8)
    assert not STATE.exists()
    if phase == 'skip':
        keys('-k', 'Escape')
        wait(3)
        assert not desktop.switcher.live_windows
    else:
        capture('prompt')
        wait(6)
        windows = snapshot()
        print(list(windows))
        assert set(windows) == {'LumenEditor', 'LumenTerminal', 'GWorkspace'}
        assert windows['GWorkspace']['maximized']
        assert windows['LumenEditor']['minimized']
        saved = json.loads(Path('/out/state.json').read_text())
        layout = next(w['placement'] for w in saved['windows'] if w['app'] == 'Files')
        actual = windows['GWorkspace']['placement']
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
        desktop.switcher.focus_view(windows['GWorkspace']['id'])
        wait(.4)
        capture('restored' if phase == 'restore' else 'resized')
        history = app_layout('Files', windows['GWorkspace']['pid'])
        assert history == saved['files'], history
    desktop.switcher.shutdown()
print('Verified', phase)
