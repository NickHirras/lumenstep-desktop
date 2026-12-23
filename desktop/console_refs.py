# SPDX-License-Identifier: GPL-2.0-or-later
"""Explicit local pickers. Message references insert visible text only."""
from itertools import islice
import os
from pathlib import Path

import console_context

SHORTCUTS = {
    '@window': ('/windows focus @', 'Focus an open window'),
    '@app': ('/open @', 'Launch an application'),
    '@folder': ('/files @', 'Open a folder in Files'),
    '@audio': ('/audio use @', 'Choose an output'),
    '@bluetooth': ('/bluetooth connect @', 'Connect a paired device'),
    '@workspace': ('/workspace switch @', 'Switch desktops'),
}

KINDS = {
    '@window:': ('', 'Open windows'),
    '@app:': ('', 'Installed applications'),
    '@folder:': ('', 'Local folder path'),
    '@audio:': ('', 'Speakers and microphones'),
    '@bluetooth:': ('', 'Paired devices'),
    '@workspace:': ('', 'Desktop names'),
    '@context:': ('', 'Desktop summary'),
}


def paths(documents=False):
    home, here = Path.home(), Path.cwd()
    rows = {} if documents else {str(home): ('', 'Home'), str(here): ('', 'Current folder')}
    for root in dict.fromkeys([here, home, home/'Documents'] if documents else [here, home]):
        try:
            with os.scandir(root) as entries:
                for item in sorted(islice(entries, 256), key=lambda e: e.name.casefold()):
                    if item.name.startswith('.') or not item.path.isprintable():
                        continue
                    if documents:
                        if not item.name.casefold().endswith(('.txt', '.md')) or not item.is_file(follow_symlinks=False):
                            continue
                    elif not item.is_dir(follow_symlinks=False):
                        continue
                    rows.setdefault(item.path, ('', item.name))
        except OSError:
            continue
    return rows


def message(kind, fetch):
    if kind == '@context:':
        return console_context.CHOICES
    if kind == '@folder:':
        return paths()
    if kind == '@window:':
        return {f"{w['app']} (window @{w['id']})": ('', w['title']) for w in fetch(['windows'])['windows']}
    if kind == '@app:':
        return {f"{a['name']} ({a['id']})": ('', 'Application') for a in fetch(['apps'])['apps']}
    if kind == '@workspace:':
        return {f"{w['name']} (desk {w['number']})": ('', 'Workspace') for w in fetch(['workspace'])['workspaces']}
    if kind == '@audio:':
        data = fetch(['audio'])
        return {f"{d['label']} ({d['target']})": ('', name)
                for field, name in [('outputs', 'Output'), ('inputs', 'Input')] for d in data[field] if d['available']}
    if kind == '@bluetooth:':
        return {f"{d['name']} ({d['target']})": ('', 'Bluetooth') for d in fetch(['bluetooth'])['devices']}
    return {}
