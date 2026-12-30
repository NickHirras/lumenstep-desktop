# SPDX-License-Identifier: GPL-2.0-or-later
"""Interactive keyboard and pointer views for the LumenStep firewall."""

import curses
from dataclasses import dataclass
import sys
import textwrap
import unicodedata

from cli import (FirewallError, PROFILES, SCOPES, app_line, app_scope, checked, duration_minutes, firewall_state,
                 on_network, pending_request, rule_line, rule_request, status_lines, terminal_text)


TABS = ('Rules', 'Connections', 'Activity', 'Apps')
ENTER = ('\n', '\r', curses.KEY_ENTER)
BACK = ('\x1b', curses.KEY_LEFT)
PASTE_START = '[200~'
PASTE_END = '\x1b[201~'

HELP = [
    '1 Rules · 2 Connections · 3 Activity · 4 Apps',
    'Up and Down or the mouse wheel select. Click a row to select it.',
    'Return, Right or double-click opens the selected item.',
    '/ filters the current list. Escape clears it.',
    'A Add allow rule · B Add block rule',
    'P Set network profile · E Turn firewall on or off',
    'C Keep a pending change · U Undo a pending change',
    'R Refresh · Q Quit',
]


@dataclass(frozen=True)
class Paste:
    text: str


def read_key(screen):
    key = screen.get_wch()
    if key != '\x1b':
        return key

    sequence = ''
    screen.timeout(35)
    try:
        for expected in PASTE_START:
            char = screen.get_wch()
            if char != expected:
                if not sequence:
                    curses.unget_wch(char)
                return key
            sequence += char
    except curses.error:
        return key
    finally:
        screen.timeout(-1)

    # Pasted keys can fill a field or filter, but cannot invoke any command.
    captured = []
    tail = ''
    while True:
        char = screen.get_wch()
        if not isinstance(char, str):
            continue
        tail += char
        if tail.endswith(PASTE_END):
            return Paste(''.join(captured) + tail[:-len(PASTE_END)])
        if len(tail) >= len(PASTE_END):
            if len(captured) < 4096:
                captured.append(tail[0])
            tail = tail[1:]


def take_cells(text, width):
    cells = 0
    for index, char in enumerate(text):
        if not unicodedata.combining(char):
            cells += 2 if unicodedata.east_asian_width(char) in 'WF' else 1
        if cells > width:
            return text[:index]
    return text


def line(screen, row, text, attr=0, column=0):
    height, width = screen.getmaxyx()
    if 0 <= row < height and column < width - 1:
        try:
            screen.addstr(row, column, take_cells(terminal_text(text), width - column - 1), attr)
        except curses.error:
            pass


def wrapped(lines, width):
    width = max(2, width)
    result = []
    for item in lines:
        for part in textwrap.wrap(terminal_text(item), width=width, replace_whitespace=False) or ['']:
            visible = take_cells(part, width)
            result.append(visible)
            while len(visible) < len(part):
                part = part[len(visible):]
                visible = take_cells(part, width)
                result.append(visible)
    return result


def scroll_key(key, offset, size, page):
    if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_PPAGE, curses.KEY_NPAGE,
               curses.KEY_HOME, curses.KEY_END):
        return {curses.KEY_UP: offset - 1, curses.KEY_DOWN: offset + 1,
                curses.KEY_PPAGE: offset - page, curses.KEY_NPAGE: offset + page,
                curses.KEY_HOME: 0, curses.KEY_END: size}[key]
    return offset


