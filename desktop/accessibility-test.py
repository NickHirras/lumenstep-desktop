# SPDX-License-Identifier: GPL-2.0-or-later
"""Real AT-SPI clients, private disposable data. Run via desktop/accessibility-test."""
import os
from pathlib import Path
import re
import subprocess
import time

import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi, GLib

Atspi.init()
desktop = Atspi.get_desktop(0)
events = []
Text = Atspi.Text
State = Atspi.StateType
Role = Atspi.Role
runtime = Path(os.environ['XDG_RUNTIME_DIR'])


def event_received(event, *_):
    events.append((event.type, event.source, event.detail1, event.any_data))


listener = Atspi.EventListener.new(event_received)
for kind in ('object:state-changed:focused', 'object:text-changed', 'object:text-caret-moved',
             'object:text-selection-changed', 'object:selection-changed', 'object:active-descendant-changed',
             'object:visible-data-changed', 'window:activate'):
    assert listener.register(kind)


def wait_for(check):
    end = time.monotonic() + 5
    while time.monotonic() < end:
        while GLib.MainContext.default().iteration(False):
            pass
        try:
            value = check()
        except GLib.GError as error:
            # A menu or window went away while it was being read. Look again.
            if 'does not exist' not in error.message:
                raise
            value = None
        if value:
            return value
        time.sleep(.03)
    raise AssertionError(f'AT-SPI timeout at line {check.__code__.co_firstlineno}, events {events[-5:]}')


def children(node):
    for index in range(node.get_child_count()):
        item = node.get_child_at_index(index)
        if item:
            yield item


def tree(node):
    yield node
    for child in children(node):
        yield from tree(child)


def find(node, *, name=None, role=None):
    return next((o for o in tree(node) if (role is None or o.get_role() == role)
                 and (name is None or o.get_name() == name)), None)


def application(name):
    return next((app for app in children(desktop) if app.get_name() == name), None)


def launch(executable, name, *args):
    subprocess.Popen([f'build/{executable}', '-GSBackend', 'libgnustep-wayland',
                      '-GSTheme', str(Path('build/Lumen.theme').resolve()), '-GSSuppressAppIcon', 'YES', *args])
    app = wait_for(lambda: application(name))
    frame = wait_for(lambda: find(app, role=Role.FRAME))
    assert app.get_role() == Role.APPLICATION and frame.get_parent() == app
    wait_for(lambda: has(frame, State.ACTIVE))
    return frame


def has(node, state):
    return node.get_state_set().contains(state)


def keys(*args):
    subprocess.run(['wtype', '-s', '120', *args], check=True)


def capture(name):
    subprocess.run(['grim', str(runtime / (name + '.png'))], check=True)


def observed(kind, node):
    return any(t.startswith(kind) and source == node for t, source, *_ in events)


