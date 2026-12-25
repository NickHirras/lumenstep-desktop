# SPDX-License-Identifier: GPL-2.0-or-later
"""Short-lived references to visible local results. Never turn an ordinal into a new search."""
import curses
from dataclasses import dataclass, replace
from datetime import date
from functools import cached_property
import os
from pathlib import Path
import re
import time

import console_cli
import console_find as find
import console_intents as intents
import console_references as refs
import console_search as search
from console_lists import Item, BACK
from console_rich import clip, width, wrap


_ORDINALS = 'first second third fourth fifth sixth seventh eighth ninth tenth'.split()
_ORD = '|'.join(_ORDINALS + ['last', 'next', 'previous', r'#?[1-9][0-9]{0,3}(?:st|nd|rd|th)?'])
_NOUN = r'(?:one|result|file|document|pdf|window|app|process)'
_REF = rf"(?:it|(?:this|that)(?: {_NOUN})?|(?:the )?(?:{_ORD})(?: {_NOUN})?)"
_LIST = re.compile(r'(?:show(?: me)?|list) (?:all )?(?:(?:my|the) )?(?:(?:open )?windows|(?:installed )?apps)')
_TILE = re.compile(rf'(?:put|move|tile|snap|place) ({_REF}) (?:to |on )?(?:the )?(left|right|top|bottom)(?: side| half)?')
_BESIDE = re.compile(rf'(?:put|move|place|tile) (.+?) (?:beside|next to) ({_REF})')
_SAVE = re.compile(r'save (?:this|the current) (?:arrangement|layout) as (.+)', re.I)
_DETAILS = re.compile(rf'(?:tell me (?:more )?about|show (?:me )?details (?:for|about)|explain) ({_REF})')
_SAFE = re.compile(rf'(?:is ({_REF}) safe to (?:close|quit)|(?:is it safe to|can i safely) (?:close|quit) ({_REF}))')
_STOP = re.compile(rf'(?:kill|close|quit|stop|end|force quit) ({_REF})')
_ACTION = re.compile(rf'(open|preview|show|reveal|focus|launch|switch to) ({_REF})( in files)?')
_FOLDER = re.compile(rf"(?:(?:open|show|reveal)(?: me)? (?:its folder|the folder (?:it(?:'s| is) in|containing ({_REF})))|"
                     r"where (?:is it|did i save it))")
_MORE = re.compile(r"(?:what else did i download|show (?:me )?(?:the )?other downloads) (?:that day|on the same day)")
_NARROW = re.compile(r'(?:(?:just|only) (?:show (?:me )?)?|show (?:me )?(?:just|only) |'
                     r'(?:filter|narrow)(?: (?:them|it|the results))? to )'
                     r'(?:the )?(documents|files|notes|pdfs|apps|windows)(?: only)?')
_PAIR = re.compile(r'(?:open|show|preview) (?:the )?(?:two|2) (?:most recent|newest|latest) '
                   r'(ones|documents|files|pdfs) side[ -]by[ -]side')
_STALE = 'That match changed. Search again with /find.'
_MISSING = 'Choose a result in /find, then press Esc to ask about it.'


@dataclass
class Results:
    rows: tuple
    identities: dict
    index: int
    day: date | None
    expires: float
    source: str = 'Find'
    personal: bool | None = None

    @cached_property
    def documents(self):
        return sum(search.matches_type(row, 'document') for row in self.rows)

    @property
    def hint(self):
        kind = self.rows[self.index].id[0]
        if self.source == 'Find' and self.documents:
            if self.documents == len(self.rows) and len(self.rows) >= 2:
                return f'Find · {self.index+1}/{len(self.rows)} · Try “Open the two newest ones side by side”'
            if len(self.rows) > 1:
                return f'Find · {self.index+1}/{len(self.rows)} · Try “Just show me the documents”'
        example = {'process': 'Tell me more about that process', 'windows': 'Move it to the left',
                   'open': 'Launch it', 'files': 'Open it'}[kind]
        return f'{self.source} · {self.index+1}/{len(self.rows)} · Try “{example}”'

    def choose(self, ref):
        words = ref.removeprefix('the ').split()
        word = words[0]
        kind = words[-1] if words[-1] in ('file', 'document', 'pdf', 'app', 'window', 'process') else ''
        indices = [i for i, row in enumerate(self.rows) if search.matches_type(row, search.TYPES.get(kind, kind))]
        if word in ('it', 'that', 'this'):
            return self.index if self.index in indices else -1
        if word == 'next':
            return next((i for i in indices if i > self.index), -1)
        if word == 'previous':
            return next((i for i in reversed(indices) if i < self.index), -1)
        if word in _ORDINALS:
            n = _ORDINALS.index(word)
        elif word == 'last':
            n = len(indices)-1
        else:
            n = int(re.search('[0-9]+', word)[0])-1
        return indices[n] if 0 <= n < len(indices) else -1


