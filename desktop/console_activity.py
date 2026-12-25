# SPDX-License-Identifier: GPL-2.0-or-later
"""A bounded, per-console timeline using only known labels and setting values."""
import curses
from dataclasses import dataclass, field
from datetime import datetime
import re

import console_cli
import console_lists as lists
import console_plans as plans
from console_rich import clip, width, wrap


_LIMIT = 128
_ENTER = ('\n', '\r', curses.KEY_ENTER)
_BACK = ('\x1b', '\x03', '\x04', curses.KEY_LEFT)
_POWER = {'brightness': 'Display brightness', 'saver': 'Battery Saver',
          'profile': 'Power mode', 'awake': 'Keep Awake'}
_VALUES = ('light', 'dark', 'auto', 'on', 'off', 'muted', 'unmuted', 'remaining timer', 'Keep Unlocked',
           'power-saver', 'balanced', 'performance', 'indefinite', 'agents')


def execute(argv, rpc):
    """Use the same shell receipts for interactive commands and reviewed plans."""
    if argv[:3] == ['settings', 'set', 'appearance.mode'] and len(argv) == 4:
        argv = ['theme', argv[3].lower()]
    elif argv[:1] == ['theme'] and len(argv) == 2:
        argv = ['theme', argv[1].lower()]
    match argv:
        case ['scene', 'apply', name, '--revision', revision]:
            return rpc(['_plan_scene', name, '', '--revision', revision])
        case (['theme' | 'quiet', _] | ['power', 'profile' | 'brightness' | 'saver' | 'awake', _]
              | ['audio', 'mute' | 'unmute'] | ['audio', 'mute' | 'unmute' | 'volume', _]
              | ['audio', 'volume', _, _] | ['audio', 'use', _, *_] | ['workspace', 'switch', _]):
            try:
                return rpc(['_plan', 'command', *argv])
            except RuntimeError as exc:
                # Running shell predates the command opcode and rejected it
                # before dispatch. Never retry an uncertain delivery.
                if str(exc) != 'Review the plan action before applying it.':
                    raise
    return rpc(argv)


def _value(text):
    if isinstance(text, str) and (text in _VALUES or re.fullmatch(r'[0-9]{1,4}[mh%]', text)):
        return text
    return ''


@dataclass(frozen=True)
class Change:
    title: str
    detail: str = ''
    draft: str = ''
    receipt: plans.Receipt | None = field(default=None, repr=False)


def change(argv, data):
    """Discard free text, including plan labels, before it can reach a row or search."""
    before = _value(data.get('before'))
    after = draft = detail = ''
    match argv:
        case ['settings', 'set', 'appearance.mode', value]:
            return change(['theme', value.lower()], data)
        case ['theme', mode] if mode.lower() in ('light', 'dark', 'auto'):
            title, after, draft = 'Appearance', mode.lower(), '/theme ' + mode.lower()
        case ['quiet', value] if value in ('on', 'off') or re.fullmatch(r'[1-9][0-9]{0,3}[mh]', value):
            title, after, draft = 'Do Not Disturb', value, '/quiet ' + value
        case ['quiet', 'until', _]:
            title, after = 'Do Not Disturb', 'until a set time'
        case ['power', action, value] if action in _POWER:
            title = _POWER[action]
            if action == 'brightness' and re.fullmatch(r'[0-9]{1,3}', value):
                after = value + '%'
            elif value in ('on', 'off', '30m', '1h', '2h', 'agents', 'indefinite',
                           'balanced', 'power-saver', 'performance'):
                after = value
            if after:
                draft = f'/power {action} {value}'
        case ['audio', 'mute' | 'unmute' as action, *_]:
            title, after = 'Audio output', 'muted' if action == 'mute' else 'unmuted'
        case ['audio', 'volume', level, *_] if re.fullmatch(r'[0-9]{1,3}', level):
            title, after = 'Audio volume', level + '%'
        case ['audio', 'use', *_]:
            title = 'Audio output switch'
        case ['widgets', 'enable' | 'disable' as action]:
            title, after = 'Desktop widgets', 'on' if action == 'enable' else 'off'
            draft = '/widgets ' + action
        case ['widgets', 'peek']:
            title = 'Quick Peek'
        case ['workspace', 'switch', _]:
            title = 'Workspace switch'
        case ['windows', 'tile', *_]:
            title = 'Window arrangement'
        case ['open', *_]:
            title = 'Open application'
        case ['notes', _]:
            title = 'Open document in Editor'
        case ['bluetooth', 'connect' | 'disconnect' as action, *_]:
            title = 'Bluetooth ' + action
        case ['scene', 'apply', *_]:
            title = 'Apply scene'
            detail = 'Opened apps stay open. Later changes are kept.'
        case ['undo']:
            title = 'Undo scene'
        case ['desk', *_]:
            title = 'Restore desk'
        case ['_files', action] if action in ('Copy', 'Move', 'Rename', 'Trash', 'Restore', 'Compress', 'Extract'):
            title = 'Move to Trash' if action == 'Trash' else action + ' files'
        case _:
            return
    if after:
        detail = f'{before} → {after}' if before else after
    token = data.get('undo')
    receipt = None
    # Restoring a paused idle lock needs the original plan's full review.
    if isinstance(token, str) and token and before != 'Keep Unlocked':
        label = 'Restore ' + title + (' · ' + before if before else '')
        if title == 'Apply scene':
            label = 'Restore scene layout and settings'
        receipt = plans.Receipt(label, token)
    return Change(title, detail, draft, receipt)


