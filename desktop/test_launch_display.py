# SPDX-License-Identifier: GPL-2.0-or-later
"""An app opens on the display where it was asked for. Run through desktop/launch-display-test.

Each launch is asked for on one of two displays. The pointer goes to the other one
before the app has a window, as it does when a person goes on with their work.
"""
import os
from pathlib import Path
import subprocess
import sys
import time
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
ONE, TWO = 'HEADLESS-1', 'HEADLESS-2'
# Where each display is in the layout, and its size.
PLACE = {ONE: (0, 0, 1440, 900), TWO: (1440, 0, 1280, 800)}
LAYOUT = 2720, 900


def sample(ident, steps):
    """A made-up app. Each step is a wait in seconds and what the window is called, or '-' to close the last."""
    import gi
    gi.require_version('Gtk', '3.0')
    gi.require_version('Gdk', '3.0')
    from gi.repository import Gdk, GLib
    GLib.set_prgname(ident)
    Gdk.set_program_class(ident)
    Path(f'/out/{ident}.token').write_text(os.environ.get('XDG_ACTIVATION_TOKEN', ''))
    wait, name = steps[0].split(':')
    time.sleep(float(wait))
    from gi.repository import Gtk
    windows = []

    def show(title):
        if title == '-':
            windows.pop().destroy()
        else:
            window = Gtk.Window(title=title, default_width=420, default_height=260)
            window.add(Gtk.Label(label=title))
            window.show_all()
            windows.append(window)
        return False
    show(name)
    after = 0
    for step in steps[1:]:
        wait, name = step.split(':')
        after += float(wait)
        GLib.timeout_add(int(after * 1000), show, name)
    Gtk.main()


