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

    if os.getenv('LUMEN_INK_TEST'):
        notes.append(dict(id='ink', revision='1', title='Field work', collections=['Field notes'],
                          paper='ruled', shared=False, objects=[]))
        # Hand-plotted pen samples, with a previously corrected private reading.
        letters = {
            'C': [(17, 3), (10, 0), (3, 6), (0, 18), (2, 25), (10, 27), (17, 22)],
            'a': [(14, 14), (9, 10), (2, 15), (1, 24), (4, 27), (10, 24), (16, 10), (12, 24), (15, 27)],
            'l': [(0, 21), (8, 12), (11, 2), (9, 0), (5, 6), (1, 24), (4, 27), (10, 23)],
            'B': [(0, 26), (6, 1), (0, 4), (15, 0), (19, 4), (14, 12), (5, 14), (18, 14),
                  (20, 20), (14, 26), (0, 26)],
            'o': [(13, 11), (6, 12), (0, 20), (2, 26), (9, 26), (15, 17), (12, 11), (7, 14)],
            'b': [(0, 25), (9, 0), (0, 22), (11, 11), (15, 14), (13, 21), (6, 26), (1, 23)],
            'F': [(2, 27), (8, 0), (0, 3), (20, 1), (7, 2), (5, 14), (15, 12)],
            'i': [(5, 10), (1, 26), (8, 24)],
            'e': [(0, 22), (12, 15), (10, 10), (4, 13), (0, 24), (5, 27), (15, 22)],
            'g': [(13, 14), (8, 10), (0, 19), (1, 26), (6, 25), (16, 11), (7, 38), (0, 41), (-3, 36), (16, 24)],
        }
        for row, label in enumerate(('Call Bob', 'File log')):
            x, y = 100, 85 + 72 * row
            for char in label:
                points = letters.get(char)
                if points:
                    pen([(x + 1.55*a, y + 1.55*b) for a, b in points], '#4263eb', 3)
                    if char == 'i':
                        pen([(x+10, y+5), (x+11, y+6)], '#4263eb', 3)
                x += 20 if char in 'il ' else 30
        notes[-1]['handwriting'] = [dict(ids=list(notes[-1]['objects']), text='Call Bob\nFile log')]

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
    if os.getenv('LUMEN_STUDIO_TEST'):
        source = Path('/tmp/Trail survey.txt')
        source.write_text('The south approach is closed for repairs.')
        notes[0].update(project=[dict(path=str(source), ids=['1-2'], baseline={'folder': False})],
                        layers=[dict(id='base', title='Landscape'), dict(id='marks', title='Field notes')],
                        activeLayer='marks')
        for key in notes[0]['objects'][8:]:
            obj = json.loads(db.execute('SELECT data FROM objects WHERE id=?', (key,)).fetchone()[0])
            obj['layer'] = 'marks'
            db.execute('UPDATE objects SET data=? WHERE id=?', (json.dumps(obj).encode(), key))
    if os.getenv('LUMEN_FOLIO_TEST'):
        import cairo
        document = cairo.PDFSurface('/tmp/Trail survey.pdf', 540, 720)
        ctx = cairo.Context(document)
        for index, title in enumerate(('Ridge approach', 'Creek crossing')):
            ctx.set_source_rgb(.1, .2, .34)
            ctx.set_font_size(15)
            ctx.move_to(32, 42)
            ctx.show_text(f'FIELD SURVEY     /     0{index + 1}')
            ctx.set_font_size(34)
            ctx.move_to(32, 96)
            ctx.show_text(title)
            ctx.set_source_rgb(.9, .96, .94)
            ctx.rectangle(32, 132, 476, 238)
            ctx.fill()
            for line in range(15):
                ctx.set_source_rgb(.08, .45, .39)
                ctx.set_line_width(1.5)
                ctx.move_to(32, 258 + line * 7)
                ctx.curve_to(190, 228, 227, 56 + line * 19, 508, 188 + line * 11)
                ctx.stroke()
            ctx.set_source_rgb(.1, .2, .34)
            ctx.set_font_size(18)
            for row, label in enumerate(('Route observations', 'Check the switchback above the water.', 'Leave room for the approach sketch.')):
                ctx.move_to(32, 414 + row * 41)
                ctx.show_text(label)
            document.show_page()
        document.finish()
        notes[-1]['capture'] = dict(source='Files', uri=Path('/tmp/Trail survey.pdf').as_uri(), time=1000)
    page('Footbridge', 'Field notes', 'Cross the creek near the old mill.')
    page('Trail planner', 'Design', 'Check the packing list before sharing a trip.')
    page('Camera kit', 'Travel', 'Leave room for a spare battery.')
    item('text', 44, 84, 500, 28, text='Pack for [[Spring walk]] #outdoors')
    page('Spring walk', 'Travel/Walks', 'Meet at the trailhead before sunrise. #outdoors')
    item('text', 44, 84, 500, 28, text='[[Footbridge]]  ·  [[Trail planner]]')
    item('check', 44, 136, 500, 30, text='Print the route map', checked=False)
    page('Packing list', 'Travel', 'Bring a tripod for sunrise. #outdoors')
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
    region = ['-g', '170,112 1260x800'] if os.getenv('LUMEN_INK_TEST') or os.getenv('LUMEN_STUDIO_TEST') else []
    subprocess.run(['grim', *region, f'/out/{name}.png'], check=True)


