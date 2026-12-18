# SPDX-License-Identifier: GPL-2.0-or-later
"""Session notification store, delivery policy and freedesktop bus endpoint."""
from dataclasses import dataclass
from datetime import datetime
import json
import os
from pathlib import Path
import re
import tempfile
import time

from gi.repository import Gio, GLib


def _tokens():
    here = Path(__file__).resolve().parent
    for path in (here / 'tokens.json', here.parent / 'docs/hig/tokens.json',
                 Path('/opt/lumen/tokens.json')):
        if path.is_file():
            return json.loads(path.read_text())
    raise FileNotFoundError('Missing LumenStep design tokens')


TOKENS = _tokens()
POLICY = TOKENS['notification']
NAME = 'org.freedesktop.Notifications'
PATH = '/org/freedesktop/Notifications'
UNKNOWN = 'unidentified'
MAIL = 'org.lumenstep.mail'
MODES = ('panel', 'history', 'off')
MAX_SENDER = 256
MAX_PERSISTENT = 512
MAX_SOURCES = 512
HINTS = {
    'desktop-entry': 's', 'urgency': 'y', 'category': 's', 'resident': 'b',
    'transient': 'b', 'suppress-sound': 'b', 'value': 'i',
    'x-lumenstep-account': 's', 'x-lumenstep-conversation': 's',
    'x-lumenstep-message': 's', 'x-lumenstep-job': 's', 'x-lumenstep-reminder': 's',
}
INTERFACE = Gio.DBusNodeInfo.new_for_xml(f"""
<node><interface name="{NAME}">
 <method name="GetServerInformation">
  <arg type="s" direction="out"/><arg type="s" direction="out"/>
  <arg type="s" direction="out"/><arg type="s" direction="out"/>
 </method>
 <method name="GetCapabilities"><arg type="as" direction="out"/></method>
 <method name="Notify">
  <arg type="s"/><arg type="u"/><arg type="s"/><arg type="s"/><arg type="s"/>
  <arg type="as"/><arg type="a{{sv}}"/><arg type="i"/><arg type="u" direction="out"/>
 </method>
 <method name="CloseNotification"><arg type="u"/></method>
 <signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
 <signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
</interface></node>""").interfaces[0]


def desktop_info(key):
    if not isinstance(key, str) or not re.fullmatch(r'[A-Za-z0-9_+-][A-Za-z0-9._+-]{0,199}', key):
        return None
    try:
        return Gio.DesktopAppInfo.new(key + '.desktop')
    except TypeError:  # PyGObject maps a missing desktop file to a NULL constructor.
        return None


def clean(text, limit=256):
    return ' '.join(text[:limit].split())


@dataclass
class Entry:
    id: int
    owner: str | None
    source: str
    name: str
    summary: str
    body: str
    actions: dict
    when: datetime
    stable: tuple
    attention: bool
    seen: bool
    persistent: bool
    resident: bool
    transient: bool
    timer: int = 0
    mail_target: tuple = ()

    @property
    def section(self):
        return 'Needs attention' if self.attention else 'Earlier' if self.seen else 'New'

    @property
    def group(self):
        if self.mail_target:
            return (None, *self.stable[:3])
        return (self.owner if self.source == UNKNOWN else self.source, *self.stable[:3])


