# SPDX-License-Identifier: GPL-2.0-or-later
"""Today, a private, local agenda and productivity panel."""
import curses
from dataclasses import dataclass
from datetime import datetime, timedelta
import os
from pathlib import Path
import re
import time

import clock_format
import console_board
import console_cli
from console_home import _fetch, _fit, _hidden
import console_lists as lists
from console_rich import clip, width, wrap
import console_storage as storage
import console_today_service as service
import console_today_sources as sources

_SECTIONS = {'today': 'Today', 'tomorrow': 'Tomorrow', 'prep': 'Meeting prep',
             'tasks': 'Outstanding tasks', 'reminders': 'Reminders', 'focus': 'Focus',
             'unread': 'Unread mail', 'inbox': 'Notifications'}
_TITLES = dict(_SECTIONS, mail='Local mail', overview='Today')
_ERRORS = (ValueError, OSError, RuntimeError, OverflowError, KeyError, TypeError)
_USAGE = 'Use /today, /today tomorrow, prep, tasks, reminders, focus, unread or mail.'
_TIME = re.compile(r'(.+?) (?:(today|tomorrow) )?at (\d{1,2})(?::([0-5]\d))? *(am|pm)?(?: (today|tomorrow))?', re.I)


def request(raw):
    """Recognize complete local requests before generic Find or optional model routing."""
    if not raw or raw.startswith('/') or not raw.isprintable() or len(raw) > 4096:
        return None
    text = re.sub(r'^(?:(?:can|could|would) you )?(?:please )?', '', ' '.join(raw.split()), flags=re.I)
    text = text.rstrip('?.!')
    if match := re.fullmatch(r'remind me (?:to )?(.+)', text, re.I):
        return ['remind', match[1]]
    if match := re.fullmatch(r'(?:add|create) (?:a )?task (?:to )?(.+)', text, re.I):
        return ['task', match[1]]
    if match := re.fullmatch(r'(?:start (?:a )?)?focus(?: timer| session)? (?:for )?(\d{1,3}) *(?:m|mins?|minutes?)', text, re.I):
        return ['focus', match[1]]
    if re.fullmatch(r'(?:help me )?(?:prepare|prep)(?: me)? for (?:my |the )?(?:next )?meeting|meeting prep', text, re.I):
        return ['prep']
    if match := re.fullmatch(
            r"(?:what(?:['’]s| is) on |show (?:me )?|check )"
            r"(?:(?:my|the) )?(?:(today|tomorrow)['’]s )?(?:schedule|calendar|agenda|meetings|appointments)"
            r"(?: (?:for )?(today|tomorrow))?", text, re.I):
        return [(match[2] or match[1] or 'today').lower()]
    if match := re.fullmatch(r'what (?:meetings |appointments )?do i have (?:scheduled )?(today|tomorrow)', text, re.I):
        return [match[1].lower()]
    if match := re.fullmatch(r'(?:show (?:me )?|list |what are )?(?:my )?(?:outstanding |open |pending )?(tasks|reminders)', text, re.I):
        return [match[1].lower()]
    if match := re.fullmatch(
            r'(?:(?:find|search(?: for)?|show|list|check) (?:me )?)?(?:(?:my|the|an|all) )?'
            r'(unread )?(?:e-?mails?|mail)(?: (?:about (?:the )?)?(.+))?', text, re.I):
        if match[1] or re.match(r'(?:find|search|show|list|check) ', text, re.I):
            return ['unread' if match[1] else 'mail'] + ([match[2]] if match[2] else [])
    return None


def route(view, raw):
    args = request(raw)
    if args is None:
        return False
    if view.record:
        raise ValueError('Finish recording before opening Today.')
    view.last = view.last_result = None
    view.actions = []
    view.set_line('')
    view.panel = Today(view, args)
    view.sweep.trigger()
    return True


