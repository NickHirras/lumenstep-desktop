#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""A made-up systemd on a test's own bus: `systemd-stand-in.py COMMAND...` owns its name, answers ListUnits
and runs the command. Its backup job runs at the first two calls, the person's and the computer's, and has
failed after them."""
import os
import subprocess
import sys
import threading

from gi.repository import Gio, GLib

NAME = '<node><interface name="org.freedesktop.systemd1.Manager"><method name="ListUnits">' \
       '<arg type="a(ssssssouso)" direction="out"/></method></interface></node>'
calls = 0


def unit(name, description, active, sub):
    return (name, description, 'loaded', active, sub, '', '/made/up', 0, '', '/')


def answer(connection, sender, path, interface, method, parameters, invocation):
    global calls
    calls += 1
    failed = calls > 2
    invocation.return_value(GLib.Variant('(a(ssssssouso))', ([
        unit('made-up.mount', 'Not a service', 'active', 'mounted'),
        unit('player.service', 'Made-up Player', 'active', 'running'),
        unit('backup.service', 'Made-up Backup', 'failed' if failed else 'active', 'failed' if failed else 'running'),
    ],)))


if not os.environ.get('LUMEN_TEST_BUS'):
    raise SystemExit('Run it in a bus of its own: LUMEN_TEST_BUS=1 dbus-run-session -- ...')
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
bus.register_object('/org/freedesktop/systemd1', Gio.DBusNodeInfo.new_for_xml(NAME).interfaces[0], answer)
bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
              GLib.Variant('(su)', ('org.freedesktop.systemd1', 4)), None, Gio.DBusCallFlags.NONE, -1)
loop = GLib.MainLoop()
# The computer's bus is this one too, so that nothing of the host is asked.
command = subprocess.Popen(sys.argv[1:], env=dict(os.environ,
                           DBUS_SYSTEM_BUS_ADDRESS=os.environ['DBUS_SESSION_BUS_ADDRESS']))
threading.Thread(target=lambda: (command.wait(), GLib.idle_add(loop.quit)), daemon=True).start()
loop.run()
sys.exit(command.returncode)
