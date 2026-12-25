# SPDX-License-Identifier: GPL-2.0-or-later
"""Local, read-only inspection shared by Choose a file and Find."""
import curses
from pathlib import Path

import console_attachments as attachments
from console_attachments import safe_path
from console_image_view import ImageViewport, _aspect, _fit, _render
import console_lists as lists
import console_rich as rich


def breadcrumbs(path, cells):
    """Keep the selected leaf visible when the whole path doesn't fit."""
    home = Path.home()
    parts = (['Home', *path.relative_to(home).parts] if path.is_relative_to(home)
             else ['/', *path.parts[1:]])
    label = '  ›  '.join(parts)
    if rich.width(label) > cells:
        label = '…' + rich.clip(label[::-1], cells-1)[::-1]
    return label


class QuickLook:
    """Console owns sharing checks, the suspended caller and all action dispatch."""

    def __init__(self, path, expected=None):
        self.path = Path(path)
        item, self.identity = attachments.preview(self.path, expected=expected)
        self.image = None
        self.menu = None
        self.note = ''
        self.rows = []
        self.scroll = self.cells = 0
        self.page = 1
        self.actions = [('Reveal in Files', 'r'), ('Copy path', 'c')]
        if item['kind'] != 'pdf':
            self.actions.append(('Attach to draft', 'a'))
        if item['kind'] in ('pdf', 'image'):
            self.kind = item['format']
            self.pages = item['pages']
            self._show(item, 1)
        else:
            self.text = item['text']
            ext = self.path.suffix.lower()
            self.kind = ('Markdown' if ext in ('.md', '.markdown') else
                         'Source' if ext in attachments.SOURCE_SUFFIXES else 'Text')
            self.actions.insert(0, ('Open in Editor', 'e'))

    def _show(self, item, number):
        self.number = number
        self.image = ImageViewport(item['image'])
        self.frame = self.overview = None
        w, h = item['original']
        unit = 'pt' if self.kind == 'PDF' else 'px'
        size = item['size']
        amount = (f'{size / 2**20:.1f} MiB' if size >= 2**20 else
                  f'{size / 1024:.1f} KiB' if size >= 1024 else f'{size} B')
        self.dimensions = f'{w}×{h} {unit}'
        self.metadata = f'{self.dimensions}   ·   {amount}'

    def _turn(self, key):
        moves = {curses.KEY_PPAGE: self.number-1, curses.KEY_NPAGE: self.number+1,
                 curses.KEY_HOME: 1, curses.KEY_END: self.pages}
        if self.image.zoom == 1:
            moves.update({curses.KEY_LEFT: self.number-1, curses.KEY_RIGHT: self.number+1})
        if key not in moves:
            return False
        number = moves[key]
        if 1 <= number <= self.pages and number != self.number:
            # Reopen only the selected revision. A failed page leaves the current one intact.
            item, _ = attachments.preview(self.path, number=number, expected=self.identity)
            self._show(item, number)
        return True

    def key(self, key):
        self.note = ''
        if self.menu:
            result = self.menu.key(key)
            if result is None:
                return
            self.menu = None
            if result == 'back':
                return
            key = result
        if key in (' ', '\x1b', '\x03', '\x04'):
            return 'back'
        if key in ('\t', *lists.ENTER) or (key == curses.KEY_RIGHT and not self.image):
            row = lists.Item(self.path, self.path.name)
            spec = lists.Collection('Quick Look', [row], 0, lambda i: self.actions)
            self.menu = lists.Browser(spec)
            self.menu.key(curses.KEY_RIGHT)
            return
        if key in ('e', 'r', 'c', 'a'):
            if key == 'e' and self.image:
                self.note = 'Editor opens text files.'
                return
            if key == 'a' and self.kind == 'PDF':
                self.note = 'PDFs are preview only.'
                return
            attachments.check_identity(self.path, self.identity)
            action = {'e': 'editor', 'r': 'reveal', 'c': 'copy', 'a': 'attach'}[key]
            return action, str(self.path)
        if self.kind == 'PDF' and self._turn(key):
            return
        if self.image:
            return self.image.key(key)
        if key == curses.KEY_LEFT:
            return 'back'
        if key == curses.KEY_MOUSE:
            button = curses.getmouse()[4]
            if button & curses.BUTTON4_PRESSED:
                key = curses.KEY_UP
            elif button & curses.BUTTON5_PRESSED:
                key = curses.KEY_DOWN
        end = max(0, len(self.rows)-self.page)
        moves = {curses.KEY_DOWN: self.scroll+1, curses.KEY_UP: self.scroll-1,
                 curses.KEY_NPAGE: self.scroll+self.page, curses.KEY_PPAGE: self.scroll-self.page,
                 curses.KEY_HOME: 0, curses.KEY_END: end}
        self.scroll = max(0, min(end, moves.get(key, self.scroll)))

    def _rows(self, cells):
        if self.kind == 'Source':
            yield from rich.code_rows(self.text.splitlines(), cells, self.path.suffix[1:], numbered=True)
        elif self.kind == 'Markdown':
            for style, line in rich.markdown(self.text, cells):
                if isinstance(style, tuple):
                    yield style, line
                else:
                    for part in rich.wrap(line, cells, preserve=True):
                        yield style, part
        else:
            for line in self.text.splitlines():
                for part in rich.wrap(line, cells, preserve=True):
                    yield 'text', part

    def _draw_text(self, put, cells):
        if cells != self.cells:
            self.rows = list(self._rows(cells))
            self.cells = cells
        self.scroll = min(self.scroll, max(0, len(self.rows)-self.page))
        for y, (style, line) in enumerate(self.rows[self.scroll:self.scroll+self.page], 4):
            x = 2
            for role, part in style if isinstance(style, tuple) else [(style, line)]:
                put(y, x, part, role)
                x += rich.width(part)
        if len(self.rows) > self.page:
            return f'{self.scroll+1}–{self.scroll+self.page}/{len(self.rows)}'
        return self.kind

    def _draw_overview(self, put, x):
        # Keep the full thumbnail visible while panning. Use luminance here so the
        # thumbnail never redefines the main image's limited curses color pairs.
        image = self.image.image
        size = _fit(image, 20, min(self.page-3, 10), _aspect())
        if not self.overview or self.overview[0] != size:
            self.overview = size, [''.join(text for _, text in row) for row in _render(image, size)]
        put(4, x, 'Overview', 'title')
        left = x + (20-size[0])//2
        for y, row in enumerate(self.overview[1], 6):
            put(y, left, row, 'muted')
        cx, cy = (min(n-1, int(n*c)) for n, c in zip(size, self.image.center))
        put(6+cy, left+cx, '⊕', 'accent')

    def _draw_image(self, put, w):
        metadata = self.metadata if len(self.metadata) <= w-4 else self.dimensions
        put(3, 2, metadata, 'muted')
        side = 24 if self.image.zoom > 1 and w >= 80 and self.page >= 10 else 0
        box, size = self.image._viewport(min(w-4-side, 320), min(self.page, 120))
        if side:
            self._draw_overview(put, w-side+2)
        if not self.frame or self.frame[0] != (box, size):
            self.frame = (box, size), _render(self.image.image, size, box)
        top = 4 + (self.page-size[1])//2
        for y, row in enumerate(self.frame[1], top):
            x = (w-side-size[0])//2
            for style, text in row:
                put(y, x, text, style)
                x += len(text)
        zoom = f'{self.image.zoom}×' if self.image.zoom > 1 else 'Fit'
        if self.kind == 'PDF':
            page = f'{self.number}/{self.pages}'
            return f'Page {page}   ·   {zoom}' if w >= 48 else page + ' ' + zoom
        return zoom

    def draw(self, view, put, h, w, age=None):
        if self.menu:
            return self.menu.draw(view, put, h, w, age)
        self.page = h-7
        if self.image:
            position = self._draw_image(put, w)
            movement = '+/− Zoom   ←↑↓→ Pan   0 Fit'
            if self.kind == 'PDF':
                move = '←→ Pages' if self.image.zoom == 1 else '←↑↓→ Pan'
                movement = f'PgUp/PgDn   {move}   +/− Zoom   0 Fit'
        else:
            position = self._draw_text(put, w-4)
            movement = '↑↓ Scroll   PgUp/PgDn   Home/End'
        actions = '   '.join(f'{key} {name}' for name, key in self.actions)
        title = 'lumen  /  Quick Look' if w >= 44 else 'Quick Look'
        if position != self.kind and w >= 52:
            position = self.kind + '   ·   ' + position
        if len(title) + len(position) + 6 > w:
            if self.kind == 'PDF':
                title = 'PDF'
                position = f'{self.number}/{self.pages} {self.image.zoom}×'
            else:
                position = self.kind
        put(0, 2, title, 'title')
        put(0, w-len(position)-2, position, 'muted')
        view.palette.rail(put, 1, w, age)
        put(2, 2, breadcrumbs(self.path, w-4), 'accent')
        view.palette.rail(put, h-3, w, age)
        controls = movement + '   Tab Actions   Esc Back'
        if rich.width(controls) > w-4:
            controls = 'Tab Actions  Esc Back' if w >= 25 else 'Tab Actions  Esc'
            actions = ('PgUp/PgDn  +/− 0 Fit' if self.kind == 'PDF' else
                       '+/− Zoom  0 Fit' if self.image else '↑↓ Scroll  PgUp/PgDn')
        elif rich.width(actions) > w-4:
            actions = '   '.join(f'{key} {name.split()[0]}' for name, key in self.actions)
        put(h-2, 2, controls, 'accent')
        put(h-1, 2, rich.clip(self.note or actions, w-4), 'warning' if self.note else 'muted')
        view.screen.move(h-2, 1)
        view.screen.refresh()