def reminder(raw, now):
    if match := re.fullmatch(r'(.+) in (\d{1,4}) *(m|mins?|minutes?|h|hours?)', raw, re.I):
        minutes = int(match[2]) * (60 if match[3].lower().startswith('h') else 1)
        if not 1 <= minutes <= 7*1440:
            raise ValueError('Choose 1 minute to 7 days.')
        return match[1], int(now.timestamp()) + 60*minutes
    match = _TIME.fullmatch(raw)
    if not match or match[2] and match[6]:
        raise ValueError('Try /today remind Review the release at 4pm or in 20 minutes.')
    text, day, hour, minute, suffix, after = match.groups()
    day = (day or after or '').lower()
    hour = int(hour)
    if suffix and 1 <= hour <= 12:
        hour = hour % 12 + (12 if suffix.lower() == 'pm' else 0)
    elif suffix or hour >= 24 or minute is None:
        raise ValueError('Use 4pm or 16:00.')
    when = now.replace(hour=hour, minute=int(minute or 0), second=0, microsecond=0, fold=0)
    if day == 'tomorrow' or not day and when <= now:
        when += timedelta(days=1)
    if when <= now or datetime.fromtimestamp(when.timestamp()) != when:
        raise ValueError('Choose a future local time.')
    if when.timestamp() != when.replace(fold=1).timestamp():
        raise ValueError('That time occurs twice. Use a delay in minutes.')
    return text, int(when.timestamp())


@dataclass(frozen=True)
class Row:
    key: object
    label: str
    badge: str = ''
    hint: str = ''
    details: tuple = ()
    verb: str = 'Preview'
    action: tuple = ()


def _rpc(*args):
    reply = console_cli.rpc(['_today', *args])
    if not isinstance(reply, dict) or any(reply.get(k) for k in ('redacted', 'locked', 'sharing', 'error')):
        raise ValueError('Today unavailable.')
    return reply


def _board_tasks():
    rows = []
    root = Path(os.getenv('XDG_STATE_HOME') or Path.home()/'.local/state')
    with storage.private_directory(root/'lumenstep/boards', 'board', nonblocking=True) as fd:
        for name in console_board._names(fd):
            board, rev = console_board._read(fd, name)
            if board is None:
                continue
            for i, task in enumerate(board['tasks']):
                if task['refs'] is None:
                    label = sources.clean(task['text'])
                    rows.append(Row(('board', name, rev, i), label, 'Board draft', sources.clean(name),
                                    (label, 'Unsubmitted task on ' + sources.clean(name), 'Review in /board.')))
    return rows


def _stamp(when, mode):
    return when.strftime('%a %d %b · ') + clock_format.format_time(when, mode=mode)


def _related(event, messages, tasks):
    words = set(re.findall(r'\w{4,}', event.title.casefold())) - {
        'meeting', 'team', 'weekly', 'daily', 'with', 'review', 'sync', 'standup', 'planning'}
    if not words:
        return []
    matches = []
    for label, items in (('Mail', (m.subject for m in messages)), ('Task', (t.label for t in tasks))):
        for text in items:
            if words.intersection(re.findall(r'\w+', text.casefold())):
                matches.append(label+' · '+text)
                if len(matches) == 5:
                    return matches
    return matches


