# SPDX-License-Identifier: GPL-2.0-or-later
"""Keep what NetworkManager, UPower and logind answered until they say something changed.

The status on the panel would otherwise start four programs every few seconds, all day, to read the same thing.
"""
import threading
import time

from gi.repository import Gio, GLib

PROPERTIES = 'org.freedesktop.DBus.Properties'
NM = 'org.freedesktop.NetworkManager'
LOGIND = 'org.freedesktop.login1'
UPOWER = 'org.freedesktop.UPower'
# What is asked about, the names on the bus that know, and the signals that change the answer, as
# (interface, member, first argument). The strength of each network in reach and the bytes a device has moved
# are signals too, many a minute, and are left out.
SOURCES = {
    'network': ((NM,), (
        *((PROPERTIES, 'PropertiesChanged', name) for name in (
            NM, NM + '.Device', NM + '.Connection.Active', NM + '.VPN.Connection', NM + '.IP4Config')),
        (NM, None, None),
        (NM + '.Settings', None, None),
        (NM + '.Settings.Connection', None, None))),
    'battery': ((UPOWER,), (
        (PROPERTIES, 'PropertiesChanged', UPOWER),
        (PROPERTIES, 'PropertiesChanged', UPOWER + '.Device'))),
    'power mode': ((UPOWER + '.PowerProfiles', 'net.hadess.PowerProfiles'), (
        (PROPERTIES, 'PropertiesChanged', None),)),
    'sign-ins': ((LOGIND,), (
        (LOGIND + '.Manager', 'SessionNew', None),
        (LOGIND + '.Manager', 'SessionRemoved', None),
        (PROPERTIES, 'PropertiesChanged', LOGIND + '.Session'))),
}
KEPT_SECONDS = 60       # Ask again after this even if nothing was said.
SETTLE_MS = 200         # One change is several signals.


class Held:
    """`changed` is called on the main loop, once for each burst of signals."""

    def __init__(self, changed, *, bus=None, clock=time.monotonic):
        self._changed, self._clock = changed, clock
        self._lock = threading.Lock()
        self._live = {source: set() for source in SOURCES}
        self._answers = {source: {} for source in SOURCES}
        self._timer = 0
        self._bus, self._watches, self._subscriptions = None, [], []
        if bus is not None:
            self._connect(bus)

    def start(self):
        """Listen on the system bus, without waiting for it."""
        def connected(_source, result):
            try:
                self._connect(Gio.bus_get_finish(result))
            except GLib.Error:
                pass    # Nothing is live, so every reading asks.
        Gio.bus_get(Gio.BusType.SYSTEM, None, connected)

    def _connect(self, bus):
        self._bus = bus
        for source, (names, signals) in SOURCES.items():
            for name in names:
                for interface, member, first in signals:
                    self._subscriptions.append(bus.signal_subscribe(
                        name, interface, member, None, first, Gio.DBusSignalFlags.NONE, self._signal, source))
                # The reply to this comes after the subscriptions are in place, so from then on nothing is missed.
                self._watches.append(Gio.bus_watch_name_on_connection(
                    bus, name, Gio.BusNameWatcherFlags.NONE,
                    lambda _bus, found, _owner, source=source: self._present(source, found, True),
                    lambda _bus, gone, source=source: self._present(source, gone, False)))

    def _present(self, source, name, here):
        with self._lock:
            was = name in self._live[source]
            (self._live[source].add if here else self._live[source].discard)(name)
            self._answers[source] = {}
        if was != here:
            self.soon()

    def _signal(self, _bus, _sender, _path, _interface, _member, _values, source):
        with self._lock:
            self._answers[source] = {}
        self.soon()

    def soon(self):
        """Call `changed` in a moment. For the main loop."""
        if not self._timer:
            self._timer = GLib.timeout_add(SETTLE_MS, self._say)

    def _say(self):
        self._timer = 0
        self._changed()
        return False

    def forget(self):
        """The person just changed something, and its signal may still be on the way."""
        with self._lock:
            self._answers = {source: {} for source in SOURCES}

    def read(self, source, key, ask):
        """What `ask()` answers, or answered before if nothing has changed since. Call it from any thread."""
        now = self._clock()
        with self._lock:
            answers, live = self._answers[source], bool(self._live[source])
            until, answer = answers.get(key, (0, None))
        if live and now < until:
            return answer
        answer = ask()
        with self._lock:
            # A signal while asking replaced the dictionary, so this may be from before the change.
            if live and self._answers[source] is answers:
                answers[key] = now + KEPT_SECONDS, answer
        return answer

    def stop(self):
        if self._timer:
            GLib.source_remove(self._timer)
            self._timer = 0
        for watch in self._watches:
            Gio.bus_unwatch_name(watch)
        for subscription in self._subscriptions:
            self._bus.signal_unsubscribe(subscription)
        self._watches, self._subscriptions = [], []
