# SPDX-License-Identifier: GPL-2.0-or-later
"""A guided tour and a free-roaming desk sharing one disposable set of samples."""
import curses

from console_art import OMEGA, SWEEP, glow
from console_demo_data import ALERTS, MAIL, SAMPLES, SEARCH, TASKS, TOUR
from console_harbor import harbor
from console_lists import BACK, ENTER, Browser, Collection, Item
from console_rich import clip, resize_split, width, wrap


# Dusk over the pier, for a terminal without the colors for the picture in console_harbor.
_HARBOR = (
    '    ·                 ✦      ▄           ',
    '           ▄██▄       ·     ▄█▄     ·    ',
    '  ·       ██████   ─ ────── ▀█▀          ',
    '       ▄▄████████▄    ▄▄▄▄  ███    ▄▄    ',
    ' ▄▄████████████████▄▄█████████████████▄▄ ',
    '    ───    ▀▀▀   ─────    ──  ─────     ',
    '       ──  ────      ──   ─────          ',
)


def _harbor(put, palette, w, age):
    if palette.rich:
        picture = harbor(palette.shades, palette.light)
        palette.paint(put, 2, w-44, picture.draw(1 if age is None else age/(SWEEP+5/OMEGA)))
        return
    for y, line in enumerate(_HARBOR):
        for x, ch in enumerate(line):
            if ch != ' ':
                put(2+y, w-44+x, ch, palette.ink((x+y)/47))


def _counts(section, changed):
    ids = {key for key, sample in SAMPLES.items() if sample.section == section}
    return len(ids & changed), len(ids)


def _summary(section, changed):
    count, total = _counts(section, changed)
    if section == SEARCH:
        return f'{len(SAMPLES)} items'
    if section == ALERTS:
        return f'{total-count} new'
    if section == TASKS:
        return f'{count}/{total} done'
    if count:
        label = 'drafts' if section == MAIL and count > 1 else section.status.lower()
        return f'{count} {label}'
    return f'{total} items'


def _lines(key, changed):
    record = SAMPLES[key]
    yield record.title, 'title'
    yield record.byline, 'accent'
    yield '', 'text'
    for line in record.body.splitlines():
        yield line, 'accent' if line in ('You', 'Assistant') else 'text'
    if key in changed:
        yield '', 'text'
        yield '✓ ' + record.section.status, 'good'
        for line in record.outcome.splitlines():
            yield line, 'text'