def _store(view, rows, index, source, identities=None, *, day=None, personal=None):
    view.matches = None
    if (not 0 <= index < len(rows) or os.getenv('LUMEN_MCP_SESSION_TOKEN')
            or not view.private_desktop()):
        return
    ids = dict(identities or {})
    if source != 'Layout' and any(row.id[0] == 'windows' for row in rows):
        try:
            data = refs.layout()
            windows = {f"@{w['id']}": refs.window_identity(w) for w in data['views']}
        except find._ERRORS:
            windows = {}
        # A protected or vanished window keeps its position, never its title.
        rows = list(rows)
        for i, row in enumerate(rows):
            if row.id[0] == 'windows':
                if row.id[-1] in windows:
                    ids[row.id] = windows[row.id[-1]]
                else:
                    rows[i] = Item(('',), '')
        if not view.private_desktop():
            return
    # The highlighted result can be a private record. Leave its position
    # empty but keep documents available for an explicit group follow-up.
    if not rows[index].id[0] and not (source == 'Find' and any(search.matches_type(r, 'document') for r in rows)):
        return
    view.matches = Results(tuple(rows), ids, index, day, time.monotonic()+300, source, personal)


def remember(view, panel):
    b = panel.browser
    previous, view.matches = view.matches, None
    if panel.hidden or b.index < 0:
        return
    # Never copy Recall snippets, query text, record IDs or conversation titles.
    # Keep gaps for unsupported results so absolute positions never shift.
    rows = tuple(Item(row.id, row.label, row.detail) if row.id[0] in ('windows', 'open', 'files')
                 else Item(('',), '') for row in b.visible)
    ids = {row.id: panel.identities[row.id] for row in rows if row.id in panel.identities}
    if isinstance(panel, Narrowed):
        if (previous and time.monotonic() < previous.expires and not os.getenv('LUMEN_MCP_SESSION_TOKEN')
                and view.private_desktop()):
            view.matches = replace(previous, rows=rows, identities=ids, index=b.index)
    else:
        _store(view, rows, b.index, 'Find', ids, day=panel.download_day)


def _processes(view, processes, index, personal):
    view.matches = None
    if type(personal) is bool:
        rows = [Item(('process', p.identity), p.name) for p in processes]
        _store(view, rows, index, 'Processes', personal=personal)


def remember_panel(view, panel):
    """Called before the owning panel discards its rows. Ignore unrelated overlays."""
    if isinstance(panel, Review):
        return
    from console_layout import Layout
    from console_troubleshoot import Troubleshoot
    from console_explorer import Explorer

    if isinstance(panel, find.Find):
        remember(view, panel)
    elif isinstance(panel, Troubleshoot) and panel.topic == 'memory':
        view.matches = None
        if panel.report:
            _processes(view, panel.process_rows, 0, panel.personal)
    elif isinstance(panel, Layout):
        rows = [Item(('windows', 'focus', f"@{w['id']}"), w['app'], f"@{w['id']}") for w in panel.rows]
        ids = {row.id: refs.window_identity(w) for row, w in zip(rows, panel.rows)}
        _store(view, rows, panel.index, 'Layout', ids)
    elif isinstance(panel, Explorer):
        view.matches = None
        if panel.hidden or len(panel.selected) > 1:
            return
        item = next(iter(panel.selected), panel.current)
        if item and not item.folder and find.public_path(item.path, Path.home()):
            row = Item(('files', str(item.path)), item.path.name)
            _store(view, [row], 0, 'Files', {row.id: item.identity})


def remember_results(view, results, browser=None):
    """Use the visible order, including filters, rather than the service order."""
    if results.topic == 'status' and results.monitor.mode == 'processes':
        if find._private(results.data) or find._private(results.status):
            view.matches = None
            return
        m = results.monitor
        _processes(view, m.processes, m.index, results.status.get('personal_login'))
    elif results.topic in ('windows', 'apps'):
        view.matches = None
        if find._private(results.data) or find._private(results.status):
            return
        items, index = results.items, results.index
        if browser:
            by_id = {item['id']: item for item in items}
            items = [by_id.get(r.id, {}) for r in browser.visible]
            index = browser.index
        verb = 'windows' if results.topic == 'windows' else 'open'
        rows = [next(find._items(verb, [item]), Item(('',), '')) for item in items]
        _store(view, rows, index, results.topic.capitalize())