def shell_search():
    """Exercise the real AppKit layer, AT-SPI bridge and Wayland keyboard."""
    import json
    import socket

    parent, child = socket.socketpair()
    with parent, child:
        shell = subprocess.Popen(['build/LumenShell.app/LumenShell', '-GSBackend', 'libgnustep-wayland',
                                  '-GSTheme', str(Path('build/Lumen.theme').resolve()),
                                  '-GSSuppressAppIcon', 'YES'], stdin=child)
        child.close()
        parent.settimeout(5)
        stream = parent.makefile()

        def receive(kind):
            for line in stream:
                message = json.loads(line)
                if message['kind'] == kind:
                    return message
            raise AssertionError(f'Shell exited while waiting for {kind}')

        def send(kind, **args):
            parent.sendall((json.dumps(dict(kind=kind, **args)) + '\n').encode())

        try:
            output = receive('size')['output']
            icon = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
            send('panel', colors=dict(panel=[0.1, 0.15, 0.25, 1], panel_fg=[1, 1, 1, 1]),
                 clock='12:00', shortClock='12:00', items=[],
                 indicators=[dict(key='sound', title='Media controls', image=icon)])
            app = wait_for(lambda: application('LumenShell'))
            sound = wait_for(lambda: find(app, name='Media controls'))
            assert Atspi.Action.do_action(sound, 0)
            assert receive('panelIndicator')['key'] == 'sound'

            def results(sequence, names):
                send('launcherResults', output=output, show=sequence == 0, sequence=sequence,
                     groups=['Applications'], total=len(names),
                     rows=[dict(key=name, title=name, image=icon) for name in names])

            results(0, ['Calendar', 'Café'])
            grid = wait_for(lambda: find(app, name='All Apps'))
            wait_for(lambda: grid.get_child_count() == 2)
            keys('-k', 'Right')
            wait_for(lambda: has(grid.get_child_at_index(1), State.FOCUSED))
            # GNUstep may display question marks even when the query is intact.
            # With the same empty grid, only the rendered query should differ.
            def search_frame(text):
                keys(text, '-s', '100')
                for end in range(1, len(text) + 1):
                    assert receive('launcherQuery')['query'] == text[:end]
                wait_for(lambda: grid.get_child_count() == 0)
                # Search text in the default 1280x720 headless output.
                frame = subprocess.check_output(['grim', '-g', '350,120 90x35', '-t', 'ppm', '-'])
                keys('-M', 'ctrl', '-k', 'u', '-m', 'ctrl')
                assert receive('launcherQuery')['query'] == ''
                return frame

            assert search_frame('你好') != search_frame('??'), 'Missing Chinese search glyphs'
            keys("-k", "dead_acute", "-k", "Escape", "-k", "dead_acute", "-k", "e")
            change = receive('launcherQuery')
            assert change['query'] == 'é', change
            wait_for(lambda: grid.get_child_count() == 0)
            results(change['sequence'], ['Café'])
            wait_for(lambda: grid.get_description() == 'é, 1 result')
            result = wait_for(lambda: find(grid, name='Café'))
            wait_for(lambda: has(result, State.FOCUSED))
            # Opening it closes the search. Orca has to have read it by then.
            wait_for(lambda: re.search('Locus of focus is .*Café', Path('/tmp/orca-debug').read_text(errors='replace')))
            assert Atspi.Action.do_action(result, 0)
            assert receive('launcherOpen')['key'] == 'Café'
        finally:
            stream.close()
            parent.close()
            shell.wait(timeout=5)


wait_for(lambda: application('orca'))
shell_search()
calculator = launch('calculator/LumenCalculator.app/LumenCalculator', 'Calculator')
expression = wait_for(lambda: find(calculator, name='Expression'))
seven = find(calculator, name='7')
assert seven.get_parent().get_parent() == calculator
assert Atspi.Action.get_localized_name(seven, 0) == 'press'
assert Atspi.Action.do_action(seven, 0)
wait_for(lambda: Text.get_text(expression, 0, -1) == '7')
memory = find(calculator, name='Recall memory')
assert not has(memory, State.ENABLED)
# libatk-bridge acknowledges DoAction before dispatch. Check the actual result.
Atspi.Action.do_action(memory, 0)
assert Text.get_text(expression, 0, -1) == '7'
keys('-k', 'Tab')
standard = find(calculator, name='Standard (Ctrl+1)')
wait_for(lambda: has(standard, State.FOCUSED) and observed('object:state-changed:focused', standard))
assert has(standard, State.SELECTED)
time.sleep(.2)  # Let Orca process the event before moving focus again.
capture('calculator')
assert Atspi.Component.grab_focus(seven)
wait_for(lambda: has(seven, State.FOCUSED) and not has(standard, State.FOCUSED))
print('Calculator hierarchy, press, disabled command, selected state and Tab focus passed')

