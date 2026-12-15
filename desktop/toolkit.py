# SPDX-License-Identifier: GPL-2.0-or-later
"""Publish the Lumen palette to GTK, the settings portal and Qt via its GTK platform theme."""
import os
from pathlib import Path
from gi.repository import Gio

INTERFACE = 'org.gnome.desktop.interface'


def replace(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix('.new')
    temporary.unlink(missing_ok=True)
    temporary.write_text(text)
    temporary.replace(path)


def gtk_css(palette, family, size, version):
    dark = palette['scheme'] == 'dark'
    if version == 3:
        base = 'Adwaita/gtk-contained' + ('-dark' if dark else '')
    else:
        base = 'Default/Default-' + ('dark' if dark else 'light')
    colors = {k: '#%02x%02x%02x' % v for k, v in palette.items() if isinstance(v, tuple) and len(v)==3}
    family = family.replace('\\', '').replace('"', '')
    return f'''@import url("resource:///org/gtk/libgtk/theme/{base}.css");
@define-color theme_bg_color {colors['window_bg']};
/* Qt 6 reads its Window palette role from the insensitive GTK background. */
@define-color insensitive_bg_color @theme_bg_color;
@define-color theme_unfocused_bg_color @theme_bg_color;
@define-color theme_fg_color {colors['fg_primary']};
@define-color theme_base_color {colors['card_bg']};
@define-color theme_text_color {colors['fg_primary']};
@define-color theme_selected_bg_color {colors['accent']};
@define-color theme_selected_fg_color {colors['accent_fg']};
@define-color borders {colors['card_border']};
window.background, dialog.background {{
  font-family: "{family}", sans-serif; font-size: {size}px;
  background-color: @theme_bg_color; color: @theme_fg_color;
}}
headerbar, toolbar, .toolbar, .inline-toolbar, menubar, statusbar, .sidebar {{
  background-image: none; background-color: {colors['sidebar_bg']};
  color: @theme_fg_color; border-color: @borders; box-shadow: none;
}}
scrolledwindow.frame, frame > border, .frame {{ border-color: @borders; border-radius: 7px; }}
treeview.view, .view, list, textview text, entry {{
  background-color: @theme_base_color; color: @theme_text_color; border-color: @borders;
}}
button:not(.flat):not(.destructive-action), treeview header button {{
  background-image: none; background-color: {colors['btn_bg']}; color: {colors['btn_fg']};
  border: 1px solid @borders; border-radius: 7px; text-shadow: none; box-shadow: none;
}}
.inline-toolbar button:not(.destructive-action), toolbar button.flat {{
  background-image: none; color: {colors['btn_fg']}; background-color: {colors['btn_bg']};
  border: 1px solid @borders; border-radius: 5px; box-shadow: none;
}}
.inline-toolbar button:disabled, toolbar button.flat:disabled {{ color: {colors['fg_disabled']}; }}
treeview header button:not(.flat):not(.destructive-action) {{ background-color: {colors['sidebar_bg']}; border-radius: 0; font-weight: bold; }}
button:not(.flat):not(.destructive-action):hover, toolbar button.flat:hover {{ background-color: {colors['btn_hover']}; }}
entry {{ border-radius: 7px; }}
entry:focus, button:focus {{ border-color: {colors['accent_control']}; }}
selection, .view:selected, row:selected, button.suggested-action:not(.flat):not(.destructive-action),
button:not(.flat):not(.destructive-action):checked, switch:checked, scale highlight {{
  background-image: none; background-color: @theme_selected_bg_color; color: @theme_selected_fg_color;
}}
button:not(.flat):not(.destructive-action):disabled, entry:disabled, label:disabled {{
  color: {colors['fg_disabled']};
}}
'''


def publish(palette, family, size):
    if not os.getenv('LUMEN_SESSION'):
        return
    root = Path(os.environ['XDG_RUNTIME_DIR']) / 'lumen-config'
    dark = palette['scheme'] == 'dark'
    source = Gio.SettingsSchemaSource.get_default()
    schema = source.lookup(INTERFACE, True) if source else None
    if schema:
        settings = Gio.Settings.new_full(schema, None, None)
        # Alternate names to reload CSS even when only the accent changed.
        old = settings.get_string('gtk-theme')
        theme = 'LumenStep-' + palette['scheme'] + ('-B' if old.endswith('-A') else '-A')
        for version in (3,4):
            directory = root / 'themes' / theme / f'gtk-{version}.0'
            replace(directory / 'gtk.css', gtk_css(palette, family, size, version))
        settings.set_string('color-scheme', 'prefer-dark' if dark else 'prefer-light')
        settings.set_string('gtk-theme', theme)
        Gio.Settings.sync()
