#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Which apps open a kind of file, best first.

Two sources answer. The table in open/kinds.json names one well-known app
for each common kind, in words written for LumenStep, and works on a
computer that has never been online. Debian's app catalog fills in the rest:
APT keeps it beside the package lists once the appstream package is
installed, as one file per source (the format Debian calls DEP-11), and it
says for each app which kinds of file it opens. The catalog's icons come the
same way with apt-config-icons.

Nothing here installs, downloads or changes anything. Standard library only:
the catalog files are read with the small reader below, which knows the one
shape Debian's generator writes.
"""
import argparse
import glob
import gzip
import hashlib
import json
import os
import re
import sys
import tarfile

LISTS = '/var/lib/apt/lists'
ICONS = '/var/lib/swcatalog/icons'
MIME = '/usr/share/mime'
INDEX_VERSION = 2
ICON_SIZES = ('64x64', '128x128', '48x48')

# An app from another desktop that only manages files, or one that opens a
# kind because the file happens to be an archive or text underneath.
NEVER = {'FileManager'}
UNDERNEATH = {'Archiving', 'Compression', 'TextEditor'}
FAMILIES = {
    'image/': ('Graphics', 'Photography'),
    'audio/': ('Audio', 'AudioVideo'),
    'video/': ('Video', 'AudioVideo'),
}


def default_table():
    here = os.path.dirname(os.path.abspath(__file__))
    for path in (os.path.join(here, 'kinds.json'), os.path.join(here, '..', 'open', 'kinds.json'),
                 '/usr/lib/lumenstep/opt/LumenOpen.app/Resources/kinds.json'):
        if os.path.isfile(path):
            return path
    return ''


def load_table(path):
    with open(path, encoding='utf-8') as source:
        return json.load(source)


class Types:
    """Other names for a type and what it inherits from, as the system records them."""

    def __init__(self, root=MIME):
        self.same = {}
        self.parents = {}
        for name, into in (('aliases', self.same), ('subclasses', self.parents)):
            try:
                with open(os.path.join(root, name), encoding='utf-8') as source:
                    for line in source:
                        pair = line.split()
                        if len(pair) == 2:
                            into.setdefault(pair[0], set()).add(pair[1])
            except OSError:
                pass

    def names(self, kind):
        """The type under every name it goes by."""
        found = {kind} | self.same.get(kind, set())
        for alias, real in self.same.items():
            if found & real:
                found.add(alias)
        return found

    def is_a(self, kind, parent):
        seen, queue = set(), list(self.names(kind))
        wanted = self.names(parent)
        while queue:
            name = queue.pop()
            if name in wanted:
                return True
            if name in seen:
                continue
            seen.add(name)
            for up in self.parents.get(name, ()):
                queue.extend(self.names(up))
        return False


def kind_for(mime, table, types):
    """The table's kind for a type, or None when it is one of the long tail."""
    names = types.names(mime)
    for kind in table.get('kinds', []):
        if names & set(kind.get('types', [])):
            return kind
        if any(types.is_a(mime, parent) for parent in kind.get('parents', [])):
            return kind
    for kind in table.get('kinds', []):
        prefix = kind.get('prefix')
        if prefix and any(name.startswith(prefix) for name in names):
            return kind
    return None


# ---- Debian's catalog -------------------------------------------------------

_SECTION = re.compile(r'^([A-Za-z][\w-]*):(?: (.*))?\n((?:(?:[ -].*)?\n)*)', re.M)
_ESCAPES = {'n': '\n', 't': '\t', '"': '"', '\\': '\\', '/': '/', ' ': ' ', '_': '\u00a0',
            '0': '\0', 'r': '\r', 'e': '\x1b', 'N': '\u0085', 'L': '\u2028', 'P': '\u2029'}


def _unescape(text):
    def one(match):
        code = match.group(1)
        if code[0] in 'xuU':
            return chr(int(code[1:], 16))
        return _ESCAPES.get(code, code)
    return re.sub(r'\\(x[0-9A-Fa-f]{2}|u[0-9A-Fa-f]{4}|U[0-9A-Fa-f]{8}|.)', one, text)


def _scalar(text):
    text = text.strip()
    if len(text) >= 2 and text[0] == text[-1] == "'":
        return text[1:-1].replace("''", "'")
    if len(text) >= 2 and text[0] == text[-1] == '"':
        return _unescape(text[1:-1])
    return text


