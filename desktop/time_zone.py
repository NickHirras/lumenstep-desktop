# SPDX-License-Identifier: GPL-2.0-or-later
"""The system time zone: which one is in effect, changing it, and noticing a change.

Changing it is privileged. systemd's timedated does the work and polkit decides
who may ask: on Ubuntu an administrator's password, asked for by the session's
authentication agent. An account that sudo already lets act as root without a
password is asked for none. Nothing here loosens that. A zone's name is checked
against this system's own zones before it goes anywhere.

LUMEN_LOCALTIME names a stand-in for /etc/localtime. With it set, requests go
to a stand-in service on the session bus and never to the system's, so tests
and nested sessions cannot change the time zone of a real computer.
"""
from __future__ import annotations

import os
from pathlib import Path
import re
import subprocess
import time

import as_root

LOCALTIME = Path('/etc/localtime')
ZONEINFO = Path('/usr/share/zoneinfo')
SERVICE = 'org.freedesktop.timedate1'
OBJECT = '/org/freedesktop/timedate1'
# Long enough to find and type a password. polkit gives up after five minutes.
PROMPT_MILLISECONDS = 5 * 60 * 1000

# tzdata's own alphabet: nothing a path could abuse.
_NAME = re.compile(r'[A-Za-z0-9_+-]+(?:/[A-Za-z0-9_+-]+)*')
# Files under the zone folder that are not zones people keep.
_NOT_ZONES = ('posix/', 'right/', 'localtime', 'posixrules', 'Factory')

# Why a change did not happen. Settings words each one.
INVALID, DENIED, NO_AGENT, UNAVAILABLE, FAILED = 'invalid', 'denied', 'no-agent', 'unavailable', 'failed'


class TimeZoneError(Exception):
    """A change that did not happen. `kind` is one of the reasons above."""

    def __init__(self, kind: str):
        super().__init__(kind)
        self.kind = kind


def stand_in() -> Path | None:
    """The file a test or nested session uses in place of /etc/localtime."""
    value = os.environ.get('LUMEN_LOCALTIME', '')
    return Path(value) if value else None


def valid_zone(name, zoneinfo: Path = ZONEINFO) -> bool:
    """A time zone this system has, by its tzdata name."""
    if not isinstance(name, str) or len(name) > 64 or not _NAME.fullmatch(name) or name.startswith(_NOT_ZONES):
        return False
    try:
        with open(Path(zoneinfo) / name, 'rb') as file:
            return file.read(4) == b'TZif'
    except OSError:
        return False


def system_zone(localtime: Path | None = None, zoneinfo: Path = ZONEINFO) -> str | None:
    """The zone in effect, read as systemd reads it. None when it has no name here."""
    path = Path(localtime) if localtime else stand_in() or LOCALTIME
    try:
        target = os.readlink(path)
    except FileNotFoundError:
        return 'UTC'
    except OSError:     # a copy of a zone file instead of a link to one
        return None
    _, found, name = target.rpartition('zoneinfo/')
    return name if found and valid_zone(name, zoneinfo) else None


def apply_to_process(zone: str | None = None) -> None:
    """Make this process's own clock follow the zone now in effect.

    The C library reads /etc/localtime once. A stand-in is not that file, so
    there the zone is named through TZ, which the C library honors and the
    apps this process starts inherit.
    """
    if stand_in() is not None:
        zone = zone or system_zone()
        if zone:
            os.environ['TZ'] = zone
    time.tzset()


class TimeZoneService:
    """Reads the zone in effect and asks timedated to change it.

    `connect` returns the bus to ask on. It is called off the main loop, at
    the time of a change, and never when the service is disabled.
    """

    def __init__(self, *, enabled: bool, reason: str = '', connect=None, localtime: Path | None = None,
                 zoneinfo: Path = ZONEINFO):
        self.enabled = bool(enabled)
        self.reason = '' if self.enabled else (reason or 'preview')
        self._connect = connect or default_bus
        self._localtime = localtime
        self._zoneinfo = zoneinfo

    def zone(self) -> str | None:
        return system_zone(self._localtime, self._zoneinfo)

    def set(self, zone: str) -> str:
        """Change the system time zone. Returns the zone in effect, or raises TimeZoneError.

        Blocks while someone types a password, so call it from a worker.
        """
        from gi.repository import Gio, GLib
        if not valid_zone(zone, self._zoneinfo):
            raise TimeZoneError(INVALID)
        if not self.enabled:
            raise TimeZoneError(UNAVAILABLE)
        # Only the system's own service is asked as root, never a stand-in's or a test's.
        if self._connect is default_bus and stand_in() is None:
            try:
                as_root.call(SERVICE, OBJECT, 'SetTimezone', 'sb', zone, False)
            except (subprocess.SubprocessError, ValueError):
                pass        # asked below in the usual way, which says why
            if self.zone() == zone:
                return zone
        try:
            self._connect().call_sync(
                SERVICE, OBJECT, SERVICE, 'SetTimezone', GLib.Variant('(sb)', (zone, True)), None,
                Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION, PROMPT_MILLISECONDS, None)
        except GLib.Error as failure:
            # A late answer says nothing about what happened. Go by the system.
            if self.zone() == zone:
                return zone
            raise TimeZoneError(_reason(Gio, failure)) from None
        if self.zone() != zone:
            raise TimeZoneError(FAILED)
        return zone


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


class Follower:
    """Calls `changed(zone)` on the main loop when the system time zone changes.

    Whoever changed it: Settings, timedatectl or another desktop. timedated
    replaces /etc/localtime with a new link, so the folder is what is watched.
    """

    def __init__(self, changed, localtime: Path | None = None, zoneinfo: Path = ZONEINFO):
        from gi.repository import Gio
        self._changed = changed
        self._localtime = Path(localtime) if localtime else stand_in() or LOCALTIME
        self._zoneinfo = zoneinfo
        self.zone = system_zone(self._localtime, zoneinfo)
        self._monitor = None
        try:
            self._monitor = Gio.File.new_for_path(str(self._localtime.parent)).monitor_directory(
                Gio.FileMonitorFlags.WATCH_MOVES, None)
            self._monitor.connect('changed', self._on_event)
        except Exception as error:      # no inotify, or no such folder: the page still reads the zone itself
            print('Time zone changes will not be followed:', error, flush=True)

    def _on_event(self, _monitor, file, other, _event):
        names = {item.get_basename() for item in (file, other) if item is not None}
        if self._localtime.name in names:
            self.check()

    def check(self) -> bool:
        """Compare with the zone last seen. True when it changed."""
        zone = system_zone(self._localtime, self._zoneinfo)
        if zone == self.zone:
            return False
        self.zone = zone
        self._changed(zone)
        return True

    def stop(self) -> None:
        if self._monitor is not None:
            self._monitor.cancel()
            self._monitor = None
