# SPDX-License-Identifier: GPL-2.0-or-later
"""Bounded, local-only content checks for the file explorer."""
from collections import Counter, defaultdict
from difflib import unified_diff
from hashlib import sha256
import os

from console_attachments import _document, _pinned, check_identity
from console_explorer_ops import COPY_LIMIT, SIZE_LIMIT, visible
from console_monitor import size


def _read(item):
    """Hash pinned bytes only. Retain small documents for a possible text diff."""
    if item.folder or not visible(item.path):
        raise ValueError('Choose visible files.')
    digest = sha256()
    raw = b'' if item.size <= 32768 else None
    with _pinned(item.path) as (fd, info):
        item.check_info(info)
        with open(f'/proc/self/fd/{fd}', 'rb') as source:
            remaining = item.size
            while remaining:
                block = source.read(min(remaining, 1024*1024))
                if not block:
                    raise ValueError('File changed. Refresh and compare again.')
                digest.update(block)
                if raw is not None:
                    raw += block
                remaining -= len(block)
        item.check_info(os.fstat(fd))
    return digest.digest(), raw


def compare(items):
    if len(items) != 2 or items[0].path == items[1].path or any(item.folder for item in items):
        raise ValueError('Mark two files or focus one file in each pane.')
    if sum(item.size for item in items) > COPY_LIMIT:
        raise ValueError('Compare up to 64 MiB at once.')
    (left, a), (right, b) = map(_read, items)
    for item in items:
        check_identity(item.path, item.identity)
    lines = [f'{letter}  {item.path} · {item.size:,} bytes' for letter, item in zip('AB', items)]
    if left == right:
        return ['Identical contents', '', *lines]
    lines = ['Different contents', '', *lines, '']
    if a is not None and b is not None:
        try:
            old, new = _document(a).split('\n'), _document(b).split('\n')
        except ValueError:
            pass
        else:
            if max(len(old), len(new)) <= 1000:
                if old == new:
                    return lines + ['The displayed text matches. Encoding or whitespace differs.']
                return lines + list(unified_diff(old, new, 'A', 'B', lineterm=''))
    return lines + ['SHA-256', left.hex(), right.hex()]


def duplicates(rows, limited=False):
    """Use the displayed scope, including expanded branches. Skip unique sizes."""
    files = [item for item in rows if not item.folder]
    counts = Counter(item.size for item in files)
    groups = defaultdict(list)
    remaining = COPY_LIMIT
    partial = limited or len(files) > SIZE_LIMIT
    for item in files[:SIZE_LIMIT]:
        if counts[item.size] < 2:
            continue
        if item.size > remaining:
            partial = True
            continue
        remaining -= item.size
        try:
            digest, _ = _read(item)
        except (OSError, ValueError):
            partial = True
            continue
        groups[digest].append(item)
    lines = []
    count = 0
    for group in groups.values():
        if len(group) < 2:
            continue
        for item in group:
            check_identity(item.path, item.identity)
        count += 1
        lines += ['', f'Group {count} · {len(group)} files · {size(group[0].size)} each']
        lines.extend(str(item.path) for item in group)
    summary = 'No duplicate files found'
    if count:
        summary = '1 matching set' if count == 1 else f'{count} matching sets'
    if partial:
        summary = 'Partial check · ' + summary
    return [summary, 'Listed files · SHA-256', *lines]
