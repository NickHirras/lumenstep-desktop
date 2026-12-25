# SPDX-License-Identifier: GPL-2.0-or-later
"""A frozen, local investigation. Only the planner can act on a finding."""
import curses
import re
import time

import console_diagnose as diagnose
import console_monitor as monitor
import console_services as services
import console_troubleshoot_topics as topics
from console_rich import clip, width, wrap

_ERRORS = (OSError, RuntimeError, ValueError)
_HIDDEN = 'Check the desktop connection, unlock the session and stop screen sharing. Then refresh.'
_CHECKS = {'network': topics.network, 'bluetooth': topics.bluetooth, 'storage': topics.storage,
           'performance': topics.performance, 'displays': topics.displays, 'updates': topics.updates}
TOPICS = ('audio', *_CHECKS)
_TITLES = {'memory': 'Memory use', 'power': 'Battery drain', **{k: k.capitalize() for k in TOPICS}}


def guided(question):
    text = question.strip().casefold()
    topic = diagnose.topic_for(text)
    return topic == 'memory' or (topic == 'power' and bool(re.search(r'\bdrain', text))
                                 and not re.search(r'\b(?:sleep|asleep|awake)', text))


def _audio(data, fetch):
    report = diagnose.audio('audio', data, fetch, doctor=True)
    outputs = data.get('outputs', [])
    current = diagnose.default_device(outputs) if not data.get('outputs_error') else None
    available = sum(bool(d.get('available')) for d in outputs)
    count = '1 available audio output' if available == 1 else f'{available} available audio outputs'
    facts = [count] if not data.get('outputs_error') else ['Output status unreliable']
    if current:
        report['default_target'] = current['target']
        facts.append(f"Default output · {'muted' if current['mute'] else 'unmuted'} · {current['volume']}%")
    if report['steps']:
        facts.append({'use': 'An alternative headphone output is available.',
                      'connect': 'One paired Bluetooth headset is disconnected.',
                      'volume': 'Output volume is zero.', 'unmute': 'Playback is muted.'}[report['steps'][0][1]])
    details = [facts[0]]
    # State only what the service can establish. An available sink doesn't
    # establish that an application is playing or that anyone can hear it.
    if current:
        report['lines'].insert(0, '✓ Sound & Media reports ' + count)
        if report['steps']:
            report['lines'][1] = '! ' + report['lines'][1]
    for field, title in (('outputs', 'Output'), ('inputs', 'Input')):
        if data.get(field + '_error'):
            details.append(f'{title} status unavailable')
            continue
        for row in data.get(field, []):
            label = diagnose.device_level(row) if row.get('available') else row['label'] + ' · Unavailable'
            details.append(f"{title} · {label}" + (' · Default' if row.get('selected') else ''))
    if report.get('fix'):
        details.append('Proposed change · ' + report['fix'])
    details.append('Check playback with Test speakers in Sound & Media.')
    return report, facts, details


def _battery(fetch, personal):
    if not personal:
        # Use only the existing health demo. It has no real battery or repair.
        sample = fetch(['health']).get('snapshot', {})
        if not sample.get('sample'):
            raise ValueError(_HIDDEN)
        facts = []
        if sample.get('watts') is not None:
            facts.append(f"Sample battery rate · {sample['watts']} W")
        if sample.get('profile') in services.POWER_PROFILES:
            facts.append('Power mode · ' + sample['profile'].capitalize())
        if sample.get('cpu') is not None:
            facts.append(f"CPU use · {sample['cpu']}%")
        lines = [*facts, 'Live battery checks need a personal login.',
                 'Compare /health readings at rest and during a busy task to investigate changes in power use.']
        return dict(lines=lines, steps=[]), facts, ['These are example readings from /health.']
    data = fetch(['power'])
    report = diagnose.power('battery drain', data)
    facts = []
    if data.get('available') and data.get('hasBattery'):
        facts.append('Discharging' if data.get('discharging') else 'No discharge reported')
        if watts := services.power_watts(data):
            facts.append('Battery rate · ' + watts)
        if data.get('profile') in services.POWER_PROFILES:
            facts.append('Power mode · ' + data['profile'].capitalize())
        for field, label in (('capacity', 'Charge'), ('brightness', 'Display brightness'),
                             ('healthPercent', 'Battery health')):
            if type(data.get(field)) in (float, int):
                facts.append(f'{label} · {data[field]}%')
        if data.get('effectiveKeepAwake'):
            facts.append('Keep Awake is active')
    if not facts:
        facts.append('No battery reported' if data.get('available') else 'Power service unavailable')
    details = list(data['lines']) if data.get('available') else facts.copy()
    if services.power_watts(data):
        details.append('Battery rate is an instantaneous reading. Compare again after busy tasks finish.')
    return report, facts, details


