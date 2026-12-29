# SPDX-License-Identifier: GPL-2.0-or-later
"""Browse a private Notes library, or stage new material for review in Notes."""
from concurrent.futures import ThreadPoolExecutor
import curses
import json
import os
import sys
import time

import console_cli
import console_lists as lists
from console_rich import clip, wrap
import notes_mcp


def _check_access():
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise PermissionError('Use the authorized Desktop MCP tools in agent sessions.')
    status = console_cli.rpc(['status'])
    if status.get('sharing') is not False or any(status.get(key) for key in (
            'locked', 'protected', 'redacted', 'offline', 'unavailable', 'error')):
        raise PermissionError('Check screen sharing and desktop access.')


def _input():
    if sys.stdin.isatty():
        raise ValueError('Pipe text or JSON into this command.')
    text = sys.stdin.read(1024 * 1024 + 1)
    if len(text) > 1024 * 1024:
        raise ValueError('Use at most 1 MiB of text.')
    return text


def _json_input():
    try:
        return json.loads(_input())
    except (json.JSONDecodeError, RecursionError) as exc:
        raise ValueError('Check the JSON sent to Notes.') from exc


def _steps(labels):
    if not 2 <= len(labels) <= 24:
        raise ValueError('Give the diagram a title and 2 to 24 steps.')
    nodes, edges = [], []
    for i, label in enumerate(labels, 1):
        kind = 'start' if i == 1 else 'end' if i == len(labels) else 'process'
        nodes.append(dict(key=str(i), kind=kind, label=label))
        if i > 1:
            edges.append({'from': str(i - 1), 'to': str(i)})
    return dict(nodes=nodes, edges=edges)


def handle(args, *, interactive=False):
    match args:
        case [] | ['list'] | ['collections'] | ['collection', _, *_]:
            tool, fields = 'notes_list', {}
        case ['search', _, *_]:
            tool, fields = 'notes_search', dict(query=' '.join(args[1:]))
        case ['show', key]:
            tool, fields = 'notes_read', dict(id=key)
        case ['open', key]:
            tool, fields = 'notes_open', dict(id=key)
        case ['draft', title, text] if text != '--stdin' or not interactive:
            tool = 'notes_create_draft'
            fields = dict(title=title, text=_input() if text == '--stdin' else text)
        case ['propose', key, revision, '--stdin'] if not interactive:
            tool, fields = 'notes_propose_edits', dict(id=key, revision=revision, objects=_json_input())
        case ['canvas', title, '--stdin'] if not interactive:
            tool, fields = 'notes_create_canvas', dict(title=title, objects=_json_input())
        case ['diagram', title, *target, '--stdin'] if not interactive and len(target) in (0, 2):
            graph = _json_input()
            if not isinstance(graph, dict) or graph.keys() != {'nodes', 'edges'}:
                raise ValueError('Pipe a JSON object with nodes and edges into this command.')
            tool, fields = 'notes_create_diagram', dict(title=title, **graph)
            if target:
                fields.update(id=target[0], revision=target[1])
        case ['diagram', title, *labels] if '--stdin' not in labels:
            tool, fields = 'notes_create_diagram', dict(title=title, **_steps(labels))
        case ['selection'] if not interactive:
            tool, fields = 'notes_get_selection', {}
        case ['inspect', key] if not interactive:
            tool, fields = 'notes_inspect_diagram', dict(id=key)
        case ['render', key, revision] if not interactive:
            tool, fields = 'notes_render_region', dict(id=key, revision=revision)
        case ['compare', key, commit] if not interactive:
            tool, fields = 'notes_compare_source', dict(id=key, source_revision=commit)
        case ['wireframe', title, '--stdin'] if not interactive:
            tool, fields = 'notes_create_wireframe', dict(title=title, controls=_json_input())
        case ['table', title, '--stdin'] if not interactive:
            table = _json_input()
            if not isinstance(table, dict) or table.keys() != {'columns', 'rows'}:
                raise ValueError('Pipe a JSON object with columns and rows into this command.')
            tool, fields = 'notes_create_table', dict(title=title, **table)
        case ['patch', key, revision, '--stdin'] if not interactive:
            changes = _json_input()
            if not isinstance(changes, dict) or not changes.keys() <= {'updates', 'objects'}:
                raise ValueError('Pipe a JSON object with updates or objects into this command.')
            tool, fields = 'notes_propose_patch', dict(id=key, revision=revision, **changes)
        case ['annotate', key, revision, '--stdin'] if not interactive:
            tool, fields = 'notes_annotate', dict(id=key, revision=revision, annotations=_json_input())
        case ['review', key, revision, '--stdin'] if not interactive:
            tool, fields = 'notes_create_review', dict(id=key, revision=revision, findings=_json_input())
        case _:
            raise ValueError('Use /notes, /notes search TEXT, /notes collection NAME, /notes show ID, '
                             '/notes open ID, /notes draft "Title" "Text" or /notes diagram "Title" "Start" "End".')
    _check_access()
    data = notes_mcp.dispatch(tool, fields, agent=False)
    _check_access()
    if args == ['collections']:
        names = sorted({name for row in data['notes'] for name in row['collections']}, key=str.casefold)
        return dict(collections=names, lines=names or ['No collections yet.'])
    if 'notes' in data:
        if args[:1] == ['collection']:
            name = ' '.join(args[1:])
            data['notes'] = [r for r in data['notes'] if name in r['collections']]
        data['lines'] = [f"{r['id']}   {r['title']}" for r in data['notes']] or ['No matching notes.']
    elif 'note' in data:
        data['lines'] = list(notes_mcp.lines(data['note']))
    elif 'matches' in data:
        data['lines'] = ['Source revision matches.' if data['matches'] else 'Source revision differs.']
    elif 'png' in data:
        data['lines'] = ['Use --json to read the selection as a base64 PNG.']
    elif 'objects' in data or 'nodes' in data:
        items = data['objects'] if 'objects' in data else data['nodes'] + data['edges']
        data['lines'] = list(notes_mcp.lines(dict(title=f"{data['id']}   {data['revision']}", objects=items)))
    else:
        data['lines'] = [data['status']]
    return data


