# SPDX-License-Identifier: GPL-2.0-or-later
"""Local, read-only detail panes for the status dashboard."""
import curses
from dataclasses import dataclass
import json
import os
from pathlib import Path
import time

from console_charts import area, share
from console_rich import clip, resize_split, width
import console_storage as storage


METRICS = ('CPU', 'Memory', 'Disk', 'Battery', '↓ Down', '↑ Up')
ENTER = ('\n', '\r', curses.KEY_ENTER)


def rate(value):
    for unit in ('B/s', 'KiB/s', 'MiB/s', 'GiB/s'):
        if value < 1024 or unit == 'GiB/s':
            return f'{value:.0f} {unit}' if value >= 10 or unit == 'B/s' else f'{value:.1f} {unit}'
        value /= 1024


def size(value):
    for unit in ('B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'):
        if value < 1024 or unit == 'PiB':
            return f'{value:.1f} {unit}' if value < 100 and unit != 'B' else f'{value:.0f} {unit}'
        value /= 1024


def reading(metric, value):
    if value is None:
        return '—'
    return rate(value) if metric in METRICS[-2:] else f'{round(value)}%'


def directory(create=False):
    root = Path(os.getenv('XDG_CONFIG_HOME') or Path.home()/'.config')
    return storage.private_directory(root/'lumenstep'/'console', 'preference', create=create)


def panels(raw):
    if raw and len(raw) <= 512:
        try:
            keys = json.loads(raw)
            if (isinstance(keys, list) and keys and all(key in METRICS for key in keys)
                    and len(set(keys)) == len(keys)):
                return keys
        except (ValueError, RecursionError):
            pass
    return None


@dataclass(frozen=True)
class Process:
    identity: tuple
    name: str
    state: str
    threads: int
    memory: int
    cpu: float | None


def process_rows(previous, root=Path('/proc')):
    """Sample only the caller's processes. Never read arguments, environment or paths."""
    rows, current = [], {}
    hz, page = os.sysconf('SC_CLK_TCK'), os.sysconf('SC_PAGE_SIZE')
    now = time.monotonic()
    with os.scandir(root) as entries:
        for entry in entries:
            if not entry.name.isdecimal():
                continue
            if len(rows) >= 4096 or time.monotonic() - now > .08:
                return rows, current, 'Partial list'
            try:
                # Check the owner on the opened file so a recycled PID cannot
                # substitute a different user's process between stat and read.
                with open(Path(entry.path)/'stat', 'rb') as stream:
                    if os.fstat(stream.fileno()).st_uid != os.getuid():
                        continue
                    raw = stream.read(4096)
                label, _, fields = raw.rpartition(b')')
                name = label.split(b'(', 1)[1].decode(errors='replace')
                name = ''.join(c if c.isprintable() else ' ' for c in name).strip() or '—'
                fields = fields.split()
                pid = int(entry.name), int(fields[19])  # PID and starttime in clock ticks
                ticks = int(fields[11]) + int(fields[12])
                cpu = None
                if pid in previous:
                    start, old = previous[pid]
                    if now > start and ticks >= old:
                        cpu = 100 * (ticks-old) / (hz * (now-start))
                rows.append(Process(pid, name, fields[0].decode(), int(fields[17]),
                                    int(fields[21]) * page, cpu))
                current[pid] = now, ticks
            except (OSError, IndexError, ValueError):
                continue  # Process exited or access changed during the sample.
    return rows, current, ''


def sample_processes():
    return [Process((pid, 1), name, state, threads, mib * 2**20, cpu)
            for pid, name, state, threads, mib, cpu in (
                (241, 'LumenEditor', 'S', 4, 71, 1.5), (628, 'LumenTerminal', 'S', 6, 52, 4.2),
                (513, 'LumenShell', 'S', 12, 167, 2.8), (934, 'LumenMusic', 'R', 8, 95, 8.3),
                (752, 'LumenFiles', 'S', 5, 83, 0.4), (1032, 'lumen', 'R', 1, 23, 0.8))]


