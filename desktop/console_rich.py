# SPDX-License-Identifier: GPL-2.0-or-later
"""Terminal cell layout and display-only Markdown for Assistant replies."""
import re
import textwrap
import unicodedata

from console_cli import clean


def width(text):
    if text.isascii():
        return len(text)
    return sum(0 if unicodedata.combining(c) else 2 if unicodedata.east_asian_width(c) in 'WF' else 1
               for c in text)


def clip(text, limit):
    if text.isascii():
        return text[:max(0, limit)]
    cells = 0
    for i, char in enumerate(text):
        cells += width(char)
        if cells > limit:
            return text[:i]
    return text


def wrap(line, cells, preserve=False):
    # textwrap counts characters. A wide path or name must keep its final
    # cells, particularly in reviews where the exact argument matters.
    cells = max(2, cells)
    if line.isascii() and line.isprintable():
        if len(line) <= cells:
            yield line if preserve else line.rstrip()
            return
    else:
        line = clean(line)
    for part in textwrap.wrap(line, cells, replace_whitespace=False, drop_whitespace=not preserve) or ['']:
        while True:
            visible = clip(part, cells)
            yield visible
            if len(visible) == len(part):
                break
            part = part[len(visible):]


# A small, line-local lexer so unfinished fences and streamed tokens are safe
# to render. Never import a lexer or run a command named in a language tag.
_TOKENS = re.compile(
    r"""(?P<good>"(?:[^"\\]|\\.)*"?|'(?:[^'\\]|\\.)*'?)"""
    r'|(?P<muted>\#.*|//.*)'
    r'|(?P<warning>\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?)\b)'
    r'|(?P<title>\b(?:as|break|case|class|const|def|do|done|else|elif|except|export|false|False|fi|for|'
    r'from|function|if|import|in|let|new|None|null|pass|raise|return|then|true|True|try|var|while|with|yield)\b)'
    r'|(?P<accent>\$\w+|\b\w+(?=\())')


def _tokens(line):
    start = 0
    for token in _TOKENS.finditer(line):
        if start < token.start():
            yield 'text', line[start:token.start()]
        yield token.lastgroup, token[0]
        start = token.end()
    if start < len(line):
        yield 'text', line[start:]


def _code(line, cells):
    """Keep indentation and all characters, carrying token colors across wraps."""
    line = clean(line.expandtabs(4))
    if cells is None:
        yield 'accent', '  │ ' + line
        return
    parts = [('muted', '  │ ')]
    left = cells - 4
    for role, token in _tokens(line):
        start = 0
        for i, char in enumerate(token):
            size = width(char)
            if size > left:
                if start < i:
                    parts.append((role, token[start:i]))
                yield tuple(parts), ''.join(text for _, text in parts)
                parts = [('muted', '  ┊ ')]
                left = cells - 4
                start = i
            left -= size
        parts.append((role, token[start:]))
    yield tuple(parts), ''.join(text for _, text in parts)


def _fields(line):
    if '|' not in line:
        return []
    line = line.strip().removeprefix('|')
    if line.endswith('|') and not line.endswith(r'\|'):
        line = line[:-1]
    return [clean(v.strip().replace(r'\|', '|')) for v in re.split(r'(?<!\\)\|', line)]


def _table(rows, alignment, cells):
    # Favor short columns, sharing the rest among longer ones.
    columns = len(alignment)
    room = cells - 3 * (columns - 1)
    sizes = [max(2, max(map(width, col))) for col in zip(*rows)]
    for i in sorted(range(columns), key=sizes.__getitem__):
        size = min(sizes[i], room // columns)
        if size < min(6, sizes[i]):
            # Stack narrow records as label/value pairs. For an unusually
            # long heading, show the headings once and number each field.
            header = rows[0]
            named = (len(rows) > 1 and all(header) and len(set(header)) == len(header)
                     and max(map(width, header)) <= cells // 2)
            labels = header if named else [f'{n:2}' for n in range(1, len(header)+1)]
            inset = max(map(width, labels)) + 2
            for j, row in enumerate(rows):
                if named and not j:
                    continue
                for label, value in zip(labels, row):
                    for k, part in enumerate(wrap(value, cells-inset)):
                        name = '' if k else label
                        yield 'text' if j else 'title', name + ' ' * (inset-width(name)) + part
                yield 'rule', '─' * cells
            return
        sizes[i] = size
        columns -= 1
        room -= size
    for j, row in enumerate(rows):
        lines = [list(wrap(v, size)) for v, size in zip(row, sizes)]
        for k in range(max(map(len, lines))):
            fields = []
            for values, size, align in zip(lines, sizes, alignment):
                text = values[k] if k < len(values) else ''
                pad = size - width(text)
                left = pad if align.endswith(':') else 0
                if align.startswith(':'):
                    left //= 2
                fields.append(' ' * left + text + ' ' * (pad-left))
            yield 'title' if not j else 'text', ' │ '.join(fields).rstrip()
        if not j:
            yield 'rule', '─┼─'.join('─' * n for n in sizes)


def markdown(text, cells=None):
    """Normal rows carry a role. Pre-wrapped code rows carry (role, text) spans."""
    lines = text.splitlines()
    fence = ''
    i = 0
    while i < len(lines):
        line = lines[i]
        stripped = line.lstrip()
        i += 1
        if fence:
            if stripped.rstrip() == fence:
                fence = ''
                yield 'muted', '  ╰─'
            else:
                yield from _code(line, cells)
        elif match := re.match(r'(`{3,}|~{3,})(.*)', stripped):
            fence = match[1]
            yield 'muted', '  ╭─ ' + (match[2].strip() or 'Code')
        elif match := re.match(r'#{1,6}\s+(.+)', stripped):
            yield 'title', match[1]
        elif stripped.startswith('> '):
            yield 'muted', '  ▏ ' + stripped[2:]
        elif re.match(r'[-*+]\s+', stripped):
            yield 'text', '  • ' + stripped[2:]
        elif len(stripped) > 4 and stripped.startswith('**') and stripped.endswith('**'):
            yield 'title', stripped[2:-2]
        elif (cells and i < len(lines) and '|' in line and (align := _fields(lines[i]))
              and 2 <= len(align) <= 32 and all(re.fullmatch(r':?-+:?', v) for v in align)
              and len(header := _fields(line)) == len(align)):
            rows = [header]
            i += 1
            while i < len(lines) and len(row := _fields(lines[i])) == len(header):
                rows.append(row)
                i += 1
            yield from _table(rows, align, cells)
        else:
            yield 'text', line
