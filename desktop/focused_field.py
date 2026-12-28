# SPDX-License-Identifier: GPL-2.0-or-later
"""Does the focused field of an app hide what is typed? Asked over the accessibility bus.

A terminal has no such field. There the program that reads the password turns echo off, which every
process of the person can read from the terminal's own device.

Most apps say so to the input method, which osk.py hears. GTK entries that only hide their text do
not, and administrator prompts are made of those. Only the role and state of a control are read,
never its text. Call it from a thread: an app that hangs may take the whole time allowed.
"""
from __future__ import annotations

import os
import re
import termios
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
MOST_PROCESSES = 64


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


def reads_password(fd: int) -> bool:
    """A program reads a password on this terminal. The rule is that of -[LTSession isReadingPassword].

    Shells and full-screen programs turn echo off too, because they draw the text themselves. They
    also stop Return from becoming a newline (zsh swaps the two), which password prompts do not.
    """
    modes = termios.tcgetattr(fd)
    iflag, lflag = modes[0], modes[3]
    if lflag & termios.ECHO:
        return False
    return bool(lflag & termios.ICANON or (iflag & termios.ICRNL and not iflag & termios.INLCR))


def _family(pid: int):
    """The app and what it started. An editor's terminals belong to a helper of its own."""
    look, seen = [pid], 0
    while look and seen < MOST_PROCESSES:
        one = look.pop(0)
        seen += 1
        yield one
        try:
            for task in os.listdir(f'/proc/{one}/task'):
                with open(f'/proc/{one}/task/{task}/children', encoding='ascii') as children:
                    look.extend(map(int, children.read().split()))
        except OSError:
            continue


def terminal_reads_password(pid: int) -> bool:
    """True when a terminal of the app `pid` waits for a password, in whichever of its tabs that is."""
    if pid <= 1:
        return False
    for one in _family(pid):
        try:
            files = os.listdir(f'/proc/{one}/fd')
        except OSError:
            continue
        for file in files:
            try:
                if not os.readlink(f'/proc/{one}/fd/{file}').endswith('/ptmx'):
                    continue
                with open(f'/proc/{one}/fdinfo/{file}', encoding='ascii') as info:
                    index = re.search(r'^tty-index:\s*(\d+)', info.read(), re.MULTILINE)
                if index is None:
                    continue
                fd = os.open(f'/dev/pts/{index[1]}', os.O_RDONLY | os.O_NOCTTY | os.O_NONBLOCK | os.O_CLOEXEC)
            except OSError:
                continue
            try:
                if reads_password(fd):
                    return True
            except termios.error:
                continue
            finally:
                os.close(fd)
    return False