def trace(samples, metric, span):
    history = list(samples.series[metric])[-span:]
    values = [v for v in history if v is not None]
    scale = 100
    if metric in METRICS[-2:]:
        # Use the same labeled auto-scale for both directions.
        scale = max([1] + [v for key in METRICS[-2:] for v in list(samples.series[key])[-span:]
                           if v is not None])
    return history, values, scale


def chart(put, palette, samples, metric, x, y, cols, rows):
    span = min(60, cols)
    history, values, scale = trace(samples, metric, span)
    current = reading(metric, history[-1] if history else None)
    title = f'{metric}  {current}'
    if width(title) > cols-4:
        title = metric.split()[0] + ' ' + current
    put(y, x, title, 'title')
    put(y, x+cols-3, f'{span}s', 'muted')
    if not values:
        put(y+2, x, 'No readings yet', 'muted')
        return
    limit = reading(metric, scale)
    axis = '0 – ' + limit + (' · auto' if metric in METRICS[-2:] else '')
    put(y+1, x, axis if width(axis) <= cols else 'Auto ' + limit, 'muted')
    area(put, palette, y+2, x, cols, rows-3, history, scale, span, grid=rows >= 7)
    base = y+rows-2
    peak = reading(metric, max(values))
    avg = reading(metric, sum(values)/len(values))
    stats = f'Peak {peak}    Avg {avg}'
    if width(stats) > cols:
        stats = f'Peak {peak}'
    put(base+1, x, stats, 'muted')
    # Say when on the right, where the readings have stopped moving.
    for part, label in ((1, 'now'), (2/3, f'−{round(span/3)}s'), (1/3, f'−{round(span*2/3)}s')):
        at = round(cols*part)-len(label)
        if at > width(stats)+3:
            put(base+1, x+at, label, 'muted')


