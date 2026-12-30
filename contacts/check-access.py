# SPDX-License-Identifier: GPL-2.0-or-later
import sys

import gi

gi.require_version('Atspi', '2.0')
from gi.repository import Atspi

Atspi.init()


def visit(view):
    if '--press-back' in sys.argv and view.get_role() == Atspi.Role.PUSH_BUTTON and view.get_name() == 'Back':
        assert Atspi.Action.do_action(view, 0)
        print("Pressed Back")
    if '--clear' in sys.argv and view.get_role() == Atspi.Role.LIST_BOX and view.get_name() == 'Contacts':
        assert Atspi.Selection.clear_selection(view)
        assert Atspi.Selection.get_n_selected_children(view) == 0
        print("Contact selection cleared")
    print(view.get_role_name(), view.get_name(), view.get_state_set().contains(Atspi.StateType.FOCUSED),
          view.get_state_set().contains(Atspi.StateType.SELECTED))
    for i in range(view.get_child_count()):
        child = view.get_child_at_index(i)
        if child:
            visit(child)


visit(Atspi.get_desktop(0))
