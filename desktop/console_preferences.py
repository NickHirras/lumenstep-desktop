# SPDX-License-Identifier: GPL-2.0-or-later
"""Local console preferences. Navigation keys can only open known views."""
from copy import deepcopy
import curses
import json
import math
import os
from pathlib import Path

import console_art
from console_charts import area
from console_lists import Collection, Item
from console_rich import clip, width, wrap
import console_storage as storage

_GRAPH = tuple(round(34+22*math.sin(i/3.1)+16*math.sin(i/1.3+1)) for i in range(52))
THEMES = ('system', *console_art.HUES, *console_art.SKIES, 'mono')
MOTION = ('system', 'reduced')
_DEFAULTS = ('/chats', '/agents', '/chat new', '/status', '/preferences')
_ACTIONS = (*_DEFAULTS, '/windows', '/jobs', '/audio', '/network', '/layout', '/find', '/transcript',
            '/tabs new', '/split', '/today', '/inbox', '/context', '/sidebar', '/themes',
            '/dev failures', '/dev release', '/models', '/selection', '/automate', '/tour', '/demo', '')
_TONES = dict(system='Desktop accent', ocean='Mint to violet', violet='Sky to coral', amber='Rose to mint',
              aurora='Green to violet', ember='Gold to rose', lagoon='Blue to sea green',
              solstice='Indigo to gold', orchid='Blue to coral', meadow='Mint to lemon',
              glacier='Indigo and ice', mono='Terminal ink')
_KEYS = (curses.KEY_F2, curses.KEY_F3, curses.KEY_F4, curses.KEY_F5, curses.KEY_F6)
_LIMIT = 8192
_INVALID = 'Unreadable preferences. Press r to restore defaults, then s to save.'
_REPAIR = 'Restore defaults in /preferences first.'
_CHANGED = 'Preferences changed elsewhere. Reopen /preferences.'
_DEFAULT_AGENT = 'Assistant default'


def defaults():
    return dict(theme='system', motion='system', preferred=[], local_model=False, shortcuts=list(_DEFAULTS))


def shortcut(settings, key):
    if key in _KEYS:
        target = settings['shortcuts'][_KEYS.index(key)]
        if target in _ACTIONS and target:
            return target


def _valid(data):
    if not isinstance(data, dict) or data.keys() != defaults().keys():
        return False
    keys, agent = data['shortcuts'], data['preferred']
    return (type(data['local_model']) is bool and data['theme'] in THEMES and data['motion'] in MOTION
            and isinstance(keys, list) and len(keys) == len(_KEYS)
            and all(target in _ACTIONS for target in keys)
            and isinstance(agent, list) and (not agent or (
                len(agent) == 3 and agent[0] and agent[1]
                and all(isinstance(v, str) and len(v) <= 160 and v.isprintable()
                        for v in agent))))


def _directory(create=False):
    root = Path(os.getenv('XDG_CONFIG_HOME') or Path.home()/'.config')
    return storage.private_directory(root/'lumenstep'/'console', 'preference', create=create)


def _read(fd):
    raw, info = storage.read(fd, 'preferences', 'preference', _LIMIT)
    version = (info.st_dev, info.st_ino, info.st_ctime_ns, raw) if info else None
    if raw is None:
        return defaults(), version
    if len(raw) <= _LIMIT:
        try:
            data = json.loads(raw)
            if isinstance(data, dict):
                data.setdefault('local_model', False)
            if _valid(data):
                return data, version
        except (ValueError, RecursionError):
            pass
    return None, version


def load():
    """Damaged or inaccessible settings must never prevent console startup."""
    try:
        with _directory() as fd:
            return _read(fd)[0] or defaults()
    except (OSError, ValueError):
        return defaults()


