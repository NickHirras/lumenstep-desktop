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


def traffic_light_svg(kind, fill, edge, mark=None, toggled=False, scale=1):
    """Build a 16x16 logical SVG with a centered 14px Lumen traffic-light dot.

    Keeping a 1px transparent inset inside the 16x16 box ensures GTK 3, GTK 4
    and Chromium's NavButtonProviderGtk (which always allocates at least a
    16x16 icon box) all render an exact 14px circle matching desktop/decorations.py
    and desktop/LumenHeader.m.
    """
    glyph = ''
    if mark:
        if kind == 'close':
            glyph = (
                f'<path d="M5.3 5.3 L10.7 10.7 M5.3 10.7 L10.7 5.3" '
                f'stroke="{mark}" stroke-width="1.6" stroke-linecap="round" fill="none"/>'
            )
        elif kind == 'minimize':
            glyph = (
                f'<path d="M4.5 8 L11.5 8" '
                f'stroke="{mark}" stroke-width="1.6" stroke-linecap="round" fill="none"/>'
            )
        elif kind == 'maximize' and not toggled:
            glyph = (
                f'<polygon points="4.6,4.6 9.6,4.6 4.6,9.6" fill="{mark}"/>'
                f'<polygon points="11.4,11.4 6.4,11.4 11.4,6.4" fill="{mark}"/>'
            )
        else:
            glyph = (
                f'<polygon points="7.3,7.3 7.3,3.5 3.5,7.3" fill="{mark}"/>'
                f'<polygon points="8.7,8.7 8.7,12.5 12.5,8.7" fill="{mark}"/>'
            )
    size = 16 * scale
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" '
        'viewBox="0 0 16 16">'
        f'<circle cx="8" cy="8" r="6.6" fill="{fill}" stroke="{edge}" stroke-width="0.8"/>'
        f'{glyph}</svg>\n'
    )


def write_window_control_assets(directory, dark):
    assets = directory / 'assets'
    muted_fill, muted_edge = ('#586278', '#485368') if dark else ('#cbd0d9', '#bdc2cb')
    specs = [('backdrop', 'close', muted_fill, muted_edge, None, False)]
    for kind, fill, edge, active_fill, active_edge, mark in TRAFFIC_LIGHTS:
        specs.extend((
            (kind, kind, fill, edge, None, False),
            (f'{kind}-hover', kind, fill, edge, mark, False),
            (f'{kind}-active', kind, active_fill, active_edge, mark, False),
        ))
        if kind == 'maximize':
            specs.extend((
                (f'{kind}-toggled-hover', kind, fill, edge, mark, True),
                (f'{kind}-toggled-active', kind, active_fill, active_edge, mark, True),
            ))
    for name, kind, fill, edge, mark, toggled in specs:
        for scale, suffix in ((1, ''), (2, '@2')):
            svg = traffic_light_svg(kind, fill, edge, mark=mark, toggled=toggled, scale=scale)
            replace(assets / f'{name}{suffix}.svg', svg)


def _scaled_asset(name):
    return f'-gtk-scaled(url("assets/{name}.svg"), url("assets/{name}@2.svg"))'


