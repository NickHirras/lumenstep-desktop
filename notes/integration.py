# SPDX-License-Identifier: GPL-2.0-or-later
"""Review a real agent proposal in Notes. Run via bash notes/integration-test."""
import base64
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


def screenshot(name):
    time.sleep(.35)
    subprocess.run(['grim', '-g', '170,124 1260x800', '/out/' + name + '.png'], check=True)


def create(shared):
    before = command('list')['notes']
    command('capture', kind='quick', agent=True, allowed=False)
    command('capture', kind='image', png='not a picture', allowed=False)
    command('capture', kind='reference', uri='file://server/path', source='Files', title='Hidden', allowed=False)
    assert command('list')['notes'] == before
    command('capture', kind='quick', source='Quick Note')
    assert command('list')['notes'][0]['collections'] == ['Inbox']
    command('capture', kind='reference', source='Files', uri='file:///tmp/Plan%20A.pdf', title='Plan A')
    record = command('list')['notes'][0]
    assert record['title'] == 'Plan A' and 'uri' not in record
    note = command('read', id=record['id'])['note']
    assert note['objects'][0]['text'] == 'Plan A' and 'capture' not in note
    subprocess.run(['wl-copy'], input=b'Bring the sketchbook', check=True)
    command('capture', kind='clipboard', source='Clipboard')
    assert command('list')['notes'][0]['title'] == 'Bring the sketchbook'
    command('capture', kind='text', text='Review first draft', source='Editor')
    screenshot('inbox')
    command('capture', kind='image', source='Screen area',
            png=base64.b64encode(Path('/out/inbox.png').read_bytes()).decode())
    image = command('list')['notes'][0]
    assert image['collections'] == ['Inbox']
    item, = command('read', id=image['id'])['note']['objects']
    assert item['type'] == 'image' and 'png' not in item and item['w'] > 0
    click(912, 456)
    assert len(command('read', id=image['id'])['note']['objects']) == 2
    assert not command('list', agent=True)['notes']
    subprocess.run(['wtype', '-M', 'ctrl', '-k', 'i', '-m', 'ctrl'], check=True)
    screenshot('details')
    command('capture', kind='quick', allowed=False)
    subprocess.run(['wtype', '-k', 'Escape', '-s', '400', '-M', 'ctrl', '-k', 'a', '-m', 'ctrl',
                    '-s', '150', '-M', 'ctrl', '-k', 'r', '-m', 'ctrl'], check=True)
    time.sleep(.9)
    screenshot('words')
    command('capture', kind='quick', allowed=False)
    subprocess.run(['wtype', '-M', 'ctrl', '-k', 'a', '-m', 'ctrl', '-s', '120', 'Lookout',
                    '-s', '120', '-k', 'Return'], check=True)
    time.sleep(.4)
    assert [r['id'] for r in command('search', query='Lookout')['notes']] == [image['id']]
    assert not command('search', query='Lookout', agent=True)['notes']
    before = command('list')['notes']
    subprocess.run([sys.executable, '-B', '/notes/agent-test.py', shared, 'diagram'], check=True, timeout=20)
    assert command('list')['notes'] == before
    screenshot('preview')
    click(1368, 882)
    chart = command('list')['notes'][0]
    assert chart['title'] == 'Deposit Funds', chart
    items = command('read', id=chart['id'])['note']['objects']
    assert len(items) == 9 and not command('list', agent=True)['notes'], items
    nodes = {o['id'] for o in items if o['type'] != 'arrow'}
    arrows = [o for o in items if o['type'] == 'arrow']
    assert len(nodes) == 5 and len(arrows) == 4
    assert all(o['from'] in nodes and o['to'] in nodes for o in arrows)
    assert {'Yes', 'No'} <= {o.get('text') for o in arrows}
    click(1220, 886)
    # Undo reissues revisions, preserving note identity and access decisions.
    assert [n['id'] for n in command('list')['notes']] == [n['id'] for n in before]
    click(1295, 886)
    click(735, 401)
    screenshot('diagram')
    assert command('read', id=chart['id'])['note']['objects'] == items
    command('compose', agent=True, title='Tasks', objects=[dict(type='check', x=42, y=42, w=240, h=40, text='Test reversal')])
    click(1284, 882)
    assert command('list')['notes'][0]['id'] == chart['id']
    return chart['id']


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
    subprocess.run([sys.executable, '-B', '/notes/agent-test.py', shared, 'selection'], check=True, timeout=20)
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
    chart = create(shared)
    assert read()["objects"] == moved
    saved = read()
    close(app)
    assert len(command('read', id=chart)['note']['objects']) == 9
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
