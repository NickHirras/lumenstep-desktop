# SPDX-License-Identifier: GPL-2.0-or-later
"""Installed applications and per-account dock order, keyed by desktop file ID."""
import json
import os
import re
from pathlib import Path
from tempfile import NamedTemporaryFile

import gi
from gi.repository import Gio, GLib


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
        for key, app in self.apps.items():
            self.terms[key] = ' '.join(filter(None, [
                app.get_display_name(), app.get_generic_name(), app.get_description(),
                *(app.get_keywords() or ()), app.get_executable(), key])).casefold()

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
    def __init__(self, defaults, *, persistent=True):
        self.path = Path(GLib.get_user_config_dir()) / 'lumenstep/dock.json'
        self.order = list(defaults)
        if not persistent:
            self.path = None
            return
        try:
            data = json.loads(self.path.read_text())
            if isinstance(data, list) and all(isinstance(k, str) for k in data):
                # Preserve the user's position when upgrading an existing dock.
                aliases = {
                    'org.lumenstep.textedit.desktop': 'org.lumenstep.editor.desktop',
                    'org.lumenstep.gorm.desktop': 'org.lumenstep.interface-builder.desktop',
                }
                self.order = list(dict.fromkeys(aliases.get(key, key) for key in data))
        except (OSError, ValueError):
            pass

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
        if not self.path:
            self.order = order
            return
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with NamedTemporaryFile('w', dir=self.path.parent, delete=False) as tmp:
            try:
                json.dump(order, tmp)
                tmp.flush()
                os.replace(tmp.name, self.path)
            finally:
                Path(tmp.name).unlink(missing_ok=True)
        self.order = order