class Today:
    tab_title = 'Today'

    def __init__(self, view, args):
        if os.getenv('LUMEN_MCP_SESSION_TOKEN') or getattr(view, 'record', False):
            raise ValueError('Open Today from an interactive desktop console.')
        self.view = view
        mode = args[0] if args else 'overview'
        self.mode = {'remind': 'reminders', 'task': 'tasks', 'agenda': 'today'}.get(mode, mode)
        if (self.mode not in _TITLES or self.mode == 'inbox'
                or len(args) > 1 and mode not in ('mail', 'unread', 'focus', 'task', 'remind')):
            raise ValueError(_USAGE)
        self.query = ' '.join(args[1:]) if mode in ('mail', 'unread') else ''
        if self.query:
            service.validate(self.query)
        self.rows, self.cells = [], {}
        self.page, self.scroll, self.offset = 1, 0, 0
        self.selected = self.detail = self.review = self.personal = self.revision = None
        self.hidden = self.note = self.summary = ''
        self.next_tick = None
        self.refresh()
        if self.hidden:
            return
        if mode in ('remind', 'task'):
            raw = ' '.join(args[1:])
            text, due = reminder(raw, datetime.now()) if mode == 'remind' else (raw, 0)
            service.validate(text)
            if self.revision is None:
                raise ValueError('Local task storage unavailable.')
            lines = ('Save reminder', text, _stamp(datetime.fromtimestamp(due), self.clock),
                     'Stored locally. LumenStep can notify you after you close the console.',
                     'Mark done in /today reminders to cancel.') if due else (
                     'Save local task', text, 'Keep in /today tasks until marked done.')
            self._review(lines, ('add', self.revision, str(due), text))
        elif mode == 'focus' and args[1:]:
            if len(args) != 2 or not re.fullmatch('[1-9][0-9]{0,2}', args[1]) or int(args[1]) > 240:
                raise ValueError('Choose 1–240 minutes.')
            if not self.rows or self.rows[0].action[:1] != ('start',):
                raise ValueError('Focus unavailable or already running. Check /today focus.')
            self._review(*self._start(int(args[1])))

    def close(self):
        self.cells.clear()
        self.rows.clear()
        self.next_tick = self.review = self.detail = self.selected = self.revision = None
        self.note = self.summary = self.query = ''

    def _allowed(self):
        state = {} if os.getenv('LUMEN_MCP_SESSION_TOKEN') else _fetch('status')
        personal = state.get('personal') is True, state.get('personal_login') is True
        if _hidden(state) or self.personal is not None and personal != self.personal:
            self.close()
            self.hidden = 'Hidden while sharing' if state.get('sharing') else 'Desktop unavailable'
            self.view.browser = None
            return None
        self.personal = personal
        return state

    def refresh(self):
        visible = getattr(getattr(self.view, 'workspace', None), 'visible', None)
        if self.hidden:
            return
        if visible and not visible(self.view) or getattr(self.view, 'compact', False):
            self.next_tick = time.monotonic()+2
            return
        state = self._allowed()
        if not state or self.detail:
            return
        now = datetime.now()
        self.clock = clock_format.effective_clock_format()
        sections = {}
        failures = {}
        self.revision = None

        def wants(*keys):
            return self.mode == 'overview' or self.mode in keys

        if wants('tasks', 'reminders', 'prep'):
            tasks, reminders = [], []
            try:
                data = _rpc('items')
                self.revision = data['revision']
                for item in sorted(data['items'], key=lambda t: t['due']):
                    due, text = item['due'], item['text']
                    when = _stamp(datetime.fromtimestamp(due), self.clock) if due else 'Local task'
                    overdue = due and due <= now.timestamp()
                    lines = ('Mark done?', text, when, 'Remove this local item and cancel any pending alert.')
                    row = Row((item['id'], text, due), text, 'Due' if overdue else when, when if overdue else '',
                              lines, 'Review completion', ('done', self.revision, item['id']))
                    (reminders if due else tasks).append(row)
            except _ERRORS:
                self.revision = None
                failures['tasks'] = failures['reminders'] = 'Local storage unavailable'
            if wants('tasks', 'prep'):
                try:
                    tasks.extend(_board_tasks())
                except _ERRORS:
                    failures.setdefault('tasks', 'Boards unavailable')
            sections.update(tasks=tasks, reminders=reminders)
        if wants('mail', 'unread', 'prep'):
            messages = []
            try:
                messages, partial = sources.mail(self.personal[0])
                if partial:
                    failures['mail'] = failures['unread'] = 'Partial results'
            except _ERRORS:
                failures['mail'] = failures['unread'] = 'No accessible local mailbox'
            key = 'mail' if self.mode == 'mail' else 'unread'
            sections[key] = [Row((m.folder, m.identity), ('● ' if m.unread else '')+m.subject,
                                 m.sender, m.body or 'No plain-text preview',
                                 (m.subject, m.sender, m.date, m.folder+' · '+('Unread' if m.unread else 'Read'),
                                  m.body or 'No plain-text preview'))
                             for m in messages if (key == 'mail' or m.unread) and sources.matches(m, self.query)]
        if wants('today', 'tomorrow', 'prep'):
            events = []
            try:
                events, partial = sources.agenda(now.date())
                issue = 'Partial calendar' if partial else ''
            except _ERRORS:
                issue = 'Local calendar unavailable'
            for key in ('today', 'tomorrow', 'prep'):
                if not wants(key):
                    continue
                if issue:
                    failures[key] = issue
                day = now.date() + timedelta(days=int(key == 'tomorrow'))
                if key == 'prep':
                    meetings = [e for e in events if not e.all_day and e.end > now]
                    if len(meetings) > 32:
                        failures[key] = 'First 32 timed events'
                    if self.mode == 'prep':
                        sections[key] = [self._event(e, key, messages, tasks, failures) for e in meetings[:32]]
                    else:
                        sections[key] = [self._event(e, key) for e in meetings[:32]]
                else:
                    sections[key] = [self._event(e, key) for e in events if e.on(day)]
        if wants('focus'):
            try:
                sections['focus'] = self._focus(_rpc('focus'))
            except _ERRORS:
                sections['focus'] = []
                failures['focus'] = 'Focus unavailable'
        if not self._allowed():
            return
        self.cells.clear()
        if self.mode == 'overview':
            self.summary = now.strftime('%A, %B %d') + '  ·  Local'
            self.rows = []
            for key, title in _SECTIONS.items():
                items = sections.get(key, [])
                badge = str(len(items))
                hint = 'Nothing scheduled' if key in ('today', 'tomorrow', 'prep') else 'Nothing pending'
                if items:
                    first = items[0]
                    hint = '  ·  '.join(filter(None, (first.badge, first.label)))
                if key == 'focus' and items:
                    badge, hint = first.badge, first.label
                if key == 'inbox':
                    badge = str(state.get('new', 0))+' new'
                    hint = 'Open /inbox'
                if key in failures:
                    badge = 'Partial' if items else '—'
                    hint = failures[key] if not items else hint
                self.rows.append(Row(key, title, badge, hint, verb='Open'))
        else:
            self.rows = sections[self.mode]
            self.summary = failures.get(self.mode, '') or self.query or 'Local only'
            if not self.rows:
                self.summary = failures.get(self.mode) or ('No matches' if self.query else 'No items')
            drafts = {'tasks': ('Add task', '/today task '), 'reminders': ('Add reminder', '/today remind '),
                      'mail': ('Search local mail', '/today mail '), 'unread': ('Search unread mail', '/today unread ')}
            if self.mode in drafts:
                label, line = drafts[self.mode]
                self.rows.append(Row('draft', label, verb='Fill prompt', action=('draft', line)))
            if self.mode == 'unread':
                self.rows.append(Row('all-mail', 'Search all local mail', verb='Fill prompt',
                                     action=('draft', '/today mail ')))
        if self.selected is None and self.rows:
            self.selected = self.rows[0].key
        elif self.index == -1:
            self.selected = ()
        self.next_tick = time.monotonic() + (1 if self.mode == 'focus' else 30)

    def _event(self, event, key, messages=(), tasks=(), failures=None):
        start = _stamp(event.start, self.clock)
        if event.all_day:
            span = event.start.strftime('%a %d %b · All day')
        else:
            end = (clock_format.format_time(event.end, mode=self.clock) if event.start.date() == event.end.date()
                   else _stamp(event.end, self.clock))
            span = start+' – '+end
        lines = [event.title, span, event.store, event.place, event.guests, event.notes]
        if key == 'prep' and failures is not None:
            related = _related(event, messages, tasks)
            lines.extend(['Related by title', *related] if related else ['No matching mail or task titles found.'])
            lines.extend(failures.get(k) for k in ('mail', 'tasks'))
        badge = start if key == 'prep' else 'All day' if event.all_day else clock_format.format_time(event.start, mode=self.clock)
        return Row(event, event.title, badge, event.place or event.store, tuple(filter(None, lines)), 'View details')

    @staticmethod
    def _start(minutes):
        return (f'Start Focus for {minutes} minutes?', 'Turn on Do Not Disturb for this session.',
                'The timer continues when you leave Lumen. Stop in /today focus or the clock.'), ('start', str(minutes))

    def _focus(self, state):
        if state['active']:
            minutes, seconds = divmod(state['remaining'], 60)
            label = sources.clean(state['title']) or 'Focus in progress'
            badge = f'{minutes}:{seconds:02d} left'
            if state['revision']:
                return [Row(state['revision'], label, badge, 'Do Not Disturb' if state['quiet'] else '',
                            ('Stop Focus?', label, 'End this timer and restore the previous quiet setting if unchanged.'),
                            'Review stop', ('stop', state['revision']))]
            return [Row('managed', label, badge, 'Manage from the clock', ('Open the desktop clock to manage this session.',))]
        rows = []
        for minutes in (25, 15, 45, 60):
            lines, action = self._start(minutes)
            rows.append(Row(minutes, f'Focus for {minutes} minutes', 'Ready', 'Do Not Disturb', lines, 'Review start', action))
        return rows

    @property
    def index(self):
        return next((i for i, row in enumerate(self.rows) if row.key == self.selected), -1)

    def collection(self):
        if self.detail or self.hidden or self.review:
            return None
        rows = [lists.Item(row.key, row.label, row.badge, row.hint) for row in self.rows]
        return lists.Collection(_TITLES[self.mode], rows, self.index, lambda i: [(self.rows[i].verb, '\n')],
                                select=lambda i: setattr(self, 'selected', rows[i].id))

    def _review(self, lines, action):
        self.review = action
        self.detail = lines
        self.next_tick = None
        self.offset = 0
        self.review_visible = False

    def _change(self, key, selected=None):
        self.mode, self.selected = key, selected
        self.query = ''
        self.scroll = 0
        self.refresh()

    def _finish(self, approve):
        action = self.review
        self.review = self.detail = None
        self.offset = 0
        if approve and action and self._allowed():
            try:
                data = _rpc(*action)
                if not (data.get('saved') or action[0] in ('start', 'stop') and data.get('active') == (action[0] == 'start')):
                    raise ValueError
                self.note = {'add': 'Saved locally', 'done': 'Marked done', 'start': 'Focus started',
                             'stop': 'Focus stopped'}[action[0]]
                self.selected = None
            except _ERRORS:
                self.note = 'Unconfirmed. Check the refreshed list before retrying.'
        self.refresh()

    def key(self, view, key):
        self.note = ''
        if key in lists.BACK:
            if self.detail:
                self._finish(False)
            elif self.mode != 'overview' and not self.hidden:
                self._change('overview', 'unread' if self.mode == 'mail' else self.mode)
            else:
                return 'back'
            return
        if self.hidden:
            return
        if key == curses.KEY_MOUSE:
            _, _, y, _, event = curses.getmouse()
            if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
            elif not self.detail and y in self.cells:
                self.selected = self.cells[y]
                if event & curses.BUTTON3_CLICKED:
                    return 'actions'
                if event & curses.BUTTON1_DOUBLE_CLICKED:
                    key = '\n'
        if self.detail:
            if key == 'y' and self.review:
                if self.review_visible:
                    self._finish(True)
                else:
                    self.note = 'Read to the end first'
                return
            if key in lists.ENTER and not self.review:
                self._finish(False)
                return
        elif key == '\x12':
            self.refresh()
            return
        elif key in lists.ENTER and self.index >= 0 and self._allowed():
            row = self.rows[self.index]
            if row.key == 'inbox':
                return 'run', lists.Command(('inbox',))
            if self.mode == 'overview':
                self._change(row.key)
            elif row.action[:1] == ('draft',):
                return row.action
            elif row.action:
                self._review(row.details, row.action)
            else:
                self.detail = row.details
                self.next_tick = None
                self.offset = 0
            return
        i = self.offset if self.detail else self.index
        moves = {curses.KEY_UP: i-1, curses.KEY_DOWN: i+1, curses.KEY_HOME: 0, curses.KEY_END: 99999,
                 curses.KEY_PPAGE: i-self.page, curses.KEY_NPAGE: i+self.page}
        if key in moves:
            if self.detail:
                self.offset = max(0, moves[key])
            elif self.rows:
                self.selected = self.rows[max(0, min(moves[key], len(self.rows)-1))].key

    def draw(self, view, put, h, w, age=None):
        self.cells.clear()
        self.review_visible = False
        if w < 24 or h < 7:
            put(0, 0, clip('Enlarge · Esc Back', w-1), 'muted')
            view.screen.refresh()
            return
        title = 'Review' if self.review else _TITLES[self.mode]
        put(0, 2, _fit('lumen  /  '+title, w-4), 'title')
        for i, ch in enumerate('lumen'):
            put(0, 2+i, ch, view.palette.ink(i/4))
        view.palette.rail(put, 1, w, age, bool(self.review))
        left, space = 2, w-4
        action, hint = 'Ctrl+R Refresh', 'Esc Back'
        y = 2
        if self.hidden:
            put(y, left, _fit(self.hidden, space), 'warning')
            action = ''
        elif self.detail:
            lines = [(line, 'title' if i == 0 else 'text') for i, para in enumerate(self.detail)
                     for line in wrap(para, space, preserve=bool(self.review))]
            self.page = h-5
            self.offset = min(self.offset, max(0, len(lines)-self.page))
            for j, (line, tone) in enumerate(lines[self.offset:self.offset+self.page]):
                put(y+j, left, line, tone)
            self.review_visible = self.offset + self.page >= len(lines)
            if self.review:
                action = 'y Confirm   Esc Back' if self.review_visible else '↓ More   Esc Back'
            else:
                action = 'Enter Done  Esc Back'
            hint = '↑↓ Scroll' if len(lines) > self.page else 'Local only'
        else:
            idx = self.index
            position = f'{idx+1}/{len(self.rows)}' if self.rows else ''
            if h >= 9 or not self.rows:
                put(y, left, _fit(self.summary, space-len(position)-1), 'accent')
                put(y, w-2-len(position), position, 'muted')
                y += 2 if h >= 25 else 1
            height = h-3-y
            stride = 2 if height >= 2*min(6, len(self.rows) or 1) else 1
            self.page = max(1, height//stride)
            if idx >= 0:
                self.scroll = min(idx, max(self.scroll, idx+1-self.page))
                action = 'Enter '+self.rows[idx].verb
            elif self.rows:
                action = '↑↓ Choose an item'
            self.scroll = max(0, min(self.scroll, len(self.rows)-self.page))
            for i in range(self.scroll, min(len(self.rows), self.scroll+self.page)):
                row = self.rows[i]
                ink = view.palette.ink(i/max(1, len(self.rows)-1))
                selected = i == idx
                badge = _fit(row.badge, space//2)
                limit = space-2-(width(badge)+2 if badge else 0)
                put(y, left, '›' if selected else ' ', ink)
                put(y, left+2, _fit(row.label, limit), view.palette.selection(0) if selected else 'text')
                if badge:
                    put(y, w-2-width(badge), badge, 'accent' if selected else 'muted')
                for n in range(stride):
                    self.cells[y+n] = row.key
                if stride == 2:
                    put(y+1, left+2, _fit(row.hint, space-2), 'muted')
                y += stride
            if width(action)+23 <= space and self.rows:
                action += '   → Actions   / Filter'
            hint = '↑↓ Move   Ctrl+R Refresh   Esc Back' if space >= 35 else '↑↓  / Find  Esc Back'
        put(h-3, 1, '─'*(w-3), 'rule')
        put(h-2, left, _fit(action, space), 'warning' if self.review else 'accent')
        put(h-1, left, _fit(self.note or hint, space), 'warning' if self.note else 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()
