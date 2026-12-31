# SPDX-License-Identifier: GPL-2.0-or-later
"""Publish the Lumen palette to GTK, the settings portal and Qt via its GTK platform theme."""
from functools import lru_cache
import json
import os
from pathlib import Path
import shutil
from gi.repository import Gio
from decorations import GLYPHS, ICON, STROKE, TARGET, color

INTERFACE = 'org.gnome.desktop.interface'
WM_PREFERENCES = 'org.gnome.desktop.wm.preferences'
BUTTON_LAYOUT = ':minimize,maximize,close'
ICON_THEME = 'LumenStep'
DEFAULT_ICON_THEMES = {'', 'Adwaita', 'hicolor', ICON_THEME}
SNAP_ACCENT_PRESETS = (
    ('', '1766D8'),
    ('indigo', '4F46E5'),
    ('teal', '0D9488'),
    ('emerald', '16A34A'),
    ('amber', 'D97706'),
    ('coral', 'E11D48'),
    ('violet', '7C3AED'),
    ('slate', '475569'),
)
GNOME_ACCENT_COLORS = (
    ('blue', (0x17, 0x66, 0xD8)),
    ('blue', (0x35, 0x84, 0xE4)),
    ('teal', (0x0D, 0x94, 0x88)),
    ('green', (0x16, 0xA3, 0x4A)),
    ('yellow', (0xC8, 0x88, 0x00)),
    ('orange', (0xD9, 0x77, 0x06)),
    ('red', (0xE1, 0x1D, 0x48)),
    ('pink', (0xD5, 0x61, 0x99)),
    ('purple', (0x7C, 0x3A, 0xED)),
    ('purple', (0x4F, 0x46, 0xE5)),
    ('slate', (0x47, 0x55, 0x69)),
    ('brown', (0x98, 0x6A, 0x44)),
)
ICON_THEME_INDEX = f'''[Icon Theme]
Name={ICON_THEME}
Comment=LumenStep Icon Theme
Inherits=Adwaita,hicolor
Directories=symbolic/ui

[symbolic/ui]
Context=UI
Size=16
MinSize=8
MaxSize=512
Type=Scalable
'''
# Filled outlines of decorations.GLYPHS (STROKE=1.75 round caps/joins in a
# 20x20 viewBox) so GTK/Libadwaita symbolic icon loaders recolor via fill.
SYMBOLIC_WINDOW_PATHS = {
    'close': (
        'M 4.3813 5.6187 A 0.875 0.875 0 0 1 5.6187 4.3813 L 10 8.7626 '
        'L 14.3813 4.3813 A 0.875 0.875 0 0 1 15.6187 5.6187 L 11.2374 10 '
        'L 15.6187 14.3813 A 0.875 0.875 0 0 1 14.3813 15.6187 L 10 11.2374 '
        'L 5.6187 15.6187 A 0.875 0.875 0 0 1 4.3813 14.3813 L 8.7626 10 Z'
    ),
    'minimize': (
        'M 4.3813 7.6187 A 0.875 0.875 0 0 1 5.6187 6.3813 L 10 10.7626 '
        'L 14.3813 6.3813 A 0.875 0.875 0 0 1 15.6187 7.6187 L 10.6187 12.6187 '
        'A 0.875 0.875 0 0 1 9.3813 12.6187 Z '
        'M 4 15.125 H 16 A 0.875 0.875 0 0 1 16 16.875 H 4 A 0.875 0.875 0 0 1 4 15.125 Z'
    ),
    'maximize': (
        'M 4.875 9 A 0.875 0.875 0 0 1 3.125 9 V 4 A 0.875 0.875 0 0 1 4 3.125 H 9 '
        'A 0.875 0.875 0 0 1 9 4.875 H 4.875 V 9 Z '
        'M 15.125 11 A 0.875 0.875 0 0 1 16.875 11 V 16 A 0.875 0.875 0 0 1 16 16.875 H 11 '
        'A 0.875 0.875 0 0 1 11 15.125 H 15.125 V 11 Z'
    ),
    'restore': (
        'M 8.125 4 A 0.875 0.875 0 0 1 9.875 4 V 9 A 0.875 0.875 0 0 1 9 9.875 H 4 '
        'A 0.875 0.875 0 0 1 4 8.125 H 8.125 V 4 Z '
        'M 11.875 16 A 0.875 0.875 0 0 1 10.125 16 V 11 A 0.875 0.875 0 0 1 11 10.125 H 16 '
        'A 0.875 0.875 0 0 1 16 11.875 H 11.875 V 16 Z'
    ),
}