class Preferences:
    """Edit a private draft. Capture a fresh catalog only when choosing a provider."""
    def __init__(self, rpc, *, gallery=False, favorites=False):
        self.rpc = rpc
        with _directory() as fd:
            self.original, self.version = _read(fd)
        self.values = deepcopy(self.original) if self.original else defaults()
        self.damaged = self.original is None
        self.note = _INVALID if self.damaged else ''
        self.row = self.index = 0
        self.cells = {}
        self.buttons = {}
        self.page = 1
        self.menu = ''
        self.revision = None
        self.gallery = gallery
        if favorites:
            self.row = 4
        self.trail = console_art.SelectionTrail()
        if gallery:
            self._open()
            if self.damaged:
                self.note = _REPAIR

    @property
    def preview(self):
        return self.items[self.index][0] if self.menu == 'theme' else self.values['theme']

    @property
    def still(self):
        return self.values['motion'] == 'reduced' or self.preview == 'mono'

    def _save(self):
        if self.damaged:
            raise ValueError(_INVALID)
        if not _valid(self.values):
            raise ValueError('Unsupported preference. Pick another value.')
        if self.values['local_model'] and not (self.original or {}).get('local_model'):
            from console_inference import paths
            paths()
        preferred = self.values['preferred']
        if preferred and self.revision is not None:
            current = self.rpc(['_chat', 'catalog'])
            if current['revision'] != self.revision or not any(
                    [agent['id'], model['id'], effort] == preferred
                    for agent in current['agents'] for model in agent['models']
                    for effort in (model['efforts'] or [''])):
                raise ValueError('Agents changed. Choose the new chat model again.')
        with _directory(create=True) as fd:
            if _read(fd)[1] != self.version:
                raise ValueError(_CHANGED)
            storage.publish(fd, 'preferences', json.dumps(self.values).encode(), replace=True)
        return self.values

    def _pick(self, menu, items, current):
        self.trail = console_art.SelectionTrail()
        self.menu, self.items = menu, items
        self.index = next((i for i, (value, _) in enumerate(items) if value == current), 0)
        self.current = current

    def _open(self):
        if self.row in (0, 1):
            field = ('theme', 'motion')[self.row]
            choices = (THEMES, MOTION)[self.row]
            self._pick(field, [(v, v.capitalize()) for v in choices], self.values[field])
        elif self.row == 2:
            try:
                self.catalog = self.rpc(['_chat', 'catalog'])
            except (OSError, ValueError, RuntimeError) as exc:
                # Clearing a preference must work even with no connected agent.
                self.catalog = dict(agents=[])
                self.note = str(exc)
            self._agents((self.values['preferred'] or [''])[0])
        elif self.row == 3:
            self._pick('local model', [(False, 'Ask each time'), (True, 'Try on no match')], self.values['local_model'])
        else:
            self._pick('shortcut', [(cmd, cmd or 'Off') for cmd in _ACTIONS],
                       self.values['shortcuts'][self.row-4])

    def _agents(self, current):
        items = [('', _DEFAULT_AGENT)] + [(a['id'], a['name']) for a in self.catalog['agents']]
        self._pick('agent', items, current)

    def _models(self, current):
        items = [(m['id'], m['label']) for m in self.agent['models']]
        self._pick('model', items, current)

    def _choose(self):
        value = self.items[self.index][0]
        preferred = self.values['preferred']
        if self.menu in ('theme', 'motion'):
            self.values[self.menu] = value
        elif self.menu == 'local model':
            self.values['local_model'] = value
        elif self.menu == 'shortcut':
            self.values['shortcuts'][self.row-4] = value
        elif self.menu == 'agent':
            if value:
                self.agent = next(a for a in self.catalog['agents'] if a['id'] == value)
                self._models(preferred[1] if preferred[:1] == [value] else self.agent['default'])
                return
            self.values['preferred'] = []
            self.revision = None
        else:
            if self.menu == 'model':
                self.model = next(m for m in self.agent['models'] if m['id'] == value)
                if self.model['efforts']:
                    same = preferred[:2] == [self.agent['id'], value]
                    self._pick('effort', [(e, e.capitalize()) for e in self.model['efforts']],
                               preferred[2] if same else self.model['default'])
                    return
                value = ''
            self.values['preferred'] = [self.agent['id'], self.model['id'], value]
            self.revision = self.catalog['revision']
        self.menu = ''

    def collection(self):
        rows = [Item(i, name) for i, name in enumerate(self._rows(False))]
        if self.gallery:
            return Collection('Themes', rows, self.index, lambda i: [('Apply theme', '\n')], ' ')
        if self.menu:
            return Collection('Choose ' + self.menu, rows, self.index, lambda i: [('Choose', '\n')], ' ')
        return Collection('Preferences', rows, self.row, lambda i: [('Change', '\n')], ' sr',
                          lambda i: setattr(self, 'row', i))

    def key(self, key):
        """Return saved settings, False for cancel or None to continue editing."""
        if key == curses.KEY_MOUSE:
            _, x, y, _, event = curses.getmouse()
            if event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                if y in self.cells and 1 <= x < self.row_end:
                    if self.menu:
                        self.index = self.cells[y]
                    else:
                        self.row = self.cells[y]
                    if not event & curses.BUTTON1_DOUBLE_CLICKED:
                        return
                    key = curses.KEY_ENTER
                else:
                    key = self.buttons.get((x, y))
            elif event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
            else:
                return
        if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_PPAGE, curses.KEY_NPAGE):
            step = 1 if key in (curses.KEY_UP, curses.KEY_DOWN) else self.page
            delta = step if key in (curses.KEY_DOWN, curses.KEY_NPAGE) else -step
            if self.menu:
                self.index = min(len(self.items)-1, max(0, self.index + delta))
            else:
                self.row = min(3+len(_KEYS), max(0, self.row + delta))
            return
        if key in ('\x1b', '\x03', curses.KEY_LEFT):
            if self.gallery or not self.menu:
                return False
            self.note = ''
            if self.menu == 'effort':
                self._models(self.model['id'])
            elif self.menu == 'model':
                self._agents(self.agent['id'])
            else:
                self.menu = ''
            return
        try:
            if self.gallery:
                if key in ('\r', '\n', curses.KEY_ENTER):
                    if self.damaged:
                        raise ValueError(_REPAIR)
                    self.values['theme'] = self.preview
                    return self._save()
                return
            if key in ('\r', '\n', curses.KEY_ENTER, curses.KEY_RIGHT, ' '):
                self.note = ''
                if self.menu:
                    self._choose()
                else:
                    self._open()
            elif not self.menu and key == 's':
                return self._save()
            elif not self.menu and key == 'r':
                self.values = defaults()
                self.revision = None
                self.damaged = False
                self.note = 'Defaults restored. Save to keep them.'
        except (OSError, ValueError, RuntimeError) as exc:
            self.note = str(exc)

    def _rows(self, wide):
        if self.menu:
            for value, label in self.items:
                yield ('● ' if value == self.current else '○ ') + label
            return
        agent = ' · '.join(filter(None, self.values['preferred'])) or _DEFAULT_AGENT
        labels = ['Theme', 'Motion', 'New chats', 'Local model'] + [f'F{i}' for i in range(2, 7)]
        values = [self.values['theme'].capitalize(), self.values['motion'].capitalize(),
                  agent, 'Try on no match' if self.values['local_model'] else 'Ask each time',
                  *(target or 'Off' for target in self.values['shortcuts'])]
        for label, value in zip(labels, values):
            yield label.ljust(18 if wide else 10) + value

    def _sample(self, put, sample, h, w, age):
        """A local example. Never fetch real jobs or reserve image color pairs."""
        left = 40 + max(0, (w-96)//2)
        span = min(52, w-left-3)
        put(2, left, 'Preview  ·  ' + self.preview.capitalize(), sample.styles['title'])
        y = 3 if h == 12 else 4
        if w >= 96 and h >= 20:
            rows = sample.banner_rows(58, min(26, h-10))
            sample.banner(lambda row, x, ch, style: put(row, left+x-4, ch, style), y, 58, age, rows)
            y += rows
        elif h >= 16:
            sample.banner(lambda row, x, ch, style: put(row, left+x-3, ch, style), y, 24, age)
            y += 2
        put(y, left, '❯ /jobs   Live Activities'.ljust(span), sample.selection(0))
        put(y+1, left, '  /status System activity', sample.styles['muted'])
        if y+3 < h-5:
            put(y+3, left, 'Export', sample.styles['text'])
            sample.progress(put, y+3, left+8, span-13, .62)
            put(y+3, left+span-3, '62%', sample.styles['accent'])
        for offset, (name, state) in enumerate((('Build', 'Completed'), ('Assistant', 'Needs answer'),
                                                ('Print', 'Failed')), 4):
            if y+offset < h-5:
                mark, ink = console_art.outcome(state)
                put(y+offset, left, name, sample.styles['text'])
                put(y+offset, left+span-len(state)-2, mark + ' ' + state, sample.styles[ink])
        if y+13 < h-5:
            put(y+9, left, 'Graph', sample.styles['text'])
            area(put, sample, y+9, left+8, span-8, min(6, h-y-15), _GRAPH, 100)


    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        put(0, 2, 'lumen  /  Themes' if self.gallery else 'lumen  /  Preferences', 'title')
        for x, ch in enumerate('lumen'):
            put(0, x+2, ch, palette.ink(x/4))
        if w >= 40:
            dirty = self.values != self.original
            put(0, w-11, '● Unsaved' if dirty else 'Local', 'warning' if dirty else 'muted')
        put(1, 1, '─' * (w-3), 'rule')
        rows = list(self._rows(w >= 52))
        selected = self.index if self.menu else self.row
        themes = self.menu == 'theme'
        split = themes and w >= 68
        swatches = themes and w >= 42
        title = ('Choose ' + self.menu) if self.menu else 'Console'
        if self.menu == 'shortcut':
            title = f'F{self.row-2} shortcut'
        put(2, 3, title, 'accent')
        if w >= 38:
            put(2, 28 if split else w-9, f'{selected+1} / {len(rows)}', 'muted')
        roomy = not self.menu and h >= 20
        if self.page != h-8:
            self.trail = console_art.SelectionTrail()
        self.page = h-8
        start = max(0, min(selected-self.page+1, len(rows)-self.page))
        self.cells = {}
        preview = self.preview
        sample = palette.preview(preview)
        if self.still or not sample.rich:
            age = None
        self.row_end = 38 if split else w-3
        y = 3
        for i in range(start, min(start+self.page, len(rows))):
            if roomy and i == 4:
                put(y+1, 3, 'Shortcuts', 'accent')
                y += 2
            self.cells[y] = i
            row = ('❯ ' if i == selected else '  ') + rows[i]
            if width(row) > w-5:
                row = clip(row, w-6) + '…'
            if selected == i:
                if self.menu:
                    self.trail.draw(put, sample, y, age)
                put(y, 1, '▌', sample.ink(0, console_art.glow(age, 0)))
                span = 18 if swatches else w-5
                put(y, 2, row + ' '*(span-width(row)), sample.selection(0))
            else:
                put(y, 2, row, 'text')
            if swatches:
                theme = self.items[i][0]
                swatch = palette.preview(theme)
                if swatch.rich:
                    for k in range(12):
                        put(y, 23+k, '▆', swatch.ink(k/11))
                else:
                    put(y, 23, _TONES[theme], 'muted')
            y += 1
        if split:
            self._sample(put, sample, h, w, age)
        detail = self.note
        if not detail:
            if themes:
                detail = f'● Current  {self.current.capitalize()}     {preview.capitalize()}  ·  {_TONES[preview]}'
                if not split:
                    detail = _TONES[preview]
                    put(h-4, 2, 'Preview ', sample.selection(0))
                    sample.progress(put, h-4, 11, w-17, .62)
                    put(h-4, w-5, '62%', sample.styles['accent'])
            elif self.menu == 'local model' or not self.menu and selected == 3:
                detail = 'Use an offline model for unmatched requests. See /help plan.'
            elif width(rows[selected]) > w-7:
                detail = ' '.join(rows[selected].split())
            elif self.menu:
                detail = '● Current choice'
            elif selected == 0:
                detail = 'System follows the desktop accent. Mono uses no color.'
            elif selected == 1:
                detail = 'System follows Reduce Motion. Reduced stops console effects.'
            elif selected == 2:
                detail = 'Applies to new chats only. Existing conversations stay unchanged.'
            else:
                detail = 'Shortcuts work from an empty command prompt.'
        for i, line in enumerate(wrap(detail, w-4)):
            if i == 2:
                break
            put(h-5+i, 2, line, 'warning' if self.note else 'muted')
        sample.rail(put, h-3, w, age)
        self.buttons = {}

        def button(y, x, label, key):
            put(y, x, label, 'accent' if y == h-2 else 'muted')
            for column in range(x, x+width(label)):
                self.buttons[column, y] = key

        button(h-2, 2, '↑', curses.KEY_UP)
        button(h-2, 3, '↓', curses.KEY_DOWN)
        put(h-2, 5, 'Move', 'accent')
        pick = 'Return Choose' if w >= 32 else 'Enter Pick'
        button(h-2, 12 if w >= 32 else 11, 'Enter Apply' if self.gallery else pick, curses.KEY_ENTER)
        if not self.menu and w >= 44:
            button(h-2, 28, 'r Defaults', 'r')
        if self.menu:
            button(h-1, 2, 'Esc Cancel' if self.gallery else 'Esc Back', '\x1b')
        else:
            button(h-1, 2, 's Save', 's')
            button(h-1, 11, 'Esc Cancel', '\x1b')
        view.screen.move(h-2, 1)
        view.screen.refresh()
