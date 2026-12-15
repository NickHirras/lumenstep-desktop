# SPDX-License-Identifier: GPL-2.0-or-later
"""Film short takes on the isolated 1600 x 1000 test seat."""
from contextlib import contextmanager
from pathlib import Path
from signal import SIGINT
from subprocess import Popen, PIPE, check_call, check_output
from time import sleep, monotonic

out = Path('/out')
pointer = Popen(['python3', '/desktop/pointer.py'], stdin=PIPE, text=True)
pos = (800, 870)


def send(value):
    print(value, file=pointer.stdin, flush=True)


def move(x, y, duration=.48):
    global pos
    start = monotonic()
    while True:
        t = min(1, (monotonic() - start) / duration)
        u = t*t*(3 - 2*t)
        send(f'{round(pos[0]*(1-u)+x*u)} {round(pos[1]*(1-u)+y*u)}')
        if t == 1:
            break
        sleep(.012)
    pos = x, y
    sleep(.09)


def click(x, y, pause=.4):
    move(x, y)
    send('down')
    sleep(.08)
    send('up')
    sleep(pause)


def verify(app):
    for _ in range(50):
        if check_output(['wlrctl', 'toplevel', 'list', 'state:active']).startswith((app+':').encode()):
            return
        sleep(.1)
    raise RuntimeError(f'{app} did not come forward')


@contextmanager
def take(name):
    print('Recording', name, flush=True)
    with (out / (name+'.log')).open('w') as log:
        recorder = Popen(['wf-recorder', '-y', '-D', '-r', '24', '-c', 'libx264',
                          '-p', 'preset=ultrafast', '-p', 'crf=12', '-p', 'threads=4',
                          '-x', 'yuv420p', '-f', str(out / (name+'.mkv'))],
                         stdout=log, stderr=log)
        try:
            sleep(.48)
            yield
            sleep(.8)
        finally:
            recorder.send_signal(SIGINT)
            if recorder.wait(timeout=12):
                raise RuntimeError(f'Capture failed, see {name}.log')


# Warm the apps before filming to avoid recording startup or transient stock windows.
apps = [(544,'GWorkspace'),(608,'SimpleAgenda'),(672,'AddressManager'),
        (736,'GNUMail'),(800,'TextEdit'),(1056,'LumenStore')]
for x, app in apps:
    click(x, 945, 1.25)
    verify(app)
    sleep(1 if app != 'LumenStore' else 3)
    check_call(['wlrctl', 'toplevel', 'minimize', 'state:active'])
    sleep(.35)
move(800, 870)
with take('01-desktop'):
    sleep(1.35)
    click(544, 945, .75)
    verify('GWorkspace')
    move(345, 17)
    check_call(['grim', '/out/poster.png'])
    click(345, 17)
    click(356, 86)
    move(965, 506)
with take('02-calendar'):
    click(608, 945, .7)
    verify('SimpleAgenda')
    click(615, 550, .7)
    check_call(['wtype', '-k', 'Return'])
    sleep(.45)
    verify('SimpleAgenda')
    move(1080, 633)
check_call(['wtype', '-k', 'Escape'])
sleep(.7)
with take('03-contacts'):
    click(672, 945, .65)
    verify('AddressManager')
    click(550, 376)
    click(560, 175)
    check_call(['wtype', '-d', '130', 'maya'])
    move(990, 524)
with take('04-mail'):
    click(736, 945, .7)
    verify('GNUMail')
    click(531, 275, .7)
    click(882, 103, .5)
    move(1020, 480)
with take('05-store'):
    click(1056, 945, .85)
    verify('LumenStore')
    move(872, 433)
with take('06-textedit'):
    click(800, 945, .7)
    verify('TextEdit')
    click(827, 578)
    check_call(['wtype', '-M', 'ctrl', '-k', 'a', '-m', 'ctrl', '-k', 'Right'])
    check_call(['wtype', '-d', '92', ' The lake was still.'])
    move(1452, 746)
for _, app in reversed(apps):
    check_call(['wlrctl', 'toplevel', 'minimize', 'app_id:'+app])
    sleep(.2)
move(142, 160)
with take('07-finale'):
    click(70, 17)
    click(83, 54)
    move(1598, 996)
    sleep(1.8)
pointer.stdin.close()
pointer.wait()
(out / 'passed').write_text('Recorded seven live Wayland scenes.\n')
