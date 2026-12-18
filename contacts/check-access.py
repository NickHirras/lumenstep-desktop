# SPDX-License-Identifier: GPL-2.0-or-later
import gi

gi.require_version('Atspi', '2.0')
from gi.repository import Atspi

Atspi.init()


def visit(view):
    print(view.get_role_name(), view.get_name(), view.get_state_set().contains(Atspi.StateType.FOCUSED),
          view.get_state_set().contains(Atspi.StateType.SELECTED))
    for i in range(view.get_child_count()):
        child = view.get_child_at_index(i)
        if child:
            visit(child)


visit(Atspi.get_desktop(0))