sample = runtime / 'Sample.txt'
content = 'A😀B café\nNext line'
sample.write_text(content)
editor = launch('editor/LumenEditor.app/LumenEditor', 'Editor', str(sample))
wait_for(lambda: not has(calculator, State.ACTIVE) and not has(seven, State.FOCUSED))
document = wait_for(lambda: find(editor, role=Role.TEXT))
assert has(document, State.FOCUSED) and has(document, State.EDITABLE)
assert document.get_name() == sample.name
assert Text.get_text(document, 0, -1) == content and Text.get_character_count(document) == len(content)
assert Text.get_text(document, 1, 3) == '😀B'
assert Text.set_caret_offset(document, 3)
wait_for(lambda: Text.get_caret_offset(document) == 3)
keys('-M', 'shift', '-k', 'Left', '-m', 'shift')
wait_for(lambda: Text.get_n_selections(document) == 1)
selection = Text.get_selection(document, 0)
assert (selection.start_offset, selection.end_offset) == (2, 3)
wait_for(lambda: observed('object:text-selection-changed', document))
assert Text.set_selection(document, 0, 1, 3)
keys('x')
wait_for(lambda: Text.get_text(document, 0, -1) == 'Ax café\nNext line')
wait_for(lambda: observed('object:text-changed:insert', document) and observed('object:text-caret-moved', document))
button = wait_for(lambda: find(editor, name='Find…'))
assert Atspi.Action.do_action(button, 0)
field = wait_for(lambda: next((o for o in tree(editor) if o.get_role() == Role.ENTRY and has(o, State.FOCUSED)), None))
assert not has(document, State.FOCUSED)
assert field.get_name() == 'Find in document'
toggle = wait_for(lambda: find(editor, name='Toggle Replace') or find(editor, name='Show Replace (Ctrl+H)'))
assert Atspi.Action.do_action(toggle, 0)
replacement = wait_for(lambda: find(editor, name='Replace with'))
wait_for(lambda: has(replacement, State.FOCUSED))
assert has(toggle, State.SELECTED)
capture('editor')
keys('-k', 'Escape')
wait_for(lambda: has(document, State.FOCUSED) and not find(editor, role=Role.ENTRY))
keys('-M', 'ctrl', '-k', 'w', '-m', 'ctrl')
sheet = wait_for(lambda: find(editor, role=Role.DIALOG))
cancel = wait_for(lambda: find(sheet, name='Cancel'))
assert has(cancel, State.FOCUSED) and find(sheet, name='Save') and find(sheet, name='Discard Changes')
assert not find(editor, name='Find…')
assert Atspi.Action.do_action(cancel, 0)
wait_for(lambda: not find(editor, role=Role.DIALOG) and find(editor, role=Role.TEXT))
assert Text.get_text(find(editor, role=Role.TEXT), 0, -1) == 'Ax café\nNext line'
print('Editor focus, Unicode, selection, editing, Find, Replace and review isolation passed')

keys('-M', 'ctrl', '-k', 's', '-m', 'ctrl')
wait_for(lambda: sample.read_text() == 'Ax café\nNext line')
keys('-M', 'ctrl', '-M', 'shift', '-k', 'h', '-m', 'shift', '-m', 'ctrl')
restore = wait_for(lambda: find(editor, name='Restore This Version'))
panes = wait_for(lambda: [o for o in tree(editor) if o.get_role() == Role.TEXT])
assert len(panes) == 2 and all(not has(pane, State.EDITABLE) for pane in panes)
assert {Text.get_text(pane, 0, -1) for pane in panes} == {content, sample.read_text()}
assert not find(editor, name='Find…')
capture('versions')
assert Atspi.Action.do_action(restore, 0)
wait_for(lambda: not find(editor, name='Restore This Version'))
document = wait_for(lambda: find(editor, role=Role.TEXT))
wait_for(lambda: has(document, State.FOCUSED) and Text.get_text(document, 0, -1) == content)
assert sample.read_text() == 'Ax café\nNext line'
print('Read-only comparison, accessible restore, focus return and unchanged disk passed')

