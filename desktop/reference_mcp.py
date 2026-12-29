# SPDX-License-Identifier: GPL-2.0-or-later
"""Dictionary and Fonts helpers for `lumen-mcp` and Super+/.

Words are read straight from the installed DICT files (`.index` with `.dict.dz` or
`.dict`), so a definition needs no running app, subprocess or network. Font details
come from fontconfig. The open windows of both apps answer `org.lumenstep.MCP`.
"""
from __future__ import annotations

import os
from pathlib import Path
import re
import stat
import struct
import subprocess
import threading
import time
import unicodedata
import zlib

import resident

TIER_READ = 'read'
TIER_DRAFT = 'draft'

DICTIONARY_BUS = 'org.lumenstep.dictionary'
FONTS_BUS = 'org.lumenstep.fonts'

MAX_TERM_CHARS = 48
MAX_WORD_CHARS = 100
MAX_SUMMARY_CHARS = 110
MAX_DEFINITIONS = 10
MAX_DEFINITION_CHARS = 1500
MAX_SAMPLE_CHARS = 160
MIN_SPECIMEN_SIZE, MAX_SPECIMEN_SIZE = 12, 68
MAX_FAMILIES = 200

_MAX_INDEX_BYTES = 64 << 20
_MAX_ENTRY_BYTES = 4 << 20
_MAX_STREAM_BYTES = 256 << 20


# ============================================================================
# DICT files
# ============================================================================

_BASE64 = {c: i for i, c in enumerate(b'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/')}
_NAMES = {'wn': 'WordNet', 'gcide': 'GCIDE', 'fallback': 'Sample glossary'}
_PREFERRED = ('wn', 'gcide')


def _number(digits: bytes) -> int:
    value = 0
    for digit in digits:
        value = value * 64 + _BASE64[digit]
    return value


def _unaccented(word: str) -> str:
    """“naïve” and “café” are filed under their plain letters. In step with unaccented() in LMDictStore.m."""
    return ''.join(c for c in unicodedata.normalize('NFD', word) if not '\u0300' <= c <= '\u036f')


def _plain(word: str) -> str:
    return _unaccented(word).casefold()


_ACCENTED_KEY = re.compile(rb'(?<=\n)(?!00-)([^\t\n]*[\x80-\xff][^\t\n]*)(?=\t)')
# Lines in a row that start with the same two bytes. An index is sorted, so there are few such runs.
_RUN = re.compile(rb'\n([^\n]{2})[^\n]*+(?:\n\1[^\n]*+)*+')


