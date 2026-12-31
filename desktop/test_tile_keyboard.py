# SPDX-License-Identifier: GPL-2.0-or-later
"""Native split-screen regression in the disposable tile-keyboard-test session."""
import json
import os
from pathlib import Path
import socket
import subprocess
import time
from unittest.mock import patch

import testenv
testenv.isolate(integration=__name__ == '__main__')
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
        studio = Path('/tmp/Studio')
        studio.mkdir(exist_ok=True)
        (studio / 'Sample.txt').write_text('A disposable file.\n')
        for app in ('Contacts', 'Files'):
            log = (OUT / (app.lower() + '.log')).open('w')
            apps.append(subprocess.Popen([f'/opt/Lumen{app}.app/Lumen{app}', '-GSBackend', 'libgnustep-wayland',
                                          '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES'],
                                         stdout=log, stderr=log, env={**os.environ, 'WAYLAND_DEBUG': 'client'}))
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

        def check(label):
            a, b = windows()
            print(label, a, b, flush=True)
            assert a.get('tile', [0])[0] == b.get('tile', [-1])[0] > 0, (label, a, b)
            assert a['tile'][1:4] == [0, 0, 3600000] and b['tile'][1:4] == [0, 1, 3600000], (label, a, b)
            ac, bc = a['client'], b['client']
            assert ac[0] + ac[2] == bc[0] and ac[1] == bc[1] and ac[3] == bc[3], (label, ac, bc)
            return a, b

        left, right = check('before keyboard')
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
        appeared, _ = check('keyboard appeared')
        assert appeared['client'][3] < original_height, (appeared, original_height)
        # Observe repeatedly, including the reported ~125 ms reflow.
        for i in range(8):
            pump(.1)
            check(f'keyboard sample {i + 1}')
        shot('keyboard-settled')
        desktop.osk.hide(manual=True)
        pump(3, lambda: not desktop.osk.visible)
        pump(.6)
        restored, _ = check('keyboard dismissed')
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
