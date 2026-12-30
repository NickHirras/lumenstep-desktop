# SPDX-License-Identifier: GPL-2.0-or-later
"""Apps that Activity Monitor paused: their windows are put away, and opening one wakes the app.

A paused app reads nothing the compositor sends it. A pointer that crosses its window fills the connection
within seconds, and the compositor then drops the app with all its work. So no window of a paused app stays on
the screen, and when one comes back, from the Dock or the switcher or however else, the app runs again first.

Nothing here ticks. It listens to the window list only while something is paused.
"""
import os
import signal
import sys

MANAGER = ('org.freedesktop.systemd1', '/org/freedesktop/systemd1', 'org.freedesktop.systemd1.Manager')


_bus = None


def thaw(unit):
    """Ask this account's systemd to let a unit run again, without waiting for the answer."""
    global _bus
    from gi.repository import Gio, GLib
    # Kept, or a connection that nothing else holds closes before the call has left.
    _bus = _bus or Gio.bus_get_sync(Gio.BusType.SESSION, None)
    _bus.call(*MANAGER, 'ThawUnit', GLib.Variant('(s)', (unit,)), None, Gio.DBusCallFlags.NO_AUTO_START,
              4000, None, None)


class PausedApps:
    def __init__(self, switcher, wake=thaw, resume=os.kill):
        self.switcher, self.wake, self.resume = switcher, wake, resume
        self.held = {}          # of a process: its unit, or '' for one that was stopped by itself
        self.hiding = set()     # windows that were asked to leave and may not have yet
        self.listening = False

    def pause(self, unit, pids, done):
        """Put the windows of `pids` away, then call `done`. The caller pauses them after that."""
        pids = {pid for pid in pids if pid > 1 and pid != os.getpid()}

        def hide(windows):
            for window in windows or []:
                if window.get('pid') in pids and not window.get('minimized'):
                    self.hiding.add(window.get('id'))
                    self.switcher.minimize_view(window.get('id'))
            for pid in pids:
                self.held[pid] = unit
            self._listen()
            done()

        self.switcher.snapshot_session(hide)

    def resumed(self, unit, pids=()):
        """Activity Monitor let it run again itself."""
        for pid in [pid for pid, held in self.held.items() if (held == unit if unit else pid in pids)]:
            self._forget(pid)
        self._listen()

    def _forget(self, pid):
        self.held.pop(pid, None)

    def _listen(self):
        if not self.held:
            self.hiding.clear()
        if bool(self.held) == self.listening:
            return
        self.listening = bool(self.held)
        if self.listening:
            self.switcher.add_windows_listener(self.windows_changed)
        else:
            self.switcher.remove_windows_listener(self.windows_changed)

    def windows_changed(self, windows):
        for pid in [pid for pid in self.held if not os.path.exists(f'/proc/{pid}')]:
            self._forget(pid)
        # A list from before a window left still shows it, and says nothing yet.
        self.hiding &= {window.get('id') for window in windows if not window.get('minimized')}
        shown = set()
        for window in windows:
            pid = window.get('pid') or self.switcher._pid_by_id.get(window.get('id'))
            if pid in self.held and not window.get('minimized') and window.get('id') not in self.hiding:
                shown.add(pid)
        for pid in shown:
            unit = self.held.get(pid)
            if unit is None:
                continue
            try:
                if unit:
                    self.wake(unit)
                else:
                    self.resume(pid, signal.SIGCONT)
            except Exception as problem:      # It stays paused. Activity Monitor can still resume it.
                print(f'paused_apps: could not wake {unit or pid}: {problem}', file=sys.stderr)
            self.resumed(unit, (pid,))
        self._listen()
