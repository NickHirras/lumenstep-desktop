# SPDX-License-Identifier: GPL-2.0-or-later
"""Terminal cell layout and display-only Markdown for Assistant replies."""
import re
import textwrap
import unicodedata

from console_cli import clean


def resize_split(offset, key):
    """Move the divider by four columns. None leaves unrelated keys unhandled."""
    if key in ('\x02', '\x06'):
        return max(-20, min(20, offset + (4 if key == '\x06' else -4)))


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


# The renderer accepts tags as data. It never loads a lexer named by a reply.
# Keep lexical state on one line, including when a stream ends mid-string.
_KEYWORDS = set("""
    as async await break case catch class const continue def do done else elif enum except
    export false fi finally for from func function if import in interface let match new none
    null pass private public raise return static struct switch then throw true try var while
    with yield
""".split())
_SQL = set("""
    all alter and as asc by create delete desc distinct drop false from group having index
    inner insert into join left like limit not null on or order outer right select set table
    true union update values where
""".split())
_SQL_TAGS = ('sql', 'sqlite', 'postgresql')
_C_TAGS = ('c', 'h', 'cc', 'cpp', 'hpp', 'm', 'mm', 'cs', 'java')
_EXTRA = {
    **dict.fromkeys(_C_TAGS, set("""
        auto bool char double extern float inline int long namespace new override protected
        short signed sizeof template typedef typename union unsigned using virtual void volatile
        implementation end property synthesize
    """.split())),
    **dict.fromkeys(('rs', 'rust'), set('fn impl mod move mut pub ref self trait type use where'.split())),
    **dict.fromkeys(('ts', 'tsx', 'typescript'), set('type keyof readonly extends implements'.split())),
    **dict.fromkeys(('py', 'pyi', 'python'), set('and del global in is lambda nonlocal not or'.split())),
}
_COMMENTS = {
    **dict.fromkeys((*_SQL_TAGS, 'lua'), ('--',)),
    **dict.fromkeys(('python', 'py', 'pyi', 'bash', 'sh', 'zsh', 'yaml', 'yml', 'toml', 'rb'), ('#',)),
    **dict.fromkeys((*_C_TAGS, 'js', 'mjs', 'jsx', 'javascript', 'ts', 'tsx', 'typescript',
                     'go', 'rust', 'rs', 'kt', 'swift'), ('//',)),
    **dict.fromkeys(('json', 'css', 'html', 'xml'), ()),
}
_JSON_KEY = re.compile(r'\s*:')
_LEXER = re.compile(
    r"""(?P<string>"(?:[^"\\]|\\.)*"?|'(?:[^'\\]|\\.)*'?)"""
    r'|(?P<comment>\#|//|--)'
    r'|(?P<number>\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?(?:[Ee][+-]?\d+)?)\b)'
    r'|(?P<variable>\$\w+|\$\{\w+\})|(?P<word>\b\w+)')


def _tokens(line, lang):
    keywords = _SQL if lang in _SQL_TAGS else _KEYWORDS
    comments = _COMMENTS.get(lang, ('#', '//'))
    start = 0
    for token in _LEXER.finditer(line):
        kind, value = token.lastgroup, token[0]
        if kind == 'comment':
            if value not in comments:
                continue
            if start < token.start():
                yield 'text', line[start:token.start()]
            yield 'muted', line[token.start():]
            return
        if kind == 'word':
            if value.lower() in keywords or value in _EXTRA.get(lang, ()):
                role = 'title'
            elif line.startswith('(', token.end()):
                role = 'accent'
            else:
                continue
        elif kind == 'string':
            role = 'accent' if lang == 'json' and _JSON_KEY.match(line, token.end()) else 'good'
        else:
            role = 'warning' if kind == 'number' else 'accent'
        if start < token.start():
            yield 'text', line[start:token.start()]
        yield role, value
        start = token.end()
    if start < len(line):
        yield 'text', line[start:]


def _change(line, other):
    """Highlight the replacement in adjacent old/new lines with a linear scan."""
    role = 'good' if line[0] == '+' else 'error'
    if not other:
        yield role, line
        return
    left = 1
    while left < min(len(line), len(other)) and line[left] == other[left]:
        left += 1
    right = 0
    while right < min(len(line), len(other))-left and line[-1-right] == other[-1-right]:
        right += 1
    end = len(line)-right
    yield role, line[0]
    if left > 1:
        yield 'text', line[1:left]
    if left < end:
        yield role, line[left:end]
    if right:
        yield 'text', line[end:]


def _diff(lines):
    """Pair each removed row with its counterpart in the following addition run."""
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.startswith(('--- ', '+++ ', 'diff ', 'index ')):
            yield [('title', line)]
        elif line.startswith('@@'):
            yield [('accent', line)]
        elif line.startswith(('+', '-')):
            start = i
            while i < len(lines) and lines[i].startswith('-') and not lines[i].startswith('--- '):
                i += 1
            split = i
            while i < len(lines) and lines[i].startswith('+') and not lines[i].startswith('+++ '):
                i += 1
            for j in range(start, split):
                peer = split + j - start
                yield _change(lines[j], lines[peer] if peer < i else '')
            for j in range(split, i):
                peer = start + j - split
                yield _change(lines[j], lines[peer] if peer < split else '')
            continue
        else:
            yield [('text', line)]
        i += 1


