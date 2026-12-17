# SPDX-License-Identifier: GPL-2.0-or-later
"""Check the focused editor's live DBusMenu after a panel click on the test seat."""
import os
from pathlib import Path
import sys
import time

from gi.repository import Gio, GLib

bus = Gio.bus_get_sync(Gio.BusType.SESSION)
snapshot = Path(os.environ['XDG_RUNTIME_DIR']) / 'lumen-active'
expected = {label: ('checkmark', int(label == sys.argv[1])) for label in ('Formatted', 'Source')}
for _ in range(30):
    fields = snapshot.read_bytes().decode().split('\0')
    assert fields[1:3] == ['LumenEditor', 'DBusMenu'], fields
    _, root = bus.call_sync(fields[3], fields[4], 'com.canonical.dbusmenu', 'GetLayout',
                            GLib.Variant('(iias)', (0, 2, ['label', 'toggle-type', 'toggle-state'])),
                            None, Gio.DBusCallFlags.NONE, 1000, None).unpack()
    actual = {item['label']: (item.get('toggle-type'), item.get('toggle-state'))
              for _, menu, children in root[2] if menu.get('label') == 'View'
              for _, item, _ in children if item.get('label') in expected}
    if actual == expected:
        break
    time.sleep(.1)
else:
    raise SystemExit(f'Expected {expected}, got {actual}')
