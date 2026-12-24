# SPDX-License-Identifier: GPL-2.0-or-later
"""Local, read-only inspection shared by Choose a file and Find."""
import curses
from pathlib import Path

import console_attachments as attachments
from console_attachments import safe_path
from console_image_view import ImageView, _render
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

    def __init__(self, path):
        self.path = Path(path)
        item, self.identity = attachments.preview(self.path)
        self.image = None
        self.menu = None
        self.note = ''
        self.rows = []
        self.scroll = self.cells = 0
        self.page = 1
        self.actions = [('Reveal in Files', 'r'), ('Copy path', 'c'), ('Attach to draft', 'a')]
        if item['kind'] == 'image':
            self.image = ImageView(dict(item, name=self.path.name))
            self.kind = self.path.suffix[1:].upper()
        else:
            self.text = item['text']
            ext = self.path.suffix.lower()
            self.kind = ('Markdown' if ext in ('.md', '.markdown') else
                         'Source' if ext in attachments.SOURCE_SUFFIXES else 'Text')
            self.actions.insert(0, ('Open in Editor', 'e'))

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
            attachments.check_identity(self.path, self.identity)
            action = {'e': 'editor', 'r': 'reveal', 'c': 'copy', 'a': 'attach'}[key]
            return action, str(self.path)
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
            yield from rich.code_rows(self.text.splitlines(), cells, self.path.suffix[1:])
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

    def _draw_image(self, put, w):
        box, size = self.image._viewport(min(w-4, 320), min(self.page, 120))
        top = 4 + (self.page-size[1])//2
        for y, row in enumerate(_render(self.image.image, size, box), top):
            x = (w-size[0])//2
            for style, text in row:
                put(y, x, text, style)
                x += len(text)
        return f'{self.image.zoom}×' if self.image.zoom > 1 else 'Fit'

    def draw(self, view, put, h, w, age=None):
        if self.menu:
            return self.menu.draw(view, put, h, w, age)
        self.page = h-7
        if self.image:
            position = self._draw_image(put, w)
            movement = '+/− Zoom   ←↑↓→ Pan   0 Fit'
            actions = 'r Reveal in Files   c Copy path   a Attach to draft'
        else:
            position = self._draw_text(put, w-4)
            movement = '↑↓ Scroll   PgUp/PgDn   Home/End'
            actions = 'e Open in Editor   r Reveal in Files   c Copy path   a Attach to draft'
        title = 'lumen  /  Quick Look' if w >= 44 else 'Quick Look'
        if position != self.kind and w >= 52:
            position = self.kind + '   ·   ' + position
        if len(title) + len(position) + 6 > w:
            position = self.kind
        put(0, 2, title, 'title')
        put(0, w-len(position)-2, position, 'muted')
        view.palette.rail(put, 1, w, age)
        put(2, 2, breadcrumbs(self.path, w-4), 'accent')
        view.palette.rail(put, h-3, w, age)
        controls = movement + '   Tab Actions   Esc Back'
        if rich.width(controls) > w-4:
            controls = 'Tab Actions  Esc Back' if w >= 25 else 'Tab Actions  Esc'
        if rich.width(actions) > w-4:
            actions = '+/− Zoom  0 Fit' if self.image else '↑↓ Scroll  PgUp/PgDn'
        put(h-2, 2, controls, 'accent')
        put(h-1, 2, rich.clip(self.note or actions, w-4), 'warning' if self.note else 'muted')
        view.screen.move(h-2, 1)
        view.screen.refresh()
