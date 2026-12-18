# SPDX-License-Identifier: GPL-3.0-or-later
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

nodes = list(walk(Atspi.get_desktop(0)))
names = [node.get_name() for node in nodes]
for node, name in zip(nodes, names):
    print(node.get_role_name(), name[:120])
articles = next(n for n in nodes if n.get_name() == "Articles" and n.get_role_name() == "list box")
assert articles.get_child_count() == 12
assert "Subscriptions" in names
assert articles.get_child_at_index(0).get_state_set().contains(Atspi.StateType.SELECTED)
assert articles.get_child_at_index(1).get_component_iface().grab_focus()
assert articles.get_child_at_index(0).get_state_set().contains(Atspi.StateType.SELECTED)