class _Database:
    """One dictionary: a lower-cased index in memory and its text on disk."""

    def __init__(self, name: str, index: Path, data: Path):
        self.id, self.name = name, _NAMES.get(name, name)
        self.index, self.data = index, data
        with open(index, 'rb') as handle:
            info = os.fstat(handle.fileno())
            if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= _MAX_INDEX_BYTES:
                raise ValueError(f'{index} is not a dictionary index.')
            # bytes.lower() changes ASCII only, so offsets still match the file.
            self.keys = b'\n' + handle.read().lower()
        # Where each run is, so a lookup reads a page or two of the index and not megabytes.
        self.runs: dict[bytes, list[tuple[int, int]]] = {}
        for found in _RUN.finditer(self.keys):
            self.runs.setdefault(found[1], []).append(found.span())
        # Entries filed under accented letters, by the same word without them.
        self.accented: dict[str, list[bytes]] = {}
        for found in _ACCENTED_KEY.finditer(self.keys):
            keys = self.accented.setdefault(_plain(found[1].decode('utf-8', 'replace')), [])
            if found[1] not in keys:
                keys.append(found[1])
        self._read_header()

    def _read_header(self) -> None:
        """Find the chunk table that dictzip keeps in a gzip extra field."""
        self.chunk_size, self.chunks = 0, []
        with open(self.data, 'rb') as handle:
            head = handle.read(12)
            self.gzip = head[:2] == b'\x1f\x8b'
            if not self.gzip or len(head) < 12 or not head[3] & 4:
                return
            extra = handle.read(struct.unpack('<H', head[10:])[0])
            table = None
            while len(extra) >= 4:
                size = struct.unpack('<H', extra[2:4])[0]
                if extra[:2] == b'RA':
                    table = extra[4:4 + size]
                extra = extra[4 + size:]
            if not table or len(table) < 6:
                return
            _, chunk_size, count = struct.unpack('<3H', table[:6])
            if not chunk_size or len(table) < 6 + 2 * count:
                return
            offset = handle.tell()
            for flag in (8, 16):  # The original name and a comment end in NUL.
                if head[3] & flag:
                    text = b''
                    while b'\0' not in text:
                        part = handle.read(256)
                        if not part:
                            raise ValueError(f'{self.data} is damaged.')
                        text += part
                    offset += text.index(b'\0') + 1
                    handle.seek(offset)
            offset += 2 if head[3] & 2 else 0
            self.chunk_size = chunk_size
            for size in struct.unpack(f'<{count}H', table[6:6 + 2 * count]):
                self.chunks.append((offset, size))
                offset += size

    def _slice(self, offset: int, length: int) -> bytes:
        with open(self.data, 'rb') as handle:
            if not self.gzip:
                handle.seek(offset)
                return handle.read(length)
            if self.chunks:
                first, last = offset // self.chunk_size, (offset + length - 1) // self.chunk_size
                if last >= len(self.chunks):
                    return b''
                parts = []
                for position, size in self.chunks[first:last + 1]:
                    handle.seek(position)
                    parts.append(zlib.decompressobj(-15).decompress(handle.read(size), self.chunk_size))
                start = offset - first * self.chunk_size
                return b''.join(parts)[start:start + length]
            # A plain gzip file has no table, so read it up to the entry.
            if offset + length > _MAX_STREAM_BYTES:
                return b''
            stream, skipped, found = zlib.decompressobj(31), 0, b''
            while len(found) < length and not stream.eof:
                part = stream.unconsumed_tail or handle.read(65536)
                if not part:
                    break
                text = stream.decompress(part, 1 << 20)
                if skipped + len(text) > offset:
                    found += text[max(0, offset - skipped):]
                skipped += len(text)
            return found[:length]

    def lookup(self, word: str, limit: int) -> list[dict]:
        key = word.encode('utf-8', 'replace').lower()
        if not key or key.startswith(b'00-') or b'\t' in key or b'\n' in key:
            return []
        lines = []
        with open(self.index, 'rb') as handle:
            for key in dict.fromkeys([key, *self.accented.get(_plain(word), [])]):
                line = b'\n' + key + b'\t'
                for start, end in self.runs.get(line[1:3], []):
                    at = self.keys.find(line, start, end)
                    while at >= 0 and len(lines) < limit:
                        handle.seek(at)
                        lines.append(handle.readline(4096))
                        at = self.keys.find(line, at + 1, end)
        rows, seen = [], set()
        for line in lines:
            try:
                headword, offset, length = line.rstrip(b'\r\n').split(b'\t')[:3]
                place = _number(offset), _number(length)
            except (KeyError, ValueError):
                continue
            if place in seen or not 0 < place[1] <= _MAX_ENTRY_BYTES:
                continue
            seen.add(place)
            body = self._slice(*place)
            if len(body) == place[1]:
                text, shown = _decode(body), headword.decode('utf-8', 'replace').strip()
                # The WordNet index is all lower case. The entry itself starts with “Paris”.
                title = text.partition('\n')[0].strip()
                rows.append({'db': self, 'body': text,
                             'headword': title if title.casefold() == shown.casefold() else shown})
        return rows


def _decode(raw: bytes) -> str:
    try:
        return raw.decode('utf-8')
    except UnicodeDecodeError:
        return raw.decode('latin-1')


KEEP_SECONDS = 60      # The indexes take 11 MB. Someone who looks up one word often looks up another.
_loaded: dict[tuple, _Database | None] = {}
_load_lock = threading.Lock()
_used = 0.0
_keeper: threading.Thread | None = None


def _let_go() -> None:
    """Drop the indexes once nobody has looked anything up for a while."""
    global _keeper
    while True:
        time.sleep(max(.01, _used + KEEP_SECONDS - time.monotonic()))
        with _load_lock:
            if time.monotonic() >= _used + KEEP_SECONDS:
                _loaded.clear()
                _keeper = None
                break
    resident.give_back()


def _source_folders() -> list[Path]:
    folders = [Path(p).expanduser() for p in os.environ.get('LUMEN_DICTIONARY_DIRS', '').split(':') if p]
    return folders + [Path('/usr/share/dictd'), Path('/usr/local/share/dictd'),
                      Path.home() / '.local/share/dictd', Path('/opt/lumen-dictionary')]


def _fallback_folders() -> list[Path]:
    """The app's own eight-word glossary, used when no dictionary is installed."""
    root = Path(__file__).resolve().parent.parent
    app = 'LumenDictionary.app/Resources'
    return [root / 'opt' / app, Path('/opt') / app, root / 'build/dictionary' / app, root / 'dictionary']


def _open_databases(folders: list[Path]) -> list[_Database]:
    found: dict[str, _Database] = {}
    for folder in folders:
        try:
            indexes = sorted(folder.glob('*.index'))
        except OSError:
            continue
        for index in indexes:
            for suffix in ('.dict.dz', '.dict'):
                data = index.with_suffix('').with_name(index.name[:-len('.index')] + suffix)
                if index.stem in found:
                    break
                try:
                    key = tuple((str(p), s.st_ino, s.st_size, s.st_mtime_ns) for p in (index, data) for s in [p.stat()])
                    if key not in _loaded:
                        _loaded[key] = None  # Do not reread a damaged file on every lookup.
                        _loaded[key] = _Database(index.stem, index, data)
                except (OSError, ValueError, struct.error):
                    continue
                if _loaded[key] is not None:
                    found[index.stem] = _loaded[key]
    order = {name: i for i, name in enumerate(_PREFERRED)}
    return sorted(found.values(), key=lambda db: (order.get(db.id, len(order)), db.id))


