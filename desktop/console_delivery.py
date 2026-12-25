# SPDX-License-Identifier: GPL-2.0-or-later
"""Local package inspection and explicitly requested public delivery status."""
import curses
import os
from pathlib import Path
import re
import subprocess
import time

import console_delivery_ci as ci
import console_delivery_packages as debs
import console_lists as lists
import console_local
import console_project
from console_cli import clean
from console_rich import clip, wrap


def _source(root):
    return Path(console_local._developer('local-install', root)['checkout'])


def _destination(root):
    console_project._check(root)
    url = console_project._git(root, 'config', '--get-all', 'remote.origin.url', optional=True).rstrip('\n')
    match = console_project._CI.fullmatch(url)
    head = console_project._head(root)
    if not match or match[1].lower() != ci.REPOSITORY.lower() or not re.fullmatch('[0-9a-f]{40}', head):
        raise ValueError('Use the LumenStep GitHub origin and a committed checkout to check CI.')
    return dict(checkout=str(root), repository=ci.REPOSITORY, head=head,
                lines=[ci.WEB, 'Local HEAD · ' + head, '',
                       'Request the ten latest Actions runs and latest published release from ' + ci.HOST + '.',
                       'Public data only. No sign-in, local commit ID or files sent.'])


def handle(args, root=None):
    """Shell previews never launch the checkout or contact GitHub."""
    root = _source(root)
    if args == ['ci']:
        return _destination(root)
    if args == ['packages']:
        rows = debs.inventory(root)
        for row in rows:
            del row['revision']
        lines = [f'{row["name"]}  {row["version"]}  {row["arch"]}  {row["size"]:,} bytes' for row in rows]
        return dict(checkout=str(root), packages=rows, lines=[str(root / 'build/packages'),
                    *(lines or ['No local builds. Use /dev local-packages to build them.'])])
    if args == ['packages', 'review']:
        try:
            plan = debs.review(root)
        except (RuntimeError, subprocess.SubprocessError) as error:
            raise ValueError(str(error)) from None
        plan.pop('revision')
        plan['lines'].append('Preview only. Use /dev debs in the console to review installation.')
        return dict(checkout=str(root), preview=True, **plan)
    raise ValueError('Use /dev debs or /dev ci.')


