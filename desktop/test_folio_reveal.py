# SPDX-License-Identifier: GPL-2.0-or-later
"""Sample actual output pixels before, during and after a Folio switch."""
import os
from pathlib import Path
import socket
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__')


def run():
    if os.environ.get('WLR_BACKENDS') != 'headless' or not Path('/run/.containerenv').exists():
        raise SystemExit('Use bash desktop/folio-reveal-test with a disposable seat.')
    import gi
    gi.require_version('Gtk', '3.0')
    gi.require_version('GtkLayerShell', '0.1')
    from gi.repository import Gtk, GtkLayerShell as Layer
    from PIL import Image

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    sock = socket.socket(socket.AF_UNIX)
    sock.connect(str(runtime / 'lumen-switcher.sock'))
    windows = []
    blue = False

    def paint(window, context):
        context.set_source_rgb(*((0, 0, 1) if blue else (1, 0, 0)))
        context.paint()
        return True

    def advance(seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            while Gtk.events_pending():
                Gtk.main_iteration_do(False)
            time.sleep(.002)

    # Keep the real Settings window open. Check rendered pixels instead
    # of just confirming that the compositor accepted the new palette.
    channel, child = socket.socketpair()
    with child:
        settings = subprocess.Popen(['/opt/LumenSettings.app/LumenSettings',
            '-GSBackend', 'libgnustep-wayland', '-GSSuppressAppIcon', 'YES',
            '-GSTheme', '/work/build/Lumen.theme', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle'],
            env=dict(os.environ, LUMEN_NATIVE='1', LUMEN_DESKTOP='1'), stdin=child)
    try:
        channel.sendall(b'{"page":4,"mode":"light","accent":"4263EB"}\n')
        advance(1.5)
        for name, paper, ink in (('rose', 'EBE2E5', '35213D'), ('sea', 'DCEDEF', '133744'),
                                 ('dark', '211838', 'F6F2FF'), ('reset', 'E6EEFB', '202B43')):
            colors = 'reset' if name == 'reset' else 'F8F0EE53556B' + paper + ink
            sock.sendall(f'folio-frame {colors}\n'.encode())
            advance(.15)
            path = f'/out/frame-{name}.png'
            subprocess.run(['grim', path], check=True)
            with Image.open(path) as image:
                rgb = image.convert('RGB')
                expected = tuple(bytes.fromhex(paper))
                counts = rgb.getcolors(image.width * image.height)
                assert any(n > 5000 and color == expected for n, color in counts), name
                # Both outputs are captured at the higher scale (125%).
                # Exercise the actual button PNGs, including when the dark
                # palette arrives before the seat switches its base theme.
                from PIL import ImageChops
                delta = ImageChops.difference(rgb, Image.new('RGB', rgb.size, expected))
                mask = delta.convert('L').point(lambda v: 255 if not v else 0)
                left, top, right, bottom = mask.getbbox()
                for offset in (24, 64, 96):
                    x = right - round(offset * 1.25)
                    button = rgb.crop((x - 12, top + 18, x + 12, top + 42))
                    lo, hi = button.convert('L').getextrema()
                    assert hi - lo > 100, (name, offset, lo, hi, mask.getbbox())
            assert settings.poll() is None
    finally:
        channel.close()
        settings.wait(timeout=5)
    print('Live Settings frame palette and reset passed')

    for index in range(2):
        window = Gtk.Window()
        window.connect('draw', paint)
        display = window.get_display()
        monitor = display.get_monitor(index)
        if monitor.get_geometry().x:
            Layer.init_for_window(window)
            Layer.set_monitor(window, monitor)
            Layer.set_layer(window, Layer.Layer.TOP)
            for edge in (Layer.Edge.LEFT, Layer.Edge.TOP, Layer.Edge.RIGHT, Layer.Edge.BOTTOM):
                Layer.set_anchor(window, edge, True)
        else:
            window.fullscreen_on_monitor(window.get_screen(), index)
        window.show_all()
        windows.append(window)
    advance(.5)

    def command(effect, origin='auto'):
        sock.sendall(f'folio-reveal {effect} {origin}\n'.encode())
        advance(.025)

    def change():
        nonlocal blue
        blue = not blue
        for window in windows:
            window.queue_draw()

    def sample(name, output=1):
        path = f'/out/{name}.png'
        subprocess.run(['grim', '-o', f'HEADLESS-{output}', path], check=True)
        with Image.open(path) as image:
            return image.convert('RGB')

    def current(image, x=.5, y=.5):
        return image.getpixel((int(image.width*x), int(image.height*y)))[2 if blue else 0]

    for effect in ('iris', 'curtain', 'light', 'horizon', 'drift', 'dissolve'):
        command(effect, 'local 100 100')
        change()
        if effect == 'iris':
            advance(.035)
            assert current(sample('lead-in'), .1, .15) == 0
            advance(.195)
        else:
            advance(.26)
        image = sample(effect)
        if effect == 'iris':
            assert current(image, .1, .15) > 240 and current(image, .96, .9) < 15
        elif effect in ('light', 'curtain'):
            assert current(image, .02) > 240 and current(image, .97) < 15
        elif effect == 'horizon':
            assert current(image, .5, .97) > 240 and current(image, .5, .02) < 15
        else:
            assert 0 < current(image) < 255
            assert 0 < current(sample(effect + '-layer', 2)) < 255
        advance(.42)
        assert current(sample('settled')) == 255, effect
        print(effect, 'passed')

    command('curtain')
    change()
    advance(.24)
    command('iris', '80 80')
    change()
    command('off')
    advance(.08)
    assert current(sample('off')) == 255
    command('dissolve')
    change()
    advance(.06)
    subprocess.run(['wlr-randr', '--output', 'HEADLESS-2', '--off'], check=True)
    advance(.1)
    assert current(sample('disconnect')) == 255
    command('iris')
    (runtime / 'lumen-reduced-motion').touch()
    change()
    advance(.08)
    assert current(sample('reduced-while-switching')) == 255
    command('dissolve')
    change()
    advance(.08)
    assert current(sample('reduced')) == 255
    print('Interrupted switch, Off, output removal and Reduce Motion passed')

    # Lock the disposable seat during a switch. Neither the outgoing red
    # nor the incoming blue client may show through the neutral lock screen.
    (runtime / 'lumen-reduced-motion').unlink()
    command('dissolve')
    change()
    advance(.16)
    locker = subprocess.Popen(['/opt/lumen/swaylock-lumen', '-c', '202020'])
    advance(.18)
    assert locker.poll() is None
    command('iris')
    locked = sample('locked')
    for x in (.05, .95):
        for y in (.05, .95):
            rgb = locked.getpixel((round(locked.width*x), round(locked.height*y)))
            assert max(rgb) - min(rgb) < 5 and max(rgb) < 60, rgb
    print('Lock during a reveal passed')


if __name__ == '__main__':
    run()
