# SPDX-License-Identifier: GPL-2.0-or-later
"""AppKit renders the shared catalog, dock layout and live window choices."""
from gi.repository import GLib
from launcher import GRID, MORE, SETTINGS, animations, dock_layout
from native_controls import artwork


def _activities_controller(desktop):
    act = getattr(desktop, 'activities', None)
    return act if getattr(act, '_is_activities_controller', False) is True else None


class NativeLauncher:
    def __init__(self, layers):
        self.layers = layers
        self.desktop = layers.desktop
        self.signature = self.search = self.context = None
        self.actions = []
        self.generation = 0
        self.pending = False
        self.overflow = {}
        self.images = {}

    @property
    def apps(self):
        return self.desktop.launcher

    def keys(self):
        return self.apps._pinned_keys()

    def tile(self, key):
        scale = max(self.layers.scales.values(), default=1)
        identity = key, scale
        if identity not in self.images:
            if len(self.images) >= 128:
                self.images.clear()
            self.images[identity] = artwork(self.apps.art(key, 52, scale))
        return dict(key=key, title=self.apps.title(key), image=self.images[identity])

    def dock(self):
        d = self.desktop
        if not hasattr(d, 'launcher'):
            return
        appearance = d.settings.appearance
        pins = self.keys()
        transient = self.apps._transient_order
        animate = animations()
        status = {key: self.apps.status(key) for key in [*pins, *transient, SETTINGS]}
        act = _activities_controller(d)
        act_summaries = {}
        if act is not None:
            for key in [*pins, *transient, SETTINGS]:
                summary = act.dock_summary(key, status[key][0])
                if summary is not None:
                    act_summaries[key] = summary
        act_sig = tuple(
            (key, s['show_badge'], s['badge'], s['percent'], s['accessible'])
            for key, s in sorted(act_summaries.items())
        )
        signature = (tuple(self.layers.sizes.items()), tuple(self.layers.scales.items()), tuple(pins),
                     tuple(transient), status, act_sig, d.preferences.size, d.preferences.dodge,
                     appearance.effective_scheme(), appearance.effective_accent(), appearance.state['tinted'], animate)
        if self.signature == signature:
            return
        palette = appearance.effective_palette()
        scale = max(self.layers.scales.values(), default=1)
        for key in (GRID, MORE, SETTINGS):
            self.images.pop((key, scale), None)
        layouts = {}
        self.overflow.clear()
        for output, (width, _) in self.layers.sizes.items():
            fixed, running, overflow = dock_layout(width, d.preferences.size, pins, transient)
            self.overflow[output] = overflow
            tiles = []
            for key in [GRID, *fixed, *running, *([MORE] if overflow else []), SETTINGS]:
                count, active = status.get(key, (0, False))
                tile = dict(self.tile(key), count=count, active=active)
                summary = act_summaries.get(key)
                if summary is not None:
                    if summary['show_badge']:
                        tile['activityBadge'] = summary['badge']
                    if summary['progress'] is not None:
                        tile['activityProgress'] = round(float(summary['progress']), 4)
                        tile['activityPercent'] = int(summary['percent'])
                    if summary['accessible']:
                        tile['activityLabel'] = summary['accessible']
                tiles.append(tile)
            layouts[output] = dict(tiles=tiles, pinned=len(fixed), separated=bool(running))
        self.layers.send('dock', layouts=layouts, size=d.preferences.size, animate=animate,
                         dodge=d.preferences.dodge, fill=palette['dock_fill'], border=palette['dock_rim'],
                         cardBg=(*palette['card_bg'], 1),
                         ink=(*palette['fg_primary'], 1), accent=(*palette['accent_outline'], 1),
                         dark=palette['scheme'] == 'dark')
        self.signature = signature

    def close_menu(self):
        self.context = None
        self.actions = []

    def toggle(self, output=None):
        self.close_menu()
        if self.search is not None:
            self.layers.send('launcherHide')
            self.search = None
            return
        self.search = dict(output=output or next(iter(self.layers.sizes), None),
                           query='', group=0, start=0, sequence=0)
        self.results(show=True)

    def refresh(self):
        self.signature = None
        self.images.clear()
        if self.search is not None:
            self.results()

    def results(self, show=False):
        self.pending = False
        state = self.search
        if state is None or self.desktop.layers is not self.layers:
            return
        groups = ['All Apps', *sorted(self.apps.catalog.groups)]
        state['group'] %= len(groups)
        group = groups[state['group']] if state['group'] else None
        keys = self.apps.catalog.search(state['query'], group)
        start = state['start'] = max(0, min(state['start'], len(keys)-1))
        pins = set(self.keys())
        rows = [dict(self.tile(k), pinned=k in pins, fixed=k == SETTINGS)
                for k in keys[start:start+20]]
        self.layers.send('launcherResults', **state, groups=groups, rows=rows, total=len(keys), show=show)

    def change(self, key, target=None):
        if self.apps.change(key, target) is not False and self.search:
            self.results()

    def menu(self, key, message, context=True):
        output = message['output']
        self.search = None
        self.context = dict(key=key, output=output, context=context,
                            offset=message.get('offset', 0), bottom=message.get('bottom', 80))
        self.refresh_menu(show=True)

    def refresh_menu(self, show=False):
        if not self.context:
            return
        ctx = self.context
        items = self.apps.menu_items(ctx['key'], ctx['context'], self.overflow.get(ctx['output'], ()))
        if not items:
            self.close_menu()
            self.layers.send('launcherHide')
            return
        rows = [dict(key=identity, title=label) for identity, label, _ in items]
        if not show and rows == self.menu_rows:
            return
        self.menu_rows = rows
        self.generation += 1
        self.actions = [action for _, _, action in items]
        self.layers.send('launcherMenu', generation=self.generation, show=show, rows=rows, **ctx)

    def dispatch(self, message):
        key, kind = message.get('key'), message['kind']
        if kind == 'reorder':
            target = message['target']
            if key in self.keys() and target in self.keys() and key != target:
                self.change(key, target)
        elif kind == 'activate':
            if key == GRID:
                self.toggle(message['output'])
            elif key == MORE or self.apps.status(key)[0] > 1:
                self.menu(key, message, False)
            else:
                self.apps.activate_app(key)
        elif kind == 'launcherContext':
            self.menu(key, message)
        elif kind == 'launcherAction' and message['generation'] == self.generation:
            i = message['index']
            if 0 <= i < len(self.actions):
                action = self.actions[i]
                self.close_menu()
                action()
        elif kind == 'launcherClosed':
            self.close_menu()
            self.search = None
        elif self.search is not None:
            if kind == 'launcherQuery':
                self.search.update(query=message['query'][:256], group=message['group'],
                                   start=message['start'], sequence=message['sequence'])
                if not self.pending:
                    self.pending = True
                    GLib.idle_add(self.results)
            elif key in self.apps.catalog.apps:
                if kind == 'launcherOpen':
                    if self.apps.status(key)[0] > 1:
                        self.menu(key, self.search, False)
                    else:
                        self.search = None
                        self.apps.activate_app(key)
                elif kind == 'launcherPin' and key != SETTINGS:
                    self.change(key)
                elif kind == 'launcherMove' and key in self.keys():
                    pins = self.keys()
                    index = pins.index(key) + message['direction']
                    if 0 <= index < len(pins):
                        self.change(key, pins[index])
