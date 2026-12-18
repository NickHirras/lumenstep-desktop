# SPDX-License-Identifier: GPL-2.0-or-later
"""Present compositor and session prompts through the AppKit helper.

The service retains ownership of the sockets, timers, and recovery data. A
reply is valid only for a particular presentation, even if the same app
hangs again or a different window takes its place in the switcher.
"""
from collections import Counter
from dataclasses import asdict

from gi.repository import GLib, Gtk

from native_controls import artwork
from arrangements import group_icon
from switcher import clean_window_subtitle, short_tile_label
from unresponsive import ICON_SIZE


class NativeDialogs:
    def __init__(self, layers):
        self.layers = layers
        self.desktop = layers.desktop
        self.serial = 0
        self.visible = {}
        self.tiles = None
        self.restore_state = self.timer = None

    def show(self, name, **fields):
        appearance = self.desktop.settings.appearance
        p = appearance.effective_palette()
        self.serial += 1
        self.visible[name] = self.serial
        self.layers.send('dialog', name=name, serial=self.serial, font=appearance.state['font_family'],
                         surface=(*p['card_bg'], .96), border=(*p['card_border'], .8),
                         ink=(*p['fg_primary'], 1), muted=(*p['fg_secondary'], 1),
                         accent=(*p['accent'], 1), **fields)

    def hide(self, name):
        if self.visible.pop(name, None) is not None:
            self.layers.send('dialog', name=name, hide=True)
        if name == 'switcher':
            self.tiles = None

    def switcher(self, s):
        # Selection-only updates do not need to re-encode or send the icons.
        layout = s.layout
        props = dict(output=s.output_name, selected=s.selected, scroll=s.target_scroll,
                     width=layout.canvas_w, height=layout.canvas_h, layout=asdict(layout),
                     animate=Gtk.Settings.get_default().get_property('gtk-enable-animations'))
        scale = self.layers.scales.get(s.output_name, 1)
        signature = (s.output_name, scale, layout, s.windows)
        if self.tiles != signature:
            self.tiles = signature
            apps = [s.resolver.display_name(w.get('app_id', ''), w.get('title', ''), w.get('instance', ''))
                    for w in s.windows]
            counts = Counter(apps)
            tiles = []
            for i, (app, w) in enumerate(zip(apps, s.windows)):
                app_id, title = w.get('app_id', ''), w.get('title', '')
                subtitle = clean_window_subtitle(app, title, app_id)
                tag = short_tile_label(subtitle, title, f'#{i + 1}') if counts[app] > 1 else ''
                icon = s.resolver.icon_surface(app_id, app, layout.icon_size, scale, w.get('instance', ''))
                if w.get('group'):
                    icon = group_icon(s.resolver, w['group'], layout.icon_size, scale)
                    app = ' + '.join(s.resolver.display_name(m['app'], '') for m in w['group'])
                    subtitle, tag = 'Down to choose a window', ''
                tiles.append(dict(title=app, subtitle=subtitle, tag=tag, image=artwork(icon),
                                  minimized=bool(w.get('minimized')), focused=bool(w.get('focused')),
                                  hung=bool(w.get('unresponsive'))))
            props['tiles'] = tiles
        s.scroll = s.target_scroll
        self.show('switcher', **props)

    def prompt(self, overlay, left, top):
        p, layout = overlay.prompt, overlay.layout
        icon = overlay.resolver.icon_surface(p.app_id, p.app_name, ICON_SIZE, self.layers.scales.get(p.output, 1))
        self.show('force', output=p.output, left=left, top=top, width=layout.surface_w,
                  height=layout.surface_h, layout=asdict(layout), image=artwork(icon),
                  confirm=p.reason == 'force_quit')

    def offer_restore(self, state):
        self.restore_state = state
        self.show('restore', width=520, height=82, checkpoint=bool(state.get('checkpoint')))

    def resume(self):
        self.timer = None
        self.hide('restore')
        state, self.restore_state = self.restore_state, None
        self.desktop.workspace.restore(state)
        return False

    def offer_logout(self, remember):
        if 'logout' not in self.visible:
            self.show('logout', width=470, height=236, remember=remember)

    def dispatch(self, message):
        name, action = message.get('name'), message.get('action')
        if name not in self.visible or message.get('serial') != self.visible[name]:
            return
        if name == 'switcher':
            s = self.desktop.switcher
            index = message.get('index')
            if action == 'cancel':
                s.send_command('cancel')
            elif type(index) is int:
                if action in ('commit', 'close') and 0 <= index < len(s.windows):
                    s.send_command(f'{action} {index}')
                elif action == 'step' and index in (-1, 1):
                    s.send_command(f'step {index}')
        elif name == 'force':
            overlay = self.desktop.unresponsive
            if action == 'primary':
                overlay._activate_primary()
            elif action == 'cancel':
                overlay._activate_secondary()
        elif name == 'logout' and action in ('primary', 'cancel'):
            self.hide(name)
            if action == 'primary':
                self.desktop.confirm_logout(message.get('remember') == 1)
        elif name == 'restore':
            # Give the user three seconds starting when the compositor has
            # configured the prompt, even during a slow cold start.
            if action == 'shown' and self.timer is None:
                self.timer = GLib.timeout_add(3000, self.resume)
            elif action == 'cancel':
                if self.timer is not None:
                    GLib.source_remove(self.timer)
                self.timer = self.restore_state = None
                self.hide(name)

    def fallback(self):
        if self.timer is not None:
            GLib.source_remove(self.timer)
            self.timer = None
        if self.restore_state is not None:
            self.desktop.offer_restore(self.restore_state)
            self.restore_state = None
        if 'switcher' in self.visible:
            self.desktop.switcher._reveal()
        if 'force' in self.visible:
            self.desktop.unresponsive._present()
        # A failed helper never confirms a pending logout.
        self.visible.clear()