@dataclass(eq=False)
class Entry:
    title: str
    status: str
    details: tuple = ()
    draft: str = ''
    receipts: tuple = field(default=(), repr=False)
    when: datetime = field(default_factory=datetime.now)
    undo_status: str = ''

    @property
    def summary(self):
        return self.undo_status or self.status

    def search_row(self):
        content = ' '.join((self.title, self.status, *self.details, self.draft, self.when.isoformat(' ')))
        if 'Do Not Disturb' in content:
            content += ' quiet dnd'
        if 'Appearance' in content:
            content += ' theme'
        if self.receipts:
            content += ' undo'
        return lists.Item(self, self.title, self.summary, content)


def _entries(view):
    return vars(view).setdefault('activity', [])


def _forget(view, tokens, result):
    """Retire only dispatched receipts, including failed attempts. Keep unrelated plans."""
    if not tokens:
        return
    view.plan_undo = [r for r in getattr(view, 'plan_undo', ()) if r.token not in tokens]
    for item in _entries(view):
        remaining = tuple(r for r in item.receipts if r.token not in tokens)
        if len(remaining) < len(item.receipts):
            item.receipts = remaining
            item.undo_status = result
            if remaining:
                item.undo_status = 'Some undo expired' if result == 'Undo expired' else 'Partial undo'


def _add(view, item):
    entries = _entries(view)
    # The shell has only one scene slot. Never target a newer scene by name.
    if any(r.token.startswith('scene-') for r in item.receipts) or item.title == 'Undo scene':
        previous = {r.token for e in entries for r in e.receipts if r.token.startswith('scene-')}
        _forget(view, previous, item.status if item.title == 'Undo scene' else 'Undo expired')
    entries.insert(0, item)
    del entries[_LIMIT:]


def record(view, argv, data):
    if not argv or data.get('preview'):
        return
    item = change(argv, data)
    if not item:
        return
    for key in ('before', 'undo', 'undo_label'):
        data.pop(key, None)
    if data.get('redacted') or data.get('error') or data.get('changed') is False or argv[-1] == '--dry-run':
        return
    if argv[:2] == ['scene', 'apply'] and not data.get('changes'):
        return
    status = 'Requested' if data.get('requested') or argv[0] in ('open', 'workspace') else 'Done'
    if data.get('skipped'):
        status = 'Partial'
    elif argv == ['undo']:
        status = 'Undone'
    title = item.title + (' · ' + item.detail if item.detail and argv[0] != 'scene' else '')
    details = (item.detail,) if argv[0] == 'scene' else ()
    _add(view, Entry(title, status, details, item.draft, (item.receipt,) if item.receipt else ()))


def build(view, task, code):
    """Store the reviewed task and exit status only. Output belongs to the job panel."""
    if task in console_cli.CHOICES['build']:
        verb = 'build'
        title = {'packages': 'Package build', 'local-packages': 'Local package build',
                 'build': 'Theme build'}[task]
    elif task in console_cli.CHOICES['test']:
        verb, title = 'test', 'Project test · ' + task
    else:
        return
    status = 'Stopped' if code is None else 'Failed' if code else 'Completed'
    detail = 'Check for partial output.' if code is None else f'Exit status {code}'
    _add(view, Entry(title, status, (detail, 'Review the current checkout before running again.'),
                     f'/{verb} {task}'))


