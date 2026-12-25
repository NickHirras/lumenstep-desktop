# SPDX-License-Identifier: GPL-2.0-or-later
"""Pane-local view history. Reopen read-only lists, never replay commands."""
from collections import deque
from dataclasses import dataclass
import time

from console_activity import Activity
from console_center import Center
from console_dashboard import Dashboard
from console_developer import Developer
from console_delivery import Delivery
from console_examples import Examples
from console_git import Git
from console_queue import Queue
from console_explorer import Explorer
from console_find import Find
from console_home import Home
from console_layout import Layout
from console_lists import Browser


@dataclass(frozen=True)
class Location:
    name: str
    selected: object = None
    query: str = ''
    first: int = 0
    filtered: bool = False
    options: tuple = ()


PANELS = {Center: 'center', Developer: 'dev', Examples: 'examples', Find: 'find',
          Home: 'home', Activity: 'activity', Layout: 'layout', Explorer: 'files',
          Git: 'git', Queue: 'queue', Delivery: 'debs'}
TOPICS = ('apps', 'windows', 'workspace', 'jobs', 'power', 'network', 'audio', 'status')


def _identity(owner, key):
    # Activity entries hold undo receipts. Never retain them through history.
    if isinstance(owner, Queue) and key:
        return key.number
    return key.when if isinstance(owner, Activity) and key else key


def capture(view):
    owner = view.dashboard or view.panel
    if not owner or view.hide_suggestions or getattr(owner, 'hidden', False):
        return
    if isinstance(owner, Dashboard):
        if owner.topic not in TOPICS or owner.data.get('redacted'):
            return
        if owner.monitor and owner.monitor.mode != 'overview':
            return
        name = owner.topic
    else:
        name = PANELS.get(type(owner))
        if not name or getattr(owner, 'custom', False):
            return
    if (name == 'queue' and owner.mode != 'jobs') or (name == 'debs' and owner.mode != 'packages'):
        return
    if name == 'git' and owner.mode not in ('status', 'branches', 'log', 'worktrees'):
        return
    if name == 'files':
        options = owner.location()
        return Location(name, options=options) if options else None
    if name == 'layout':
        return Location(name, owner.selected)
    options = ()
    if name == 'git':
        options = (owner.mode, owner.repo.root, owner.repo.identity)
    elif name == 'debs':
        options = (owner.root,)
    elif name == 'find':
        options = (owner.download_day, owner.excluding, owner.details)
    browser = view.browser or getattr(owner, 'browser', None)
    if browser:
        return Location(name, _identity(owner, browser.selected), browser.query, browser.first,
                        view.browser is not None, options)
    spec = owner.collection()
    selected = spec.rows[spec.index].id if spec and 0 <= spec.index < len(spec.rows) else None
    return Location(name, _identity(owner, selected), first=getattr(owner, 'scroll', 0), options=options)


def _open(view, point, fetch):
    name = point.name
    if name in TOPICS:
        owner = Dashboard(name, fetch)
        owner.refresh()
        if owner.data.get('redacted'):
            raise ValueError('This view is hidden.')
    elif name == 'files':
        owner = Explorer(view, [], restore=point.options)
    elif name == 'dev':
        owner = Developer(view)
    elif name == 'queue':
        owner = Queue(view, [])
    elif name == 'git':
        mode, root, identity = point.options
        owner = Git(view, [mode])
        if owner.repo.root != root or owner.repo.identity != identity:
            raise ValueError('Project changed. Open /dev git again.')
    elif name == 'debs':
        owner = Delivery(view, ['packages'])
        if owner.root != point.options[0]:
            raise ValueError('Project changed. Open /dev debs again.')
    elif name == 'find':
        day, excluding, details = point.options
        owner = Find(view, [point.query], download_day=day, excluding=excluding)
        owner.details = details
    else:
        factory = {v: k for k, v in PANELS.items()}[name]
        owner = factory(view, [])
    if getattr(owner, 'hidden', False):
        owner.close()
        raise ValueError('This view is hidden.')
    if name == 'layout':
        if any(r['identity'] == point.selected for r in owner.rows):
            owner.selected = point.selected
        return owner, None
    spec = owner.collection()
    browser = Browser(spec, root=name in ('apps', 'workspace')) if point.filtered and spec else None
    rows = browser or getattr(owner, 'browser', None)
    if rows:
        if name == 'activity' and point.query:
            owner._filter(point.query)
        elif name != 'find':
            rows.filter(point.query)
        for i, row in enumerate(rows.visible):
            if _identity(owner, row.id) == point.selected:
                rows.move(i)
                rows.first = min(i, point.first)
                if browser:
                    spec.focus(owner, rows.positions[row.id])
                break
        else:
            if point.selected is not None:
                rows.selected, rows.index = None, -1
    elif spec:
        for i, row in enumerate(spec.rows):
            if _identity(owner, row.id) == point.selected:
                spec.focus(owner, i)
                if hasattr(owner, 'scroll'):
                    owner.scroll = min(i, point.first)
                break
    return owner, browser


class Trail:
    def __init__(self):
        self.past = deque(maxlen=24)
        self.future = deque(maxlen=24)

    def clear(self):
        self.past.clear()
        self.future.clear()

    def remember(self, view, origin=None):
        point = origin or capture(view)
        if point and (not self.past or point != self.past[-1]):
            self.past.append(point)

    def travel(self, view, forward, fetch):
        source, target = (self.future, self.past) if forward else (self.past, self.future)
        current = capture(view)
        if (view.panel or view.dashboard) and current is None:
            return
        if getattr(getattr(view.panel, 'browser', None), 'stack', None):
            return
        if not source:
            if current is None:
                view.append(['No later view.' if forward else 'No earlier view.'], 'muted')
            return
        if view.check_sharing and not view.private_desktop():
            self.clear()
            return
        point = source[-1]
        try:
            owner, browser = _open(view, point, fetch)
        except (ValueError, OSError, RuntimeError):
            source.pop()
            message = 'That view is no longer available. Open it again to refresh.'
            if current:
                (view.panel or view.dashboard).note = message
            else:
                view.append([message], 'muted')
            return
        source.pop()
        if current and (not target or current != target[-1]):
            target.append(current)
        if view.panel:
            view.panel.close()
        view.panel = view.dashboard = None
        if isinstance(owner, Dashboard):
            view.dashboard = owner
            view.status(owner.status)
            view.next_tick = time.monotonic() + 1
        else:
            view.panel = owner
        view.browser = browser
        view.actions = []
        view.matches = view.file_context = None
        view.set_line('')
        view.sweep.trigger()