def _private(view):
    if (not view.matches or time.monotonic() >= view.matches.expires
            or os.getenv('LUMEN_MCP_SESSION_TOKEN') or not view.private_desktop()):
        view.matches = None
        raise ValueError(_MISSING)
    return view.matches


def _check(view, index, *, active=False):
    results = _private(view)
    if not 0 <= index < len(results.rows):
        raise ValueError(_STALE)
    row = results.rows[index]
    kind = row.id[0]
    data = win = None
    try:
        if kind == 'files':
            path = Path(row.id[1])
            with find._folder(path.parent) as fd:
                identity = find._identity(os.stat(path.name, dir_fd=fd, follow_symlinks=False))
            valid = identity and identity == results.identities.get(row.id) and find.public_path(path, Path.home())
        else:
            valid = results.source == 'Layout'
            if not valid:
                topic, field = find._SOURCES[kind]
                response = console_cli.rpc([topic])
                if not find._private(response):
                    matches = [record for record in response[field] if '@' + str(record['id']) == row.id[-1]]
                    valid = len(matches) == 1 and row in find._items(kind, matches)
            if valid and kind == 'windows':
                data = refs.layout()
                win = refs.window(data, row.id[-1], results.identities[row.id])
    except find._ERRORS:
        valid = False
    if not valid:
        view.matches = None
        raise ValueError(_STALE)
    if active and (not win or win['desk'] != data['active']):
        raise ValueError('Switch to that workspace before arranging the window.')
    _private(view)
    return row, data


def route(view, raw):
    if not raw or raw.startswith('/') or len(raw) > 128 or not raw.isprintable():
        return False
    line = ' '.join(raw.split()).rstrip('?.!')
    line = re.sub(r'^please | please$', '', line, flags=re.I)
    text = line.casefold().replace('’', "'")
    action, folder = _ACTION.fullmatch(text), _FOLDER.fullmatch(text)
    narrow, pair = _NARROW.fullmatch(text), _PAIR.fullmatch(text)
    more, listing = _MORE.fullmatch(text), _LIST.fullmatch(text)
    tile, beside, save = _TILE.fullmatch(text), _BESIDE.fullmatch(text), _SAVE.fullmatch(line)
    details, safe, stop = _DETAILS.fullmatch(text), _SAFE.fullmatch(text), _STOP.fullmatch(text)
    if not (narrow or pair) and (_NARROW.match(text) or _PAIR.match(text)):
        raise ValueError('Ask for one search follow-up at a time.')
    if not (narrow or pair or more or action or folder or listing or tile or beside or save or details or safe or stop):
        return False
    if view.record:
        raise ValueError('Finish recording before referring to desktop results.')
    if stop:
        raise ValueError('Lumen cannot close a process. Save your work and use Quit in the app.')
    if (save or beside) and (intents.blocked(line) or re.search(r'[,;]|\b(?:and|then)\b', text)):
        raise ValueError('Ask for one arrangement at a time.')
    if listing:
        view.matches = None
        topic = text.split()[-1]
        view._submit_command('/' + topic, [topic])
        return True
    results = _private(view)
    view.set_line('')
    view.actions = []
    view.last = view.last_result = None
    if narrow or pair:
        if results.source != 'Find':
            raise ValueError(_MISSING)
        if narrow:
            kind = search.TYPES.get(narrow[1], narrow[1])
            rows = tuple(row for row in results.rows if search.matches_type(row, kind))
            if not rows:
                raise ValueError('No such matches in that search. Try /find.')
            ids = {row.id: results.identities[row.id] for row in rows if row.id in results.identities}
            view.matches = replace(results, rows=rows, identities=ids, index=0)
            view.panel = Narrowed(view, narrow[1])
        else:
            view.panel = Pair(view, results, pair[1])
    elif more:
        if not results.day:
            raise ValueError('Start with “Find the PDF I downloaded yesterday”.')
        view.panel = find.Find(view, [], download_day=results.day, excluding=results.rows[results.index].id)
        view.matches = None
    elif details or safe:
        index = results.choose(details[1] if details else safe[1] or safe[2])
        if index < 0 or results.rows[index].id[0] != 'process':
            raise ValueError('Select a process in /status or ask “What’s using my memory?”')
        row = results.rows[index]
        try:
            lines = refs.process_details(row, results.personal, bool(safe))
        except find._ERRORS as exc:
            view.matches = None
            raise ValueError('Cannot verify that process. Check memory use again.') from exc
        _private(view)
        results.index = index
        view.panel = Details('Process' if results.personal else 'Sample process', row.label, lines)
    elif tile or beside or save:
        index = results.choose(tile[1] if tile else beside[2] if beside else 'it')
        if index < 0 or results.rows[index].id[0] != 'windows':
            raise ValueError('Select an open window in /windows or /layout.')
        row, data = _check(view, index, active=True)
        if save:
            view.panel = Scene(view, save[1], row, index)
        else:
            view.planner = refs.WindowPlan(view, index, data, tile[2] if tile else None,
                                           beside[1] if beside else None)
    else:
        ref = (folder[1] or 'it') if folder else action[2]
        index = results.choose(ref)
        if index < 0 or not results.rows[index].id[0]:
            raise ValueError('No such file, window or app in those results. Try /find.')
        if results.rows[index].id[0] == 'process':
            raise ValueError('Try “Tell me more about that process”.')
        row, _ = _check(view, index)
        kind = row.id[0]
        verb = 'reveal' if folder or action[3] else action[1]
        if verb not in {'files': ('open', 'show', 'reveal', 'preview'), 'windows': ('open', 'focus', 'switch to'),
                        'open': ('open', 'launch')}[kind]:
            raise ValueError('Choose a matching action in /find.')
        if verb == 'preview':
            if not find.can_preview(row.id):
                raise ValueError('Quick Look is unavailable for this file.')
            from console_quicklook import QuickLook
            preview = QuickLook(row.id[1], expected=results.identities[row.id])
            if view.preview_allowed():
                view.quicklook = preview
                results.index = index
        else:
            view.panel = Review(row, index, len(results.rows), verb)
    view.sweep.trigger()
    return True


