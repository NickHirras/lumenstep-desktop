# SPDX-License-Identifier: GPL-2.0-or-later
"""Review a real agent proposal in Notes. Run via bash notes/integration-test."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

sys.path.insert(0, '/desktop')
import testenv
testenv.isolate(integration=True)

if os.getenv('LUMEN_NOTES_TEST') != '1' or not Path('/run/.containerenv').exists():
    raise SystemExit('Use only in the disposable Notes test container.')

runtime = Path(os.environ['LUMEN_RUN'])
binary = '/usr/bin/lumen-notes'


def command(action, *, allowed=True, **fields):
    result = subprocess.run([binary, '--json'], input=json.dumps(dict(action=action, **fields)),
                            text=True, stdout=subprocess.PIPE, timeout=8)
    reply = json.loads(result.stdout)
    assert reply['ok'] == allowed and result.returncode == int(not allowed), (action, reply)
    return reply


def wait_for(path, process):
    for _ in range(100):
        if path.exists():
            return
        assert process.poll() is None, (path, process.returncode)
        time.sleep(.05)
    raise AssertionError(f'Timed out waiting for {path}')


def launch():
    app = subprocess.Popen([binary])
    wait_for(runtime/'lumen-notes.sock', app)
    command('list')
    time.sleep(.6)
    return app


def click(x, y):
    for event in (f'{x} {y}', 'down', 'up'):
        print(event, file=pointer.stdin, flush=True)
        time.sleep(.08)


def close(app):
    click(1406, 148)
    assert app.wait(timeout=6) == 0
    assert not (runtime/'lumen-notes.sock').exists()


def exercise():
    app = launch()
    start = command('list')['notes']
    assert len(start) == 1 and not command('list', agent=True)['notes'], start
    click(635, 200)  # New Note
    created = command('list')['notes']
    assert len(created) == 2, created
    shared = next(row['id'] for row in created if row['id'] != start[0]['id'])
    click(1100, 201)  # Title
    subprocess.run(['wtype'] + ['-k', 'BackSpace'] * 10 + ['-s', '65', 'Pen study', '-k', 'Return'],
                   check=True)
    click(1315, 246)  # Allow Agent Access
    rows = command('list', agent=True)['notes']
    assert len(rows) == 1 and rows[0]['id'] == shared and rows[0]['title'] == 'Pen study', rows

    def read():
        return command('read', id=shared)['note']

    command('propose', id=shared, revision=rows[0]['revision'], agent=True,
            objects=[dict(type='check', x=90, y=140, w=240, h=36, text='Discard this')])
    click(1284, 828)  # Dismiss
    assert read()['objects'] == []
    subprocess.run([sys.executable, '-B', '/notes/agent-test.py', shared], check=True, timeout=20)
    pending = read()
    assert pending['objects'] == [] and pending['revision'] == rows[0]['revision'], pending
    click(1368, 828)  # Accept
    accepted = read()
    assert [o.get('text') for o in accepted['objects']] == ['Check stylus input'], accepted
    click(1220, 886)  # Undo
    undone = read()
    assert not undone['objects'] and undone['revision'] != pending['revision'], undone
    click(1295, 886)  # Redo
    redone = read()
    assert redone['objects'] == accepted['objects'] and redone['revision'] != accepted['revision'], redone

    click(940, 410)  # Focus the canvas while the selection tool is active.
    subprocess.run(['wtype', '-k', 'Right', '-s', '120', '-M', 'ctrl', '-k', 'k', '-m', 'ctrl'], check=True)
    time.sleep(.25)
    linked = command('list')['notes']
    assert len(linked) == 3, linked
    link = next(n['id'] for n in linked if n['title'] == 'Linked selection')
    assert command('read', id=link)['note']['objects'] == redone['objects']
    command('read', id=link, agent=True, allowed=False)
    subprocess.run(['wtype', '-k', 'Right', '-s', '120', '-M', 'alt', '-k', 'Right', '-m', 'alt'], check=True)
    time.sleep(.25)
    moved = command('read', id=link)['note']['objects']
    assert moved[0]['x'] == redone['objects'][0]['x'] + 1, moved
    assert read()['objects'] == moved
    command('open', id=shared)
    click(1315, 246)  # Revoke
    assert not command('list', agent=True)['notes']
    command('read', id=shared, agent=True, allowed=False)
    saved = read()
    assert saved['objects'] == moved
    close(app)
    assert read() == saved
    command('read', id=shared, agent=True, allowed=False)
    app = launch()
    assert read() == saved and not command('list', agent=True)['notes']
    assert command('read', id=link)['note']['objects'] == moved
    close(app)
    print('Notes creation, review, undo, redo, linked edits, revocation and persistence passed.')


with subprocess.Popen([sys.executable, '-B', '/desktop/pointer.py'],
                      stdin=subprocess.PIPE, text=True) as pointer:
    wait_for(runtime/'pointer-ready', pointer)
    exercise()
