# SPDX-License-Identifier: GPL-2.0-or-later
"""Real AT-SPI clients, private disposable data. Run via desktop/accessibility-test."""
import os
from pathlib import Path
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
             'object:text-selection-changed', 'window:activate'):
    assert listener.register(kind)


def wait_for(check):
    end = time.monotonic() + 5
    while time.monotonic() < end:
        while GLib.MainContext.default().iteration(False):
            pass
        value = check()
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


wait_for(lambda: application('orca'))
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
scientific = find(calculator, name='Scientific (Ctrl+2)')
wait_for(lambda: has(scientific, State.FOCUSED) and observed('object:state-changed:focused', scientific))
assert has(scientific, State.SELECTED)
time.sleep(.2)  # Let Orca process the event before moving focus again.
capture('calculator')
assert Atspi.Component.grab_focus(seven)
wait_for(lambda: has(seven, State.FOCUSED) and not has(scientific, State.FOCUSED))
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
toggle = wait_for(lambda: find(editor, name='Toggle Replace'))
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
