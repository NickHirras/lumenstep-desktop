# SPDX-License-Identifier: GPL-2.0-or-later
"""Local, named work queues. Store only explicit drafts, assignments and links to replies."""
from copy import deepcopy
import curses
from console_lists import Collection, Item
import json
import math
import os
from pathlib import Path
import time

import console_cli
import console_comparisons as links
import console_storage as storage
from console_compare import Compare, _BACK, _ENTER, _ERRORS
from console_rich import clip, resize_split, width, wrap
from console_team_editor import Draft, validate

_LIMIT = 32
_BYTES = 256 * 1024
_CHANGED = 'Board changed elsewhere. Reopen it before continuing.'
_INVALID = 'Invalid board data.'


def _folder(create=False):
    base = Path(os.getenv('XDG_STATE_HOME') or Path.home()/'.local/state')
    return storage.private_directory(base/'lumenstep'/'boards', 'board', create=create)


def _names(fd):
    return storage.names(fd, links._NAME.fullmatch, _LIMIT, 'boards')


def names():
    with _folder() as fd:
        return _names(fd)


def _name(name):
    links._name(name)
    if name in ('list', 'show'):
        raise ValueError('Choose a name other than list or show.')


def _text(value, limit, empty=False):
    if (not isinstance(value, str) or not value.isprintable() or len(value) > limit
            or value != value.strip() or not empty and not value):
        raise ValueError(_INVALID)


def _validate(board):
    if not isinstance(board, dict) or set(board) != {'team', 'instructions', 'tasks'}:
        raise ValueError(_INVALID)
    _text(board['instructions'], 1024, True)
    team, tasks = board['team'], board['tasks']
    if (not isinstance(team, list) or len(team) not in (0, 2, 3)
            or not isinstance(tasks, list) or len(tasks) > _LIMIT):
        raise ValueError(_INVALID)
    for member in team:
        if not isinstance(member, list) or len(member) != 5:
            raise ValueError(_INVALID)
        for i, value in enumerate(member):
            _text(value, 512, i == 2)
        validate(*member[3:])
    if len({m[3].casefold() for m in team}) != len(team) or len({tuple(m[:2]) for m in team}) != len(team):
        raise ValueError('Use distinct roles and models.')
    for i, task in enumerate(tasks):
        if not isinstance(task, dict) or set(task) != {'text', 'after', 'refs'}:
            raise ValueError(_INVALID)
        _text(task['text'], 2048)
        after = task['after']
        if after is not None and (type(after) is not int or not 0 <= after < i):
            raise ValueError(_INVALID)
        if task['refs'] is not None and task['refs'] != []:
            links._validate('team', task['refs'])


def _read(fd, name):
    raw, info = storage.read(fd, name, 'board', _BYTES)
    if raw is None:
        return None, None
    if len(raw) > _BYTES:
        raise ValueError(_INVALID)
    try:
        data = json.loads(raw)
    except (RecursionError, ValueError):
        raise ValueError(_INVALID) from None
    _validate(data)
    return data, (info.st_dev, info.st_ino, info.st_ctime_ns)


def _load(name):
    _name(name)
    with _folder() as fd:
        return _read(fd, name)


def _save(name, revision, data):
    _name(name)
    if data is not None:
        _validate(data)
        raw = json.dumps(data, ensure_ascii=False).encode()
        if len(raw) > _BYTES:
            raise ValueError('Board full. Copy the team to a new board.')
    with _folder(create=data is not None) as fd:
        if _read(fd, name)[1] != revision:
            raise ValueError(_CHANGED)
        if data is None:
            if revision is None:
                raise ValueError(_CHANGED)
            os.unlink(name + '.json', dir_fd=fd)
            return
        if revision is None and len(_names(fd)) >= _LIMIT:
            raise ValueError('Keep up to 32 boards.')
        storage.publish(fd, name, raw, replace=revision is not None)
        return _read(fd, name)[1]


def _parse(args):
    if not args or args == ['list']:
        return None
    if len(args) == 1 or len(args) == 2 and args[0] == 'show':
        _name(args[-1])
        return args[-1]
    raise ValueError('Use /board NAME or /board list.')


