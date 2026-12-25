# SPDX-License-Identifier: GPL-2.0-or-later
"""Local release evidence for /dev release. Only the reviewed CI panel goes online."""
from collections import Counter
import subprocess

import console_delivery as delivery
import console_lists as lists
import console_project
import console_queue
import console_readiness_packages as packages
from console_cli import clean
from console_rich import clip, wrap


def _check(title, status, *lines):
    return dict(title=title, status=status, lines=list(lines))


def _builds(root, runner):
    jobs = [] if runner is None else [j for j in runner.pending + runner.finished if j.target.root == root]
    latest = {}
    for job in sorted(jobs, key=lambda j: -j.number):
        latest.setdefault(job.target.task, job)
    states = Counter(job.state for job in latest.values())
    summary = ' · '.join(f'{states[s]} {s.lower()}' for s in sorted(states, key=lambda s: s == 'Completed'))
    return _check('Builds and tests', summary or ('No jobs here' if runner else 'Console only'),
                  'Latest job per task in this checkout. Jobs can predate source changes.',
                  *(f'{job.name} · {job.state}' for job in latest.values()), '',
                  'Open /dev queue for logs or review a build.')


def _package_checks(rows, version):
    if not rows:
        return (_check('Packages', 'No builds', 'No local packages in build/packages.',
                       'Review /dev queue packages to build this checkout.'),
                _check('Dependencies', 'No builds', 'Build packages to compare Depends fields.'))
    versions = sorted({r['version'] for r in rows})
    arches = sorted({r['arch'] for r in rows} - {'all'})
    if len(versions) > 1:
        status = 'Mixed versions'
    elif len(arches) > 1:
        status = 'Mixed architectures'
    elif not version:
        status = 'Target unknown'
    elif versions[0] == version:
        status = 'Version matches'
    elif versions[0].startswith(version + '+'):
        status = 'Local suffix'
    else:
        status = 'Version differs'
    counts = Counter(r['state'] for r in rows)
    problems = sum(len(r['problems']) for r in rows)
    changed = sum(bool(r['added'] or r['removed']) for r in rows)
    return (_check('Packages', f'{len(rows)} · {status}', 'Built · ' + ', '.join(versions),
                   'Architecture · ' + ', '.join(arches or ['all']),
                   'Compared with installed packages', *(f'{s} · {n}' for s, n in counts.items()),
                   '', 'Check each version against login/version. Local suffixes are for testing only.',
                   'Metadata does not establish provenance or completeness.'),
            _check('Dependencies', f'Review · {problems}' if problems else f'{changed} changed',
                   f'Packages with dependency changes · {changed}',
                   f'LumenStep requirements to review · {problems}',
                   'External dependencies are listed only. APT still resolves the install plan.'))


def _report(root, runner=None):
    checks = {}
    version = head = None
    rows = []
    try:
        version = packages.version(root)
        checks['version'] = _check('Release target', version, str(root), 'Version from login/version.',
                                   'Confirm this version is new. Check the main build before tagging.',
                                   'See docs/recovery.md for signing and deployment checks.')
    except (OSError, ValueError):
        checks['version'] = _check('Release target', 'Unavailable', str(root),
                                   'Check login/version. Use a regular file with one Debian version.')
    try:
        git = console_project._release(root)
        head = git['head']
        status = ('Conflicts' if git['conflicts'] else 'No commits' if not head else
                  f'{git["changes"]} changed' if git['changes'] else 'Clean')
        checks['source'] = _check('Checkout', status, git['lines'][0], head or 'No commits', 'Submodules excluded.',
                                  'Use /dev git to review changes. CI covers committed work only.')
    except (OSError, ValueError) as error:
        checks['source'] = _check('Checkout', 'Unavailable', clean(error))
    checks['build'] = _builds(root, runner)
    try:
        rows = packages.compare(root)
        checks['packages'], checks['dependencies'] = _package_checks(rows, version)
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        checks['packages'] = _check('Packages', 'Check stopped', clean(error),
                                    'Check build/packages and the package database. Ctrl+R retries.')
        checks['dependencies'] = _check('Dependencies', 'Unchecked', 'Resolve the package check first.')
    checks['ci'] = _check('GitHub Actions', 'Not checked', 'Review the GitHub request to check the main build at HEAD.',
                          'Includes the latest public release and uploaded asset names.')
    return dict(checkout=str(root), version=version, head=head, checks=checks, packages=rows)


def _comparison(row):
    lines = [row['name'] + ' · ' + row['arch'], 'Installed · ' + (row['installed'] or 'Not installed'),
             'Built · ' + row['version'], *row['problems']]
    for label, key in [('Added', 'added'), ('Removed', 'removed'), ('Unchanged', 'unchanged')]:
        if row[key]:
            lines += ['', label + ' dependencies', *row[key]]
    return lines


def handle(args, root=None):
    """The CLI never requests CI, reads job logs or offers executable commands."""
    if args:
        raise ValueError('Use /dev release without arguments.')
    data = _report(delivery._source(root))
    lines = ['Release readiness']
    for check in data['checks'].values():
        lines += ['', check['title'] + ' · ' + check['status'], *check['lines']]
    for row in data['packages']:
        lines += ['', row['state'], *_comparison(row)]
    return dict(**data, lines=lines)


_LINKS = {
    'source': [('Open Git', ('git',))],
    'build': [('Open queue', ('queue',)), ('Review build', ('queue', 'build')),
              ('Review tests', ('queue', 'test'))],
    'packages': [('Browse builds', ('debs',)), ('Review package build', ('queue', 'packages'))],
}