class Demo:
    next_tick = None

    def __init__(self, view, args, tour=False):
        self.changed = set()
        self.adjust = self.edge = 0
        self.leaving = False
        self.home = None
        self._show()
        if tour:
            self._guide(0)

    def collection(self):
        # Keep the browser and every action local, including from search results.
        return None

    def refresh(self):
        pass

    def paste(self, text):
        # Clipboard text and dropped paths should never appear in a recording.
        pass

    def close(self):
        self.changed.clear()

    def _show(self, section=None, step=None):
        self.section, self.step = section, step
        self.opened = None
        self.return_to = None
        self.scroll = 0
        if section is None:
            rows = [Item(s, s.name, _summary(s, self.changed), s.command) for s in TOUR]
            spec = Collection('Demo', rows, 0, lambda i: [('Explore', 'open')])
            if not self.home:
                self.home = Browser(spec, root=True)
            else:
                self.home.update(spec)
            self.browser = self.home
            return

        rows = [Item(key, sample.title, sample.section.name, sample.byline + ' ' + sample.body)
                for key, sample in SAMPLES.items() if section in (SEARCH, sample.section)]

        def actions(index):
            key = rows[index].id
            other = SAMPLES[key].related
            return [('Read', 'open'), (self._action(key), 'toggle'),
                    ('See ' + SAMPLES[other].title, 'related')]

        self.browser = Browser(Collection(section.name, rows, 0, actions), root=True)

    def _guide(self, step):
        if 0 <= step < len(TOUR):
            self._show(TOUR[step], step)
        else:
            self._show()

    def _action(self, key):
        section = SAMPLES[key].section
        return section.undo if key in self.changed else section.action

    def _back(self, view):
        if self.step is None and self.section:
            self._show()
        elif getattr(view, 'demo_only', False) is True:
            return 'back'
        else:
            self.leaving = True

    def _toggle(self):
        self.changed.symmetric_difference_update({self.opened})
        # Wait until the next layout to reveal the new text at the end.
        self.scroll = None if self.opened in self.changed else 0

    def _read_key(self, key):
        if key == curses.KEY_MOUSE:
            event = curses.getmouse()[-1]
            if event & curses.BUTTON4_PRESSED:
                key = curses.KEY_UP
            elif event & curses.BUTTON5_PRESSED:
                key = curses.KEY_DOWN
        pos = self.scroll if self.scroll is not None else self.limit
        moves = {curses.KEY_HOME: 0, curses.KEY_END: self.limit,
                 curses.KEY_UP: pos-1, curses.KEY_DOWN: pos+1,
                 curses.KEY_PPAGE: pos-self.page, curses.KEY_NPAGE: pos+self.page}
        if key in moves:
            self.scroll = max(0, min(moves[key], self.limit))

    def key(self, view, key):
        if self.leaving:
            if key == 'y':
                return 'back'
            if key in (*BACK, *ENTER, 'n'):
                self.leaving = False
            return
        b = self.browser
        before = b.selected, b.query, len(b.stack), self.opened, self.step
        if not b.stack and self.step is not None and key in ('\t', curses.KEY_BTAB):
            self._guide(self.step + (1 if key == '\t' else -1))
        elif self.opened:
            if key in BACK:
                if self.return_to:
                    self.opened, self.scroll = self.return_to
                    self.return_to = None
                else:
                    self.opened = None
            elif key == curses.KEY_RIGHT and not self.return_to:
                self.return_to = self.opened, self.scroll
                self.opened = SAMPLES[self.opened].related
                self.scroll = 0
            elif key in ENTER:
                self._toggle()
                view.sweep.trigger()
            else:
                self._read_key(key)
        elif not b.stack and self.section is None and key == '\t':
            self._guide(0)
        elif not b.stack and self.section is None and key == '/' and not b.query:
            self._show(SEARCH)
        elif not b.stack and (adjust := resize_split(self.adjust, key)) is not None:
            self.adjust = adjust
        else:
            origin = b.selected, b.first
            result = b.key(key, edge=self.edge+1)
            if b.query and not b.before_filter:
                b.before_filter = origin
            if result == 'back':
                return self._back(view)
            if result in ('open', 'related', 'toggle'):
                b.stack.clear()
                if self.section is None:
                    self._show(b.selected)
                else:
                    self.opened = SAMPLES[b.selected].related if result == 'related' else b.selected
                    self.scroll = self.limit = 0
                    self.page = 1
                    if result == 'toggle':
                        self._toggle()
        if before != (self.browser.selected, self.browser.query, len(self.browser.stack), self.opened, self.step):
            view.sweep.trigger()

    def _header(self, put, palette, w, age):
        name = 'Demo' if self.step is None else f'Tour {self.step+1}/{len(TOUR)}'
        title = name + ' · Fictional'
        if w >= 36:
            title += ' desktop'
        put(0, 2, title, 'title')
        if w >= 62:
            clock = 'Fri 12 Jun   ·   16:40'
            put(0, w-2-len(clock), clock, 'muted')
        palette.rail(put, 1, w, age)

    def _intro(self, put, palette, h, w, age):
        section = self.section
        title = section.name if section else 'North Shore'
        tip = section.tip if section else 'Get Tide Hall ready for opening night.'
        if h >= 23 and w >= 76:
            _harbor(put, palette, w, age)
            put(3, 3, 'NORTH SHORE   ·   ' + section.command if section else 'TIDE HALL   ·   OPENING NIGHT',
                'accent')
            put(4, 3, title, 'title')
            for y, part in enumerate(wrap(tip, w-49), 5):
                put(y, 3, part, 'text')
            if self.step is None:
                done, total = _counts(TASKS, self.changed)
                put(8, 3, f'{done}/{total} tasks', 'good')
                palette.progress(put, 8, 14, min(22, w-59), done/total)
            else:
                palette.progress(put, 8, 3, min(32, w-49), (self.step+1) / len(TOUR))
            return 10
        put(2, 2, title, 'title')
        if self.step is not None:
            palette.progress(put, 2, w-6, 4, (self.step+1)/len(TOUR))
            if width(tip) <= w-4:
                put(3, 2, tip, 'text')
            else:
                put(3, 2, 'Try ' + (section.action or '“pier”'), 'text')
            return 4
        return 3

    def _list(self, put, palette, h, w, age):
        b = self.browser
        top = self._intro(put, palette, h, w, age)
        split = w >= 76 and h >= 16
        self.edge = max(33, min(w-38, w*2//5+self.adjust)) if split else w-2
        prompt = 'Filter' if self.edge < 26 else 'Type to filter'
        if self.section == SEARCH:
            prompt = 'Search' if self.step is not None else 'Try “pier”'
        prompt = b.query or prompt
        count = f'{b.index+1}/{len(b.visible)}'
        while width(prompt) > self.edge-6-len(count):
            prompt = prompt[1:]
        put(top, 2, '❯ ' + prompt, 'accent' if b.query else 'muted')
        put(top, self.edge-len(count)-1, count, 'muted')
        start = top+2
        # Browser.viewport uses row four as its origin for both paint and hits.
        first = b.viewport(lambda y, *args: put(y+start-4, *args), palette,
                           h-start+4, self.edge, b.index, len(b.visible))
        b.track = {(x, y+start-4): i for (x, y), i in b.track.items()}
        b.cells.clear()
        for i, row in enumerate(b.visible[first:first+b.page], first):
            y = start+i-first
            b.cells[y] = i
            active = i == b.index
            style = palette.selection(glow(age, .3)) if active else 'text'
            if active:
                put(y, 1, '▌', palette.ink(.3, glow(age, .2)))
                put(y, 2, ' '*(self.edge-2), style)
            done = row.id in self.changed
            detail = row.detail
            if self.section and self.section != SEARCH:
                detail = SAMPLES[row.id].byline.split('  ·  ')[0].split(' – ')[0]
                if done:
                    detail = SAMPLES[row.id].section.status
            if width(detail) > self.edge-23:
                detail = ''
            mark = ('› ' if active else '  ') + ('✓ ' if done else '')
            space = self.edge-4-width(mark+detail)
            title = row.label if width(row.label) <= space else clip(row.label, space-1) + '…'
            put(y, 2, mark + title, style)
            if detail:
                put(y, self.edge-1-width(detail), detail, style if active else palette.ink(i/len(b.visible)))
        if not b.visible:
            put(start, 2, 'No matches', 'muted')
        elif split:
            if not b.track:
                for y in range(top, h-3):
                    put(y, self.edge, '│', 'rule')
            self._preview(put, palette, top, h, w)
        return top, 4+width(prompt)

    def _preview(self, put, palette, top, h, w):
        selected = self.browser.selected
        x = self.edge+3
        cells = w-x-2
        if self.section is None:
            put(top, x, selected.name + '   ·   ' + selected.command, 'title')
            y = top+2
            for key, sample in SAMPLES.items():
                if selected not in (SEARCH, sample.section):
                    continue
                if y >= h-3:
                    break
                label = ('✓ ' if key in self.changed else '○ ') + sample.title
                put(y, x, clip(label, cells), 'text')
                if y+1 < h-3:
                    put(y+1, x+2, clip(sample.byline, cells-2), palette.ink((y-top)/h))
                y += 3
        else:
            y = top
            for line, role in _lines(selected, self.changed):
                for part in wrap(line, cells):
                    if y >= h-3:
                        return
                    put(y, x, part, role)
                    y += 1

    def _reader(self, put, palette, h, w, age):
        record = SAMPLES[self.opened]
        edge = w-2
        if h >= 22 and w >= 96:
            edge = w-46
            for y in range(2, h-3):
                put(y, edge, '│', 'rule')
            _harbor(put, palette, w, age)
            related = SAMPLES[self.return_to[0] if self.return_to else record.related]
            label = '← Back to' if self.return_to else '→ Related'
            put(10, edge+3, label + '   ·   ' + related.section.name, 'accent')
            put(12, edge+3, related.title, 'title')
            put(13, edge+3, related.byline, 'muted')
            excerpt = (part for line in related.body.splitlines() for part in wrap(line, 40))
            for y, line in zip(range(15, h-3), excerpt):
                put(y, edge+3, line, 'text')
        put(2, 2, record.section.name, 'accent')
        lines = [(part, role) for line, role in _lines(self.opened, self.changed)
                 for part in wrap(line, min(edge-2, 72))]
        self.page = h-7
        self.limit = max(0, len(lines)-self.page)
        self.scroll = self.limit if self.scroll is None else min(self.scroll, self.limit)
        if self.limit:
            count = f'{self.scroll+1}/{self.limit+1}'
            put(2, edge-len(count), count, 'muted')
        for y, (line, role) in enumerate(lines[self.scroll:self.scroll+self.page], 4):
            put(y, 2, line, role)
        return 2, 1

    def _footer(self, put, h, w):
        b = self.browser
        exit_label = 'Esc Exit' if self.step is not None or not self.section else 'Esc Back'
        if self.opened:
            hint = 'Enter ' + self._action(self.opened)
            if self.limit:
                hint += '   ↑↓ Scroll' if w >= 36 else ' ↑↓'
            if not self.return_to and w >= 48:
                hint += '   → Related'
            exit_label = 'Esc Back'
        elif not b.visible:
            hint, exit_label = 'Backspace Edit', 'Esc Clear'
        else:
            hint = '↑↓ Enter ' + ('Read' if self.section else 'Open')
            hint += '   → Actions' if w >= 32 else '  →'
            if b.query:
                exit_label = 'Esc Clear'
        if self.step is not None:
            next_step = 'Explore' if self.step == len(TOUR)-1 else 'Next'
            note = 'Tab ' + next_step + ('   Shift+Tab Previous' if w >= 36 else '  ⇤ Back')
        elif self.opened:
            note = 'Simulated actions only' if w >= 48 else 'Esc Back'
        elif self.section:
            note = 'Type to filter' if w >= 42 else exit_label
        else:
            note = '/ Search   Tab Tour'
        if w >= 76 and h >= 16 and not self.opened:
            hint += '   Ctrl+B/F Resize'
        if note != exit_label and width(note+'   '+exit_label) <= w-4:
            note += '   ' + exit_label
        elif note != exit_label and width(hint+' Esc') <= w-4:
            hint += ' Esc'
        if w >= 82 and not self.section:
            note += '   ·   Changes disappear on exit'
        put(h-2, 2, hint, 'accent')
        put(h-1, 2, note, 'muted')

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        self._header(put, palette, w, age)
        if self.leaving:
            put(3, 2, 'Leave sample desktop?', 'title')
            for y, line in enumerate(wrap('Your regular console may show personal data.', w-4), 5):
                put(y, 2, line, 'warning')
            put(h-2, 2, 'Esc Stay   y Leave', 'accent')
            cursor = h-2, 1
        elif self.browser.stack:
            # The shared menu normally substitutes “Actions” at narrow widths.
            # Keep the fictional label even there.
            return self.browser.draw(view, lambda y, *a: put(y, *a) if y > 1 else None, h, w, age)
        else:
            content = self._reader if self.opened else self._list
            cursor = content(put, palette, h, w, age)
            palette.rail(put, h-3, w, age)
            self._footer(put, h, w)
        view.screen.move(*cursor)
        view.screen.refresh()