def _databases() -> list[_Database]:
    global _used, _keeper
    with _load_lock:
        _used = time.monotonic()
        if _keeper is None:
            _keeper = threading.Thread(target=_let_go, name='dictionary-keeper', daemon=True)
            _keeper.start()
        found = _open_databases(_source_folders()) or _open_databases(_fallback_folders())
        for key in [k for k, db in _loaded.items() if db is not None and db not in found]:
            del _loaded[key]
        return found


def warm_offline_dictionary() -> None:
    """Read the indexes ahead of the first lookup. Safe on any thread."""
    _databases()


# ============================================================================
# Words
# ============================================================================

_LETTER = r'[^\W\d_]'
_TERM = re.compile(rf"{_LETTER}(?:{_LETTER}|['-])*(?: {_LETTER}(?:{_LETTER}|['-])*){{0,2}}")


def _one_line(value, limit: int) -> str:
    text = value if isinstance(value, str) else ''
    text = ''.join(' ' if c.isspace() else c for c in text
                   if c.isspace() or unicodedata.category(c) not in ('Cc', 'Cf', 'Cs', 'Co', 'Cn'))
    return ' '.join(text.split())[:limit].rstrip()


def clean_word(value) -> str:
    """One line without invisible characters, with typographic apostrophes made plain."""
    text = _one_line(value, MAX_WORD_CHARS + 1).translate({0x2018: "'", 0x2019: "'", 0x2010: '-', 0x2011: '-'})
    return '' if len(text) > MAX_WORD_CHARS else text


def lexical_term(value) -> str:
    """Return a one to three word term worth looking up unasked, or ''."""
    if not isinstance(value, str) or len(value) > 4 * MAX_TERM_CHARS or '\n' in value.strip():
        return ''
    term = clean_word(value)
    return term if len(term) <= MAX_TERM_CHARS and _TERM.fullmatch(_unaccented(term)) else ''


def _stems(word: str) -> list[tuple[str, str]]:
    """Likely base forms of the last word, best first, each with the part of speech it suggests.

    Keep in step with -[LMDictStore bestHeadwordFor:filterDictId:].
    """
    head, space, last = word.rpartition(' ')
    low, out = last.lower(), []

    def add(stem: str, speech: str = '') -> None:
        if len(stem) > 1:
            out.append((head + space + stem, speech))

    if low.endswith("'s"):
        add(last[:-2])
    elif low.endswith("s'"):
        add(last[:-1])
        add(last[:-2])
    elif low.endswith('ies'):
        add(last[:-3] + 'y')
        add(last[:-1])
    elif low.endswith('s') and not low.endswith('ss'):
        add(last[:-1])
        if low.endswith('es'):
            add(last[:-2])
    elif low.endswith('ied'):
        add(last[:-3] + 'y', 'verb')
    elif low.endswith(('ed', 'ing')):
        stem = last[:-2] if low.endswith('ed') else last[:-3]
        add(stem + 'e', 'verb')
        add(stem, 'verb')
        if len(stem) > 2 and stem[-1].lower() == stem[-2].lower():
            add(stem[:-1], 'verb')
    return out


# ============================================================================
# Reading an entry
# ============================================================================

_WN_SENSE = re.compile(r'^ {4,}(?:(n|v|adj|adv) )? *(\d+): ', re.M)
_WN_SPEECH = {'n': 'noun', 'v': 'verb', 'adj': 'adjective', 'adv': 'adverb'}
_GCIDE_HEAD = re.compile(r'(?P<word>[^\\\n]+?)\s*\\[^\\]*\\?\s*(?:\([^()]*(?:\([^()]*\)[^()]*)*\))?\s*,?\s*')
_GCIDE_SPEECH = re.compile(r'(n|v|a|adv|prep|conj|interj|pron)\.')
_GCIDE_SPEECH_NAMES = {'n': 'noun', 'v': 'verb', 'a': 'adjective', 'adv': 'adverb', 'prep': 'preposition',
                       'conj': 'conjunction', 'interj': 'interjection', 'pron': 'pronoun'}