class Narrowed(find.Find):
    """Keep only frozen rows. Even Ctrl+U and a timer tick cannot widen the search."""
    tab_title = 'Find'

    def __init__(self, view, scope):
        self.scope = 'PDFs' if scope == 'pdfs' else scope.capitalize()
        self.results = view.matches
        super().__init__(view, [], download_day=self.results.day)

    def _recall_args(self):
        return None

    def refresh(self, reset=False, *, submitted=False):
        if not self.results or time.monotonic() >= self.results.expires:
            return self._hide('Search expired')
        if reason := find._status(self):
            return self._hide(reason)
        if reset:
            self.rows, self.identities = self.results.rows, self.results.identities
            self._filter('')
        self.next_tick = min(self.results.expires, time.monotonic()+1)

    def close(self):
        self.results = None
        super().close()

    def _hide(self, reason):
        super()._hide(reason)
        self.next_tick = None

    def _verify(self, view, target):
        if not self.results or self.results is not view.matches:
            raise ValueError(_MISSING)
        row = self.browser.visible[self.browser.index]
        try:
            _check(view, self.results.rows.index(row))
        except ValueError:
            self._hide(_STALE)
            raise
        return True


class Review:
    tab_title = 'Find'
    next_tick = None

    def __init__(self, row, index, count, verb):
        self.row, self.index, self.count = row, index, count
        self.open_file = row.id[0] == 'files' and verb == 'open'
        self.action = {'files': 'Open file' if self.open_file else 'Reveal in Files',
                       'windows': 'Focus window', 'open': 'Launch app'}[row.id[0]]
        self.offset = 0
        self.buttons = {}

    def collection(self):
        return None

    def close(self):
        self.row = None

    def key(self, view, key):
        if key == curses.KEY_MOUSE:
            _, x, y, _, event = curses.getmouse()
            if event & curses.BUTTON1_CLICKED:
                key = self.buttons.get((y, x))
            elif event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in BACK:
            return 'back'
        if key in (curses.KEY_UP, curses.KEY_DOWN):
            self.offset = max(0, self.offset + (1 if key == curses.KEY_DOWN else -1))
        if key == 'y' and self.action:
            return self.confirm(view)

    def confirm(self, view):
        row, data = _check(view, self.index)
        if row != self.row:
            raise ValueError(_STALE)
        if self.open_file:
            from console_explorer import open_document
            open_document(Path(row.id[1]), view.matches.identities[row.id])
        elif row.id[0] == 'windows':
            reply = console_cli.rpc(['windows', 'layout', data['revision'], 'focus', row.id[-1][1:]])
            if find._private(reply):
                view.matches = None
                raise ValueError(_STALE)
        else:
            console_cli.rpc(list(row.id))
        view.matches.index = self.index
        view.append([f'{self.action} requested · result {self.index+1} of {self.count}'], 'muted')
        return 'back'

    def draw(self, view, put, h, w, age=None):
        source = view.matches.source if view.matches else self.tab_title
        put(0, 2, 'lumen  /  ' + source, 'title')
        if w >= 48:
            put(0, w-17, 'Review match', 'muted')
        view.palette.rail(put, 1, w, age)
        put(2, 2, clip(f'Result {self.index+1} of {self.count}', w-4), 'muted')
        put(3, 2, self.action, 'accent')
        detail = self.row.id[1] if self.row.id[0] == 'files' else self.row.detail
        lines = [(part, style) for text, style in ((self.row.label, 'title'), (detail, 'muted'))
                 for part in wrap(text, w-4)]
        page = h-8
        self.offset = min(self.offset, max(0, len(lines)-page))
        for y, (part, style) in enumerate(lines[self.offset:self.offset+page], 5):
            put(y, 2, part, style)
        if len(lines) > page:
            put(h-3, 2, '↑↓ Scroll', 'muted')
        else:
            view.palette.rail(put, h-3, w, age)
            if view.matches and self.count > 1 and h >= 17 + len(lines):
                top = 6 + len(lines)
                put(top, 2, 'From your search' if source == 'Find' else source, 'accent')
                start = max(0, min(self.index-2, self.count-5))
                for i, row in enumerate(view.matches.rows[start:start+5], start):
                    y = top + 2 + i-start
                    label = clip(f'{i+1:>3}   {row.label or "Other result"}', w-4)
                    if i == self.index:
                        put(y, 1, '▌', view.palette.ink(.35))
                        put(y, 2, label + ' '*(w-4-width(label)), view.palette.selection(0))
                    else:
                        put(y, 2, label, 'muted')
        self.buttons.clear()
        for y, label, key in ((h-2, 'y ' + self.action, 'y'), (h-1, 'Esc Cancel', '\x1b')):
            put(y, 2, label, 'accent' if key == 'y' else 'muted')
            for x in range(2, 2+len(label)):
                self.buttons[y, x] = key
        view.screen.move(h-2, 0)
        view.screen.refresh()


