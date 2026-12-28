# SPDX-License-Identifier: GPL-2.0-or-later
"""Foreground desktop dashboards. Only refresh samples the system or polls the shell."""
from collections import deque
import curses
from console_lists import Browser, Collection, Command, Item, Review
from console_plans import MAX_STEPS
from pathlib import Path
import shutil
import textwrap
import time

import console_services as services
from demo_mode import private_window
from terminal_mcp import redact_terminal_scrollback
from console_charts import area, miniature, overview, place
from console_monitor import METRICS, Monitor, rate as _rate


ENTER = ('\n', '\r', curses.KEY_ENTER)


def _interface(path, device):
    # Match the interface from the panel without interpolating it in a path.
    for line in Path(path).read_text().splitlines():
        name, sep, fields = line.rpartition(':')
        if sep and name.strip() == device:
            return fields.split()
    return []


def _percent(used, total):
    return round(100 * used / total) if 0 <= used <= total and total else None


def _placement(name):
    """Two rows per display, using the same tile labels as the window list."""
    if name == 'minimized':
        return '      ', '  ──  '
    if name == 'floating':
        return ' ┌──┐ ', ' └──┘ '
    size = 4 if 'wide' in name else 3
    line = '█' * size
    if 'left' in name:
        line = line.ljust(6)
    elif 'right' in name:
        line = line.rjust(6)
    elif 'middle' in name:
        line = '  ██  '
    else:
        line = '██████'
    return ('      ' if 'bottom' in name else line, '      ' if 'top' in name else line)


