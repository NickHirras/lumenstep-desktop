# SPDX-License-Identifier: GPL-2.0-or-later
"""Dock and paged search data. Only the service resolves IDs to launch actions."""
import cairo
from gi.repository import GLib, Gtk

from art import icon
from media_keys import _load_symbolic_surface
from native_controls import artwork

GRID = ':apps'
SETTINGS = 'org.lumenstep.settings.desktop'


class NativeLauncher:
    def __init__(self, layers):
        self.layers = layers
        self.desktop = layers.desktop
        self.original = set(self.desktop.dock_names)
        self.signature = self.search = None
        self.actions = []
        self.generation = 0
        self.pending = False

    @property
    def installed(self):
        return getattr(self.desktop, 'launcher', None)

    def keys(self):
        return self.installed._pinned_keys() if self.installed else self.desktop.dock_names

    def tile(self, key):
        d, launcher = self.desktop, self.installed
        resolver = d.switcher.resolver
        scale = max(self.layers.scales.values(), default=1)
        image = None
        if key in (GRID, SETTINGS):
            grid = key == GRID
            title = 'All Apps' if grid else 'System Settings'
            image = _load_symbolic_surface('view-app-grid-symbolic' if grid else 'preferences-system-symbolic',
                                           44, 2, (1, 1, 1, 1))
        elif launcher and key in launcher.catalog.apps:
            app = launcher.catalog.apps[key]
            title = app.get_display_name()
            image = resolver._load_gicon(app.get_icon(), 52, scale)
        elif not launcher and key in self.layers.programs:
            title = key
            if key in self.original:
                image = cairo.ImageSurface(cairo.FORMAT_ARGB32, 52*scale, 52*scale)
                image.set_device_scale(scale, scale)
                icon(cairo.Context(image), key)
        else:
            meta = (launcher or d)._transient_meta[key]
            title = resolver.display_name(meta['app_id'], meta['title'], meta['instance'])
            image = resolver.icon_surface(meta['app_id'], title, 52, scale, meta['instance'])
        if not image:
            image = resolver.icon_surface(key, title, 52, scale)
        return dict(key=key, title=title, image=artwork(image))

    def dock(self):
        d, launcher = self.desktop, self.installed
        appearance = d.settings.appearance
        pins = self.keys()
        transient = [k for k in (launcher or d)._transient_order if k not in pins]
        if launcher:
            running = [k for k in pins if launcher._is_running(k, launcher.builtin(k))]
            if launcher._is_running(SETTINGS):
                running.append(SETTINGS)
        else:
            running = [k for k in pins if k in d.apps or d._dock_windows.get(k)]
        animate = Gtk.Settings.get_default().get_property('gtk-enable-animations')
        signature = (max(self.layers.scales.values(), default=1), tuple(pins), tuple(transient),
                     running, d.preferences.size, d.preferences.dodge,
                     appearance.effective_scheme(), appearance.effective_accent(), appearance.state['tinted'], animate)
        if self.signature == signature:
            return
        palette = appearance.effective_palette()
        tiles = [dict(self.tile(k), running=k in running or k in transient)
                 for k in [GRID, *pins, SETTINGS, *transient]]
        self.layers.send('dock', tiles=tiles, pinned=len(pins), size=d.preferences.size, animate=animate,
                         dodge=d.preferences.dodge, fill=palette['dock_fill'], border=palette['dock_rim'],
                         dark=palette['scheme'] == 'dark')
        self.signature = signature

    def toggle(self, output=None):
        if self.search is not None:
            self.layers.send('launcherHide')
            self.search = None
            return
        self.search = dict(output=output or next(iter(self.layers.sizes), None),
                           query='', group=0, start=0, sequence=0)
        self.results(show=True)

    def refresh(self):
        self.signature = None
        if self.search is not None:
            self.results()

    def results(self, show=False):
        self.pending = False
        state = self.search
        if state is None or self.desktop.layers is not self.layers:
            return
        launcher = self.installed
        groups = ['All Apps']
        if launcher:
            groups.extend(sorted(launcher.catalog.groups))
        state['group'] %= len(groups)
        group = groups[state['group']] if state['group'] else None
        if launcher:
            keys = launcher.catalog.search(state['query'], group)
        else:
            words = state['query'].casefold().split()
            keys = sorted(k for k in self.layers.programs if all(w in k.casefold() for w in words))
        start = state['start'] = max(0, min(state['start'], len(keys)-1))
        pins = set(self.keys())
        rows = [dict(self.tile(k), pinned=k in pins, fixed=k == SETTINGS)
                for k in keys[start:start+10]]
        self.layers.send('launcherResults', **state, groups=groups, rows=rows, total=len(keys), show=show)

    def change(self, key, target=None):
        if self.installed:
            self.installed.change(key, target)
        else:
            # The demo has no persistent profile. Keep its GTK fallback in sync.
            pins = self.desktop.dock_names
            if target is not None:
                index = pins.index(target)
                pins.remove(key)
                pins.insert(index, key)
            elif key in pins:
                pins.remove(key)
            else:
                pins.append(key)
            self.desktop.on_windows_changed(self.desktop.switcher.live_windows)
        self.refresh()
        self.dock()

    def menu(self, key, message):
        d = self.desktop
        if self.installed:
            items = self.installed.menu_items(key)
        else:
            windows = d._dock_windows.get(key) or d._transient_windows.get(key) or []
            items = [(win.get('title') or 'Focus', lambda w=win: d.focus_window(w)) for win in windows[:8]]
            if key in self.keys():
                items.extend([('Open', lambda: d._activate_dock_app(key)),
                              ('Remove from Dock', lambda: self.change(key))])
            if windows:
                items.append(('Close All' if len(windows) > 1 else 'Close',
                              lambda: [d.close_window(w) for w in windows]))
        if not items:
            return
        self.generation += 1
        self.actions = [action for _, action in items]
        self.layers.send('launcherMenu', generation=self.generation, output=message['output'],
                         offset=message['offset'], bottom=message['bottom'], rows=[title for title, _ in items])

    def dispatch(self, message):
        key, kind = message.get('key'), message['kind']
        launcher, d = self.installed, self.desktop
        if kind == 'reorder':
            target = message['target']
            if key in self.keys() and target in self.keys() and key != target:
                self.change(key, target)
        elif kind == 'activate':
            if key == GRID:
                self.toggle(message['output'])
            elif launcher:
                launcher.activate_app(key)
            elif key == SETTINGS:
                d.settings.show()
            elif key in self.keys():
                d._activate_dock_app(key)
            elif key in d._transient_windows:
                d._activate_transient_app(key)
        elif kind == 'launcherContext':
            self.menu(key, message)
        elif kind == 'launcherAction' and message['generation'] == self.generation:
            i = message['index']
            if 0 <= i < len(self.actions):
                action = self.actions[i]
                self.actions = []
                action()
        elif kind == 'launcherClosed':
            self.actions = []
            self.search = None
        elif self.search is not None:
            if kind == 'launcherQuery':
                self.search.update(query=message['query'][:256], group=message['group'],
                                   start=message['start'], sequence=message['sequence'])
                # Coalesce a burst of keystrokes before loading and encoding icons.
                if not self.pending:
                    self.pending = True
                    GLib.idle_add(self.results)
            elif key in (launcher.catalog.apps if launcher else self.layers.programs):
                if kind == 'launcherOpen':
                    self.search = None
                    if launcher:
                        launcher.launch(key)
                    else:
                        d.open(key)
                elif kind == 'launcherPin' and key != SETTINGS:
                    self.change(key)
                elif kind == 'launcherMove' and key in self.keys():
                    pins = self.keys()
                    index = pins.index(key) + message['direction']
                    if 0 <= index < len(pins):
                        self.change(key, pins[index])
