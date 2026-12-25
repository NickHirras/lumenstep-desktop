# SPDX-License-Identifier: GPL-2.0-or-later
"""Choose and review a local desk. Only the desktop planner can run its actions."""
import curses
from dataclasses import dataclass, field
import os
from pathlib import Path
import time

import console_activity
import console_cli
from console_chat import Chat
import console_desk_store as store
from console_desk_store import names as names
from console_lists import BACK, ENTER, Collection, Item
import console_local
from console_plan_view import Planner
import console_plans as plans
from console_recall import public_path
from console_rich import clip, width, wrap
from console_sessions import Sessions
import console_tabs as tabs
import console_workflows as workflows

LABELS = {'tabs': 'Restore console tabs', 'project': 'Select project', 'scene': 'Arrange desktop',
          'session': 'Restore session and pins', 'chat': 'Resume Assistant chat',
          'workflow': 'Run workflow', 'quiet': 'Do Not Disturb'}
SHORT = {'tabs': 'Console tabs', 'project': 'Project', 'scene': 'Desktop scene',
         'session': 'Session and pins', 'chat': 'Assistant chat', 'workflow': 'Workflow', 'quiet': 'Do Not Disturb'}
HINTS = {'tabs': 'Use /tabs save NAME first.', 'project': 'Choose a checkout outside private folders with /project PATH.',
         'scene': 'Use /scene save NAME first.', 'session': 'Use /session NAME first.',
         'chat': 'Open a chat in a named session first.', 'workflow': 'Save a workflow with /record first.'}
OPTIONAL = {'quiet', 'workflow'}


def _private(view):
    if os.getenv('LUMEN_MCP_SESSION_TOKEN') or not view.private_desktop():
        raise ValueError('Check screen sharing and desktop access before opening a desk.')


def open_desk(view, args):
    if view.record or view.trigger:
        raise ValueError('Finish recording or disarm the trigger first.')
    _private(view)
    view.panel = Desk(view, args)
    view.last = view.last_result = None
    view.set_line('')
    view.sweep.trigger()


def _project(path):
    root = Path(path)
    if (not public_path(root, Path.home()) or root.resolve() != root or not root.is_dir()
            or (root/'.git').is_symlink() or not ((root/'.git').exists() or
                                                console_local._developer('list', root)['checkout'])):
        raise ValueError('Project unavailable. Check the checkout with /project PATH.')
    info = root.stat()
    return [info.st_dev, info.st_ino]


def _chat_revision(tid):
    library = console_cli.rpc(['_chat', 'library', 'chats', ''])
    thread = next((t for t in library.get('threads', ()) if t.get('id') == tid), None)
    if not thread or not thread.get('revision') or library.get('redacted'):
        raise ValueError('Chat unavailable. Check /chats or deselect the chat.')
    return thread['revision']


def _desktop(parts):
    commands = []
    if 'scene' in parts:
        commands.append(['scene', 'apply', parts['scene']])
    if 'workflow' in parts:
        commands.append(['run', parts['workflow']])
    if 'quiet' in parts:
        commands.append(['quiet', parts['quiet']])
    if not commands:
        return

    def fetch(argv):
        reply = console_cli.rpc(argv)
        # A plan written in natural language can fall back from a scene to
        # a same-named workflow. A saved scene reference must never do that.
        if argv == ['scene'] and parts['scene'] not in reply.get('scenes', ()):
            raise ValueError('Scene missing. Check /scene list.')
        return reply

    plan = plans.prepare(commands, fetch)
    if not plan.ready:
        step = next(s for s in plan.steps if s.error)
        raise ValueError(f'{step.label} · {step.error}')
    return plan


