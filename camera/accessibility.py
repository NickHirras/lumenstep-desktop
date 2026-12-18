# SPDX-License-Identifier: GPL-2.0-or-later
"""Probe the real bridge in Camera's private Wayland test session."""
import sys

import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi

Atspi.init()


def tree(node):
    yield node
    for i in range(node.get_child_count()):
        child = node.get_child_at_index(i)
        if child:
            yield from tree(child)


if len(sys.argv)>1:
    expected = sys.argv[1]
    for node in tree(Atspi.get_desktop(0)):
        if expected in (node.get_name() or ""):
            print(node.get_role_name(), node.get_name())
            if expected in ("3 copied", "Webcam unavailable"):
                assert node.get_role() == Atspi.Role.STATUS_BAR
            break
    else:
        raise AssertionError(f"Missing accessible name {expected}")
    sys.exit(0)

for app in tree(Atspi.get_desktop(0)):
    if app.get_name() == "Photos by filename":
        assert app.get_child_count() == 6
        items = list(tree(app))[1:]
        for i, item in enumerate(items):
            print(item.get_role_name(), item.get_name(), item.get_state_set().get_states())
            assert item.get_name().startswith(f"IMG_04{i+12}.JPG")
            assert item.get_state_set().contains(Atspi.StateType.SELECTED) == (i < 3)
        assert items[3].get_state_set().contains(Atspi.StateType.FOCUSED)
        break
else:
    raise AssertionError("Photo collection missing")