def read_panel(screen, title, lines, *, review=False, remove=False):
    offset = 0
    while True:
        height, width = screen.getmaxyx()
        parts = wrapped(lines, max(1, width - 2))
        page = max(1, height - 3)
        end = max(0, len(parts) - page)
        offset = max(0, min(offset, end))
        screen.erase()
        line(screen, 0, title, curses.A_BOLD)
        for pos, item in enumerate(parts[offset:offset + page], start=1):
            line(screen, pos, item)
        line(screen, height - 2, f'{min(offset + page, len(parts))}/{len(parts)} lines')
        hint = 'Y Apply' if review else 'D Remove' if remove else 'Enter Done'
        if offset < end:
            hint = 'Down More'
        line(screen, height - 1, f'{hint} · Esc Back')
        screen.refresh()

        key = read_key(screen)
        if key in BACK or key == 'q' or (not review and key in ENTER):
            return False
        if review and offset == end and key in ('y', 'Y'):
            return True
        if remove and offset == end and key in ('d', 'D'):
            return True
        offset = scroll_key(key, offset, end, page)


def edit_fields(screen, title, fields, values):
    current = 0
    while 0 <= current < len(fields):
        height, width = screen.getmaxyx()
        caption, note = fields[current]
        screen.erase()
        line(screen, 0, title, curses.A_BOLD)
        line(screen, 1, f'{current + 1}/{len(fields)} {caption}')
        for pos, text in enumerate(wrapped([note], max(1, width - 2))[:max(0, height - 6)], start=2):
            line(screen, pos, text)
        tail = take_cells(values[current][::-1], max(1, width - 4))[::-1]
        line(screen, height - 3, '> ' + tail, curses.A_REVERSE)
        forward = 'Review' if current == len(fields) - 1 else 'Next'
        line(screen, height - 2, f'Enter {forward} · Esc Back')
        line(screen, height - 1, 'Up Previous · Ctrl+U Clear')
        screen.refresh()

        key = read_key(screen)
        if key == '\x1b':
            return False
        if key in ENTER or key in ('\t', curses.KEY_DOWN):
            current += 1
        elif key in (curses.KEY_UP, curses.KEY_BTAB):
            current = max(0, current - 1)
        elif key in (curses.KEY_BACKSPACE, '\b', '\x7f'):
            values[current] = values[current][:-1]
        elif key == '\x15':
            values[current] = ''
        elif isinstance(key, Paste):
            values[current] = (values[current] + ''.join(char for char in key.text if char.isprintable()))[:80]
        elif isinstance(key, str) and key.isprintable() and len(values[current]) < 80:
            values[current] += key
    return True


FORM = (
    ('Port or service', 'Use a port or a service name like ssh.'),
    ('Protocol', 'Enter tcp or udp. Leave blank for the service default.'),
    ('Direction', 'Enter in, out or forward. Forward matches the translated guest destination.'),
    ('Peer', 'Enter an IP address, CIDR range or any.'),
    ('Scope', 'Enter network, home, work or all.'),
    ('Duration', 'Use a duration like 15m. Leave blank for a permanent rule.'),
    ('Name', 'Optional name, up to 80 characters.'),
)


