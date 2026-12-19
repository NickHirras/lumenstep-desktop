# SPDX-License-Identifier: GPL-2.0-or-later
"""Publish the Lumen palette to GTK, the settings portal and Qt via its GTK platform theme."""
import os
from pathlib import Path
from gi.repository import Gio
from decorations import GLYPHS, ICON, STROKE, TARGET, color

INTERFACE = 'org.gnome.desktop.interface'
WM_PREFERENCES = 'org.gnome.desktop.wm.preferences'
BUTTON_LAYOUT = ':minimize,maximize,close'


def replace(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix('.new')
    temporary.unlink(missing_ok=True)
    temporary.write_text(text)
    temporary.replace(path)


def write_window_control_assets(directory, dark):
    assets = directory / 'assets'
    for kind, segments in GLYPHS.items():
        path = ' '.join('M' + ' L'.join(f'{x} {y}' for x, y in segment) for segment in segments)
        for state in ('', '-backdrop', '-hover'):
            stroke = color(kind, state != '-backdrop', state == '-hover', dark)
            for scale, suffix in ((1, ''), (2, '@2')):
                size = ICON * scale
                svg = (
                    f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" '
                    f'viewBox="0 0 {ICON} {ICON}"><path d="{path}" fill="none" stroke="{stroke}" '
                    f'stroke-width="{STROKE}" stroke-linecap="round" stroke-linejoin="round"/></svg>\n'
                )
                replace(assets / f'{kind}{state}{suffix}.svg', svg)


def _scaled_asset(name):
    return f'-gtk-scaled(url("assets/{name}.svg"), url("assets/{name}@2.svg"))'


def window_controls_css(dark, version):
    # Limit the style to GTK's standard decoration buttons. Leave the
    # toolkit's keyboard outline and the app's own header controls intact.
    if version == 3:
        prefixes = ('headerbar button.titlebutton', '.titlebar button.titlebutton',
                    'headerbar.default-decoration button.titlebutton',
                    '.titlebar.default-decoration button.titlebutton')
        child = ''
        rules = []
    else:
        prefixes = ('windowcontrols > button', 'windowcontrols > button.titlebutton',
                    'windowcontrols > button:not(.flat):not(.destructive-action):not(.titlebutton)')
        child = ' > image'
        rules = ['windowcontrols { border-spacing: 0; }']
    ink = color('close', True, False, dark)
    ink_backdrop = color('close', False, False, dark)
    rest = '.08' if dark else '.055'
    rest_backdrop = '.055' if dark else '.04'
    for kind in ('minimize', 'maximize', 'close'):
        def selectors(state='', image=False, prefix=''):
            return ', '.join(f'{prefix}{base}.{kind}{state}{child if image else ""}' for base in prefixes)

        if kind == 'minimize':
            geom = 'min-width: 31px; min-height: 30px; margin: 1px 1px 1px 0; border-radius: 15px 4px 4px 15px;'
            active_rad = 'border-radius: 7px;'
        elif kind == 'maximize':
            geom = 'min-width: 31px; min-height: 30px; margin: 1px 0 1px 1px; border-radius: 4px 15px 15px 4px;'
            active_rad = 'border-radius: 7px;'
        else:
            geom = 'min-width: 30px; min-height: 30px; margin: 1px 0 1px 12px; border-radius: 15px;'
            active_rad = 'border-radius: 6px;'

        rules.append(f'''{selectors()} {{
  {geom} padding: 0;
  border: none;
  background-color: alpha({ink}, {rest}); background-image: none;
  box-shadow: none; text-shadow: none; -gtk-icon-shadow: none;
}}
{selectors(':backdrop')} {{
  {geom} padding: 0;
  border: none;
  background-color: alpha({ink_backdrop}, {rest_backdrop}); background-image: none;
  box-shadow: none; text-shadow: none; -gtk-icon-shadow: none;
}}
{selectors(image=True)} {{
  background-position: center; background-repeat: no-repeat; background-size: {ICON}px {ICON}px;
  color: transparent; transition: none;
}}''')
        if child:
            rules.append(f'''{selectors(image=True)} {{
  min-width: {ICON}px; min-height: {ICON}px; -gtk-icon-size: {ICON}px;
  border: none; padding: 0; margin: 0; box-shadow: none; background-color: transparent;
}}''')
        wash = color(kind, True, True, dark)
        if kind == 'close':
            hover_alpha = '.18' if dark else '.14'
            active_alpha = '.24' if dark else '.20'
            rules.append(f'''{selectors(':hover')}, {selectors(':backdrop:hover')} {{
  background-color: alpha({wash}, {hover_alpha}); border-radius: 10px;
}}
{selectors(':active')}, {selectors(':backdrop:active')} {{
  background-color: alpha({wash}, {active_alpha}); {active_rad}
}}''')
        else:
            hover_alpha = '.14' if dark else '.115'
            active_alpha = '.21' if dark else '.17'
            rules.append(f'''{selectors(':hover')}, {selectors(':backdrop:hover')} {{
  background-color: alpha({wash}, {hover_alpha});
}}
{selectors(':active')}, {selectors(':backdrop:active')} {{
  background-color: alpha({wash}, {active_alpha}); {active_rad}
}}''')
        for prefix, glyph in [('', kind)] + ([('window.maximized ', 'restore')] if kind == 'maximize' else []):
            for state, variant in (('', ''), (':backdrop', '-backdrop'), (':hover', '-hover'),
                                   (':backdrop:hover', '-hover')):
                rules.append(f'''{selectors(state, True, prefix)} {{
  background-image: {_scaled_asset(glyph+variant)};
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
headerbar {{ background-color: mix({colors["sidebar_bg"]}, @theme_selected_bg_color, 0.07); }}
headerbar:backdrop {{ background-color: {colors["sidebar_bg"]}; }}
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
            css = gtk_css(palette, family, size, version)
            write_window_control_assets(directory, dark)
            replace(directory / 'gtk.css', css)
            if dark:
                replace(directory / 'gtk-dark.css', css)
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