def window_controls_css(dark, version):
    rules = []
    if version == 3:
        prefixes = (
            'headerbar button.titlebutton',
            'headerbar.default-decoration button.titlebutton',
            '.titlebar button.titlebutton',
            '.titlebar.default-decoration button.titlebutton',
        )
        base = ', '.join(f'{p}.{k}' for k, *_ in TRAFFIC_LIGHTS for p in prefixes)
        backdrop = ', '.join(f'{p}.{k}:backdrop' for k, *_ in TRAFFIC_LIGHTS for p in prefixes)
        # 16px button + 2px horizontal margin + 6px headerbar spacing = 24px pitch.
        rules.append(f'''{base} {{
  min-width: 16px; min-height: 16px; padding: 0; margin: 0 1px;
  border: none; border-radius: 0; outline: none;
  background-color: transparent; background-position: center;
  background-repeat: no-repeat; background-size: 16px 16px;
  box-shadow: none; text-shadow: none; -gtk-icon-shadow: none;
  color: transparent; transition: none;
}}''')
        for kind, *_ in TRAFFIC_LIGHTS:
            normal = ', '.join(f'{p}.{kind}' for p in prefixes)
            rules.append(f'''{normal} {{
  background-image: {_scaled_asset(kind)}; color: transparent;
}}''')
        rules.append(f'''{backdrop} {{
  background-image: {_scaled_asset('backdrop')}; color: transparent;
}}''')
        for kind, *_ in TRAFFIC_LIGHTS:
            hover = ', '.join(
                f'{p}.{kind}{state}'
                for p in prefixes for state in (':hover', ':backdrop:hover')
            )
            active = ', '.join(
                f'{p}.{kind}{state}'
                for p in prefixes for state in (':active', ':backdrop:active')
            )
            rules.append(f'''{hover} {{
  background-image: {_scaled_asset(f'{kind}-hover')};
  background-color: transparent; color: transparent;
}}
{active} {{
  background-image: {_scaled_asset(f'{kind}-active')};
  background-color: transparent; color: transparent;
}}''')
            if kind == 'maximize':
                m_hover = ', '.join(
                    f'.maximized {p}.{kind}{state}'
                    for p in prefixes for state in (':hover', ':backdrop:hover')
                )
                m_active = ', '.join(
                    f'.maximized {p}.{kind}{state}'
                    for p in prefixes for state in (':active', ':backdrop:active')
                )
                rules.append(f'''{m_hover} {{
  background-image: {_scaled_asset(f'{kind}-toggled-hover')};
  background-color: transparent; color: transparent;
}}
{m_active} {{
  background-image: {_scaled_asset(f'{kind}-toggled-active')};
  background-color: transparent; color: transparent;
}}''')
        return '\n'.join(rules) + '\n'

    # GTK 4 renders the circular surface on windowcontrols > button > image.
    # Match both native GTK 4 buttons (beating the generic :not(...) chain) and
    # Chromium's GTK 4 synthetic windowcontrols > button.titlebutton nodes.
    # 18px button + 6px border-spacing = 24px pitch across GTK 4 and Chromium.
    btn_sels = []
    btn_states = []
    for k, *_ in TRAFFIC_LIGHTS:
        for base_sel in (
            f'windowcontrols > button.{k}:not(.flat):not(.destructive-action):not(.titlebutton)',
            f'windowcontrols > button.titlebutton.{k}',
            f'headerbar.default-decoration windowcontrols > button.{k}:not(.flat):not(.destructive-action):not(.titlebutton)',
            f'headerbar.default-decoration windowcontrols > button.titlebutton.{k}',
        ):
            btn_sels.append(base_sel)
            for s in (':hover', ':active', ':checked', ':focus', ':backdrop'):
                btn_states.append(f'{base_sel}{s}')
    btn_sel = ', '.join(btn_sels)
    btn_state_sel = ', '.join(btn_states)
    rules.append(f'''windowcontrols {{ border-spacing: 6px; padding: 0 4px; }}
headerbar windowcontrols.start {{ margin-left: 4px; }}
headerbar windowcontrols.start > button:first-child {{ padding-left: 0; }}
headerbar windowcontrols.end > button:last-child {{ padding-right: 0; }}
{btn_sel},
{btn_state_sel} {{
  min-width: 18px; min-height: 18px; padding: 0; margin: 0;
  background-color: transparent; background-image: none;
  border: none; border-radius: 0; box-shadow: none; outline: none;
}}
windowcontrols > button.close > image,
windowcontrols > button.minimize > image,
windowcontrols > button.maximize > image {{
  min-width: 16px; min-height: 16px; padding: 0; margin: 0;
  border: none; border-radius: 0;
  background-color: transparent; background-position: center;
  background-repeat: no-repeat; background-size: 16px 16px;
  box-shadow: none; -gtk-icon-size: 16px;
  color: transparent; transition: none;
}}''')
    for kind, *_ in TRAFFIC_LIGHTS:
        rules.append(f'''windowcontrols > button.{kind} > image {{
  background-image: {_scaled_asset(kind)}; color: transparent;
}}''')
    backdrop = ', '.join(f'windowcontrols > button.{k}:backdrop > image' for k, *_ in TRAFFIC_LIGHTS)
    rules.append(f'''{backdrop} {{
  background-image: {_scaled_asset('backdrop')}; color: transparent;
}}''')
    for kind, *_ in TRAFFIC_LIGHTS:
        rules.append(f'''windowcontrols:hover > button.{kind} > image,
windowcontrols > button.{kind}:hover > image,
windowcontrols:hover > button.{kind}:backdrop > image,
windowcontrols > button.{kind}:backdrop:hover > image {{
  background-image: {_scaled_asset(f'{kind}-hover')};
  background-color: transparent; color: transparent;
}}
windowcontrols > button.{kind}:active > image,
windowcontrols > button.{kind}:backdrop:active > image {{
  background-image: {_scaled_asset(f'{kind}-active')};
  background-color: transparent; color: transparent;
}}''')
        if kind == 'maximize':
            rules.append(f'''window.maximized windowcontrols:hover > button.{kind} > image,
window.maximized windowcontrols > button.{kind}:hover > image,
window.maximized windowcontrols:hover > button.{kind}:backdrop > image,
window.maximized windowcontrols > button.{kind}:backdrop:hover > image {{
  background-image: {_scaled_asset(f'{kind}-toggled-hover')};
  background-color: transparent; color: transparent;
}}
window.maximized windowcontrols > button.{kind}:active > image,
window.maximized windowcontrols > button.{kind}:backdrop:active > image {{
  background-image: {_scaled_asset(f'{kind}-toggled-active')};
  background-color: transparent; color: transparent;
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
