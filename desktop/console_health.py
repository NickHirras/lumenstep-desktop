# SPDX-License-Identifier: GPL-2.0-or-later
"""Short local investigations. Only aggregate readings can leave the health panel."""
import curses
from console_lists import Collection, Item
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import time

import console_cli
import console_diagnose
import console_local
import console_monitor
import console_services
import console_storage as storage
from console_dashboard import Samples
from console_rich import clip, wrap
from console_welcome import temperature


_NAME = re.compile(r'[a-zA-Z0-9][a-zA-Z0-9_-]{0,31}')
_LIMIT = 32
_BLOCKED = 'Health details require an unlocked desktop with screen sharing off.'
_METRICS = (
    ('cpu', 'CPU usage', '%'), ('heat', 'CPU temperature', ' °C'), ('memory', 'Memory', '%'),
    ('busy', 'Busiest process', '%'), ('watts', 'Battery rate', ' W'), ('profile', 'Power mode', ''), ('jobs', 'Live activities', ''),
    ('exits', 'Abnormal shell exits', ''), ('failures', 'Launch failures', ''),
)
_BALANCE = dict(target='power', steps=[['power', 'profile', 'balanced']])
_ERRORS = (OSError, ValueError, RuntimeError)


def _status(fetch, sample=None):
    data = fetch(['status'])
    if (data.get('sharing') is not False or data.get('locked') or data.get('redacted')
            or data.get('offline') or type(data.get('personal_login')) is not bool
            or sample is not None and data['personal_login'] == sample):
        raise ValueError(_BLOCKED)
    return data


def _log_counts():
    # Match the recovery report, without reading layouts or querying packages.
    try:
        folder = console_local._log_folder()
        if folder:
            tail, _ = console_local._read(folder/'session.log', console_local.LOG_LIMIT, tail=True)
            return (tail.count(console_local.ABNORMAL_EXIT),
                    tail.count(console_local.SUPERVISOR + b'failed to launch shell'))
    except _ERRORS:
        pass
    return None, None


def _processes(previous):
    try:
        return console_monitor.process_rows(previous)
    except OSError:
        return [], {}, 'Process list unavailable'


def _measure(fetch, status):
    sample = not status['personal_login']
    readings = Samples()
    if sample:
        readings.preview()
        rows, note = console_monitor.sample_processes(), ''
        heat, exits, failures = 48, 0, 0
    else:
        readings.system(None)
        _, previous, first_note = _processes({})
        time.sleep(.2)
        readings.system(None)
        rows, _, note = _processes(previous)
        note = note or first_note
        heat = temperature()
        exits, failures = _log_counts()
    try:
        power = fetch(['power'])
    except _ERRORS:
        power = {}
    if sample and power.get('available') is False:
        # Preview has no power service. Sample readings never expose a repair.
        power = dict(profile='balanced', powerWatts=11.8)
    profile = power.get('profile')
    if profile not in console_services.POWER_PROFILES:
        profile = None
    watts = power.get('powerWatts')
    snapshot = dict(sample=sample, utc=datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M:%S'),
                    cpu=readings.series['CPU'][-1], heat=heat, memory=readings.series['Memory'][-1],
                    watts=round(watts, 1) if type(watts) in (int, float) and 0 < watts < 10000 else None,
                    profile=profile, jobs=status.get('job_count'), exits=exits, failures=failures)
    candidates = sorted((p for p in rows if p.cpu is not None and p.cpu > 0), key=lambda p: -p.cpu)
    snapshot['busy'] = round(candidates[0].cpu, 1) if candidates else None
    can_balance = bool(profile == 'performance' and power.get('profileEditable')
                       and 'balanced' in (power.get('profiles') or ()))
    _status(fetch, sample)
    return snapshot, candidates[:3], note, can_balance


