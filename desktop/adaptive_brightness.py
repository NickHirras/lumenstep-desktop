# SPDX-License-Identifier: GPL-2.0-or-later
"""Use the system ambient light sensor to adjust the session's backlights."""
from bisect import bisect_right
import math
import sys
import time

from autorotate import Gio, GLib, SENSOR_IFACE, SENSOR_PATH, SENSOR_SERVICE

PAUSE_MARKERS = ('locked', 'display-off', 'display-idle-dim')
PREFERENCES = {'brightness': 'adaptive_display', 'kbdBrightness': 'adaptive_keyboard'}
THRESHOLDS = {'lux': (12, 60, 250, 1000), 'vendor': (5, 15, 35, 70)}
LEVELS = {'brightness': (20, 35, 55, 75, 100), 'kbdBrightness': (100, 50, 0, 0, 0)}
STABLE_SECONDS = 2
MANUAL_SECONDS = 10


class LightLevels:
    """Confirm changes in room light before offering a new level."""

    def __init__(self, clock=time.monotonic):
        self.clock = clock
        self.unit = None
        self.band = self.pending = None
        self.since = 0
        self.manual = {}
        self.applied = {}

    def note_manual(self, key):
        self.manual[key] = (self.band, self.clock() + MANUAL_SECONDS)
        self.applied.pop(key, None)

    def sample(self, level, unit):
        if unit not in THRESHOLDS or not isinstance(level, (int, float)) or not math.isfinite(level) or level < 0:
            self.pending = None
            return False
        if unit != self.unit:
            self.unit = unit
            self.band = self.pending = None
        edges = THRESHOLDS[unit]
        band = self.band
        if band is not None:
            if band < len(edges) and level >= edges[band] * 1.2:
                band = bisect_right(edges, level / 1.2)
            elif band > 0 and level < edges[band - 1] * 0.8:
                band = bisect_right(edges, level / 0.8)
        else:
            band = bisect_right(edges, level)
        now = self.clock()
        if self.pending != band:
            self.pending, self.since = band, now
        if now - self.since < STABLE_SECONDS:
            return False
        self.band = band
        return True

    def target(self, key, device):
        if key in self.manual:
            band, until = self.manual[key]
            if band is None:
                # A manual input before the first reading holds in that first band.
                self.manual[key] = (self.band, until)
                return None
            if self.band == band or self.clock() < until:
                return None
            del self.manual[key]
        level = LEVELS[key][self.band]
        if self.applied.get(key) != (device, level):
            self.applied[key] = (device, level)
            return level


class AmbientBrightness:
    """Own the sensor claim only while an enabled backlight can follow it."""

    def __init__(self, runtime, refresh, *, connection=None):
        self.runtime = runtime
        self.refresh = refresh
        self.levels = LightLevels()
        self.proxy = None
        self.owner = None
        self.requested = self.claimed = self.closed = False
        self.serial = 0
        self.monitor = None
        try:
            self.monitor = Gio.File.new_for_path(str(runtime)).monitor_directory(Gio.FileMonitorFlags.NONE, None)
            self.monitor.connect('changed', self._runtime_changed)
        except GLib.Error as error:
            print(f'Ambient light session monitoring: {error.message}', file=sys.stderr)
        args = (Gio.DBusProxyFlags.NONE, None, SENSOR_SERVICE, SENSOR_PATH, SENSOR_IFACE, None, self._connected)
        if connection is None:
            Gio.DBusProxy.new_for_bus(Gio.BusType.SYSTEM, *args, Gio.DBusProxy.new_for_bus_finish)
        else:
            Gio.DBusProxy.new(connection, *args, Gio.DBusProxy.new_finish)

    def _runtime_changed(self, _monitor, file, _other, _event):
        if self.closed or file.get_basename() not in PAUSE_MARKERS or not self.requested:
            return
        if any((self.runtime / name).exists() for name in PAUSE_MARKERS):
            self._claim(False)
            self.levels.pending = None

    def _connected(self, _source, result, finish):
        try:
            proxy = finish(result)
        except GLib.Error as error:
            print(f'Ambient light sensor: {error.message}', file=sys.stderr)
            return
        if self.closed:
            return
        self.proxy = proxy
        proxy.connect('notify::g-name-owner', self._owner_changed)
        proxy.connect('g-properties-changed', self._properties_changed)
        self._owner_changed(proxy)

    def _property(self, name):
        value = self.proxy.get_cached_property(name) if self.proxy else None
        return value.unpack() if value is not None else None

    @property
    def available(self):
        return bool(self.owner and self._property('HasAmbientLight'))

    def _owner_changed(self, proxy, *_args):
        self.owner = proxy.get_name_owner()
        self.serial += 1
        self.requested = self.claimed = False
        self.levels.pending = None
        self.refresh()

    def _properties_changed(self, _proxy, changed, invalidated):
        if 'HasAmbientLight' in changed.unpack() or 'HasAmbientLight' in invalidated:
            self.refresh()

    def _claim(self, want):
        if not self.owner or want == self.requested:
            return
        self.requested, self.claimed = want, False
        self.serial += 1
        self.proxy.call('ClaimLight' if want else 'ReleaseLight', None, Gio.DBusCallFlags.NONE,
                        5000, None, self._answered, (self.serial, want))

    def _answered(self, proxy, result, request):
        serial, want = request
        try:
            proxy.call_finish(result)
        except GLib.Error as error:
            if serial == self.serial and not self.closed:
                print(f'Ambient light sensor: {error.message}', file=sys.stderr)
                # Retry on the next status update, with the session in its current state.
                self.requested = not want
            return
        if serial == self.serial and want and not self.closed:
            self.claimed = True
            self.refresh()

    def update(self, lights, enabled, *, paused):
        if self.closed:
            return {}
        for key, light in lights.items():
            if not light:
                self.reset(key)
        active = {key: light for key, light in lights.items() if light and enabled.get(key)}
        resting = (paused or any((self.runtime / name).exists()
                                for name in PAUSE_MARKERS))
        self._claim(bool(self.available and active and not resting))
        if not self.claimed:
            self.levels.pending = None
            return {}
        if not self.levels.sample(self._property('LightLevel'), self._property('LightLevelUnit')):
            return {}
        return {key: target for key, light in active.items()
                if (target := self.levels.target(key, light['device'])) is not None}

    def reset(self, key):
        self.levels.applied.pop(key, None)
        self.levels.manual.pop(key, None)

    def shutdown(self):
        self.closed = True
        if self.monitor is not None:
            self.monitor.cancel()
        self._claim(False)
        if self.proxy is not None:
            self.proxy.disconnect_by_func(self._owner_changed)
            self.proxy.disconnect_by_func(self._properties_changed)
            self.proxy = None