class Monitor:
    """The panel order is the only data persisted across visits."""
    def __init__(self):
        try:
            with directory() as fd:
                self.raw, _ = storage.read(fd, 'dashboard', 'preference', 512)
        except ValueError:
            self.raw = None
        self.visible = panels(self.raw) or list(METRICS)
        self.selected = self.visible[0]
        self.mode = 'overview'
        self.paused = False
        self.split_offset = 0
        self.cells = {}
        self.note = ''
        self.by_cpu = True
        self.clear_processes()

    def clear_processes(self):
        self.previous = {}
        self.source = self.processes = []
        self.query = ''
        self.searching = False
        self.origin = None
        self.offset = self.index = 0
        self.page = 1

    def back(self):
        if self.mode == 'overview':
            return False
        if self.origin is not None:
            self.query, self.searching = '', False
            self.sort(self.source, self.origin)
            self.origin = None
            return True
        self.clear_processes()
        self.mode, self.note, self.cells = 'overview', '', {}
        return True

    def reset(self):
        self.origin = None
        self.back()
        self.paused = False

    def refresh(self, personal):
        if self.mode != 'processes':
            return
        if personal:
            try:
                rows, self.previous, self.note = process_rows(self.previous)
            except (OSError, ValueError):
                self.clear_processes()
                self.note = 'Process list unavailable'
                return
        else:
            rows = sample_processes()
        self.sort(rows)

    def anchor(self):
        identity = self.processes[self.index].identity if self.processes else None
        return identity, self.index - self.offset

    def sort(self, rows, origin=None):
        old, anchor = origin or self.anchor()
        self.source = rows
        if self.query:
            query = self.query.casefold()
            rows = [row for row in rows if query in row.name.casefold() or query in str(row.identity[0])]

        def score(item):
            value = item.cpu if self.by_cpu else item.memory
            return -(value if value is not None else -1), item.identity

        self.processes = sorted(rows, key=score)
        self.index = next((i for i, row in enumerate(self.processes) if row.identity == old),
                          max(0, min(self.index, len(rows)-1)))
        self.offset = max(0, self.index-anchor)

    def edit(self, key):
        self.note = ''
        if key in (' ', *ENTER):
            selected = self.order[self.index]
            if selected in self.enabled:
                if len(self.enabled) == 1:
                    self.note = 'Keep one panel visible'
                else:
                    self.enabled.remove(selected)
            else:
                self.enabled.add(selected)
        elif key in (curses.KEY_LEFT, curses.KEY_RIGHT):
            dest = self.index + (1 if key == curses.KEY_RIGHT else -1)
            if 0 <= dest < len(self.order):
                self.order.insert(dest, self.order.pop(self.index))
                self.index = dest
        elif key == 'r':
            self.order, self.enabled = list(METRICS), set(METRICS)
            self.damaged = False
        elif key == 's':
            if self.damaged:
                self.note = 'Bad file. Press r to reset'
                return
            visible = [name for name in self.order if name in self.enabled]
            raw = json.dumps(visible).encode()
            try:
                with directory(True) as fd:
                    if storage.read(fd, 'dashboard', 'preference', 512)[0] != self.raw:
                        self.note = 'Changed. Reopen /status'
                        return
                    storage.publish(fd, 'dashboard', raw, replace=True)
            except ValueError:
                self.note = 'Cannot save panels'
                return
            self.raw, self.visible = raw, visible
            if self.selected not in visible:
                self.selected = visible[0]
            self.back()

    def key(self, key):
        if self.mode == 'overview' and (offset := resize_split(self.split_offset, key)) is not None:
            self.split_offset = offset
            return
        if self.mode == 'processes' and key in (curses.KEY_HOME, curses.KEY_END):
            self.index = 0 if key == curses.KEY_HOME else max(0, len(self.processes)-1)
            return
        if (self.mode == 'processes' and not self.searching and isinstance(key, str)
                and key.isprintable() and key not in ('s', ' ')):
            self.origin = self.origin or self.anchor()
            self.searching = True
            if key == '/':
                return
        if key == curses.KEY_MOUSE:
            _, x, y, _, event = curses.getmouse()
            if event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                if y in self.cells:
                    limit, target = self.cells[y]
                    if x < limit:
                        if self.mode == 'overview':
                            self.selected = target
                        elif self.mode == 'processes':
                            self.index = next((i for i, row in enumerate(self.processes)
                                               if row.identity == target), self.index)
                        else:
                            self.index = target
                        if event & curses.BUTTON1_DOUBLE_CLICKED:
                            return self.key('\n')
                return
            if not event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                return
            key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_PPAGE, curses.KEY_NPAGE):
            delta = 1 if key in (curses.KEY_UP, curses.KEY_DOWN) else self.page
            if key in (curses.KEY_UP, curses.KEY_PPAGE):
                delta = -delta
            if self.mode in ('overview', 'graph'):
                pos = self.visible.index(self.selected)
                self.selected = self.visible[(pos+delta) % len(self.visible)]
            else:
                count = len(self.processes) if self.mode == 'processes' else len(METRICS)
                self.index = max(0, min(count-1, self.index+delta))
        elif self.mode == 'edit':
            self.edit(key)
        elif self.mode == 'processes' and key == '\x06':
            self.origin = self.origin or self.anchor()
            self.searching = True
        elif self.searching:
            if key in ENTER:
                self.searching = False
                if not self.query:
                    self.back()
                return
            if key in (curses.KEY_BACKSPACE, '\x7f', '\b'):
                self.query = self.query[:-1]
            elif key == '\x15':
                self.query = ''
            elif isinstance(key, str) and key.isprintable() and len(self.query) < 40:
                self.query += key
            self.sort(self.source)
        elif key == ' ':
            self.paused = not self.paused
            if not self.paused:
                self.previous = {}
                return 'resume'
        elif self.mode == 'processes' and key == 's':
            self.by_cpu = not self.by_cpu
            self.sort(self.source)
        elif key in ENTER and self.mode in ('overview', 'graph'):
            self.mode = 'graph' if self.mode == 'overview' else 'overview'
        elif self.mode == 'overview':
            if key == 'c':
                self.mode = 'edit'
                self.damaged = self.raw is not None and panels(self.raw) is None
                if self.damaged:
                    self.note = 'Bad file. Press r to reset'
                self.enabled = set(self.visible)
                self.order = self.visible + [name for name in METRICS if name not in self.enabled]
                self.index = self.visible.index(self.selected)
            elif key == 'p' and not self.paused:
                self.mode = 'processes'
                return 'refresh'
            elif key == 'd':
                self.mode = 'disk'

    def draw_graphs(self, put, palette, samples, w, h):
        if self.mode == 'graph':
            chart(put, palette, samples, self.selected, 2, 3, w-4, h-6)
            return
        split = w >= 82 and h >= 15
        cols = max(26, min(80, w-36, w//2-4+self.split_offset)) if split else w-4
        span = min(60, max(0, cols-22))
        if cols > 22:
            put(2, cols-1, f'{span}s', 'muted')
        stride = 3 if h >= 34 else 2 if h >= 19 else 1
        for i, metric in enumerate(self.visible):
            y = 3 + stride*i
            self.cells[y] = (cols+2, metric)
            history, _, scale = trace(samples, metric, span or 1)
            value = reading(metric, history[-1] if history else None)
            selected = metric == self.selected
            style = palette.selection(0) if selected else 'text'
            put(y, 1, '▌' if selected else ' ', palette.ink(i/len(METRICS)))
            put(y, 2, f'{metric:<8} {value:>10}', style)
            if span:
                f = i/max(1, len(self.visible)-1)
                area(put, palette, y, 2+cols-span, span, stride, history, scale, hues=(f*.75, f*.75+.25))
        if split:
            for y in range(3, h-4):
                put(y, cols+3, '│', 'rule')
            chart(put, palette, samples, self.selected, cols+6, 3, w-cols-8, min(h-7, max(14, (w-cols)//3)))
        return cols, 3+len(self.visible)*stride

    def draw_disk(self, put, palette, samples, w, h):
        if not samples.disk:
            put(4, 2, 'Volume unavailable', 'warning')
            return
        total, used, free = samples.disk
        reserved = max(0, total-used-free)
        put(3, 2, 'Capacity   ' + size(total), 'title')
        stride = 2 if h >= 16 else 1
        start = 0
        for i, (name, value) in enumerate((('Used', used), ('Available', free), ('Reserved', reserved))):
            y = 4 + stride*i
            put(y, 2, f'{name:<10}{size(value):>10}', 'text')
            if w >= 32 and total:
                put(y, 23, f'{100*value/total:5.1f}%', 'accent')
                # Each part keeps its place, so the three bars read as one volume cut in three.
                share(put, palette, y, 31, max(0, min(100, w-33)), start/total, value/total, i/2)
                start += value
        if h >= 22:
            chart(put, palette, samples, 'Disk', 2, 10, w-4, min(24, h-16))
        if w >= 45:
            put(h-5, 2, 'Reserved space is unavailable to apps.', 'muted')

    def draw_processes(self, put, palette, w, h):
        rows = self.processes
        if not rows:
            put(4, 2, self.note or 'No processes visible', 'muted')
            return
        self.page = h-9
        self.offset = max(0, min(self.index, len(rows)-self.page, max(self.offset, self.index-self.page+1)))
        compact = w < 49
        cpu, rss = ('CPU ↓', 'RSS') if self.by_cpu else ('CPU', 'RSS ↓')
        columns = f'{(cpu if self.by_cpu else rss):>10}' if compact else f'{cpu:>9} {rss:>11} {"PID":>8}'
        right = w-2-len(columns)
        put(3, 2, 'Process', 'muted')
        put(3, right, columns, 'muted')
        # A bar for the column in charge: a share of one core, or of the largest process.
        meter = min(30, right-34) if right >= 46 else 0
        bar = right-meter-1
        if self.by_cpu:
            def part(row):
                return None if row.cpu is None else row.cpu/100
        else:
            most = max(row.memory for row in rows) or 1
            def part(row):
                return row.memory/most
        if meter:
            put(3, bar, clip('Of one core' if self.by_cpu else 'Of the largest', meter), 'muted')
        for i, row in enumerate(rows[self.offset:self.offset+self.page], self.offset):
            y = 4+i-self.offset
            self.cells[y] = (w, row.identity)
            cpu = '—' if row.cpu is None else f'{row.cpu:.1f}%'
            rss = size(row.memory)
            stats = (cpu if self.by_cpu else rss) if compact else f'{cpu:>9} {rss:>11} {row.identity[0]:>8}'
            style = palette.selection(0) if i == self.index else 'text'
            if i == self.index:
                put(y, 1, '▌', 'accent')
                put(y, 2, ' '*(w-4), style)
            put(y, 2, clip(row.name, (bar if meter else right)-3), style)
            put(y, w-2-len(stats), stats, style)
            if meter and part(row) is not None:
                palette.meter(put, y, bar, meter, part(row), style)
        selected = rows[self.index]
        states = {'R': 'Running', 'S': 'Sleeping', 'D': 'Waiting', 'T': 'Stopped', 'Z': 'Zombie'}
        state = states.get(selected.state, 'Other')
        put(h-5, 2, clip(f'PID {selected.identity[0]} · {state} · {selected.threads} threads', w-4), 'accent')
        put(h-4, 2, 'CPU 100% = one core' + ('    RSS = resident memory' if w >= 50 else ''), 'muted')

    def draw(self, put, palette, samples, status, h, w):
        self.cells = {}
        small = w < 60
        demo = not status.get('personal_login')
        prefix = ('Sample ' if w < 34 else 'Sample · ') if demo else ''
        extra = 'Esc Back'
        if self.mode == 'edit':
            title = 'Panels' if small else 'Visible panels'
            for i, name in enumerate(self.order):
                y = 3+i
                self.cells[y] = (w, i)
                mark = '✓' if name in self.enabled else ' '
                style = palette.selection(0) if i == self.index else 'text'
                put(y, 2, f'[{mark}]  {name:<10}', style)
            hint = 'Space Show  +/- Move' if small else '↑↓ Select    Space Show/hide    +/- Move    → Actions    r Reset'
            extra = 's Save   Esc Cancel'
        elif self.mode == 'processes':
            title = 'My processes' if small else f'My processes  ·  {len(self.processes)}'
            self.draw_processes(put, palette, w, h)
            hint = 's Sort by ' + ('memory' if self.by_cpu else 'CPU')
            if not small:
                hint += '   Ctrl+F Find process'
            if self.origin is not None:
                extra = 'Esc Clear filter'
                if self.searching:
                    hint = 'Enter Apply  Esc Clear'
                field = 'Find ' if small else 'Find process  '
                query = self.query + ('▏' if self.searching else '')
                while width(field + query) > w-4-width(prefix):
                    query = query[1:]
                title = field + query
        elif self.mode == 'disk':
            title = 'Home volume'
            self.draw_disk(put, palette, samples, w, h)
            hint = 'Home filesystem'
        elif self.mode == 'graph':
            title = {'CPU': 'All CPU cores', 'Disk': 'Home volume', 'Memory': 'System RAM',
                     'Battery': 'Charge'}.get(self.selected, 'Network')
            self.draw_graphs(put, palette, samples, w, h)
            hint = '↑↓ Change graph'
        else:
            title = 'Metrics' if demo else status['lines'][0]
            cols, end = self.draw_graphs(put, palette, samples, w, h)
            if cols > 22:
                title = clip(title, cols-6)
            for y, line in enumerate(status['lines'][0 if demo else 1:], end+1):
                if y < h-3:
                    put(y, 2, clip(line, cols), 'muted')
            hint = ('Enter Zoom  d Disk' if self.paused else
                    '↵ Zoom p Procs d Disk' if small else
                    '↑↓ Select   Enter Expand   p Processes   d Disk   c Panels')
            extra = 'c Edit  Esc Back' if small else 'Tab Actions   Esc Back'
            if w >= 82 and h >= 15:
                extra = 'Ctrl+B/F Resize   ' + extra
        put(2, 2, clip(prefix + title, w-4), 'accent')
        if self.mode != 'edit' and not self.searching:
            space = 'Space Resume' if self.paused else 'Space Pause'
            if width(space + extra) + 5 < w:
                extra = space + '   ' + extra
            elif self.paused:
                extra = 'Space Resume  Esc Back'
            elif self.mode != 'overview' and self.origin is None:
                extra = 'Space Pause  Esc Back'
        palette.rail(put, h-3, w, None)
        put(h-2, 1, self.note or hint, 'warning' if self.note else 'accent')
        put(h-1, 1, extra, 'muted')