def replace(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix('.new')
    temporary.unlink(missing_ok=True)
    temporary.write_text(text)
    temporary.replace(path)


def write_symbolic_window_icons(root):
    # Publish a LumenStep freedesktop icon theme (inheriting Adwaita,hicolor)
    # inside XDG_DATA_DIRS so Libadwaita header bars resolve window-*-symbolic
    # to LumenStep's glyphs via currentColor on both Trixie and Sid without
    # forcing GTK CSS over their widget geometry.
    theme_dir = root / 'icons' / ICON_THEME
    replace(theme_dir / 'index.theme', ICON_THEME_INDEX)
    ui_dir = theme_dir / 'symbolic' / 'ui'
    for kind, path in SYMBOLIC_WINDOW_PATHS.items():
        svg = (
            f'<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" '
            f'viewBox="0 0 {ICON} {ICON}"><path fill="#2e3436" d="{path}"/></svg>\n'
        )
        replace(ui_dir / f'window-{kind}-symbolic.svg', svg)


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
            if kind == 'minimize':
                solo = ', '.join(
                    selectors(f'{pseudo}{state}')
                    for pseudo in (':last-child', ':first-child:nth-last-child(2)')
                    for state in ('', ':backdrop')
                )
                rules.append(f'''{solo} {{
  min-width: 30px; margin: 1px 0; border-radius: 15px;
}}''')
            elif kind == 'maximize':
                solo = f'{selectors(":first-child")}, {selectors(":first-child:backdrop")}'
                rules.append(f'''{solo} {{
  min-width: 30px; margin: 1px 0; border-radius: 15px;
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


@lru_cache(maxsize=1)
def _design_tokens():
    here = Path(__file__).resolve().parent
    for path in (here / 'tokens.json', here.parent / 'docs/hig/tokens.json',
                 Path('/opt/lumen/tokens.json')):
        if path.is_file():
            return json.loads(path.read_text())
    raise FileNotFoundError('Missing LumenStep design tokens')


def gtk_css(palette, family, size, version):
    from appearance import _mix_rgb, ensure_contrast

    scheme = palette['scheme']
    dark = scheme == 'dark'
    if version == 3:
        base = 'Adwaita/gtk-contained' + ('-dark' if dark else '')
        popover = 'popover.background'
        menu = 'menu, menu.menu, menu.context-menu, popover.background.menu'
        items = ('menu menuitem', 'menu.menu menuitem', 'menu.context-menu menuitem', 'popover.menu modelbutton.flat')
        text_selection = ('textview text selection:focus, .view text selection:focus, '
                          'textview text selection:backdrop, .view text selection:backdrop')
        field_selection = 'entry selection:backdrop'
    else:
        base = 'Default/Default-' + ('dark' if dark else 'light')
        popover = 'popover.background > contents, popover.background > arrow'
        menu = 'popover.background.menu > contents, popover.background.menu > arrow'
        items = ('popover.menu modelbutton',)
        text_selection = 'textview > text > selection:focus-within, label > selection:focus-within'
        field_selection = ('entry > text > selection, searchentry > text > selection, '
                           'entry > text > selection:focus-within, searchentry > text > selection:focus-within')
    colors = {k: '#%02x%02x%02x' % v for k, v in palette.items() if isinstance(v, tuple) and len(v) == 3}
    hover_ink = '#%02x%02x%02x' % ensure_contrast(palette['btn_fg'], palette['btn_hover'])
    entry_edge = '#%02x%02x%02x' % ensure_contrast(palette['input_border'], palette['input_bg'], 3)
    control_ink = '#%02x%02x%02x' % ensure_contrast(palette['accent_fg'], palette['accent_control'])
    tokens = _design_tokens()
    if not palette.get('is_folio'):
        # Restoring the desktop also restores the stock LumenKit controls.
        stock = tokens['palette'][scheme]
        colors.update(btn_bg=stock['button'].lower(), banner_border=stock['buttonEdge'].lower(),
                      input_bg=stock['field'].lower())
        entry_edge = stock['fieldEdge'].lower()
    wash = tokens['accent']['selection'][scheme]
    menu_hover = _mix_rgb(palette['menu_bg'], palette['accent_outline'], wash)
    menu_hover_ink = '#%02x%02x%02x' % ensure_contrast(palette['menu_fg'], menu_hover)
    button = 'button:not(.flat):not(.destructive-action):not(.titlebutton)'
    field = 'entry' if version == 3 else 'entry, searchentry'
    field_focus = 'entry:focus'
    if version == 4:
        field_focus += ', entry:focus-within, searchentry:focus-within'
    item_hover = ', '.join(f'{item}:{state}' for item in items for state in ('hover', 'selected', 'focus'))
    item_disabled = ', '.join(f'{item}:disabled' for item in items)
    item_accel = ', '.join(f'{item} accelerator' for item in items)
    family = family.replace('\\', '').replace('"', '')
    return f'''@import url("resource:///org/gtk/libgtk/theme/{base}.css");
@define-color theme_bg_color {colors['window_bg']};
/* Qt 6 reads its Window palette role from the insensitive GTK background. */
@define-color insensitive_bg_color @theme_bg_color;
@define-color theme_unfocused_bg_color @theme_bg_color;
@define-color theme_fg_color {colors['fg_primary']};
@define-color theme_base_color {colors['card_bg']};
@define-color theme_text_color @theme_fg_color;
@define-color accent_bg_color {colors['accent']};
@define-color accent_fg_color {colors['accent_fg']};
@define-color accent_color {colors['accent_text_on_card']};
@define-color theme_selected_bg_color mix(@theme_base_color, {colors['accent_outline']}, {wash});
@define-color theme_selected_fg_color @theme_text_color;
@define-color theme_unfocused_selected_bg_color @theme_selected_bg_color;
@define-color theme_unfocused_selected_fg_color @theme_selected_fg_color;
@define-color placeholder_text_color {colors['fg_secondary']};
@define-color borders {colors['card_border']};
window.background, dialog.background {{
  font-family: "{family}", sans-serif; font-size: {size}px;
  background-color: @theme_bg_color; color: @theme_fg_color;
}}
dialog.background {{ background-color: {colors['dialog_bg']}; }}
headerbar, toolbar, .toolbar, .inline-toolbar, menubar, statusbar, .sidebar {{
  background-image: none; background-color: {colors['sidebar_bg']};
  color: @theme_fg_color; border-color: @borders; box-shadow: none;
}}
headerbar {{ background-color: mix({colors["sidebar_bg"]}, @accent_bg_color, 0.07); }}
headerbar:backdrop {{ background-color: {colors["sidebar_bg"]}; }}
scrolledwindow.frame, frame > border, .frame {{ border-color: @borders; border-radius: 8px; }}
treeview.view, .view, list, textview.view text {{
  background-color: @theme_base_color; color: @theme_text_color; border-color: @borders;
}}
{popover} {{
  background-image: none; background-color: {colors['popover_bg']};
  color: {colors['menu_fg']}; border-color: {colors['popover_border']};
}}
/* Chromium samples the actual menu nodes, including GTK 4 model buttons. */
{menu} {{
  background-image: none; background-color: {colors['menu_bg']};
  color: {colors['menu_fg']}; border-color: {colors['menu_border']};
}}
{', '.join(items)} {{ color: {colors['menu_fg']}; }}
{item_accel} {{ color: {colors['menu_accel']}; }}
{item_hover} {{
  background-image: none; background-color: {'#%02x%02x%02x' % menu_hover};
  color: {menu_hover_ink}; outline-color: {colors['accent_control']};
}}
{item_disabled} {{ color: {colors['fg_disabled']}; }}
popover.menu modelbutton check, popover.menu modelbutton radio {{ color: {colors['menu_fg']}; }}
separator {{ background-color: @borders; }}
menu separator, popover.background.menu > contents separator {{ background-color: {colors['menu_border']}; }}
{field} {{
  background-image: none; background-color: {colors['input_bg']}; color: @theme_text_color;
  border: 1px solid {entry_edge}; border-radius: 8px;
}}
searchentry, entry.search {{
  border-radius: 999px;
}}
entry placeholder, searchentry placeholder {{ color: @placeholder_text_color; }}
{field_focus} {{
  border-color: {colors['accent_control']}; outline-color: {colors['accent_control']};
  box-shadow: inset 0 0 0 1px {colors['accent_control']};
}}
{button} {{
  background-image: none; background-color: {colors['btn_bg']}; color: {colors['btn_fg']};
  border: 1px solid {colors['banner_border']}; border-radius: 999px;
  padding-left: 14px; padding-right: 14px;
  text-shadow: none; box-shadow: none;
}}
combobox button.combo, dropdown > button {{
  background-color: @theme_base_color; border-color: {colors['input_border']}; border-radius: 10px;
}}
.inline-toolbar button:not(.destructive-action), toolbar button.flat {{
  background-image: none; color: {colors['btn_fg']}; background-color: {colors['btn_bg']};
  border: 1px solid {colors['banner_border']}; border-radius: 999px; box-shadow: none;
}}
treeview header button, treeview header button:not(.flat):not(.destructive-action) {{
  background-image: none; background-color: {colors['sidebar_bg']}; color: {colors['btn_fg']};
  border: 1px solid @borders; border-radius: 0; font-weight: bold; box-shadow: none;
}}
{button}:hover, .inline-toolbar button:not(.destructive-action):hover, toolbar button.flat:hover {{
  background-color: {colors['btn_hover']}; color: {hover_ink};
}}
{button}:focus {{ border-color: {colors['accent_control']}; }}
button:focus, checkbutton:focus, radiobutton:focus, switch:focus, scale:focus {{
  outline-color: {colors['accent_control']};
}}
selection, textview.view text selection, label selection, {text_selection},
.view:selected, .view:selected:focus, treeview.view:selected:focus, row:selected {{
  background-image: none; background-color: @theme_selected_bg_color; color: @theme_selected_fg_color;
}}
entry selection, searchentry selection, {field_selection} {{
  background-color: mix({colors['input_bg']}, {colors['accent_outline']}, {wash});
  color: @theme_selected_fg_color;
}}
/* Focused tree cells also supply the accent and on-accent pair to Chromium. */
treeview.view.cell:selected:focus {{
  background-image: none; background-color: @accent_bg_color; color: @accent_fg_color;
}}
{button}:checked, {button}.suggested-action {{
  background-color: @accent_bg_color; color: @accent_fg_color;
  border-color: {colors['accent_outline']};
}}
{button}:checked {{ border-radius: 10px; }}
{button}:checked:hover, {button}.suggested-action:hover {{
  background-color: {colors['accent_hover']}; color: {colors['accent_hover_fg']};
}}
{button}:disabled, .inline-toolbar button:not(.destructive-action):disabled, toolbar button.flat:disabled,
entry:disabled, searchentry:disabled, textview.view:disabled, textview.view:disabled text {{
  background-image: none; background-color: {colors['disabled_bg']}; color: {colors['disabled_fg']};
}}
{button}:disabled label, entry:disabled text, searchentry:disabled text {{ color: {colors['disabled_fg']}; }}
label:disabled {{ color: {colors['fg_disabled']}; }}
switch, scale trough {{
  background-image: none; background-color: {colors['scale_trough']}; border-color: @borders;
}}
switch {{ background-color: {colors['switch_trough']}; }}
switch:checked, scale highlight, checkbutton check:checked, checkbutton radio:checked, radiobutton radio:checked {{
  background-image: none; background-color: {colors['accent_control']};
  border-color: {colors['accent_outline']}; color: {control_ink};
}}
switch slider, scale slider {{
  background-image: none; background-color: {colors['knob_bg']}; border-color: @borders;
}}
switch:disabled, scale:disabled highlight, scale:disabled trough,
checkbutton check:checked:disabled, checkbutton radio:checked:disabled, radiobutton radio:checked:disabled {{
  background-color: {colors['disabled_bg']}; border-color: @borders; color: {colors['disabled_fg']};
}}
scrollbar:not(.overlay-indicator) trough, scrollbar.overlay-indicator.hovering trough {{
  background-image: none; background-color: {colors['sidebar_bg']};
}}
scrollbar slider {{
  background-image: none; background-color: {palette['scrollbar_bg']};
}}
scrollbar slider:hover, scrollbar slider:active {{ background-color: {palette['scrollbar_hover']}; }}
''' + window_controls_css(dark, version)


def _rgb_distance(a, b):
    rmean = (a[0] + b[0]) * 0.5
    dr = a[0] - b[0]
    dg = a[1] - b[1]
    db = a[2] - b[2]
    return ((2.0 + rmean / 256.0) * dr * dr
            + 4.0 * dg * dg
            + (2.0 + (255.0 - rmean) / 256.0) * db * db)


def nearest_snap_slug(accent_rgb, accent_hex=''):
    clean = accent_hex.strip().lstrip('#').upper() if isinstance(accent_hex, str) else ''
    for slug, hex6 in SNAP_ACCENT_PRESETS:
        if clean == hex6:
            return slug
    best_slug = ''
    best_dist = float('inf')
    for slug, hex6 in SNAP_ACCENT_PRESETS:
        rgb = (int(hex6[0:2], 16), int(hex6[2:4], 16), int(hex6[4:6], 16))
        dist = _rgb_distance(accent_rgb, rgb)
        if dist < best_dist:
            best_dist = dist
            best_slug = slug
    return best_slug


def nearest_gnome_accent(accent_rgb, supported):
    best_name = None
    best_dist = float('inf')
    for name, rgb in GNOME_ACCENT_COLORS:
        if name not in supported:
            continue
        dist = _rgb_distance(accent_rgb, rgb)
        if dist < best_dist:
            best_dist = dist
            best_name = name
    return best_name


def theme_name(palette, previous_theme=''):
    accent_rgb = palette.get('accent', (0x17, 0x66, 0xD8))
    slug = nearest_snap_slug(accent_rgb, palette.get('accent_hex', ''))
    parts = ['LumenStep', palette['scheme']]
    if slug:
        parts.append(slug)
    if palette.get('tinted'):
        parts.append('tinted')
    parts.append('B' if previous_theme.endswith('-A') else 'A')
    return '-'.join(parts)


def publish(palette, family, size):
    if not os.getenv('LUMEN_SESSION'):
        return
    root = Path(os.environ['XDG_RUNTIME_DIR']) / 'lumen-config'
    write_symbolic_window_icons(root)
    dark = palette['scheme'] == 'dark'
    source = Gio.SettingsSchemaSource.get_default()
    changed = False
    schema = source.lookup(INTERFACE, True) if source else None
    if schema:
        settings = Gio.Settings.new_full(schema, None, None)
        # Alternate names to reload CSS even when only the accent changed.
        old = settings.get_string('gtk-theme')
        theme = theme_name(palette, old)
        # The GTK platform theme used by Qt can read GtkSettings even when
        # a client does not inherit CSS from window.background. Publish the
        # hint in the session's XDG_CONFIG_DIRS, below per-user settings.
        from appearance import sanitize_font_family, sanitize_font_size
        font = f'{sanitize_font_family(family)} {max(8, round(sanitize_font_size(size) * 0.75))}'
        for version in (3, 4):
            replace(root / f'gtk-{version}.0' / 'settings.ini', f'[Settings]\ngtk-font-name={font}\n')
            directory = root / 'themes' / theme / f'gtk-{version}.0'
            css = gtk_css(palette, family, size, version)
            write_window_control_assets(directory, dark)
            replace(directory / 'gtk.css', css)
            if dark:
                replace(directory / 'gtk-dark.css', css)
        themes_root = root / 'themes'
        if themes_root.is_dir():
            keep = {theme, old}
            for entry in themes_root.iterdir():
                if entry.name.startswith('LumenStep-') and entry.name not in keep and entry.is_dir():
                    shutil.rmtree(entry, ignore_errors=True)
        settings.set_string('color-scheme', 'prefer-dark' if dark else 'prefer-light')
        settings.set_string('gtk-theme', theme)
        has_key = getattr(schema, 'has_key', None)
        if callable(has_key) and has_key('accent-color'):
            _, supported = schema.get_key('accent-color').get_range().unpack()
            accent_rgb = palette.get('accent', (0x17, 0x66, 0xD8))
            gnome_accent = nearest_gnome_accent(accent_rgb, supported)
            if gnome_accent is not None:
                settings.set_string('accent-color', gnome_accent)
        current_icons = settings.get_string('icon-theme')
        if current_icons in DEFAULT_ICON_THEMES and current_icons != ICON_THEME:
            settings.set_string('icon-theme', ICON_THEME)
        changed = True
    wm_schema = source.lookup(WM_PREFERENCES, True) if source else None
    if wm_schema:
        wm_settings = Gio.Settings.new_full(wm_schema, None, None)
        if wm_settings.get_string('button-layout') != BUTTON_LAYOUT:
            wm_settings.set_string('button-layout', BUTTON_LAYOUT)
            changed = True
    if changed:
        Gio.Settings.sync()
