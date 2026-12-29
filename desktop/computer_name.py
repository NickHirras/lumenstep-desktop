# SPDX-License-Identifier: GPL-2.0-or-later
"""The computer's name on the network: what it is, and changing it.

Changing it is privileged. systemd's hostnamed does the work and polkit decides
who may ask: on Ubuntu an administrator's password, asked for by the session's
authentication agent. An account that sudo already lets act as root without a
password is asked for none. Nothing here loosens that. A name is checked against the
rule the installer names a computer by before it goes anywhere.

hostnamed writes /etc/hostname and gives the running system the name at once.
It leaves /etc/hosts alone, as it does for every desktop: the system's resolver
answers for the computer's own name whatever that file says.

LUMEN_HOSTNAME names a stand-in for /etc/hostname. With it set, requests go to
a stand-in service on the session bus and never to the system's, so tests and
nested sessions cannot rename a real computer.
"""
from __future__ import annotations

import os
from pathlib import Path
import re
import socket
import subprocess

SERVICE = 'org.freedesktop.hostname1'
OBJECT = '/org/freedesktop/hostname1'
# Long enough to find and type a password. polkit gives up after five minutes.
PROMPT_MILLISECONDS = 5 * 60 * 1000

# One label of a host name, as installer/engine/finish accepts it for a new computer.
_NAME = re.compile(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?')

# Why a change did not happen. Settings words each one.
INVALID, DENIED, NO_AGENT, UNAVAILABLE, FAILED = 'invalid', 'denied', 'no-agent', 'unavailable', 'failed'


class ComputerNameError(Exception):
    """A change that did not happen. `kind` is one of the reasons above."""

    def __init__(self, kind: str):
        super().__init__(kind)
        self.kind = kind


def stand_in() -> Path | None:
    """The file a test or nested session uses in place of /etc/hostname."""
    value = os.environ.get('LUMEN_HOSTNAME', '')
    return Path(value) if value else None


def valid_name(name) -> bool:
    """A name a computer can have: a-z, 0-9 and hyphens, at most 63, with a letter or digit at each end.

    `localhost` is every computer's name for itself, so it names none.
    """
    return isinstance(name, str) and bool(_NAME.fullmatch(name)) and name != 'localhost'


def current_name(hostname: Path | None = None) -> str:
    """The name in effect: the running system's, or the stand-in's. '' when it cannot be read."""
    path = Path(hostname) if hostname else stand_in()
    try:
        return path.read_text(encoding='ascii').strip() if path else socket.gethostname()
    except (OSError, ValueError):
        return ''


def ask_as_root(method: str, *arguments: str) -> str | None:
    """hostnamed's answer as JSON, or None unless sudo's own rules let this account be root without a password.

    polkit does not read those rules and would ask anyway. As in Store, listing first avoids a
    refused command, -n never prompts and -k ignores a password typed into a terminal a moment ago.
    Root asks the same service as everyone else, which then has nothing to authorize.
    """
    command = ['/usr/bin/busctl', '--system', '--json=short', '--timeout=10', 'call', SERVICE, OBJECT, SERVICE,
               method, *arguments]
    sudo = ['/usr/bin/sudo', '-k', '-n']
    try:
        for request in (['-l', '--', *command], ['--', *command]):
            result = subprocess.run([*sudo, *request], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL, timeout=15, check=True, text=True)
        return result.stdout
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


class ComputerNameService:
    """Reads the computer's name and asks hostnamed to change it.

    `connect` returns the bus to ask on. It is called off the main loop, at
    the time of a change, and never when the service is disabled.
    """

    def __init__(self, *, enabled: bool, reason: str = '', connect=None, hostname: Path | None = None):
        self.enabled = bool(enabled)
        self.reason = '' if self.enabled else (reason or 'preview')
        self._connect = connect or default_bus
        self._hostname = hostname

    def name(self) -> str:
        return current_name(self._hostname)

    def set(self, name: str) -> str:
        """Rename the computer. Returns the name in effect, or raises ComputerNameError.

        Blocks while someone types a password, so call it from a worker.
        """
        from gi.repository import Gio, GLib
        if not valid_name(name):
            raise ComputerNameError(INVALID)
        if not self.enabled:
            raise ComputerNameError(UNAVAILABLE)
        # Only the system's own service is asked as root, never a stand-in's or a test's.
        if self._connect is default_bus and stand_in() is None:
            ask_as_root('SetStaticHostname', 'sb', name, 'false')
            if self.name() == name:
                return name
        try:
            self._connect().call_sync(
                SERVICE, OBJECT, SERVICE, 'SetStaticHostname', GLib.Variant('(sb)', (name, True)), None,
                Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION, PROMPT_MILLISECONDS, None)
        except GLib.Error as failure:
            # A late answer says nothing about what happened. Go by the system.
            if self.name() == name:
                return name
            raise ComputerNameError(_reason(Gio, failure)) from None
        if self.name() != name:
            raise ComputerNameError(FAILED)
        return name


def _reason(Gio, failure) -> str:
    remote = Gio.dbus_error_get_remote_error(failure) or ''
    if remote.endswith(('.AccessDenied', '.NotAuthorized', '.AuthFailed')):
        return DENIED
    if remote.endswith('.InteractiveAuthorizationRequired'):
        return NO_AGENT
    if remote.endswith('.InvalidArgs'):
        return INVALID
    if remote.endswith(('.ServiceUnknown', '.NameHasNoOwner')) or '.Spawn.' in remote or not remote:
        return UNAVAILABLE
    return FAILED


def default_bus():
    """The system bus, or the session bus where a stand-in answers."""
    from gi.repository import Gio
    return Gio.bus_get_sync(Gio.BusType.SESSION if stand_in() is not None else Gio.BusType.SYSTEM, None)