fixture = launch('SecureFixture', 'SecureFixture')
password = wait_for(lambda: find(fixture, role=Role.PASSWORD_TEXT))
assert has(password, State.FOCUSED)
events.clear()
keys('sensitive')
wait_for(lambda: fixture.get_name() == 'Input received')
time.sleep(.1)
while GLib.MainContext.default().iteration(False):
    pass
for item in tree(fixture):
    assert 'Text' not in item.get_interfaces()
    assert 'private-fixture' not in str((item.get_name(), item.get_description()))
assert not any(t.startswith('object:text') for t, *_ in events)
print('Password and field editor expose no text, lengths or text events')

keys('-k', 'Return')
collection = wait_for(lambda: find(fixture, name='Samples', role=Role.LIST_BOX))
progress = wait_for(lambda: find(fixture, name='Copy files', role=Role.PROGRESS_BAR))
assert progress.get_description() == '2 of 5 complete'
assert 'Selection' in collection.get_interfaces()
assert [o.get_name() for o in children(collection)] == ['Sample A', 'Sample B', 'Sample C', 'Sample D']
assert collection.get_child_count() == 4
a, b, c, d = children(collection)
wait_for(lambda: has(a, State.FOCUSED))
assert has(a, State.SELECTED) and has(collection, State.MULTISELECTABLE)
assert b.get_role() == Role.LIST_ITEM and b.get_parent() == collection
assert not has(d, State.SHOWING) and Atspi.Action.get_n_actions(d) == 0
keys('-k', 'Down')
wait_for(lambda: has(b, State.FOCUSED))
time.sleep(.3)
select = Atspi.Selection
assert observed('object:active-descendant-changed', collection)
assert not has(b, State.SELECTED) and has(a, State.SELECTED)
events.clear()
assert select.select_child(collection, 2)
wait_for(lambda: has(c, State.SELECTED) and observed('object:selection-changed', collection))
assert select.get_n_selected_children(collection) == 2
assert select.get_selected_child(collection, 1) == c
assert select.deselect_selected_child(collection, 0)
wait_for(lambda: not has(a, State.SELECTED) and select.is_child_selected(collection, 2))
assert select.select_all(collection)
wait_for(lambda: select.get_n_selected_children(collection) == 4)
assert select.clear_selection(collection)
wait_for(lambda: not select.get_n_selected_children(collection))
assert select.select_child(collection, 1)
wait_for(lambda: has(b, State.SELECTED))
assert Atspi.Action.get_localized_name(b, 0) == 'activate'
Atspi.Action.do_action(d, 0)
keys('-k', 'd')
wait_for(lambda: not has(b, State.ENABLED))
assert Atspi.Action.get_n_actions(b) == 0 and not select.clear_selection(collection)
Atspi.Action.do_action(b, 0)
keys('-k', 'd')
wait_for(lambda: has(b, State.ENABLED))
assert fixture.get_name() == 'Collections'
assert Atspi.Component.grab_focus(d)
wait_for(lambda: has(d, State.SHOWING) and has(d, State.FOCUSED))
assert has(b, State.SELECTED)
events.clear()
keys('-k', 'r')
wait_for(lambda: b.get_index_in_parent() == 2 and observed('object:visible-data-changed', collection))
assert list(children(collection)) == [d, c, b, a]
assert select.get_selected_child(collection, 0) == b and has(d, State.FOCUSED)
keys('-k', 'g')
wait_for(lambda: b.get_role() == Role.ICON)
assert Atspi.Component.get_extents(b, Atspi.CoordType.WINDOW).width == 104
assert Atspi.Action.do_action(b, 0)
wait_for(lambda: fixture.get_name() == 'Opened Sample B')
keys('-k', 's')
wait_for(lambda: collection.get_child_count() == 5)
search = collection.get_child_at_index(4)
assert search.get_name() == 'Search samples' and search.get_index_in_parent() == 4
assert not select.select_child(collection, 4)
assert Atspi.Component.grab_focus(search)
wait_for(lambda: has(search, State.FOCUSED) and not has(d, State.FOCUSED))
assert Atspi.Component.grab_focus(d)
keys('-k', 's')
wait_for(lambda: collection.get_child_count() == 4)
capture('collections')


