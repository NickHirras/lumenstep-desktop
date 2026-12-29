# SPDX-License-Identifier: GPL-2.0-or-later
"""Film short takes on the isolated 1600 x 1000 test seat."""
import json
import os
from contextlib import contextmanager
from pathlib import Path
from signal import SIGINT
from subprocess import Popen, PIPE, check_call, check_output
from time import sleep, monotonic

out = Path('/out')
scenes = []
(out / 'launch').unlink(missing_ok=True)
catalog = json.loads((out / 'video-apps.json').read_text())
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
        device = os.getenv('LUMEN_VIDEO_DEVICE')
        codec = (['-c', 'h264_vaapi', '-d', device, '-p', 'qp=18'] if device else
                 ['-c', 'libx264', '-p', 'preset=ultrafast', '-p', 'crf=12', '-p', 'threads=4', '-x', 'yuv420p'])
        recorder = Popen(['wf-recorder', '-y', '-D', '-r', '24', *codec, '-f', str(out / (name+'.mkv'))],
                         stdout=log, stderr=log)
        try:
            sleep(.48)
            yield
            sleep(.8)
            check_call(['grim', str(out / (name+'.png'))])
        finally:
            recorder.send_signal(SIGINT)
            if recorder.wait(timeout=12):
                raise RuntimeError(f'Capture failed, see {name}.log')
        scenes.append(name)


# Warm the apps before filming to avoid recording startup or transient stock windows.
apps = [(632,'LumenFiles'),(688,'LumenCalendar'),(744,'LumenContacts'),
        (800,'LumenMail'),(856,'LumenEditor'),(968,'LumenStore')]
for x, app in apps:
    click(x, 960, 1.25)
    verify(app)
    sleep(1 if app != 'LumenStore' else 3)
    check_call(['wlrctl', 'toplevel', 'minimize', 'state:active'])
    sleep(.35)
move(800, 870)
with take('01-desktop'):
    sleep(1.35)
    click(632, 960, .75)
    verify('LumenFiles')
    move(230, 18)
    check_call(['grim', '/out/poster.png'])
    click(230, 18)
    click(325, 86)
    move(965, 506)
check_call(['wtype', '-k', 'Escape', '-M', 'ctrl', '-k', '1', '-m', 'ctrl'])
with take('01-quicklook'):
    click(530, 508)
    check_call(['wtype', '-k', 'space'])
    sleep(1)
    check_call(['wtype', '-k', 'Right'])
    sleep(.65)
check_call(['wtype', '-k', 'Escape'])
with take('02-calendar'):
    click(688, 960, .7)
    verify('LumenCalendar')
    click(615, 573, .65)
    check_call(['wtype', '-k', 'Return'])
    sleep(.45)
    verify('LumenCalendar')
    move(1080, 633)
check_call(['wtype', '-k', 'Escape'])
sleep(.7)
with take('03-contacts'):
    click(744, 960, .65)
    verify('LumenContacts')
    click(585, 177)
    check_call(['wtype', '-d', '125', 'linnea holm'])
    move(990, 524)
    sleep(.4)
with take('04-mail'):
    click(800, 960, .7)
    verify('LumenMail')
    click(554, 356, .7)
    click(552, 280, .7)
    check_call(['grim', '/out/connected-mail.png'])
    check_call(['wtype', '-M', 'ctrl', '-k', 'r', '-m', 'ctrl'])
    sleep(.9)
    check_call(['grim', '/out/connected-reply.png'])
    check_call(['wtype', '-k', 'Escape'])
    sleep(.4)
    move(1020, 480)
with take('05-store'):
    click(968, 960, .85)
    verify('LumenStore')
    move(872, 433)
with take('06-editor'):
    click(856, 960, .7)
    verify('LumenEditor')
    move(1452, 746)
    check_call(['wtype', '-M', 'ctrl', '-k', 't', '-m', 'ctrl'])
    sleep(.35)
    check_call(['wtype', '-d', '85', '# Shoreline notes'])
    sleep(.8)
    check_call(['wtype', '-M', 'ctrl', '-k', 'bracketleft', '-m', 'ctrl'])
    sleep(.55)
    check_call(['wtype', '-M', 'ctrl', '-k', 'f', '-m', 'ctrl'])
    sleep(.3)
    check_call(['wtype', '-d', '180', 'shore'])
    sleep(1)


