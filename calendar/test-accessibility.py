# SPDX-License-Identifier: GPL-2.0-or-later
"""Inspect the running fixture over its private AT-SPI bus."""
import sys
import time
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


expected_button = sys.argv[1] if len(sys.argv) > 1 else None
for attempt in range(12):
    rows = [(obj.get_name(), obj.get_role_name(), obj.get_state_set().contains(Atspi.StateType.SELECTED))
            for obj in walk(Atspi.get_desktop(0))]
    if expected_button:
        if any(name == expected_button and role == "button" for name, role, _ in rows):
            sys.exit(0)
    elif any(name and "Creative review" in name and selected for name, _, selected in rows):
        break
    time.sleep(.25)
print(rows, flush=True)
assert expected_button is None, f"Missing button: {expected_button}"
assert any(name and "Creative review" in name and selected for name, _, selected in rows)
assert any(name and "December" in name and "3 events" in name for name, _, _ in rows)
assert any(name and "Studio" in name and "Shown" in name for name, _, _ in rows)
