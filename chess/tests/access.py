# SPDX-License-Identifier: GPL-2.0-or-later
import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi

def visit(node):
    states = node.get_state_set()
    print(node.get_role_name(), node.get_name(),
          "selected" if states.contains(Atspi.StateType.SELECTED) else "",
          "focused" if states.contains(Atspi.StateType.FOCUSED) else "")
    for i in range(node.get_child_count()):
        visit(node.get_child_at_index(i))

desktop = Atspi.get_desktop(0)
for index in range(desktop.get_child_count()):
    app = desktop.get_child_at_index(index)
    if "chess" in app.get_name().lower():
        visit(app)
