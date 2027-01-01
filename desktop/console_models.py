# SPDX-License-Identifier: GPL-2.0-or-later
"""One private terminal dashboard for /models and /ai."""
import curses
import os
import time

import console_cli
import console_lists as lists
from console_rich import clip, wrap

_ERRORS = (OSError, RuntimeError, ValueError, TypeError, KeyError, AttributeError)
_CHANGED = 'Changed · select again'
_ACTIONS = {
    'load': ('Load', 'Verify and load this model on this device. No prompt is sent.'),
    'unload': ('Unload', 'Release the idle worker. The download and conversations stay on disk.'),
    'benchmark': ('Benchmark', 'Load if needed and count from 1 to 20 once on this device. '
                  'Up to 32 output tokens. No personal input or change to Optimize results.'),
    'default': ('Set local default', 'Use this model for new On This Device requests. '
                'Existing chats and explicit model choices stay unchanged.'),
    'enable': ('Turn on', 'Only On This Device can answer new console requests. '
               'Cloud and external services are blocked, even on loopback.'),
    'disable': ('Turn off', 'New console requests can use cloud and external services again. '
                'Check the destination before sending.'),
    'stop': ('Stop', 'Cancel this local job. An interrupted request can release its worker.'),
}
_SETUP = 'Open System Settings → Actions & AI to manage downloads and optimize processors.'


def _rpc(*args):
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise ValueError
    reply = console_cli.rpc(['_models', *args])
    if any(reply.get(k) for k in ('sharing', 'redacted', 'locked', 'offline', 'error', 'unavailable')):
        raise ValueError
    return reply


def _measure(worker, key):
    return f"{worker[key]:,.0f} MiB" if key in worker else 'unavailable'


def _speed(worker):
    if 'tokens_per_second' in worker:
        return f"{worker['tokens_per_second']:.1f} tokens/s"
    if 'chars_per_second' in worker:
        return f"{worker['chars_per_second']:.1f} chars/s"
    return 'Waiting for output' if worker.get('streaming') else 'Unavailable'