@dataclass
class Review:
    record: dict
    lines: list = field(default_factory=list)
    revisions: dict = field(default_factory=dict)
    layout: list | None = None
    plan: plans.Plan | None = None

    @classmethod
    def prepare(cls, view, parts, original=None):
        if not parts:
            raise ValueError('Select at least one item with Space.')
        _private(view)
        review = cls(dict(version=1, parts=parts))
        saving = original is None
        lines = review.lines
        if name := parts.get('tabs'):
            layout, review.revisions['tabs'] = tabs.saved('snapshot', name)
            review.layout = layout
            if not saving and len(layout) + (len(view.workspace.tabs) if view.workspace else 1) > tabs.MAX_TABS:
                raise ValueError('Close a tab or deselect the layout. Existing tabs stay open.')
            lines.append(f'Add tabs · {name} · ' + ' | '.join(' + '.join(row) for row in layout))
        if path := parts.get('project'):
            ident = review.record['project_id'] = _project(path)
            if (saving and str(view.project_root) != path) or (not saving and original['project_id'] != ident):
                raise ValueError('Project changed. Choose the checkout again and save a new desk.')
            lines.append(f'Project · {path} · select in this pane only')
        if name := parts.get('session'):
            session, review.revisions['session'] = Sessions.existing(name)
            review.record['session_id'] = session.identity
            if session.identity != (view.sessions.identity if saving else original['session_id']):
                raise ValueError('Session replaced. Choose the session again and save a new desk.')
            lines += [f'Session · {name} · {len(session.pins)} pinned · {len(session.bookmarks)} bookmarks',
                      '  Saves safe command history and the last chat ID locally. Pins never run.']
        if name := parts.get('workflow'):
            review.revisions['workflow'] = workflows.snapshot(name)[1]
            lines.append(f'Workflow · {name}')
        review.plan = _desktop(parts)
        if review.plan:
            for step in review.plan.steps:
                lines.append(step.label + (' · Undo available' if step.reversible else ' · No undo'))
                lines.extend('  ' + line for line in step.lines)
        if tid := parts.get('chat'):
            review.revisions['chat'] = _chat_revision(tid)
            lines.append(f'Assistant · {tid} · open only, no message sent')
        return review


