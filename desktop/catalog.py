# SPDX-License-Identifier: GPL-2.0-or-later
"""Installed applications and per-account dock order, keyed by desktop file ID."""
import json
import os
import re
from pathlib import Path
from tempfile import NamedTemporaryFile

import gi
from gi.repository import Gio, GLib

from dock_stacks import (
    SORT_MODES,
    folder_uri,
    normalize_folder_path,
    parse_desktop_actions,
)


# Only handle Debian entries we tested. Local overrides keep their own Exec.
STOCK = {
    'AddressManager': 'contacts', 'LumenContacts': 'contacts',
    'GNUMail': 'mail', 'LumenMail': 'mail',
    'GWorkspace': 'files', 'LumenFiles': 'files',
    'Gorm': 'interface-builder', 'InterfaceBuilder': 'interface-builder',
    'Preview': 'preview', 'ProjectCenter': 'projectcenter',
    'SimpleAgenda': 'calendar', 'LumenCalendar': 'calendar',
    'SystemPreferences': 'settings',
}


def native_entries(apps):
    native = {}
    for key, app in list(apps.items()):
        name = key.removesuffix('.desktop')
        if (app.get_filename() != '/usr/share/applications/' + key or
                app.get_executable() not in (name, '/usr/bin/' + name)):
            continue
        if name in STOCK:
            if 'org.lumenstep.' + STOCK[name] + '.desktop' in apps:
                del apps[key]
            else:
                native[key] = name
        elif name in ('Cynthiune', 'ViewPDF', 'Zipper'):
            # Cynthiune fails to load its model. The other two need a file.
            del apps[key]
    return native


def menu_items(directory, category=None):
    from gi.repository import GMenu
    iterator = directory.iter()
    kind = GMenu.TreeItemType
    while (item := iterator.next()) != kind.INVALID:
        if item == kind.ALIAS:
            alias = iterator.get_alias()
            item = alias.get_aliased_item_type()
            child = (alias.get_aliased_directory() if item == kind.DIRECTORY
                     else alias.get_aliased_entry())
        elif item == kind.DIRECTORY:
            child = iterator.get_directory()
        elif item == kind.ENTRY:
            child = iterator.get_entry()
        else:
            continue
        if item == kind.DIRECTORY:
            yield from menu_items(child, category or child.get_name())
        elif child.get_app_info().should_show():
            yield child.get_desktop_file_id(), child.get_app_info(), category


class Catalog:
    def __init__(self, fixtures=None):
        if fixtures is not None:
            # The offline image has no XDG applications menu. Never import
            # host entries or launch a fixture through an arbitrary Exec.
            self.native = {}
            self.apps = {}
            for key, (name, ident) in fixtures.items():
                entry = GLib.KeyFile()
                for field, value in [('Name', name), ('StartupWMClass', ident), ('Type', 'Application'),
                                     ('Exec', '/bin/false')]:
                    entry.set_string('Desktop Entry', field, value)
                # Source-mounted fixture icons may be newer than the image's icon cache.
                icon = Path('/usr/share/icons/hicolor/scalable/apps') / (key.removesuffix('.desktop') + '.svg')
                if icon.is_file():
                    entry.set_string('Desktop Entry', 'Icon', str(icon))
                self.apps[key] = Gio.DesktopAppInfo.new_from_keyfile(entry)
            self.terms = {key: f'{name} {ident} {key}'.casefold() for key, (name, ident) in fixtures.items()}
            self.groups = {}
            for key, (name, _) in fixtures.items():
                category = ('Development' if name in ('ProjectCenter', 'Interface Builder', 'Gorm', 'Terminal', 'Controls')
                            else 'Office' if name in ('Editor', 'Notes', 'Calendar', 'Contacts', 'Mail', 'Reader')
                            else 'Utilities')
                self.groups.setdefault(category, set()).add(key)
            return
        self.apps = {}
        self.groups = {}
        self.tree = None
        try:
            gi.require_version('GMenu', '3.0')
            from gi.repository import GMenu
            prefix = os.getenv('XDG_MENU_PREFIX', 'lumenstep-')
            self.tree = GMenu.Tree.new(prefix + 'applications.menu', GMenu.TreeFlags(0))
            self.tree.load_sync()
            for key, app, category in menu_items(self.tree.get_root_directory()):
                self.apps[key] = app
                if category:
                    self.groups.setdefault(category, set()).add(key)
        except (ValueError, ImportError, GLib.Error) as error:
            print('Applications menu unavailable:', getattr(error, 'message', error))
            self.tree = None
            self.apps = {a.get_id(): a for a in Gio.AppInfo.get_all() if a.should_show()}
        self.native = native_entries(self.apps)
        self.groups = {name: keys & self.apps.keys() for name, keys in self.groups.items()
                       if not keys.isdisjoint(self.apps)}
        self.terms = {}
        self._actions_cache = {}
        for key, app in self.apps.items():
            self.terms[key] = ' '.join(filter(None, [
                app.get_display_name(), app.get_generic_name(), app.get_description(),
                *(app.get_keywords() or ()), app.get_executable(), key])).casefold()

    def desktop_actions(self, key):
        cache = getattr(self, '_actions_cache', None)
        if cache is None:
            cache = {}
            self._actions_cache = cache
        if key not in cache:
            cache[key] = parse_desktop_actions(self.apps.get(key))
        return cache[key]

    def search(self, query, category=None):
        words = query.casefold().split()
        phrase = ' '.join(words)
        prefixes = [re.compile(r'(?<!\w)' + re.escape(word)) for word in words]
        keys = self.groups.get(category, self.apps)

        def rank(key):
            name = self.apps[key].get_display_name().casefold()
            # Prefer visible matches over hidden fields such as a web app's browser ID.
            missing = sum(word not in name for word in words)
            word_starts = sum(prefix.search(name) is not None for prefix in prefixes)
            return name != phrase, not name.startswith(phrase), missing, -word_starts, GLib.utf8_collate_key(name, -1), key

        return sorted((key for key in keys if all(w in self.terms[key] for w in words)), key=rank)