class Troubleshoot:
    def __init__(self, view, question, fetch):
        self.fetch = fetch
        text = question.strip().casefold()
        self.topic = text if text in TOPICS else diagnose.topic_for(text)
        self.tab_title = _TITLES[self.topic]
        self._open()

    def _open(self):
        self.close()
        self.note = ''
        self.inspect = False
        self.scroll = 0
        self.page = 1
        self.buttons = {}
        try:
            self.personal = diagnose.personal_login(self._read)
        except _ERRORS:
            self.note = _HIDDEN
            return
        try:
            if self.topic == 'memory':
                self.report, rows = diagnose.memory(self.personal)
                self.process_rows = tuple(rows)
                self.facts = self.report['lines'][:-1]
                self.processes = [f'{monitor.size(p.memory):>10}   {p.name}' for p in rows]
                self.details = [f'PID {p.identity[0]} · {p.name} · {monitor.size(p.memory)}' for p in rows]
                self.details.extend(['Resident memory includes shared pages. Adding these sizes can count pages twice.',
                                     'The system percentage uses total memory minus available memory.'])
            elif self.topic == 'power':
                self.report, self.facts, self.details = _battery(self._read, self.personal)
            elif self.topic == 'audio':
                self.report, self.facts, self.details = _audio(self._read(['audio']), self._read)
            else:
                self.report, self.facts, self.details = _CHECKS[self.topic](self._read, self.personal)
                self.report['topic'] = self.topic
            self.refresh()
        except (*_ERRORS, KeyError, TypeError):
            self.close()
            self.note = f'{self.tab_title} reading unavailable. Check the desktop connection and refresh.'

    def _read(self, argv):
        result = self.fetch(argv)
        if not isinstance(result, dict) or any(result.get(k) for k in (
                'locked', 'sharing', 'redacted', 'offline', 'unavailable', 'error')):
            raise ValueError(_HIDDEN)
        return result

    def close(self):
        self.process_rows = ()
        self.next_tick = None
        self.report = {}
        self.processes, self.facts, self.details = [], [], []

    def refresh(self):
        # Refresh only the privacy boundary. Keep measurements still until r.
        if not self.report:
            return
        try:
            if diagnose.personal_login(self._read) == self.personal:
                self.next_tick = time.monotonic() + 1
                return
        except _ERRORS:
            pass
        self.close()
        self.note = _HIDDEN

    def collection(self):
        # This is a scrolling detail view. No row may dispatch an action.
        return None

    def _review(self, view):
        old, personal = self.report, self.personal
        # Navigation drafts are fixed commands. Recheck privacy without
        # scanning folders or reading package indexes a second time.
        if old.get('draft') and old['draft'] != '/network wifi on':
            self.refresh()
            if self.report:
                return 'draft', old['draft']
            return
        self._open()
        if not self.report:
            return
        if personal != self.personal or any(self.report.get(k) != old.get(k)
                                            for k in ('steps', 'target', 'default_target', 'before', 'fix', 'draft')):
            self.note = 'The reading changed. Check it before continuing.'
            return
        if old.get('draft'):
            return 'draft', old['draft']
        view.propose(old['steps'], source='Local diagnosis')
        fetch = self._read

        def verify():
            try:
                if diagnose.personal_login(fetch) == personal:
                    result = diagnose.verify(old, fetch)
                    if diagnose.personal_login(fetch) == personal:
                        return result
            except _ERRORS:
                pass
            return dict(verified=False, lines=[_HIDDEN])

        view.planner.private = True
        view.planner.verify = verify
        return 'back'

    def key(self, view, key):
        if key == curses.KEY_MOUSE:
            _, x, y, _, button = curses.getmouse()
            if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                key = self.buttons.get((y, x))
            elif button & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if button & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in ('\x1b', '\x03', '\x04', curses.KEY_LEFT):
            if self.inspect:
                self.inspect = False
                self.scroll = 0
                return
            return 'back'
        if key == 'r':
            self._open()
        elif key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_PPAGE, curses.KEY_NPAGE):
            step = self.page if key in (curses.KEY_PPAGE, curses.KEY_NPAGE) else 1
            self.scroll = max(0, self.scroll + (step if key in (curses.KEY_DOWN, curses.KEY_NPAGE) else -step))
        elif self.report:
            if key in ('i', curses.KEY_RIGHT):
                self.inspect = not self.inspect
                self.scroll = 0
            elif key in ('\n', '\r', curses.KEY_ENTER) and (self.report['steps'] or self.report.get('draft')):
                return self._review(view)
            elif key == 'a':
                self.refresh()
                if self.report:
                    title = _TITLES[self.topic]
                    source = 'Local' if self.personal else 'Sample'
                    return 'chat', '\n'.join([f'{source} diagnosis · {title}. Suggest checks only.', *self.facts])

    def _rows(self):
        if self.note:
            yield 'warning', self.note
        if not self.report:
            return
        if self.inspect:
            yield 'accent', 'Evidence'
            for line in self.details:
                yield 'text', line
            yield 'accent', 'Ask Assistant · unsent draft'
            yield 'muted', 'Only these findings go into the draft.'
            for line in self.facts:
                yield 'text', line
            return
        yield 'accent', 'Findings'
        lines = self.report['lines']
        if self.processes:
            lines = lines[:-1]
        elif self.report['steps'] and lines[-1].startswith('Review '):
            lines = lines[:-1]
        for line in lines:
            yield ('good' if line.startswith('✓ ') else 'warning' if line.startswith('! ') else 'text'), line
        if self.processes:
            yield 'accent', 'Your largest processes · resident memory'
            for line in self.processes:
                yield 'title', line
            yield 'muted', 'Shared pages can appear in more than one process.'
            yield 'muted', self.report['lines'][-1]
        if self.report['steps']:
            yield 'accent', 'Suggested fix'
            yield 'title', self.report['fix']
            yield 'muted', 'Review the step before confirming. Nothing has changed.'
        elif draft := self.report.get('draft'):
            yield 'accent', 'Next step'
            yield 'title', draft
            yield 'muted', 'Return puts this command in the prompt for review.'

    def draw(self, view, put, h, w, age=None):
        self.buttons.clear()
        title = _TITLES[self.topic] + (' · Inspect' if self.inspect else '')
        if self.report and not self.personal:
            title = 'Sample · ' + title
        if w >= 48:
            title = 'lumen   /   ' + title
        put(0, 2, clip(title, w-4), 'title')
        if w >= 48:
            for i, ch in enumerate('lumen'):
                put(0, i+2, ch, view.palette.ink(i/4))
        put(1, 1, '─'*(w-3), 'rule')
        rows = []
        for style, line in self._rows():
            if style == 'accent' and rows:
                rows.append(('text', ''))
            rows.extend((style, part) for part in wrap(line, w-6))
        self.page = h-5
        self.scroll = min(self.scroll, max(0, len(rows)-self.page))
        for y, (style, line) in enumerate(rows[self.scroll:self.scroll+self.page], 2):
            put(y, 2 if style == 'accent' else 4, line, style)
        if len(rows) > self.page:
            put(h-3, 1, f'↑↓  {self.scroll+1}–{self.scroll+self.page} / {len(rows)}', 'muted')
        else:
            view.palette.rail(put, h-3, w, age, False)
        buttons = []
        if self.report.get('steps'):
            buttons.append(('\n', 'Enter Review fix' if w >= 52 else 'Enter Plan'))
        elif self.report.get('draft'):
            buttons.append(('\n', 'Enter Draft'))
        if self.report:
            buttons.append(('i', 'i Summary' if self.inspect else 'i Inspect'))
        extra = [('r', 'r Refresh' if w >= 39 else 'r Read'), ('\x1b', 'Esc Back' if w >= 39 else 'Esc')]
        if self.report:
            ask = ('a', 'a Ask Assistant' if w >= 39 else 'a Ask')
            (buttons if w >= 52 else extra).append(ask)
        for y, actions, style in ((h-2, buttons, 'accent'), (h-1, extra, 'muted')):
            x = 1
            for key, label in actions:
                put(y, x, label, style)
                for col in range(x, x+width(label)):
                    self.buttons[y, col] = key
                x += width(label) + 2
        view.screen.move(0, 1)
        view.screen.refresh()