def code_rows(lines, cells, language, *, numbered=False):
    """Share a single presentation between the chat transcript and Ctrl+W."""
    lang = (language.split(maxsplit=1) or [''])[0].lower()
    lines = [clean(line.expandtabs(4)) for line in lines]
    if cells is None:
        for line in lines:
            yield 'accent', '  │ ' + line
        return
    rows = _diff(lines) if lang in ('diff', 'patch', 'udiff') else (_tokens(line, lang) for line in lines)
    digits = len(str(len(lines)))
    for number, tokens in enumerate(rows, 1):
        yield from _code(tokens, cells, str(number).rjust(digits) if numbered else ' ')


def _code(tokens, cells, gutter):
    """Keep indentation and all characters, carrying token colors across wraps."""
    parts = [('muted', gutter + ' │ ')]
    left = cells - len(gutter) - 3
    for role, token in tokens:
        start = 0
        for i, char in enumerate(token):
            size = width(char)
            if size > left:
                if start < i:
                    parts.append((role, token[start:i]))
                yield tuple(parts), ''.join(text for _, text in parts)
                parts = [('muted', ' ' * len(gutter) + ' ┊ ')]
                left = cells - len(gutter) - 3
                start = i
            left -= size
        if token[start:]:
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


# Single-level inline formatting. Keep unfinished delimiters and the complete
# link destination visible. Never emit terminal hyperlinks or activate URLs.
_INLINE = re.compile(
    r'(?<!\\)(?:`(?P<code>[^`]+)`|\*\*(?P<strong>[^*]+)\*\*'
    r'|(?<!\w)\*(?P<em>[^*\s](?:[^*]*[^*\s])?)\*(?!\w)'
    r'|\[(?P<link>[^\[\]]+)\]\((?P<url>https?://[^\s)]+)\))')


def _prose(text, cells, role='text', prefix=''):
    """Wrap once, then distribute each visual line over its style spans."""
    if not cells:
        yield role, prefix + text
        return
    text = clean(text)
    spans = []
    start = 0
    for match in _INLINE.finditer(text):
        if start < match.start():
            spans.append((role, text[start:match.start()]))
        if match['link']:
            spans.extend([('title', match['link']), ('accent', ' ('+match['url']+')')])
        elif match['strong']:
            spans.append(('title', match['strong']))
        elif match['code']:
            spans.append(('accent', match['code']))
        else:
            spans.append(('emphasis', match['em']))
        start = match.end()
    if not spans and not prefix:
        yield role, text
        return
    if start < len(text):
        spans.append((role, text[start:]))
    plain = ''.join(value for _, value in spans)
    index = offset = 0
    for row, part in enumerate(wrap(plain, cells-width(prefix), True)):
        inset = ' ' * width(prefix) if row else prefix
        pieces = [('muted' if role == 'muted' else 'accent', inset)] if inset else []
        remaining = len(part)
        while remaining:
            style, value = spans[index]
            length = min(remaining, len(value)-offset)
            pieces.append((style, value[offset:offset+length]))
            offset += length
            remaining -= length
            if offset == len(value):
                index += 1
                offset = 0
        yield tuple(pieces), inset + part


def markdown(text, cells=None):
    """Plain rows carry a role. Pre-wrapped rows carry (role, text) spans."""
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        line = lines[i]
        stripped = line.lstrip()
        i += 1
        if match := re.match(r'(`{3,}|~{3,})(.*)', stripped):
            fence, language = match[1], clean(match[2].strip())
            yield 'muted', '  ╭─ ' + (language or 'Code')
            start = i
            while i < len(lines) and lines[i].strip() != fence:
                i += 1
            yield from code_rows(lines[start:i], cells, language)
            if i < len(lines):
                yield 'muted', '  ╰─'
                i += 1
        elif match := re.match(r'#{1,6}\s+(.+)', stripped):
            yield from _prose(match[1], cells, 'title')
        elif stripped.startswith('> '):
            yield from _prose(stripped[2:], cells, 'muted', '  ▏ ')
        elif cells and re.fullmatch(r'(?:-{3,}|\*{3,}|_{3,})\s*', stripped):
            yield 'rule', '─' * cells
        elif match := re.match(r'([-*+]|\d{1,6}[.)])\s+(?:\[([xX ])\]\s+)?(.*)', stripped):
            marker = '•' if len(match[1]) == 1 else match[1]
            if match[2]:
                marker = '□' if match[2] == ' ' else '✓'
            inset = min(6, len(line)-len(stripped), cells-len(marker)-5) if cells else 0
            yield from _prose(match[3], cells, prefix=' '*(2+inset) + marker + ' ')
        elif not cells and len(stripped) > 4 and stripped.startswith('**') and stripped.endswith('**'):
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
            yield from _prose(line, cells)