_GCIDE_FORM = re.compile(r"(imp|p|pl|pret|comp|superl)\.[^.]*(?:\.[^.]*){0,4}? of ([A-Za-z'-]+)\.?$")
_GCIDE_TOKENS = {'eacute': 'é', 'egrave': 'è', 'ecirc': 'ê', 'eum': 'ë', 'aacute': 'á', 'agrave': 'à',
                 'acirc': 'â', 'aum': 'ä', 'oum': 'ö', 'ocirc': 'ô', 'uum': 'ü', 'ccedil': 'ç', 'ae': 'æ',
                 'oe': 'œ', 'deg': '°', 'frac12': '½', 'frac14': '¼', 'ntil': 'ñ', 'root': '√'}
_GCIDE_SOURCE = re.compile(r'[ \t]*\[(?:1913 Webster|Webster 1913 Suppl\.|WordNet [\d.]+|PJC|Century Dict[^\]]*)'
                           r'(?:\s*\+[^\]]*)?\]')


def _decode_tokens(text: str) -> str:
    return re.sub(r'\[([a-z0-9]+)\]', lambda m: _GCIDE_TOKENS.get(m[1], m[0]), text)


def _drop_brackets(text: str) -> str:
    before = None
    while before != text:
        before, text = text, re.sub(r'\[[^\[\]]*\]', '', text)
    return text


def _tidy(text: str) -> str:
    """Reduce one sense to its gloss: no markup, quotations or trailing punctuation."""
    text = ' '.join(_drop_brackets(text).replace('{', '').replace('}', '').split())
    text = re.split(r'[;:,]?\s+(?:"|--)|;\s+as,', text, maxsplit=1)[0]
    while True:
        shorter = re.sub(r'^(?:\([^()]*\)|\d+\.)\s*', '', text)
        if shorter == text or not shorter:
            break
        text = shorter
    text = re.sub(r'\s+([,;.])', r'\1', text).strip(' ,;.')
    return text[:1].upper() + text[1:]


def _wordnet_senses(body: str) -> list[tuple[str, str]]:
    marks, senses, speech = list(_WN_SENSE.finditer(body)), [], ''
    for mark, following in zip(marks, [*marks[1:], None]):
        speech = _WN_SPEECH.get(mark[1], speech)
        senses.append((speech, _tidy(body[mark.end():following.start() if following else None])))
    return senses


def _gcide_sense(body: str, headword: str) -> tuple[str, str]:
    text = _decode_tokens(body)
    if ' ' in headword:  # A phrase sits inside the article of its main word.
        phrase = r'\s+'.join(map(re.escape, headword.split()))
        inner = re.search(rf'\{{{phrase}\}}(?:\s*\([^()]*\))?,\s+(.+?)(?:\n\s*\n|\Z)', text, re.S | re.I)
        if inner:
            return '', _tidy(inner[1])
    text = _drop_brackets(text)
    head = _GCIDE_HEAD.match(text)
    rest = text[head.end():] if head else text.partition('\n')[2]
    speech = _GCIDE_SPEECH.match(rest)
    name = _GCIDE_SPEECH_NAMES[speech[1]] if speech else ''
    form = ' '.join(re.sub(r'[{}]', '', rest[speech.end() if speech else 0:]).split()).strip(', ')
    if _GCIDE_FORM.match(form):
        return name, form
    if speech or '\n' in rest.strip():
        rest = rest.partition('\n')[2]
    first = re.search(r'^\s*1\.\s', rest, re.M)
    if first:
        rest = rest[first.end():]
    rest = re.split(r'\n\s*\n(?=\s*\S)|\n\s*(?:\d+\.|\([b-z]\))\s', rest.strip(), maxsplit=1)[0]
    return name, _tidy(rest)


def _senses(row: dict) -> list[tuple[str, str]]:
    """(part of speech, gloss) pairs, the main one first."""
    body = row['body']
    found = _wordnet_senses(body)
    if not found:
        found = [_gcide_sense(body, row['headword'])] if '\\' in body.partition('\n')[0] else \
            [('', _tidy(body.partition('\n')[2] or body))]
    return [sense for sense in found if sense[1]]


def _base_form(rows: list[dict]) -> tuple[str, str]:
    """GCIDE lists forms such as “ran” and “mice” by pointing at their main word.

    Return that word and its part of speech when nothing else defines the form.
    """
    target = speech = ''
    for row in rows:
        if row['db'].id != 'gcide' or ' ' in row['headword']:
            return '', ''
        head = _GCIDE_HEAD.match(row['body'])
        word = head['word'].strip() if head else row['headword']
        name, gloss = _gcide_sense(row['body'], row['headword'])
        form = _GCIDE_FORM.match(gloss)
        if form:
            word, name = form[2], 'noun' if form[1] == 'pl' else name or 'verb'
        elif word.casefold() == row['headword'].casefold():
            return '', ''
        if not target:
            target, speech = word, name
    return target, speech


