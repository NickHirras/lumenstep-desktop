# SPDX-License-Identifier: GPL-2.0-or-later
"""Local completion, recall and cursor layout. No dispatch from this module."""
import re
import shlex

import console_refs
from console_rich import width


def matches(options, fragment):
    key = fragment.casefold()
    ranked = []
    for word in options:
        if not word.isprintable():
            continue
        _, desc = options[word] if isinstance(options, dict) else ('', '')
        name = word.casefold()
        letters = iter(name)
        if name.startswith(key):
            score = 0
        elif key in name or key in desc.casefold():
            score = 1
        elif all(char in letters for char in key):
            score = 2
        else:
            continue
        ranked.append((score, word, desc))
    return [(word, desc) for _, word, desc in sorted(ranked, key=lambda item: item[0])]


def split(line, message=False):
    """Return the original prefix and partially typed argument, including open quotes."""
    if message:
        start = max(line.rfind(' '), line.rfind('\n')) + 1
        return line[:start], line[start:]
    start, quote, escape = 0, '', False
    for i, char in enumerate(line):
        if escape:
            escape = False
        elif char == '\\' and quote != "'":
            escape = True
        elif quote:
            if char == quote:
                quote = ''
        elif char in "'\"":
            quote = char
        elif char.isspace():
            start = i+1
    return line[:start], line[start:].lstrip("'\"")


def completion(line, word, message):
    prefix, _ = split(line, message)
    if message:
        return prefix + word + ('' if word in console_refs.KINDS else ' ')
    if not prefix and word in console_refs.SHORTCUTS:
        return console_refs.SHORTCUTS[word][0]
    if prefix.removeprefix('/').startswith('recipe run ') and word.endswith('='):
        return prefix + word
    return (prefix or '/') + shlex.quote(word) + ' '


def layout(line, pos, cells, limit):
    """Soft wrap without rewriting the draft. Keep the insertion point on screen."""
    rows = ['']
    x = 0
    for i, ch in enumerate(line):
        size = width(ch)
        if x + size > cells:
            rows.append('')
            x = 0
        if i == pos:
            cursor = len(rows)-1, x
        if ch == '\n':
            rows.append('')
            x = 0
        else:
            rows[-1] += ch
            x += size
    if pos == len(line):
        cursor = len(rows)-1, x
    y, x = cursor
    first = max(0, y-limit+1)
    return rows[first:first+limit], y-first, x


def paint(put, top, rows, placeholder, ghost, searching):
    for i, row in enumerate(rows):
        put(top+i, 1, ('?' if searching else '❯') if i == 0 else '│', 'accent')
        put(top+i, 4, row)
        for match in re.finditer(r'(?<!\S)@\S*', row):
            put(top+i, 4+width(row[:match.start()]), match[0], 'accent')
    if not any(rows) and len(rows) == 1:
        put(top, 4, placeholder, 'muted')
    elif ghost:
        put(top+len(rows)-1, 4+width(rows[-1]), ghost, 'muted')


def vertical(line, pos, delta):
    """Move by a logical line without entering recall or scrolling a conversation."""
    start = line.rfind('\n', 0, pos)+1
    if delta < 0:
        return min(start-1, line.rfind('\n', 0, start-1)+1+pos-start) if start else pos
    end = line.find('\n', pos)
    if end < 0:
        return pos
    return end + 1 + min(pos-start, len(line[end+1:].split('\n', 1)[0]))
