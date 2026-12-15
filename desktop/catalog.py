# SPDX-License-Identifier: GPL-2.0-or-later
"""Installed applications and per-account dock order, keyed by desktop file ID."""
import json
import os
from pathlib import Path
from tempfile import NamedTemporaryFile

import gi
gi.require_version('GMenu', '3.0')
from gi.repository import Gio, GLib, GMenu


def menu_items(directory, category=None):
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
    def __init__(self):
        self.apps = {}
        self.groups = {}
        prefix = os.getenv('XDG_MENU_PREFIX', 'lumenstep-')
        self.tree = GMenu.Tree.new(prefix + 'applications.menu', GMenu.TreeFlags(0))
        try:
            self.tree.load_sync()
            for key, app, category in menu_items(self.tree.get_root_directory()):
                self.apps[key] = app
                if category:
                    self.groups.setdefault(category, set()).add(key)
        except GLib.Error as error:
            print('Applications menu unavailable:', error.message)
            self.apps = {a.get_id(): a for a in Gio.AppInfo.get_all() if a.should_show()}
        self.terms = {}
        for key, app in self.apps.items():
            self.terms[key] = ' '.join(filter(None, [
                app.get_display_name(), app.get_generic_name(), app.get_description(),
                *(app.get_keywords() or ()), app.get_executable(), key])).casefold()

    def search(self, query, category=None):
        words = query.casefold().split()
        keys = self.groups.get(category, self.apps)
        def rank(key):
            name = self.apps[key].get_display_name().casefold()
            return not name.startswith(query.strip().casefold()), name, key

        return sorted((key for key in keys if all(w in self.terms[key] for w in words)), key=rank)


class Pins:
    def __init__(self, defaults):
        self.path = Path(GLib.get_user_config_dir()) / 'lumenstep/dock.json'
        self.order = list(defaults)
        try:
            data = json.loads(self.path.read_text())
            if isinstance(data, list) and all(isinstance(k, str) for k in data):
                self.order = list(dict.fromkeys(data))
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
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with NamedTemporaryFile('w', dir=self.path.parent, delete=False) as tmp:
            try:
                json.dump(order, tmp)
                tmp.flush()
                os.replace(tmp.name, self.path)
            finally:
                Path(tmp.name).unlink(missing_ok=True)
        self.order = order