class Desk:
    tab_title = 'Desk'
    next_tick = None
    running = False

    def __init__(self, view, args):
        self.view = view
        self.index = self.scroll = self.last = 0
        self.page = 1
        self.cells = {}
        self.note = ''
        self.runner = None
        self.from_list = False
        self.original = None
        self.phase = 'choose'
        match args:
            case [] | ['list']:
                self.from_list = True
                self.phase = 'list'
                self.keys = names()
            case ['save', name]:
                store.check_name(name)
                if name in names():
                    raise ValueError('Desk already exists. Choose a new name.')
                self.action, self.name = 'Save', name
                self._choices()
            case ['remove', name]:
                self._remove(name)
            case [name]:
                self._restore(name)
            case _:
                raise ValueError('Use /desk list, /desk save NAME, /desk NAME or /desk remove NAME.')

    def _choices(self):
        view = self.view
        self.keys = list(LABELS)
        self.options = {'quiet': store.TIMERS}
        self.missing = HINTS.copy()
        self.values = {}
        if view.sessions.name:
            self.values['session'] = view.sessions.name
            if view.sessions.thread:
                self.values['chat'] = view.sessions.thread
        if view.project_root and public_path(view.project_root, Path.home()):
            self.values['project'] = str(view.project_root)
        self.selected = set(self.values)
        sources = {'tabs': tabs.names, 'scene': lambda: console_cli.rpc(['scene']).get('scenes', ()),
                   'workflow': lambda: workflows.names(limit=256)}
        for key, source in sources.items():
            try:
                self.options[key] = source()
            except plans.ERRORS:
                self.missing[key] = 'Unavailable. Check the saved items and try again.'
        for key, choices in self.options.items():
            if choices:
                matched = self.name in choices
                self.values[key] = self.name if matched else choices[0]
                if matched and key not in OPTIONAL:
                    self.selected.add(key)

    def _restore(self, name):
        self.original, self.identity = store.load(name)
        self.name, self.action = name, 'Restore'
        self.values = self.original['parts']
        self.keys = [k for k in LABELS if k in self.values]
        self.selected = set(self.keys) - OPTIONAL
        self.options = {}
        self.phase = 'choose'
        self.index = self.scroll = 0

    def _remove(self, name):
        self.remove = store.removal(name)
        self.name, self.action = name, 'Remove'
        self.lines = [f'Permanently remove desk “{name}”?',
                      'Keep the sessions, projects, chats, layouts, scenes and workflows it references.',
                      'Open tabs and desktop settings stay as they are.']
        self.phase = 'review'
        self.scroll = 0

    def _review(self):
        if self.original and store.load(self.name) != (self.original, self.identity):
            raise ValueError(store.CHANGED)
        parts = {k: self.values[k] for k in self.keys if k in self.selected}
        return Review.prepare(self.view, parts, self.original)

    def _approve(self):
        if self.action == 'Remove':
            _private(self.view)
            self.remove()
            self.lines = [f'Removed desk “{self.name}”. All linked items were kept.']
        else:
            latest = self._review()
            if latest != self.review:
                raise ValueError('The selected items changed. Review them again.')
            _private(self.view)
            if self.original and store.load(self.name) != (self.original, self.identity):
                raise ValueError(store.CHANGED)
            if self.action == 'Save':
                store.save(self.name, latest.record)
                self.lines = [f'Saved desk “{self.name}”. No actions ran.']
            else:
                self._apply(latest)
                return
        self.phase = 'done'
        self.scroll = 0

    def _apply(self, review):
        view = self.view
        parts = review.record['parts']
        self.lines = []
        self.scroll = 0
        self.phase = 'done'
        local = [k for k in ('tabs', 'project', 'session') if k in parts]
        for i, key in enumerate(local):
            try:
                if key == 'tabs':
                    if tabs.saved('identity', parts[key]) != review.revisions[key]:
                        raise ValueError('The tab layout changed.')
                    if view.workspace is None:
                        tabs.Workspace(view)
                    view.workspace.insert(review.layout, background=True)
                elif key == 'project':
                    if _project(parts[key]) != review.record['project_id']:
                        raise ValueError('The project changed.')
                    view.project_root = Path(parts[key])
                else:
                    session, revision = Sessions.existing(parts[key])
                    if revision != review.revisions[key]:
                        raise ValueError('Session changed.')
                    previous = view.sessions.name if view.sessions.identity == session.identity else ''
                    view.sessions = session
                    view.session_result(dict(lines=[], actions=[(pin, 'Pinned') for pin in session.pins]), previous)
                self.lines.append(f'Done · {LABELS[key]} · {parts[key]}')
            except plans.ERRORS as exc:
                self.lines.append(f'Failed · {LABELS[key]} · {exc}')
                self.lines.extend('Skipped · ' + LABELS[k] for k in local[i+1:])
                if review.plan:
                    self.lines.extend('Skipped · ' + step.label for step in review.plan.steps)
                self._chat(False)
                return
        # The planner records the desktop steps with their own undo receipts.
        # Restored tabs, projects and sessions remain open after a desktop undo.
        if local:
            console_activity.record(view, ['desk'], {})
        if review.plan:
            self.runner = Planner(self._fetch, review.plan, source=self.name)
            self.runner.phase = 'review'
            self.runner.key(view, 'y')
            self.running = True
            self.next_tick = time.monotonic()
        else:
            self._chat(True)

    def _fetch(self, argv):
        _private(self.view)
        if store.load(self.name) != (self.original, self.identity):
            raise ValueError(store.CHANGED)
        if 'workflow' in self.review.revisions:
            if workflows.snapshot(self.values['workflow'])[1] != self.review.revisions['workflow']:
                raise ValueError('Workflow changed. Review the desk again.')
        return console_cli.rpc(argv)

    def _chat(self, allowed):
        tid = self.review.record['parts'].get('chat')
        if not tid:
            return
        if not allowed:
            self.lines.append('Skipped · Resume Assistant chat')
            return
        try:
            _private(self.view)
            if _chat_revision(tid) != self.review.revisions['chat']:
                raise ValueError('Chat changed. Check /chats.')
            chat = Chat(tid)
            if chat.id != tid:
                raise ValueError('Chat changed.')
            # Keep the last-chat pointer of an unrelated active session intact.
            chat.handoff = True
            self.view.chat = chat
            self.view.offset = 0
            self.lines.append('Done · Resumed chat ' + tid)
        except plans.ERRORS as exc:
            self.lines.append(f'Failed · Resume Assistant chat · {exc}')

    def refresh(self):
        if not self.running:
            return
        run = self.runner
        run.tick(self.view)
        if run.running:
            self.next_tick = time.monotonic() + .05
            return
        self.running = False
        self.next_tick = None
        if run.note:
            self.lines.append('Stopped · ' + run.note)
        for i, step in enumerate(run.plan.steps):
            status, detail = run.outcomes.get(i, ('Skipped', []))
            self.lines.append(status + ' · ' + step.label)
            self.lines.extend('  ' + line for line in detail)
        if run.receipts:
            self.lines.append('Use /undo plan to review reversible desktop changes.')
        self.view.status()
        self._chat(not run.cancel and run.phase == 'done')

    def close(self):
        if self.running:
            self.runner.cancel = True
            self.runner.pool.shutdown(wait=False, cancel_futures=True)
            self.running = False
            self.next_tick = None

    def collection(self):
        if self.phase == 'list':
            return Collection('Desks', [Item(k, k) for k in self.keys], self.index,
                              lambda i: [('Choose what to restore', '\n'), ('Remove…', 'd')], 'd')
        if self.phase == 'choose':
            rows = [Item(k, LABELS[k], self.values.get(k, 'Unavailable')) for k in self.keys]

            def actions(i):
                key = self.keys[i]
                choices = [('Toggle', ' '), ('Review desk', '\n')]
                if len(self.options.get(key, ())) > 1:
                    choices.append(('Next choice', '\t'))
                return choices

            return Collection('Desk items', rows, self.index, actions, ' y')

    def key(self, view, key):
        if self.running:
            if key in BACK:
                self.runner.cancel = True
            return
        try:
            self.note = ''
            return self._key(key)
        except plans.ERRORS as exc:
            self.note = str(exc)
            if self.phase == 'review' and self.action != 'Remove':
                self.phase = 'choose'
                self.scroll = 0

    def _key(self, key):
        if key in BACK:
            if self.phase == 'review' and self.action != 'Remove':
                self.phase = 'choose'
                self.scroll = 0
                return
            if self.from_list and self.phase != 'list':
                self.keys = names()
                self.index = self.keys.index(self.name) if self.name in self.keys else 0
                self.phase = 'list'
                self.scroll = 0
                return
            return 'back'
        if key == curses.KEY_MOUSE:
            _, _, y, _, button = curses.getmouse()
            if y in self.cells and button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED |
                                             curses.BUTTON3_CLICKED):
                self.index = self.cells[y]
                if button & curses.BUTTON3_CLICKED:
                    return 'actions'
                if button & curses.BUTTON1_DOUBLE_CLICKED:
                    return self._key('\n')
                return
            if button & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if button & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        delta = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_PPAGE: -self.page,
                 curses.KEY_NPAGE: self.page, curses.KEY_HOME: -100000, curses.KEY_END: 100000}.get(key, 0)
        if self.phase in ('review', 'done'):
            self.scroll = max(0, min(self.last, self.scroll + delta))
            if self.phase == 'review' and key == 'y':
                self._approve()
            elif self.phase == 'done' and key in ENTER:
                return 'back'
            return
        if not self.keys:
            return
        if delta:
            self.index = max(0, min(len(self.keys)-1, self.index+delta))
            return
        item = self.keys[self.index]
        if self.phase == 'list':
            if key in ENTER:
                self._restore(item)
            elif key == 'd':
                self._remove(item)
        elif key in ENTER:
            self.review = self._review()
            self.lines = [f'{self.action} desk “{self.name}”', *self.review.lines]
            if self.action == 'Save':
                self.lines += ['Save these references locally, unencrypted. Nothing runs now.',
                               'Workflow and timer start unchecked each time you restore.']
            self.phase = 'review'
            self.scroll = 0
        elif key in (' ', '\t', curses.KEY_BTAB):
            if item not in self.values:
                self.note = self.missing[item]
            elif key == ' ':
                self.selected.symmetric_difference_update({item})
            elif len(options := self.options.get(item, ())) > 1:
                pos = options.index(self.values[item]) + (1 if key == '\t' else -1)
                self.values[item] = options[pos % len(options)]
                self.selected.add(item)

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        listing, choosing = self.phase == 'list', self.phase == 'choose'
        heading = 'Saved desks'
        if not listing:
            heading = {'choose': self.action + ' desk', 'review': 'Review',
                       'done': 'Restoring' if self.running else 'Desk results'}[self.phase]
            heading += '   /   ' + self.name
        put(0, 2, heading, 'title')
        palette.rail(put, 1, w, age, self.phase == 'review')
        self.cells.clear()
        top, bottom = 3, h-4
        warning = list(wrap(self.note, w-4))[:min(5, bottom-top)] if self.note else []
        bottom -= max(0, len(warning)-1)
        hint = ''
        if listing or choosing:
            gap = 2 if len(self.keys)*2 <= bottom-top else 1
            self.page = max(1, (bottom-top)//gap)
            self.scroll = max(0, min(self.scroll, self.index))
            self.scroll = max(self.scroll, self.index-self.page+1)
            if listing:
                if not self.keys:
                    put(top, 2, 'No saved desks.', 'muted')
                hint = '/desk save NAME'
                keys = 'Enter Choose   → Actions   / Filter   Esc Back' if w >= 51 else 'Enter Open  Esc Back'
            else:
                hint = f'{len(self.selected)} of {len(self.keys)} selected'
                keys = 'Enter Review   Space Toggle   Esc Cancel'
                if self.action == 'Save':
                    keys = 'Enter Review   Space Toggle   Tab Choose   Esc Cancel'
                if w < width(keys)+4:
                    keys = 'Enter  Space  Esc' if w < 36 else 'Enter Review  Space Toggle  Esc'
            for i in range(self.scroll, min(len(self.keys), self.scroll+self.page)):
                item = self.keys[i]
                y = top + (i-self.scroll)*gap
                self.cells[y] = i
                active = i == self.index
                tone = palette.selection(0) if active else 'text'
                if active:
                    put(y, 1, ' '*(w-3), tone)
                put(y, 2, '›' if active else ' ', tone)
                if listing:
                    put(y, 4, item, tone)
                    if active:
                        hint = item + '   ·   /desk save NAME'
                    continue
                enabled = item in self.selected
                value = self.values.get(item, 'Unavailable')
                if item == 'project' and not active:
                    value = Path(value).name
                mark = '✓' if enabled else '○' if item in self.values else '–'
                put(y, 4, mark, tone if active else 'good' if enabled else 'muted')
                label = LABELS[item]
                if w >= 52:
                    put(y, 7, label, tone)
                    put(y, 34, value, tone if active else 'muted')
                else:
                    put(y, 6, SHORT[item], tone)
                if active:
                    if item not in self.values:
                        hint = self.missing[item]
                    elif len(options := self.options.get(item, ())) > 1:
                        hint = f'Tab · {options.index(value)+1}/{len(options)}   {value}'
                    elif w < 52 or width(value) > w-36:
                        hint = value
        else:
            self.page = bottom-top
            rows = [part for line in self.lines for part in wrap(line, w-5, True)]
            self.last = max(0, len(rows)-self.page)
            self.scroll = min(self.scroll, self.last)
            for i, line in enumerate(rows[self.scroll:self.scroll+self.page], top):
                tone = 'warning' if line.startswith(('Failed', 'Stopped', 'Partial', 'Unknown')) else (
                    'good' if line.startswith('Done') else 'muted' if line.startswith((' ', 'Skipped')) else 'text')
                put(i, 2, line, tone)
            if self.last:
                hint = f'↑↓ Scroll   {self.scroll+1}–{self.scroll+self.page} of {len(rows)}'
            if self.running:
                run = self.runner
                hint = f'{len(run.outcomes)}/{run.size}   {run.plan.steps[run.index].label}'
                keys = 'Stopping…' if run.cancel else 'Esc Stop remaining steps'
            elif self.phase == 'review':
                keys = f'y {self.action}   Esc Back'
            else:
                keys = 'Esc Back'
        if warning:
            for i, line in enumerate(warning):
                put(bottom+i, 2, line, 'warning')
        else:
            put(bottom, 2, clip(hint, w-4), 'muted')
        put(h-3, 1, '─'*(w-3), 'rule')
        put(h-2, 2, keys, 'warning' if self.phase == 'review' else 'accent')
        view.screen.move(h-2, 0)
        view.screen.refresh()
