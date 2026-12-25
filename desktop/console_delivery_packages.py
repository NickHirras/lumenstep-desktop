# SPDX-License-Identifier: GPL-2.0-or-later
"""Inspect local Debian builds without running the selected checkout."""
import importlib.util
from pathlib import Path
import re
import stat
import subprocess

import console_local
import console_project


def _installer():
    # Only the helper distributed with *this console* supplies selection rules.
    # Never add a selected project's Python directory to sys.path.
    directory = Path(__file__).resolve().parent
    path = directory / 'local_install.py'
    if not path.is_file():
        path = directory.parent / 'login/local_install.py'
    spec = importlib.util.spec_from_file_location('local_install', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


installer = _installer()
CHANGED = 'The checkout, packages or installed versions changed. Review again.'


def _revision(path):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode):
        raise ValueError('Use regular files only. Check the launcher, installer and packages.')
    return info.st_dev, info.st_ino, info.st_ctime_ns, info.st_size


def inventory(root):
    folder = root / 'build/packages'
    if folder.resolve() != folder:
        raise ValueError('Use a build/packages folder without symbolic links.')
    if not folder.is_dir():
        return []
    rows = []
    for path in folder.glob('lumenstep-*.deb'):
        match = installer.DEB_NAME_RE.fullmatch(path.name)
        if not match or not re.fullmatch('[0-9][0-9a-zA-Z.+:~-]*', match[2]) or match[3] not in ('all', 'amd64', 'arm64'):
            raise ValueError('Unexpected package filename. Check build/packages.')
        revision = _revision(path)
        rows.append(dict(name=match[1], version=match[2], arch=match[3], file=path.name,
                         size=revision[-1], revision=revision))
        if len(rows) > 128:
            raise ValueError('Too many packages. Check build/packages for older builds.')
    return sorted(rows, key=lambda row: (row['name'], row['file']))


def control(root, row, *, depends=False):
    """Check the inventory identity on both sides of the metadata read."""
    path = root / 'build/packages' / row['file']
    if path.resolve() != path or row['revision'] != _revision(path):
        raise ValueError(CHANGED)
    fields = ['Package', 'Version', 'Architecture']
    if depends:
        fields.append('Depends')
    try:
        result = subprocess.run(['/usr/bin/dpkg-deb', '-f', str(path), *fields],
                                stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=4, cwd='/',
                                env={'LC_ALL': 'C', 'PATH': '/usr/bin:/bin'})
    except subprocess.TimeoutExpired:
        raise ValueError('Package inspection timed out. Check ' + row['file']) from None
    expected = {f'Package: {row["name"]}', f'Version: {row["version"]}', f'Architecture: {row["arch"]}'}
    lines = result.stdout.splitlines()
    relations = ''
    if depends and lines and lines[-1].startswith('Depends: '):
        relations = lines.pop()[9:]
    if (result.returncode or set(lines) != expected or len(lines) != 3 or
            len(relations) > 16384 or not relations.isprintable() or row['revision'] != _revision(path)):
        raise ValueError('Cannot verify Debian package metadata for ' + row['file'])
    return relations


def inspect(root, row):
    control(root, row)
    path = root / 'build/packages' / row['file']
    return [row['name'], row['version'], row['arch'], f'{row["size"]:,} bytes', str(path),
            '', 'Control fields match the filename. The publisher has not been verified.']


def _inputs(root):
    script = root / 'login/local_install.py'
    if script.resolve() != script or root.resolve() != root:
        raise ValueError('Use a checkout and installer without symbolic links.')
    launcher = console_project._identity(root, 'upgrade-local')
    head = None
    if (root / '.git').exists():
        console_project._check(root)
        head = console_project._head(root)
    return launcher, _revision(script), head, inventory(root)


def review(root):
    before = _inputs(root)
    _, _, head, rows = before
    available = installer.discover_local_debs(root / 'build/packages')
    if {path.name for _, path in available.values()} != {row['file'] for row in rows}:
        raise ValueError(CHANGED)
    installed = installer.query_installed_packages()
    version, paths, skipped = installer.select_local_debs(installed, available)
    selected = [row for row in rows if row['name'] not in skipped]
    if paths != [root / 'build/packages' / row['file'] for row in selected]:
        raise ValueError(CHANGED)
    native = subprocess.check_output(['/usr/bin/dpkg', '--print-architecture'], text=True, timeout=4).strip()
    for row in selected:
        if row['arch'] not in ('all', native):
            raise ValueError(f'{row["file"]} does not match this system ({native}).')
        inspect(root, row)
    names = {row['name'] for row in selected}
    removed = sorted(installer.RETIRED_PACKAGES.intersection(installed).difference(available))
    versions = {ver for pkg, ver in installed.items() if pkg != installer.ARCHIVE_PACKAGE and pkg not in removed}
    lines = [f'This system · {native} · {len(paths)} local packages', str(root / 'build/packages')]
    if head:
        lines.append('Checkout HEAD · ' + head)
    lines += ['', 'Only continue if you trust this checkout and its builds.']
    if any(installer.compare_versions(version, 'lt', ver) for ver in versions):
        lines.append('Downgrade allowed. The build is older than an installed package.')
    if version in versions:
        lines.append('Same version installed. APT may prefer an archive copy.')
    for name in removed:
        lines.append(f'Remove {name} {installed[name]}')
    for previous, new in installer.PACKAGE_RENAMES.items():
        if previous in installed and previous not in available:
            lines.append(f'Replace {previous} {installed[previous]} with {new}')
    lines += ['']
    for row in selected:
        pkg = row['name']
        lines.append(f'{pkg} ({row["arch"]})  {installed.get(pkg, "new")} → {version}')
    if skipped:
        lines += ['', 'Skipped · ' + ', '.join(skipped)]
    if installer.ARCHIVE_PACKAGE in installed:
        lines.append('The signed archive configuration stays in place.')
    if names & installer.SESSION_PACKAGES:
        lines.append('Log out and sign in again after installing.')
    if names & installer.RISK_PACKAGES:
        lines.append('Login components included. Keep Ctrl+Alt+F3 available.')
    lines += ['', 'Run from ' + str(root), './lumen local-install --apply',
              'Starts sudo apt install. Check dependencies and removals in APT before confirming.']
    if before != _inputs(root):
        raise ValueError(CHANGED)
    return dict(lines=lines, version=version, selected=sorted(names), removed=removed, skipped=skipped,
                installed=installed, revision=before)


def handoff(view, root, expected):
    command = console_local._developer('upgrade-local', root)
    if review(root) != expected:
        raise ValueError(CHANGED)
    view.external(command['exec'], command['checkout'], command['task'])
