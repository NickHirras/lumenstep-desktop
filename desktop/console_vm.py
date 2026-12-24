# SPDX-License-Identifier: GPL-2.0-or-later
"""Virtual Machines in Lumen. The optional app owns all VM state and work."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import curses
import os
import subprocess
import time

import console_lists as lists
from console_rich import wrap
import vm_mcp as vm


def _target(args):
    if not args or args == ['list']:
        return None
    if len(args) == 2 and args[0] == 'show':
        return args[1]
    raise ValueError('Use /vm or /vm show ID. Choose an action with → inside Lumen.')


def _access():
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise PermissionError('Use the authorized Desktop MCP tools in agent sessions.')
    if not vm.installed():
        raise ValueError(vm.MISSING)


def _state(row):
    return 'Shut down' if row['state'] == 'stopped' else row['state'].capitalize()


def _summary(row, duplicate):
    label = _state(row)
    if duplicate:
        label += ' · ' + row['id'][:8]
    if row['state'] == 'unavailable':
        return label
    network = 'Network on' if row['network'] == 'nat' else 'Offline'
    return f'{label} · {vm.memory(row)} · {network}'


def _details(row):
    if row['state'] == 'unavailable':
        return [row['name'], row['id'], 'Unavailable. Check the Virtual Machines app.']
    processors = '1 CPU' if row['cpus'] == 1 else f"{row['cpus']} CPUs"
    network = 'Network on (NAT)' if row['network'] == 'nat' else 'Network off'
    return [row['name'], _state(row), f"{vm.memory(row)} memory · {processors} · {row['disk']} GiB disk",
            f"{network} · {row['firmware'].upper()}", "ID " + row['id']]


def handle(args):
    _access()
    ident = _target(args)
    if ident is not None:
        row = vm.show(ident)
        return dict(machine=row, lines=_details(row))
    rows = vm.machines()
    lines = [f"{r['id']}   {r['state']:<11} {r['name']}" for r in rows]
    return dict(machines=rows, lines=lines or ['Add a machine in Virtual Machines.'])


def _perform(action, row):
    _access()
    if action == 'open':
        argv = [vm.GUI] + (['--show', row['id']] if row else [])
        subprocess.Popen(argv, start_new_session=True, stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return 'Opened Virtual Machines.'
    if vm.show(row['id']).get('revision') != row['revision']:
        raise ValueError(vm.CHANGED)
    updated = vm.control(action, row['id'], row['revision'])
    if action == 'shutdown' and updated['state'] == 'running':
        return 'Shutdown requested. The guest may need your help to finish.'
    return f"{updated['name']} · {_state(updated)}"


class Machines:
    tab_title = 'Virtual Machines'

    def __init__(self, view, args):
        _access()
        self.detail = _target(args)
        self.view = view
        self.browser = self.review = self.job = None
        self.rows = {}
        self.notice = ''
        self.confirmable = self.working = False
        self.worker = ThreadPoolExecutor(max_workers=1)
        self.refresh()

    def close(self):
        self.worker.shutdown(wait=False)

    def collection(self):
        # The browser here owns filtering and the root list as well as its
        # action menu. Its Enter action stays inside this live panel.
        return None

    def _private(self):
        if self.view.check_sharing or os.getenv('LUMEN_DESKTOP') or os.getenv('LUMEN_INSTALLED'):
            return self.view.private_desktop()
        return True

    def _update(self, rows):
        self.rows = {row['id']: row for row in rows}
        counts = Counter(r['name'].casefold() for r in rows)
        items = [lists.Item(r['id'], r['name'], _summary(r, counts[r['name'].casefold()] > 1),
                            f"{r['id']} {r['state']}") for r in rows]

        def actions(i):
            row = rows[i]
            options = [('Details', 'details')]
            options.extend((vm.LABELS[action] + '…', (action, row['revision'])) for action in vm.ACTIONS[row['state']])
            options.append(('Show in app', 'open'))
            return options

        spec = lists.Collection(self.tab_title, items, 0, actions)
        if self.browser is None:
            self.browser = lists.Browser(spec, root=True)
            if self.detail in self.rows:
                self.browser.move(self.browser.positions[self.detail])
        else:
            self.browser.update(spec)
        if self.detail is not None and self.detail not in self.rows:
            self.detail = None
            self.notice = 'That virtual machine is no longer in the library.'
        if self.review:
            _, row = self.review
            if self.rows.get(row['id']) != row:
                self.review = None
                self.notice = vm.CHANGED

    def refresh(self):
        self.next_tick = time.monotonic() + .08
        if self.job is None:
            self.job = self.worker.submit(vm.machines)
            return
        if not self.job.done():
            return
        job, self.job = self.job, None
        self.next_tick = time.monotonic() + 2
        try:
            result = job.result()
            if not self._private():
                raise PermissionError('Hidden. Check screen sharing and desktop access.')
            if self.working:
                self.notice = result
                self.next_tick = time.monotonic()
            else:
                self._update(result)
        except (OSError, RuntimeError, ValueError) as error:
            self.review = self.detail = self.browser = None
            self.rows = {}
            self.notice = str(error)
        finally:
            self.working = False

    def _start(self, action, row):
        self.review = self.detail = None
        if not self._private():
            raise PermissionError('Check screen sharing and desktop access.')
        self.job = self.worker.submit(_perform, action, row)
        self.working = True
        self.next_tick = time.monotonic() + .08

    def paste(self, text):
        if self.browser and not (self.review or self.detail or self.working or self.notice or self.browser.stack):
            self.browser.filter(self.browser.query + text)

    def key(self, view, key):
        if self.notice:
            if key in (*lists.BACK, *lists.ENTER):
                self.notice = ''
                if not self.browser:
                    self.next_tick = time.monotonic()
                    if key in lists.BACK:
                        return 'back'
            return
        if self.working or not self.browser:
            if key in lists.BACK:
                return 'back'
            return
        if self.review:
            if key in lists.BACK:
                self.review = None
            elif key == 'y' and self.confirmable:
                self._start(*self.review)
            return
        if self.detail:
            if key in lists.BACK:
                self.detail = None
            elif key == curses.KEY_RIGHT:
                self.detail = None
                self.browser.key(key)
            elif key in lists.ENTER:
                self._start('open', self.rows[self.detail])
            return
        if not self.rows and key in lists.ENTER:
            self._start('open', None)
            return
        result = self.browser.key(key)
        if result == 'back':
            return 'back'
        if not result:
            return
        row = self.rows[self.browser.selected]
        self.browser.stack.clear()
        self.browser.cells.clear()
        if result == 'details':
            self.detail = row['id']
        elif result == 'open':
            self._start('open', row)
        else:
            action, revision = result
            if row['revision'] != revision:
                raise ValueError(vm.CHANGED)
            self.confirmable = False
            self.review = (action, row)

    def draw(self, view, put, h, w, age):
        self.confirmable = False
        hint = 'Esc Back'
        if self.notice:
            lines = [self.notice]
        elif self.working:
            lines = ['Sending request…']
        elif self.review:
            action, row = self.review
            title, effect = vm.review(action, row)
            lines = [title, effect, 'ID ' + row['id']]
            hint = f'y {vm.LABELS[action]}   Esc Cancel'
        elif self.detail in self.rows:
            lines = _details(self.rows[self.detail])
            hint = 'Enter Open  → Actions  Esc Back'
        elif self.rows:
            return self.browser.draw(view, put, h, w, age)
        elif self.browser:
            lines = ['No virtual machines yet.', 'Open the app to choose an ISO or disk image.']
            hint = 'Enter Open   Esc Back'
        else:
            lines = ['Reading library…']
        put(0, 2, self.tab_title, 'title')
        view.palette.rail(put, 1, w, age)
        parts = [text for line in lines for text in wrap(line, w-4)]
        if len(parts) > h-5:
            parts = list(wrap('Enlarge to see the full details.', w-4))
            hint = 'Esc Back'
        else:
            self.confirmable = bool(self.review)
        for i, line in enumerate(parts):
            put(i+2, 2, line, 'accent' if i == 0 else 'text')
        view.palette.rail(put, h-3, w, age)
        if w < 36 and self.detail:
            hint = 'Enter Open  → Actions'
        if w < 30 and self.review and self.confirmable:
            hint = 'y Confirm  Esc Cancel'
        put(h-2, 1, hint, 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()
