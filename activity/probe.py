# SPDX-License-Identifier: GPL-2.0-or-later
"""Inspect the monitor's public AT-SPI tree on the private test seat."""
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

nodes = list(walk(Atspi.get_desktop(0)))
for node in nodes:
    state = node.get_state_set()
    print(node.get_role_name(), node.get_name()[:120], "SELECTED" if state.contains(Atspi.StateType.SELECTED) else "",
          "FOCUSED" if state.contains(Atspi.StateType.FOCUSED) else "")

if len(sys.argv) > 1:
    row = next(n for n in nodes if n.get_role_name() == 'list item'
               and n.get_state_set().contains(Atspi.StateType.SELECTED))
    rect = row.get_component_iface().get_extents(Atspi.CoordType.WINDOW)
    assert row.get_state_set().contains(Atspi.StateType.FOCUSED)
    assert rect.height > 0, rect.height
    with open(sys.argv[1], 'w') as f:
        print(row.get_name().split(',')[1], rect.y, file=f)
