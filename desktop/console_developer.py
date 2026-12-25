# SPDX-License-Identifier: GPL-2.0-or-later
"""Developer tools. Execution shortcuts always go through an editable draft."""
import os
from pathlib import Path
import textwrap

import console_lists as lists
from console_local import DEV_TASKS
from console_rich import clip

TOOLS = {
    'git': ('Git', 'Changes, history, branches and worktrees. Review a patch before staging it.'),
    'queue': ('Builds and tests', 'Review a build or test before starting it. Follow its progress from another tab.'),
    'failures': ('Build failures', 'Trace a failed build to its source and review a rerun.'),
    'release': ('Release readiness', 'Check the build, package versions, dependencies and CI before a release.'),
    'debs': ('Debian packages', 'Inspect local builds and review an upgrade before installing it.'),
    'ci': ('GitHub Actions', 'Check the repository and access request before fetching workflow runs.'),
}


class Developer:
    next_tick = None

    def __init__(self, view):
        self.root = Path(view.project_root or os.getenv('LUMEN_SOURCE') or Path.cwd()).expanduser().resolve()
        self.note = ''
        rows = [lists.Item(key, name, '/dev ' + key, detail) for key, (name, detail) in TOOLS.items()]
        rows.append(lists.Item('project', 'Choose a project', '/project PATH',
                               'Enter a trusted checkout path or press Ctrl+O to browse folders.'))
        rows.extend(lists.Item(key, key, 'Edit command', description) for key, description in DEV_TASKS.items())

        def actions(i):
            key = rows[i].id
            cmd = ('project',) if key == 'project' else ('dev', key)
            edit = ('Edit', lists.Command(cmd, True))
            return [('Open', lists.Command(cmd)), edit] if key in TOOLS else [edit]

        self.browser = lists.Browser(lists.Collection('Developer tools', rows, 0, actions), root=True)
        self.edge = None

    def collection(self):
        return None

    def close(self):
        pass

    def refresh(self):
        pass

    def paste(self, text):
        if not self.browser.stack and text.isprintable():
            self.browser.filter(self.browser.query + text)

    def key(self, view, key):
        self.note = ''
        result = self.browser.key(key, edge=self.edge)
        view.sweep.trigger()
        if isinstance(result, lists.Command):
            return 'run', result
        return result

    def draw(self, view, put, h, w, age=None):
        b = self.browser
        self.edge = None
        if w >= 82 and not b.stack and b.index >= 0:
            x = self.edge = max(44, w//2)
            room = w-x-6
            row = b.visible[b.index]
            for y in range(1, h-2):
                put(y, x, '│', 'rule')
            put(2, x+3, clip(row.label, room), 'title')
            command = '/project PATH' if row.id == 'project' else '/dev ' + row.id
            put(3, x+3, clip(command, room), 'accent')
            for y, line in enumerate(textwrap.wrap(row.search, room)[:h-9], 5):
                put(y, x+3, line)
            project = row.id in TOOLS or row.id == 'project'
            put(h-4, x+3, 'Project' if project else 'Foreground task', 'muted')
            source = str(self.root) if project else 'Trusted LumenStep checkout'
            put(h-3, x+3, clip(source, room), 'accent')
        if self.note and self.edge:
            put(h-2, self.edge+3, clip(self.note, w-self.edge-6), 'warning')
        b.draw(view, put, h, self.edge or w, age)