def _readable(row: dict) -> str:
    """The whole entry as plain text, without cross-reference braces and source tags."""
    text = row['body']
    if '\\' in text.partition('\n')[0]:
        text = _decode_tokens(_GCIDE_SOURCE.sub('', text))
        text = re.sub(r'\\[^\\\n]*\\\s*(?:\([^()]*\))?', '', text, count=1).replace(' ,', ',')
    text = re.sub(r'\n\s*\n+', '\n\n', text.replace('{', '').replace('}', '')).strip()
    return text if len(text) <= MAX_DEFINITION_CHARS else text[:MAX_DEFINITION_CHARS].rstrip() + '…'


def _shorten(text: str, limit: int) -> str:
    if len(text) <= limit:
        return text
    return text[:limit - 1].rsplit(' ', 1)[0].rstrip(' ,;.') + '…'


def lookup_offline_dictionary(word: str, *, max_definitions: int = 5) -> dict:
    """Define `word` from the dictionaries on this computer.

    Falls back from an inflected form to its base form. `summary_one_line` is the part of
    speech and first gloss. `entries` holds the full text from each dictionary.
    """
    term = clean_word(word)
    result = {'ok': True, 'word': term, 'headword': '', 'found': False, 'inflected': False,
              'part_of_speech': '', 'summary_one_line': '', 'entries': []}
    if not term:
        return result
    limit = max(1, min(MAX_DEFINITIONS, int(max_definitions)))
    databases = _databases()

    def find(key: str) -> list[dict]:
        return [row for db in databases for row in db.lookup(key, MAX_DEFINITIONS)]

    rows, speech, bare = find(term), '', _unaccented(term)
    if not rows and bare != term:
        rows = find(bare)
    if rows:
        base, form = _base_form(rows)
        if base and (base_rows := find(base)):
            rows, speech, result['inflected'] = base_rows, form, True
    else:
        for stem, form in _stems(term) + (_stems(bare) if bare != term else []):
            if rows := find(stem):
                speech, result['inflected'] = form, True
                break
    if not rows:
        return result

    # GCIDE capitalizes every headword, so prefer another source or the word as typed.
    headword = next((row['headword'] for row in rows if row['db'].id != 'gcide'), '')
    if not headword:
        headword = term if not result['inflected'] else rows[0]['headword']
        if result['inflected'] and term[:1].islower():
            headword = headword[:1].lower() + headword[1:]
    entries, main = [], None
    for row in rows:
        for sense in _senses(row):
            # Prefer the form's own part of speech, then a gloss over a bare “See Thee”.
            score = (bool(speech) and sense[0] == speech, not re.match(r'See (?:\w+\W*){1,3}$', sense[1]))
            if main is None or score > main[0]:
                main = score, sense
        entries.append({'database': row['db'].name, 'headword': row['headword'], 'definition': _readable(row)})
    result.update(headword=headword, found=True, entries=entries[:limit])
    if main:
        result['part_of_speech'] = main[1][0]
        result['summary_one_line'] = _shorten(' · '.join(filter(None, main[1])), MAX_SUMMARY_CHARS)
    return result


# ============================================================================
# Fonts
# ============================================================================

_FONT_KEYS = ('family', 'style', 'weight', 'slant', 'spacing', 'lang', 'file')
_FONT_FORMAT = '\x1f'.join('%{' + key + '}' for key in _FONT_KEYS) + '\x1e'
_FONT_CACHE_SECONDS = 5.0
_font_cache: tuple[float, list[dict]] = (0.0, [])
CATEGORIES = ('sans-serif', 'serif', 'monospace', 'display')
_CSS_GENERIC = {'sans-serif': 'sans-serif', 'serif': 'serif', 'monospace': 'monospace', 'display': 'system-ui'}

# Keep in step with -[LFTypefaceFamily finalizeSorting] in fonts/FontCatalog.m.
_MONO = ('mono', 'courier', 'console', 'code', 'typewriter')
_DISPLAY = ('display', 'script', 'chancery', 'dingbat', 'symbol', 'emoji', 'z003', 'd050')
_SERIF = ('bookman', 'roman', 'times', 'garamond', 'palatino', 'charter', 'p052', 'c059', 'century', 'georgia')
_SANS = ('sans', 'inter', 'gothic', 'helvetica', 'arial', 'cantarell', 'roboto', 'ubuntu', 'noto', 'liberation',
         'nimbus')
_WEIGHTS = ((0, 'Thin'), (40, 'ExtraLight'), (50, 'Light'), (75, 'Book'), (80, 'Regular'), (100, 'Medium'),
            (180, 'SemiBold'), (200, 'Bold'), (205, 'ExtraBold'))
_SCRIPTS = (('Latin', 'en'), ('Greek', 'el'), ('Cyrillic', 'ru'), ('Arabic', 'ar'), ('Hebrew', 'he'),
            ('Armenian', 'hy'), ('Georgian', 'ka'), ('Devanagari', 'hi'), ('Bengali', 'bn'), ('Tamil', 'ta'),
            ('Thai', 'th'), ('Lao', 'lo'), ('Khmer', 'km'), ('Ethiopic', 'am'), ('Han (Simplified)', 'zh-cn'),
            ('Han (Traditional)', 'zh-tw'), ('Japanese', 'ja'), ('Korean', 'ko'))


