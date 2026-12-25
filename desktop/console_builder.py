# SPDX-License-Identifier: GPL-2.0-or-later
"""Build a local schedule. Only the shell's Scheduler may run its frozen steps."""
import curses
import os
import re

import console_automation as automation
import console_cli
from console_home import _fit
import console_lists as lists
from console_rich import width, wrap
import console_workflows as workflows


_TIME = re.compile(r'\b(?:on )?(every weekday|weekdays|daily|every day) at '
                   r'([0-9]{1,2})(?::([0-9]{2}))?(?: *(am|pm))?\b', re.I)
_AC = re.compile(r"\b(?:only )?(?:if|when|while) (?:i['’]m )?(?:on ac(?: power)?|plugged in)\b", re.I)
_QUIET = re.compile(r'(?:silence notifications|mute notifications|(?:turn on |enable )?do not disturb)'
                    r'(?: for ([1-9][0-9]{0,3}) *(m|mins?|minutes?|h|hours?))?', re.I)
_THEME = re.compile(r'(?:use|switch to|turn on|enable) (dark|light|auto) (?:mode|theme)', re.I)
_EVENTS = dict(jobs='Activity starts or ends', windows='Window opens or closes',
               workspace='Workspace changes', notifications='New notifications')
_GUARDS = {False: 'Any power source', True: 'AC power only'}
_STEPS = {'theme': ('light', 'dark', 'auto'), 'quiet': ('30m', '1h', 'on', 'off')}
_FIELDS = {'new': 'Name', 'time': 'Local time · HH:MM', 'duration': 'Duration · 30m or 2h'}
_SHORTCUTS = {'d': 'dry', 'e': 'toggle', 's': 'save', 'h': 'history'}


def request(raw):
    """Match a complete local template, never extract commands from a longer message."""
    if not raw or raw.startswith('/') or len(raw) > 512 or not raw.isprintable():
        return None
    text = re.sub(r'^please ', '', ' '.join(raw.split()), flags=re.I).rstrip('.!?')
    match = _TIME.search(text)
    if not match:
        return None
    before, after = text[:match.start()].strip(' ,'), text[match.end():].strip(' ,')
    ac = False
    for first, part in ((True, before), (False, after)):
        if guard := _AC.search(part):
            if ac or guard.start() and guard.end() != len(part):
                return None
            ac = True
            rest = (part[:guard.start()] + part[guard.end():]).strip(' ,')
            if first:
                before = rest
            else:
                after = rest
    if bool(before) == bool(after):
        return None
    action = before or after
    steps = []
    if run := re.fullmatch(r'run (?:workflow )?([\w -]+)', action, re.I):
        name = run[1]
        workflows.location(name)
    else:
        for phrase in re.split(' and ', action, flags=re.I):
            if quiet := _QUIET.fullmatch(phrase):
                value = quiet[1] + quiet[2][0].lower() if quiet[1] else 'on'
                steps.append(['quiet', value])
            elif theme := _THEME.fullmatch(phrase):
                steps.append(['theme', theme[1].lower()])
            elif phrase.lower() in ('turn off do not disturb', 'disable do not disturb'):
                steps.append(['quiet', 'off'])
            else:
                return None
        name = 'Focus' if any(step[0] == 'quiet' for step in steps) else 'Appearance'
    days, hour, minute, suffix = match.groups()
    hour = int(hour)
    if suffix:
        if not 1 <= hour <= 12:
            raise ValueError('Use a time such as 9am or 21:00.')
        hour = hour % 12 + (12 if suffix.lower() == 'pm' else 0)
    elif not minute:
        raise ValueError('Use a time such as 9am or 21:00.')
    when = f'{hour:02}:{minute or "00"}'
    if not automation._CLOCK.fullmatch(when):
        raise ValueError('Use a time such as 9am or 21:00.')
    return name, when, 'weekday' in days.lower(), ac, steps


def route(view, raw):
    draft = request(raw)
    if not draft:
        return False
    panel = Builder(view, [], template=draft)
    view.last = view.last_result = None
    view.actions = []
    view.set_line('')
    view.panel = panel
    view.sweep.trigger()
    return True