def finish(view, planner):
    """Group a reviewed intention. An interrupted reversal keeps its unattempted tail."""
    statuses = [status for status, _ in planner.outcomes.values()]
    if not statuses:
        return
    if 'Unknown' in statuses:
        result = 'Unknown'
    elif len(statuses) < planner.size or 'Partial' in statuses or ('Failed' in statuses and len(set(statuses)) > 1):
        result = 'Partial'
    elif 'Failed' in statuses:
        result = 'Failed'
    elif 'Unconfirmed' in statuses:
        result = 'Unconfirmed'
    elif 'Requested' in statuses:
        result = 'Requested'
    elif all(s == 'No change' for s in statuses):
        return
    elif all(s == 'Verified' for s in statuses):
        result = 'Verified'
    else:
        result = 'Undone' if planner.reversing else 'Done'
    if planner.reversing:
        names = {r.token: r.label for item in _entries(view) for r in item.receipts}
        tokens = [planner.receipts[-1-i].token for i in planner.outcomes]
        details = tuple(f'{s}  {names.get(token, "Desktop change")}' for s, token in zip(statuses, tokens))
        _forget(view, tokens, 'Undo ' + result.lower() if result != 'Undone' else result)
        _add(view, Entry('Undo changes', result, details))
        return
    details, receipts = [], []
    for i, step in enumerate(planner.plan.steps):
        item = planner.activity.get(i) or change(step.argv, {}) or Change('Desktop action')
        status = planner.outcomes.get(i, ('Skipped',))[0]
        details.append(f'{status}  {item.title}' + (' · ' + item.detail if item.detail else ''))
        if item.receipt:
            receipts.append(item.receipt)
    title = item.title if planner.size == 1 else f'Desktop plan · {planner.size} steps'
    _add(view, Entry(title, result, tuple(details), receipts=tuple(receipts)))