class Store:
    """The main loop owns all mutations. A replacement creates a fresh snapshot identity."""
    def __init__(self, profile=None):
        self.profile = profile
        self.entries = {}
        self.serial = 0
        self.names = {}
        self.modes = {}
        self.chime = True
        self.dnd = False
        self.next_cue = 0
        self.silence = {}
        self.owned = False
        if profile:
            try:
                data = json.loads(profile.read_text())
                self.chime = data.get('chime') is not False
                self.dnd = data.get('dnd') is True
                for key, mode in list(data['modes'].items())[:MAX_SOURCES]:
                    if key == MAIL and mode in MODES:
                        self.names[key] = 'Mail'
                        self.modes[key] = mode
                    elif mode in MODES and (info := desktop_info(key)):
                        self.names[key] = clean(info.get_display_name(), 64)
                        self.modes[key] = mode
                    elif key == UNKNOWN and mode in MODES:
                        self.names[key] = 'Other applications'
                        self.modes[key] = mode
            except (OSError, ValueError, KeyError, AttributeError):
                pass

    def preferences(self):
        return dict(chime=self.chime, apps=[
            dict(id=k, name=self.names[k], mode=self.modes.get(k, 'panel'))
            for k in sorted(self.names, key=lambda k: self.names[k].casefold())])

    def set_preference(self, key, value):
        modes = dict(self.modes)
        if key in ('chime', 'dnd'):
            if type(value) is not bool:
                raise ValueError('Expected a switch value')
        elif key in self.names and value in MODES:
            modes[key] = value
        else:
            raise ValueError('Unknown notification preference')
        data = dict(chime=self.chime, dnd=self.dnd, modes=modes)
        if key in ('chime', 'dnd'):
            data[key] = value
        if self.profile:
            self.profile.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile(dir=self.profile.parent, mode='w', delete=False) as f:
                try:
                    json.dump(data, f)
                    f.flush()
                    os.replace(f.name, self.profile)
                finally:
                    Path(f.name).unlink(missing_ok=True)
        self.chime, self.dnd, self.modes = data['chime'], data['dnd'], modes
        self.changed()

    def source(self, hints):
        # A desktop entry is a presentation hint, never authority to replace,
        # withdraw, obtain priority or run commands. Ignore sender-supplied paths.
        key = hints.get('desktop-entry', '').removesuffix('.desktop')
        if key and key not in (UNKNOWN, 'chime', 'dnd') and (key in self.names or len(self.names) < MAX_SOURCES):
            if key not in self.names and (info := desktop_info(key)):
                self.names[key] = clean(info.get_display_name(), 64)
            if key in self.names:
                return key
        self.names[UNKNOWN] = 'Other applications'
        return UNKNOWN

    def notify(self, owner, app, replace, icon, summary, body, actions, hints, timeout):
        previous = self.entries.get(replace)
        if replace and (not previous or previous.owner != owner):
            raise ValueError('No such notification for this sender')
        source = self.source(hints)
        mode = self.modes.get(source, 'panel')
        urgency = hints.get('urgency', 1)
        attention = urgency == 2
        quiet = not attention and (urgency == 0 or 'value' in hints)
        resident = hints.get('resident', False)
        persistent = timeout == 0 or resident or (attention and timeout < 0)
        stable = ()
        for kind in ('job', 'reminder', 'conversation'):
            item = hints.get('x-lumenstep-' + kind)
            account = hints.get('x-lumenstep-account', '')
            message = hints.get('x-lumenstep-message', '') if kind == 'conversation' else ''
            if item and max(map(len, (item, account, message))) <= 256:
                stable = (account, kind, item, message)
                if not previous and (kind != 'conversation' or message):
                    previous = next((e for e in self.entries.values()
                                     if e.owner == owner and e.source == source and e.stable == stable), None)
                break
        if mode != 'off':
            if not previous and sum(e.owner == owner for e in self.entries.values()) >= MAX_SENDER:
                raise OverflowError
            if persistent and sum(e.persistent and e is not previous for e in self.entries.values()) >= MAX_PERSISTENT:
                raise OverflowError
        if previous:
            ident = previous.id
            self._remove(previous)
        else:
            ident = self.next_id()
        if mode == 'off':
            self.signal(owner, 'NotificationClosed', '(uu)', ident, 4)
            self.changed()
            return ident

        name = self.names[source] if source != UNKNOWN else clean(app, 64) or 'Application'
        commands = {k: clean(v, 80) for k, v in zip(actions[:32:2], actions[1:32:2])
                    if 0 < len(k) <= 256}
        entry = Entry(ident, owner, source, name, clean(summary, 512), body[:8192], commands,
                      datetime.now(), stable, attention, quiet or bool(previous and previous.seen),
                      persistent, resident, hints.get('transient', False))
        self.insert(entry, hints, timeout, mode, not previous and not quiet and 'value' not in hints)
        return ident

    def next_id(self):
        while True:
            self.serial = self.serial % 0xffffffff + 1
            if self.serial not in self.entries:
                return self.serial

    def mail_arrival(self, source, account, row):
        # The internal action is never selected by a bus name, hint or desktop ID.
        mode = self.modes.get(MAIL, 'panel')
        target = (source, row['id'])
        if mode == 'off' or any(e.mail_target == target for e in self.entries.values()):
            return
        self.names[MAIL] = 'Mail'
        stable = (source, 'conversation', row.get('thread') or '', row['id'])
        sender = clean(row.get('subtitle') or '', 200)
        entry = Entry(self.next_id(), None, MAIL, 'Mail', clean(row['title'], 240),
                      ' · '.join(filter(None, (clean(account, 160), sender))),
                      {'default': 'Open in Mail'}, datetime.now(), stable,
                      False, False, False, False, False, mail_target=target)
        self.insert(entry, {'category': 'email.arrived'}, -1, mode, True)

    def insert(self, entry, hints, timeout, mode, announce):
        self.entries[entry.id] = entry
        if timeout > 0:
            entry.timer = GLib.timeout_add(timeout, self.expire, entry)
        elif timeout < 0 and entry.transient and not entry.persistent:
            entry.timer = GLib.timeout_add(TOKENS['time']['notification'], self.expire, entry)
        ordinary = [e for e in self.entries.values() if not e.persistent]
        if len(ordinary) > POLICY['historyEntries']:
            self.close(next((e for e in ordinary if e.seen), ordinary[0]), 1)
        self.changed()
        if announce and self.live(entry):
            self.offer(entry, hints, mode)

    def offer(self, entry, hints, mode):
        now = time.monotonic()
        key = entry.source
        until = now + POLICY['sourceQuiet'] / 1000
        if now < self.silence.get(key, 0):
            self.silence[key] = until
        elif (now >= self.next_cue and mode == 'panel' and not self.dnd
              and self.present(entry, hints)):
            self.silence[key] = until
            self.next_cue = now + POLICY['cooldown'] / 1000

    def counts(self):
        attention, new = set(), set()
        for entry in self.entries.values():
            if entry.attention:
                attention.add(entry.group)
            elif not entry.seen:
                new.add(entry.group)
        return len(attention), len(new)

    def live(self, entry):
        return self.entries.get(entry.id) is entry

    def activate(self, entry, key):
        if not self.live(entry) or key not in entry.actions:
            return False
        self.signal(entry.owner, 'ActionInvoked', '(us)', entry.id, key)
        entry.seen = True
        if not entry.resident:
            self.close(entry, 2)
        else:
            self.changed()
        return True

    def expire(self, entry):
        entry.timer = 0
        self.close(entry, 1)
        return False

    def _remove(self, entry):
        if entry.timer:
            GLib.source_remove(entry.timer)
            entry.timer = 0
        del self.entries[entry.id]

    def close(self, entry, reason=2):
        if self.live(entry):
            self._remove(entry)
            self.signal(entry.owner, 'NotificationClosed', '(uu)', entry.id, reason)
            self.changed()

    def changed(self):
        pass

    def present(self, entry, hints):
        return False

    def signal(self, owner, event, signature, *args):
        if self.owned and owner is not None:
            self.bus.emit_signal(owner, PATH, NAME, event, GLib.Variant(signature, args))

    def start(self, bus):
        self.bus = bus
        # No replacement, no queue and no activation of a competing service.
        bus.signal_subscribe('org.freedesktop.DBus', 'org.freedesktop.DBus', 'NameOwnerChanged',
                             '/org/freedesktop/DBus', None, Gio.DBusSignalFlags.NONE, self.owner_changed)
        self.acquire()

    def acquire(self):
        reply = self.bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus',
                                   'org.freedesktop.DBus', 'RequestName',
                                   GLib.Variant('(su)', (NAME, 4)), GLib.VariantType.new('(u)'),
                                   Gio.DBusCallFlags.NONE, 1000, None)
        if reply.unpack()[0] == 1:
            self.bus.register_object(PATH, INTERFACE, self.call)
            self.owned = True
            self.changed()

    def owner_changed(self, bus, sender, path, interface, signal, params):
        name, old, new = params.unpack()
        if name == NAME and not new and not self.owned:
            self.acquire()
        elif name.startswith(':') and not new:
            for entry in list(self.entries.values()):
                if entry.owner == name and entry.actions:
                    entry.actions.clear()
                    self.changed()

    def call(self, bus, sender, path, interface, method, params, invocation):
        try:
            if method == 'GetCapabilities':
                result = GLib.Variant('(as)', (['actions', 'body'],))
            elif method == 'GetServerInformation':
                result = GLib.Variant('(ssss)', ('LumenStep', 'LumenStep', '1', '1.2'))
            elif method == 'Notify':
                # Never unpack large inline image buffers or arbitrary nested variants.
                raw = params.get_child_value(6)
                hints = {}
                for key, signature in HINTS.items():
                    val = raw.lookup_value(key, GLib.VariantType.new(signature))
                    if val is not None:
                        hints[key] = val.unpack()
                fields = [params.get_child_value(i).unpack() for i in range(5)]
                commands = params.get_child_value(5)
                actions = [commands.get_child_value(i).unpack() for i in range(min(commands.n_children(), 32))]
                ident = self.notify(sender, *fields, actions, hints, params.get_child_value(7).unpack())
                result = GLib.Variant('(u)', (ident,))
            else:
                entry = self.entries.get(params.unpack()[0])
                if not entry or sender != entry.owner:
                    raise ValueError('No such notification for this sender')
                self.close(entry, 3)
                result = None
            invocation.return_value(result)
        except ValueError as error:
            invocation.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs', str(error))
        except OverflowError:
            invocation.return_dbus_error('org.freedesktop.DBus.Error.LimitsExceeded',
                                         'Too many outstanding notifications')