def _step(step):
    verb, value = step
    if verb == 'theme':
        return value.capitalize() + ' appearance'
    if value in ('on', 'off'):
        return 'Do Not Disturb ' + value
    return 'Do Not Disturb for ' + value


class Builder:
    tab_title = 'Automations'
    next_tick = None

    def __init__(self, view, args, *, template=None):
        if view.record or os.getenv('LUMEN_MCP_SESSION_TOKEN') or not view.private_desktop():
            raise ValueError('Open Automations in an unlocked, private desktop console.')
        if len(args) > 1:
            raise ValueError('Use /automate or /automate "Work hours".')
        self.library = not (args or template)
        self.name = self.note = ''
        self.previous = self.source = self.detail = self.review = self.field = self.choice = None
        self.cells = {}
        self.page = 1
        self.index = self.scroll = 0
        if template:
            name, self.when, self.weekdays, self.ac, self.steps = template
            if self.steps:
                automation._safe(self.steps)
            else:
                self._copy(name)
            taken = automation.names()
            self.name = name if name not in taken else next(
                f'{name[:44]} {i}' for i in range(2, 19) if f'{name[:44]} {i}' not in taken)
        elif args:
            self._open(args[0])
        else:
            self._list()

    def _list(self):
        self.name = ''
        self.source = self.previous = None
        self.index = self.scroll = 0
        self.catalog = [('new', 'New automation', '')]
        with automation._directory() as fd:
            for name in automation._names(fd):
                try:
                    rule, _ = automation._load(fd, name)
                    state = automation._STATES[rule['state']]
                except ValueError:
                    state = 'Unavailable'
                self.catalog.append((('open', name), name, state))

    def _copy(self, name):
        steps, original = workflows.snapshot(name)
        automation._safe(steps)
        self.steps, self.source = steps, (name, original)

    def _open(self, name, *, existing=False):
        workflows.location(name)
        if existing or name in automation.names():
            self.previous = automation.read(name)
            rule = self.previous[0]
            self.when, self.weekdays, self.ac = rule['when'], rule['weekdays'], rule['ac']
            self.steps = rule['steps'].copy()
            self.source = None
        else:
            self.previous = self.source = None
            self.when, self.weekdays, self.ac, self.steps = '09:00', True, False, []
            if name in workflows.names():
                self._copy(name)
        self.name = name
        self.index = self.scroll = 0

    def close(self):
        self.cells.clear()
        self.name = self.note = self.text = ''
        self.catalog = self.steps = []
        self.detail = self.previous = self.review = self.source = self.choice = self.field = None

    def refresh(self):
        if self.field or self.choice or self.detail:
            return
        if not self.name:
            target = self.catalog[self.index][0]
            self._list()
            self.index = next((i for i, row in enumerate(self.catalog) if row[0] == target), 0)
        elif self.previous:
            # A run can change progress and stop a schedule. Keep local edits
            # and the selected row, but never adopt a different rule.
            updated = automation.read(self.name)
            if updated[1] != self.previous[1]:
                raise ValueError('Schedule changed. Reopen it.')
            target = self._rows()[self.index][0]
            self.previous = updated
            self.index = next((i for i, row in enumerate(self._rows()) if row[0] == target), 0)

    @property
    def enabled(self):
        return bool(self.previous and self.previous[0]['state'] == 'armed')

    def _when(self):
        return _EVENTS.get(self.when) or ('Weekdays' if self.weekdays else 'Daily') + ' at ' + self.when

    def _compact(self, key, label):
        if key == 'when' and self.when not in _EVENTS:
            return ('M–F ' if self.weekdays else 'Daily ') + self.when
        if key == 'ac':
            return 'AC only' if self.ac else 'Any power'
        if key == 'toggle':
            return 'Disable' if self.enabled else 'Enable'
        if isinstance(key, int) and key < len(self.steps):
            verb, value = self.steps[key]
            return ('DND ' if verb == 'quiet' else 'Theme ') + value
        return 'Save off' if key == 'save' else label

    def _rows(self):
        if self.choice:
            return self.options
        if not self.name:
            return self.catalog
        rows = [('when', self._when(), 'WHEN'), ('ac', _GUARDS[self.ac], 'IF')]
        rows.extend((i, _step(step), 'THEN') for i, step in enumerate(self.steps))
        if not self.enabled and len(self.steps) < 2:
            rows.append((len(self.steps), 'Add a step', 'THEN'))
        rows.extend([('dry', 'Dry run', 'd'), ('toggle', 'Disable automation' if self.enabled else 'Enable automation', 'e')])
        if not self.enabled:
            rows.append(('save', 'Save disabled', 's'))
        rows.append(('history', 'Run history', 'h'))
        return rows

    def collection(self):
        if self.field or self.detail:
            return None
        rows = [lists.Item(key, label, badge) for key, label, badge in self._rows()]
        return lists.Collection(self.choice or self.name or self.tab_title, rows, self.index,
                                lambda i: [(rows[i].label, '\n')], 'desh' if self.name and not self.choice else '')

    def _choose(self, title, options):
        self.choice, self.options = title, options
        self.parent, self.index = self.index, 0

    def _back(self):
        if self.field:
            self.field = None
        elif self.detail:
            self.detail = self.review = None
        elif self.choice:
            self.choice, self.index = None, self.parent
        elif self.name and self.library:
            self._list()
        else:
            return 'back'

    def _input(self, field, initial=''):
        self.field, self.text = field, initial

    def paste(self, text):
        if self.field and text.isprintable():
            self.text = (self.text + text)[:64]

    def _accept(self):
        if self.field == 'new':
            if self.text in automation.names():
                raise ValueError('Name already in use.')
            self._open(self.text)
        elif self.field == 'time':
            if not automation._CLOCK.fullmatch(self.text):
                raise ValueError('Enter HH:MM, e.g. 09:30.')
            self.when, self.weekdays = self.text, self.options[self.index][0] == 'weekdays'
            self.choice, self.index = None, self.parent
        else:
            self._set_step(['quiet', self.text])
        self.field = None

    def _set_step(self, step):
        steps = self.steps.copy()
        if step == 'drop':
            steps.pop(self.slot)
        elif step == 'swap':
            steps.reverse()
        else:
            steps[self.slot:self.slot+1] = [step]
        if steps:
            automation._safe(steps)
        self.steps = steps
        self.choice, self.index = None, self.parent

    def _option(self, key):
        if self.choice == 'WHEN':
            if key in ('daily', 'weekdays'):
                self._input('time', '' if self.when in automation.TOPICS else self.when)
                return
            self.when, self.weekdays = key, False
        elif self.choice == 'IF':
            self.ac = key
        elif key == 'duration':
            return self._input('duration')
        else:
            return self._set_step(list(key) if isinstance(key, tuple) else key)
        self._back()

    def _show(self, title, lines, review=None):
        self.detail, self.review = [title, *lines], review
        self.offset, self.visible = 0, False

    def _action(self, key):
        if self.choice:
            return self._option(key)
        if key == 'new':
            return self._input('new')
        if isinstance(key, tuple):
            return self._open(key[1], existing=True)
        if key == 'history':
            lines = []
            if self.previous:
                self.refresh()
                rule = self.previous[0]
                lines = [automation._summary(self.name, rule), *automation.history(rule)]
            if len(lines) <= 1:
                lines.append('No runs recorded.')
            return self._show('Run history', lines)
        if key == 'dry':
            automation.validate(self.when, self.weekdays, self.ac, self.steps)
            condition = automation.CONDITIONS.get(self.when) or self._when() + ' local time'
            lines = [self.name, 'WHEN  ' + condition, 'IF    ' + _GUARDS[self.ac]]
            if self.ac:
                try:
                    power = console_cli.rpc(['power'])
                except (ValueError, RuntimeError, OSError):
                    power = {}
                lines.append('AC power detected.' if isinstance(power, dict) and power.get('acOnline') is True
                             else 'Would skip now. AC power is unconfirmed.')
            lines.extend(['THEN', *workflows.preview(self.steps), 'Preview only. Nothing ran or changed.'])
            return self._show('Dry run', lines)
        if key == 'toggle' and self.enabled:
            result = automation.disable(self.name, self.previous)
            return self._show('Disable automation', result['lines'], result['apply'])
        if self.enabled:
            raise ValueError('Disable before editing.')
        if key in ('save', 'toggle'):
            result = automation.review(self.name, self.when, self.weekdays, self.ac, self.steps,
                                       enable=key == 'toggle', previous=self.previous, source=self.source)
            if not self.ac:
                result['lines'].insert(1, _GUARDS[False])
            return self._show('Enable automation' if key == 'toggle' else 'Save disabled', result['lines'], result['apply'])
        if key == 'when':
            self._choose('WHEN', [('weekdays', 'Weekdays', 'Time'), ('daily', 'Every day', 'Time'),
                                  *((k, label, 'Event') for k, label in _EVENTS.items())])
        elif key == 'ac':
            self._choose('IF', [(k, label, 'Power') for k, label in _GUARDS.items()])
        else:
            self.slot = key
            other = {s[0] for i, s in enumerate(self.steps) if i != key}
            options = [((verb, value), _step((verb, value)), '') for verb in _STEPS
                       if verb not in other for value in _STEPS[verb]]
            if 'quiet' not in other:
                options.append(('duration', 'Custom quiet period', ''))
            if len(self.steps) == 2:
                options.append(('swap', 'Reverse order', ''))
            if key < len(self.steps):
                options.append(('drop', 'Remove step', ''))
            self._choose('THEN', options)

    def key(self, view, key):
        self.note = ''
        try:
            return self._key(view, key)
        except (ValueError, RuntimeError, OSError) as exc:
            self.note = str(exc)

    def _key(self, view, key):
        if key in lists.BACK:
            return self._back()
        if self.field:
            if key in lists.ENTER:
                self._accept()
            elif key in (curses.KEY_BACKSPACE, '\x7f', '\b'):
                self.text = self.text[:-1]
            elif key == '\x15':
                self.text = ''
            elif isinstance(key, str):
                self.paste(key)
            return
        if key == curses.KEY_MOUSE:
            _, _, y, _, event = curses.getmouse()
            if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
            elif not self.detail and y in self.cells:
                self.index = self.cells[y]
                if event & curses.BUTTON3_CLICKED:
                    return 'actions'
                if event & curses.BUTTON1_DOUBLE_CLICKED:
                    key = '\n'
        i = self.offset if self.detail else self.index
        moves = {curses.KEY_UP: i-1, curses.KEY_DOWN: i+1, curses.KEY_HOME: 0, curses.KEY_END: 99999,
                 curses.KEY_PPAGE: i-self.page, curses.KEY_NPAGE: i+self.page}
        if self.detail:
            if key in moves:
                self.offset = max(0, moves[key])
            elif self.review and key == 'y':
                if not self.visible:
                    self.note = 'Read to the end first'
                    return
                apply = self.review
                self._back()
                if not view.private_desktop():
                    raise ValueError('Desktop unavailable.')
                apply()
                self._open(self.name, existing=True)
                self.note = 'Enabled' if self.enabled else 'Saved disabled'
            elif not self.review and key in lists.ENTER:
                self._back()
        elif key in moves:
            self.index = max(0, min(len(self._rows())-1, moves[key]))
        elif key in lists.ENTER:
            self._action(self._rows()[self.index][0])
        elif self.name and not self.choice and key in _SHORTCUTS:
            self._action(_SHORTCUTS[key])
        elif key == '\x12':
            self.refresh()

    def draw(self, view, put, h, w, age=None):
        self.cells.clear()
        self.visible = False
        left, space = 2, w-4
        title = self.choice or self.tab_title
        put(0, left, _fit(('lumen / ' if space < 22 else 'lumen  /  ') + title, space), 'title')
        for i, ch in enumerate('lumen'):
            put(0, left+i, ch, view.palette.ink(i/4))
        view.palette.rail(put, 1, w, age, bool(self.review))
        y, cursor = 2, 0
        hint = '↑↓ Move   / Filter   Esc Back' if space >= 29 else '↑↓  / Find  Esc Back'
        if self.detail:
            lines = [line for para in self.detail for line in wrap(para, space, preserve=True)]
            self.page = h-5
            self.offset = min(self.offset, max(0, len(lines)-self.page))
            for j, line in enumerate(lines[self.offset:self.offset+self.page]):
                put(y+j, left, line, 'title' if self.offset+j == 0 else 'text')
            self.visible = self.offset+self.page >= len(lines)
            action = ('y Confirm   Esc Back' if self.visible else '↓ More   Esc Back') if self.review else 'Enter Done  Esc Back'
            hint = '↑↓ Scroll' if len(lines) > self.page else 'Local only'
        elif self.field:
            put(y, left, _FIELDS[self.field], 'title')
            put(y+2, left, '›', 'accent')
            text = self.text
            while width(text) > space-3:
                text = text[1:]
            put(y+2, left+2, text, 'text')
            cursor = left+2+width(text)
            view.screen.move(y+2, cursor)
            action, hint = 'Enter Keep  Esc Back', 'Ctrl+U Clear'
        else:
            rows = self._rows()
            if self.name and not self.choice:
                state = automation._STATES[self.previous[0]['state']] if self.previous else 'Draft · Off'
                if space < 24 and not self.previous:
                    state = 'Draft'
                badge = _fit(state, space//2)
                put(y, left, _fit(self.name, space-width(badge)-1), 'title')
                put(y, w-2-width(badge), badge, 'good' if self.enabled else 'warning')
                y += 2 if h >= 18 else 1
            height = h-3-y
            stride = 2 if height >= len(rows)*2 else 1
            self.page = height//stride
            self.scroll = max(0, min(self.scroll, self.index, len(rows)-self.page))
            self.scroll = max(self.scroll, self.index+1-self.page)
            for i in range(self.scroll, min(len(rows), self.scroll+self.page)):
                key, label, badge = rows[i]
                selected = i == self.index
                tone = view.palette.selection(0) if selected else 'text'
                put(y, left, '›' if selected else ' ', 'accent')
                if self.name and not self.choice:
                    if width(label) > space-8:
                        label = self._compact(key, label)
                    put(y, left+2, badge, view.palette.ink(i/max(1, len(rows)-1)))
                    put(y, left+8, _fit(label, space-8), tone)
                    if stride == 2 and i+1 < len(rows) and rows[i+1][2] in ('IF', 'THEN'):
                        put(y+1, left+3, '│', 'rule')
                else:
                    if self.choice == 'THEN' and isinstance(key, tuple) and width(label) > space-3:
                        label = '/' + ' '.join(key)
                    badge = _fit(badge, space//2)
                    put(y, left+2, _fit(label, space-3-width(badge)), tone)
                    put(y, w-2-width(badge), badge, 'muted')
                for n in range(stride):
                    self.cells[y+n] = i
                y += stride
            action = 'Enter Choose'
            if self.name and not self.choice:
                action = 'Enter Choose   d Dry run   e Review   h History' if space >= 47 else 'Enter Choose   d Dry'
                if self.enabled:
                    hint = 'e Disable to edit   Esc Back' if space >= 28 else 'e Disable   Esc Back'
            elif not self.name:
                action = 'Enter Open   Ctrl+R Refresh' if space >= 27 else 'Enter Open'
        put(h-3, 1, '─'*(w-3), 'rule')
        put(h-2, left, _fit(action, space), 'warning' if self.review else 'accent')
        put(h-1, left, _fit(self.note or hint, space), 'warning' if self.note else 'muted')
        if not self.field:
            view.screen.move(h-2, cursor)
        view.screen.refresh()