class Activity:
    next_tick = None

    def __init__(self, view, args):
        self.note = ''
        self.detail = self.searching = False
        self.scroll = self.last = 0
        self.page = 1
        rows = [entry.search_row() for entry in _entries(view)]
        self.browser = lists.Browser(lists.Collection('Activity', rows, 0, self._actions))
        self.anchor = self.browser.selected
        if args:
            self.browser.filter(console_cli.clean(' '.join(args)))

    def collection(self):
        # Keep the filter and action stack when coming back from a detail.
        return None

    def refresh(self):
        pass

    def close(self):
        pass

    def _actions(self, index):
        entry = self.browser.spec.rows[index].id
        options = [('Details', '\n')]
        if entry.receipts:
            options.append(('Review undo', 'u'))
        if entry.draft:
            options.append(('Draft again', 'r'))
        return options

    def _filter(self, text):
        if not self.searching and not self.browser.query:
            self.anchor = self.browser.selected
        self.searching = True
        self.browser.filter(text)

    def paste(self, text):
        if not self.detail and not self.browser.stack:
            self._filter(self.browser.query + console_cli.clean(text))

    def key(self, view, key):
        browser = self.browser
        self.note = ''
        if browser.stack:
            key = browser.key(key)
            if not key or key == 'back':
                return
            browser.stack.clear()
            browser.cells.clear()
        elif key in _BACK:
            if self.detail:
                self.detail = False
            elif browser.query or self.searching:
                browser.filter('')
                if self.anchor:
                    browser.move(browser.positions[self.anchor])
                self.searching = False
            else:
                return 'back'
            return
        elif self.detail:
            if key == curses.KEY_MOUSE:
                event = curses.getmouse()[-1]
                if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                    key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
            moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_PPAGE: -self.page,
                     curses.KEY_NPAGE: self.page, curses.KEY_HOME: -self.last, curses.KEY_END: self.last}
            self.scroll = min(self.last, max(0, self.scroll + moves.get(key, 0)))
        elif key in ('\x06', '/') and not self.searching:
            self._filter(browser.query)
            return
        elif self.searching or key not in ('r', 'u', '\x1a'):
            if isinstance(key, str) and key.isprintable() and not self.searching:
                self._filter(browser.query + key)
                return
            key = browser.key(key)
            if not key:
                return
        entry = browser.selected
        if not entry:
            return
        if key in _ENTER:
            self.detail, self.searching, self.scroll = True, False, 0
        elif key == 'r' and entry.draft:
            return 'draft', entry.draft
        elif key in ('u', '\x1a') and entry.receipts:
            from console_plan_view import Planner
            view.planner = Planner(console_cli.rpc, source='Activity', receipts=entry.receipts, private=True)
            return 'back'

    def draw(self, view, put, h, w, age=None):
        b, palette = self.browser, view.palette
        if b.stack:
            return b.draw(view, put, h, w, age)
        entry = b.selected
        count = f'{b.index+1} / {len(b.visible)}'
        title = 'lumen   /   Activity' if w >= 38 else 'Activity'
        put(0, 2, title, 'title')
        if w >= 38:
            for i, letter in enumerate('lumen'):
                put(0, 2+i, letter, palette.ink(i/4))
        put(0, w-2-len(count), count, 'muted')
        palette.rail(put, 1, w, age)
        if self.detail:
            put(2, 2, entry.when.strftime('%Y-%m-%d  %H:%M:%S'), 'accent')
            body = [(entry.title, 'title'), (entry.status, 'accent')]
            body.extend((line, 'text') for line in entry.details)
            if entry.undo_status:
                body.append((entry.undo_status, 'muted'))
            if entry.receipts:
                body.append((f'Review undo · {len(entry.receipts)} reversible', 'good'))
            elif not entry.undo_status:
                body.append(('No undo available', 'muted'))
            if entry.draft:
                body.append(('Draft  ' + entry.draft, 'accent'))
            lines = [(part, style) for line, style in body for part in wrap(line, w-5)]
            self.page = h-7
            self.last = max(0, len(lines)-self.page)
            self.scroll = min(self.scroll, self.last)
            for y, (line, style) in enumerate(lines[self.scroll:self.scroll+self.page], 4):
                put(y, 2, line, style)
            hint = '   '.join(label for label, present in (
                ('u Undo', entry.receipts), ('r Draft', entry.draft)) if present) or 'Esc Back'
            note = '↑↓ Scroll   Esc Back' if self.last else 'Esc Back'
        else:
            prompt = 'Filter  ' + b.query if b.query or self.searching else 'Type to filter activity'
            put(2, 2, clip(prompt, w-4), 'accent' if self.searching or b.query else 'muted')
            first = b.viewport(put, palette, h, w-2, b.index, len(b.visible))
            b.cells.clear()
            today = datetime.now().date()
            end = min(len(b.visible), first+b.page)
            if first < end and w >= 54:
                recent = all(row.id.when.date() == today for row in b.visible[first:end])
                put(3, 4, 'Today' if recent else 'When', 'muted')
                put(3, 11, 'Action', 'muted')
                put(3, w-10, 'Result', 'muted')
            for i in range(first, end):
                item, y = b.visible[i].id, 4+i-first
                b.cells[y] = i
                active = item is entry
                style = palette.selection(0) if active else 'text'
                if active:
                    put(y, 1, '▌', palette.ink(0))
                    put(y, 2, ' '*(w-5), style)
                stamp = item.when.strftime('%H:%M' if item.when.date() == today else '%m-%d')
                put(y, 2, ('› ' if active else '  ') + stamp, style if active else 'muted')
                right = item.summary + ('  ·  Undo' if item.receipts else '')
                if w < 54:
                    right = 'Undo' if item.receipts and w >= 38 else ''
                if right:
                    put(y, w-4-width(right), right, style if active else 'accent' if item.receipts else 'muted')
                put(y, 11, clip(item.title, w-16-width(right)), style)
            if not b.visible:
                put(4, 2, 'No matches' if b.query else 'No activity yet', 'muted')
                put(5, 2, 'Esc clears the filter' if b.query else 'Try /theme dark', 'muted')
            hint = 'Enter Details   → Actions   / Filter   Esc Back' if w >= 52 else 'Enter Details  →'
            note = 'Esc Clear filter' if b.query or self.searching else 'This console only   ·   Esc Back'
            if entry and w >= 56:
                day = 'Today' if entry.when.date() == today else entry.when.strftime('%Y-%m-%d')
                note = day + entry.when.strftime('  %H:%M:%S   ·   ') + note
                if w >= 80 and not self.searching:
                    if entry.receipts:
                        hint += '   u Undo'
                    if entry.draft:
                        hint += '   r Draft'
        palette.rail(put, h-3, w, age)
        put(h-2, 2, clip(hint, w-4), 'accent')
        put(h-1, 2, clip(note, w-4), 'muted')
        view.screen.move(h-2, 1)
        view.screen.refresh()