def handle(args):
    name = _parse(args)
    if not name:
        saved = names()
        return dict(boards=saved, lines=saved or ['No boards yet. Try /board Trails in Lumen.'])
    data, _ = _load(name)
    if data is None:
        raise ValueError('No such board.')
    tasks = data['tasks']
    linked = sum(bool(t['refs']) for t in tasks)
    unknown = sum(t['refs'] == [] for t in tasks)
    return dict(name=name, models=len(data['team']), tasks=len(tasks), linked=linked, unknown=unknown,
                lines=[f"{name} · {len(data['team'])} models · {len(tasks)} tasks",
                       f'{linked} linked to conversations · {unknown} unknown submissions'])


def _metrics(reply):
    usage = reply.get('usage')
    usage = usage if isinstance(usage, dict) else {}
    parts = [f"{len(reply.get('text') or '')} characters", f"{len(reply.get('tools') or [])} tools"]
    for key in ('input_tokens', 'output_tokens'):
        n = usage.get(key)
        if type(n) is int and 0 <= n < 10**15:
            parts.append(f"{n} {key.replace('_', ' ')}")
    cost = usage.get('cost_usd', reply.get('total_cost_usd'))
    if type(cost) in (float, int) and 0 <= cost < 10**9 and math.isfinite(cost):
        parts.append(f'USD {cost:.6f}')
    return ' · '.join(parts)


def states(broker, groups):
    """Read only the original assignments, even after independent follow-ups."""
    from console_compare import _reply
    results = {}
    for group in groups:
        flat = group.split()
        if len(flat) not in (4, 6):
            raise ValueError(_INVALID)
        refs = [list(p) for p in zip(flat[::2], flat[1::2])]
        links._validate('team', refs)
        try:
            links.resolve(broker, 'team', refs)
        except ValueError:
            results.update((tid, 'Unavailable') for tid, _ in refs)
        else:
            for tid, mid in refs:
                results[tid] = _reply(broker, tid, mid)['state']
    return dict(states=results)


def artifacts(broker, flat):
    """Under the broker lock. Return complete text blocks only, never tool arguments or files."""
    from console_results import _blocks
    from console_team import assignment
    from capture_cli import REPLY_LIMIT
    _, threads = links.resolve(broker, 'team', [list(p) for p in zip(flat[::2], flat[1::2])])
    lines = []
    for thread in threads:
        reply = thread['messages'][1]
        lines += [assignment(thread)[0] + ' · ' + reply['model_label'], _metrics(reply)]
        if ((thread['running'] and len(thread['messages']) == 2) or reply.get('error')
                or reply.get('stopped') or reply.get('copied')):
            lines.append('No completed answer.')
        else:
            text = reply.get('text') or ''
            if len(text) > REPLY_LIMIT:
                raise ValueError('Open the conversation to read this large reply.')
            for block in _blocks(text):
                if block.kind in ('Code', 'Table'):
                    lines += [block.label, *block.text.expandtabs(4).splitlines()]
        lines.append('')
    return dict(lines=lines)


def _blank():
    return dict(instructions='', team=[], tasks=[])


def _flat(task):
    return [v for pair in task['refs'] for v in pair]