class Readiness:
    tab_title = 'Release readiness'

    def __init__(self, view, args):
        if args:
            raise ValueError('Use /dev release without arguments.')
        self.root = delivery._source(view.project_root)
        self.runner = console_queue._runner(view)
        self.browser = self.child = self.parent = self.edge = None
        self._reload()

    def collection(self):
        # Own both filtered lists so backing out restores the selected check.
        return None

    def _reload(self):
        self.data = _report(self.root, self.runner)
        self.checks = self.data['checks']
        if self.parent:
            self.browser, self.parent = self.parent, None
        self._dashboard()

    def _dashboard(self):
        rows = [lists.Item(key, entry['title'], entry['status']) for key, entry in self.checks.items()]
        spec = lists.Collection('Release readiness', rows, 0, self._actions)
        if self.browser:
            self.browser.update(spec)
        else:
            self.browser = lists.Browser(spec, root=True)

    def _actions(self, index):
        key = 'packages' if self.parent else self.browser.spec.rows[index].id
        actions = [('Details', 'open')]
        if key == 'ci':
            actions = [('Review', 'open')]
            if self.checks[key]['status'] != 'Not checked':
                actions.insert(0, ('Last result', 'summary'))
        elif key in ('packages', 'dependencies') and self.data['packages'] and not self.parent:
            actions = [('Compare', 'open'), ('Summary', 'summary')]
        links = _LINKS.get('packages' if key == 'dependencies' else key, ())
        actions.extend((name, lists.Command(('dev', *args))) for name, args in links)
        return actions + [('Refresh local checks', 'refresh')]

    def _compare(self, key):
        rows = []
        for row in self.data['packages']:
            count = len(row['problems'])
            detail = row['state'] if key == 'packages' else f'+{len(row["added"])} −{len(row["removed"])}'
            if count:
                detail += f' · Review {count}'
            rows.append(lists.Item(row['name'], row['name'].removeprefix('lumenstep-'), detail,
                                   ' '.join(_comparison(row))))
        self.parent = self.browser
        self.browser = lists.Browser(lists.Collection(self.checks[key]['title'], rows, 0, self._actions), root=True)

    def _selected(self):
        key = self.browser.selected
        if self.parent:
            row = self.data['packages'][self.browser.positions[key]]
            return row['state'], _comparison(row)
        check = self.checks[key]
        return check['title'] + ' · ' + check['status'], check['lines']

    @property
    def running(self):
        return bool(self.child and self.child.running)

    @property
    def next_tick(self):
        return self.child.next_tick if self.child else None

    def close(self):
        if self.child:
            self.child.close()
            self.child = None

    def refresh(self):
        if self.child:
            self.child.refresh()

    def paste(self, text):
        if not self.child and not self.browser.stack:
            self.browser.filter(self.browser.query + clean(text))

    def _back(self):
        if self.child.mode == 'results' and self.browser.selected == 'ci':
            lines = self.child.lines
            summary = next((s.removeprefix(delivery.ci.MAIN) for s in lines
                            if s.startswith(delivery.ci.MAIN)), 'Incomplete')
            if self.child.target['head'] != self.data['head']:
                summary = 'HEAD changed'
            self.checks['ci'] = _check('GitHub Actions', summary, *lines)
            self._dashboard()
        self.close()

    def key(self, view, key):
        if self.child:
            if self.child.key(view, key) == 'back':
                self._back()
            return
        action = 'refresh' if key == '\x12' else self.browser.key(key, edge=self.edge)
        if not action:
            return
        self.browser.stack.clear()
        if action == 'back':
            if not self.parent:
                return 'back'
            self.browser, self.parent = self.parent, None
            return
        selected = self.browser.selected
        try:
            if delivery._source(view.project_root) != self.root:
                raise ValueError('Selected checkout changed. Reopen /dev release.')
            if isinstance(action, lists.Command):
                return 'run', action
            if action == 'refresh':
                self._reload()
            elif action == 'summary':
                self.child = delivery.Delivery(view, [], detail=self._selected())
            elif selected == 'ci':
                panel = delivery.Delivery(view, ['ci'])
                if panel.target['head'] != self.data['head']:
                    raise ValueError('HEAD changed. Refresh with Ctrl+R before checking GitHub.')
                self.child = panel
            elif selected in ('packages', 'dependencies') and self.data['packages']:
                self._compare(selected)
            else:
                self.child = delivery.Delivery(view, [], detail=self._selected())
        except (OSError, ValueError, RuntimeError) as error:
            self.child = delivery.Delivery(view, [], detail=('Check stopped', [clean(error)]))

    def draw(self, view, put, h, w, age=None):
        if self.child:
            return self.child.draw(view, put, h, w, age)
        if not self.parent:
            builds = _builds(self.root, self.runner)
            if builds != self.checks['build']:
                self.checks['build'] = builds
                self._dashboard()
        browser = self.browser
        self.edge = None
        if w >= 86 and h >= 10 and not browser.stack and browser.index >= 0:
            x = self.edge = max(52, w // 2)
            room = w - x - 5
            title, lines = self._selected()
            for y in range(1, h-1):
                put(y, x, '│', 'rule')
            put(2, x+2, clip(title, room), 'title')
            preview = [part for line in lines for part in wrap(line, room)]
            for y, line in enumerate(preview[:h-7], 4):
                put(y, x+2, line, 'text')
            put(h-2, x+2, clip('Ctrl+R Refresh local checks', room), 'accent')
        browser.draw(view, put, h, self.edge or w, age)