class Details(Review):
    """A private, scrollable reading. Reviews name their approval action."""
    action = None

    def __init__(self, title, name, lines):
        self.tab_title, self.name, self.lines = title, name, lines
        self.offset, self.buttons = 0, {}

    def close(self):
        self.lines, self.name, self.row = [], '', None

    def draw(self, view, put, h, w, age=None):
        put(0, 2, clip('lumen  /  ' + self.tab_title, w-4), 'title')
        view.palette.rail(put, 1, w, age)
        rows = [(part, 'accent' if i == 0 else 'text') for i, line in enumerate([self.name, *self.lines])
                for part in wrap(line, w-4, preserve=True)]
        page = max(1, h-5)
        self.offset = min(self.offset, max(0, len(rows)-page))
        for y, (part, tone) in enumerate(rows[self.offset:self.offset+page], 2):
            put(y, 2, part, tone)
        if len(rows) > page:
            put(h-3, 2, '↑↓ Scroll', 'muted')
        self.buttons.clear()
        controls = [(h-1, 'Esc Cancel' if self.action else 'Esc Back', '\x1b')]
        if self.action:
            controls.append((h-2, 'y ' + self.action, 'y'))
        for y, label, key in controls:
            put(y, 2, label, 'accent' if key == 'y' else 'muted')
            for x in range(2, 2 + len(label)):
                self.buttons[y, x] = key
        view.screen.move(h-1, 0)
        view.screen.refresh()


class Scene(Details):
    action = 'Save scene'

    def __init__(self, view, name, row, index):
        if len(name.encode()) > 32:
            raise ValueError('Choose a scene name of up to 32 UTF-8 bytes.')
        self.row, self.index = row, index
        reply = console_cli.rpc(['scene', 'save', name, '--dry-run'])
        if find._private(reply) or not reply.get('preview') or not reply.get('revision'):
            raise ValueError('Cannot preview this arrangement. Check the desktop connection.')
        _private(view)
        self.revision = reply['revision']
        super().__init__('Save scene', name, [*reply['lines'], 'No undo. Remove the scene with /scene remove.'])

    def confirm(self, view):
        row, _ = _check(view, self.index, active=True)
        if row != self.row:
            raise ValueError(_STALE)
        reply = console_cli.rpc(['scene', 'save', self.name, '--revision', self.revision])
        if find._private(reply):
            raise ValueError('Check /scene to see whether the arrangement was saved.')
        view.append(['Scene saved. Use /scene to see saved arrangements.'], 'muted')
        return 'back'


