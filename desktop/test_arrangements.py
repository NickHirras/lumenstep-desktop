# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive labwc through a real seat and observe the same messages as the shell."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__')


def clients():
    import gi
    gi.require_version('Gtk', '3.0')
    gi.require_version('GtkLayerShell', '0.1')
    from gi.repository import Gtk, GLib, GtkLayerShell as Layer
    windows = {}

    def command(*_):
        line = sys.stdin.readline().strip()
        if not line:
            Gtk.main_quit()
            return False
        name, op = line.rsplit(' ', 1)
        if op == 'close':
            windows.pop(name).destroy()
        elif op == 'focus':
            windows[name].present()
        elif op.isdecimal():
            windows[name].set_size_request(int(op), 90)
        elif op in ('keyboard', 'dock'):
            win = Gtk.Window()
            Layer.init_for_window(win)
            display = win.get_display()
            monitor = next(display.get_monitor(i) for i in range(display.get_n_monitors())
                           if display.get_monitor(i).get_geometry().x == 0)
            Layer.set_monitor(win, monitor)
            Layer.set_namespace(win, 'lumenstep-osk' if op == 'keyboard' else 'lumenstep-dock')
            Layer.set_layer(win, Layer.Layer.OVERLAY if op == 'keyboard' else Layer.Layer.TOP)
            Layer.set_anchor(win, Layer.Edge.BOTTOM, True)
            depth = 210 if op == 'keyboard' else 52
            win.set_size_request(960 if op == 'keyboard' else 400, depth)
            Layer.set_exclusive_zone(win, depth)
            Layer.set_margin(win, Layer.Edge.BOTTOM, 0 if op == 'keyboard' else 8)
            win.add(Gtk.Label(label='On-Screen Keyboard' if op == 'keyboard' else 'Compact Dock'))
            windows[name] = win
            win.show_all()
        else:
            win = Gtk.Window(title=name)
            win.set_default_size(480, 300)
            if op == 'csd':
                bar = Gtk.HeaderBar(title=name, show_close_button=True)
                win.set_titlebar(bar)
            if op in ('contacts', 'files'):
                win.set_default_size(1, 1)
                win.set_titlebar(Gtk.Box())
                contents = Gtk.Label(label=name)
                contents.set_size_request(320 if op == 'contacts' else 360,
                                          360 if op == 'contacts' else 440)
                win.add(contents)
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
    for name, op, offset in [('CSD', 'csd', 18), ('SSD', 'create', -16)]:
        initial = client(name, op)[name]['placement']
        x, y = initial[3] + 280, initial[4] + 32 + offset
        point(x, y)
        point('down')
        point(x+20, y)
        point(1598, 250, .04)
        state()
        assert not panel, panel
        point(1603, 250, .06)
        state()
        assert not panel, panel
        time.sleep(.32)
        state()
        assert panel and panel['output'] == 'HEADLESS-2', (initial, state(), panel)
        point(800, 260)
        state()
        assert not panel
        point(8, 8)
        state()
        assert panel and panel['choices'][0]['name'] == 'Quarters, top left'
        key('-k', 'Escape')
        point('up')
        assert state()[name]['placement'] == initial
        client(name, 'close')
    print('Client and compositor frame drag, seam dwell, corner and Escape passed')

    client('Occupant')
    key('-M', 'logo', '-k', 'Left', '-m', 'logo')
    # A disabled top-palette cell cancels the move. A second drag
    # commits the actual preview instead of the default maximize.
    initial = client('Drag', 'csd')['Drag']['placement']
    for disabled in (True, False):
        x, y = initial[3] + 280, initial[4] + 50
        point(x, y)
        point('down')
        point(x+22, y)
        point(720, 3, .35)
        state()
        assert panel and panel['choices'][panel['selected']]['name'].startswith('Maximize')
        target = 'Side by side, left' if disabled else 'Side by side, right'
        cell = next(c for c in panel['choices'] if c['name'] == target)
        assert bool(cell['error']) is disabled, cell
        a, b, w, h = cell['hit']
        point(a+w//2, b+h//2)
        point('up')
        placed = state()['Drag']
        if disabled:
            assert placed['placement'] == initial and 'tile' not in placed, placed
        else:
            assert placed['tile'][1:3] == [0, 1]
            # The placement is work-area relative, the preview output relative.
            x, y, w, h = placed['client']
            assert [x, y+32, w, h] == cell['frame'], placed
    client('Drag', 'close')
    client('Occupant', 'close')
    print('Top palette, disabled drop rollback and preview commit passed')

    client('Physical')
    sock.sendall(b'tile_rtl 1\n')
    key('-M', 'logo', '-k', 'z', '-m', 'logo')
    assert panel['choices'][panel['selected']]['name'] == 'Side by side, right'
    key('-k', 'Left')
    assert panel['choices'][panel['selected']]['name'] == 'Side by side, left'
    key('-k', 'Escape')
    for direction, layout, cell in [('Up',1,0), ('Right',0,1), ('Down',1,1), ('Left',0,0)]:
        assert key('-M', 'logo', '-k', direction, '-m', 'logo')['Physical']['tile'][1:3] == [layout, cell]
    sock.sendall(b'tile_rtl 0\n')
    client('Physical', 'close')
    print('RTL reading order, arrows and physical halves passed')

    client('A')
    client('B')
    key('-M', 'alt', '-k', 'Left', '-m', 'alt')
    assert Path('/tmp/key').read_text() == '65361'
    choose('Main and two companions, left')
    assert panel and panel['offer'] and panel['choices'][0]['name'] == 'A', panel
    pair = key('-k', 'Tab', '-k', 'Return')
    assert pair['B']['tile'][0] == pair['A']['tile'][0]
    for minimized in (True, False):
        sock.sendall(f"minimize_view {pair['B']['id']}\n".encode())
        time.sleep(.2)
        assert state()['B']['minimized'] is minimized
        assert state()['B']['tile'] == pair['B']['tile']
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

    client('Offer')
    client('Owner')
    key('-M', 'logo', '-k', 'Left', '-m', 'logo')
    assert panel and panel['offer']
    delivered = key('-k', 'a')
    assert not panel and Path('/tmp/key').read_text() == '97'
    assert delivered['Owner']['focused'] and delivered['Owner']['tile']
    key('-k', 'F10')
    key('-M', 'logo', '-k', 'Left', '-m', 'logo')
    key('-k', 'Tab', '-k', 'Return')
    assert all(w.get('tile') for w in state().values())
    assert all('tile' not in w for w in key('-k', 'F10').values())
    client('Owner', 'close')
    client('Offer', 'close')
    print('Offer dismissal, application typing and complete placement undo passed')

    def restore(name, label, layout, cell, split=3000000):
        w = state()[name]
        args = [w['id'], *w['placement'], 0, 0, label, layout, cell, split, 4000000, 3000000]
        sock.sendall(('restore_view ' + ' '.join(map(str, args)) + '\n').encode())
        time.sleep(.1)
        return state()

    touch_socket = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    touch_socket.connect(os.environ['XDG_RUNTIME_DIR'] + '/test-touch')

    def touch(phase, x=None, y=None, finger=0):
        coords = f' {x / 2601:.8f} {y / 1000:.8f}' if x is not None else ''
        touch_socket.send(f'{phase} {finger}{coords}'.encode())
        time.sleep(.035)

    def tap(x, y):
        touch('down', x, y)
        touch('up')

    def assert_cells(placements, a, b):
        windows = state()
        assert (windows[a]['tile'], windows[b]['tile']) == placements, windows

    client('TouchLeft')
    client('TouchRight')
    restore('TouchLeft', 41, 0, 0, 3600000)
    pair = restore('TouchRight', 41, 0, 1, 3600000)
    names = ('TouchLeft', 'TouchRight')
    before = tuple(pair[name]['tile'] for name in names)
    assert before[0][0] == before[1][0]
    subprocess.run(['grim', '/out/touch-divider-before.png'], check=True)
    tap(948, 250)
    assert_cells(before, *names)
    tap(967, 250)
    assert_cells(before[::-1], *names)
    subprocess.run(['grim', '/out/touch-divider-swapped.png'], check=True)
    key('-k', 'F10')
    assert_cells(before, *names)

    # A finger can take up the divider farther from the seam than a pointer.
    # Move by 90 logical units with the off-center finger rather than jumping
    # the seam to the finger. Cancel restores the cut without another tap.
    touch('down', 948, 250)
    touch('move', 1038, 250)
    moved = state()[names[0]]['tile']
    assert moved[3] == 3937500, moved
    touch('cancel')
    assert_cells(before, *names)
    touch('down', 948, 250)
    touch('move', 1038, 250)
    touch('up')
    assert state()[names[0]]['tile'] == moved
    key('-k', 'F10')
    assert_cells(before, *names)

    # The wider cell's client now requires more than the narrow cell has.
    client(names[0], '800')
    tap(948, 250)
    tap(948, 250)
    assert_cells(before, *names)
    for name in names:
        client(name, 'close')
    touch_socket.close()
    print('Touch divider single tap, swap, constrained swap, resize, cancel and undo passed')

    def mode(height, transform='normal'):
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode',
                        f'1600x{height}', '--transform', transform], check=True)
        time.sleep(.2)

    mode(800)
    names = ('Contacts sample', 'Files sample')
    minimums = {}
    for name, role in zip(names, ('contacts', 'files')):
        minimums[name] = client(name, role)[name]['placement'][5:]
    restore(names[0], 42, 0, 0, 3600000)
    pair = restore(names[1], 42, 0, 1, 3600000)
    before = tuple(pair[name]['tile'] for name in names)
    assert before[0][0] == before[1][0]

    def check_pair(width, height, cut=None):
        windows = state()
        left, right = (windows[name] for name in names)
        assert left.get('tile', [])[:3] == before[0][:3], left
        assert right.get('tile', [])[:3] == before[1][:3], right
        cut = width * 3 // 5 if cut is None else cut
        assert left['placement'][1:3] == right['placement'][1:3] == [width, height], windows
        assert left['client'] == [0, 0, cut, max(height, minimums[names[0]][1])], left
        assert right['client'] == [cut, 0, width - cut, max(height, minimums[names[1]][1])], right

    def drag_divider():
        point(960, 180)
        point('down')
        point(1000, 180)
        cut = state()[names[0]]['client'][2]
        # The test pointer quantizes positions across two outputs.
        assert abs(cut - 1000) <= 2, cut
        return cut

    check_pair(1600, 700)
    client('keyboard', 'keyboard')
    check_pair(1600, 490)
    subprocess.run(['grim', '-o', 'HEADLESS-1', '/out/split-keyboard.png'], check=True)
    # The compact Dock arrives later, pushing only Files below its minimum.
    client('dock', 'dock')
    subprocess.run(['grim', '-o', 'HEADLESS-1', '/out/split-compact-dock.png'], check=True)
    assert minimums[names[0]][1] <= 430 < minimums[names[1]][1] <= 490, minimums
    check_pair(1600, 430)
    assert state()[names[1]]['focused']
    cut = drag_divider()
    check_pair(1600, 430, cut)
    key('-k', 'Escape')
    point('up')
    check_pair(1600, 430)
    client('dock', 'close')
    check_pair(1600, 490)
    client('keyboard', 'close')
    check_pair(1600, 700)
    assert_cells(before, *names)
    subprocess.run(['grim', '-o', 'HEADLESS-1', '/out/split-restored.png'], check=True)

    # Cancel a live resize after the usable height changes.
    cut = drag_divider()
    check_pair(1600, 700, cut)
    client('keyboard', 'keyboard')
    check_pair(1600, 490, cut)
    key('-k', 'Escape')
    point('up')
    check_pair(1600, 490)
    client('keyboard', 'close')

    # Portrait still fits if the joint split gives Files its full minimum.
    mode(800, '90')
    check_pair(800, 1500, 800 - minimums[names[1]][0])
    # Narrow it beyond the two clients' joint minimum. The valid tile
    # stays in place, and its partner comes back when the display fits.
    mode(650, '90')
    narrow = state()
    assert narrow[names[0]].get('tile') == before[0] and 'tile' not in narrow[names[1]], narrow
    assert narrow[names[1]]['placement'][4] == 0, narrow
    assert narrow[names[1]]['placement'][5] >= minimums[names[1]][0], narrow
    mode(800)
    check_pair(1600, 700)
    assert_cells(before, *names)
    mode(650, '90')
    client(names[1], 'focus')
    moved = key('-k', 'F11')[names[1]]
    assert moved['placement'][3] != narrow[names[1]]['placement'][3], moved
    mode(800)
    assert 'tile' not in state()[names[1]], state()
    for name in names:
        client(name, 'close')
    mode(1000)
    print('Separate keyboard and Dock reservations, constrained rotation and split recovery passed')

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

    # A browser that opens maximized by itself, in a saved workspace that asks
    # for maximized again, must get back every buffer it handed over.
    swap = subprocess.Popen([sys.executable, '-B', '/desktop/swap_client.py', 'Swap'], text=True,
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def drawing():
        counts = []
        for _ in range(2):
            swap.stdin.write('\n')
            swap.stdin.flush()
            counts.append(int(swap.stdout.readline()))
            time.sleep(.3)
        return counts[1] > counts[0]

    for _ in range(50):
        if state().get('Swap', {}).get('maximized'):
            break
        time.sleep(.1)
    assert drawing(), state()
    for maximized in (1, 0, 1):
        w = state()['Swap']
        area = w['placement'][:3]
        box = [0, 0, *area[1:]] if maximized else [80, 60, 640, 400]
        sock.sendall(f"restore_view {w['id']} {' '.join(map(str, area + box))} {maximized} 0\n".encode())
        time.sleep(1)
        restored = state()['Swap']
        assert restored['maximized'] == bool(maximized), restored
        assert maximized or restored['placement'][5:] == [640, 400], restored
        assert drawing(), ('stopped drawing', maximized, restored)

    def screens():
        swap.stdin.write('outputs\n')
        swap.stdin.flush()
        return int(swap.stdout.readline())

    # Minimized and brought back, as from the dock. The client is told that no
    # screen shows it and is given no frame to draw, then told it is back and
    # draws at once: it has every buffer, and nothing it was told made it stop.
    assert screens() == 1, 'the client was not told which screen shows it'
    for hidden in (True, False):
        sock.sendall(f"minimize_view {state()['Swap']['id']}\n".encode())
        time.sleep(1)
        assert state()['Swap']['minimized'] is hidden
        assert screens() == (0 if hidden else 1), ('told the wrong screens', hidden)
        assert drawing() is not hidden, ('drawing while hidden' if hidden else 'stopped drawing after minimize')
    swap.stdin.close()
    swap.wait(2)
    time.sleep(.1)
    print('A client with two buffers kept drawing through restoration and a minimize')

    # Who is asked whether they still respond. An X program that never said it answers pings is not
    # sent one: it could not answer and would be called not responding for it, and xterm takes any
    # such message as being asked to close. One that said so and then hangs is still found out, and
    # is believed again once it answers.
    if os.environ['COMPOSITOR'].endswith('-xwayland'):
        def listed():
            sock.sendall(b'list_windows\n')
            for line in lines:
                msg = json.loads(line)
                if msg['type'] == 'windows':
                    return {w['title']: w for w in msg['windows']}
            raise AssertionError('lost compositor')

        def x_program(title, *more):
            program = subprocess.Popen([sys.executable, '-B', '/desktop/plain_x_client.py', title, *more], text=True,
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE)
            for _ in range(100):
                if title in state():
                    break
                time.sleep(.1)
            box = state()[title]['placement']
            point(box[3] + box[5] // 2, box[4] + box[6] // 2)
            point('down')
            point('up')
            return program

        def pings(program, line=''):
            program.stdin.write(line + '\n')
            program.stdin.flush()
            return int(program.stdout.readline())

        def until(what, seconds):
            for _ in range(int(seconds * 10)):
                if what():
                    return True
                time.sleep(.1)
            return what()

        plain = x_program('Plain X')
        time.sleep(.5)
        assert pings(plain) == 0, 'an X program that does not answer pings was sent one'
        hung = x_program('Asked X', 'asked')
        assert until(lambda: listed()['Asked X']['unresponsive'], 8), 'a hung X program that answers pings was not found out'
        assert pings(hung) > 0 and pings(plain) == 0 and not listed()['Plain X']['unresponsive']
        pings(hung, 'answer')
        assert until(lambda: not listed()['Asked X']['unresponsive'], 6), 'an X program that answers again is still called hung'
        for program in (plain, hung):
            program.stdin.close()
            program.wait(2)
        time.sleep(.1)
        print('An X program is asked whether it responds only if it said it answers')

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
