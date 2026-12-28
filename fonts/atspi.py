# SPDX-License-Identifier: GPL-2.0-or-later
"""Read the live native controls and exercise the same selection and size actions."""
import sys

import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi

Atspi.init()


def walk(node):
    yield node
    for index in range(node.get_child_count()):
        child = node.get_child_at_index(index)
        if child:
            yield from walk(child)


desktop = Atspi.get_desktop(0)
apps = (desktop.get_child_at_index(i) for i in range(desktop.get_child_count()))
fonts = next(app for app in apps if app and app.get_name() == "Fonts")
nodes = list(walk(fonts))
names = [node.get_name() for node in nodes]
for node, name in zip(nodes, names):
    print(node.get_role_name(), name[:120])
for expected in sys.argv[1:]:
    if expected == "grid":
        grid = nodes[names.index("Characters", names.index("Font families"))]
        assert grid.get_child_count() == 200
        selected = next(n for n in nodes if n.get_name().endswith("U+0054"))
        assert selected.get_state_set().contains(Atspi.StateType.SELECTED)
        assert grid.get_child_at_index(0).get_component_iface().grab_focus()
        assert selected.get_state_set().contains(Atspi.StateType.SELECTED)
        assert grid.get_child_at_index(1).get_action_iface().do_action(0)
    elif expected == "slider":
        slider = next(n for n in nodes if n.get_role_name() == "slider")
        value = slider.get_value_iface()
        assert value.get_minimum_value() == 12 and value.get_maximum_value() == 68
        assert value.get_current_value() == 32
        value.set_current_value(47)
        assert value.get_current_value() == 47
        assert slider.get_component_iface().grab_focus()
    else:
        assert any(expected in name for name in names), expected