class Delivery:
    def __init__(self, view, args, *, detail=None):
        self.proc = self.next_tick = self.browser = None
        self.page = 1
        self.last = 0
        if detail is not None:
            self._open('detail', *detail)
            return
        self.root = _source(view.project_root)
        if args == ['ci']:
            self._request()
        elif args in (['packages'], ['packages', 'review']):
            self._list()
            if len(args) == 2:
                self.key(view, '\n')
        else:
            raise ValueError('Use /dev debs or /dev ci.')

    def collection(self):
        # The package browser also owns filtering, nested menus and mouse hits.
        return None

    def _open(self, mode, title, lines):
        self.mode, self.title, self.lines = mode, title, lines
        self.scroll = 0
        self.ready = False

    def _list(self):
        packages = debs.inventory(self.root)
        self._open('packages', 'Local builds', [])
        self.packages = packages
        rows = [lists.Item('review', 'Review upgrade' if packages else 'No local builds',
                           f'{len(packages)} packages · build/packages' if packages else 'How to build')]
        rows += [lists.Item((row['file'], row['revision']), row['name'].removeprefix('lumenstep-'),
                            row['version'] + ' · ' + row['arch'], row['file']) for row in packages]

        def actions(index):
            primary = [('Inspect', 'inspect'), ('Review upgrade', 'u')] if index else [
                ('Review', 'u') if packages else ('Help', 'help')]
            return primary + [('Refresh builds', 'refresh')]

        spec = lists.Collection(self.title, rows, 0, actions)
        if self.browser:
            self.browser.stack.clear()
            self.browser.update(spec)
        else:
            self.browser = lists.Browser(spec, root=True)

    def _request(self):
        self.target = _destination(self.root)
        self._open('ci', 'Check GitHub', self.target['lines'])

    def _start(self):
        if self.target != _destination(self.root):
            raise ValueError('The checkout changed. Review the GitHub request again.')
        head = self.target['head']
        self.proc = subprocess.Popen(['/usr/bin/python3', '-IB', ci.__file__, head], cwd='/',
                                     env={'LC_ALL': 'C.UTF-8', 'PATH': '/usr/bin:/bin'},
                                     stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdout=subprocess.PIPE)
        os.set_blocking(self.proc.stdout.fileno(), False)
        self.next_tick = time.monotonic()
        self.deadline = self.next_tick + 18
        self.buffer = bytearray()
        self._open('running', 'Checking GitHub…', [ci.REPOSITORY])

    @property
    def running(self):
        return self.proc is not None

    def close(self):
        if self.proc:
            if self.proc.poll() is None:
                self.proc.kill()
            self.proc.wait()
            self.proc.stdout.close()
            self.proc = self.next_tick = None

    def _finish(self, message=''):
        self.close()
        self.mode, self.title = 'results', 'GitHub status'
        if message:
            self.lines.insert(0, message)

    def refresh(self):
        if not self.proc:
            return
        now = time.monotonic()
        if now >= self.deadline:
            return self._finish('GitHub check timed out.')
        part = self.proc.stdout.read(16384)
        if part:
            self.buffer.extend(part)
            if len(self.buffer) > 65536:
                return self._finish('GitHub response too large.')
            self.lines = [f'{ci.REPOSITORY} · HEAD {self.target["head"][:12]}', '',
                          *map(clean, self.buffer.decode('utf-8', 'replace').splitlines())]
        if part == b'' and self.proc.poll() is not None:
            return self._finish('GitHub check failed.' if self.proc.returncode or not self.buffer else '')
        self.next_tick = now + .1

    def paste(self, text):
        if self.mode == 'packages' and not self.browser.stack:
            self.browser.filter(self.browser.query + clean(text))

    def key(self, view, key):
        try:
            return self._key(view, key)
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
            self.close()
            self._open('error', 'Check stopped', str(error).splitlines())

    def _key(self, view, key):
        if self.mode == 'packages':
            action = 'refresh' if key == '\x12' else self.browser.key(key)
            if action == 'back':
                return 'back'
            if not action:
                return
            self.browser.stack.clear()
            if action == 'refresh':
                self._list()
            elif action == 'help':
                self._open('detail', 'Build packages', [str(self.root), 'Use /dev local-packages to build local upgrades.'])
            elif action == 'inspect':
                index = self.browser.positions[self.browser.selected]
                self._open('detail', 'Package details', debs.inspect(self.root, self.packages[index-1]))
            elif action == 'u':
                self.plan = debs.review(self.root)
                self._open('review', 'Review upgrade', self.plan['lines'])
            return
        if key in lists.BACK:
            if self.running:
                self._finish('Check canceled.')
            elif self.browser:
                self.mode = 'packages'
            else:
                return 'back'
            return
        if key == curses.KEY_MOUSE:
            button = curses.getmouse()[4]
            if button & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if button & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key == 'r' and self.mode == 'results':
            self._request()
        elif key == 'y' and self.ready:
            self.ready = False
            if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
                raise ValueError('Developer jobs are unavailable to agent sessions.')
            if _source(view.project_root) != self.root:
                raise ValueError('The selected checkout changed. Open a new review.')
            if self.mode == 'ci':
                self._start()
            elif self.mode == 'review':
                self.mode = 'packages'
                debs.handoff(view, self.root, self.plan)
                return 'back'
        else:
            moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_PPAGE: -self.page,
                     curses.KEY_NPAGE: self.page, curses.KEY_HOME: -self.last, curses.KEY_END: self.last}
            if key in moves:
                self.ready = False
                self.scroll = min(self.last, max(0, self.scroll + moves[key]))

    def draw(self, view, put, h, w, age=None):
        if self.mode == 'packages':
            return self.browser.draw(view, put, h, w, age)
        reviewing = self.mode in ('review', 'ci')
        title = 'lumen  /  ' + self.title if w >= 40 else self.title
        put(0, 2, clip(title, w-4), 'title')
        view.palette.rail(put, 1, w, age)
        rows = [part for line in self.lines for part in wrap(line, w-4, preserve=True)]
        self.page = h-5
        self.last = max(0, len(rows)-self.page)
        self.scroll = min(self.scroll, self.last)
        for y, row in enumerate(rows[self.scroll:self.scroll+self.page], 2):
            put(y, 2, row, 'text')
        self.ready = reviewing and self.scroll == self.last
        if self.running:
            hint = 'Esc Cancel'
        elif self.ready:
            hint = 'y Start APT  Esc Back' if self.mode == 'review' else 'y Check   Esc Back'
        elif reviewing:
            hint = 'PgDn More   Esc Back'
        elif self.mode == 'results':
            hint = 'r Recheck   Esc Back'
        else:
            hint = '↑↓ Scroll   Esc Back'
        view.palette.rail(put, h-3, w, age, reviewing=reviewing)
        status = f'↑↓  {self.scroll+1}–{min(len(rows), self.scroll+self.page)} / {len(rows)}'
        put(h-2, 1, clip(status, w-3), 'muted')
        put(h-1, 1, clip(hint, w-3), 'accent')
        view.screen.move(h-1, 0)
        view.screen.refresh()