def main():
    import testenv
    testenv.isolate(integration=True)
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import GioUnix, GLib
    import dock_place
    import launch_origin
    import shell

    out = Path('/out')
    pointer = subprocess.Popen([sys.executable, '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)
    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    def pump(seconds, cond=None, what='condition'):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            while GLib.MainContext.default().iteration(False):
                pass
            if cond is not None and cond():
                return
            time.sleep(.004)
        if cond is not None:
            shot('failed')
            raise AssertionError(f'Timed out waiting for {what}: {desktop.switcher.live_windows}')

    def shot(name):
        subprocess.run(['grim', str(out / f'{name}.png')], check=True)

    def send(*lines):
        for line in lines:
            pointer.stdin.write(line + '\n')
            pointer.stdin.flush()
            pump(.04)

    def move(output, x, y):
        left, top, _, _ = PLACE[output]
        send(f'{round((left + x) * 1600 / LAYOUT[0])} {round((top + y) * 1000 / LAYOUT[1])}')

    def key(*args, wait=.3):
        subprocess.run(['wtype', *args], check=True)
        pump(wait)

    def windows(app):
        return [w for w in desktop.switcher.live_windows if w.get('app_id', '').casefold() == app.casefold()]

    def leave(asked):
        """Go to the other display while the app still starts."""
        move(TWO if asked == ONE else ONE, 600, 450)

    def check(label, app, asked, title=None, seconds=25, early=True):
        def found():
            return [w for w in windows(app) if title is None or w['title'] == title]
        assert not (early and found()), f'{label}: the window was there before the pointer had moved'
        pump(seconds, found, f'{label} ({app})')
        pump(.5)
        got = found()[0]['output']
        print('ok  ' if got == asked else 'FAIL', f'{label}: asked on {asked}, opened on {got}')
        if got != asked:
            shot('wrong-' + label.replace(' ', '-'))
            failures.append(label)

    def close(app):
        for window in windows(app):
            desktop.switcher.close_view(window['id'])
        pump(8, lambda: not windows(app), f'{app} to close')
        pump(.6)

    failures = []
    pump(8, lambda: bool(desktop.layers and len(desktop.layers.sizes) == 2), 'the shell on both displays')
    pump(2)
    launcher, native = desktop.launcher, desktop.layers.launcher

    def dock_icon(output, name):
        pins = launcher._pinned_keys() if hasattr(launcher, '_pinned_keys') else native.keys()
        index = 1 + pins.index(next(k for k, app in launcher.native.items() if app == name))
        fit = dock_place.fit(native._dock_length(output), desktop.preferences.size, len(pins), False)
        width, height = desktop.layers.sizes[output]
        return ((width - fit.bar_length) / 2 + dock_place.INSET + (index + .5) * fit.pitch,
                height - dock_place.MARGIN - dock_place.depth(desktop.preferences.size) / 2)

    # A click in the Dock of each display.
    for output, name in ((TWO, 'Files'), (ONE, 'Calendar')):
        move(output, *dock_icon(output, name))
        send('down', 'up')
        leave(output)
        check(f'Dock {name}', shell.PROGRAMS[name][0], output)
        shot(f'dock-{name.lower()}')
        close(shell.PROGRAMS[name][0])

    # The LumenStep menu, by pointer and then by keyboard with the pointer on the other display.
    for output in (TWO, ONE):
        move(output, 24, 16)
        send('down', 'up')
        pump(.7)
        move(output, 70, 58)
        pump(.3)
        shot(f'menu-{output}')
        send('down', 'up')
        leave(output)
        check(f'menu {output}', 'LumenSettings', output)
        close('LumenSettings')
    # Assistant waits for its service before it opens.
    move(TWO, 24, 16)
    send('down', 'up')
    pump(.7)
    move(TWO, 70, 86)
    send('down', 'up')
    leave(TWO)
    check('menu Assistant', 'LumenAssistant', TWO)
    close('LumenAssistant')
    move(TWO, 24, 16)
    send('down', 'up')
    pump(.7)
    leave(TWO)
    key('-k', 'Down')
    shot('menu-keyboard')
    key('-k', 'Return')
    check('menu by keyboard', 'LumenSettings', TWO, early=False)   # the pointer left first
    close('LumenSettings')

    # The menu of the desktop itself, which the compositor draws.
    for output in (TWO, ONE):
        move(output, 500, 300)
        send('rdown', 'rup')
        pump(.4)
        shot(f'desktop-menu-{output}')
        key('-k', 'Up')
        key('-k', 'Return', wait=0)
        leave(output)
        check(f'desktop menu {output}', 'LumenSettings', output)
        close('LumenSettings')

    # Other programs, with the token in different places.
    folder = Path.home() / '.local/share/applications'
    folder.mkdir(parents=True, exist_ok=True)

    def launch(ident, output, *steps, before=''):
        path = folder / f'{ident}.desktop'
        path.write_text(f'[Desktop Entry]\nType=Application\nName={ident}\n'
                        f'Exec={before} {sys.executable} -B {__file__} sample {ident} {" ".join(steps)}\n')
        launcher.catalog.apps[path.name] = GioUnix.DesktopAppInfo.new_from_filename(str(path))
        move(output, 600, 450)
        launcher.launch(path.name)
        leave(output)

    for output in (TWO, ONE):
        ident = f'slow{output[-1]}'
        launch(ident, output, '1.5:Slow')
        check(f'slow app {output}', ident, output)
        assert Path(f'/out/{ident}.token').read_text().startswith('lumen-'), 'The app got no token'
        close(ident)
    launch('notoken', TWO, '1:Plain', before='env -u XDG_ACTIVATION_TOKEN -u DESKTOP_STARTUP_ID')
    check('app known by its ID', 'notoken', TWO)
    close('notoken')
    launch('splash', TWO, '.8:Splash', '.8:-', '2:Main')
    check('splash', 'splash', TWO, 'Splash')
    check('window after a splash', 'splash', TWO, 'Main')
    close('splash')
    # A name from a request by keyboard counts before the pointer.
    with launch_origin.at(ONE):
        launch('named', TWO, '1:Named')
    move(TWO, 600, 450)
    check('named display', 'named', ONE)
    close('named')
    # A display that is gone, and a program that nobody asked for here, go to the pointer.
    with launch_origin.at('GONE-1'):
        launch('gone', TWO, '1:Gone')
    check('missing display', 'gone', TWO)
    close('gone')
    move(ONE, 600, 450)
    unasked = subprocess.Popen([sys.executable, '-B', __file__, 'sample', 'unasked', '1:Unasked'])
    move(TWO, 600, 450)
    check('program of its own', 'unasked', TWO)
    unasked.kill()
    if os.environ['MODE'] == 'xwayland':
        launch('xslow', TWO, '1:X', before='env GDK_BACKEND=x11')
        check('X11 app', 'xslow', TWO)
        close('xslow')

    pointer.kill()
    desktop.layers.stop()
    assert not failures, failures


if __name__ == '__main__':
    if sys.argv[1:2] == ['sample']:
        sample(sys.argv[2], sys.argv[3:])
    else:
        main()
