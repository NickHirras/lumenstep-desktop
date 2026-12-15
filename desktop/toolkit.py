# SPDX-License-Identifier: GPL-2.0-or-later
"""Publish the shell preference to GTK, the GTK settings portal and Qt/KDE."""
import os
from pathlib import Path
from gi.repository import Gio, GLib

INTERFACE = 'org.gnome.desktop.interface'


def publish(scheme):
    if not os.getenv('LUMEN_SESSION'):
        return
    dark = scheme == 'dark'
    source = Gio.SettingsSchemaSource.get_default()
    schema = source.lookup(INTERFACE, True) if source else None
    if schema:
        settings = Gio.Settings.new_full(schema, None, None)
        settings.set_string('color-scheme', 'prefer-dark' if dark else 'prefer-light')
        settings.set_string('gtk-theme', 'Adwaita-dark' if dark else 'Adwaita')
        Gio.Settings.sync()
    # The runtime directory is searched before /etc/xdg, after personal
    # preferences. Never replace a user's kdeglobals or an app-specific theme.
    palette = Path('/usr/share/color-schemes') / ('BreezeDark.colors' if dark else 'BreezeLight.colors')
    if palette.is_file():
        root = Path(os.environ['XDG_RUNTIME_DIR']) / 'lumen-config'
        root.mkdir(exist_ok=True)
        temporary = root / 'kdeglobals.new'
        temporary.unlink(missing_ok=True)
        temporary.write_bytes(palette.read_bytes())
        temporary.replace(root / 'kdeglobals')
        bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        bus.emit_signal(None, '/KGlobalSettings', 'org.kde.KGlobalSettings',
                        'notifyChange', GLib.Variant('(ii)', (0, 0)))
