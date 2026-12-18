# SPDX-License-Identifier: GPL-2.0-or-later
import sys
import pyatspi as spi

def visit(item):
    if item.name == "Playback position" and "adjust" in sys.argv:
        value = item.queryValue()
        print("VALUE", value.currentValue, value.minimumValue, value.maximumValue, value.minimumIncrement)
        assert value.minimumIncrement == 5 and value.maximumValue == 22
        action = item.queryAction()
        assert action.getName(0) == "increment" and action.doAction(0)
        assert value.currentValue >= 5
    print(item.getRoleName(), item.name, item.description,
          'selected' if item.getState().contains(spi.STATE_SELECTED) else '',
          'focused' if item.getState().contains(spi.STATE_FOCUSED) else '')
    for child in item:
        if child:
            visit(child)

for app in spi.Registry.getDesktop(0):
    if 'listen' in app.name.lower() or 'nowplaying' in app.name.lower().replace(' ', ''):
        visit(app)
