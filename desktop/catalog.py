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
                self.apps[key] = Gio.DesktopAppInfo.new_from_keyfile(entry)
            self.terms = {key: f'{name} {ident} {key}'.casefold() for key, (name, ident) in fixtures.items()}
            self.groups = {}
            for key, (name, _) in fixtures.items():
                category = ('Development' if name in ('ProjectCenter', 'Interface Builder', 'Gorm', 'Terminal', 'Controls')
                            else 'Office' if name in ('Editor', 'Calendar', 'Contacts', 'Mail', 'Reader')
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


class Pins:
    _ALIASES = {
        'org.lumenstep.textedit.desktop': 'org.lumenstep.editor.desktop',
        'org.lumenstep.gorm.desktop': 'org.lumenstep.interface-builder.desktop',
    }

    def __init__(self, defaults, *, persistent=True):
        self.watch_path = Path(GLib.get_user_config_dir()) / 'lumenstep/dock.json'
        self.path = self.watch_path if persistent else None
        self._defaults = list(defaults)
        self.order = list(defaults)
        self.folders = []
        self._has_explicit_apps = False
        if not persistent:
            return
        self.reload()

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
        has_explicit = False
        try:
            data = json.loads(target.read_text())
        except (OSError, ValueError):
            if target == self.path or path is not None:
                changed = (new_order != self.order or new_folders != self.folders)
                self.order = new_order
                self.folders = new_folders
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
            if isinstance(raw_apps, list) and all(isinstance(k, str) for k in raw_apps):
                apps = []
                folders = list(data.get('folders') or [])
                for item in raw_apps:
                    if item.startswith('folder://') or item.startswith('file://'):
                        folders.append(item)
                    else:
                        apps.append(self._ALIASES.get(item, item))
                new_order = list(dict.fromkeys(apps))
                new_folders = self._dedup_folders(folders)
                has_explicit = True
            elif isinstance(data.get('folders'), list):
                new_order = list(self._defaults)
                new_folders = self._dedup_folders(data['folders'])
                has_explicit = False
            else:
                return False
        else:
            return False

        changed = (new_order != self.order or new_folders != self.folders
                   or has_explicit != self._has_explicit_apps)
        self.order = new_order
        self.folders = new_folders
        self._has_explicit_apps = has_explicit
        return changed

    def _write(self, order, folders, *, explicit_apps=None):
        if explicit_apps is None:
            explicit_apps = self._has_explicit_apps
        if not self.path:
            self.order = order
            self.folders = folders
            self._has_explicit_apps = explicit_apps
            return
        self.path.parent.mkdir(parents=True, exist_ok=True)
        if not folders and explicit_apps:
            payload = list(order)
        elif explicit_apps:
            payload = {'apps': list(order), 'folders': [dict(f) for f in folders]}
        else:
            payload = {'folders': [dict(f) for f in folders]}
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
        self._has_explicit_apps = explicit_apps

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
        order = self.order.copy()
        if target is not None:
            index = order.index(target)
            order.remove(key)
            order.insert(index, key)
        elif key in order:
            order.remove(key)
        else:
            order.append(key)
        self._write(order, [dict(f) for f in self.folders], explicit_apps=True)