def _advice(readings, balance):
    if readings['profile'] == 'performance':
        yield 'Performance mode can increase power use. ' + (
            'Review a change to Balanced.' if balance else 'Check the available modes in Power settings.')
    if (readings['cpu'] or 0) >= 70:
        yield 'CPU use is high in this sample. Check /status → Processes and compare after busy tasks finish.'
    elif (readings['busy'] or 0) >= 90:
        yield 'One of your processes is using most of a core or more. Check /status → Processes.'
    if readings['heat'] is None:
        yield 'No supported CPU sensor reported a temperature.'
    if readings['exits'] or readings['failures']:
        yield 'The shell log records failures. Check /recover report for details.'
    if readings['cpu'] is None or readings['cpu'] < 70:
        yield 'One reading can miss short bursts. Compare an idle snapshot with one taken during the problem.'


def _value(v, unit):
    if v is None:
        return '—'
    return (v.capitalize() if isinstance(v, str) else str(v)) + unit


def _summary(data, before=None):
    yield ('Sample' if data['sample'] else 'Measured') + ' · ' + data['utc'] + ' UTC'
    if before:
        yield 'Compared with ' + before['utc'] + ' UTC    ·    Before → After'
    for field, label, unit in _METRICS:
        value = _value(data[field], unit)
        if before:
            old, new = before[field], data[field]
            value = _value(old, unit) + ' → ' + value
            if old is not None and new is not None and field != 'profile' and old != new:
                value += f'  ({new-old:+.1f}{" pp" if unit == "%" else unit})'
        yield f'{label:<23}{value}'
    yield 'Process CPU uses 100% per core. Log counts cover the last 128 KiB. A dash means unavailable.'


def diagnose(fetch):
    try:
        data, _, _, balance = _measure(fetch, _status(fetch))
    except _ERRORS:
        return dict(lines=[_BLOCKED], steps=[])
    lines = [*_summary(data), *_advice(data, balance), 'Open /health to see busy processes or compare readings.']
    return dict(lines=lines, **(_BALANCE if balance else dict(steps=[])))


def _directory(create=False):
    root = Path(os.getenv('XDG_STATE_HOME') or Path.home()/'.local/state')
    return storage.private_directory(root/'lumenstep'/'health', 'snapshot', create=create, nonblocking=True)


def _names(fd):
    return storage.names(fd, _NAME.fullmatch, _LIMIT, 'snapshot')


def names():
    with _directory() as fd:
        return _names(fd)


def _check_name(name):
    if not _NAME.fullmatch(name):
        raise ValueError('Use up to 32 letters, numbers, dashes or underscores. Start with a letter or number.')


def _load(fd, name):
    _check_name(name)
    raw, info = storage.read(fd, name, 'snapshot', 1024)
    if raw is None:
        raise ValueError('Snapshot unavailable. Try /health list.')
    try:
        d = json.loads(raw)
        if (len(raw) <= 1024 and isinstance(d, dict) and set(d) == {'utc', 'sample', *(k for k, _, _ in _METRICS)}
                and type(d['sample']) is bool and re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}', d['utc'])
                and d['profile'] in (None, *console_services.POWER_PROFILES)
                and all(v is None or type(v) in (int, float) and 0 <= v <= 100000
                        for k, v in d.items() if k not in ('utc', 'sample', 'profile'))):
            return d, (info.st_dev, info.st_ino, info.st_ctime_ns, raw)
    except (TypeError, ValueError, RecursionError):
        pass
    raise ValueError('Damaged health snapshot.')


def _save(name, data):
    raw = json.dumps(data).encode()
    with _directory(create=True) as fd:
        if len(_names(fd)) >= _LIMIT:
            raise ValueError('Remove an old snapshot first with /health remove NAME.')
        try:
            storage.publish(fd, name, raw)
        except FileExistsError:
            raise ValueError('Choose a new snapshot name.') from None
    return f'Saved snapshot {name}.'


