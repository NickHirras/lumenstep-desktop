# SPDX-License-Identifier: GPL-2.0-or-later
"""Profile-scoped preferences for the desktop, dock and default applications."""
import json
from pathlib import Path
from gi.repository import Gio
from catalog import STOCK

PROFILE = Path.home() / '.config/lumenstep-desktop.json'
RESTORE = 'Restore my previous session'
SIZES = {'Small': 32, 'Medium': 40, 'Large': 52}

# Broken or bare X11 stock GNUstep desktop entries suppressed by catalog.py.
SUPPRESSED_DESKTOP_IDS = {'Cynthiune.desktop', 'ViewPDF.desktop', 'Zipper.desktop'}

DEFAULT_CATEGORIES = [
    ('Folders', 'inode/directory', ()),
    ('Plain text', 'text/plain', ('text/markdown', 'text/x-markdown')),
    ('PDF', 'application/pdf', ()),
    ('JPEG', 'image/jpeg', ()),
    ('PNG', 'image/png', ()),
    ('Audio', 'audio/mpeg', ('audio/flac', 'audio/ogg', 'audio/x-wav', 'audio/wav', 'audio/mp4', 'audio/x-m4b')),
    ('Web links', 'x-scheme-handler/https', ('x-scheme-handler/http',)),
    ('Email', 'x-scheme-handler/mailto', ()),
    ('Calendar', 'text/calendar', ()),
    ('Contacts', 'text/vcard', ('text/x-vcard',)),
    ('Packages', 'application/vnd.debian.binary-package', ()),
]


def _should_exclude_choice(app, installed_ids):
    app_id = app.get_id() or ''
    filename = getattr(app, 'get_filename', lambda: None)() or ''
    if filename != f'/usr/share/applications/{app_id}':
        return False
    if app_id in SUPPRESSED_DESKTOP_IDS:
        return True
    stem = app_id.removesuffix('.desktop')
    if stem in STOCK and f'org.lumenstep.{STOCK[stem]}.desktop' in installed_ids:
        return True
    return False


def load(personal, programs):
    if personal:
        try:
            data = json.loads(PROFILE.read_text())
            if isinstance(data, dict):
                size = data.get('size')
                if size in (38, 45):
                    size = 32 if size == 38 else 40
                app = data.get('startup')
                if app == 'TextEdit':
                    app = 'Editor'
                return (size if size in SIZES.values() else 40,
                        app if isinstance(app, str) and app in (*programs, 'None', RESTORE) else 'Automatic',
                        data.get('dodge') is True)
        except FileNotFoundError:
            return 40, RESTORE, False
        except (ValueError, OSError):
            pass
    return 40, 'Automatic', False


class Preferences:
    def __init__(self, desktop, personal, programs):
        self.desktop, self.personal = desktop, personal
        self.size, self.startup, self.dodge = load(personal, programs)
        self.startups = ['Automatic', 'None', RESTORE, *programs]
        self.choices = {}
        self.companions = {}

    def defaults(self):
        result = {}
        self.choices = {}
        self.companions = {}
        # Slim Debian images can omit the generated mimeinfo.cache.
        installed = [app for app in Gio.AppInfo.get_all() if app.should_show()]
        installed_ids = {app.get_id() for app in installed if app.get_id()}
        for title, mime, companion_mimes in DEFAULT_CATEGORIES:
            raw_choices = list(Gio.AppInfo.get_all_for_type(mime))
            for app in installed:
                if mime in (app.get_supported_types() or ()) and not any(app.equal(a) for a in raw_choices):
                    raw_choices.append(app)
            choices = [
                app for app in raw_choices
                if not _should_exclude_choice(app, installed_ids)
            ]
            if not choices:
                continue
            self.choices[title] = (mime, choices)
            self.companions[title] = companion_mimes
            current = Gio.AppInfo.get_default_for_type(mime, False)
            if current and _should_exclude_choice(current, installed_ids):
                current = None
            index = next((i for i, app in enumerate(choices) if current and app.equal(current)), -1)
            result[title] = dict(names=[app.get_display_name() for app in choices], index=index)
        return result

    def update(self, key, value):
        if key in self.choices:
            mime, choices = self.choices[key]
            chosen = choices[value]
            chosen.set_as_default_for_type(mime)
            supported = set(chosen.get_supported_types() or ())
            for extra_mime in self.companions.get(key, ()):
                if not supported or extra_mime in supported:
                    chosen.set_as_default_for_type(extra_mime)
            return
        if key == 'size':
            self.size = list(SIZES.values())[value]
            self.desktop.resize_dock(self.size)
        elif key == 'dodge' and value in (0, 1) and self.desktop.can_dodge:
            self.dodge = bool(value)
            self.desktop.configure_dock()
        elif key == 'startup' and self.personal:
            self.startup = self.startups[value]
        else:
            raise ValueError()
        if self.personal:
            PROFILE.parent.mkdir(parents=True, exist_ok=True)
            PROFILE.write_text(json.dumps(dict(size=self.size, startup=self.startup, dodge=self.dodge)) + '\n')
            if key == 'startup':
                self.desktop.startup_changed()