def _value(lines, start, indent):
    """A value that may run on over deeper lines, folded the way YAML folds."""
    parts = [lines[start].split(':', 1)[1].strip()]
    for line in lines[start + 1:]:
        if line.strip() and len(line) - len(line.lstrip(' ')) <= indent:
            break
        parts.append(line.strip())
    while parts and not parts[-1]:
        parts.pop()
    text = ''
    for index, part in enumerate(parts):
        if not index:
            text = part
        elif not part:
            text += '\n'
        else:
            text += part if text.endswith('\n') else ' ' + part
    if text[:1] == '"':
        text = re.sub(r'\\ ?$', '', text)
    return _scalar(text)


def _translated(body, languages):
    lines = body.split('\n')
    found = {}
    for index, line in enumerate(lines):
        if line.startswith('  ') and not line.startswith('   ') and ':' in line:
            key = line[2:].split(':', 1)[0]
            if key in languages and key not in found:
                found[key] = _value(lines, index, 2)
    for language in languages:
        if found.get(language):
            return found[language]
    return ''


def _items(body, under=None):
    """The entries of a list, either at the top or under one indented key."""
    items, inside = [], under is None
    for line in body.split('\n'):
        if under is not None and line.startswith('  ') and not line.startswith('  -') \
                and not line.startswith('   '):
            inside = line.strip() == under + ':'
            continue
        if inside and line.lstrip(' ').startswith('- ') and len(line) - len(line.lstrip(' ')) <= 2:
            items.append(_scalar(line.lstrip(' ')[2:]))
    return items


def _icons(body):
    icons, inside, current = [], False, None
    for line in body.split('\n'):
        if line.startswith('  ') and not line.startswith('   ') and not line.startswith('  -'):
            inside = line.strip() == 'cached:'
            continue
        if not inside:
            continue
        text = line.strip()
        if text.startswith('- '):
            current = {}
            icons.append(current)
            text = text[2:]
        if current is not None and ':' in text:
            key, value = text.split(':', 1)
            current[key.strip()] = _scalar(value)
    return [(icon.get('name', ''), int(icon.get('width') or 0), int(icon.get('scale') or 1))
            for icon in icons if icon.get('name')]


def read_catalog(text, languages=('C',), *, all_apps=False):
    """Read desktop apps, normally only those that say which files they open."""
    apps, origin = [], ''
    for chunk in re.split(r'^---[ \t]*\n', text, flags=re.M):
        if not origin:
            match = re.search(r'^Origin: (.*)$', chunk, re.M)
            if match and 'File: DEP-11' in chunk:
                origin = _scalar(match.group(1))
                continue
        if '\nType: desktop-application\n' not in '\n' + chunk:
            continue
        # Store also needs identities for apps without a document type, such
        # as calculators and games, to group their editions across sources.
        if not all_apps and '  mediatypes:\n' not in chunk:
            continue
        app = {'origin': origin, 'types': []}
        for match in _SECTION.finditer(chunk):
            key, inline, body = match.group(1), match.group(2), match.group(3)
            if key in ('ID', 'Package') and inline:
                app[key.lower()] = _scalar(inline)
            elif key == 'Name':
                app['name'] = _translated(body, languages)
            elif key == 'Summary':
                app['summary'] = _translated(body, languages)
            elif key == 'Categories':
                app['categories'] = _items(body)
            elif key == 'Icon':
                app['icons'] = _icons(body)
            elif key == 'Launchable':
                ids = _items(body, 'desktop-id')
                app['desktop'] = ids[0] if ids else ''
            elif key == 'Provides':
                app['types'] = _items(body, 'mediatypes')
        if app.get('id') and app.get('package') and app.get('name') and (all_apps or app['types']):
            apps.append(app)
    return apps


def catalog_files(lists=LISTS):
    return sorted(glob.glob(os.path.join(lists, '*_dep11_Components-*.yml.gz'))
                  + glob.glob(os.path.join(lists, '*_dep11_Components-*.yml')))


def _read(path):
    opener = gzip.open if path.endswith('.gz') else open
    with opener(path, 'rt', encoding='utf-8', errors='replace') as source:
        return source.read()


