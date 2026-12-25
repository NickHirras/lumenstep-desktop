# SPDX-License-Identifier: GPL-2.0-or-later
"""Virtual Machines in Lumen. The optional app owns all VM state and work."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import curses
import os
import subprocess
import time

import console_lists as lists
from console_rich import clip, width, wrap
import vm_mcp as vm


def _target(args):
    if not args or args == ['list']:
        return None
    if len(args) == 2 and args[0] == 'show':
        return args[1]
    raise ValueError('Use /vm or /vm show ID. Choose an action with → inside Lumen.')


def image_args(args):
    match args:
        case ['create', path, '--name', name]:
            return path, name
        case ['create', path, name] if name.startswith('--name='):
            return path, name.removeprefix('--name=')
        case _:
            raise ValueError('Use vm create IMAGE --name NAME.')


def _access():
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise PermissionError('Use the authorized Desktop MCP tools in agent sessions.')
    if not vm.installed():
        raise ValueError(vm.MISSING)


def _check_local_image(path):
    from lumen_mcp import is_protected_credential_path
    if is_protected_credential_path(path):
        raise PermissionError('Credential files cannot be used as virtual machine images.')


def image_review(args):
    _access()
    return vm.image_operation(*image_args(args), check_source=_check_local_image)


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


def _size(size):
    for unit, factor in (('TiB', 1024**4), ('GiB', 1024**3), ('MiB', 1024**2), ('KiB', 1024)):
        if size >= factor:
            return f'{size/factor:.1f}'.removesuffix('.0') + f' {unit}'
    return f'{size} B'


def _point_details(row, point):
    created = time.strftime('%Y-%m-%d %H:%M', time.localtime(point['created']))
    label = 'Automatic restore point' if point['automatic'] else 'Restore point'
    return [point['name'], f"{label} for {row['name']}", f"{created} · {_size(point['storage_bytes'])} used",
            'ID ' + point['id']]


def _details(row):
    if row['state'] == 'unavailable':
        return [row['name'], row['id'], 'Unavailable. Check the Virtual Machines app.']
    processors = '1 CPU' if row['cpus'] == 1 else f"{row['cpus']} CPUs"
    network = 'Network on (NAT)' if row['network'] == 'nat' else 'Network off'
    capacity = row.get('disk_bytes', row['disk'] * 1024**3)
    acceleration = {'kvm': 'KVM', 'tcg': 'Software emulation'}.get(row.get('acceleration'))
    platform = ' · '.join(part for part in (network, row['firmware'].upper(), acceleration) if part)
    lines = [row['name'], _state(row), f"{vm.memory(row)} memory · {processors} · {_size(capacity)} disk capacity",
             platform]
    if 'storage_bytes' in row:
        disk = f" · {_size(row['disk_allocated_bytes'])} for the active disk" if 'disk_allocated_bytes' in row else ''
        lines.append(f"{_size(row['storage_bytes'])} used on this computer{disk}")
    if 'points' in row and 'points_bytes' in row:
        count = len(row['points'])
        label = 'restore point' if count == 1 else 'restore points'
        lines.append(f"{count} {label} · {_size(row['points_bytes'])} used")
    if 'free_bytes' in row:
        prefix = 'Low space · ' if row.get('low_space') else ''
        lines.append(f"{prefix}{_size(row['free_bytes'])} free on this computer")
    return lines + ['ID ' + row['id']]


def handle(args):
    _access()
    ident = _target(args)
    if ident is not None:
        row = vm.show(ident)
        return dict(machine=row, lines=_details(row))
    rows = vm.machines()
    lines = [f"{r['id']}   {r['state']:<11} {r['name']}" for r in rows]
    return dict(machines=rows, lines=lines or ['Add a machine in Virtual Machines.'])


def _open(row):
    _access()
    argv = [vm.GUI] + (['--show', row['id']] if row else [])
    subprocess.Popen(argv, start_new_session=True, stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return 'Opened Virtual Machines.'


def apply(operation):
    _access()
    updated = operation.apply(_check_local_image)
    caption = {'create': 'Created', 'duplicate': 'Duplicated', 'save-point': 'Restore point saved',
               'restore-point': 'Restored'}.get(operation.action, _state(updated))
    return dict(machine=updated, lines=[f"{updated['name']} · {caption}"])


def _perform(operation):
    result = apply(operation)
    if operation.action == 'shutdown' and result['machine']['state'] == 'running':
        return 'Shutdown requested. The guest may need your help to finish.'
    return result['lines'][0]


class Machines:
    tab_title = 'Virtual Machines'

    def __init__(self, view, args):
        _access()
        creating = args[:1] == ['create']
        self.detail = None if creating else _target(args)
        if creating:
            image_args(args)
        self.view = view
        self.browser = self.review = self.job = self.point = self.naming = None
        self.name = ''
        self.name_pos = 0
        self.detail_offset = 0
        self.rows = {}
        self.notice = ''
        self.progress = 'Reading library…'
        self.confirmable = self.working = False
        self.worker = ThreadPoolExecutor(max_workers=1)
        if creating:
            self._start(image_review, args, progress='Checking image…')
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
            options.extend((vm.LABELS[action] + '…', (action, row['revision'], None)) for action in vm.actions(row))
            if row.get('points'):
                points = []
                for point in row['points']:
                    binding = (row['revision'], point['id'])
                    choices = [('Details', ('point-details', *binding))]
                    if row['state'] == 'stopped':
                        choices.extend(((vm.LABELS[action] + '…', (action, *binding))
                                        for action in ('duplicate', 'restore-point')))
                    points.append((f"{point['name']} · {point['id'][:8]}", choices))
                options.append(('Restore Points', points))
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
            self.detail = self.point = None
            self.notice = 'That virtual machine is no longer in the library.'
        if self.point and not any(p['id'] == self.point for p in self.rows[self.detail].get('points', ())):
            self.point = None
            self.notice = 'That restore point is no longer available.'
        if self.review and self.review.ident:
            self._keep_revision(self.review.ident, self.review.revision)
        if self.naming:
            _, row, _ = self.naming
            self._keep_revision(row['id'], row['revision'])

    def _keep_revision(self, ident, revision):
        if self.rows.get(ident, {}).get('revision') != revision:
            self.review = self.naming = None
            self.name = ''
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
            if isinstance(result, vm.Operation):
                self.review = result
            elif self.working:
                self.notice = result
                self.next_tick = time.monotonic()
            else:
                self._update(result)
        except (OSError, RuntimeError, ValueError) as error:
            self.review = self.naming = None
            self.name = ''
            if not self.working or isinstance(error, PermissionError):
                self.detail = self.point = self.browser = None
                self.rows = {}
            self.notice = str(error)
        finally:
            self.working = False

    def _start(self, operation, arg, *, progress='Sending request…'):
        self.review = self.detail = self.point = None
        if self.job is not None:
            self.job.cancel()
        self.job = self.worker.submit(self._run_private, operation, arg)
        self.working = True
        self.progress = progress
        self.next_tick = time.monotonic() + .08

    def _run_private(self, operation, arg):
        if not self._private():
            raise PermissionError('Check screen sharing and desktop access.')
        return operation(arg)

    def paste(self, text):
        if self.naming:
            if text.isprintable():
                self._insert_name(text)
        elif self.browser and not (self.review or self.detail or self.working or self.notice or self.browser.stack):
            self.browser.filter(self.browser.query + text)

    def _insert_name(self, text):
        text = text[:80-len(self.name)]
        self.name = self.name[:self.name_pos] + text + self.name[self.name_pos:]
        self.name_pos += len(text)

    def _name_key(self, key):
        if key in ('\x1b', '\x03', '\x04'):
            self.naming = None
            self.name = ''
        elif key in lists.ENTER and vm.valid_name(self.name):
            action, row, point = self.naming
            self.review = vm.change(action, row, name=self.name, point=point)
            self.confirmable = False
            self.naming = None
            self.name = ''
        elif key == curses.KEY_LEFT:
            self.name_pos = max(0, self.name_pos-1)
        elif key == curses.KEY_RIGHT:
            self.name_pos = min(len(self.name), self.name_pos+1)
        elif key == curses.KEY_HOME:
            self.name_pos = 0
        elif key == curses.KEY_END:
            self.name_pos = len(self.name)
        elif key in (curses.KEY_BACKSPACE, '\x7f', '\b') and self.name_pos:
            self.name = self.name[:self.name_pos-1] + self.name[self.name_pos:]
            self.name_pos -= 1
        elif isinstance(key, str) and len(key) == 1 and key.isprintable():
            self._insert_name(key)

    def key(self, view, key):
        if self.notice:
            if key in (*lists.BACK, *lists.ENTER):
                self.notice = ''
                if not self.browser:
                    self.next_tick = time.monotonic()
                    if key in lists.BACK:
                        return 'back'
            return
        if self.working:
            if key in lists.BACK:
                return 'back'
            return
        if self.review:
            if key in lists.BACK:
                self.review = None
            elif key == 'y' and self.confirmable:
                progress = {
                    'create': 'Copying image…', 'duplicate': 'Duplicating machine…',
                    'save-point': 'Saving restore point…', 'restore-point': 'Restoring machine…',
                }.get(self.review.action, 'Sending request…')
                self._start(_perform, self.review, progress=progress)
            return
        if not self.browser:
            return 'back' if key in lists.BACK else None
        if self.naming:
            self._name_key(key)
            return
        if self.detail:
            if key in lists.BACK:
                self.detail = self.point = None
            elif key == curses.KEY_RIGHT:
                self.detail = self.point = None
                self.browser.key(key)
            elif key in (curses.KEY_UP, curses.KEY_DOWN):
                self.detail_offset = max(0, self.detail_offset + (1 if key == curses.KEY_DOWN else -1))
            elif key in lists.ENTER and not self.point:
                self._start(_open, self.rows[self.detail])
            return
        if not self.rows and key in lists.ENTER:
            self._start(_open, None)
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
            self.detail_offset = 0
        elif result == 'open':
            self._start(_open, row)
        else:
            action, revision, point = result
            if row['revision'] != revision:
                raise ValueError(vm.CHANGED)
            if action == 'point-details':
                self.detail, self.point = row['id'], point
                self.detail_offset = 0
            elif action in ('save-point', 'duplicate'):
                self.naming = (action, row, point)
                self.name, self.name_pos = '', 0
            else:
                self.confirmable = False
                self.review = vm.change(action, row, point=point)

    def draw(self, view, put, h, w, age):
        self.confirmable = False
        hint = 'Esc Back'
        browsing_details = False
        if self.notice:
            lines = [self.notice]
        elif self.working:
            lines = [self.progress]
        elif self.review:
            lines = self.review.review_lines()
            hint = f'y {vm.LABELS[self.review.action]}   Esc Cancel'
        elif self.naming:
            action, row, _ = self.naming
            label = 'Restore point name' if action == 'save-point' else 'New machine name'
            before = self.name[:self.name_pos]
            while before and width(before) > w-6:
                before = before[1:]
            lines = [f"{vm.LABELS[action]} · {row['name']}", label,
                     clip(before + '│' + self.name[self.name_pos:], w-4)]
            hint = 'Enter Review   Esc Cancel' if vm.valid_name(self.name) else 'Esc Cancel'
        elif self.detail in self.rows:
            browsing_details = True
            row = self.rows[self.detail]
            if self.point:
                point = next(point for point in row['points'] if point['id'] == self.point)
                lines = _point_details(row, point)
            else:
                lines = _details(row)
                hint = 'Enter Open  → Actions' if w < 36 else 'Enter Open  → Actions  Esc Back'
        elif self.rows:
            return self.browser.draw(view, put, h, w, age)
        elif self.browser:
            lines = ['No virtual machines yet.', 'Open the app to choose an ISO or disk image.']
            hint = 'Enter Open   Esc Back'
        else:
            lines = ['Reading library…']
        put(0, 2, self.tab_title, 'title')
        view.palette.rail(put, 1, w, age)
        parts = [text for line in lines for text in wrap(line, w-4, preserve=bool(self.review))]
        if browsing_details and len(parts) > h-5:
            self.detail_offset = min(self.detail_offset, len(parts) - (h-5))
            parts = parts[self.detail_offset:self.detail_offset+h-5]
            hint = '↑↓ Scroll   ← Back' if w < 38 else '↑↓ Scroll   ' + hint
        elif len(parts) > h-5:
            parts = list(wrap('Enlarge to see the full details.', w-4))
            hint = 'Esc Back'
        else:
            self.detail_offset = 0
            self.confirmable = bool(self.review)
        for i, line in enumerate(parts):
            put(i+2, 2, line, 'accent' if i == 0 else 'text')
        view.palette.rail(put, h-3, w, age)
        if w < 30 and self.review and self.confirmable:
            hint = 'y Confirm  Esc Cancel'
        put(h-2, 1, hint, 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()
