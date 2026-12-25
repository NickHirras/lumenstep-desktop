# SPDX-License-Identifier: GPL-2.0-or-later
"""Unplug a display while the others sleep. Run through desktop/undock-test."""
import json
import os
import socket
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__')

LAPTOP = (1600, 1000)


def run():
    sock = socket.socket(socket.AF_UNIX)
    sock.settimeout(4)
    sock.connect(os.environ['XDG_RUNTIME_DIR'] + '/lumen-switcher.sock')
    lines = sock.makefile()
    fixture = subprocess.Popen([sys.executable, '-B', '/desktop/test_arrangements.py', 'client'],
                               text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def state():
        sock.sendall(b'session_windows\n')
        for line in lines:
            msg = json.loads(line)
            if msg['type'] == 'session':
                return {w['title']: w for w in msg['windows']}
        raise AssertionError('lost compositor')

    def client(name, op='create'):
        fixture.stdin.write(f'{name} {op}\n')
        fixture.stdin.flush()
        assert fixture.stdout.readline().strip() == 'done'
        time.sleep(.15)
        return state()

    def key(*args):
        subprocess.run(['wtype', *args], check=True)
        time.sleep(.3)

    def power(mode, output='*'):
        subprocess.run(['wlopm', f'--{mode}', output], check=True)
        time.sleep(.3)

    def place(name, *box, maximized=0, minimized=0):
        win = state()[name]
        args = [*win['placement'][:3], *box, maximized, minimized]
        sock.sendall(f"restore_view {win['id']} {' '.join(map(str, args))}\n".encode())
        time.sleep(.2)

    def focus(name):
        sock.sendall(f"focus_view {state()[name]['id']}\n".encode())
        time.sleep(.2)
        assert state()[name]['focused'], name

    def lock():
        locker = subprocess.Popen(['/opt/lumen/swaylock-lumen', '-c', '202020'])
        time.sleep(.6)
        assert locker.poll() is None, 'locker did not start'
        return locker

    def unlock(locker):
        locker.send_signal(subprocess.signal.SIGUSR1)
        assert locker.wait(4) == 0
        time.sleep(.6)

    def displays():
        """What Settings, Capture and display restore see."""
        heads = json.loads(subprocess.check_output(['wlr-randr', '--json'], text=True))
        return {h['name']: h.get('position') if h['enabled'] else None for h in heads}

    def capture(name):
        subprocess.run(['grim', f'/out/{name}.png'], check=True)

    def on_laptop(win):
        output, width, height, x, y, w, h = win['placement']
        assert output == laptop, win
        assert 0 <= x and x + w <= width <= LAPTOP[0], win
        assert 0 <= y and y + h <= height <= LAPTOP[1], win

    laptop = client('Laptop')['Laptop']['placement'][0]
    for name in ('Dock-Float', 'Dock-Max', 'Dock-Min', 'Dock-Tile', 'Picture-in-Picture'):
        client(name)
    place('Dock-Float', 1300, 600, 480, 300)
    place('Dock-Max', 1200, 500, 500, 320, maximized=1)
    place('Dock-Min', 1100, 400, 480, 300, minimized=1)
    focus('Dock-Tile')
    key('-M', 'logo', '-k', 'Right', '-m', 'logo')
    # Waking alone must not pull a window back that sits partly off the edge.
    focus('Laptop')
    key('-k', 'F8')
    parked = state()
    assert parked['Laptop']['placement'][3] < 0, parked
    power('off')
    power('on')
    assert state() == parked, (parked, state())
    place('Laptop', 40, 60, 480, 300)
    docked = state()
    external = docked['Dock-Float']['placement'][0]
    assert external != laptop and docked['Laptop']['placement'][0] == laptop, docked
    assert all(w['placement'][0] == external for n, w in docked.items() if n != 'Laptop'), docked
    assert docked['Dock-Max']['maximized'] and docked['Dock-Min']['minimized'], docked
    assert docked['Dock-Tile']['tile'] and docked['Picture-in-Picture']['pip'], docked
    capture('docked')

    for sleeping in (False, True):
        locker = lock()
        if sleeping:
            power('off')
        key('-k', 'F10')
        assert displays() == {'HEADLESS-1': {'x': 0, 'y': 0}}, displays()
        if sleeping:
            power('on')
            assert displays() == {'HEADLESS-1': {'x': 0, 'y': 0}}, displays()
        unlock(locker)
        capture('undocked-asleep' if sleeping else 'undocked-awake')
        undocked = state()
        for win in undocked.values():
            on_laptop(win)
        assert undocked['Dock-Max']['maximized'] and undocked['Dock-Min']['minimized'], undocked
        assert undocked['Dock-Tile']['tile'], undocked
        assert undocked['Laptop']['placement'] == docked['Laptop']['placement'], undocked
        for name, win in docked.items():
            if name != 'Laptop':
                assert undocked[name].pop('return_placement') == win['placement'], (docked, undocked)
        if sleeping:
            assert undocked == awake, 'Sleeping changed the result: ' + str((awake, undocked))
        awake = undocked

        # The same display returns, and so do the windows nobody moved.
        key('-k', 'F9')
        time.sleep(.8)
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-2', '--pos', '1600,0'], check=True)
        time.sleep(.8)
        back = state()
        assert all('return_placement' not in w for w in back.values()), back
        for name, win in back.items():
            output, width, height, x, y, w, h = win['placement']
            if win['pip']:  # Always returns to its corner of the work area.
                assert (output, x + w, y + h) == (external, width - 16, height - 16), win
            else:
                assert win['placement'] == docked[name]['placement'], (docked, back)
        assert back['Dock-Tile']['tile'][1:] == docked['Dock-Tile']['tile'][1:], (docked, back)
        docked = back

        if sleeping:
            # Arranging one display must not drop another that is asleep.
            power('off')
            key('-k', 'F10')
            key('-k', 'F9')
            subprocess.run(['wlr-randr', '--output', 'HEADLESS-2', '--pos', '1600,0'], check=True)
            power('on')
            assert displays() == {'HEADLESS-1': {'x': 0, 'y': 0}, 'HEADLESS-2': {'x': 1600, 'y': 0}}, displays()
            time.sleep(.8)
            on_laptop(state()['Laptop'])
        print('Undock and return passed', 'asleep' if sleeping else 'awake', flush=True)

    fixture.stdin.write('\n')
    fixture.stdin.flush()
    fixture.wait(4)


if __name__ == '__main__':
    run()