class FirewallScreen:
    def __init__(self, screen, send):
        self.screen = screen
        self.send = send
        self.apps = []
        self.tab = 0
        self.status = {}
        self.connections = []
        self.selection = None
        self.filter = ''
        self.editing_filter = False
        self.notice = ''
        self.visible = {}
        self.tab_positions = {}
        self.page = 1
        self.refresh(select_first=True)

    def rows(self):
        if self.tab == 0:
            rows = [(rule['id'], rule_line(rule)) for rule in self.status.get('rules', [])]
        elif self.tab == 3:
            rows = [(item['id'], app_line(item)) for item in self.apps]
        else:
            values = self.connections if self.tab == 1 else self.status.get('events', [])
            rows = [(str(index), value) for index, value in enumerate(values)]
        query = self.filter.casefold()
        return [(key, text) for key, text in rows if query in f'{text} {key}'.casefold()]

    def refresh(self, *, select_first=False):
        try:
            self.status = checked(self.send, {'op': 'status'})
        except (FirewallError, OSError) as exc:
            self.notice = str(exc)
        if self.tab == 3:
            self.apps = []
            try:
                inventory = checked(self.send, {'op': 'apps'})
                self.apps = inventory['apps']
                if not self.notice and inventory.get('appsNote'):
                    self.notice = inventory['appsNote']
            except (FirewallError, OSError) as exc:
                self.notice = str(exc)
        if self.tab == 1:
            try:
                result = checked(self.send, {'op': 'connections'})
                self.connections = result.get('connections', [])
            except (FirewallError, OSError) as exc:
                self.notice = str(exc)
        rows = self.rows()
        if select_first:
            self.selection = rows[0][0] if rows else None
        elif self.selection not in {key for key, _ in rows}:
            self.selection = None

    def draw(self):
        screen = self.screen
        height, width = screen.getmaxyx()
        screen.erase()
        state = firewall_state(self.status) if self.status else 'Unavailable'
        line(screen, 0, f'Firewall · {state}', curses.A_BOLD)
        line(screen, 1, status_lines(self.status)[1] if self.status else 'R Refresh')
        tabs = TABS if width >= 46 else ('R', 'IP', 'Log', 'App')
        self.tab_positions = {}
        column = 0
        for index, name in enumerate(tabs):
            text = f'{index + 1} {name}'
            attr = curses.A_REVERSE if index == self.tab else curses.A_NORMAL
            line(screen, 2, text, attr, column)
            self.tab_positions.update({position: index for position in range(column, column + len(text))})
            column += len(text) + 2
        rows = self.rows()
        self.page = max(1, height - 5)
        index = next((i for i, row in enumerate(rows) if row[0] == self.selection), -1)
        offset = max(0, index - self.page + 1)
        self.visible = {}
        if not rows:
            empty = ('No firewall rules.', 'No IP sockets.', 'No recent activity.', 'No apps found.')[self.tab]
            line(screen, 3, 'No matching items.' if self.filter else empty)
        for y, (key, text) in enumerate(rows[offset:offset + self.page], start=3):
            self.visible[y] = key
            selected = key == self.selection
            line(screen, y, ('> ' if selected else '  ') + text, curses.A_REVERSE if selected else 0)
        detail = f'Filter /{self.filter}' if self.editing_filter or self.filter else self.notice
        if self.status.get('pending') and not self.editing_filter and not self.filter:
            if not detail or detail == 'Firewall updated.':
                detail = 'C Keep · U Undo'
        line(screen, height - 2, detail)
        line(screen, height - 1, '? Help / Filter Q Quit')
        screen.refresh()

    def change(self, title, review_lines, payload):
        if not read_panel(self.screen, title, review_lines, review=True):
            return False
        # Authentication may need the owner's terminal. Restore the view after it returns.
        curses.def_prog_mode()
        curses.endwin()
        try:
            result = checked(self.send, payload)
            if payload['op'] == 'app':
                self.notice = app_scope(payload['id'])
            else:
                self.status = result
                self.notice = 'Firewall updated.'
        except (FirewallError, OSError) as exc:
            self.notice = str(exc)
        finally:
            curses.reset_prog_mode()
            self.screen.clearok(True)
        self.refresh()
        return True

    def edit_rule(self, action):
        values = ['', '', 'in', 'any', 'network', '15m', '']
        while edit_fields(self.screen, f'Add {action} rule', FORM, values):
            try:
                port, protocol, direction, peer, scope, duration, label = values
                protocol = protocol.strip().lower()
                direction = direction.strip().lower()
                scope = scope.strip().lower()
                if protocol and protocol not in ('tcp', 'udp'):
                    raise FirewallError('Choose TCP or UDP.')
                if direction not in ('in', 'out', 'forward') or scope not in SCOPES:
                    raise FirewallError('Choose a valid direction and network scope.')
                payload = rule_request(action, port.strip(), protocol=protocol or None,
                                       direction=direction, peer=peer, scope=scope, label=label,
                                       minutes=duration_minutes(duration.strip()) if duration.strip() else 0)
                if scope == 'network':
                    payload = on_network(payload, self.status)
            except FirewallError as exc:
                read_panel(self.screen, 'Check the rule', [str(exc)])
                continue

            details = [rule_line(payload),
                       f"Duration {payload['minutes']} minutes" if payload['minutes'] else 'Permanent rule']
            if scope == 'network':
                details += [f"Network {self.status.get('network') or payload['uuid']}",
                            f"Network ID {payload['uuid']}"]
            if self.change(f'Add {action} rule?', details, payload):
                return

    def rule_details(self):
        rule = next((rule for rule in self.status.get('rules', []) if rule['id'] == self.selection), None)
        if rule is None:
            return
        details = [rule_line(rule), f"Rule ID {rule['id']}"]
        if rule.get('uuid'):
            details.append(f"Network ID {rule['uuid']}")
        removable = not self.status.get('pending') or self.can_stop_sharing(rule)
        if read_panel(self.screen, 'Firewall rule', details, remove=removable):
            self.remove(rule)

    def open_selection(self):
        if self.tab == 0:
            self.rule_details()
        elif self.tab == 3:
            item = next((app for app in self.apps if app['id'] == self.selection), None)
            if not item:
                return
            if not item.get('editable', True):
                read_panel(self.screen, 'App network access', [app_line(item)])
                return
            action = 'Block' if item['allowed'] else 'Restore'
            title = action + ' network access?'
            if item.get('kind') == 'native':
                title = 'Run offline by default?' if item['allowed'] else 'Launch normally by default?'
            self.change(title, [item['name'], item['id'], app_scope(item['id'])],
                        {'op': 'app', 'id': item['id'], 'allowed': not item['allowed']})
        else:
            item = next((text for key, text in self.rows() if key == self.selection), None)
            if item is not None:
                read_panel(self.screen, ('IP socket' if self.tab == 1 else 'Firewall activity'), [item])

    @staticmethod
    def can_stop_sharing(rule):
        return bool(rule.get('expires') and rule['action'] == 'allow')

    def remove(self, rule):
        if self.status.get('pending') and not self.can_stop_sharing(rule):
            self.notice = 'Keep or undo the pending firewall change first.'
            return
        self.change('Remove firewall rule?', [rule_line(rule), f"Rule ID {rule['id']}"],
                    {'op': 'remove', 'id': rule['id']})

    def change_profile(self):
        fields = [('Profile', 'Choose public, home or work.')]
        values = [self.status.get('profile', 'public')]
        while edit_fields(self.screen, 'Network profile', fields, values):
            profile = values[0].strip().lower()
            if profile not in PROFILES:
                read_panel(self.screen, 'Check the profile', ['Choose Public, Home or Work.'])
                continue
            payload = on_network({'op': 'profile', 'profile': profile}, self.status)
            details = [f"Network {self.status.get('network') or payload['uuid']}",
                       f"Network ID {payload['uuid']}", f'New profile {profile.title()}',
                       'This changes which profile rules apply on the network.']
            if self.change('Set network profile?', details, payload):
                return

    def perform(self, key):
        if self.status.get('pending') and key not in ('c', 'd', 'u'):
            raise FirewallError('Keep or undo the pending firewall change first.')
        if key in ('a', 'b'):
            self.edit_rule('allow' if key == 'a' else 'block')
        elif key == 'e':
            enabled = self.status.get('enabled')
            op = 'disable' if enabled else 'enable'
            title = 'Turn firewall off?' if enabled else 'Turn firewall on?'
            detail = ('Firewall rules will stop filtering traffic on all networks.' if enabled else
                      'Firewall rules will apply and unsolicited incoming traffic is blocked by default.')
            self.change(title, [detail], {'op': op})
        elif key == 'd' and self.tab == 0:
            rule = next((rule for rule in self.status.get('rules', []) if rule['id'] == self.selection), None)
            if rule:
                self.remove(rule)
        elif key == 'p':
            self.change_profile()
        elif key in ('c', 'u'):
            keep = key == 'c'
            payload = pending_request('confirm' if keep else 'undo', self.status)
            detail = ('Keep the pending firewall settings.' if keep else
                      'Restore the firewall settings from before the pending change.')
            self.change('Keep firewall change?' if keep else 'Undo firewall change?',
                        [detail, *status_lines(self.status)], payload)

    def handle_filter(self, key):
        if key in ENTER or key == '\x1b':
            self.editing_filter = False
        if key == '\x1b' or key == '\x15':
            self.filter = ''
        elif key in (curses.KEY_BACKSPACE, '\b', '\x7f'):
            self.filter = self.filter[:-1]
        elif isinstance(key, Paste):
            self.filter = (self.filter + ''.join(char for char in key.text if char.isprintable()))[:80]
        elif isinstance(key, str) and key.isprintable() and len(self.filter) < 80:
            self.filter += key
        rows = self.rows()
        if self.selection not in {row[0] for row in rows}:
            self.selection = rows[0][0] if rows else None

    def handle_mouse(self):
        try:
            _, x, y, _, event = curses.getmouse()
        except curses.error:
            return
        if event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
            if y == 2 and x in self.tab_positions:
                self.switch_tab(self.tab_positions[x])
            if y in self.visible:
                self.selection = self.visible[y]
                if event & curses.BUTTON1_DOUBLE_CLICKED:
                    self.open_selection()
        elif event & getattr(curses, 'BUTTON4_PRESSED', 0):
            self.move(curses.KEY_UP)
        elif event & getattr(curses, 'BUTTON5_PRESSED', 0):
            self.move(curses.KEY_DOWN)

    def move(self, key):
        rows = self.rows()
        if rows:
            index = next((i for i, row in enumerate(rows) if row[0] == self.selection), 0)
            moved = scroll_key(key, index, len(rows) - 1, self.page) if self.selection is not None else 0
            self.selection = rows[min(len(rows) - 1, max(0, moved))][0]

    def switch_tab(self, index):
        self.tab = index
        self.filter = ''
        self.refresh(select_first=True)

    def loop(self):
        while True:
            self.draw()
            key = read_key(self.screen)
            if self.editing_filter:
                self.handle_filter(key)
            elif key in ('q', 'Q') or (key == '\x1b' and not self.filter):
                return 0
            elif key in ('1', '2', '3', '4'):
                self.switch_tab(int(key) - 1)
            elif key in ('r', 'R'):
                self.notice = ''
                self.refresh()
            elif key == '/':
                self.editing_filter = True
            elif key == '\x1b':
                self.filter = ''
            elif key == '?':
                read_panel(self.screen, 'Firewall keys', [*HELP, 'D Remove selected rule'])
            elif key == curses.KEY_MOUSE:
                self.handle_mouse()
            elif key in ENTER or key == curses.KEY_RIGHT:
                self.open_selection()
            elif isinstance(key, str) and key.lower() in ('a', 'b', 'c', 'd', 'e', 'p', 'u') and self.status:
                self.notice = ''
                try:
                    self.perform(key.lower())
                except (FirewallError, OSError) as exc:
                    self.notice = str(exc)
            elif not isinstance(key, Paste):
                self.move(key)


def run(send):
    if not sys.stdin.isatty() or not sys.stdout.isatty():
        raise FirewallError('Open a terminal to use the interactive firewall.')

    def start(screen):
        curses.set_escdelay(45)
        curses.mousemask(curses.ALL_MOUSE_EVENTS)
        try:
            curses.curs_set(0)
        except curses.error:
            pass
        sys.stdout.write('\x1b[?2004h')
        sys.stdout.flush()
        try:
            return FirewallScreen(screen, send).loop()
        finally:
            sys.stdout.write('\x1b[?2004l')
            sys.stdout.flush()

    return curses.wrapper(start)