def _category(name: str, monospace: bool) -> str:
    low = name.casefold()

    def has(words) -> bool:
        return any(word in low for word in words)

    if monospace or has(_MONO):
        return 'monospace'
    if has(_DISPLAY):
        return 'display'
    if ('serif' in low and 'sans' not in low) or has(_SERIF):
        return 'serif'
    return 'sans-serif' if has(_SANS) else 'display'


def _integer(value: str, fallback: int) -> int:
    try:
        return int(float(value.split(',')[0].strip('[').split(' ')[0]))
    except ValueError:
        return fallback


def _weight_name(weight: int) -> str:
    return next((name for limit, name in _WEIGHTS if weight <= limit), 'Black')


def _shown_font_path(path: str) -> str:
    """A path inside the usual font folders, or '' for a file somewhere private."""
    if path.startswith(('/usr/share/fonts/', '/usr/local/share/fonts/')):
        return path
    home = str(Path.home())
    if path.startswith((f'{home}/.local/share/fonts/', f'{home}/.fonts/')):
        return '~' + path[len(home):]
    return ''


def _font_families() -> list[dict]:
    global _font_cache
    made, families = _font_cache
    if families and time.monotonic() - made < _FONT_CACHE_SECONDS:
        return families
    try:
        listing = subprocess.run(['fc-list', '--format', _FONT_FORMAT], stdin=subprocess.DEVNULL, timeout=15,
                                 stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True).stdout
    except (OSError, subprocess.SubprocessError) as error:
        raise RuntimeError('The installed fonts could not be read.') from error
    grouped: dict[str, dict] = {}
    for record in listing.decode('utf-8', 'replace').split('\x1e'):
        values = record.split('\x1f')
        if len(values) != len(_FONT_KEYS):
            continue
        face = dict(zip(_FONT_KEYS, values))
        name = _one_line(face['family'].split(',')[0].replace('\\', ''), 200)
        if not name:
            continue
        family = grouped.setdefault(name, {'styles': {}, 'weights': {}, 'languages': set(), 'files': set(),
                                           'monospace': False, 'user': False})
        weight, slant = _integer(face['weight'], 80), _integer(face['slant'], 0)
        style = _one_line(face['style'].split(',')[0], 100) or 'Regular'
        family['styles'].setdefault(style, (weight, slant, style))
        family['weights'][_weight_name(weight)] = weight
        family['monospace'] |= _integer(face['spacing'], 0) >= 100
        family['languages'].update(filter(None, face['lang'].split('|')))
        shown = _shown_font_path(face['file'])
        family['files'].add(shown)
        family['user'] |= shown.startswith('~')
    families = []
    for name in sorted(grouped, key=str.casefold):
        found = grouped[name]
        category = _category(name, found['monospace'])
        quoted = name.replace('\\', '\\\\').replace('"', '\\"')
        families.append({
            'family': name, 'category': category,
            'styles': [style for _, _, style in sorted(found['styles'].values())],
            'weights': sorted(found['weights'], key=found['weights'].get),
            'spacing': 'monospace' if found['monospace'] else 'proportional',
            'scripts': [script for script, language in _SCRIPTS if language in found['languages']],
            'languages': sorted(found['languages']),
            'css_family': f'"{quoted}", {_CSS_GENERIC[category]}', 'appkit_family': name,
            'user_installed': found['user'], 'files': sorted(filter(None, found['files'])),
        })
    _font_cache = (time.monotonic(), families)
    return families


_LISTED_KEYS = ('family', 'category', 'styles', 'spacing', 'scripts', 'css_family', 'user_installed')


def list_installed_font_families(query: str = '', *, category: str = '', limit: int = 40) -> list[dict]:
    """Return installed families whose name, style, script or category holds every word of `query`."""
    wanted = _one_line(category, 40).casefold().replace(' ', '-')
    wanted = {'sans': 'sans-serif', 'mono': 'monospace'}.get(wanted, wanted)
    if wanted and wanted not in CATEGORIES:
        raise ValueError(f"Choose a category from {', '.join(CATEGORIES)}.")
    words = _one_line(query, 200).casefold().split()
    rows = []
    for family in _font_families():
        described = ' '.join((family['family'], family['category'], family['spacing'],
                              *family['styles'], *family['scripts'])).casefold()
        if (not wanted or family['category'] == wanted) and all(word in described for word in words):
            rows.append(family)
    phrase = ' '.join(words)
    rows.sort(key=lambda f: (f['family'].casefold() != phrase, phrase not in f['family'].casefold()))
    return [{key: row[key] for key in _LISTED_KEYS} for row in rows[:max(1, min(MAX_FAMILIES, int(limit)))]]


