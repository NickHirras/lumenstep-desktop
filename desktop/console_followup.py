# SPDX-License-Identifier: GPL-2.0-or-later
"""Short-lived references to Find rows. Never turn an ordinal into a new search."""
import curses
from dataclasses import dataclass
from datetime import date
import os
from pathlib import Path
import re
import time

import console_cli
import console_find as find
from console_lists import Item, BACK
from console_rich import clip, width, wrap


_ORDINALS = 'first second third fourth fifth sixth seventh eighth ninth tenth'.split()
_ORD = '|'.join(_ORDINALS + ['last', 'next', 'previous', r'#?[1-9][0-9]{0,3}(?:st|nd|rd|th)?'])
_REF = rf"(?:it|this|that|this one|that one|(?:the )?(?:{_ORD})(?: (?:one|result|file|pdf|window|app))?)"
_ACTION = re.compile(rf'(open|preview|show|reveal|focus|launch|switch to) ({_REF})( in files)?')
_FOLDER = re.compile(rf"(?:(?:open|show|reveal)(?: me)? (?:its folder|the folder (?:it(?:'s| is) in|containing ({_REF})))|"
                     r"where (?:is it|did i save it))")
_MORE = re.compile(r"(?:what else did i download|show (?:me )?(?:the )?other downloads) (?:that day|on the same day)")
_STALE = 'That match changed. Search again with /find.'
_MISSING = 'Choose a result in /find, then press Esc to ask about it.'


@dataclass
class Results:
    rows: tuple
    identities: dict
    index: int
    day: date | None
    expires: float

    def choose(self, ref):
        words = ref.removeprefix('the ').split()
        word = words[0]
        kind = {'file': 'files', 'pdf': 'files', 'app': 'open', 'window': 'windows'}.get(words[-1])
        indices = [i for i, row in enumerate(self.rows) if not kind or
                   (row.id[0] == kind and (words[-1] != 'pdf' or row.label.lower().endswith('.pdf')))]
        if word in ('it', 'that', 'this'):
            return self.index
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


def remember(view, panel):
    b = panel.browser
    view.matches = None
    if panel.hidden or b.index < 0 or not view.private_desktop():
        return
    # Never copy Recall snippets, query text, record IDs or conversation titles.
    # Keep gaps for unsupported results so absolute positions never shift.
    rows = tuple(Item(row.id, row.label, row.detail) if row.id[0] in ('windows', 'open', 'files')
                 else Item(('',), '') for row in b.visible)
    if rows[b.index].id[0]:
        ids = {row.id: panel.identities[row.id] for row in rows if row.id in panel.identities}
        view.matches = Results(rows, ids, b.index, panel.download_day, time.monotonic()+300)


def _private(view):
    if (not view.matches or time.monotonic() >= view.matches.expires
            or os.getenv('LUMEN_MCP_SESSION_TOKEN') or not view.private_desktop()):
        view.matches = None
        raise ValueError(_MISSING)
    return view.matches


def _check(view, index):
    results = _private(view)
    row = results.rows[index]
    kind = row.id[0]
    try:
        if kind == 'files':
            path = Path(row.id[1])
            with find._folder(path.parent) as fd:
                identity = find._identity(os.stat(path.name, dir_fd=fd, follow_symlinks=False))
            valid = identity and identity == results.identities.get(row.id) and find.public_path(path, Path.home())
        else:
            topic, field = find._SOURCES[kind]
            response = console_cli.rpc([topic])
            valid = not find._private(response) and row in find._items(kind, response[field])
    except find._ERRORS:
        valid = False
    if not valid:
        view.matches = None
        raise ValueError(_STALE)
    _private(view)
    return row


def route(view, raw):
    if not raw or raw.startswith('/') or len(raw) > 128 or not raw.isprintable():
        return False
    text = ' '.join(raw.lower().replace('’', "'").split()).removesuffix('?').removesuffix('.')
    text = text.removeprefix('please ').removesuffix(' please')
    action, folder = _ACTION.fullmatch(text), _FOLDER.fullmatch(text)
    more = _MORE.fullmatch(text)
    if not (more or action or folder):
        return False
    if view.record:
        raise ValueError('Finish recording before referring to search results.')
    results = _private(view)
    view.set_line('')
    view.actions = []
    view.last = view.last_result = None
    if more:
        if not results.day:
            raise ValueError('Start with “Find the PDF I downloaded yesterday”.')
        view.panel = find.Find(view, [], download_day=results.day, excluding=results.rows[results.index].id)
        view.matches = None
    else:
        ref = (folder[1] or 'it') if folder else action[2]
        index = results.choose(ref)
        if index < 0 or not results.rows[index].id[0]:
            raise ValueError('No such file, window or app in those results. Try /find.')
        row = _check(view, index)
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
        if key != 'y':
            return
        row = _check(view, self.index)
        if row != self.row:
            raise ValueError(_STALE)
        if self.open_file:
            from console_explorer import open_document
            open_document(Path(row.id[1]), view.matches.identities[row.id])
        else:
            console_cli.rpc(list(row.id))
        view.matches.index = self.index
        view.append([f'{self.action} requested · result {self.index+1} of {self.count}'], 'muted')
        return 'back'

    def draw(self, view, put, h, w, age=None):
        put(0, 2, 'lumen  /  Find', 'title')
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
                put(top, 2, 'From your search', 'accent')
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
