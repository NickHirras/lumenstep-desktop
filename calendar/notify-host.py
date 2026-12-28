# SPDX-License-Identifier: GPL-2.0-or-later
"""The shell's own notification store without its windows, on the private bus of a test.

Reads one command a line: list, answer TITLE ACTION, dismiss TITLE, dnd, off."""
import json
import sys

from gi.repository import Gio, GLib

sys.path.insert(0, '/source/desktop')
from notifications import Store  # noqa: E402


class Host(Store):
    shown = []

    def present(self, entry, hints):
        self.shown.append(entry.summary)
        return True


store = Host()
store.start(Gio.bus_get_sync(Gio.BusType.SESSION))


def command(channel, condition):
    line = channel.readline()
    if not line:
        return False
    words = line.rstrip('\n').split('\t')
    entry = next((e for e in store.entries.values() if len(words) > 1 and e.summary == words[1]), None)
    if words[0] == 'answer':
        store.activate(entry, words[2])
    elif words[0] == 'dismiss':
        store.close(entry)
    elif words[0] == 'dnd':
        store.dnd = True
    elif words[0] == 'off':
        store.dnd = False
        store.modes['org.lumenstep.calendar'] = 'off'
    print(json.dumps({'entries': {e.summary: [e.name, e.body, sorted(e.actions)] for e in store.entries.values()},
                      'shown': store.shown}, ensure_ascii=False), flush=True)
    return True


GLib.io_add_watch(sys.stdin, GLib.IO_IN, command)
print('ready', store.owned, flush=True)
GLib.MainLoop().run()
