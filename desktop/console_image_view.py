# SPDX-License-Identifier: GPL-2.0-or-later
"""Local, read-only inspection of the JPEG frozen by the attachment review."""
import curses
import fcntl
from io import BytesIO
import os
import struct
import termios

from console_rich import clip


def _aspect():
    """Height of one character cell in units of its width."""
    native_mux = os.getenv('TMUX', '').split(',')[0].endswith('/lumenstep-terminal')
    try:
        rows, cols, width, height = struct.unpack('4H', fcntl.ioctl(1, termios.TIOCGWINSZ, bytes(8)))
        # tmux substitutes a nominal 16×32 cell when the outer client has
        # not supplied pixel dimensions. Lumen Terminal defaults to 8×20.
        if native_mux and (width, height) == (cols*16, rows*32):
            return 2.5
        if rows and width and 1 <= (ratio := height * cols / (width * rows)) <= 4:
            return ratio
    except OSError:
        pass
    return 2.5 if native_mux or os.getenv('TERM_PROGRAM') == 'LumenStepTerminal' else 2


def _ink(rgb):
    """Closest xterm cube or grayscale entry, leaving ANSI theme colors alone."""
    cube = (0, 95, 135, 175, 215, 255)
    r, g, b = (min(range(6), key=lambda i: abs(cube[i]-v)) for v in rgb)
    gray = max(0, min(23, round((sum(rgb)/3-8)/10)))
    if sum((v-8-10*gray)**2 for v in rgb) < sum((v-cube[i])**2 for v, i in zip(rgb, (r, g, b))):
        return 232 + gray
    return 16 + 36*r + 6*g + b


def cell(palette, style, fallback):
    """Resolve an image run for Console.put. Keep image pair IDs bounded across zooms."""
    if not palette.rich:
        return fallback, palette.styles['text']
    (i, top), (j, bottom) = style
    # Upper and lower blocks share a pair. 18 adaptive inks require at most
    # 171 pairs. Reuse IDs 84–254 above the shared palette on every frame.
    high, low = max(i, j), min(i, j)
    index = 84 + high*(high+1)//2 + low
    if index <= len(palette.pairs):
        return fallback, palette.styles['text']
    colors = (top, bottom) if i <= j else (bottom, top)
    slots = vars(palette).setdefault('_image_slots', {})
    if slots.get(index) != colors:
        curses.init_pair(index, *colors)
        slots[index] = colors
    glyph = ' ' if top == bottom else '▀' if i < j else '▄'
    return glyph * len(fallback), curses.color_pair(index)


