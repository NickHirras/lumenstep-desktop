# SPDX-License-Identifier: GPL-2.0-or-later
"""Compare local LumenStep control records. Never invoke APT or a project's installer."""
from functools import lru_cache
import os
import re
import stat
import subprocess
import time

import console_delivery_packages as debs
from console_storage import file_parent


_VERSION = r'[0-9][0-9a-zA-Z.+:~-]{0,100}'
_INTERNAL = re.compile(r'(lumenstep-[a-z0-9-]+)(?:\s*\((=|>=|<=|<<|>>)\s*(' + _VERSION + r')\))?')
_ENV = {'LC_ALL': 'C', 'PATH': '/usr/bin:/bin'}


def version(root):
    path = root / 'login/version'
    with file_parent(path) as (folder, _):
        fd = os.open(path.name, os.O_PATH | os.O_NOFOLLOW, dir_fd=folder)
        try:
            if stat.S_ISREG(os.fstat(fd).st_mode):
                with open(f'/proc/self/fd/{fd}', 'rb') as stream:
                    data = stream.read(104).decode('ascii').removesuffix('\n')
                if re.fullmatch(_VERSION, data):
                    return data
        finally:
            os.close(fd)
    raise ValueError('Check login/version.')


def _installed():
    fmt = '-f=${Status}\t${Package}\t${Version}\t${Depends}\n'
    result = subprocess.run(['/usr/bin/dpkg-query', '-W', fmt, 'lumenstep-*'], cwd='/', env=_ENV,
                            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=4)
    if result.returncode not in (0, 1):
        raise ValueError('Cannot read installed packages.')
    records = {}
    for line in result.stdout.splitlines():
        status, name, ver, requires = line.split('\t')
        if status.endswith(' ok installed') and name != debs.installer.ARCHIVE_PACKAGE:
            if not (re.fullmatch(r'lumenstep-[a-z0-9-]+', name) and re.fullmatch(_VERSION, ver)
                    and requires.isprintable() and name not in records):
                raise ValueError('Check installed package metadata.')
            records[name] = (ver, requires)
    return records


@lru_cache(maxsize=256)
def _compare(left, op, right):
    if left == right:
        return op in ('=', '>=', '<=')
    result = subprocess.run(['/usr/bin/dpkg', '--compare-versions', left, op, right],
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            cwd='/', env=_ENV, timeout=2)
    if result.returncode not in (0, 1):
        raise ValueError('Check Debian versions.')
    return result.returncode == 0


def _relations(field):
    return {' '.join(value.split()) for value in field.split(',') if value.strip()}


def _problems(relations, builds, arch, deadline):
    # login/package writes simple LumenStep pins and installer minimums.
    # Keep alternatives and external relations visible without guessing APT's choice.
    for relation in sorted(relations):
        if time.monotonic() > deadline:
            raise ValueError('Package comparison timed out.')
        if not debs.installer.DEB_DEP_RE.search(relation):
            continue
        match = _INTERNAL.fullmatch(relation)
        if not match:
            yield 'Check manually · ' + relation
            continue
        name, op, required = match.groups()
        row = builds.get(name)
        if not row:
            yield 'Missing build · ' + relation
        elif arch != 'all' and row['arch'] not in ('all', arch):
            yield 'Architecture mismatch · ' + relation
        elif op and not _compare(row['version'], op, required):
            yield f'{relation} · found {row["version"]}'


def compare(root):
    rows = debs.inventory(root)
    builds = {row['name']: row for row in rows}
    if len(rows) != len(builds):
        raise ValueError('Multiple builds of one package. Check build/packages.')
    if not rows:
        return []
    installed = _installed()
    results = []
    deadline = time.monotonic() + 5
    for name, row in builds.items():
        if time.monotonic() > deadline:
            raise ValueError('Package comparison timed out.')
        new = _relations(debs.control(root, row, depends=True))
        previous, field = installed.get(name, (None, ''))
        old = _relations(field)
        local = row['version']
        if not previous:
            state = 'New'
        elif _compare(local, '=', previous):
            state = 'Same'
        else:
            state = 'Upgrade' if _compare(local, '>>', previous) else 'Downgrade'
        results.append(dict(name=name, version=local, arch=row['arch'], installed=previous, state=state,
                            added=sorted(new - old), removed=sorted(old - new), unchanged=sorted(old & new),
                            problems=list(_problems(new, builds, row['arch'], deadline))))
    if rows != debs.inventory(root):
        raise ValueError(debs.CHANGED)
    return results
