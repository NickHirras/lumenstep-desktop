# SPDX-License-Identifier: GPL-2.0-or-later
"""What the person just set outranks an older reading of the hardware.

A slider or switch moves at once and the hardware follows a moment later. A
reading taken in between still holds the old value, and showing it would throw
the control back and then forward again. Every surface that shows a hardware
value (the panel, Quick Settings, System Settings and the keys) asks one
LiveValues what to show, so they agree with each other and with the person.

The chosen value stays until one of these, and the hardware's own value is
shown from then on:

* a reading taken after the write agrees with it, or rounds it;
* the write fails;
* it has waited long enough. The hardware kept another value.
"""
import time

WRITE_EVERY_MS = 40    # A drag writes this often, and always writes where it ends.
SETTLE_MS = 200        # A reading sooner than this after a write may predate it.
GIVE_UP_MS = 1000      # valueSettle in docs/hig/tokens.json: the hardware is right after this, whatever was asked.
SWITCH_GIVE_UP_MS = 8000   # Radios answer slowly. Their writes report a failure.


def _timeout_add(delay, action, *args):
    from gi.repository import GLib
    return GLib.timeout_add(delay, action, *args)


def _source_remove(source):
    from gi.repository import GLib
    GLib.source_remove(source)


class _Choice:
    __slots__ = ('value', 'device', 'within', 'give_up', 'at', 'send', 'unsent', 'write_timer', 'look_timer')

    def __init__(self):
        self.send = None
        self.unsent = False
        self.write_timer = self.look_timer = 0


class LiveValues:
    """Call from the main loop only."""

    def __init__(self, look=None, *, clock=time.monotonic, later=_timeout_add, cancel=_source_remove):
        # look(key) reads the hardware again and shows the result everywhere.
        self.look = look or (lambda key: None)
        self._clock, self._later, self._cancel = clock, later, cancel
        self._choices = {}

    def _choose(self, key, value, device, within, give_up):
        choice = self._choices.get(key)
        if choice is not None and choice.device != device:
            self.forget(key)
            choice = None
        if choice is None:
            choice = self._choices[key] = _Choice()
            choice.at = float('-inf')
        choice.value, choice.device, choice.within, choice.give_up = value, device, within, give_up
        return choice

    def write(self, key, value, send, *, device='', within=0, give_up=GIVE_UP_MS):
        """Show value now and pass it to send(value), evenly during a drag."""
        choice = self._choose(key, value, device, within, give_up)
        choice.send, choice.unsent = send, True
        if choice.write_timer:
            return
        wait = WRITE_EVERY_MS - (self._clock() - choice.at) * 1000
        if wait <= 0:
            self._send(key)
        else:
            choice.write_timer = self._later(max(1, round(wait)), self._send, key)

    def expect(self, key, value, *, device='', within=0, give_up=SWITCH_GIVE_UP_MS):
        """Show value now. The caller writes it, and calls failed() if that fails."""
        choice = self._choose(key, value, device, within, give_up)
        if choice.write_timer:
            self._cancel(choice.write_timer)
            choice.write_timer = 0
        choice.unsent = False
        choice.at = self._clock()
        self._look_later(key, choice, SETTLE_MS)

    def _send(self, key):
        choice = self._choices.get(key)
        if choice is None:
            return False
        choice.write_timer = 0
        if choice.unsent:
            choice.unsent = False
            choice.at = self._clock()
            self._look_later(key, choice, SETTLE_MS)
            choice.send(choice.value)
        return False

    def _look_later(self, key, choice, delay):
        if choice.look_timer:
            self._cancel(choice.look_timer)
        choice.look_timer = self._later(delay + 10, self._look, key)

    def _look(self, key):
        choice = self._choices.get(key)
        if choice is None:
            return False
        choice.look_timer = 0
        waited = (self._clock() - choice.at) * 1000
        if waited < choice.give_up:
            # Nothing else may read before the choice runs out.
            self._look_later(key, choice, max(1, round(choice.give_up - waited)))
        self.look(key)
        return False

    def shown(self, key, reading, *, device='', taken=None):
        """The value to show for this reading, which was taken now unless told otherwise."""
        choice = self._choices.get(key)
        if choice is None:
            return reading
        if choice.device != device:
            # Another device answers now. What was asked of the last one is over.
            self.forget(key)
            return reading
        if choice.unsent:
            return choice.value
        waited = ((self._clock() if taken is None else taken) - choice.at) * 1000
        agrees = reading == choice.value or (
            choice.within and reading is not None and abs(reading - choice.value) <= choice.within)
        if waited >= choice.give_up or (agrees and waited >= SETTLE_MS):
            self.forget(key)
            return reading
        return choice.value

    def chosen(self, key):
        """Whether the person's value still stands in for the hardware's."""
        return key in self._choices

    def forget(self, key):
        choice = self._choices.pop(key, None)
        if choice is not None:
            for timer in (choice.write_timer, choice.look_timer):
                if timer:
                    self._cancel(timer)

    def failed(self, key, value):
        """The write of value failed. A later choice still stands."""
        choice = self._choices.get(key)
        if choice is not None and choice.value == value and not choice.unsent:
            self.forget(key)

    def close(self):
        for key in list(self._choices):
            self.forget(key)
