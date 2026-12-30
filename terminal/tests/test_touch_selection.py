# SPDX-License-Identifier: GPL-2.0-or-later
"""Select a word, extend it and copy it using the compositor's virtual finger."""
import json
import os
from pathlib import Path
import socket
import subprocess
import time


OUTPUT = Path('/out')
RUNTIME = Path(os.environ['XDG_RUNTIME_DIR'])
WIDTH, HEIGHT = 1440, 900
FIRST_LINE = 'Fern fjord meadow ridge valley'
SECOND_LINE = 'Brook trail canyon coast'


def fixture(part):
    if part == 'terminal':
        return 'LumenTerminal', ['--hold', '-e', '/bin/sh', '-c',
                                 f"printf '\\033[H\\033[2J\\n   {FIRST_LINE}\\n   {SECOND_LINE}\\n'; exec sleep 45"]

    import cairo
    pdf = '/tmp/Touch.pdf'
    with cairo.PDFSurface(pdf, 612, 792) as page:
        context = cairo.Context(page)
        context.set_font_size(26)
        context.move_to(135, 245)
        context.show_text(FIRST_LINE)
        context.move_to(135, 280)
        context.show_text(SECOND_LINE)
    return 'LumenPreview', [pdf]


def active_window(app):
    snapshot = RUNTIME / 'lumen-windows'
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        if snapshot.exists():
            for window in json.loads(snapshot.read_text()):
                if window['app_id'] == app and window['active']:
                    return window
        time.sleep(.05)
    raise AssertionError(f'{app} did not become active')


def capture(name):
    subprocess.run(['grim', str(OUTPUT / f'{name}.png')], check=True)


def select_and_copy(part, window, device):
    # Offsets relative to the client for this fixture and the stock app sizes.
    # The copy targets are in the action bar anchored to the extended selection.
    if part == 'terminal':
        word, handle, end, copy = (91, 89), (115, 99), (172, 89), (99, 46)
    else:
        word, handle, end, copy = (698, 298), (727, 312), (821, 298), (727, 257)

    def finger(event, point=(0, 0)):
        x, y = point
        device.send(f'{event} 0 {(window["x"] + x) / WIDTH} {(window["y"] + y) / HEIGHT}'.encode())

    capture('before')
    finger('down', word)
    time.sleep(.7)
    finger('up')
    time.sleep(.3)
    capture('hold')

    finger('down', handle)
    for step in range(1, 13):
        finger('move', (handle[0] + (end[0] - handle[0]) * step / 12, end[1]))
        time.sleep(.015)
    time.sleep(.25)
    capture('lens')
    finger('up')
    time.sleep(.3)
    capture('extended')

    finger('down', copy)
    time.sleep(.07)
    finger('up')
    time.sleep(.25)
    capture('copied')
    clipboard = subprocess.check_output(['wl-paste', '--no-newline'],
                                        stdin=subprocess.DEVNULL, timeout=3, text=True)
    assert clipboard == 'fjord meadow', f'{part}: unexpected clipboard text {clipboard!r}'
    if part == 'preview':
        from PIL import Image
        # Use the same finger to select the first word again and tap Highlight.
        finger('down', word)
        time.sleep(.7)
        finger('up')
        time.sleep(.3)
        capture('highlight-actions')
        finger('down', (711, 257))
        time.sleep(.07)
        finger('up')
        time.sleep(.55)
        capture('highlighted')
        x, y = window['x'], window['y']
        with Image.open(OUTPUT / 'highlighted.png') as result:
            area = result.convert('RGB').crop((x+678, y+290, x+728, y+314))
            yellow = sum(count for count, (r, g, b) in area.getcolors(area.width * area.height)
                         if r > b + 25 and g > b + 20)
            assert yellow > 100, 'missing PDF highlight'
    print(f'{part}: virtual touchscreen hold, handle drag and Copy yielded {clipboard!r}')


def main():
    part = os.environ['PART']
    app, args = fixture(part)
    options = ['-GSBackend', 'libgnustep-wayland', '-GSTheme', '/work/build/Lumen.theme',
               '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
               '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle']
    with (OUTPUT / 'app.log').open('w') as log:
        process = subprocess.Popen([f'/work/build/{part}/{app}.app/{app}', *options, *args],
                                   stdout=log, stderr=log)
        try:
            window = active_window(app)
            # Wait for the sample PTY output or the asynchronously rendered PDF.
            time.sleep(1.5)
            with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as device:
                device.connect(str(RUNTIME / 'test-touch'))
                select_and_copy(part, window, device)
        finally:
            process.kill()
            process.wait(timeout=5)


if __name__ == '__main__':
    main()