class Bar(str):
    """The words of a meter. draw() adds the bar in front of them."""
    def __new__(cls, level, limit, w):
        self = super().__new__(cls, f' {level:>3}%')
        self.cells, self.fraction = max(0, min(40, w//2-6)), level/limit
        return self


class Trace(str):
    """A place for a history. draw() fills the row, and the one below it when that is free."""
    def __new__(cls, history, roomy):
        self = super().__new__(cls)
        self.history, self.rows = history, 1+roomy
        return self


def _power_items(data):
    """Rows for the controls this computer has. Each command is a draft until submitted."""
    if not data.get('available'):
        return
    for ident, field, cmd, label in (('brightness', 'brightness', 'brightness', 'Display brightness'),
                                     ('keyboard', 'kbdBrightness', 'kbd-brightness', 'Keyboard backlight')):
        level = data.get(field)
        if level is not None:
            editable = bool(data.get('editable' if ident == 'brightness' else 'kbdEditable'))
            yield dict(id=ident, label=label, level=level, low=int(ident == 'brightness'), verb=cmd,
                       editable=editable, value='' if editable else 'Read only')
    mode = data.get('stayAwakeMode')
    if mode:
        yield dict(id='awake', label='Stay awake', value=services.power_awake(data),
                   command='/power awake ' + ('1h' if mode == 'off' else 'off'))
        # Only the prompt's review can pause the idle lock.
        yield dict(id='unlocked', label='Keep Unlocked', value='On' if mode == 'unlocked' else 'Off',
                   command='/power keep-unlocked ' + ('off' if mode == 'unlocked' else '1h'))
    if profile := services.power_profile(data):
        others = [p for p in data.get('profiles') or () if p != profile] if data.get('profileEditable') else []
        labels = dict(zip(services.POWER_PROFILES, ('Power Saver', 'Balanced', 'Performance')))
        order = list(data.get('profiles') or ())
        following = order[(order.index(profile) + 1) % len(order)] if others and profile in order else None
        yield dict(id='profile', label='Power mode', value=labels.get(profile, profile),
                   command=f'/power profile {following}' if following else None)
    if data['hasBattery'] and data.get('saverActive') is not None:
        yield dict(id='saver', label='Battery Saver', value='On' if data['saverActive'] else 'Off',
                   command='/power saver ' + ('off' if data['saverActive'] else 'on'))
    yield dict(id='open', label='Open Power Settings', value='', command='/power open')


class Samples:
    """Short, in-memory history. A gap is distinct from zero utilization."""
    def __init__(self):
        self.series = {key: deque(maxlen=60) for key in METRICS}
        self.cpu = self.traffic = self.signal = self.device = self.disk = None

    def preview(self):
        if self.series['CPU']:
            return
        # Fixed example, labeled on screen. No procfs or disk access in preview.
        self.disk = tuple(n * 2**30 for n in (400, 212, 170))
        cpu = [12, 15, 27, 31, 22, 16, 18, 42, 57, 30, 15, 21, 19, 15, 13, 20]
        for i in range(48):
            values = (cpu[i % 16], 36 + i // 9, 53, 82 - i // 24,
                      24000 * cpu[(i + 4) % 16], 1500 * cpu[-i % 16])
            for key, value in zip(METRICS, values):
                self.series[key].append(value)

    def system(self, battery):
        cpu = memory = disk = current = self.disk = None
        try:
            ticks = list(map(int, Path('/proc/stat').read_text().splitlines()[0].split()[1:9]))
            total, idle = sum(ticks), ticks[3] + ticks[4]
            current = total, idle
            if self.cpu:
                delta = total - self.cpu[0]
                cpu = _percent(delta - (idle - self.cpu[1]), delta)
        except (OSError, ValueError, IndexError):
            pass
        self.cpu = current
        try:
            info = {key: int(value.split()[0]) for key, value in
                    (line.split(':', 1) for line in Path('/proc/meminfo').read_text().splitlines())}
            memory = _percent(info['MemTotal'] - info['MemAvailable'], info['MemTotal'])
        except (OSError, ValueError, KeyError, IndexError):
            pass
        try:
            usage = shutil.disk_usage(Path.home())
            disk = _percent(usage.used, usage.total)
            self.disk = usage.total, usage.used, usage.free
        except OSError:
            pass
        for key, value in zip(METRICS, (cpu, memory, disk, battery)):
            self.series[key].append(value)

    def network(self, device, wireless):
        if device != self.device:
            self.device, self.traffic = device, None
            for key in METRICS[-2:]:
                self.series[key].clear()
        down = up = self.signal = current = None
        if device:
            try:
                counters = _interface('/proc/net/dev', device)
                rx, tx, now = int(counters[0]), int(counters[8]), time.monotonic()
                current = rx, tx, now
                if self.traffic:
                    old_rx, old_tx, start = self.traffic
                    if rx >= old_rx and tx >= old_tx and now > start:
                        down, up = (rx - old_rx) / (now - start), (tx - old_tx) / (now - start)
            except (OSError, ValueError, IndexError):
                pass
            if wireless:
                try:
                    # Only display levels the driver actually reports in dBm.
                    level = int(_interface('/proc/net/wireless', device)[2].rstrip('.'))
                    if -128 <= level < 0:
                        self.signal = level
                except (OSError, ValueError, IndexError):
                    pass
        self.traffic = current
        self.series['↓ Down'].append(down)
        self.series['↑ Up'].append(up)


class Dashboard:
    def __init__(self, topic, fetch):
        self.topic, self.fetch = topic, fetch
        self.data = self.status = {}
        self.samples = Samples()
        self.items = []
        self.index = self.scroll = 0
        self.cells = {}
        self.levels = {}
        self.peek = False
        self.page = 1
        self.note = ''
        self.monitor = Monitor() if topic == 'status' else None

    def back(self):
        return self.monitor is not None and self.monitor.back()

    def refresh(self, *, detail_only=False):
        status = self.fetch(['status'])
        # Only the interactive view can opt into presentation. Status keeps
        # sharing asserted and service-level redactions still take precedence.
        sharing = status.get('sharing')
        choices = status.get('presentation', ())
        allowed = 'titles' if self.topic == 'windows' else 'dashboards'
        hidden = (sharing and allowed not in choices) or status.get('locked') or status.get('redacted')
        if hidden or status.get('personal_login') != self.status.get('personal_login'):
            self.samples = Samples()
            if self.monitor:
                self.monitor.reset()
        if self.monitor and self.monitor.paused:
            return self.data
        self.status = status
        if hidden:
            message = 'Details hidden while sharing' if status.get('sharing') else 'Details hidden'
            data = dict(lines=[message], redacted=True)
        elif self.topic == 'status':
            data = status
            self.monitor.refresh(status.get('personal_login'))
        else:
            data = self.fetch([self.topic])
        if data.get('redacted'):
            self.samples = Samples()
        elif self.topic == 'windows':
            desks = [] if sharing and 'dashboards' not in choices else self.fetch(['workspace'])['workspaces']
            if sharing:
                # Drop preformatted lines too. They contain the unfiltered titles.
                data = dict(windows=[
                    dict(w, title=redact_terminal_scrollback(w.get('title')))
                    for w in data.get('windows', ())
                    if not private_window(w.get('app_id'), w.get('title') or '')
                    and not w.get('protected') and not w.get('private')
                ])
            data = dict(data, workspaces=desks)
        elif self.topic in ('status', 'network') and not detail_only:
            if status.get('personal_login'):
                if self.topic == 'status':
                    self.samples.system(status.get('battery'))
                self.samples.network(data.get('device'), data.get('deviceType') == 'wifi')
            elif self.topic == 'status':
                self.samples.preview()
        self.data = data
        previous = self.items[self.index]['id'] if self.items and self.index >= 0 else None
        if self.topic == 'audio':
            self.items = [dict(d, id=d['target'], kind=kind)
                          for kind in ('outputs', 'inputs') for d in data.get(kind, ())]
        elif self.topic == 'windows':
            windows = sorted(data.get('windows', ()), key=lambda w: w['workspace'])
            if windows != self.items:
                self.cells.clear()
            self.items = windows
        elif self.topic == 'apps':
            self.items = list(data.get('apps', ()))
        elif self.topic == 'workspace':
            self.items = data.get('workspaces', [])
        elif self.topic == 'power':
            self.items = list(_power_items(data))
            now = time.monotonic()
            for row in self.items:
                # The backlight settles after a short delay. Keep repeated
                # arrow presses relative to the level already requested.
                level, due = self.levels.get(row['id'], (None, 0))
                if row.get('level') == level or now >= due:
                    self.levels.pop(row['id'], None)
                else:
                    row['level'] = level
        else:
            self.items = data.get('jobs', [])
        if previous is not None:
            self.index = next((i for i, row in enumerate(self.items) if row['id'] == previous), -1)
        elif self.index == 0:
            self.index = next((i for i, row in enumerate(self.items)
                               if row.get('focused') or row.get('selected') or row.get('active')), 0)
        return data

    def collection(self):
        if self.data.get('redacted'):
            return
        if self.monitor and self.monitor.mode == 'edit':
            rows = [Item(name, name) for name in self.monitor.order]
            return Collection('Panels', rows, self.monitor.index,
                              lambda i: [('Toggle', ' '), ('Move up', '-'), ('Move down', '+')],
                              ' rs+-', lambda i: setattr(self.monitor, 'index', i))
        if self.monitor and self.monitor.mode == 'overview':
            rows = [Item(name, name) for name in self.monitor.visible]
            return Collection('System', rows, self.monitor.visible.index(self.monitor.selected),
                              lambda i: [('Expand', '\n'), ('Processes', 'p'), ('Disk', 'd'), ('Customize', 'c')],
                              ' pdc/', lambda i: setattr(self.monitor, 'selected', rows[i].id))
        topic = self.topic
        if topic == 'windows':
            rows = [Item(r['id'], r['app'] + ' · ' + r['title'],
                         f"Workspace {r['workspace']} · {r['placement']} · @{r['id']}",
                         identity=(r.get('app_id'), r['app'])) for r in self.items]
        elif topic == 'apps':
            rows = [Item(r['id'], r['name'], r['id'], identity=r['name']) for r in self.items]
        elif topic == 'workspace':
            rows = [Item(r['id'], f"{r['number']}  {r['name']}",
                         ('Current · ' if r['active'] else '') + f"{r['windows']} open") for r in self.items]
        elif topic == 'jobs':
            rows = [Item(r['id'], r['app'] + ' · ' + r['label'], r['status']) for r in self.items]
        elif topic == 'audio':
            rows = [Item(r['id'], r['label'], r['kind'].capitalize() + (' · Default' if r['selected'] else ''))
                    for r in self.items]
        elif topic == 'power':
            rows = [Item(r['id'], r['label'], r['value']) for r in self.items]
        else:
            return
        shortcuts = {'audio': 'm+-', 'power': 'as+-'}.get(topic, '')
        return Collection('Workspaces' if topic == 'workspace' else topic.capitalize(),
                          rows, self.index, self.actions, shortcuts,
                          group=self.group_actions if topic in ('apps', 'windows') else None)

    def group_actions(self, targets):
        by_id = {item['id']: item for item in self.items}
        count = len(targets)
        choices = []
        if self.topic == 'apps':
            if count <= MAX_STEPS:
                commands = [['open', '@' + app] for app in targets]
                choices.append((f'Review launch ({count})', Review(commands, 'Marked apps')))
            drafts = [(f"{by_id[app]['name']} · {app}", Command(('open', '@' + app), True))
                      for app in targets]
            choices.append(('Draft one launch', drafts))
            return choices

        if count == 2:
            first, second = ('@' + str(wid) for wid in targets)
            for a, b in (('left', 'right'), ('top', 'bottom')):
                commands = [['windows', 'tile', first, a, second, b]]
                choices.append((f'Review {a}/{b}', Review(commands, 'Marked windows')))
        # Workspace moves lack a batch guard. Offer one editable command at
        # a time, with an explicit window ID and destination.
        windows = []
        for wid in targets:
            row, target = by_id[wid], '@' + str(wid)
            drafts = [('Draft focus', Command(('windows', 'focus', target), True))]
            drafts.extend(('Draft move to ' + d['name'], Command(('windows', 'move', target, str(d['number'])), True))
                          for d in self.data['workspaces'] if d['number'] != row['workspace'])
            windows.append((f"{target}  {row['app']} · {row['title']}", drafts))
        choices.append(('Inspect windows', windows))
        return choices

    def actions(self, i):
        row = self.items[i]
        if self.topic == 'windows':
            target = '@' + str(row['id'])
            focus = ('windows', 'focus', target)
            choices = [('Focus', Command(focus))]
            desks = [(d['name'], Command(('windows', 'move', target, str(d['number']))))
                     for d in self.data['workspaces'] if d['number'] != row['workspace']]
            if desks:
                choices.append(('Move to workspace', desks))
            for position in ('left', 'right', 'top', 'bottom', 'maximize', 'restore'):
                label = 'Tile ' + position if position in ('left', 'right', 'top', 'bottom') else position.title()
                choices.append((label, Command(('windows', 'tile', target, position))))
            return choices + [('Edit focus command', Command(focus, True))]
        if self.topic == 'apps':
            argv = ('open', row['id'])
            return [('Open', Command(argv)), ('Edit launch command', Command(argv, True))]
        if self.topic == 'workspace':
            number = str(row['number'])
            return [('Switch', Command(('workspace', 'switch', number))),
                    ('Rename…', Command(('workspace', 'rename', number), True)),
                    ('New workspace…', Command(('workspace', 'create'), True))]
        if self.topic == 'jobs':
            choices = []
            if row['can_show']:
                choices.append(('Show', Command(('jobs', 'show', row['id']))))
            if row['can_cancel'] and not row['stopping']:
                choices.append(('Review cancellation', Command(('jobs', 'cancel', row['id']))))
            return choices
        if self.topic == 'audio':
            prefix = ('audio', 'input') if row['kind'] == 'inputs' else ('audio',)
            settings = ('Sound settings', Command(('settings', 'open', 'sound')))
            if not row['available']:
                return [settings]
            if row['selected']:
                toggle = 'unmute' if row['mute'] else 'mute'
                return [settings, (toggle.title(), 'm'), ('Volume up', '+'), ('Volume down', '-')]
            return [('Use', Command((*prefix, 'use', row['target']))), settings]
        choices = [('Fill level', '\n'), ('Increase', '+'), ('Decrease', '-')] if row.get('editable') else []
        if row.get('command'):
            choices.append(('Fill command', '\n'))
        return choices + [('Power settings', Command(('power', 'open')))]

    def key(self, key):
        if self.monitor and not self.data.get('redacted'):
            if self.monitor.mode == 'edit':
                key = {'+': curses.KEY_RIGHT, '-': curses.KEY_LEFT}.get(key, key)
            action = self.monitor.key(key)
            if action == 'resume':
                self.samples = Samples()
            if action:
                self.refresh(detail_only=action == 'refresh')
            return
        if self.topic in ('audio', 'power'):
            key = {'+': curses.KEY_RIGHT, '-': curses.KEY_LEFT}.get(key, key)
        windows = self.topic == 'windows' and self.items and not self.data.get('redacted')
        if windows and key in ('\x00', '\x01', curses.KEY_SR, curses.KEY_SF):
            browser = Browser(self.collection())
            browser.key(key)
            return browser
        if key == curses.KEY_MOUSE:
            _, _, y, _, event = curses.getmouse()
            primary = event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED)
            if windows and y in self.cells and (event & curses.BUTTON3_CLICKED or
                                               primary and event & (curses.BUTTON_SHIFT | curses.BUTTON_CTRL)):
                browser = Browser(self.collection())
                browser.click(self.cells[y], event)
                self.index = browser.index
                return browser
            if primary and y in self.cells:
                self.index = self.cells[y]
                if event & curses.BUTTON1_DOUBLE_CLICKED:
                    return self.key('\n')
                return
            if not event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                return
            key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_PPAGE, curses.KEY_NPAGE):
            step = 1 if key in (curses.KEY_UP, curses.KEY_DOWN) else self.page
            delta = step if key in (curses.KEY_DOWN, curses.KEY_NPAGE) else -step
            # A short terminal may not fit the readings above the first control.
            self.peek = bool(self.items and self.index == 0 and delta < 0 and (self.scroll or self.peek))
            if self.items and not self.peek:
                self.index = min(len(self.items)-1, max(0, self.index + delta))
            else:
                self.scroll = max(0, self.scroll + delta)
            return
        if self.data.get('redacted'):
            return
        if self.topic == 'network' and key in ENTER:
            return '/network open'
        if self.topic == 'power' and self.items and key in ('a', 's'):
            mode, saver = self.data.get('stayAwakeMode'), self.data.get('saverActive')
            if key == 'a' and mode:
                self.fetch(['power', 'awake', '1h' if mode == 'off' else 'off'])
            elif key == 's' and self.data['hasBattery'] and saver is not None:
                self.fetch(['power', 'saver', 'off' if saver else 'on'])
            else:
                return
            self.refresh()
            return
        if not self.items or self.index < 0:
            return
        row = self.items[self.index]
        if self.topic == 'power':
            return self._power_key(row, key)
        if self.topic == 'windows' and key in ENTER:
            return f"/windows focus @{row['id']}"
        if self.topic == 'jobs' and key in ENTER:
            if row['can_show']:
                return '/jobs show ' + row['id']
            if row['can_cancel'] and not row['stopping']:
                return '/jobs cancel ' + row['id']
        if self.topic != 'audio' or not row['available']:
            return
        cmd = ['audio', 'input'] if row['kind'] == 'inputs' else ['audio']
        if not row['selected']:
            if key in ENTER:
                return '/' + ' '.join([*cmd, 'use', row['target']])
            return
        if key in ENTER:
            return '/settings open sound'
        if key in (curses.KEY_LEFT, curses.KEY_RIGHT):
            step = -5 if key == curses.KEY_LEFT else 5
            level = max(0, min(row['max_volume'], row['volume'] + step))
            if level == row['volume']:
                return
            cmd.extend(['volume', str(level)])
        elif key == 'm':
            cmd.append('unmute' if row['mute'] else 'mute')
        else:
            return
        # The shell rechecks that this exact device is still the default.
        self.fetch([*cmd, row['target']])
        self.refresh()

    def _power_key(self, row, key):
        if 'level' not in row:
            return row['command'] if key in ENTER else None
        if not row['editable']:
            return
        if key in ENTER:
            return f"/power {row['verb']} {row['level']}"
        if key not in (curses.KEY_LEFT, curses.KEY_RIGHT):
            return
        level = max(row['low'], min(100, row['level'] + (-5 if key == curses.KEY_LEFT else 5)))
        if level != row['level']:
            self.fetch(['power', row['verb'], str(level)])
            self.levels[row['id']] = level, time.monotonic() + 1.5
            self.refresh()

    def _controls(self, w):
        if self.data.get('redacted'):
            return ''
        if self.topic == 'network':
            return 'Enter Open settings'
        if not self.items:
            return ''
        if self.index < 0:
            return 'Target gone  ↑↓ Select'
        row = self.items[self.index]
        if self.topic == 'windows':
            return '↑↓ Enter Focus  → More' if w < 48 else '↑↓ Move   Enter Focus   → Actions   Type to filter'
        if self.topic in ('apps', 'workspace'):
            return 'Esc Back'
        if self.topic == 'jobs':
            if row['can_show']:
                return '↑↓ Move   Enter Show'
            return '↑↓ Move   Enter Review cancellation' if row['can_cancel'] and not row['stopping'] else '↑↓ Move'
        if self.topic == 'power':
            hint = '↑↓' if w < 42 else '↑↓ Select '
            if row.get('editable'):
                hint += '  +/- 5'
            elif row.get('command'):
                hint += '  Enter Fill'
            if self.data.get('stayAwakeMode'):
                hint += '  a Awake' if w < 60 else '   a ' + (
                    'Keep Awake 1 hr' if self.data['stayAwakeMode'] == 'off' else 'Allow suspend')
            if self.data['hasBattery'] and self.data.get('saverActive') is not None and w >= 32:
                hint += '  s Saver' if w < 60 else '   s Battery Saver'
            return hint
        if not row['available']:
            return '↑↓ Select  Unavailable'
        if not row['selected']:
            return '↑↓ Enter Use  → More' if w < 40 else '↑↓ Move   Enter Use   → Actions'
        toggle = 'Unmute' if row['mute'] else 'Mute'
        return ('↑↓  +/-  m ' if w < 42 else '↑↓ Move   Enter Settings   +/- Volume   m ') + toggle

    def _network(self, w, roomy):
        lines = self.data['lines']
        summary = lines[0]
        rows = []
        for key in METRICS[-2:]:
            history = self.samples.series[key]
            value = history[-1] if history else None
            label = '—' if value is None else _rate(value)
            rows.append((f'{key:<8} {label:>10}', None, Trace(list(history), roomy)))
            if roomy:
                rows.append(('', None, ''))
        if self.data.get('deviceType') == 'wifi':
            level = self.samples.signal
            signal = f'{level} dBm' if level is not None else 'Unavailable'
            rows.append(('Signal    ' + signal, None, ''))
        rows.extend((line, None, '') for line in lines[1:])
        return summary, rows

    def _power(self, w, roomy):
        data = self.data
        if not self.items:
            return '', [(line, None, '') for line in data.get('lines', ())]
        summary = services.power_source(data)
        rows = []
        if data['hasBattery'] and data.get('capacity') is not None:
            rows.append(('Battery', None, Bar(data['capacity'], 100, w)))
        for line in (services.power_health(data), services.power_rule(data)):
            rows.extend((part, None, '') for part in textwrap.wrap(line, w-6))
        rows.append(('', None, ''))
        for i, row in enumerate(self.items):
            meter = Bar(row['level'], 100, w) if 'level' in row else ''
            if w >= 54:
                rows.append((f"{row['label']:<22}{row['value']}", i, meter))
            else:
                rows.append((row['label'], i, meter))
                if row['value']:
                    rows.append((row['value'], i, ''))
            if roomy and i + 1 < len(self.items):
                rows.append(('', None, ''))
        return summary, rows

    def _cards(self, w, roomy):
        if self.topic in ('apps', 'workspace'):
            return '', []
        if self.topic == 'windows':
            desks = self.data.get('workspaces', [])
            summary = '   '.join(('● ' if d['active'] else '○ ') + d['name'] +
                                 f" ({d['windows']})" for d in desks)
        elif self.topic == 'audio':
            summary = '● Default  ·  ○ Other'
        else:
            summary = '1 live activity' if len(self.items) == 1 else f'{len(self.items)} live activities'
        rows = []
        for i, row in enumerate(self.items):
            if self.topic == 'windows':
                mark = '●' if row['focused'] else '○'
                label = f"{mark}  {row['app']}  ·  {row['title']}"
                detail = f"@{row['id']}  ·  {row['placement']}"
                if w >= 48:
                    detail += f"  ·  Workspace {row['workspace']}"
                else:
                    label = f"{row['workspace']} {label}"
                meter = ''
            elif self.topic == 'jobs':
                label = f"{row['app']}  ·  {row['label']}"
                detail = 'Canceling' if row['stopping'] else row['status']
                percent = row['percent']
                meter = '' if percent is None else Bar(percent, 100, w)
            else:
                mark = '●' if row['selected'] else '○'
                kind = 'Out' if row['kind'] == 'outputs' else 'In '
                label = f"{mark}  {kind}  {row['label']}"
                detail = 'Muted' if row['mute'] else 'Volume'
                meter = Bar(row['volume'], row['max_volume'], w)
                if not row['available']:
                    detail, meter = 'Unavailable', ''
                if row['selected'] and self.data.get(row['kind'] + '_error'):
                    detail, meter = self.data[row['kind'] + '_error'], ''
            rows.append((label, i, ''))
            rows.append((detail, i, meter))
            if roomy:
                rows.append(('', None, ''))
        if not self.items:
            rows.extend((line, None, '') for line in self.data.get('lines', ()))
        return summary, rows

    def draw(self, view, put, h, w, wrap, clip, width):
        palette, data = view.palette, self.data
        label = 'lumen  /  ' + self.topic.capitalize()
        if self.monitor and self.monitor.paused and w < 27:
            label = 'lumen'
        put(0, 2, label, 'title')
        for i, letter in enumerate('lumen'):
            put(0, 2+i, letter, palette.ink(i/4))
        if self.monitor and self.monitor.paused:
            put(0, w-8, 'Paused', 'warning')
        elif w >= 34 and not data.get('redacted'):
            if self.topic == 'status' and not self.status.get('personal_login'):
                put(0, w-9, 'Preview', 'muted')
            else:
                put(0, w-9, '● Live', 'good')
        put(1, 1, '─' * (w-3), 'rule')
        space = h - 6
        roomy = space >= 12
        if data.get('redacted'):
            summary = ''
            message = 'Details hidden while sharing' if self.status.get('sharing') else 'Details hidden'
            rows = [(part, None, '') for part in wrap(message, w-6)]
        elif self.monitor:
            self.monitor.draw(put, palette, self.samples, self.status, h, w)
            view.screen.move(h-2, 0)
            view.screen.refresh()
            return
        elif self.topic == 'network':
            summary, rows = self._network(w, roomy)
        elif self.topic == 'power':
            # Keep every control on one screen when a single gap would not fit.
            summary, rows = self._power(w, roomy)
            if roomy and len(rows) > space:
                summary, rows = self._power(w, False)
        else:
            summary, rows = self._cards(w, roomy)

        self.page = max(1, space // (3 if roomy else 2)) if self.items else space
        selected = [j for j, (_, i, _) in enumerate(rows) if i == self.index]
        if selected and not self.peek:
            # Show the readings above the first control again on the way back up.
            first = 0 if self.index == 0 and selected[-1] < space else selected[0]
            self.scroll = min(first, max(self.scroll, selected[-1]+1-space))
        self.scroll = max(0, min(self.scroll, len(rows)-space))
        put(2, 2, clip(summary, w-(7 if len(rows) > space else 3)), 'accent')
        if len(rows) > space:
            put(2, w-4, ('↑' if self.scroll else ' ') + ('↓' if self.scroll+space < len(rows) else ' '), 'accent')
        self.cells = {}
        for j, (text, i, meter) in enumerate(rows[self.scroll:self.scroll+space], self.scroll):
            y = j - self.scroll + 3
            if i is not None:
                self.cells[y] = i
            detail = i is not None and j and rows[j-1][1] == i
            x = 4 if detail else 2
            tone = 'muted' if detail else 'text'
            if i == self.index:
                put(y, 1, '▌', palette.ink(i/max(1, len(self.items))))
                if not detail:
                    tone = palette.selection(0)
                    put(y, 2, ' ' * (w-4), tone)
            if self.topic == 'windows' and i is not None and w >= 48:
                where = self.items[i]['placement']
                if not palette.rich:
                    put(y, 3, '│' + _placement(where)[int(bool(detail))] + '│', palette.ink(i/max(1, len(self.items))))
                elif not detail:
                    palette.paint(lambda row, *cell: row < space+3 and put(row, *cell), y, 3, miniature(palette, (place(where),)))
                elif j == self.scroll:
                    # The first row of the pair has scrolled away.
                    palette.paint(lambda row, *cell: row == y and put(row, *cell), y-1, 3, miniature(palette, (place(where),)))
                x += 11
            cells = getattr(meter, 'cells', 0)
            put(y, x, clip(text, w-x-2-width(meter)-cells), tone)
            if isinstance(meter, Bar):
                palette.progress(put, y, w-2-len(meter)-cells, cells, meter.fraction)
                put(y, w-2-len(meter), meter, 'title' if i == self.index else 'accent')
            elif isinstance(meter, Trace):
                span = min(60, max(0, w-28))
                history = meter.history[-span:] if span else []
                scale = max([1] + [v for v in history if v is not None])
                area(put, palette, y, w-2-span, span, min(meter.rows, self.scroll+space-j), history, scale,
                     hues=(0, .4) if text[0] == '↓' else (.6, 1))

        if self.topic == 'windows' and self.items and len(rows) <= space-2 and w >= 48:
            overview(put, palette, len(rows)+5, 3, w-6, space-len(rows)-2, data.get('workspaces', []), self.items)
        palette.rail(put, h-3, w, None)
        put(h-2, 1, self.note or self._controls(w), 'warning' if self.note else 'accent')
        actions = self.topic in ('status', 'network', 'audio') or self.items
        hint = 'Tab Commands  ' if actions and not data.get('redacted') else ''
        if self.items and self.topic == 'windows':
            hint = 'Ctrl+Space Mark   ' + hint if w >= 48 else 'Ctrl+Space Mark  '
        elif self.items and w >= 48:
            hint = '→ Actions   Ctrl+F Filter   ' + hint
        hint += 'Esc' if self.topic == 'windows' and w < 30 else 'Esc Back'
        if len(rows) > space and w >= len(hint)+21:
            hint += '   PgUp/PgDn Scroll'
        elif len(rows) > space and not self.items:
            hint = '↑↓ Scroll  Esc Back'
        put(h-1, 1, hint, 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()