def _render(image, size, box=None):
    """Sample two scanlines per cell and group adjacent cells of the same colors."""
    from PIL import Image

    width, height = size
    sample = image.resize((width, height * 2), Image.Resampling.LANCZOS, box=box)
    indexed = sample.quantize(colors=18)
    rgb = indexed.getpalette()
    inks = [(i, _ink(rgb[3*i:3*i+3])) for i in range(len(rgb)//3)]
    colors = indexed.tobytes()
    values = sample.convert('L').tobytes()
    rows = []
    for y in range(height):
        row = []
        for a in range(2*width*y, 2*width*y + width):
            b = a + width
            style = inks[colors[a]], inks[colors[b]]
            if abs(values[a]-values[b]) >= 96:
                shade = '▀' if values[a] > values[b] else '▄'
            else:
                shade = ' .:░▒▓█'[round((values[a]+values[b])*6/510)]
            if row and row[-1][0] == style:
                row[-1] = (style, row[-1][1] + shade)
            else:
                row.append((style, shade))
        rows.append(tuple(row))
    return rows


def _fit(image, columns, rows, aspect):
    scale = min(columns / image.width, rows * aspect / image.height)
    return max(1, round(image.width * scale)), max(1, round(image.height * scale / aspect))


def thumbnail(pixels, columns=64):
    """Render the full picture, including when a small terminal constrains its width."""
    from PIL import Image

    with Image.open(BytesIO(pixels), formats=['JPEG']) as image:
        return _render(image, _fit(image, columns, 10, _aspect()))


class ImageViewport:
    """Pan and zoom an already decoded image in terminal cells."""

    def __init__(self, image):
        self.image = image
        self.zoom = 1
        self.center = (.5, .5)
        self.span = (1, 1)

    def key(self, key):
        if key in ('\x1b', '\x03', '\x04', '\n', '\r', curses.KEY_ENTER):
            return 'back'
        if key == curses.KEY_MOUSE:
            try:
                button = curses.getmouse()[4]
            except curses.error:
                return
            if button & curses.BUTTON4_PRESSED:
                key = '+'
            elif button & curses.BUTTON5_PRESSED:
                key = '-'
        if key in ('+', '='):
            self.zoom = min(32, self.zoom * 2)
        elif key == '-':
            self.zoom = max(1, self.zoom // 2)
        elif key == '0':
            self.zoom = 1
        elif key in (curses.KEY_LEFT, curses.KEY_RIGHT, curses.KEY_UP, curses.KEY_DOWN):
            x, y = self.center
            dx, dy = self.span
            if key in (curses.KEY_LEFT, curses.KEY_RIGHT):
                x += dx / 4 if key == curses.KEY_RIGHT else -dx / 4
            else:
                y += dy / 4 if key == curses.KEY_DOWN else -dy / 4
            self.center = x, y
        if self.zoom == 1:
            self.center = (.5, .5)

    def _viewport(self, columns, rows):
        aspect = _aspect()
        width, height = self.image.size
        scale = min(columns / width, rows * aspect / height) * self.zoom
        dx, dy = min(1, columns / (scale*width)), min(1, rows*aspect / (scale*height))
        x, y = self.center
        left, top = max(0, min(x-dx/2, 1-dx)), max(0, min(y-dy/2, 1-dy))
        self.center = left + dx/2, top + dy/2
        self.span = dx, dy
        box = left*width, top*height, (left+dx)*width, (top+dy)*height
        size = max(1, round(dx*width*scale)), max(1, round(dy*height*scale/aspect))
        return box, size


class ImageView(ImageViewport):
    def __init__(self, item):
        from PIL import Image

        with Image.open(BytesIO(item['pixels']), formats=['JPEG']) as image:
            super().__init__(image.copy())
        self.name = item['name']

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        title = 'Image preview'
        if w >= 44:
            title = 'lumen  /  ' + title
        put(0, 2, title, 'title')
        if w >= 44:
            for i, letter in enumerate('lumen'):
                put(0, 2+i, letter, palette.ink(i/4))
        zoom = f'{self.zoom}×' if self.zoom > 1 else 'Fit'
        put(0, w-len(zoom)-2, zoom, 'accent')
        put(1, 1, '─' * (w-3), 'rule')
        box, size = self._viewport(min(w-4, 320), min(h-6, 120))
        left, top = (w-size[0])//2, 2 + (h-6-size[1])//2
        for y, row in enumerate(_render(self.image, size, box)):
            x = left
            for style, text in row:
                put(top+y, x, text, style)
                x += len(text)
        label = f'{self.image.width}×{self.image.height} JPEG   ·   {self.name}'
        position = ''
        if self.zoom > 1 and w >= 60:
            x, y = self.center
            position = f'Center   {x:.0%} across · {y:.0%} down'
            put(h-4, w-len(position)-2, position, 'accent')
        put(h-4, 2, clip(label, w-5-len(position)), 'muted')
        palette.rail(put, h-3, w, age)
        if w >= 54:
            controls = '+/− Zoom   ←↑↓→ Pan   0 Fit   Esc Back to review'
            hint = 'Local preview   ·   The full image stays attached.'
        else:
            controls, hint = '+/− Zoom   ←↑↓→ Pan', '0 Fit   Esc Back'
        put(h-2, 2, clip(controls, w-4), 'accent')
        put(h-1, 2, clip(hint, w-4), 'muted')
        view.screen.move(h-2, 1)
        view.screen.refresh()
