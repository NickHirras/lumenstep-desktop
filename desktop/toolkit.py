# SPDX-License-Identifier: GPL-2.0-or-later
"""Publish the Lumen palette to GTK, the settings portal and Qt via its GTK platform theme."""
import os
from pathlib import Path
from gi.repository import Gio

INTERFACE = 'org.gnome.desktop.interface'
WM_PREFERENCES = 'org.gnome.desktop.wm.preferences'
BUTTON_LAYOUT = 'close,minimize,maximize:'
# Traffic-light fill, edge, pressed fill, pressed edge and hover glyph colors.
# Keep these in sync with desktop/decorations.py and desktop/LumenHeader.m.
TRAFFIC_LIGHTS = (
    ('close', '#ff6159', '#df4b43', '#e55149', '#c83e36', '#781710'),
    ('minimize', '#ffbe35', '#e3a31a', '#e5a624', '#c98d12', '#784500'),
    ('maximize', '#32c858', '#21ad46', '#25b048', '#19943a', '#075725'),
)


def replace(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix('.new')
    temporary.unlink(missing_ok=True)
    temporary.write_text(text)
    temporary.replace(path)


def window_controls_css(dark, version):
    muted_fill, muted_edge = ('#586278', '#485368') if dark else ('#cbd0d9', '#bdc2cb')
    rules = []
    if version == 3:
        prefixes = ('headerbar button.titlebutton', '.titlebar button.titlebutton')
        base = ', '.join(f'{p}.{k}' for k, *_ in TRAFFIC_LIGHTS for p in prefixes)
        backdrop = ', '.join(f'{p}.{k}:backdrop' for k, *_ in TRAFFIC_LIGHTS for p in prefixes)
        rules.append(f'''{base} {{
  min-width: 14px; min-height: 14px; padding: 0; margin: 0 4px;
  border-radius: 9999px; border-width: 1px; border-style: solid;
  background-image: none; box-shadow: none; text-shadow: none;
  -gtk-icon-shadow: none; -gtk-icon-transform: scale(0.75);
  transition: none;
}}''')
        for kind, fill, edge, active_fill, active_edge, mark in TRAFFIC_LIGHTS:
            normal = ', '.join(f'{p}.{kind}' for p in prefixes)
            rules.append(f'''{normal} {{
  background-color: {fill}; border-color: {edge}; color: transparent;
}}''')
        rules.append(f'''{backdrop} {{
  background-color: {muted_fill}; border-color: {muted_edge}; color: transparent;
}}''')
        for kind, fill, edge, active_fill, active_edge, mark in TRAFFIC_LIGHTS:
            hover = ', '.join(
                f'{p}.{kind}{state}'
                for p in prefixes for state in (':hover', ':backdrop:hover')
            )
            active = ', '.join(
                f'{p}.{kind}{state}'
                for p in prefixes for state in (':active', ':backdrop:active')
            )
            rules.append(f'''{hover} {{
  background-color: {fill}; border-color: {edge}; color: {mark};
}}
{active} {{
  background-color: {active_fill}; border-color: {active_edge}; color: {mark};
}}''')
        return '\n'.join(rules) + '\n'

    # GTK 4 renders the circular surface on windowcontrols > button > image.
    # Match the generic button :not(...) chain so the outer button stays transparent.
    btn_sel = ', '.join(
        f'windowcontrols > button.{k}:not(.flat):not(.destructive-action):not(.titlebutton)'
        for k, *_ in TRAFFIC_LIGHTS
    )
    btn_states = ', '.join(
        f'windowcontrols > button.{k}:not(.flat):not(.destructive-action):not(.titlebutton){s}'
        for k, *_ in TRAFFIC_LIGHTS for s in (':hover', ':active', ':checked', ':focus', ':backdrop')
    )
    rules.append(f'''windowcontrols {{ border-spacing: 8px; padding: 0 4px; }}
headerbar windowcontrols.start {{ margin-left: 4px; }}
{btn_sel},
{btn_states} {{
  min-width: 16px; min-height: 16px; padding: 0; margin: 0;
  background-color: transparent; background-image: none;
  border: none; border-radius: 0; box-shadow: none; outline: none;
}}
windowcontrols > button.close > image,
windowcontrols > button.minimize > image,
windowcontrols > button.maximize > image {{
  min-width: 14px; min-height: 14px; padding: 0; margin: 0;
  border-radius: 9999px; border-width: 1px; border-style: solid;
  background-image: none; box-shadow: none; -gtk-icon-size: 9px;
  color: transparent; transition: none;
}}''')
    for kind, fill, edge, active_fill, active_edge, mark in TRAFFIC_LIGHTS:
        rules.append(f'''windowcontrols > button.{kind} > image {{
  background-color: {fill}; border-color: {edge}; color: transparent;
}}''')
    backdrop = ', '.join(f'windowcontrols > button.{k}:backdrop > image' for k, *_ in TRAFFIC_LIGHTS)
    rules.append(f'''{backdrop} {{
  background-color: {muted_fill}; border-color: {muted_edge}; color: transparent;
}}''')
    for kind, fill, edge, active_fill, active_edge, mark in TRAFFIC_LIGHTS:
        rules.append(f'''windowcontrols:hover > button.{kind} > image,
windowcontrols > button.{kind}:hover > image,
windowcontrols:hover > button.{kind}:backdrop > image,
windowcontrols > button.{kind}:backdrop:hover > image {{
  background-color: {fill}; border-color: {edge}; color: {mark};
}}
windowcontrols > button.{kind}:active > image,
windowcontrols > button.{kind}:backdrop:active > image {{
  background-color: {active_fill}; border-color: {active_edge}; color: {mark};
}}''')
    return '\n'.join(rules) + '\n'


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
button:not(.flat):not(.destructive-action):not(.titlebutton), treeview header button {{
  background-image: none; background-color: {colors['btn_bg']}; color: {colors['btn_fg']};
  border: 1px solid @borders; border-radius: 7px; text-shadow: none; box-shadow: none;
}}
.inline-toolbar button:not(.destructive-action), toolbar button.flat {{
  background-image: none; color: {colors['btn_fg']}; background-color: {colors['btn_bg']};
  border: 1px solid @borders; border-radius: 5px; box-shadow: none;
}}
.inline-toolbar button:disabled, toolbar button.flat:disabled {{ color: {colors['fg_disabled']}; }}
treeview header button:not(.flat):not(.destructive-action) {{ background-color: {colors['sidebar_bg']}; border-radius: 0; font-weight: bold; }}
button:not(.flat):not(.destructive-action):not(.titlebutton):hover, toolbar button.flat:hover {{ background-color: {colors['btn_hover']}; }}
entry {{ border-radius: 7px; }}
entry:focus, button:focus {{ border-color: {colors['accent_control']}; }}
selection, .view:selected, row:selected, button.suggested-action:not(.flat):not(.destructive-action),
button:not(.flat):not(.destructive-action):not(.titlebutton):checked, switch:checked, scale highlight {{
  background-image: none; background-color: @theme_selected_bg_color; color: @theme_selected_fg_color;
}}
button:not(.flat):not(.destructive-action):not(.titlebutton):disabled, entry:disabled, label:disabled {{
  color: {colors['fg_disabled']};
}}
''' + window_controls_css(dark, version)


def publish(palette, family, size):
    if not os.getenv('LUMEN_SESSION'):
        return
    root = Path(os.environ['XDG_RUNTIME_DIR']) / 'lumen-config'
    dark = palette['scheme'] == 'dark'
    source = Gio.SettingsSchemaSource.get_default()
    changed = False
    schema = source.lookup(INTERFACE, True) if source else None
    if schema:
        settings = Gio.Settings.new_full(schema, None, None)
        # Alternate names to reload CSS even when only the accent changed.
        old = settings.get_string('gtk-theme')
        theme = 'LumenStep-' + palette['scheme'] + ('-B' if old.endswith('-A') else '-A')
        for version in (3, 4):
            directory = root / 'themes' / theme / f'gtk-{version}.0'
            replace(directory / 'gtk.css', gtk_css(palette, family, size, version))
        settings.set_string('color-scheme', 'prefer-dark' if dark else 'prefer-light')
        settings.set_string('gtk-theme', theme)
        changed = True
    wm_schema = source.lookup(WM_PREFERENCES, True) if source else None
    if wm_schema:
        wm_settings = Gio.Settings.new_full(wm_schema, None, None)
        if wm_settings.get_string('button-layout') != BUTTON_LAYOUT:
            wm_settings.set_string('button-layout', BUTTON_LAYOUT)
            changed = True
    if changed:
        Gio.Settings.sync()