def _prepare(args, fetch):
    status = _status(fetch)
    sample = not status['personal_login']
    if args == ['list']:
        saved = names()
        return dict(snapshots=saved, lines=saved or ['No snapshots. Try /health save Morning.'])
    if len(args) == 2 and args[0] == 'remove':
        name = args[1]
        with _directory() as fd:
            data, identity = _load(fd, name)
        if data['sample'] != sample:
            raise ValueError('Open the same kind of desktop to review this snapshot.')

        def remove():
            with _directory() as fd:
                if _load(fd, name)[1] != identity:
                    raise ValueError('Snapshot changed. Review it again.')
                os.unlink(name + '.json', dir_fd=fd)
            return f'Removed snapshot {name}.'

        return dict(lines=[f'Remove snapshot {name}?', *_summary(data)], snapshot=data, apply=remove)
    before = None
    if args[:1] == ['compare'] and len(args) in (2, 3):
        with _directory() as fd:
            before = _load(fd, args[1])[0]
            if len(args) == 3:
                after = _load(fd, args[2])[0]
        if before['sample'] != sample or len(args) == 3 and after['sample'] != sample:
            raise ValueError('Compare readings from the same kind of desktop.')
        if len(args) == 3:
            return dict(lines=list(_summary(after, before)), before=before, snapshot=after)
    elif args[:1] == ['save'] and len(args) == 2:
        _check_name(args[1])
        if args[1] in names():
            raise ValueError('Choose a new snapshot name.')
    elif args[:1] == ['export'] and len(args) == 2:
        dest = args[1]
        if (not dest.isprintable() or '://' in dest or dest.startswith(('file:', '//'))
                or dest.startswith('~') and not dest.startswith('~/') or not dest.endswith('.txt')):
            raise ValueError('Choose a new local .txt file.')
        path = Path(dest).expanduser().absolute()
        if not str(path).isprintable():
            raise ValueError('Choose a folder with a printable name.')
    elif args:
        raise ValueError('Use /health, list, save NAME, compare NAME [NEW], remove NAME or export FILE.txt.')

    data, rows, note, balance = _measure(fetch, status)
    lines = list(_summary(data, before))
    result = dict(lines=lines, snapshot=data)
    if args[:1] == ['save']:
        result.update(lines=[f'Save snapshot {args[1]}?', *lines], apply=lambda: _save(args[1], data))
    elif args[:1] == ['export']:
        report = ['LumenStep system health', *lines]
        publish = storage.prepare_export(path, ('\n'.join(report) + '\n').encode())

        def export():
            publish()
            return f'Exported to {path}.'

        result.update(lines=[f'Export these readings to {path}?', '', *report], apply=export)
    else:
        if before:
            result['before'] = before
        result.update(processes=rows, note=note, balance=balance)
        lines.extend(_advice(data, balance))
    return result


def handle(args):
    result = _prepare(args, console_cli.execute)
    for key in ('processes', 'note', 'balance'):
        result.pop(key, None)
    if result.pop('apply', None):
        result['preview'] = True
        result['lines'].append('Preview only. Review this change in Lumen.')
    return result


