# SPDX-License-Identifier: GPL-2.0-or-later
"""Inspect the live native Dictionary and optionally activate a named row."""
import sys

import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi


def inspect(item):
    role, name, state = item.get_role_name(), item.get_name(), item.get_state_set()
    print(role, name, item.get_description(),
          "selected" if state.contains(Atspi.StateType.SELECTED) else "",
          "focused" if state.contains(Atspi.StateType.FOCUSED) else "")
    if role in ("text", "entry"):
        text = item.get_text_iface()
        print(Atspi.Text.get_text(text, 0, Atspi.Text.get_character_count(text))[:180])
    if len(sys.argv) > 1 and name == sys.argv[1]:
        assert item.get_action_iface().do_action(0)
        sys.exit(0)
    for index in range(item.get_child_count()):
        child = item.get_child_at_index(index)
        if child:
            inspect(child)


desktop = Atspi.get_desktop(0)
for index in range(desktop.get_child_count()):
    app = desktop.get_child_at_index(index)
    if app and "dictionary" in app.get_name().lower():
        inspect(app)
if len(sys.argv) > 1:
    sys.exit("Missing action")
