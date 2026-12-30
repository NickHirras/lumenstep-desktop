# SPDX-License-Identifier: GPL-2.0-or-later
"""Inspect the monitor's public AT-SPI tree on the private test seat."""
import sys
import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib

Atspi.init()

def answers(app):
    """A program that a test has stopped never does, and would hold everyone up."""
    with open(f"/proc/{app.get_process_id()}/stat") as stat:
        return stat.read().rpartition(")")[2].split()[0] != "T"

def walk(node):
    yield node
    for index in range(node.get_child_count()):
        child = node.get_child_at_index(index)
        if child and (node.get_role() != Atspi.Role.DESKTOP_FRAME or answers(child)):
            yield from walk(child)

def snapshot():
    # Short-lived processes can disappear between AT-SPI calls. Read each
    # row as we encounter it, retaining no proxies for a later second pass.
    lines = []
    anchor = None
    for node in walk(Atspi.get_desktop(0)):
        role = node.get_role_name()
        name = node.get_name()
        state = node.get_state_set()
        selected = state.contains(Atspi.StateType.SELECTED)
        focused = state.contains(Atspi.StateType.FOCUSED)
        lines.append((role, name if role in ("panel", "label") else name[:240], "SELECTED" if selected else "", "FOCUSED" if focused else ""))
        if len(sys.argv) > 1 and role == "list item" and selected:
            rect = node.get_component_iface().get_extents(Atspi.CoordType.WINDOW)
            assert focused and rect.height > 0, (name, focused, rect.height)
            assert anchor is None, "multiple selected processes"
            anchor = name.split(',')[1], rect.y
    return lines, anchor


# Retry a retired object only. Never retry a focus or geometry assertion.
for attempt in range(3):
    try:
        lines, anchor = snapshot()
        break
    except GLib.Error as error:
        if attempt == 2 or "does not exist" not in error.message:
            raise
for line in lines:
    print(*line)
if len(sys.argv) > 1:
    assert anchor is not None, "no selected process"
    with open(sys.argv[1], "w") as f:
        print(*anchor, file=f)
