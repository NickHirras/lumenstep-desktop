# SPDX-License-Identifier: GPL-2.0-or-later
"""Does the focused field of an app hide what is typed? Asked over the accessibility bus.

Most apps say so to the input method, which osk.py hears. GTK entries that only hide their text do
not, and administrator prompts are made of those. Only the role and state of a control are read,
never its text. Call it from a thread: an app that hangs may take the whole time allowed.
"""
from __future__ import annotations

import time

try:
    from gi.repository import Gio, GLib
except ImportError:  # pragma: no cover
    Gio = GLib = None

ROLE_PASSWORD_TEXT = 40
STATE_FOCUSED = 1 << 12
STATE_SHOWING = 1 << 25
ACCESSIBLE = 'org.a11y.atspi.Accessible'
REGISTRY = 'org.a11y.atspi.Registry'
ROOT = '/org/a11y/atspi/accessible/root'
MOST_CONTROLS = 600


def hides_text(pid: int, *, seconds: float = .8) -> bool | None:
    """True in a password field, False in another control, None when the app does not say."""
    if Gio is None or pid <= 1:
        return None
    end = time.monotonic() + seconds
    bus = None

    def ask(conn, name, path, interface, method, args, reply):
        left = int((end - time.monotonic()) * 1000)
        if left <= 0:
            raise TimeoutError
        return conn.call_sync(name, path, interface, method, args, GLib.VariantType(reply),
                              Gio.DBusCallFlags.NO_AUTO_START, min(left, 250), None).unpack()

    try:
        session = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        address = ask(session, 'org.a11y.Bus', '/org/a11y/bus', 'org.a11y.Bus', 'GetAddress', None, '(s)')[0]
        bus = Gio.DBusConnection.new_for_address_sync(
            address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
            None, None)
        apps = [app for app in ask(bus, REGISTRY, ROOT, ACCESSIBLE, 'GetChildren', None, '(a(so))')[0]
                if ask(bus, 'org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
                       'GetConnectionUnixProcessID', GLib.Variant('(s)', (app[0],)), '(u)')[0] == pid]
        found = None
        look = [(app, True) for app in apps]
        for _ in range(MOST_CONTROLS):
            if not look:
                break
            (name, path), is_app = look.pop()
            try:
                if not is_app:
                    states = ask(bus, name, path, ACCESSIBLE, 'GetState', None, '(au)')[0]
                    if states and states[0] & STATE_FOCUSED:
                        if ask(bus, name, path, ACCESSIBLE, 'GetRole', None, '(u)')[0] == ROLE_PASSWORD_TEXT:
                            return True
                        found = False  # A page is focused too, around the field in it.
                    if not states or not states[0] & STATE_SHOWING:
                        continue
                look.extend((child, False) for child in
                            ask(bus, name, path, ACCESSIBLE, 'GetChildren', None, '(a(so))')[0])
            except GLib.Error:
                continue  # It went away while we looked.
        return found
    except (GLib.Error, TimeoutError):
        return None
    finally:
        if bus is not None:
            bus.close(None, None)