def size(w, h):
    global width, height
    subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', f'{w}x{h}'], check=True)
    width, height = w, h


def drawing_tools():
    def press(label):
        deadline = time.monotonic() + 3
        while True:
            views = controls()
            key = next((k for k in views if k == label or k.startswith(label + ',') or
                        k.startswith(label + ' ·')), None)
            if key:
                tap(views, key)
                time.sleep(.18)
                return
            if time.monotonic() > deadline:
                raise AssertionError((label, views))
            time.sleep(.08)

    def key(name):
        subprocess.run(['wtype', '-k', name], check=True)
        time.sleep(.18)

    press('Ink color')
    key('Right')
    key('Return')
    press('Ocean')
    press('Broad')
    press('Smoothing')
    key('End')
    key('Return')
    assert 'Smoothing · Steady' in controls()
    shot('ink')
    key('Escape')
    assert any(k.startswith('Fountain Pen · Broad · Ocean') for k in controls())
    press('All Notes')
    press('Trail planner')
    press('Shapes')
    press('Phone')
    assert 'Trip checklist' in controls()
    press('Shapes')
    press('Flowchart')
    parts = controls()
    assert 'Elbow connector' in parts and 'Ready?' in parts and 'Selection actions' in parts
    assert parts['Ready?'][0] > parts['Trip checklist'][0]
    press('Selection actions')
    press('Zoom to Selection')
    zoomed = controls()['Ready?']
    assert zoomed[2] > parts['Ready?'][2]
    press('North ridge')
    press('Trail planner')
    assert controls()['Ready?'] == zoomed
    shortcut('0')
    key('Escape')
    shot('wireframes')
    shortcut('z')
    time.sleep(.25)
    remaining = controls()
    assert 'Ready?' not in remaining and 'Trip checklist' in remaining, remaining
    print('Ink chooser, wireframes, selection zoom, per-note viewport and one-step Undo passed')


def studio():
    def wait(name):
        for _ in range(45):
            views = controls()
            if name in views:
                return views
            time.sleep(.1)
        raise AssertionError((name, list(views)))

    def press(name):
        tap(wait(name), name)
        time.sleep(.4)

    def key(value):
        subprocess.run(['wtype', '-k', value], check=True)
        time.sleep(.4)

    layout(True, True, True, 1260)
    wait('Sources changed')
    shot('notebook')
    press('Sources changed')
    wait('Show Affected Items')
    shot('sources')
    press('Show Affected Items')
    subprocess.run(['wtype', '-M', 'ctrl', '-M', 'shift', '-k', 'l', '-m', 'shift', '-m', 'ctrl'], check=True)
    wait('Apply')
    shot('layers')
    # Change a real value so the test can recover the previous artwork.
    views = controls()
    tap(views, 'Opacity (%)')
    shortcut('a')
    subprocess.run(['wtype', '65'], check=True)
    press('Apply')
    wait('Sources changed')
    shortcut('p')
    wait('Exit presentation')
    shot('present')
    key('Right')
    key('Escape')
    wait('Sources changed')
    shortcut('h')
    wait('Recover Copy')
    time.sleep(.55)
    shot('versions')
    press('Recover Copy')
    assert any(name.startswith('Recovered — North ridge') for name in controls()), list(controls())
    press('Close')


