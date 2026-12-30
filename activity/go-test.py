# SPDX-License-Identifier: GPL-2.0-or-later
"""The other ends of activity/go-test, inside its session.

    terminal FOLDER     a made-up Terminal: writes down what it is asked and answers what `answer` in the folder
                        holds. Without that file it stays silent.
    row                 the menu that is open over the window, as an assistive program hears it: one line for
                        each command, with `on` or `off` and, for the one the keyboard is on, `*`
    bar [COMMAND]       the same for the Process menu of the menu bar, or chooses a command in it
"""
import json
import os
import sys
from pathlib import Path

import gi
from gi.repository import Gio, GLib

INTERFACE = '<node><interface name="org.lumenstep.MCP"><method name="Perform">' \
            '<arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="out"/>' \
            '</method></interface></node>'


def terminal(folder):
    def perform(connection, sender, path, interface, method, parameters, invocation):
        operation, arguments = parameters.unpack()
        with open(folder / 'asked', 'a') as asked:
            asked.write(f'{operation} {json.loads(arguments)}\n')
        if (folder / 'answer').exists():
            invocation.return_value(GLib.Variant('(s)', ((folder / 'answer').read_text(),)))

    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    bus.register_object('/org/lumenstep/terminal', Gio.DBusNodeInfo.new_for_xml(INTERFACE).interfaces[0], perform)
    bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
                  GLib.Variant('(su)', ('org.lumenstep.terminal', 4)), None, Gio.DBusCallFlags.NONE, -1)
    (folder / 'serving').touch()
    GLib.MainLoop().run()


def row():
    gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi
    Atspi.init()

    def walk(node):
        yield node
        for index in range(node.get_child_count()):
            child = node.get_child_at_index(index)
            if child:
                yield from walk(child)

    for node in walk(Atspi.get_desktop(0)):
        if 'menu item' in node.get_role_name():
            has = node.get_state_set().contains
            held = has(Atspi.StateType.SELECTED) or has(Atspi.StateType.FOCUSED)
            print('*' if held else ' ', 'on' if has(Atspi.StateType.SENSITIVE) else 'off', node.get_name())


def bar(chosen):
    fields = Path(os.environ['XDG_RUNTIME_DIR'], 'lumen-active').read_text(errors='replace').split('\0')
    name, path = next((a, b) for a, b in zip(fields, fields[1:]) if a.startswith((':', 'org.')) and b.startswith('/'))
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)

    def call(method, arguments):
        return bus.call_sync(name, path, 'com.canonical.dbusmenu', method, arguments, None,
                             Gio.DBusCallFlags.NONE, 3000, None).unpack()

    def layout():
        return call('GetLayout', GLib.Variant('(iias)', (0, -1, [])))[1]

    menu = next(item for item in layout()[2] if item[1].get('label') == 'Process')
    call('AboutToShow', GLib.Variant('(i)', (menu[0],)))
    menu = next(item for item in layout()[2] if item[1].get('label') == 'Process')
    for number, about, _ in menu[2]:
        if chosen is None and about.get('label'):
            print(' ', 'on' if about.get('enabled', True) else 'off', about['label'])
        elif chosen is not None and about.get('label') == chosen:
            call('Event', GLib.Variant('(isvu)', (number, 'clicked', GLib.Variant('i', 0), 0)))
            return
    if chosen is not None:
        raise SystemExit('No such command: ' + chosen)


if not os.environ.get('LUMEN_TEST_BUS'):
    raise SystemExit('Run it on a bus of its own: activity/go-test does.')
if sys.argv[1] == 'terminal':
    terminal(Path(sys.argv[2]))
elif sys.argv[1] == 'row':
    row()
else:
    bar(sys.argv[2] if len(sys.argv) > 2 else None)