def open_menu():
    keys('-M', 'shift', '-k', 'F10', '-m', 'shift')
    return wait_for(lambda: find(fixture, role=Role.MENU))


def act(node):
    """The object can disappear with its menu before libatk-bridge replies."""
    try:
        Atspi.Action.do_action(node, 0)
    except GLib.Error:
        pass


events.clear()
menu = open_menu()
review, unavailable, sort = children(menu)
assert menu.get_name() == 'Sample actions'
assert [o.get_name() for o in children(menu)] == ['Review', 'Unavailable', 'Sort By']
assert all(o.get_role() == Role.MENU_ITEM and has(o, State.SHOWING) for o in children(menu))
wait_for(lambda: has(review, State.FOCUSED) and observed('object:state-changed:focused', review))
assert has(review, State.SELECTED) and not has(d, State.FOCUSED)
assert not has(unavailable, State.ENABLED) and Atspi.Action.get_n_actions(unavailable) == 0
assert not Atspi.Component.grab_focus(unavailable)
time.sleep(.3)  # Let Orca process the first item before moving on.
keys('-k', 'Down')
wait_for(lambda: has(sort, State.FOCUSED) and not has(review, State.FOCUSED))
assert observed('object:selection-changed', menu) and has(sort, State.HAS_POPUP)
capture('menu')
act(sort)
submenu = wait_for(lambda: find(fixture, name='Sort By', role=Role.MENU))
name, date = children(submenu)
assert name.get_role() == Role.CHECK_MENU_ITEM and has(name, State.CHECKED)
assert date.get_role() == Role.MENU_ITEM
wait_for(lambda: has(name, State.FOCUSED))
act(date)
wait_for(lambda: not find(fixture, role=Role.MENU) and has(d, State.FOCUSED))
act(date)
menu = open_menu()
act(menu.get_child_at_index(2))
submenu = wait_for(lambda: find(fixture, name='Sort By', role=Role.MENU))
assert [has(o, State.CHECKED) for o in children(submenu)] == [False, True]
keys('-k', 'Escape')
wait_for(lambda: not find(fixture, name='Sort By', role=Role.MENU) and find(fixture, role=Role.MENU))
act(menu.get_child_at_index(0))
wait_for(lambda: find(fixture, name='Review', role=Role.DIALOG) and not find(fixture, role=Role.MENU))
# A plain choice, in the review. Its list must not reveal what the review covers.
choice = find(fixture, role=Role.COMBO_BOX)
assert choice.get_name() == 'Apple'
act(choice)
menu = wait_for(lambda: find(fixture, name='Fruit', role=Role.MENU))
apple, banana, cherry = children(menu)
assert [o.get_name() for o in children(menu)] == ['Apple', 'Banana', 'Cherry']
assert apple.get_role() == Role.CHECK_MENU_ITEM and has(apple, State.CHECKED) and cherry.get_role() == Role.MENU_ITEM
assert not has(banana, State.ENABLED) and Atspi.Action.get_n_actions(banana) == 0
assert find(fixture, role=Role.DIALOG) and not find(fixture, role=Role.TABLE)
wait_for(lambda: has(apple, State.FOCUSED) and has(choice, State.EXPANDED))
time.sleep(.3)  # Let Orca process the first option before moving on.
keys('-k', 'Down')
wait_for(lambda: has(cherry, State.FOCUSED) and not has(apple, State.FOCUSED))
capture('choice')
time.sleep(.3)
keys('-k', 'Escape')
wait_for(lambda: not find(fixture, role=Role.MENU) and has(choice, State.FOCUSED) and not has(choice, State.EXPANDED))
assert choice.get_name() == 'Apple'
act(choice)
menu = wait_for(lambda: find(fixture, role=Role.MENU))
act(menu.get_child_at_index(2))
wait_for(lambda: not find(fixture, role=Role.MENU) and choice.get_name() == 'Cherry' and has(choice, State.FOCUSED))
print('Choice options, check mark, highlight, cancel, activation, focus return and sheet passed')
assert Atspi.Component.grab_focus(find(fixture, name='Sample A'))
menu = open_menu()
assert menu.get_child_at_index(0).get_name() == 'Close Review' and not find(fixture, role=Role.TABLE)
act(menu.get_child_at_index(0))
# The review retired the nodes behind it. They return as new objects.
collection = wait_for(lambda: not find(fixture, role=Role.DIALOG) and find(fixture, name='Samples', role=Role.LIST_BOX))
d, c, b, a = children(collection)
wait_for(lambda: has(d, State.FOCUSED))
print('Menu names, availability, highlight, submenu, check marks, activation, removal and sheet passed')
keys('-k', 'x')
wait_for(lambda: collection.get_child_count() == 3 and has(c, State.FOCUSED))
assert not has(d, State.FOCUSED)
time.sleep(.3)  # Let Orca process the surviving icon before replacing the model.
try:
    Atspi.Action.do_action(d, 0)
