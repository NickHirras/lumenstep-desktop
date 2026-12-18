# SPDX-License-Identifier: GPL-2.0-or-later
"""Profile-scoped preferences for the desktop, dock and default applications."""
import json
from pathlib import Path
from gi.repository import Gio

PROFILE = Path.home() / '.config/lumenstep-desktop.json'
RESTORE = 'Restore my previous session'
SIZES = {'Small': 32, 'Medium': 40, 'Large': 52}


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
            return 52, RESTORE, False
        except (ValueError, OSError):
            pass
    return 40, 'Automatic', False


class Preferences:
    def __init__(self, desktop, personal, programs):
        self.desktop, self.personal = desktop, personal
        self.size, self.startup, self.dodge = load(personal, programs)
        self.startups = ['Automatic', 'None', RESTORE, *programs]
        self.choices = {}

    def defaults(self):
        result = {}
        # Slim Debian images can omit the generated mimeinfo.cache.
        installed = [app for app in Gio.AppInfo.get_all() if app.should_show()]
        for title, mime in [('Plain text', 'text/plain'), ('PDF', 'application/pdf'),
                            ('JPEG', 'image/jpeg'), ('PNG', 'image/png'),
                            ('Web links', 'x-scheme-handler/https'), ('Email', 'x-scheme-handler/mailto')]:
            choices = Gio.AppInfo.get_all_for_type(mime)
            for app in installed:
                if mime in (app.get_supported_types() or ()) and not any(app.equal(a) for a in choices):
                    choices.append(app)
            if not choices:
                continue
            self.choices[title] = (mime, choices)
            current = Gio.AppInfo.get_default_for_type(mime, False)
            index = next((i for i, app in enumerate(choices) if current and app.equal(current)), -1)
            result[title] = dict(names=[app.get_display_name() for app in choices], index=index)
        return result

    def update(self, key, value):
        if key in self.choices:
            mime, choices = self.choices[key]
            choices[value].set_as_default_for_type(mime)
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
