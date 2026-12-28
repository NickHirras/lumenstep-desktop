# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive Notes on a rotating headless desktop. Use bash notes/panes-test."""
import json
import math
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import time

sys.path.insert(0, '/desktop')
import testenv
testenv.isolate(integration=True)

if os.getenv('LUMEN_NOTES_TEST') != '1' or not Path('/run/.containerenv').exists():
    raise SystemExit('Use only in the disposable Notes test container.')

import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi


def sample():
    """A page of pressure samples, annotated in the same coordinates as the ink."""
    path = Path('/tmp/notes-test/lumenstep/notes/library.sqlite3')
    path.parent.mkdir(parents=True)
    db = sqlite3.connect(path)
    for table in ('objects', 'library'):
        db.execute(f'CREATE TABLE {table} (id TEXT PRIMARY KEY, data BLOB NOT NULL)')
    notes = []

    def page(title, collection, caption):
        notes.append(dict(id=str(len(notes)), revision='1', title=title, collections=[collection],
                          paper='dots', shared=False, objects=[]))
        item('text', 44, 36, 500, 28, text=caption)

    def item(kind, x, y, w, h, **fields):
        objects = notes[-1]['objects']
        key = f'{len(notes)}-{len(objects)}'
        objects.append(key)
        data = dict(id=key, type=kind, x=x, y=y, w=w, h=h, **fields)
        db.execute('INSERT INTO objects VALUES(?,?)', (key, json.dumps(data).encode()))

    def pen(points, color, width):
        xs, ys = zip(*points)
        samples = [(x, y, .67 + .3 * math.sin(i * .69)) for i, (x, y) in enumerate(points)]
        item('ink', min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys),
             width=width, color=color, points=samples)

    page('North ridge', 'Field notes', 'Catch the light just above the tree line.')
    pen([(468 + 29 * math.cos(t / 8), 140 + 29 * math.sin(t / 8)) for t in range(53)], '#ed9022', 5)
    pen([(44, 260), (90, 228), (135, 173), (149, 181), (181, 150), (202, 169), (235, 209),
         (268, 191), (337, 106), (358, 129), (422, 203), (463, 185), (522, 235), (595, 267)], '#4263eb', 4)
    pen([(297, 158), (320, 150), (343, 164), (354, 151), (394, 178)], '#4263eb', 3)
    for row in range(4):
        pen([(44 + i * 7, 254 + 14 * row + 21 * math.sin(i / 12 + .57 * row)
              + 2 * math.sin(i * .95)) for i in range(80)], '#07988c', 3)
    item('text', 44, 354, 490, 28, text='Before sunrise', color='#4263eb')
    for index, task in enumerate(('Mark the west lookout', 'Pack a wide-angle lens', 'Sketch the valley in shadow')):
        item('check', 44, 404 + 45 * index, 480, 30, text=task, checked=index == 0)
    page('Footbridge', 'Field notes', 'Cross the creek near the old mill.')
    page('Trail map', 'Design', 'Try a quieter contour line.')
    page('Camera kit', 'Travel', 'Leave room for a spare battery.')
    db.execute('INSERT INTO library VALUES (?,?)', ('notes', json.dumps(notes).encode()))
    db.commit()
    db.close()


def controls():
    """Use the real window-relative rectangles, including virtual list rows."""
    result = {}

    def walk(node):
        if node is None:  # An old child can disappear during an AT-SPI traversal.
            return
        name = node.get_name()
        component = node.get_component_iface()
        if name and component:
            r = component.get_extents(Atspi.CoordType.WINDOW)
            result[name] = (r.x, r.y, r.width, r.height)
        for i in range(node.get_child_count()):
            walk(node.get_child_at_index(i))

    root = Atspi.get_desktop(0)
    for index in range(root.get_child_count()):
        app = root.get_child_at_index(index)
        if app and 'Notes' in app.get_name():
            walk(app)
    return result


def layout(nav, listing, paper, width):
    deadline = time.monotonic() + 5
    # A traversal can meet the old canvas and the newly revealed sidebar
    # in the same tree. Require two stable frames before using coordinates.
    previous = None
    while True:
        views = controls()
        canvas = views.get('Note canvas')
        if (views == previous and ('Library' in views) == nav and ('Search notes' in views) == listing
                and bool(canvas) == paper and (not paper or canvas[0] + canvas[2] == width)):
            print(f'Library {nav}, list {listing}, paper {canvas}')
            return views
        if time.monotonic() > deadline:
            raise AssertionError((nav, listing, paper, width, views))
        previous = views
        time.sleep(.08)


def point(event, delay=.08):
    print(event, file=pointer.stdin, flush=True)
    time.sleep(delay)


def move(x, y, delay=.08):
    # desktop/pointer.py normalizes events with a 1600 × 1000 reference.
    point(f'{round(x * 1600 / width)} {round(y * 1000 / height)}', delay)


def tap(views, label):
    x, y, w, h = views[label]
    move(left + x + w / 2, top + y + h / 2)
    point('down')
    point('up')


def drag(views, label, delta):
    x, y, w, h = views[label]
    edge, middle = left + x + w / 2, top + y + h / 2
    move(edge, middle)
    point('down')
    for step in range(1, 31):
        move(edge + delta * step / 30, middle, .012)
    point('up')