class Health:
    """Keep one observation still for reading. Recheck privacy while the panel is open."""
    def __init__(self, view, args):
        self._open(args)

    def _open(self, args):
        data = _prepare(args, console_cli.execute)
        self.data, self.args = data, args
        self.sample = data.get('snapshot', {}).get('sample')
        self.index = self.scroll = 0
        self.page = 1
        self.can_confirm = False
        self.cells = {}
        self.buttons = {}
        self.next_tick = time.monotonic() + 1

    def close(self):
        self.data = {}
        self.next_tick = None

    def refresh(self):
        try:
            _status(console_cli.execute, self.sample)
        except _ERRORS:
            self.close()
            self.data = dict(lines=[_BLOCKED])
            self.args = []
            self.scroll = 0
            return
        self.next_tick = time.monotonic() + 1

    def collection(self):
        if 'snapshots' in self.data and 'apply' not in self.data:
            rows = [Item(name, name) for name in self.data['snapshots']]
            return Collection('Health snapshots', rows, self.index,
                              lambda i: [('Compare', '\n'), ('Review removal', 'd'), ('New reading', 'r')], 'selrd')

    def key(self, view, key):
        if key in ('\x1b', '\x03', '\x04'):
            return 'back'
        if self.next_tick is None:
            return
        saved = self.data.get('snapshots')
        if key == curses.KEY_MOUSE:
            _, x, y, _, button = curses.getmouse()
            if button & curses.BUTTON1_CLICKED and (y, x) in self.buttons:
                return self.key(view, self.buttons[y, x])
            if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED) and y in self.cells:
                self.index = self.cells[y]
                if button & curses.BUTTON1_DOUBLE_CLICKED:
                    return self.key(view, '\n')
            if button & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if button & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_NPAGE, curses.KEY_PPAGE):
            step = self.page if key in (curses.KEY_PPAGE, curses.KEY_NPAGE) else 1
            delta = step if key in (curses.KEY_DOWN, curses.KEY_NPAGE) else -step
            if saved:
                self.index = min(len(saved)-1, max(0, self.index+delta))
            else:
                self.scroll = max(0, self.scroll+delta)
            return
        if 'apply' in self.data:
            if key == 'y' and self.can_confirm:
                _status(console_cli.execute, self.sample)
                result = self.data['apply']()
                self.data = dict(lines=[result])
                self.scroll = 0
            return
        if key == 's':
            return 'draft', '/health save '
        if key == 'e':
            return 'draft', '/health export '
        if key == 'l':
            self._open(['list'])
        elif key == 'r':
            self._open([])
        elif saved and key in ('\n', '\r', curses.KEY_ENTER, 'd'):
            self._open(['remove' if key == 'd' else 'compare', saved[self.index]])
        elif key == 'a' and 'snapshot' in self.data:
            _status(console_cli.execute, self.sample)
            return 'chat', '\n'.join(['What might explain these readings? Suggest checks only.',
                                      *_summary(self.data['snapshot'], self.data.get('before'))])
        elif key == 'b' and self.data.get('balance'):
            _status(console_cli.execute, self.sample)
            if console_cli.execute(['power']).get('profile') != 'performance':
                raise ValueError('Power mode changed. Take a fresh reading.')
            view.propose(_BALANCE['steps'], source='System health')
            view.planner.verify = lambda: console_diagnose.verify(_BALANCE, console_cli.execute)
            return 'back'

    def _panel(self, view, put, h, w):
        # Keep measured readings separate from interpretation and ephemeral names.
        palette = view.palette
        data = self.data['snapshot']
        put(2, 2, self.data['lines'][0], 'muted')
        mid = w//2
        for row in range(4, 17):
            put(row, mid, '│', 'rule')
        put(4, 2, 'READINGS', 'accent')
        for i, (field, label, unit) in enumerate(_METRICS):
            y = 6 + i + (i >= 4) + (i >= 7)
            value = data[field]
            put(y, 2, label, 'text')
            put(y, mid-13, _value(value, unit), 'title' if value is not None else 'muted')
        x = mid+3
        cols = w-x-2
        put(4, x, 'YOUR BUSIEST PROCESSES', 'accent')
        for i, proc in enumerate(self.data['processes']):
            y = 6+i*2
            put(y, x, clip(proc.name, cols-11), 'text')
            put(y, x+cols-10, f'{proc.cpu:9.1f}%', 'title')
            used = min(cols, round(cols*proc.cpu/100))
            for j in range(cols):
                put(y+1, x+j, '━' if j < used else '─', palette.ink(j/cols) if j < used else 'rule')
        if not self.data['processes']:
            put(6, x, 'No activity measured', 'muted')
        put(13, x, '100% = one CPU core', 'muted')
        put(14, x, self.data['note'], 'muted')
        put(17, 2, 'Session log · last 128 KiB     A dash means unavailable.', 'muted')
        put(19, 2, 'WHAT TO CHECK', 'accent')
        return [row for line in _advice(data, self.data['balance']) for row in wrap(line, w-4)]

    def draw(self, view, put, h, w, age=None):
        self.cells.clear()
        self.buttons.clear()
        palette = view.palette
        reviewing = 'apply' in self.data
        saved = self.data.get('snapshots')
        title = 'System health'
        if reviewing:
            title += '   /   Review'
        elif saved is not None:
            title += '   /   Snapshots'
        elif 'before' in self.data:
            title += '   /   ' + self.args[1] + ' → ' + (self.args[2] if len(self.args) == 3 else 'Now')
        put(0, 2, 'lumen   /   ' + title if w >= 30 else title, 'title')
        if w >= 30:
            for i, ch in enumerate('lumen'):
                put(0, i+2, ch, palette.ink(i/4))
        put(1, 1, '─'*(w-3), 'rule')
        first = 2
        if 'processes' in self.data and 'before' not in self.data and w >= 82 and h >= 28:
            rows = self._panel(view, put, h, w)
            first = 21
        else:
            lines = self.data['lines'].copy()
            if 'processes' in self.data:
                lines.append('Your busiest processes · 100% = one CPU core')
                lines.extend(f'{p.name}   {p.cpu:.1f}%' for p in self.data['processes'])
                if self.data['note']:
                    lines.append(self.data['note'])
            rows = [row for line in lines for row in wrap(line, w-4, preserve=reviewing)]
        self.page = h-first-3
        if saved:
            self.scroll = max(self.index-self.page+1, min(self.index, self.scroll))
            rows = saved
        self.scroll = min(self.scroll, max(0, len(rows)-self.page))
        for i, line in enumerate(rows[self.scroll:self.scroll+self.page], self.scroll):
            y = first+i-self.scroll
            if saved:
                self.cells[y] = i
                active = i == self.index
                put(y, 2, ('› ' if active else '  ')+line, palette.selection(0) if active else 'text')
            else:
                put(y, 2, line, 'accent' if i == 0 and first == 2 else 'text')
        self.can_confirm = reviewing and self.scroll+self.page >= len(rows)
        if reviewing:
            hint = 'y Confirm  Esc Cancel' if self.can_confirm else 'PgDn Review   Esc'
            extra = 'No process names or log text'
        elif self.next_tick is None:
            hint, extra = 'Esc Back', ''
        elif saved:
            hint, extra = 'Enter Compare   d Remove   Esc Back', '↑↓ Move   → Actions   / Filter   r New reading'
        else:
            hint, extra = 'r Refresh   l List   Esc Back', 's Save   e Export'
            if 'snapshot' in self.data:
                extra += '   a Ask AI'
            if self.data.get('balance'):
                extra += '   b Review Balanced'
        if w < 40:
            if reviewing:
                extra = 'No log text'
            elif saved:
                extra, hint = '↑↓ Select   d Remove', 'Enter Compare   Esc'
            elif self.next_tick is not None:
                extra, hint = 's Save  e File', 'r Read  l List  Esc'
                if 'snapshot' in self.data:
                    extra += '  a AI'
        if len(rows) > self.page:
            put(h-3, 1, f'↑↓  {self.scroll+1}–{self.scroll+self.page} / {len(rows)}', 'muted')
        else:
            palette.rail(put, h-3, w, age, reviewing)
        for y, text, style in ((h-2, extra, 'accent'), (h-1, hint, 'muted')):
            text = clip(text, w-3)
            put(y, 1, text, style)
            if not reviewing:
                for match in re.finditer(r'(?:^|(?<=  ))([a-z]|Enter|Esc) [^ ]+', text):
                    key = match[1]
                    for x in range(match.start()+1, match.end()+1):
                        self.buttons[y, x] = {'Enter': '\n', 'Esc': '\x1b'}.get(key, key)
        view.screen.move(0, 1)
        view.screen.refresh()