class Notes:
    """The console clears this panel at lock or screen sharing, including its filter."""
    tab_title = 'Notes'

    def __init__(self, view, args):
        self.worker = ThreadPoolExecutor(max_workers=1)
        self.collections = self.browser = self.detail = self.job = None
        self.notice = ''
        self.page = 1
        self.offset = 0
        self._start(args)

    def collection(self):
        # This panel owns its private filter and menu so they leave with it.
        return None

    def close(self):
        self.worker.shutdown(wait=False, cancel_futures=True)
        self.collections = self.browser = self.detail = self.job = self.next_tick = None
        self.notice = ''

    def _start(self, args):
        self.job = self.worker.submit(handle, args, interactive=True)
        self.notice = 'Opening Notes…' if args[:1] in (['open'], ['draft'], ['diagram']) else 'Reading Notes…'
        self.next_tick = time.monotonic() + .05

    def refresh(self):
        if not self.job.done():
            self.next_tick = time.monotonic() + .05
            return
        job, self.job, self.next_tick = self.job, None, None
        self.notice = ''
        try:
            data = job.result()
        except (OSError, ValueError, RuntimeError) as error:
            self.notice = console_cli.clean(error)
            return
        if 'notes' in data:
            self.collections = self.browser
            rows = [lists.Item(row['id'], console_cli.clean(row['title']),
                               console_cli.clean(', '.join(row['collections']))) for row in data['notes']]
            spec = lists.Collection('Notes', rows, 0, lambda i: [('Read', 'show'), ('Open in Notes', 'open')])
            self.browser = lists.Browser(spec, root=True)
            if not rows:
                self.notice = data['lines'][0]
        elif 'collections' in data:
            rows = [lists.Item(name, console_cli.clean(name)) for name in data['collections']]
            spec = lists.Collection('Collections', rows, 0, lambda i: [('Show notes', 'collection')])
            self.browser = lists.Browser(spec, root=True)
            if not rows:
                self.notice = data['lines'][0]
        elif 'note' in data:
            self.detail = data
            self.offset = 0
        else:
            self.notice = data['status']

    def key(self, view, key):
        if self.job or not (self.browser or self.detail):
            if key in lists.BACK:
                return 'back'
            return
        if self.detail:
            if key in lists.BACK:
                if not self.browser:
                    return 'back'
                self.detail = None
                self.notice = ''
            elif key in lists.ENTER:
                self._start(['open', self.detail['note']['id']])
            else:
                moves = {curses.KEY_DOWN: 1, curses.KEY_UP: -1, curses.KEY_PPAGE: -self.page, curses.KEY_NPAGE: self.page}
                self.offset = max(0, self.offset + moves.get(key, 0))
            return
        action = self.browser.key(key)
        if action == 'back':
            if self.collections:
                self.browser, self.collections = self.collections, None
                self.notice = ''
                return
            return 'back'
        if action:
            self.browser.stack.clear()
            self._start([action, self.browser.selected])

    def draw(self, view, put, h, w, age=None):
        if self.browser and not self.detail:
            if self.notice and not self.browser.stack:
                put(3, 2, clip(self.notice, w - 4), 'accent')
            return self.browser.draw(view, put, h, w, age)
        palette = view.palette
        put(0, 2, 'Notes', 'title')
        palette.rail(put, 1, w, age)
        if self.detail:
            self.page = max(1, h - 6)
            if self.detail.get('width') != w:
                self.detail['width'] = w
                self.detail['wrapped'] = [line for s in self.detail['lines'] for part in str(s).splitlines() or ['']
                                          for line in wrap(console_cli.clean(part), w - 4)]
            lines = self.detail['wrapped']
            self.offset = min(self.offset, max(0, len(lines) - self.page))
            for i, line in enumerate(lines[self.offset:self.offset+self.page]):
                put(2 + i, 2, clip(line, w - 4), 'title' if i + self.offset == 0 else 'text')
        hint = 'Enter Open in Notes   Esc Back' if self.detail else 'Esc Back'
        put(h - 3, 2, clip(self.notice, w - 4), 'accent')
        put(h - 2, 2, clip(hint, w - 4), 'muted')
        view.screen.move(h - 2, 0)
        view.screen.refresh()
