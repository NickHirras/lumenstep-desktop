# SPDX-License-Identifier: GPL-2.0-or-later
"""Request power changes as the greeter user. logind owns authorization."""
import os
import sys

from gi.repository import Gio, GLib

DEST = 'org.freedesktop.login1'
MANAGER = DEST + '.Manager'
PATH = '/org/freedesktop/login1'
CONFIRM_OTHERS = 10


def request(bus, action, confirmed, uid):
    if action not in ('Reboot', 'PowerOff') or confirmed not in ('check', 'alone', 'shared'):
        return 1
    # Check again after the first click in case a new session has appeared.
    sessions, = bus.call_sync(DEST, PATH, MANAGER, 'ListSessions', None, None,
                              Gio.DBusCallFlags.NONE, 3000, None).unpack()
    if confirmed != 'shared' and any(row[1] != uid for row in sessions):
        return CONFIRM_OTHERS
    if confirmed != 'check':
        bus.call_sync(DEST, PATH, MANAGER, action, GLib.Variant('(b)', (True,)), None,
                      Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION, 120000, None)
    return 0


if __name__ == '__main__':
    try:
        system = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        sys.exit(request(system, sys.argv[1], sys.argv[2], os.getuid()))
    except GLib.Error:
        sys.exit(1)