def verify_studio():
    with sqlite3.connect('file:/tmp/notes-test/lumenstep/notes/library.sqlite3?mode=ro', uri=True) as db:
        library = json.loads(db.execute('SELECT data FROM library WHERE id=?', ('notes',)).fetchone()[0])
    original = next(n for n in library if n['title'] == 'North ridge')
    copy = next(n for n in library if n['title'] == 'Recovered — North ridge')
    assert original['layers'][1]['opacity'] == .65 and original['project']
    assert copy['layers'][1].get('opacity', 1) == 1 and 'project' not in copy and not copy['shared']
    assert not set(copy['objects']).intersection(original['objects'])
    print('Source changes, affected ink, layers, presenting and private recovery passed.')


def intelligence():
    import base64

    def command(action, allowed=True, **fields):
        result = subprocess.run(['/usr/bin/lumen-notes', '--json'], text=True, capture_output=True,
                                input=json.dumps(dict(action=action, agent=True, **fields)), timeout=9)
        reply = json.loads(result.stdout)
        assert reply['ok'] == allowed, (action, reply)
        return reply

    def wait(label):
        for _ in range(45):
            views = controls()
            if label in views:
                return views
            time.sleep(.1)
        raise AssertionError((label, views))

    def press(label):
        tap(wait(label), label)
        time.sleep(.3)

    layout(True, True, True, 1260)
    shortcut('a')
    shortcut('6')
    shot('wheel')
    assert 'Ask Assistant' in controls(), controls()
    subprocess.run(['wtype', '-k', 'Escape'], check=True)
    shortcut('u')
    wait('Open Assistant')
    shortcut('a')
    subprocess.run(['wtype', 'Which task should I start first?'], check=True)
    shot('question')
    subprocess.run(['wtype', '-k', 'Escape'], check=True)
    shortcut('9')
    wait('Preview')
    shortcut('a')
    subprocess.run(['wtype', 'Call Bob', '-k', 'Return', '[x] File log'], check=True)
    shot('reading')
    shortcut('Return')
    wait('Accept proposal')
    shot('checklist')
    command('selection', allowed=False)
    press('Accept proposal')
    assert {'Unchecked, Call Bob', 'Checked, File log'} <= controls().keys(), controls()
    shortcut('z')
    time.sleep(.3)
    assert 'Unchecked, Call Bob' not in controls() and 'Pen stroke' in controls()
    subprocess.run([sys.executable, '-B', '/notes/agent-test.py', 'private', 'diagram'], check=True)
    press('Accept proposal')
    command('selection', allowed=False)
    press(next(k for k in controls() if k.startswith('Allow Agent Access')))
    picked = command('selection')
    target = dict(id=picked['id'], revision=picked['revision'])
    image = base64.b64decode(command('render', **target)['png'], validate=True)
    assert image.startswith(bytes.fromhex('89504e470d0a1a0a'))
    graph = command('inspect', id=picked['id'])
    assert len(graph['nodes']) == 5 and len(graph['edges']) == 4
    nodes = {o['text']: o['id'] for o in graph['nodes']}
    updates = [dict(id=nodes['Amount valid?'], text='Bank confirmed?'),
               dict(id=nodes['Decline deposit'], text='Retry payment')]
    command('patch', updates=updates, **target)
    assert command('read', id=picked['id'])['note']['revision'] == picked['revision']
    shortcut('y')
    wait('Preview Changes')
    shot('changes')
    views = controls()
    press(next(k for k in views if 'Retry payment' in k))
    press('Preview Changes')
    shot('patch')
    press('Accept proposal')
    accepted = command('read', id=picked['id'])['note']
    labels = {o.get('text') for o in accepted['objects']}
    assert 'Bank confirmed?' in labels and 'Decline deposit' in labels and 'Retry payment' not in labels
    command('patch', allowed=False, updates=updates, **target)
    shortcut('z')
    time.sleep(.35)
    restored = command('read', id=picked['id'])['note']
    assert 'Amount valid?' in {o.get('text') for o in restored['objects']}
    command('review', id=picked['id'], revision=restored['revision'],
            findings=[dict(target=nodes['Amount valid?'], text='A timeout may leave a deposit pending.',
                           action='Check the transaction status before retrying.')])
    wait('Accept proposal')
    shot('finding')
    press('Dismiss proposal')
    assert command('read', id=picked['id'])['note']['revision'] == restored['revision']
    command('table', title='Deposit cases', columns=['State', 'Next step'],
            rows=[['Confirmed', 'Post credit'], ['Pending', 'Check status'], ['Declined', 'Send notice']])
    wait('Accept proposal')
    shot('table')
    press('Dismiss proposal')
    command('wireframe', title='Deposit form', controls=[dict(kind=k, label=v) for k, v in [
        ('heading', 'Deposit funds'), ('field', 'Account'), ('field', 'Amount'),
        ('check', 'Email me a receipt'), ('button', 'Review deposit')]])
    wait('Accept proposal')
    shot('wireframe')
    press('Dismiss proposal')
    press('Close')
    print('Ink, private selection, diagram inspection, region PNG, selective patch, undo and review passed.')