def languages():
    """Catalog language tags to try for this session, then the untranslated text."""
    tags = []
    for name in ('LC_ALL', 'LC_MESSAGES', 'LANG'):
        value = os.environ.get(name, '')
        if value:
            value = value.split('.')[0].split('@')[0]
            if value not in ('C', 'POSIX'):
                tags += [value.replace('_', '-'), value.split('_')[0]]
            break
    return tuple(tags) + ('C',)


def load_catalog(lists=LISTS, cache=None, tags=None, *, all_apps=False):
    """Every app in the catalog files with the kinds it opens, kept in a private index.

    Reading 20 MB takes about a second, so the answer is saved and used again
    until one of the files changes.
    """
    tags = tuple(tags or languages())
    files = catalog_files(lists)
    stamp = [INDEX_VERSION, list(tags)]
    for path in files:
        try:
            status = os.stat(path)
        except OSError:
            continue
        stamp.append([path, status.st_mtime_ns, status.st_size])
    index = os.path.join(cache, 'apps.json' if all_apps else 'app-kinds.json') if cache else ''
    if index:
        try:
            with open(index, encoding='utf-8') as source:
                saved = json.load(source)
            if saved.get('stamp') == stamp:
                return saved['apps'], bool(files)
        except (OSError, ValueError, KeyError):
            pass
    apps = []
    for path in files:
        try:
            apps += read_catalog(_read(path), tags, all_apps=all_apps)
        except (OSError, EOFError, ValueError):
            continue
    if index and files:
        try:
            os.makedirs(cache, mode=0o700, exist_ok=True)
            partial = index + '.part'
            with open(partial, 'w', encoding='utf-8') as out:
                json.dump({'stamp': stamp, 'apps': apps}, out)
            os.replace(partial, index)
        except OSError:
            pass
    return apps, bool(files)


# ---- Icons ------------------------------------------------------------------

def _icon_on_disk(app, icons):
    for size in ICON_SIZES:
        width = int(size.split('x')[0])
        for name, icon_width, scale in app.get('icons', []):
            if icon_width == width and scale == 1:
                path = os.path.join(icons, app.get('origin', ''), size, name)
                if app.get('origin') and os.path.isfile(path):
                    return path
    return ''


def find_icons(apps, icons=ICONS, lists=LISTS, cache=None):
    """A picture file for each app that has one, keyed by package.

    The catalog's pictures are unpacked for every app when the package lists
    are refreshed. When that has not happened, take the few wanted out of
    the archive APT downloaded.
    """
    found, wanted = {}, {}
    for app in apps:
        path = _icon_on_disk(app, icons)
        if path:
            found[app['package']] = path
            continue
        for name, width, scale in app.get('icons', []):
            if width == 64 and scale == 1:
                wanted[name] = app
    if not wanted or not cache:
        return found
    folder = os.path.join(cache, 'icons')
    for archive in sorted(glob.glob(os.path.join(lists, '*_dep11_icons-64x64.tar.gz'))):
        missing = {}
        for name, app in wanted.items():
            digest = hashlib.sha256((archive + '\0' + name).encode()).hexdigest()[:24]
            path = os.path.join(folder, digest + '.png')
            if os.path.isfile(path):
                found.setdefault(app['package'], path)
            else:
                missing[name] = (app, path)
        if not missing:
            continue
        try:
            with tarfile.open(archive, 'r:gz') as bundle:
                for member in bundle:
                    name = os.path.basename(member.name)
                    if name not in missing or not member.isfile() or member.size > 1 << 20:
                        continue
                    app, path = missing.pop(name)
                    data = bundle.extractfile(member).read()
                    if not data.startswith(b'\x89PNG'):
                        continue
                    os.makedirs(folder, mode=0o700, exist_ok=True)
                    with open(path + '.part', 'wb') as out:
                        out.write(data)
                    os.replace(path + '.part', path)
                    found.setdefault(app['package'], path)
                    if not missing:
                        break
        except (OSError, tarfile.TarError, EOFError):
            continue
    return found


# ---- The answer -------------------------------------------------------------

