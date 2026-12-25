# SPDX-License-Identifier: GPL-2.0-or-later
"""Local completion, recall and cursor layout. No dispatch from this module."""
from collections import Counter
from itertools import islice
import os
import re
import shlex

import console_cli
import console_refs
import console_widgets
from console_rich import width


def matches(options, fragment, frequency=None):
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
        rank = (score, -frequency.get(word, 0) if frequency else 0)
        ranked.append((rank, word, desc))
    return [(word, desc) for _, word, desc in sorted(ranked, key=lambda item: item[0])]


def frequencies(history, words):
    """Rank only offered choices, using the next word in the same command context."""
    counts = Counter()
    for line in history:
        raw = line.removeprefix('/')
        if not words:
            counts[raw.partition(' ')[0]] += 1
        elif raw.partition(' ')[0] == words[0]:
            try:
                argv = shlex.split(raw)
            except ValueError:
                continue
            if len(argv) > len(words) and argv[:len(words)] == words:
                counts[argv[len(words)]] += 1
    return counts


def argument_choices(words, part, history):
    """Offer public argument vocabulary without querying personal providers."""
    if len(words) == 1:
        choices = console_cli.CHOICES.get(words[0], ())
    elif (words in (['settings', 'get'], ['settings', 'set'], ['bg', 'doctor'],
                    ['audio', 'volume'], ['audio', 'input', 'volume'], ['network', 'wifi'])
          or len(words) == 3 and words[:2] == ['settings', 'set']):
        choices = console_cli.candidates(words)
    else:
        return []
    return matches(choices, part, frequencies(history, words))


def history_suffix(history, line):
    """Only an explicit, nonempty command prefix can reveal a prior draft."""
    if not line.startswith('/') or len(line) < 2:
        return ''
    for entry in reversed(history):
        if entry.startswith(line) and entry != line and entry.isprintable():
            return entry[len(line):]
    return ''


def split(line, message=False):
    """Return the original prefix and decoded argument, even inside open quotes."""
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
    # Close an unfinished quote just for matching. After completing a quoted
    # directory, subsequent text can be outside the quotes in the same word.
    raw = line[start:]
    if raw and not escape:
        return line[:start], shlex.split(raw + quote)[0]
    return line[:start], raw


def path_choices(words, part, cache):
    """Read one directory of names per prefix, never file contents or symlinks."""
    if not part or part.startswith('@'):
        return None
    match words:
        case ['files']:
            extensions = ('',)
        case ['project'] | ['files', 'browse'] | ['health', 'export'] | ['recipe', 'export', _]:
            extensions = ()
        case ['scene', 'edit', _, 'document'] if '/' in part:
            extensions = ('.txt', '.md')
        case ['recipe', 'import']:
            extensions = ('.lumenrecipe', '.lumenrecipe.json')
        case ['widgets', mode] if mode in ('import', 'validate') and '/' in part:
            extensions = (console_widgets.ARCHIVE,) if mode == 'import' else (console_widgets.ARCHIVE, '.json')
        case _:
            return None
    if part == '~':
        return [('~/', 'Home')]
    if part.startswith('~') and not part.startswith('~/'):
        return []
    parent, slash, name = part.rpartition('/')
    folder = parent + slash
    key = (folder, extensions)
    if cache.get('directory') != key:
        rows = []
        try:
            with os.scandir(os.path.expanduser(folder or '.')) as entries:
                for item in islice(entries, 4096):
                    if item.name.startswith('.') or not item.name.isprintable():
                        continue
                    if item.is_dir(follow_symlinks=False):
                        rows.append((item.name + '/', 'Folder'))
                    elif item.name.lower().endswith(extensions) and item.is_file(follow_symlinks=False):
                        rows.append((item.name, 'File'))
        except OSError:
            pass
        cache['directory'] = key
        cache['paths'] = sorted(rows, key=lambda row: (row[1] != 'Folder', row[0].casefold()))
    choices = [(folder + word, label) for word, label in cache['paths']
               if word.casefold().startswith(name.casefold()) and word != name]
    if words == ['files'] and 'browse'.startswith(part) and part != 'browse':
        choices.insert(0, ('browse', 'Browse a folder in Lumen'))
    return choices


def completion(line, word, message):
    prefix, _ = split(line, message)
    if message:
        return prefix + word + ('' if word in console_refs.KINDS else ' ')
    if not prefix and word in console_refs.SHORTCUTS:
        return console_refs.SHORTCUTS[word][0]
    if prefix and re.fullmatch('[a-z][a-z0-9_]{0,31}=', word):
        return prefix + word
    if prefix and word.endswith('/'):
        # Leave the slash outside quotes so typing continues in this argument.
        stem = word[:-1]
        if stem == '~' or (stem.startswith('~/') and shlex.quote(stem[1:]) == stem[1:]):
            return prefix + word
        return prefix + shlex.quote(stem) + '/'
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