TILE_UNIT = 6_000_000
_TILE_LAYOUT_COUNTS = (2, 2, 4, 2, 2, 3, 3, 3)


def _default_tile_cuts(layout):
    third = TILE_UNIT // 3
    first = 2 * third if layout == 3 else (third if layout in (4, 5) else TILE_UNIT // 2)
    return [first, 2 * third, TILE_UNIT // 2]


def _clean_text(raw, limit):
    if not isinstance(raw, str):
        return ''
    return ''.join(ch for ch in raw if ord(ch) >= 0x20 and ord(ch) != 0x7f).strip()[:limit]


def _app_stem_label(app_id):
    stem = str(app_id).removesuffix('.desktop').split('.')[-1].strip()
    if stem.lower().startswith('lumen') and len(stem) > 5:
        stem = stem[5:]
    stem = stem.replace('-', ' ').replace('_', ' ').strip()
    return stem[:1].upper() + stem[1:] if stem else 'App'


class Pins:
    _ALIASES = {
        'org.lumenstep.textedit.desktop': 'org.lumenstep.editor.desktop',
        'org.lumenstep.gorm.desktop': 'org.lumenstep.interface-builder.desktop',
    }

    def __init__(self, defaults, *, persistent=True):
        self.watch_path = Path(GLib.get_user_config_dir()) / 'lumenstep/dock.json'
        self.path = self.watch_path if persistent else None
        self._defaults = list(defaults)
        self.order = list(self._defaults)
        self.folders = []
        self.pairs = []
        self._has_explicit_apps = False
        if not persistent:
            return
        self.reload()

    @staticmethod
    def _copy_pair(entry):
        return {
            'id': entry['id'],
            'name': entry['name'],
            'layout': entry['layout'],
            'cuts': list(entry['cuts']),
            'members': [{'app': m['app'], 'cell': m['cell']} for m in entry['members']],
        }

    def _parse_pair_entry(self, raw):
        if not isinstance(raw, dict):
            return None
        pid = _clean_text(raw.get('id'), 64)
        if not pid:
            return None
        layout = raw.get('layout')
        if type(layout) is not int or not (0 <= layout < len(_TILE_LAYOUT_COUNTS)):
            return None
        max_cells = _TILE_LAYOUT_COUNTS[layout]
        raw_members = raw.get('members')
        if not isinstance(raw_members, list) or not (2 <= len(raw_members) <= 3):
            return None
        members = []
        seen_cells = set()
        for item in raw_members:
            if not isinstance(item, dict):
                return None
            app = _clean_text(item.get('app'), 256)
            if not app:
                return None
            app = self._ALIASES.get(app, app)
            cell = item.get('cell')
            if type(cell) is not int or not (0 <= cell < max_cells) or cell in seen_cells:
                return None
            seen_cells.add(cell)
            members.append({'app': app, 'cell': cell})
        members.sort(key=lambda m: m['cell'])
        raw_cuts = raw.get('cuts')
        if (isinstance(raw_cuts, list) and len(raw_cuts) == 3
                and all(type(c) is int and 0 < c < TILE_UNIT for c in raw_cuts)
                and (layout != 5 or raw_cuts[0] < raw_cuts[1])):
            cuts = list(raw_cuts)
        else:
            cuts = _default_tile_cuts(layout)
        name = _clean_text(raw.get('name'), 80)
        if not name:
            name = ' + '.join(_app_stem_label(m['app']) for m in members)
        return {'id': pid, 'name': name, 'layout': layout, 'cuts': cuts, 'members': members}

    def _dedup_pairs(self, entries):
        result = []
        seen = set()
        for raw in entries:
            parsed = self._parse_pair_entry(raw)
            if parsed and parsed['id'] not in seen:
                seen.add(parsed['id'])
                result.append(parsed)
        return result

    def _parse_folder_entry(self, raw):
        if isinstance(raw, str):
            norm = normalize_folder_path(raw)
            return {'path': norm, 'sort': 'recent'} if norm else None
        if isinstance(raw, dict):
            norm = normalize_folder_path(raw.get('path', '') or raw.get('uri', ''))
            if not norm:
                return None
            sort = raw.get('sort', 'recent')
            return {'path': norm, 'sort': sort if sort in SORT_MODES else 'recent'}
        return None

    def _dedup_folders(self, entries):
        result = []
        seen = set()
        for raw in entries:
            parsed = self._parse_folder_entry(raw)
            if parsed and parsed['path'] not in seen:
                seen.add(parsed['path'])
                result.append(parsed)
        return result

    def reload(self, *, path=None):
        target = Path(path) if path is not None else (self.path or self.watch_path)
        new_order = list(self._defaults)
        new_folders = []
        new_pairs = []
        has_explicit = False
        try:
            data = json.loads(target.read_text())
        except (OSError, ValueError):
            if target == self.path or path is not None:
                changed = (new_order != self.order or new_folders != self.folders
                           or new_pairs != self.pairs)
                self.order = new_order
                self.folders = new_folders
                self.pairs = new_pairs
                self._has_explicit_apps = False
                return changed
            return False

        if isinstance(data, list) and all(isinstance(k, str) for k in data):
            apps = []
            folders = []
            for item in data:
                if item.startswith('folder://') or item.startswith('file://'):
                    norm = normalize_folder_path(item)
                    if norm:
                        folders.append({'path': norm, 'sort': 'recent'})
                else:
                    apps.append(self._ALIASES.get(item, item))
            new_order = list(dict.fromkeys(apps))
            new_folders = self._dedup_folders(folders)
            has_explicit = True
        elif isinstance(data, dict):
            raw_apps = data.get('apps')
            raw_folders = data.get('folders')
            raw_pairs = data.get('pairs')
            new_pairs = self._dedup_pairs(raw_pairs) if isinstance(raw_pairs, list) else []
            if isinstance(raw_apps, list) and all(isinstance(k, str) for k in raw_apps):
                apps = []
                folders = list(raw_folders) if isinstance(raw_folders, list) else []
                for item in raw_apps:
                    if item.startswith('folder://') or item.startswith('file://'):
                        folders.append(item)
                    else:
                        apps.append(self._ALIASES.get(item, item))
                new_order = list(dict.fromkeys(apps))
                new_folders = self._dedup_folders(folders)
                has_explicit = True
            elif isinstance(raw_folders, list) or isinstance(raw_pairs, list):
                new_order = list(self._defaults)
                new_folders = self._dedup_folders(raw_folders) if isinstance(raw_folders, list) else []
                has_explicit = False
            else:
                return False
        else:
            return False

        changed = (new_order != self.order or new_folders != self.folders
                   or new_pairs != self.pairs or has_explicit != self._has_explicit_apps)
        self.order = new_order
        self.folders = new_folders
        self.pairs = new_pairs
        self._has_explicit_apps = has_explicit
        return changed

    def _write(self, order, folders, pairs=None, *, explicit_apps=None):
        if explicit_apps is None:
            explicit_apps = self._has_explicit_apps
        if pairs is None:
            pairs = [self._copy_pair(p) for p in self.pairs]
        else:
            pairs = [self._copy_pair(p) for p in pairs]
        if not self.path:
            self.order = order
            self.folders = folders
            self.pairs = pairs
            self._has_explicit_apps = explicit_apps
            return
        self.path.parent.mkdir(parents=True, exist_ok=True)
        if not folders and not pairs and explicit_apps:
            payload = list(order)
        else:
            payload = {}
            if explicit_apps:
                payload['apps'] = list(order)
            if folders or (not explicit_apps and not pairs):
                payload['folders'] = [dict(f) for f in folders]
            if pairs:
                payload['pairs'] = [self._copy_pair(p) for p in pairs]
        with NamedTemporaryFile('w', dir=self.path.parent, delete=False) as tmp:
            try:
                json.dump(payload, tmp)
                tmp.flush()
                os.fsync(tmp.fileno())
                os.replace(tmp.name, self.path)
            finally:
                Path(tmp.name).unlink(missing_ok=True)
        self.order = order
        self.folders = folders
        self.pairs = pairs
        self._has_explicit_apps = explicit_apps

    def get_pair(self, pair_id):
        for entry in self.pairs:
            if entry['id'] == pair_id:
                return self._copy_pair(entry)
        return None

    def _next_pair_id(self):
        existing = {p['id'] for p in self.pairs}
        idx = 1
        while f'pair-{idx}' in existing:
            idx += 1
        return f'pair-{idx}'

    def pin_pair(self, name, layout, cuts, members, *, pair_id=None):
        pid = _clean_text(pair_id, 64) if pair_id else self._next_pair_id()
        candidate = {
            'id': pid,
            'name': name,
            'layout': layout,
            'cuts': list(cuts) if cuts is not None else _default_tile_cuts(layout),
            'members': list(members or ()),
        }
        parsed = self._parse_pair_entry(candidate)
        if parsed is None:
            return None
        sig = (parsed['layout'], tuple((m['app'], m['cell']) for m in parsed['members']))
        new_pairs = []
        replaced = False
        for existing in self.pairs:
            esig = (existing['layout'], tuple((m['app'], m['cell']) for m in existing['members']))
            if existing['id'] == parsed['id'] or (not pair_id and esig == sig):
                kept = dict(parsed)
                if not pair_id:
                    kept['id'] = existing['id']
                new_pairs.append(kept)
                parsed = kept
                replaced = True
            else:
                new_pairs.append(self._copy_pair(existing))
        if not replaced:
            new_pairs.append(parsed)
        self._write(self.order.copy(), [dict(f) for f in self.folders], new_pairs)
        return self._copy_pair(parsed)

    def unpin_pair(self, pair_id):
        pairs = [self._copy_pair(p) for p in self.pairs if p['id'] != pair_id]
        if len(pairs) == len(self.pairs):
            return False
        self._write(self.order.copy(), [dict(f) for f in self.folders], pairs)
        return True

    def rename_pair(self, pair_id, new_name):
        cleaned = _clean_text(new_name, 80)
        if not cleaned:
            return False
        pairs = []
        changed = False
        for entry in self.pairs:
            copy = self._copy_pair(entry)
            if copy['id'] == pair_id and copy['name'] != cleaned:
                copy['name'] = cleaned
                changed = True
            pairs.append(copy)
        if not changed:
            return False
        self._write(self.order.copy(), [dict(f) for f in self.folders], pairs)
        return True

    def reorder_pair(self, pair_id, target_pair_id):
        if pair_id == target_pair_id:
            return False
        ids = [p['id'] for p in self.pairs]
        if pair_id not in ids or target_pair_id not in ids:
            return False
        pairs = [self._copy_pair(p) for p in self.pairs]
        src_idx = ids.index(pair_id)
        dst_idx = ids.index(target_pair_id)
        moved = pairs.pop(src_idx)
        pairs.insert(dst_idx, moved)
        self._write(self.order.copy(), [dict(f) for f in self.folders], pairs)
        return True

    def folder_paths(self):
        return [f['path'] for f in self.folders]

    def folder_sort(self, path):
        norm = normalize_folder_path(path)
        for entry in self.folders:
            if entry['path'] == norm:
                return entry['sort']
        return 'recent'

    def pin_folder(self, path, sort='recent'):
        norm = normalize_folder_path(path)
        if not norm:
            return False
        mode = sort if sort in SORT_MODES else 'recent'
        if any(f['path'] == norm for f in self.folders):
            return False
        folders = [*self.folders, {'path': norm, 'sort': mode}]
        self._write(self.order.copy(), folders)
        return True

    def unpin_folder(self, path):
        norm = normalize_folder_path(path)
        if not norm:
            return False
        folders = [f for f in self.folders if f['path'] != norm]
        if len(folders) == len(self.folders):
            return False
        self._write(self.order.copy(), folders)
        return True

    def set_folder_sort(self, path, sort):
        norm = normalize_folder_path(path)
        mode = sort if sort in SORT_MODES else 'recent'
        folders = []
        changed = False
        for entry in self.folders:
            if entry['path'] == norm and entry['sort'] != mode:
                folders.append({'path': norm, 'sort': mode})
                changed = True
            else:
                folders.append(dict(entry))
        if not changed:
            return False
        self._write(self.order.copy(), folders)
        return True

    def change(self, key, target=None):
        """Toggle a pin, or put `key` where the pin `target` is, pinning it if needed."""
        order = self.order.copy()
        if target is not None:
            index = order.index(target)
            if key in order:
                order.remove(key)
            order.insert(index, key)
        elif key in order:
            order.remove(key)
        else:
            order.append(key)
        self._write(order, [dict(f) for f in self.folders], explicit_apps=True)