def apps_for(mime, table, types, catalog, limit=8):
    """Apps that open the type, best first.

    The table's apps lead, in the table's words. Then come the catalog's
    apps that name the type, nearest to the kind first, and among equals the
    ones that open more of the kind's spellings. An app that only reaches the
    type through what the file is underneath is left out, and so is one the
    table names under the kind's "not", so the list may be empty.
    """
    names = types.names(mime)
    kind = kind_for(mime, table, types)
    by_package = {}
    for app in catalog:
        by_package.setdefault(app['package'], app)
    chosen, seen = [], set()
    for package in (kind or {}).get('apps', []):
        words = table.get('apps', {}).get(package)
        if not words or package in seen:
            continue
        seen.add(package)
        known = by_package.get(package, {})
        chosen.append({
            'package': package, 'name': words['name'], 'summary': words.get('summary', ''),
            'desktop': words.get('desktop') or known.get('desktop', ''),
            'curated': True, 'listed': bool(known), '_app': known,
        })

    claimers = [app for app in catalog if names & set(app['types'])]
    underneath = [app for app in claimers if UNDERNEATH & set(app.get('categories', []))]
    keep_underneath = claimers and len(underneath) * 2 >= len(claimers)
    wanted = list((kind or {}).get('categories', []))
    if not wanted:
        for prefix, family in FAMILIES.items():
            if any(name.startswith(prefix) for name in names):
                wanted = list(family)
    family = set((kind or {}).get('types', []))
    ranked = []
    for app in claimers:
        categories = app.get('categories', [])
        if NEVER & set(categories) or app['package'] in (kind or {}).get('not', []):
            continue
        if UNDERNEATH & set(categories) and not keep_underneath:
            continue
        rank = min([wanted.index(c) for c in categories if c in wanted] or [len(wanted)])
        if kind and rank == len(wanted):
            continue
        maintained = 0 if not app['id'].endswith('.desktop') or app['id'].count('.') > 1 else 1
        # An app that opens the kind's other spellings too is made for the
        # kind. One that names a single spelling only reads it in passing.
        breadth = -len(family & set(app['types']))
        ranked.append((rank, breadth, maintained, app['name'].lower(), app['id'], app))
    for _rank, _breadth, _maintained, _name, _id, app in sorted(ranked, key=lambda entry: entry[:5]):
        if app['package'] in seen:
            continue
        seen.add(app['package'])
        chosen.append({
            'package': app['package'], 'name': app['name'], 'summary': app.get('summary', ''),
            'desktop': app.get('desktop', ''), 'curated': False, 'listed': True, '_app': app,
        })
    return kind, chosen[:max(0, limit)]


def answer(mime, table_path='', lists=LISTS, icons=ICONS, mime_root=MIME, cache=None, limit=8):
    table = load_table(table_path or default_table())
    types = Types(mime_root)
    catalog, present = load_catalog(lists, cache)
    kind, chosen = apps_for(mime, table, types, catalog, limit)
    pictures = find_icons([entry['_app'] for entry in chosen if entry['_app']], icons, lists, cache)
    for entry in chosen:
        entry.pop('_app')
        entry['icon'] = pictures.get(entry['package'], '')
    return {'type': mime, 'kind': kind['id'] if kind else '', 'catalog': present, 'apps': chosen}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--type', required=True, help='the kind of file, as the system names it')
    parser.add_argument('--limit', type=int, default=8)
    parser.add_argument('--table', default='')
    parser.add_argument('--lists', default=os.environ.get('LUMEN_STORE_APT_LISTS', LISTS))
    parser.add_argument('--icons', default=os.environ.get('LUMEN_STORE_CATALOG_ICONS', ICONS))
    parser.add_argument('--mime', default=MIME)
    parser.add_argument('--cache', default='')
    options = parser.parse_args(argv)
    cache = options.cache
    if not cache:
        base = os.environ.get('XDG_CACHE_HOME') or os.path.join(os.path.expanduser('~'), '.cache')
        cache = os.path.join(base, 'lumenstep', 'store')
    if not re.fullmatch(r'[\w.+-]+/[\w.+-]+', options.type):
        print(json.dumps({'type': '', 'kind': '', 'catalog': False, 'apps': []}))
        return 2
    json.dump(answer(options.type, options.table, options.lists, options.icons, options.mime,
                     cache, options.limit), sys.stdout)
    sys.stdout.write('\n')
    return 0


if __name__ == '__main__':
    sys.exit(main())