class Board:
    def __init__(self, view, args):
        self.rpc = console_cli.rpc
        self.project = getattr(view, 'project_root', None)
        self.split_offset = self.edge = 0
        name = _parse(args)
        self.from_list = not name
        self._open(name, existing=args[:1] == ['show'])

    def _open(self, name, existing=False):
        saved = names()
        data, revision = _load(name) if name else (None, None)
        if existing and data is None:
            raise ValueError('No such board.')
        self.name, self.saved, self.revision = name, saved, revision
        self.data = data or _blank()
        self.index = 0
        self.rows = {}
        self.page = 1
        self._reset()

    def _reset(self):
        self.draft = self.panel = self.next_tick = None
        self.note = self.mode = ''
        self.scroll = 0
        self.refresh()

    def close(self):
        self.panel = self.draft = self.next_tick = None

    @property
    def task(self):
        if not self.data['tasks']:
            raise ValueError('Add a task with a.')
        return self.data['tasks'][self.index]

    def refresh(self):
        self.next_tick = None
        if self.panel:
            self.panel.refresh()
            self.next_tick = self.panel.next_tick
            return
        self.states = {}
        if not any(t['refs'] for t in self.data['tasks']) or self.mode:
            return
        try:
            groups = [' '.join(_flat(t)) for t in self.data['tasks'] if t['refs']]
            self.states = self.rpc(['_chat', 'team', 'board-status', *groups])['states']
            if any(self.states.get(tid) in ('Running', 'Permission', 'Needs answer', 'Stopping')
                   for t in self.data['tasks'] for tid, _ in t['refs'] or []):
                self.next_tick = time.monotonic() + 2
        except _ERRORS as exc:
            self.note = str(exc)

    def _status(self, task):
        refs = task['refs']
        if refs is None:
            return 'Ready' if task['after'] is None else f"After {task['after']+1}"
        if not refs:
            return 'Check /agents'
        states = [self.states.get(tid, 'Linked') for tid, _ in refs]
        return next((s for s in states if s != 'Completed'), 'Completed')

    def _edit(self, action, value='', limit=48):
        self.mode, self.next_tick = 'edit', None
        self.action = action
        self.draft = Draft('Stored locally on this board')
        self.draft.compact_title = 'Local draft'
        self.draft.labels = (action,)
        self.draft.fields = [value]
        self.draft.pos = len(value)
        self.draft.limits = (limit,)

    def paste(self, text):
        if self.panel:
            self.panel.paste(text)
        elif self.mode == 'edit':
            self.note = self.draft.paste(text)

    def _review(self, title, lines, updated, name=None):
        self.pending = name or self.name, None if name else self.revision, updated
        self.mode, self.title, self.lines = 'save', title, lines
        self.scroll, self.next_tick = 0, None

    def _submit_edit(self):
        value = self.draft.fields[0].strip()
        updated = deepcopy(self.data)
        if self.action in ('New board', 'Copy team'):
            _name(value)
            if value in names():
                raise ValueError('Choose a new name.')
            new = _blank()
            if self.action == 'Copy team':
                new['team'] = updated['team']
            self._review(self.action, [value, 'No instructions or tasks copied.', *self._team_lines(new)], new, value)
        elif self.action == 'Instructions':
            updated['instructions'] = value
            self._review('Save instructions', ['Include with future tasks on this board.', value or 'Clear instructions.'], updated)
        else:
            if not value:
                raise ValueError('Enter a task.')
            after = self.index if self.action == 'Handoff' else None
            item = dict(text=value, after=after, refs=None)
            if self.action == 'Edit task':
                item['after'] = self.task['after']
                updated['tasks'][self.index] = item
            else:
                if len(updated['tasks']) == _LIMIT:
                    raise ValueError('Copy the team to a new board for more tasks.')
                updated['tasks'].append(item)
            lines = ['Keep this draft locally. Nothing will be sent.', value]
            if item['after'] is not None:
                lines.append(f"Requires completed replies from task {item['after']+1}.")
            self._review('Save task', lines, updated)

    @staticmethod
    def _team_lines(data):
        for provider, model, effort, role, task in data['team']:
            yield ' · '.join(filter(None, (role, provider, model, effort)))
            yield task

    def _choose(self, question, sending):
        panel = Compare(question, self.rpc, kind='team')
        options = panel.catalog['options']
        for provider, model, effort, role, task in self.data['team']:
            index = next((i for i, o in enumerate(options) if
                          (o['provider'], o['model'], o['effort']) == (provider, model, effort)), None)
            if index is None:
                if sending:
                    raise ValueError('A model changed. Use t to update the team.')
                panel.note = 'A saved model changed. Select a replacement.'
                continue
            panel.picks.append(index)
            panel.tasks[index] = (role, task)
        return panel

    def _team_review(self):
        panel = self.panel
        if len(panel.picks) not in (2, 3):
            raise ValueError('Choose two or three models.')
        updated = deepcopy(self.data)
        team = updated['team'] = []
        for i in panel.picks:
            o = panel.catalog['options'][i]
            team.append([o['provider'], o['model'], o['effort'], *panel._assignment(i)])
        _validate(updated)
        self._review('Save team', ['Store these assignments locally for future tasks.', *self._team_lines(updated)], updated)
        self.panel = None

    def _commit(self):
        name, revision, updated = self.pending
        rev = _save(name, revision, updated)
        if name != self.name or updated is None:
            self._open(name if updated else None)
        else:
            if len(updated['tasks']) > len(self.data['tasks']):
                self.index = len(updated['tasks'])-1
            self.revision, self.data = rev, updated
            self._reset()

    def _run(self):
        task = self.task
        if task['refs'] == []:
            raise ValueError('Submission uncertain. Check /agents before creating another task.')
        if task['refs']:
            snapshot = self.rpc(['_chat', 'comparisons', 'restore', 'team', *_flat(task)])
            self.panel = Compare(snapshot['question'], self.rpc, kind='team', restored=snapshot)
        else:
            if not self.data['team']:
                raise ValueError('Use t to choose a team first.')
            question = task['text']
            if self.data['instructions']:
                question = 'Project instructions\n' + self.data['instructions'] + '\n\nTask\n' + question
            prior = []
            if task['after'] is not None:
                source = self.data['tasks'][task['after']]
                if not source['refs']:
                    raise ValueError(f"Complete task {task['after']+1} first.")
                prior = [str(len(source['refs'])), *_flat(source)]
            panel = self._choose(question, True)
            frozen = [question, *(v for i in panel.picks for v in (str(i), *panel.tasks[i]))]
            action = 'handoff' if prior else 'tasks'
            result = self.rpc(['_chat', 'team', action+'-review', panel.catalog['revision'], question, *prior, *frozen[1:]])
            if prior:
                panel.disclosure = f"Share all answers from task {task['after']+1} with every model below."
            panel.prompts = result['prompts']
            panel.phase, panel.token, panel.frozen = 'review', result['token'], frozen
            self.prior, self.panel = prior, panel
        self.mode = 'task'
        self.next_tick = self.panel.next_tick

    def _send(self):
        # Publish a claim before crossing the socket. If the reply is lost, a
        # restart must not offer to submit already accepted work again.
        task = self.task
        changed = deepcopy(self.data)
        changed['tasks'][self.index]['refs'] = []
        self.revision = _save(self.name, self.revision, changed)
        self.data = changed
        panel = self.panel
        panel.phase = 'results'
        self.mode = 'task'
        action = 'handoff-send' if self.prior else 'tasks-send'
        try:
            answer = self.rpc(['_chat', 'team', action, panel.token, panel.question, *self.prior, *panel.frozen[1:]])
            if answer.get('error') or len(answer['refs']) != len(panel.picks):
                raise ValueError('Submission interrupted. Check /agents.')
            task['refs'] = answer['refs']
            done = deepcopy(changed)
            done['tasks'][self.index] = task
            self.revision = _save(self.name, self.revision, done)
            self.data = done
        except _ERRORS:
            self._reset()
            raise
        self.panel = None
        self.mode = ''
        self._run()

    def collection(self):
        if self.panel:
            return self.panel.collection()
        if self.mode:
            return
        if not self.name:
            return Collection('Boards', [Item(n, n) for n in self.saved], self.index,
                              lambda i: [('Open', '\n'), ('New board', 'n')], 'n')
        rows = [Item(i, t['text'], self._status(t)) for i, t in enumerate(self.data['tasks'])]

        def actions(i):
            task = self.data['tasks'][i]
            choices = [('Open' if task['refs'] else 'Review', '\n'), ('Handoff', 'h')]
            if task['refs'] is None:
                choices.append(('Edit task', 'e'))
            elif task['refs']:
                choices.append(('Artifacts and usage', 'v'))
            return choices + [('Add task', 'a'), ('Choose team', 't'), ('Instructions', 'i')]

        return Collection(self.name, rows, self.index, actions, 'ntipcdah ev')

    def key(self, view, key):
        try:
            return self._key(key)
        except _ERRORS as exc:
            if self.panel:
                self.panel.note = str(exc)
            else:
                self.note = str(exc)

    def _key(self, key):
        self.note = ''
        if self.panel:
            if self.mode == 'choose' and self.panel.phase == 'choose' and key in _ENTER:
                return self._team_review()
            if self.panel.phase == 'review':
                if key in _BACK:
                    return self._reset()
                if key == 'y':
                    return self._send()
            target = self.panel.key(key)
            self.next_tick = self.panel.next_tick
            if target == 'back':
                self._reset()
            elif target:
                return 'open_chat', target
            return
        if self.mode == 'edit':
            if key in _BACK:
                self._reset()
            elif key in _ENTER:
                self._submit_edit()
            else:
                self.note = self.draft.key(key)
            return
        if self.mode in ('save', 'preview'):
            if key in _BACK:
                if self.mode == 'save' and self.draft:
                    self.mode = 'edit'
                else:
                    self._reset()
            elif key == 'y' and self.mode == 'save':
                self._commit()
            elif key in (curses.KEY_NPAGE, curses.KEY_PPAGE, curses.KEY_DOWN, curses.KEY_UP):
                self.scroll += {curses.KEY_DOWN: 1, curses.KEY_UP: -1, curses.KEY_NPAGE: self.page,
                                curses.KEY_PPAGE: -self.page}[key]
            return
        if key in _BACK:
            if self.name and self.from_list:
                self._open(None)
                return
            return 'back'
        if key == 'n':
            self._edit('New board')
            return
        items = self.data['tasks'] if self.name else self.saved
        if self.name and (offset := resize_split(self.split_offset, key)) is not None:
            self.split_offset = offset
            return
        if key == curses.KEY_MOUSE:
            _, x, y, _, button = curses.getmouse()
            if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED) and x < self.edge and y in self.rows:
                self.index = self.rows[y]
                if button & curses.BUTTON1_DOUBLE_CLICKED:
                    return self._key('\n')
            elif button & curses.BUTTON4_PRESSED:
                return self._key(curses.KEY_UP)
            elif button & curses.BUTTON5_PRESSED:
                return self._key(curses.KEY_DOWN)
        elif key in (curses.KEY_DOWN, curses.KEY_UP) and items:
            self.index = (self.index + (1 if key == curses.KEY_DOWN else -1)) % len(items)
        elif not self.name:
            if key in _ENTER and items:
                self._open(items[self.index], True)
        elif key == 't':
            self.panel = self._choose('Choose reusable assignments for ' + self.name, False)
            self.mode, self.next_tick = 'choose', None
        elif key == 'i':
            self._edit('Instructions', self.data['instructions'], 1024)
        elif key == 'p':
            if not self.project:
                raise ValueError('Select a project with /project PATH first.')
            label = Path(self.project).name
            value = ('Project ' + label + '. ' + self.data['instructions']).strip()
            _text(value, 1024)
            self._edit('Instructions', value, 1024)
        elif key == 'c':
            self._edit('Copy team')
        elif key == 'd' and self.revision:
            self._review('Delete board', ['Remove ' + self.name + ' and all saved tasks?',
                                          'Keep the original conversations in Assistant.'], None)
        elif key == 'a':
            self._edit('Task', limit=2048)
        elif key == 'h' and items:
            self._edit('Handoff', limit=2048)
        elif key == 'e' and items and self.task['refs'] is None:
            self._edit('Edit task', self.task['text'], 2048)
        elif key == 'v' and items and self.task['refs']:
            result = self.rpc(['_chat', 'team', 'artifacts', *_flat(self.task)])
            self.lines = result['lines']
            self.mode, self.title, self.next_tick, self.scroll = 'preview', 'Artifacts and usage', None, 0
        elif key in _ENTER:
            self._run()
        elif key == '\x12':
            self.refresh()

    def draw(self, view, put, h, w, age=None):
        if self.panel:
            self.panel.draw(view, put, h, w, age)
            return
        cells = w-5
        reviewing = self.mode == 'save'
        title = (self.title if self.mode in ('save', 'preview') else
                 self.action if self.mode == 'edit' else self.name or 'Agent boards')
        if w >= 42:
            title = 'lumen  /  ' + ('Board  /  ' if self.name else '') + title
        put(0, 2, clip(title, cells), 'title')
        if w >= 42:
            for i, char in enumerate('lumen'):
                put(0, 2+i, char, view.palette.ink(i/4))
        put(1, 1, '─'*(w-3), 'rule')
        if self.mode == 'edit':
            self.draft.draw(view, put, h, w, age, self.note)
            return
        if self.mode in ('save', 'preview'):
            self.page = h-6
            lines = [s for line in self.lines for s in wrap(line, cells, True)]
            self.scroll = min(max(0, self.scroll), max(0, len(lines)-self.page))
            for y, line in enumerate(lines[self.scroll:self.scroll+self.page], 3):
                put(y, 2, line, 'text')
            position = f'{self.scroll+1}–{min(len(lines), self.scroll+self.page)} of {len(lines)}'
            put(2, 2, position, 'muted')
            controls = 'Esc Back'
            if reviewing:
                controls = ('y Delete' if self.pending[2] is None else 'y Save') + '  Esc Back'
            hint = 'PgUp/PgDn Scroll'
        else:
            items = self.data['tasks'] if self.name else self.saved
            self.rows = {}
            start = 4
            if self.name:
                roles = [m[3] for m in self.data['team']]
                put(2, 2, clip('  ·  '.join(roles) or 't  Choose a team', cells), 'accent')
                if h >= 16:
                    put(3, 2, clip(self.data['instructions'] or 'i  Add project instructions', cells), 'muted')
                    start = 5
                controls = '↑↓ Move   Enter Review or open   → Actions   / Filter   a Add   e Edit'
                hint = 't Team   i Instructions   p Project   c Copy team   d Delete board   Esc Back'
                if w < 80:
                    controls, hint = 'a Add  t Team  Enter', 'h Next  i Setup  Esc'
            else:
                put(2, 2, 'Saved on this device', 'muted')
                controls, hint = 'n New   Enter Open   → Actions   / Filter', '↑↓ Move   Esc Back'
            if not items:
                label = 'a  Add the first task' if self.name else 'n  Create a board'
                put(start, 2, label, 'text')
            wide = bool(self.name and items and w >= 84 and h >= 17)
            edge = self.edge = max(32, min(w-34, w//2+self.split_offset)) if wide else w-2
            if wide:
                if w >= 98:
                    controls += '   Ctrl+B/F Resize'
                for y in range(start, h-4):
                    put(y, edge, '│', 'rule')
                put(start, edge+3, f'Task {self.index+1}   ·   {self._status(self.task)}', 'accent')
                if self.next_tick:
                    view.palette.stream(put, w, self.next_tick, view.sweep.enabled)
                for y, line in enumerate(wrap(self.task['text'], w-edge-6), start+2):
                    if y >= h-4:
                        put(h-4, edge+3, '…', 'muted')
                        break
                    put(y, edge+3, line, 'text')
            first = max(0, self.index-(h-start-4))
            for y, i in enumerate(range(first, min(len(items), first+h-start-3)), start):
                self.rows[y] = i
                label = items[i]
                if self.name:
                    status = self._status(label)
                    label = f'{i+1:2}  {status:<13}  ' + label['text'] if edge >= 36 else f'{i+1} {status} ' + label['text']
                active = self.index == i
                row = clip(('❯ ' if active else '  ') + label, edge-3)
                put(y, 2, row + ' '*(edge-3-width(row)), view.palette.selection(0) if active else 'text')
        view.palette.rail(put, h-3, w, age, reviewing)
        put(h-2, 2, clip(controls, cells), 'warning' if reviewing else 'accent')
        put(h-1, 2, clip(self.note or hint, cells), 'warning' if self.note else 'muted')
        view.screen.move(h-2, 1)
        view.screen.refresh()