def inspect_font_family(family: str) -> dict:
    """Describe one installed family by its name, ignoring case and spaces."""
    def key(name: str) -> str:
        return ''.join(name.casefold().split())

    name = _one_line(family, 200)
    if not name:
        raise ValueError('Give the name of a font family.')
    found = next((f for f in _font_families() if key(f['family']) == key(name)), None)
    if found is None:
        similar = [f['family'] for f in _font_families() if key(name) in key(f['family'])][:5]
        return {'ok': False, 'family': name, 'similar': similar,
                'error': f'No installed font family is named “{name}”.'}
    return {'ok': True, **found}


def sanitize_sample_text(value) -> str:
    return _one_line(value, MAX_SAMPLE_CHARS)


# ============================================================================
# Desktop MCP tools
# ============================================================================

def _schema(properties: dict | None = None, required: list[str] | None = None) -> dict:
    return {'type': 'object', 'properties': properties or {}, 'required': required or [],
            'additionalProperties': False}


_WORD = {'type': 'string', 'maxLength': MAX_WORD_CHARS, 'description': 'A word or short phrase.'}
_FAMILY = {'type': 'string', 'description': 'Family name, such as DejaVu Serif.'}

REFERENCE_MCP_TOOLS: list[dict] = [
    {
        'name': 'dictionary_get_active_window',
        'tier': TIER_READ,
        'description': 'Inspect the open Dictionary window: tab, chosen source, headword, match count and the text of '
                       'the definition on screen.',
        'inputSchema': _schema(),
    },
    {
        'name': 'dictionary_lookup',
        'tier': TIER_READ,
        'description': 'Define an English word from the WordNet and GCIDE dictionaries on this computer. Works offline '
                       'and when Dictionary is closed. Plurals and verb forms find their base word.',
        'inputSchema': _schema({
            'word': _WORD,
            'max_definitions': {'type': 'integer', 'minimum': 1, 'maximum': MAX_DEFINITIONS, 'default': 5},
        }, ['word']),
    },
    {
        'name': 'dictionary_open_word',
        'tier': TIER_DRAFT,
        'description': 'Show a word in the Dictionary window.',
        'inputSchema': _schema({'word': _WORD}, ['word']),
    },
    {
        'name': 'fonts_get_active_window',
        'tier': TIER_READ,
        'description': 'Inspect the open Fonts window: collection, search, sample text and the selected family with '
                       'its styles.',
        'inputSchema': _schema(),
    },
    {
        'name': 'fonts_list_families',
        'tier': TIER_READ,
        'description': 'List font families installed on this computer with their styles, spacing, scripts and CSS name. '
                       'Works when Fonts is closed.',
        'inputSchema': _schema({
            'query': {'type': 'string', 'description': 'Words from the family name, style, script or category.'},
            'category': {'type': 'string', 'enum': list(CATEGORIES)},
            'limit': {'type': 'integer', 'minimum': 1, 'maximum': MAX_FAMILIES, 'default': 40},
        }),
    },
    {
        'name': 'fonts_inspect_family',
        'tier': TIER_READ,
        'description': 'Describe one installed font family: styles, weights, spacing, scripts, languages, files and the '
                       'names to use in CSS and AppKit.',
        'inputSchema': _schema({'family': _FAMILY}, ['family']),
    },
    {
        'name': 'fonts_open_specimen',
        'tier': TIER_DRAFT,
        'description': 'Show a font family in the Fonts window, optionally with your own sample text and size. '
                       'Installs and changes nothing.',
        'inputSchema': _schema({
            'family': _FAMILY,
            'sample_text': {'type': 'string', 'maxLength': MAX_SAMPLE_CHARS, 'description': 'One line to preview.'},
            'size': {'type': 'integer', 'minimum': MIN_SPECIMEN_SIZE, 'maximum': MAX_SPECIMEN_SIZE},
        }, ['family']),
    },
]


def _show(app: str, bus: str, operation: str, request: dict, argv: list[str], *, perform, launch) -> dict:
    """Ask the running app, then bring it forward. Start it with `argv` when it is closed."""
    reply = perform(bus, operation, request)
    if not isinstance(reply, dict):
        if launch(app, argv) is False:
            return {'ok': False, 'error': f'{app} is not available in this session.'}
        return {**request, 'ok': True, 'launched': True}
    launch(app, [])
    if not reply.get('ok'):
        return {'ok': False, 'error': str(reply.get('error') or f'{app} refused the request.')}
    return {**request, **reply}


def _open_word(word: str, *, perform, launch) -> dict:
    word = clean_word(word)
    if not word:
        raise ValueError('Give a word to look up.')
    known = lookup_offline_dictionary(word, max_definitions=1)
    target = known['headword'] or word
    reply = _show('Dictionary', DICTIONARY_BUS, 'open_word', {'word': target}, ['-Define', target],
                  perform=perform, launch=launch)
    if reply['ok']:
        reply.setdefault('found', known['found'])
    return reply


