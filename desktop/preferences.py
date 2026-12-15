# SPDX-License-Identifier: GPL-2.0-or-later
"""Profile-scoped preferences for the desktop, dock and default applications."""
import json
from pathlib import Path
from gi.repository import Gtk, Gio, GLib

PROFILE = Path.home() / '.config/lumenstep-desktop.json'
SIZES = {'Small': 38, 'Medium': 45, 'Large': 52}


def load(personal, programs):
    if personal:
        try:
            data = json.loads(PROFILE.read_text())
            if isinstance(data, dict):
                size = data.get('size')
                app = data.get('startup')
                return (size if size in SIZES.values() else 52,
                        app if isinstance(app, str) and app in (*programs, 'None') else 'Automatic')
        except (ValueError, OSError):
            pass
    return 52, 'Automatic'


class Preferences:
    def __init__(self, settings, desktop, personal, programs, row, label):
        self.settings, self.desktop, self.personal = settings, desktop, personal
        self.size, self.startup = load(personal, programs)
        box = settings.page('Desktop & Dock', 'user-desktop', 'Wallpaper, dock size and startup')
        self.wallpaper = row(box, 'Wallpaper', Gtk.ComboBoxText())
        for title in ('Dusk', 'Dawn'):
            self.wallpaper.append_text(title)
        self.sync_wallpaper()
        self.wallpaper.connect('changed', self.wallpaper_changed)
        size = row(box, 'Dock icons', Gtk.ComboBoxText())
        for title, value in SIZES.items():
            size.append(str(value), title)
        size.set_active_id(str(self.size))
        size.connect('changed', self.resize)
        start = row(box, 'Open at login', Gtk.ComboBoxText())
        for name in ('Automatic', 'None', *programs):
            start.append(name, name)
        start.set_active_id(self.startup)
        start.set_sensitive(personal)
        start.connect('changed', self.set_startup)
        if not personal:
            box.pack_start(label('Preview settings last until you end this session.', 'note'), False, False, 0)

        box = settings.page('Default Apps', 'application-x-executable',
                            'Applications used by programs that follow desktop file associations')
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
            chooser = row(box, title, Gtk.ComboBoxText())
            chooser.append_text('Choose an app…')
            chooser.set_active(0)
            current = Gio.AppInfo.get_default_for_type(mime, False)
            for index, app in enumerate(choices):
                chooser.append_text(app.get_display_name())
                if current and app.equal(current):
                    chooser.set_active(index + 1)
            chooser.connect('changed', self.associate, choices, mime)
        box.pack_start(label('Only types with registered applications are shown. Choices are saved inside this profile.', 'note'), False, False, 0)

    def associate(self, chooser, choices, mime):
        index = chooser.get_active() - 1
        if index >= 0:
            try:
                choices[index].set_as_default_for_type(mime)
            except GLib.Error as exc:
                self.settings.error(exc.message)

    def sync_wallpaper(self):
        self.wallpaper.set_active(int(self.desktop.dawn))

    def wallpaper_changed(self, combo):
        if combo.get_active() != int(self.desktop.dawn):
            self.desktop.switch()

    def resize(self, combo):
        self.size = int(combo.get_active_id())
        self.desktop.resize_dock(self.size)
        self.save()

    def set_startup(self, combo):
        self.startup = combo.get_active_id()
        self.save()

    def save(self):
        if self.personal:
            try:
                PROFILE.parent.mkdir(parents=True, exist_ok=True)
                PROFILE.write_text(json.dumps(dict(size=self.size, startup=self.startup)) + '\n')
            except OSError as exc:
                self.settings.error(str(exc))