class Pair(Details):
    """A single approval opens both checked revisions inside this private pane."""
    action = 'Open both'

    def __init__(self, view, results, noun):
        if noun == 'ones' and any(row.id[0] != 'files' for row in results.rows):
            raise ValueError('Narrow the results first. Try “Just show me the documents”.')
        kind = 'files' if noun == 'ones' else search.TYPES.get(noun, noun)
        indices = [i for i, row in enumerate(results.rows) if search.matches_type(row, kind)]
        if len(indices) < 2:
            raise ValueError('Find at least two matching files in /find.')

        # Stable sort keeps the visible order on a tie. Never substitute an
        # older previewable file for a newer unsupported or changed one.
        def stamp(index):
            return results.identities[results.rows[index].id][4]

        self.indices = sorted(indices, key=stamp, reverse=True)[:2]
        self.targets = [(results.rows[i], results.identities[results.rows[i].id]) for i in self.indices]
        self.panes = []
        self.focus = self.split = 0
        self._validate(view)
        lines = ['Two most recently modified files · Read only']
        for side, (row, identity) in zip(('Left', 'Right'), self.targets):
            if not find.can_preview(row.id):
                raise ValueError('Quick Look cannot show both formats. Narrow your search.')
            lines.extend([side + ' · ' + search.modified(identity), row.id[1]])
        super().__init__('Find', 'Open side by side in Quick Look', lines)

    def _validate(self, view):
        for index, (row, identity) in zip(self.indices, self.targets):
            current, _ = _check(view, index)
            if current != row or view.matches.identities.get(current.id) != identity:
                raise ValueError(_STALE)

    def confirm(self, view):
        from console_quicklook import QuickLook
        self._validate(view)
        panes = []
        for row, identity in self.targets:
            panes.append(QuickLook(row.id[1], expected=identity))
            _private(view)
        self._validate(view)
        self.panes = panes
        self.buttons.clear()

    def close(self):
        self.targets, self.panes = [], []
        super().close()

    def key(self, view, key):
        if not self.panes:
            return super().key(view, key)
        if key in ('\x1b', '\x03', '\x04', ' '):
            return 'back'
        if key == '\t':
            self.focus = 1 - self.focus
            return
        if key == curses.KEY_MOUSE:
            _, x, _, _, event = curses.getmouse()
            self.focus = int(x > self.split) if self.split else self.focus
            if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in (curses.KEY_HOME, curses.KEY_END, curses.KEY_NPAGE, curses.KEY_PPAGE, curses.KEY_UP,
                   curses.KEY_DOWN, curses.KEY_RIGHT, curses.KEY_LEFT, '+', '-', '0', '='):
            _private(view)
            self.panes[self.focus].key(key)

    def draw(self, view, put, h, w, age=None):
        if not self.panes:
            return super().draw(view, put, h, w, age)
        self.split = w//2 if w >= 56 else 0
        if self.split:
            for y in range(h-3):
                put(y, self.split, '│', 'muted')
        for i, pane in enumerate(self.panes):
            if not self.split and i != self.focus:
                continue
            offset = i * self.split
            span = self.split or w

            def column(y, x, text, style='text'):
                put(y, offset+x, clip(text, span-x-1), style)

            active = self.focus == i
            column(0, 1, ('▌ ' if active else '  ') + ('Left' if not i else 'Right') + ' · Quick Look',
                   'accent' if active else 'muted')
            column(2, 2, pane.path.name, 'title')
            pane.page = h-7
            position = pane._draw_image(column, span) if pane.image else pane._draw_text(column, span-4)
            column(h-2, 2, position, 'muted')
        view.palette.rail(put, 1, w, age)
        view.palette.rail(put, h-3, w, age)
        controls = 'Tab Switch  Esc Back'
        if w >= 55:
            movement = 'PgUp/PgDn  +/− Zoom' if self.panes[self.focus].image else '↑↓ Scroll  PgUp/PgDn'
            controls = f'Tab Switch   {movement}   Esc Back'
        put(h-1, 1, controls, 'accent')
        view.screen.move(h-1, 0)
        view.screen.refresh()