except GLib.Error:  # libatk-bridge may already have dropped the object path.
    pass
keys('-k', 'u')
wait_for(lambda: collection.get_child_count() == 0)
assert not select.select_child(collection, 0)
keys('-k', 'l')
wait_for(lambda: collection.get_child_count() == 10000)
last = collection.get_child_at_index(9999)
assert last.get_name() == 'Sample 9999' and fixture.get_name() == 'Opened Sample B'
assert Atspi.Component.grab_focus(last)
wait_for(lambda: has(last, State.FOCUSED) and has(last, State.SHOWING))
print('List and grid identity, selection, activation, stale handles, mixed children and 10k rows passed')

table = next(o for o in children(fixture) if o.get_role() == Role.TABLE)
assert [o.get_name() for o in children(table)] == ['Oslo', 'Zürich', 'Kyoto']
city = table.get_child_at_index(1)
assert city.get_role() == Role.TABLE_ROW
assert Atspi.Component.grab_focus(city)
wait_for(lambda: has(city, State.FOCUSED) and has(city, State.SELECTED))
time.sleep(.3)  # Let Orca process the row focus before changing selection.
assert select.get_selected_child(table, 0) == city
assert select.select_child(table, 2)
wait_for(lambda: has(table.get_child_at_index(2), State.FOCUSED))
assert not has(city, State.SELECTED) and not select.select_all(table)
print('Plain table row names, single selection, focus and secret cell isolation passed')

split_group = wait_for(lambda: next((o for o in children(fixture)
                                     if o.get_role() == Role.PANEL and o.get_name() == 'Export sample'), None))
export_trigger = wait_for(lambda: find(split_group, name='Export options', role=Role.PUSH_BUTTON))
assert has(export_trigger, State.EXPANDABLE) and not has(export_trigger, State.EXPANDED)
assert Atspi.Action.do_action(export_trigger, 0)
split_menu = wait_for(lambda: next((o for o in children(fixture)
                                    if o.get_role() == Role.MENU and o.get_name() == 'Export options'), None))
