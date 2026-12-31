# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise Folio changes in two panes of the real Terminal on headless Wayland."""
import json
from pathlib import Path
import subprocess
import sys
import time

from PIL import Image

from live import active, run, sessions, start, tmux, until, work

sys.path.insert(0, '/work/desktop')
from testpointer import virtual_pointer


def palette(background, foreground, cursor, selection, selection_text, ansi):
    return dict(background=background, foreground=foreground, cursor=cursor,
                selection=selection, selectionText=selection_text, ansi=ansi.split())


LIGHT = palette('#F2E8D8', '#392521', '#90512A', '#D0E8D4', '#1F3B27',
                '#261A16 #A42329 #2D602F #8A4A05 #315F83 #843D72 #275D65 #705B54 '
                '#674641 #A6373B #24662E #915929 #326D92 #90427F #327375 #3C2924')
DARK = palette('#29243D', '#ECE4FB', '#DF9BCE', '#624174', '#F8E4FF',
               '#C1ABC6 #FE8893 #A3DD7D #DDB260 #92BCFF #ECB0FF #8CD6D8 #F0DDEF '
               '#9F8CA6 #FF9BAB #B0F093 #FFD28E #B1CCFF #FFBEFB #98EDF0 #FAEDFC')
CLASSIC = dict(background='#141820', ansi=['#242832', '#ED5B68'])
TRUECOLOR = '#1D71CC'


def publish(terminal):
    record = dict(font='', heading='', surface='#F4F1E8', ink='#24201F')
    if terminal is not None:
        record['terminal'] = terminal
    (work / '.folio').write_text(json.dumps(record))
    (work / '.folio').replace(work / 'lumen-folio')
    # The desktop's appearance stays light throughout. Only Terminal's palette changes.
    (work / '.appearance').write_text('light 4263EB 0\n')
    (work / '.appearance').replace(work / 'lumen-appearance')


def shortcut(key, shift=False):
    before = ['-M', 'shift'] if shift else []
    after = ['-m', 'shift'] if shift else []
    subprocess.run(['wtype', '-s', '120', '-M', 'ctrl', *before, '-k', key,
                    *after, '-m', 'ctrl'], check=True)


def copied_text():
    result = subprocess.run(['wl-paste', '--no-newline'], stdin=subprocess.DEVNULL,
                            capture_output=True, text=True, timeout=5)
    return result.stdout if result.returncode == 0 else None


def rgb(hex_color):
    return bytes.fromhex(hex_color[1:])


def total_color(image, hex_color):
    match = rgb(hex_color)
    return sum(count for count, color in image.getcolors(image.width * image.height)
               if all(abs(current - target) <= 2 for current, target in zip(color, match)))


def screenshot(name, colors, split=False, selected=False, finding=False):
    pending = Path('/out/pending.png')

    def matches():
        subprocess.run(['grim', pending], check=True, timeout=10)
        with Image.open(pending) as raw:
            image = raw.convert('RGB')
        views = (image,)
        if split:
            center = image.width // 2
            views = (image.crop((0, 0, center, image.height)),
                     image.crop((center, 0, image.width, image.height)))
        if any(total_color(view, colors['background']) < 10000 for view in views):
            return False
        if any(total_color(view, TRUECOLOR) < 250 for view in views):
            return False
        if total_color(views[0], colors['ansi'][1]) < 250:
            return False
        if 'cursor' in colors and not finding and total_color(image, colors['cursor']) < 12:
            return False
        if selected and (total_color(views[-1], colors['selection']) < 300 or
                         total_color(views[-1], colors['selectionText']) < 12):
            return False
        if finding and total_color(views[-1], colors['ansi'][3]) < 300:
            return False
        pending.replace(f'/out/{name}.png')
        return image

    return until(matches, f'{name} is missing expected Terminal colors')


def select_ansi_label(image, colors):
    target = rgb(colors['ansi'][1])
    pixels = image.load()
    # The right pane's flat ANSI swatch is directly beneath the heading.
    x, y = next((x, y) for y in range(image.height) for x in range(image.width // 2, image.width)
                if all(abs(channel - expected) <= 2 for channel, expected in zip(pixels[x, y], target)))
    end = x
    while all(abs(channel - expected) <= 2 for channel, expected in zip(pixels[end, y], target)):
        end += 1
    cell = (end - x) / len(' ANSI palette ')
    assert 5 < cell < 30, (x, end, y)
    pointer, move, button = virtual_pointer(image.width, image.height)
    with pointer:
        move(x + 1.5 * cell, y + 3)
        time.sleep(0.15)
        button(True)
        time.sleep(0.15)
        for column in range(2, 13):
            move(x + (column + 0.5) * cell, y + 3)
            time.sleep(0.04)
        button(False)
        time.sleep(0.15)


def sample(sid):
    command = (r"printf '\033[2J\033[HNotebook relay ready\r\n"
               r"\033[41m ANSI palette \033[0m   \033[48;2;29;113;204m Explicit RGB \033[0m\r\n"
               r"Reading sample data in the same shell.\r\n'")
    until(lambda: sid in tmux('list-clients', '-F', '#{session_name}'), 'no shell')
    tmux('send-keys', '-t', f'{sid}:', command, 'Enter')
    until(lambda: 'Notebook relay ready' in tmux('capture-pane', '-p', '-t', f'{sid}:'),
          'sample output did not reach the shell')


def test():
    publish(LIGHT)
    terminal = start()
    left = until(active, 'no first pane')
    sample(left)
    screenshot('light-at-launch', LIGHT)

    shortcut('d', shift=True)
    right = until(lambda: (current := active()) and current != left and current, 'no right pane')
    sample(right)
    lights = screenshot('light-split', LIGHT, split=True)
    pane_processes = tmux('list-panes', '-a', '-F', '#{session_name} #{pane_pid}')

    select_ansi_label(lights, LIGHT)
    screenshot('light-selection', LIGHT, split=True, selected=True)
    publish(DARK)
    screenshot('dark-selection', DARK, split=True, selected=True)
    shortcut('c', shift=True)
    clipboard = until(copied_text, 'copy did not reach the clipboard')
    assert clipboard == 'ANSI palette', repr(clipboard)

    shortcut('f', shift=True)
    subprocess.run(['wtype', '-s', '200', 'relay'], check=True)
    screenshot('dark-find', DARK, split=True, finding=True)
    subprocess.run(['wtype', '-k', 'Escape'], check=True)

    publish(None)
    screenshot('classic-restored', CLASSIC, split=True)

    tmux('send-keys', '-t', f'{right}:', 'seq 1 40 | sed "s/^/Log line /"', 'Enter')
    until(lambda: 'Log line 40' in tmux('capture-pane', '-p', '-t', f'{right}:'),
          'sample did not move into the right pane history')
    subprocess.run(['wtype', '-M', 'shift', '-k', 'Home', '-m', 'shift'], check=True)
    screenshot('classic-scrollback', CLASSIC, split=True)
    publish(LIGHT)
    screenshot('light-scrollback', LIGHT, split=True)

    assert terminal.poll() is None and active() == right
    assert {pane['session_id'] for pane in sessions()} == {left, right}
    assert tmux('list-panes', '-a', '-F', '#{session_name} #{pane_pid}') == pane_processes


run(test, 'Live Folio')