def shortcut(key):
    subprocess.run(['wtype', '-s', '100', '-M', 'ctrl', '-k', key, '-m', 'ctrl'], check=True)


def shot(name):
    if not left:
        move(width - 1, height - 1)
    time.sleep(.3)
    subprocess.run(['grim', f'/out/{name}.png'], check=True)


def size(w, h):
    global width, height
    subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', f'{w}x{h}'], check=True)
    width, height = w, h


def exercise():
    global left, top
    wide = layout(True, True, True, 1260)
    assert 'Pen stroke' in wide
    frame = wide['Note canvas']
    shot('wide')
    shortcut('b')
    hidden = layout(False, False, True, 1260)
    assert hidden['Note canvas'][2] == 1260
    shortcut('b')
    assert layout(True, True, True, 1260)['Note canvas'] == frame

    drag(wide, 'Resize navigation pane', -180)
    collapsed = layout(False, True, True, 1260)
    assert collapsed['Note canvas'][2] > frame[2]
    shortcut('b')
    wide = layout(True, True, True, 1260)
    assert wide['Note canvas'] == frame

    # A folded divider leaves a grip at the leading edge of the next pane.
    drag(wide, 'Resize navigation pane', -180)
    collapsed = layout(False, True, True, 1260)
    assert collapsed['Resize navigation pane'][0] == 0
    drag(collapsed, 'Resize navigation pane', 240)
    wide = layout(True, True, True, 1260)
    assert wide['Note canvas'][0] > frame[0]
    tap(wide, 'Hide Sidebar (Ctrl+B)')
    tap(layout(False, False, True, 1260), 'Show Sidebar (Ctrl+B)')
    wide = layout(True, True, True, 1260)
    drag(wide, 'Resize list pane', 50)
    chosen = layout(True, True, True, 1260)['Note canvas'][0]
    assert chosen > wide['Note canvas'][0], chosen
    tap(wide, 'Maximize')
    left, top = 0, 0
    assert layout(True, True, True, 1600)['Note canvas'][0] == chosen
    size(900, 1440)
    portrait = layout(False, False, True, 900)
    assert portrait['Note canvas'][2] == 900 and 'Pen stroke' in portrait
    original = portrait['Note canvas']
    tap(portrait, 'Note details')
    expanded = layout(False, False, True, 900)
    assert expanded['Note canvas'][1] > original[1] and 'Add to collection' in expanded
    tap(expanded, 'Note details')
    assert layout(False, False, True, 900)['Note canvas'] == original
    shortcut('0')
    shot('portrait')
    tap(portrait, 'Back to notes (Ctrl+B)')
    listing = layout(False, True, False, 900)
    tap(listing, next(k for k in listing if k.startswith('Footbridge,')))
    detail = layout(False, False, True, 900)
    assert 'Footbridge' in detail and detail['Note canvas'][2] == 900
    tap(detail, 'Back to notes (Ctrl+B)')
    listing = layout(False, True, False, 900)
    tap(listing, next(k for k in listing if k.startswith('North ridge,')))
    assert 'North ridge' in layout(False, False, True, 900)
    size(1440, 900)
    restored = layout(True, True, True, 1440)
    assert 'North ridge' in restored and restored['Note canvas'][0] == chosen
    shortcut('0')
    shot('landscape')

    # Portrait is temporary. A manual fold, like a chosen width, survives it.
    shortcut('b')
    layout(False, False, True, 1440)
    size(900, 1440)
    assert 'Back to notes (Ctrl+B)' in layout(False, False, True, 900)
    size(1440, 900)
    folded = layout(False, False, True, 1440)
    assert folded['Resize list pane'][0] == 0
    drag(folded, 'Resize list pane', 180)
    restored = layout(True, True, True, 1440)
    assert restored['Note canvas'][0] == chosen
    # Tiling also folds panes in landscape, without changing the chosen widths.
    size(810, 540)
    small = layout(False, True, True, 810)
    assert small['Note canvas'][2] >= 400
    size(650, 480)
    assert 'Back to notes (Ctrl+B)' in layout(False, False, True, 650)
    size(320, 480)
    tight = layout(False, False, True, 320)
    assert tight['Note canvas'][2] == 320 and 'More tools' in tight
    shot('compact')
    tap(tight, 'Back to notes (Ctrl+B)')
    compact_list = layout(False, True, False, 320)
    tap(compact_list, 'Collections')
    navigation = layout(True, False, False, 320)
    tap(navigation, next(k for k in navigation if k.startswith('Field notes')))
    compact_list = layout(False, True, False, 320)
    tap(compact_list, next(k for k in compact_list if k.startswith('North ridge,')))
    assert 'North ridge' in layout(False, False, True, 320)
    size(1440, 900)
    restored = layout(True, True, True, 1440)
    assert restored['Note canvas'][0] == chosen
    tap(restored, 'Close')


width, height = 1600, 1000
left, top = 170, 124  # Labwc centers the 1260 × 800 window below the reserved top edge.
sample()
with subprocess.Popen([sys.executable, '-B', '/desktop/pointer.py'],
                      stdin=subprocess.PIPE, text=True) as pointer:
    app = subprocess.Popen(['/usr/bin/lumen-notes'])
    try:
        exercise()
        assert app.wait(timeout=5) == 0
    except Exception:
        shot('failure')
        raise