class Models:
    tab_title = 'Models'

    def __init__(self, view, args):
        if args:
            raise ValueError('Use /models or /ai, then select a row.')
        if view.record:
            raise ValueError('Finish recording before opening Models.')
        self.close()
        self.preferred = getattr(view, 'prefs', {}).get('preferred', [])
        self.refresh()

    def collection(self):
        # Own the browser so losing privacy also clears filters and open menus.
        return None

    def close(self):
        self.browser = self.detail = self.review = self.next_tick = None
        self.note = ''
        self.preferred = []
        self.details = {}
        self.data = {}
        self.offset, self.page = 0, 1
        self.read = False
        self.hidden = 'Check desktop access and screen sharing.'

    def _spec(self):
        data, rows = self.data, []
        self.details = {}

        def row(key, title, subtitle, *lines):
            rows.append(lists.Item(key, title, subtitle))
            self.details[key] = [title, subtitle, *lines]

        models = data['models']
        loaded = next((m for m in models if m['loaded']), None)
        worker = data['worker']
        names = list(dict.fromkeys(name for model in models for name in model['processors']))
        names = names or data.get('processors', [])
        for model in models:
            marks = [tag for tag in ('loaded', 'default') if model[tag]]
            state = ' · '.join([*marks, model['size'],
                                'text and images' if model.get('vision') else 'text only'])
            row(model['id'], model['name'], state,
                'On This Device · Chat, writing and local plans. ' +
                ('One image in each message.' if model.get('vision') else 'No images. Use OCR to attach text.'),
                'This model has no desktop tools.' if not model.get('tools', True) else
                'Local Only blocks desktop tools.' if data['only'] else
                'Check desktop tool access and folder grants in the chat review.',
                f"Context limit · {model.get('context', data['context']):,} tokens including the answer.",
                'Candidates · ' + (', '.join(model['processors']) or 'unavailable'),
                'Unload the current model first.' if loaded and not model['loaded'] else _SETUP)
        if not models:
            row('empty', 'No installed models', 'Actions & AI', _SETUP)
        if data['status']:
            row('job', 'Local job' if data['running'] else 'Last local job', data['status'],
                'View or stop an active job in Live Activities.')
        if not data['available']:
            row('runtime', 'Runtime unavailable', 'lumenstep-inference', 'Install the runtime to load models.')
        elif loaded:
            activity = 'Busy' if data['busy'] else f"Idle · unload in {worker['remaining']} s"
            row('worker', 'On This Device', worker['device'], loaded['name'], activity,
                worker.get('fallback', ''), f"Completed requests · {worker.get('requests', 0)}")
        else:
            row('worker', 'On This Device', 'Busy' if data['busy'] else 'No model loaded',
                'Use → on an installed model to load or benchmark it.')
        row('speed', 'Live speed' if worker.get('streaming') else 'Last speed', _speed(worker),
            'Current or last request on this worker. Character rates include time waiting for the first output.')
        row('ram', 'Worker memory', _measure(worker, 'ram_mib'),
            'Sum of resident memory. Shared pages can be counted more than once.')
        row('vram', 'Graphics memory', _measure(worker, 'vram_mib'), 'Reported by the graphics driver when available.')
        used = f"{worker['context']:,}" if 'context' in worker else '—'
        row('context', 'Context used', f"{used} / {data['context']:,} tokens",
            'Prompt and output for this request. A dash means the runtime has not reported usage.')
        kinds = ['CPU' if 'CPU' in names else 'CPU n/a', 'GPU' if any('Vulkan' in n for n in names) else 'GPU n/a',
                 'NPU' if any('NPU' in n for n in names) else 'NPU n/a']
        row('processors', 'Candidates', ' · '.join(kinds), *names, 'Placement · ' + data['performance'],
            'These are runtime candidates. Unavailable processors may need a driver, add-on or compatible model.',
            'An NPU must win Optimize before the runtime can use it.',
            'Open model details to see its candidates.')
        row('policy', 'Local Only', 'On' if data['only'] else 'Off',
            'Applies to new console requests. Existing runs and native Assistant stay unchanged.')
        provider = ' · '.join(filter(None, self.preferred))
        if data['only'] and self.preferred and self.preferred[0] != 'local':
            provider = 'Blocked · change preference'
        row('chats', 'New chats', provider or ('On This Device' if data['only'] else data['assistant']),
            'Choose a provider, model and effort under New chats in /preferences.')
        row('settings', 'Assistant default', data['assistant'], 'System Settings → Actions & AI',
            'Applies to Assistant and writing tools. External services may send data online.')

        def actions(i):
            key = rows[i].id
            choices = [('Details', 'details')]
            if key == 'chats':
                choices.insert(0, ('Preferences', 'preferences'))
            elif key in ('settings', 'empty', 'runtime'):
                choices.insert(0, ('Actions & AI', 'settings'))
            for verb, revision in data['actions'].get(key, {}).items():
                index = 0 if key in ('policy', 'job') else len(choices)
                choices.insert(index, (_ACTIONS[verb][0] + '…', (verb, revision)))
            return choices

        return lists.Collection('Models & AI', rows, 0, actions)

    def refresh(self):
        try:
            data = _rpc()
            if data.get('preview'):
                self.close()
                self.hidden = 'Preview only. Use a personal session to manage on-device models.'
                return
            self.data = data
            spec = self._spec()
            if not self.browser:
                self.browser = lists.Browser(spec, root=True)
            else:
                selected = self.browser.selected
                self.browser.update(spec)
                changed = selected and not self.browser.selected
                if self.review:
                    verb, revision = self.review
                    changed = changed or data['actions'].get(selected, {}).get(verb) != revision
                if changed:
                    self.detail = self.review = None
                    self.note = _CHANGED
            self.next_tick = time.monotonic() + (.5 if data['busy'] else 1.5)
        except _ERRORS:
            self.close()

    def paste(self, text):
        b = self.browser
        if b and not (self.detail or self.review):
            b.filter((b.stack[-1].query if b.stack else b.query) + console_cli.clean(text))

    def key(self, view, key):
        b = self.browser
        if key == '\x12':
            self.preferred = getattr(view, 'prefs', {}).get('preferred', [])
            self.refresh()
            return
        if not b:
            return 'back' if key in lists.BACK else None
        self.note = ''
        if self.detail or self.review:
            if key in lists.BACK or self.review and key == 'n':
                self.detail = self.review = None
            elif self.review and self.read and key == 'y':
                _, revision = self.review
                self.review = None
                try:
                    if not _rpc('apply', revision)['accepted']:
                        raise ValueError
                except _ERRORS:
                    self.note = 'Not confirmed · check status'
                self.refresh()
            elif self.detail and key == curses.KEY_RIGHT:
                self.detail = None
                b.key(key)
            else:
                if key == curses.KEY_MOUSE:
                    event = curses.getmouse()[-1]
                    if event & curses.BUTTON4_PRESSED:
                        key = curses.KEY_UP
                    elif event & curses.BUTTON5_PRESSED:
                        key = curses.KEY_DOWN
                moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_PPAGE: -self.page,
                         curses.KEY_NPAGE: self.page, curses.KEY_HOME: -10000, curses.KEY_END: 10000}
                self.offset = max(0, self.offset + moves.get(key, 0))
            return
        action = b.key(key)
        if action is None or action == 'back':
            return action
        b.stack.clear()
        self.offset, self.read = 0, False
        if action == 'details':
            self.detail = b.selected
        elif action == 'settings':
            return 'run', lists.Command(('settings', 'open', 'models'))
        elif action == 'preferences':
            return 'run', lists.Command(('preferences',))
        else:
            self.review = action

    def draw(self, view, put, h, w, age=None):
        b = self.browser
        if b and not (self.detail or self.review):
            if not b.stack:
                summary = 'Local Only ' + ('on' if self.data['only'] else 'off')
                if w >= 34:
                    summary = f"{len(self.data['models'])} installed · " + summary
                if w >= 70:
                    summary += '    → Model actions    Ctrl+R Refresh'
                put(3, 2, clip(self.note or summary, w-4), 'accent')
            return b.draw(view, put, h, w, age)
        view.palette.rail(put, 1, w, age, reviewing=bool(self.review))
        view.palette.rail(put, h-3, w, age, reviewing=bool(self.review))
        hint, footer = 'Ctrl+R Retry', 'Esc Back'
        title, text = 'Models & AI', [self.hidden]
        if self.review:
            verb = self.review[0]
            label, effect = _ACTIONS[verb]
            title = 'Review · ' + label
            text = [self.details[b.selected][0], effect]
            if verb in ('load', 'benchmark'):
                text.append('60 s limit. Stop in Live Activities. The worker can stay loaded until idle.')
            elif verb in ('enable', 'disable'):
                text.append('Existing runs and native Assistant stay unchanged.')
            elif verb == 'stop':
                text.insert(1, self.data['status'])
        elif self.detail:
            text = self.details[self.detail]
            hint, footer = '↑↓ Scroll   → Actions', 'Esc Back'
        put(0, 2, clip(title, w-4), 'title')
        lines = [line for part in text if part for line in wrap(part, w-4)]
        self.page = h-5
        self.offset = min(self.offset, max(0, len(lines)-self.page))
        for i, line in enumerate(lines[self.offset:self.offset+self.page]):
            put(2+i, 2, line, 'accent' if i+self.offset == 0 else 'text')
        if self.review:
            self.read = self.offset+self.page >= len(lines)
            hint = 'y Confirm   Esc Back' if self.read else '↓ More   Esc Back'
            footer = '↑↓ Scroll' if len(lines) > self.page else 'Review before applying'
        put(h-2, 1, clip(hint, w-3), 'accent')
        put(h-1, 1, clip(footer, w-3), 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()
