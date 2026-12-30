# SPDX-License-Identifier: GPL-2.0-or-later
import sys

import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi

press = sys.argv[2] if len(sys.argv) == 3 and sys.argv[1] == 'press' else None


def visit(item):
    name, role, states = item.get_name() or '', item.get_role_name(), item.get_state_set()
    if press and name == press and role == 'button':
        assert Atspi.Action.do_action(item, 0), press
        # The action can replace the accessible tree immediately.
        raise SystemExit(0)
    if 'selected-position' in sys.argv and role == 'list item' and states.contains(Atspi.StateType.SELECTED):
        rect = Atspi.Component.get_extents(item, Atspi.CoordType.WINDOW)
        if rect.height > 0:
            print('POSITION', name, rect.y, rect.height)
    if name == 'Playback position' and 'adjust' in sys.argv:
        step, end = Atspi.Value.get_minimum_increment(item), Atspi.Value.get_maximum_value(item)
        print('VALUE', Atspi.Value.get_current_value(item), Atspi.Value.get_minimum_value(item), end, step)
        assert step == 5 and end == 22
        assert Atspi.Action.get_action_name(item, 0) == 'increment' and Atspi.Action.do_action(item, 0)
        assert Atspi.Value.get_current_value(item) >= 5
    print(role, name, item.get_description() or '',
          'selected' if states.contains(Atspi.StateType.SELECTED) else '',
          'focused' if states.contains(Atspi.StateType.FOCUSED) else '')
    for i in range(item.get_child_count()):
        if child := item.get_child_at_index(i):
            visit(child)


Atspi.init()
desktop = Atspi.get_desktop(0)
for i in range(desktop.get_child_count()):
    app = desktop.get_child_at_index(i)
    name = (app.get_name() or '').lower().replace(' ', '') if app else ''
    if 'listen' in name or 'nowplaying' in name:
        visit(app)

if press:
    raise SystemExit(f"Button not found: {press}")
