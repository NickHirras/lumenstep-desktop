#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Give the verified main bundle a distinct version for Mac developer images."""
import argparse
from datetime import datetime, timezone
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory


def rebuild(deb, output, base, version):
    with TemporaryDirectory() as tmp:
        tree = Path(tmp)
        subprocess.run(['dpkg-deb', '--raw-extract', deb, tree], check=True)
        control = tree / 'DEBIAN/control'
        text = control.read_text()
        name, old, arch = deb.stem.split('_')
        if (old != base or arch not in ('arm64', 'all') or
                not {f'Package: {name}', f'Version: {base}', f'Architecture: {arch}'}
                <= set(text.splitlines())):
            raise ValueError(f'Unexpected package identity: {deb}')
        # login/package pins sibling packages to the same exact version.
        # Leave Ubuntu dependencies and unversioned recommendations alone.
        text = text.replace(f'Version: {base}\n', f'Version: {version}\n')
        text = re.sub(r'(lumenstep-[a-z0-9-]+ \(= )' + re.escape(base) + r'\)',
                      lambda m: m[1] + version + ')', text)
        control.write_text(text)
        if name == 'lumenstep-session':
            marker = tree / 'usr/lib/lumenstep/version'
            if marker.read_text().strip() != base:
                raise ValueError('Unexpected desktop version marker')
            marker.write_text(version + '\n')
            # dpkg computes checksums during installation when none are shipped.
            (tree / 'DEBIAN/md5sums').unlink(missing_ok=True)
        subprocess.run(['dpkg-deb', '--root-owner-group', '-Zzstd', '-z3',
                        '--build', tree, output], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundle', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('commit')
    args = parser.parse_args()
    if not re.fullmatch('[0-9a-f]{40}', args.commit):
        parser.error('Expected a full Git commit ID')
    base = (Path(__file__).resolve().parents[1] / 'login/version').read_text().strip()
    stamp = datetime.now(timezone.utc).strftime('%Y%m%d.%H%M%S')
    version = f'{base}+local.{stamp}.g{args.commit[:12]}'
    debs = sorted(args.bundle.glob('lumenstep-*.deb'))
    if not any(d.name.startswith('lumenstep-session_') for d in debs):
        parser.error('Missing desktop session package')
    args.output.mkdir()
    for deb in debs:
        rebuild(deb, args.output, base, version)
    print(version)


if __name__ == '__main__':
    main()
