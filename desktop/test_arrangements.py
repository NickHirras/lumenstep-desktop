# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive labwc through a real seat and observe the same messages as the shell."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time


def clients():
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gtk, GLib
    windows = {}

    def command(*_):
        line = sys.stdin.readline().strip()
        if not line:
            Gtk.main_quit()
            return False
        name, op = line.split()
        if op == 'close':
            windows.pop(name).destroy()
        elif op == 'focus':
            windows[name].present()
        elif op.isdecimal():
            windows[name].set_size_request(int(op), 90)
        else:
            win = Gtk.Window(title=name)
            win.set_default_size(480, 300)
            if op == 'csd':
                bar = Gtk.HeaderBar(title=name, show_close_button=True)
                win.set_titlebar(bar)
            win.connect('key-press-event', lambda _, e: Path('/tmp/key').write_text(str(e.keyval)) and False)
            windows[name] = win
            win.show_all()
        print('done', flush=True)
        return True

    GLib.io_add_watch(sys.stdin, GLib.IO_IN, command)
    Gtk.main()


def run():
    sock = socket.socket(socket.AF_UNIX)
    sock.settimeout(4)
    sock.connect(os.environ['XDG_RUNTIME_DIR'] + '/lumen-switcher.sock')
    lines = sock.makefile()
    fixture = subprocess.Popen([sys.executable, '-B', __file__, 'client'], text=True,
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    pointer = subprocess.Popen([sys.executable, '/desktop/pointer.py'], text=True, stdin=subprocess.PIPE)
    panel = None

    def state():
        nonlocal panel
        sock.sendall(b'session_windows\n')
        for line in lines:
            msg = json.loads(line)
            if msg['type'] == 'arrange':
                panel = msg if msg.get('output') else None
            if msg['type'] == 'session':
                return {w['title']: w for w in msg['windows']}
        raise AssertionError('lost compositor')

    def client(name, op='create'):
        fixture.stdin.write(f'{name} {op}\n')
        fixture.stdin.flush()
        assert fixture.stdout.readline().strip() == 'done'
        time.sleep(.08)
        return state()

    def key(*args):
        subprocess.run(['wtype', *args], check=True)
        time.sleep(.12)
        return state()

    def point(x, y=None, delay=.08):
        # pointer.py uses a 1600x1000 device range over the entire output layout.
        pointer.stdin.write((str(x) if y is None else f'{round(x*1600/2601)} {y}') + '\n')
        pointer.stdin.flush()
        time.sleep(delay)

    def choose(label):
        key('-M', 'logo', '-k', 'z', '-m', 'logo')
        assert panel, state()
        choice = next(c for c in panel['choices'] if c['name'] == label)
        assert not choice['error'], choice
        x, y, w, h = choice['hit']
        point(x+w//2, y+h//2)
        point('down')
        point('up')
        return state()

    point(500, 300)
    client('A')
    client('B')
    key('-M', 'alt', '-k', 'Left', '-m', 'alt')
    assert Path('/tmp/key').read_text() == '65361'
    choose('Main and two companions, left')
    assert panel and panel['offer'] and panel['choices'][0]['name'] == 'A', panel
    pair = key('-k', 'Tab', '-k', 'Return')
    assert pair['B']['tile'][0] == pair['A']['tile'][0]
    client('C', 'csd')
    trio = choose('Quarters, bottom right')
    assert trio['C']['tile'][0] != trio['A']['tile'][0]
    point(800, 180)
    point('down')
    point(1030, 180)
    point('up')
    assert state()['B']['client'] == trio['B']['client']
    point(800, 180)
    point('down')
    point(710, 180)
    point('up')
    assert state()['B']['client'][2] < trio['B']['client'][2]
    assert key('-k', 'F10')['B']['client'] == trio['B']['client']
    print('Mixed-layout vacancy, occupied split clamp and undo passed')
    for name in 'ABC':
        client(name, 'close')
    def restore(name, label, layout, cell, split=3000000):
        w = state()[name]
        args = [w['id'], *w['placement'], 0, 0, label, layout, cell, split, 4000000, 3000000]
        sock.sendall(('restore_view ' + ' '.join(map(str, args)) + '\n').encode())
        time.sleep(.1)
        return state()

    # A saved slot from another launch must block a stale undo without
    # itself becoming part of the last manual transaction.
    client('First')
    client('Second')
    restore('First', 17, 0, 0)
    restored = restore('Second', 17, 0, 1)
    assert restored['First']['tile'][0] == restored['Second']['tile'][0]
    client('First', 'close')
    key('-M', 'logo', '-k', 'Left', '-m', 'logo')
    assert state()['Second']['tile'][2] == 0
    client('New')
    restore('New', 23, 0, 1)
    assert key('-k', 'F10')['Second']['tile'][2] == 0
    client('New', 'close')
    client('Second', 'close')
    print('Scoped restoration and stale undo passed')

    client('D')
    key('-M', 'logo', '-k', 'z', '-m', 'logo')
    assert panel and not panel['choices'][0]['error']
    client('D', '900')
    assert 'tile' not in key('-k', 'Return')['D']
    key('-k', 'Escape')
    client('D', 'close')
    client('ScaledA')
    client('ScaledB')
    client('ScaledC')
    key('-M', 'logo', '-k', 'z', '-m', 'logo')
    assert panel['output'] == 'HEADLESS-2', panel
    thirds = [c for c in panel['choices'] if c['name'].startswith('Three columns')]
    assert [c['frame'][0] for c in thirds] == [0, 334, 667], thirds
    assert sum(c['frame'][2] for c in thirds) == 1001
    for _ in range(10):
        if panel['choices'][panel['selected']]['name'].startswith('Three columns'):
            break
        key('-k', 'Tab')
    else:
        raise AssertionError(panel)
    key('-k', 'Return')
    key('-k', 'Tab', '-k', 'Return')
    group = key('-k', 'Tab', '-k', 'Return')
    assert len({w['tile'][0] for w in group.values()}) == 1, group
    assert len(group) == 3
    print('Live minimum recheck and 1001-unit thirds at 125% passed')
    subprocess.run(['wlr-randr', '--output', 'HEADLESS-2', '--off'], check=True)
    time.sleep(.7)
    assert all(w['placement'][1] == 1600 and w.get('tile') for w in state().values())
    # Untile a survivor while displaced. A reconnect may only move untouched slots.
    touched = next(name for name, w in state().items() if w['focused'])
    key('-M', 'alt', '-k', 'space', '-m', 'alt')
    key(*(['-k', 'Down']*6), '-k', 'Return')
    assert 'tile' not in state()[touched], state()
    subprocess.run(['wlr-randr', '--output', 'HEADLESS-2', '--on', '--custom-mode',
                    '1251x1000', '--scale', '1.25', '--pos', '1600,0'], check=True)
    time.sleep(.8)
    recovered = state()
    assert recovered[touched]['placement'][1] == 1600, recovered
    assert all(w['placement'][1] == 1001 and w.get('tile')
               for name, w in recovered.items() if name != touched), recovered
    print('Display return passed')
    for name in recovered:
        client(name, 'close')
    point(400, 300)
    for i in range(65):
        client(f'Window{i}')
    choose('Quarters, top left')
    assert len(panel['choices']) == 64
    x, y, w, h = panel['panel']
    a, b, width, height = panel['choices'][0]['frame']
    assert a <= x and b <= y and x+w <= a+width and y+h <= b+height
    assert not panel['choices'][-1]['hit'][2]
    key('-M', 'shift', '-k', 'Tab', '-m', 'shift')
    assert panel['selected'] == 63 and panel['choices'][-1]['hit'][2] > 0
    selected = panel['choices'][-1]['name']
    assert key('-k', 'Return')[selected]['focused']
    key('-k', 'Escape')
    print('Bounded 64-window chooser and keyboard paging passed')
    fixture.stdin.close()
    pointer.stdin.close()


if __name__ == '__main__':
    clients() if len(sys.argv) > 1 else run()