def minimize():
    check_call(['wlrctl', 'toplevel', 'minimize', 'state:active'])
    sleep(.25)


def launch(title):
    request = out / '.launch'
    request.write_text(title)
    request.replace(out / 'launch')
    verify(catalog[title])
    sleep(1)


def key(*args):
    check_call(['wtype', *args])
    sleep(.35)


def setting(name, pause=.4):
    # Window-relative control centers on the same centered 1600 × 1000 seat as desktop/settings-test.
    x, y, *_ = json.loads((out / 'settings-frames.json').read_text())[name]
    click(360 + x, 180 + y, pause)


# Select Appearance via Settings search, leaving actual app windows behind it.
minimize()  # Reveal Store so its surfaces change alongside Settings.
click(23, 18)
click(95, 56)
verify('LumenSettings')
key('-M', 'ctrl', '-k', 'f', '-m', 'ctrl', '-d', '60', 'accent')
sleep(.6)
if (out / 'settings-page').read_text() != 'Appearance':
    raise RuntimeError('Appearance page did not open')
appearance = Path(os.environ['XDG_RUNTIME_DIR']) / 'lumen-appearance'
with take('07-appearance'):
    setting('mode.1', .75)
    setting('swatch.E11D48')
    setting('tint')
    if appearance.read_text().strip() != 'dark E11D48 1':
        raise RuntimeError('Dark mode or accent did not apply')
    sleep(.65)
    setting('mode.0', .65)
    if not appearance.read_text().startswith('light '):
        raise RuntimeError('Light mode did not apply')
check_call(['wlrctl', 'toplevel', 'close', 'state:active'])
sleep(.5)
for _, app in reversed(apps):
    check_call(['wlrctl', 'toplevel', 'minimize', 'app_id:'+app])
    sleep(.18)

# Menu-only apps use the same shell launcher as Applications. Keep the
# catalog authoritative so new entries get a take even before choreography.
for index, title in enumerate(catalog, 8):
    if title == 'Gorm' and 'ProjectCenter' in catalog:
        continue
    launch(title)
    with take(f'{index:02d}-' + title.lower().replace(' ', '-')):
        if title == 'ProjectCenter' and 'Gorm' in catalog:
            click(580, 698, 1.5)
            click(280, 497)
            click(635, 121)
            verify('Gorm')
            sleep(.6)
            click(136, 238)
        elif title == 'Calculator':
            key('-d', '170', '128*24')
            key('-k', 'Return')
        elif title == 'Terminal':
            key('-d', '34', 'ls --color=always /opt')
            key('-k', 'Return')
        elif title == 'Chess':
            click(643, 710)
            click(643, 562, .85)
        else:
            targets = {
                'Preview': (975, 111), 'Reader': (558, 323),
                'Camera': (922, 354), 'Listen': (715, 486),
                'Fonts': (537, 630), 'Activity Monitor': (597, 584),
                'Dictionary': (472, 328),
            }
            if title in targets:
                click(*targets[title], pause=.65)
            else:
                move(1100, 527)
                sleep(.8)
    minimize()
    if title == 'ProjectCenter' and 'Gorm' in catalog:
        check_call(['wlrctl', 'toplevel', 'minimize', 'app_id:ProjectCenter'])
move(142, 160)
with take('98-capture'):
    key('-k', 'Print')
    verify('LumenCapture')
    sleep(.8)
    key('-k', '2')
    key('-k', 'r')
    sleep(.9)
key('-k', 'Escape')
with take('99-finale'):
    move(1598, 996)
    sleep(4.6)
pointer.stdin.close()
pointer.wait()
(out / 'scenes').write_text(''.join(name+'\n' for name in scenes))
(out / 'passed').write_text(f'Recorded {len(scenes)} live Wayland scenes.\n')
