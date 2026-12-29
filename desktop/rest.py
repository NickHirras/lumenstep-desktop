# SPDX-License-Identifier: GPL-2.0-or-later
"""Let the shell's checks of last resort rest while nothing happens.

Files, windows and services say when they change, and the shell acts on that at once. Once a second it also looks
at everything itself, in case something went unsaid. On a desktop that nobody touches, that look is most of what
the shell does, so it then comes every ten seconds. Anything that happens brings back the look each second.
"""
import time
import traceback

AWAKE_SECONDS = 5
REST_SECONDS = 10


class Seconds:
    """One timer for every check, so that they wake the computer together."""

    def __init__(self, clock=time.monotonic, minute=lambda: int(time.time() // 60)):
        self.clock, self.minute = clock, minute
        self.allowed = False
        self.awake_until = 0.0
        self.looked = 0.0, 0
        self.checks = {}
        self.timer = self.last = 0

    def allow(self, allowed=True):
        """Rest only in a shell whose events call `stir`. Anywhere else each look happens."""
        self.allowed = allowed
        self.stir()

    def stir(self):
        """Something happened. Call it on the main loop."""
        self.awake_until = self.clock() + AWAKE_SECONDS

    def resting(self):
        return self.allowed and self.clock() >= self.awake_until

    def every_second(self, look, *, busy=None, always=False):
        """Call `look` each second. At rest only `always` ones are, and nothing rests while `busy()` is true."""
        from gi.repository import GLib
        self.last += 1
        self.checks[self.last] = look, busy, always
        if not self.timer:
            self.timer = GLib.timeout_add_seconds(1, self.tick)
        return self.last

    def stop(self, check):
        self.checks.pop(check, None)
        if not self.checks and self.timer:
            from gi.repository import GLib
            GLib.source_remove(self.timer)
            self.timer = 0

    def tick(self):
        if self.resting() and any(busy and busy() for _, busy, _ in self.checks.values()):
            self.stir()
        now, minute = self.clock(), self.minute()
        # The clock on the panel changes on time.
        due = not self.resting() or now - self.looked[0] >= REST_SECONDS - .5 or minute != self.looked[1]
        if due:
            self.looked = now, minute
        for look, _busy, always in list(self.checks.values()):
            if due or always:
                try:
                    look()
                except Exception:
                    traceback.print_exc()   # The others still count on this second.
        return True


_seconds = Seconds()
allow, stir, resting = _seconds.allow, _seconds.stir, _seconds.resting
every_second, stop = _seconds.every_second, _seconds.stop