def _open_specimen(args: dict, *, perform, launch) -> dict:
    found = inspect_font_family(args.get('family'))
    if not found['ok']:
        return {key: found[key] for key in ('ok', 'error', 'similar')}
    request: dict = {'family': found['family']}
    argv = ['-SelectFamily', found['family']]
    sample = sanitize_sample_text(args.get('sample_text'))
    if sample:
        request['sample_text'] = sample
        argv += ['-SampleText', sample]
    size = args.get('size')
    if size is not None:
        if isinstance(size, bool) or not isinstance(size, (int, float)):
            raise ValueError('size must be a number.')
        request['size'] = round(max(MIN_SPECIMEN_SIZE, min(MAX_SPECIMEN_SIZE, size)))
        argv += ['-SpecimenSize', str(request['size'])]
    return _show('Fonts', FONTS_BUS, 'open_specimen', request, argv, perform=perform, launch=launch)


def dispatch_reference_mcp_tool(name: str, args: dict | None, *, get_context, perform, launch,
                                is_locked=lambda: False) -> dict:
    """Run one Dictionary or Fonts tool.

    `get_context(bus)` and `perform(bus, operation, args)` reach the live app and return
    None when it is not running. `launch(app, argv)` opens it, or only brings it forward
    when `argv` is empty. It returns False only when the app is not available, so do not
    pass on the result of `Desktop.open`, which is always False.
    """
    if is_locked():
        raise PermissionError('Session is locked.')
    args = dict(args or {})
    if name in ('dictionary_get_active_window', 'fonts_get_active_window'):
        return get_context(DICTIONARY_BUS if name.startswith('dictionary') else FONTS_BUS) or {'running': False}
    if name == 'dictionary_lookup':
        if not clean_word(args.get('word')):
            raise ValueError('Give a word to look up.')
        limit = args.get('max_definitions')
        return lookup_offline_dictionary(args['word'], max_definitions=5 if limit is None else limit)
    if name == 'dictionary_open_word':
        return _open_word(args.get('word'), perform=perform, launch=launch)
    if name == 'fonts_list_families':
        limit = args.get('limit')
        rows = list_installed_font_families(args.get('query') or '', category=args.get('category') or '',
                                            limit=40 if limit is None else limit)
        return {'ok': True, 'count': len(rows), 'families': rows}
    if name == 'fonts_inspect_family':
        return inspect_font_family(args.get('family'))
    if name == 'fonts_open_specimen':
        return _open_specimen(args, perform=perform, launch=launch)
    raise ValueError(f'Unknown reference tool: {name}')


# ============================================================================
# Outcome chips
# ============================================================================

def dictionary_outcome(word: str) -> dict:
    return {'label': f'Open “{word}” in Dictionary', 'action': 'open_dictionary', 'app': 'Dictionary',
            'word': word, 'icon': 'document'}


def outcomes_for_reference_mcp_tool(name: str, args: dict | None, result: dict) -> list[dict]:
    """One-click follow-ups for a finished call. Only offer words and fonts that exist here."""
    if not isinstance(result, dict) or result.get('ok') is False:
        return []
    args = args or {}
    if name in ('dictionary_lookup', 'dictionary_open_word'):
        word = clean_word(result.get('headword') or result.get('word'))
        return [dictionary_outcome(word)] if word and result.get('found') else []
    if name in ('fonts_inspect_family', 'fonts_open_specimen'):
        families = [result.get('family')]
    elif name == 'fonts_list_families' and args.get('query'):
        families = [row.get('family') for row in result.get('families') or ()][:3]
    else:
        return []
    chips = []
    for family in filter(None, families):
        chip = {'label': f'Open {family} in Fonts', 'action': 'open_fonts', 'app': 'Fonts',
                'family': family, 'icon': 'document'}
        if name == 'fonts_open_specimen':
            chip.update({key: result[key] for key in ('sample_text', 'size') if result.get(key)})
        chips.append(chip)
    return chips


def activate_reference_outcome(outcome: dict, *, perform, launch, is_locked=lambda: False) -> dict:
    """Open the word or font family behind a chip or search row that the person chose."""
    if is_locked():
        raise RuntimeError('Session is locked.')
    action = outcome.get('action') if isinstance(outcome, dict) else None
    try:
        if action == 'open_dictionary':
            reply = _open_word(outcome.get('word'), perform=perform, launch=launch)
        elif action == 'open_fonts':
            reply = _open_specimen(outcome, perform=perform, launch=launch)
        else:
            return {'ok': False, 'error': 'Invalid outcome action.'}
    except (RuntimeError, ValueError) as error:
        reply = {'ok': False, 'error': str(error)}
    return {**reply, 'action': action}
