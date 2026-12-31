# SPDX-License-Identifier: GPL-2.0-or-later
"""Native split-screen regression in the disposable tile-keyboard-test session."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__')
if __name__ == "__main__":
    from gi.repository import GLib
    import shell
    import dock_place


OUT = Path('/out')
RUNTIME = Path(os.environ['XDG_RUNTIME_DIR'])


def pump(seconds, condition=None):
    end = time.monotonic() + seconds
    while True:
        while GLib.MainContext.default().iteration(False):
            pass
        if condition and condition():
            return
        if time.monotonic() >= end:
            if condition:
                raise AssertionError('Timed out waiting for condition')
            return
        time.sleep(.01)


def shot(name):
    subprocess.run(['grim', '-o', 'HEADLESS-1', str(OUT / (name + '.png'))], check=True)


def tablet():
    with socket.socket(socket.AF_UNIX) as s:
        s.connect(str(RUNTIME / 'lumen-tablet.sock'))
        s.sendall(b'{"cmd":"set_tablet_mode","enabled":true,"has_touch":true}\n')


def main():
    width = int(os.environ["FLEX_WIDTH"])
    height = int(os.environ["FLEX_HEIGHT"])
    orientation = Path(os.environ['LUMEN_RUN']) / 'lumen-autorotate-test.json'
    orientation.write_text(json.dumps({'available': True, 'orientation': 'normal', 'immediate': True}))
    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()
    apps = []
    try:
        pump(8, lambda: desktop.layers and desktop.layers.sizes)
        tablet()
        pump(4, lambda: desktop.osk.tablet_mode)
        for app in ('Contacts', 'Files'):
            apps.append(shell.spawn_app(app, shell.PROGRAMS[app][1], [], {}))
        pump(10, lambda: all(any(w.get('app_id') == 'Lumen' + a for w in desktop.switcher.live_windows)
                             for a in ('Contacts', 'Files')))

        def windows():
            result = {'done': False}
            desktop.switcher.snapshot_session(lambda ws: result.update(done=True, windows=ws or []))
            pump(3, lambda: result['done'])
            return [next(w for w in result['windows'] if w.get('app_id') == 'Lumen' + a)
                    for a in ('Contacts', 'Files')]

        left, right = windows()
        for cell, win in ((1, right), (0, left)):
            p = win['placement']
            desktop.switcher.send_command(f"restore_view {win['id']} {p[0]} {p[1]} {p[2]} "
                f"{p[3]} {p[4]} {p[5]} {p[6]} 0 0 9001 0 {cell} 3600000 4000000 3000000")
        pump(1)

        group = None

        def check(label, *, portrait=False, settled=False):
            nonlocal group
            a, b = windows()
            if group is None:
                group = a.get('group_id')
            assert group and a.get('group_id') == b.get('group_id') == group, (label, a, b)
            assert a.get('tile', [0])[0] == b.get('tile', [-1])[0] > 0, (label, a, b)
            assert a['tile'][1:3] == [0, 0] and b['tile'][1:3] == [0, 1], (label, a, b)
            if not portrait:
                assert a['tile'][3] == b['tile'][3] == 3600000, (label, a, b)
            ac, bc = a['client'], b['client']
            print(label, ac, bc, flush=True)
            assert ac[0] == ac[1] == bc[1] == 0 and ac[2] == bc[0], (label, ac, bc)
            assert ac[2] >= 320 and bc[2] >= 320 and ac[3] >= 360 and bc[3] >= 440, (label, ac, bc)
            if settled:
                area = a['placement'][1:3]
                assert ac[2] + bc[2] == area[0] and ac[2] == min(round(area[0] * .6), area[0] - 320), area
                assert (ac[3], bc[3]) == (max(area[1], 360), max(area[1], 440)), (ac, bc, area)
                if label != 'before keyboard':
                    assert b['focused'], b
            return a, b

        left, right = check('before keyboard', settled=True)
        original_height = left['client'][3]
        output = next(iter(desktop.layers.sizes))
        shot('before-keyboard')
        # Search is at the right end of the native Files toolbar.
        x, y, w, h = right['client']
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as touch:
            touch.connect(str(RUNTIME / 'test-touch'))
            touch.send(f'down 0 {(x + w - 100) / width} {(y + 148) / height}'.encode())
            pump(.06)
            touch.send(b'up 0')
        pump(5, lambda: desktop.osk.visible)
        pump(3, lambda: desktop.layers.launcher.keyboard_depth.get(output, 0) > 0)
        depth = desktop.layers.launcher.keyboard_depth[output]
        assert not desktop.osk.prefs['floating']
        assert dock_place.keyboard_layout(desktop, output, height, depth)[0], depth
        check('keyboard appeared')
        # Observe repeatedly, including the reported ~125 ms reflow.
        for i in range(8):
            pump(.1)
            check(f'keyboard sample {i + 1}')
        appeared, _ = check('keyboard settled', settled=True)
        assert appeared['client'][3] < original_height, (appeared, original_height)
        shot('keyboard-settled')
        for turn, size in [('left-up', (height, width)), ('normal', (width, height))]:
            orientation.write_text(json.dumps({'available': True, 'orientation': turn, 'immediate': True}))
            pump(6, lambda: desktop.layers.sizes.get(output) == size)
            pump(.7)
            assert desktop.osk.visible, turn
            check(turn, portrait=turn != 'normal', settled=True)
            shot('keyboard-' + turn)
        desktop.osk.hide(manual=True)
        pump(3, lambda: not desktop.osk.visible)
        pump(.6)
        restored, _ = check('keyboard dismissed', settled=True)
        assert restored['client'][3] == original_height, (restored, original_height)
        shot('keyboard-dismissed')
    except Exception:
        shot('failure')
        raise
    finally:
        for app in apps:
            app.terminate()
        for app in apps:
            try:
                app.wait(timeout=3)
            except subprocess.TimeoutExpired:
                app.kill()
                app.wait()
        desktop.tile_pairs.shutdown()
        desktop.launcher.shutdown()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    main()
