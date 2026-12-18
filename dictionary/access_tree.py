# SPDX-License-Identifier: GPL-2.0-or-later
"""Inspect the live native Dictionary and optionally activate a named row."""
import sys
import pyatspi as spi


def inspect(item):
    role = item.getRoleName()
    state = item.getState()
    print(role, item.name, item.description,
          "selected" if state.contains(spi.STATE_SELECTED) else "",
          "focused" if state.contains(spi.STATE_FOCUSED) else "")
    if role in ("text", "entry"):
        print(item.queryText().getText(0, -1)[:180])
    if len(sys.argv) > 1 and item.name == sys.argv[1]:
        assert item.queryAction().doAction(0)
        sys.exit(0)
    for child in item:
        if child:
            inspect(child)


for app in spi.Registry.getDesktop(0):
    if "dictionary" in app.name.lower():
        inspect(app)
if len(sys.argv) > 1:
    sys.exit("Missing action")