def verify_notebook(original):
    assert Path('/tmp/Trail survey.pdf').read_bytes() == original
    with sqlite3.connect('file:/tmp/notes-test/lumenstep/notes/library.sqlite3?mode=ro', uri=True) as db:
        manifest = json.loads(db.execute('SELECT data FROM library').fetchone()[0])
        objects = {key: json.loads(data) for key, data in db.execute('SELECT id,data FROM objects')}
    book, = [note for note in manifest if note.get('document') == 'pdf']
    assert book['pages'] == 2 and not book['shared']
    first, second, mark = [objects[key] for key in book['objects']]
    assert first['locked'] and second['locked'] and first['page'] == 1 and second['page'] == 2
    assert mark['type'] == 'ink' and not mark.get('locked')
    card, = [o for o in objects.values() if o['type'] == 'reference']
    assert card['target'] == book['id'] and card['ids'] == [first['id']]
    assert card['crop'] and 'png' not in card
    print('Unmodified original, two private page images, independent ink and linked crop saved.')


def notebook():
    global left, top
    tap(layout(True, True, True, 1260), 'Maximize')
    left, top = 0, 0
    layout(True, True, True, 1600)
    size(1440, 900)
    layout(True, True, True, 1440)
    shortcut('7')
    time.sleep(1)
    views = controls()
    assert 'Trail survey' in views, views
    x, y, w, h = views['Note canvas']
    move(x+w/2-130, y+h*.7)
    point('down')
    for i in range(45):
        move(x+w/2-130+5*i, y+h*.7+math.sin(i*.26)*10, .012)
    point('up')
    shot('document')
    assert 'Pen stroke' in controls()
    shortcut('4')
    shot('original')
    assert 'Pen stroke' not in controls()
    shortcut('4')
    shortcut('bracketright')
    shot('second')
    assert 'Pen stroke' in controls()
    shortcut('n')
    time.sleep(.4)
    shortcut('j')
    subprocess.run(['wtype', '-s', '350', '-d', '25', 'Trail survey', '-s', '200', '-k', 'Return'], check=True)
    shot('reference')
    views = controls()
    assert 'Library' not in views and 'Search notes' not in views, views
    tap(views, 'Crop a page image')
    # Select the topographic illustration within the fitted first sheet.
    x, y, w, h = views['Reference, read only']
    move(x+w*.19, y+h*.275)
    point('down')
    for i in range(1, 25):
        move(x+w*(.19+.62*i/24), y+h*(.275+.25*i/24), .016)
    point('up')
    tap(controls(), 'Add Excerpt')
    shot('excerpt')
    assert 'Live excerpt, Trail survey' in controls(), controls()
    size(900, 1440)
    shot('drawer')
    portrait = controls()
    assert portrait['Note canvas'][1] > portrait['Reference, read only'][1], portrait
    tap(portrait, 'Hide Reference')
    shot('folded')
    assert 'Show Reference' in controls() and 'Reference, read only' not in controls()
    tap(controls(), 'Close Reference')
    size(1440, 900)
    layout(True, True, True, 1440)
    shortcut('n')
    time.sleep(.35)
    shortcut('5')
    time.sleep(.25)
    tap(controls(), 'Next writing line')
    move(622, 760)
    point('down')
    for i in range(110):
        move(622 + 5*i + 20*math.sin(.3*i), 752 - 31*math.cos(.3*i), .008)
    point('up')
    assert 'Pen stroke' in controls()
    shot('writing')
    tap(controls(), 'Close writing zoom')
    shortcut('6')
    shot('wheel')
    assert 'Close writing zoom' not in controls()
    subprocess.run(['wtype', '-k', 'Escape'], check=True)
    time.sleep(.3)
    tap(controls(), 'Close')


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

    def navigate(direction):
        subprocess.run(['wtype', '-M', 'alt', '-k', direction, '-m', 'alt'], check=True)

    tap(tight, 'Back to notes (Ctrl+B)')
    layout(False, True, False, 320)
    shot('navigation-list')
    navigate('Left')
    layout(True, False, False, 320)
    shot('navigation-collections')
    navigate('Right')
    layout(False, True, False, 320)
    navigate('Right')
    assert 'North ridge' in layout(False, False, True, 320)
    shot('navigation-return')
    navigate('Left')
    navigate('Left')
    navigation = layout(True, False, False, 320)
    tap(navigation, next(k for k in navigation if k.startswith('Field notes')))
    navigate('Right')
    compact_list = layout(False, True, False, 320)
    tap(compact_list, next(k for k in compact_list if k.startswith('North ridge,')))
    assert 'North ridge' in layout(False, False, True, 320)
    size(1440, 900)
    restored = layout(True, True, True, 1440)
    assert restored['Note canvas'][0] == chosen
    # Returning from the narrow window should already have recalculated
    # Fit with the new palette position. A second Fit must be a no-op.
    caption = 'Catch the light just above the tree line.'
    shortcut('0')
    refitted = layout(True, True, True, 1440)
    assert restored[caption] == refitted[caption], (restored[caption], refitted[caption])
    assert refitted[caption][2] > 400
    drawing_tools()
    subprocess.run([sys.executable, '-B', '/notes/agent-test.py', 'private', 'diagram'], check=True, timeout=20)
    size(900, 1440)
    review = layout(False, False, True, 900)
    assert 'Accept proposal' in review and 'Amount valid?' in review and 'More tools' not in review, review
    shot('diagram-review')
    tap(review, 'Accept proposal')
    time.sleep(.3)
    subprocess.run(['wtype', '-k', 'Escape'], check=True)
    shortcut('0')
    chart = layout(False, False, True, 900)
    assert 'Amount valid?' in chart and 'Accept proposal' not in chart
    shot('diagram-portrait')
    size(1440, 900)
    restored = layout(True, True, True, 1440)
    assert restored['Note canvas'][0] == chosen and 'Credit account' in restored
    tap(restored, next(k for k in restored if k.startswith('North ridge,')))
    time.sleep(.3)
    tap(controls(), 'Select')
    shortcut('a')
    time.sleep(.2)
    assert 'Selection actions' in controls(), controls()
    shortcut('e')
    time.sleep(.3)
    assert 'Place' in controls(), controls()
    subprocess.run(['wtype', '-s', '125', '-d', '22', 'Spring walk'], check=True)
    time.sleep(.25)
    assert 'Spring walk · Travel/Walks' in controls(), controls()
    subprocess.run(['wtype', '-k', 'Return'], check=True)
    time.sleep(.4)
    shortcut('0')
    subprocess.run(['wtype', '-k', 'Escape'], check=True)
    dashboard = layout(True, True, True, 1440)
    card = 'Live excerpt, North ridge'
    assert card in dashboard and 'Spring walk' in dashboard, dashboard
    shot('dashboard')
    links = '[[Footbridge]]  ·  [[Trail planner]]'
    x, y, w, h = dashboard[links]
    move(x + w * .12, y + h * .35)
    point('down')
    point('up')
    time.sleep(.25)
    assert 'Footbridge' in controls(), controls()
    subprocess.run(['wtype', '-M', 'alt', '-k', 'Left', '-m', 'alt'], check=True)
    time.sleep(.3)
    assert card in controls(), controls()
    # The restored selection keeps its normal nudge keys until it is cleared.
    subprocess.run(['wtype', '-k', 'Escape', '-M', 'alt', '-k', 'Right', '-m', 'alt'], check=True)
    time.sleep(.3)
    assert 'Footbridge' in controls(), controls()
    shot('link-forward')
    shortcut('bracketleft')
    time.sleep(.3)
    tap(controls(), card)
    time.sleep(.3)
    source = controls()
    x, y, w, h = source['Unchecked, Pack a wide-angle lens']
    move(x + h / 3, y + h / 2)
    point('down')
    point('up')
    time.sleep(.2)
    assert 'Checked, Pack a wide-angle lens' in controls(), controls()
    shortcut('bracketleft')
    time.sleep(.3)
    assert card in controls(), controls()
    shortcut('g')
    time.sleep(.4)
    graph = controls()
    assert 'Place Link…' in graph and 'Connections for Spring walk' in graph, graph
    assert any(label.startswith('Backlinks, Camera kit,') for label in graph), graph
    assert 'Outgoing links, North ridge, Live excerpt' in graph, graph
    assert any(label.startswith('Related notes, Packing list,') for label in graph), graph
    shot('connections')
    size(900, 1440)
    time.sleep(.4)
    shot('connections-portrait')
    subprocess.run(['wtype', '-k', 'Escape'], check=True)
    dashboard = layout(False, False, True, 900)
    assert card in dashboard, dashboard
    shot('dashboard-portrait')
    tap(dashboard, 'Connections')
    time.sleep(.3)
    tap(controls(), 'Place Link…')
    time.sleep(.35)
    subprocess.run(['wtype', '-s', '120', 'Weather log', '-s', '160', '-k', 'Return'], check=True)
    time.sleep(.4)
    dashboard = layout(False, False, True, 900)
    assert 'Linked note, Weather log' in dashboard, dashboard
    shortcut('z')
    time.sleep(.3)
    assert 'Linked note, Weather log' not in controls() and card in controls(), controls()
    print('Live excerpt, original edit, wiki link, return, Connections, new note link and undo passed')
    size(1440, 900)
    dashboard = layout(True, True, True, 1440)
    # Placing a card and undoing it must leave Fit active after rotation.
    assert sum(dashboard[card][1::2]) < dashboard['Note tools'][1], dashboard
    tap(dashboard, 'Travel, 3')
    time.sleep(.25)
    shortcut('f')
    subprocess.run(['wtype', '-s', '120', 'is:open'], check=True)
    time.sleep(.25)
    tap(controls(), 'Search options')
    time.sleep(.25)
    tap(controls(), 'Save Search')
    time.sleep(.25)
    saved = controls()
    assert 'Travel · is:open, 1' in saved, saved
    assert any(k.startswith('Spring walk,') for k in saved), saved
    shot('smart-collection')
    tap(saved, 'Close')


width, height = 1600, 1000
left, top = 170, 124  # Labwc centers the 1260 × 800 window below the reserved top edge.
sample()
with subprocess.Popen([sys.executable, '-B', '/desktop/pointer.py'],
                      stdin=subprocess.PIPE, text=True) as pointer:
    app = subprocess.Popen(['/usr/bin/lumen-notes'])
    try:
        if os.getenv('LUMEN_STUDIO_TEST'):
            studio()
        elif os.getenv('LUMEN_INK_TEST'):
            intelligence()
        elif os.getenv('LUMEN_FOLIO_TEST'):
            original = Path('/tmp/Trail survey.pdf').read_bytes()
            notebook()
        else:
            exercise()
        assert app.wait(timeout=5) == 0
        if os.getenv('LUMEN_STUDIO_TEST'):
            verify_studio()
        if os.getenv('LUMEN_FOLIO_TEST'):
            verify_notebook(original)
    except Exception:
        shot('failure')
        raise