wait_for(lambda: has(export_trigger, State.EXPANDED))
menu_children = list(children(split_menu))
assert [(o.get_name(), o.get_role()) for o in menu_children] == [
    ('Export CSV', Role.MENU_ITEM),
    ('Export Archive', Role.MENU_ITEM),
    ('Save Copy…', Role.MENU_ITEM),
]
csv_item, archive_item, copy_item = menu_children
wait_for(lambda: has(csv_item, State.FOCUSED) and has(csv_item, State.SELECTED))
assert has(csv_item, State.ENABLED) and Atspi.Action.get_key_binding(csv_item, 0) == 'Ctrl+E'
assert not has(archive_item, State.ENABLED) and Atspi.Action.get_n_actions(archive_item) == 0
act(archive_item)
assert fixture.get_name() == 'Opened Sample B'
assert has(copy_item, State.ENABLED) and Atspi.Action.get_key_binding(copy_item, 0) == 'Ctrl+Shift+S'
assert Atspi.Component.get_extents(copy_item, Atspi.CoordType.WINDOW).height == 32
keys('-k', 'Down')
wait_for(lambda: has(copy_item, State.FOCUSED) and has(copy_item, State.SELECTED) and not has(csv_item, State.FOCUSED))
time.sleep(.3)  # Let Orca announce the focused split-button menu item.
keys('-k', 'Escape')
wait_for(lambda: not any(o.get_role() == Role.MENU for o in children(fixture)) and not has(export_trigger, State.EXPANDED))
wait_for(lambda: has(export_trigger, State.FOCUSED))
assert Atspi.Action.do_action(export_trigger, 0)
split_menu = wait_for(lambda: next((o for o in children(fixture)
                                    if o.get_role() == Role.MENU and o.get_name() == 'Export options'), None))
copy_item = wait_for(lambda: find(split_menu, name='Save Copy…', role=Role.MENU_ITEM))
act(copy_item)
wait_for(lambda: fixture.get_name() == 'Saved Copy' and not any(o.get_role() == Role.MENU for o in children(fixture)))
assert not has(export_trigger, State.EXPANDED)
print('Split button menu role, named items, shortcuts, disabled guard, focus and activation passed')

# Use a real Files collection as well as the fixture. In particular, changing
# selection through the bridge must not redirect the next keyboard command.
files = subprocess.Popen(['bash', 'files/start'])


def files_list():
    for app in children(desktop):
        if app.get_name() not in ('LumenFiles', 'GWorkspace', 'Files'):
            continue
        return next((node for node in tree(app) if node.get_role() == Role.LIST_BOX
                     and node.get_name().startswith('Studio, 8 items')), None)


listing = wait_for(files_list)
rows = [listing.get_child_at_index(i) for i in range(8)]
assert all('/tmp/Studio' not in row.get_name() for row in rows)
first, second, third = rows[:3]
assert third.get_name().startswith('Notes, Folder, Date modified ')
assert Atspi.Component.grab_focus(third)
wait_for(lambda: has(third, State.FOCUSED))
chooser = wait_for(lambda: find(listing, name='List Columns', role=Role.PUSH_BUTTON))
assert Atspi.Action.do_action(chooser, 0)
time.sleep(.25)
capture('files-chooser')
keys('-k', 'Home', '-k', 'Down', '-k', 'Down', '-k', 'Down', '-k', 'Return')
time.sleep(.4)
capture('files-permissions')
wait_for(lambda: 'Permissions ' in third.get_name())
assert Atspi.Component.grab_focus(third)
wait_for(lambda: has(third, State.FOCUSED))
assert select.clear_selection(listing)
assert select.select_child(listing, 0)
assert select.select_child(listing, 1)


def pair_selected():
    return (has(third, State.FOCUSED) and not has(third, State.SELECTED) and
            has(first, State.SELECTED) and has(second, State.SELECTED) and
            select.get_n_selected_children(listing) == 2)


wait_for(pair_selected)
keys('-M', 'ctrl', '-k', '2', '-m', 'ctrl')
wait_for(lambda: third.get_role() == Role.ICON and pair_selected())
assert third == listing.get_child_at_index(2)
capture('files-grid')
assert Atspi.Action.do_action(third, 0)
wait_for(lambda: listing.get_name().startswith('Notes, 2 items,'))
try:
    assert not Atspi.Action.do_action(third, 0)
except GLib.Error:  # libatk-bridge can drop the object as soon as the folder changes.
    pass
keys('-M', 'alt', '-k', 'Left', '-m', 'alt')
wait_for(files_list)
keys('-M', 'ctrl', '-k', 'q', '-m', 'ctrl')
files.wait(timeout=5)
print('Files selection, independent focus, grid identity, activation and Back passed')
