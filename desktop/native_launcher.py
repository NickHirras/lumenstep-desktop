# SPDX-License-Identifier: GPL-2.0-or-later
"""AppKit renders the shared catalog, dock layout and live window choices."""
import os
from gi.repository import GLib
from launcher import GRID, MORE, SETTINGS, animations, dock_layout
from dock_stacks import (
    MAX_STACK_ITEMS,
    POPOVER_WIDTH,
    build_quick_look_payload,
    folder_accessible_label,
    folder_path_from_key,
    is_folder_key,
    open_folder_in_files,
    open_item_default,
    scan_folder_stack,
)
from native_controls import artwork
from tile_pairs import is_pair_key, pair_accessible_label, pair_id_from_key


def _activities_controller(desktop):
    act = getattr(desktop, 'activities', None)
    return act if getattr(act, '_is_activities_controller', False) is True else None


def _continuity_service(desktop):
    svc = getattr(desktop, 'continuity', None)
    return svc if getattr(svc, '_is_continuity_service', False) is True else None


class NativeLauncher:
    def __init__(self, layers):
        self.layers = layers
        self.desktop = layers.desktop
        self.signature = self.search = self.context = self.stack = None
        self.actions = []
        self.generation = 0
        self.stack_serial = 0
        self.pending = False
        self.overflow = {}
        self.images = {}
        self.menu_rows = None

    @property
    def apps(self):
        return self.desktop.launcher

    def keys(self):
        return self.apps._pinned_keys()

    def _folder_keys(self):
        fn = getattr(self.apps, '_folder_keys', None)
        if callable(fn):
            res = fn()
            if isinstance(res, (list, tuple)):
                return list(res)
        return []

    def _pair_keys(self):
        fn = getattr(self.apps, '_pair_keys', None)
        if callable(fn):
            res = fn()
            if isinstance(res, (list, tuple)):
                return list(res)
        return []

    def _folder_snapshot(self, key):
        fn = getattr(self.apps, '_folder_snapshot', None)
        if callable(fn):
            snap = fn(key)
            if snap is not None and hasattr(snap, 'signature'):
                return snap
        path = folder_path_from_key(key)
        return scan_folder_stack(path) if path else None

    def tile(self, key):
        scale = max(self.layers.scales.values(), default=1)
        if is_pair_key(key):
            pair = self.apps.pins.get_pair(pair_id_from_key(key))
            scheme = self.desktop.settings.appearance.effective_scheme()
            pair_sig = (
                pair['name'], pair['layout'], tuple(pair['cuts']),
                tuple((m['app'], m['cell']) for m in pair['members']),
                scheme,
            ) if pair else None
            identity = (key, scale, pair_sig)
            if identity not in self.images:
                if len(self.images) >= 128:
                    self.images.clear()
                self.images[identity] = artwork(self.apps.art(key, 52, scale))
            tile = dict(key=key, title=self.apps.title(key), image=self.images[identity], isPair=True)
            if pair is not None:
                tile['accessibleLabel'] = pair_accessible_label(pair)
            return tile
        if is_folder_key(key):
            snap = self._folder_snapshot(key)
            identity = (key, scale, snap.signature if snap else None)
            if identity not in self.images:
                if len(self.images) >= 128:
                    self.images.clear()
                self.images[identity] = artwork(self.apps.art(key, 52, scale))
            tile = dict(key=key, title=self.apps.title(key), image=self.images[identity], isFolder=True)
            if snap is not None:
                tile['accessibleLabel'] = folder_accessible_label(snap)
            return tile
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
        pair_keys = self._pair_keys()
        tp = getattr(self.desktop, 'tile_pairs', None)
        pair_sigs = tuple(
            (
                pk,
                (p := self.apps.pins.get_pair(pair_id_from_key(pk))) and p['name'],
                p and p['layout'],
                p and tuple(p['cuts']),
                p and tuple((m['app'], m['cell']) for m in p['members']),
            )
            for pk in pair_keys
        )
        folder_keys = self._folder_keys()
        folder_sigs = tuple(
            (fk, getattr(self._folder_snapshot(fk), 'signature', None)) for fk in folder_keys
        )
        animate = animations()
        status = {key: self.apps.status(key) for key in [*pins, *transient, *pair_keys, SETTINGS]}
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
        cont = _continuity_service(d)
        handoffs = cont.dock_handoff_map() if cont is not None else {}
        handoff_sig = tuple(
            (k, tuple((o['offer_id'], o['source_name'], o.get('title', '')) for o in v))
            for k, v in sorted(handoffs.items())
        )
        signature = (tuple(self.layers.sizes.items()), tuple(self.layers.scales.items()), tuple(pins),
                     tuple(transient), pair_sigs, folder_sigs, status, act_sig, handoff_sig, d.preferences.size, d.preferences.dodge,
                     appearance.effective_scheme(), appearance.effective_accent(), appearance.state['tinted'], animate)
        if self.signature == signature:
            return
        palette = appearance.effective_palette()
        scale = max(self.layers.scales.values(), default=1)
        for key in (GRID, MORE, SETTINGS):
            self.images.pop((key, scale), None)
        layouts = {}
        self.overflow.clear()
        trailing = [*transient, *pair_keys, *folder_keys]
        for output, (width, _) in self.layers.sizes.items():
            fixed, running, overflow = dock_layout(width, d.preferences.size, pins, trailing)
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
                ho_list = handoffs.get(key)
                if ho_list:
                    tile['handoffBadge'] = True
                    tile['handoffLabel'] = f'Continue from {ho_list[0]["source_name"]}'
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

    def close_stack(self):
        if self.stack is not None:
            self.stack = None
            self.layers.send('dockStack', present=False, serial=self.stack_serial)

    def open_stack(self, key, message):
        path = folder_path_from_key(key)
        if not path:
            return
        if self.stack is not None and self.stack.get('path') == path:
            self.close_stack()
            return
        self.close_menu()
        self.search = None
        self.stack_serial += 1
        self.stack = dict(
            path=path,
            output=message.get('output') or next(iter(self.layers.sizes), None),
            offset=message.get('offset', 0),
            bottom=message.get('bottom', 80),
            selected=0,
            quickLook=False,
        )
        self._send_stack(present=True)

    def refresh_stack(self, folder_path=None):
        if self.stack is None:
            return
        if folder_path and self.stack.get('path') != folder_path:
            return
        self._send_stack(present=True)

    def _send_stack(self, present=True):
        if self.stack is None:
            self.layers.send('dockStack', present=False, serial=self.stack_serial)
            return
        st = self.stack
        path = st['path']
        sort_mode = self.apps.pins.folder_sort(path) if hasattr(self.apps, 'pins') else 'recent'
        snap = scan_folder_stack(path, sort_mode=sort_mode, limit=MAX_STACK_ITEMS)
        items = [
            dict(path=e.path, name=e.name, kind=e.kind, meta=e.meta, accessible=e.accessible, isDir=e.is_dir)
            for e in snap.entries
        ]
        sel = max(0, min(int(st.get('selected', 0)), len(items) - 1)) if items else -1
        st['selected'] = sel
        ql_payload = None
        if st.get('quickLook') and 0 <= sel < len(items):
            ql_payload = build_quick_look_payload(items[sel]['path'])
        else:
            st['quickLook'] = False
        palette = self.desktop.settings.appearance.effective_palette()
        reduced = os.getenv('LUMEN_REDUCED_MOTION', '').lower() in ('yes', 'true', '1') or not animations()
        payload = dict(
            present=present,
            serial=self.stack_serial,
            output=st.get('output'),
            offset=st.get('offset', 0),
            bottom=st.get('bottom', 80),
            path=snap.path,
            title=snap.title,
            sortMode=snap.sort_mode,
            totalCount=snap.total_count,
            exists=snap.exists,
            accessibleLabel=folder_accessible_label(snap),
            items=items,
            selectedIndex=sel,
            width=POPOVER_WIDTH,
            reducedMotion=reduced,
            dark=palette['scheme'] == 'dark',
            bg=(*palette['menu_bg'], 1),
            cardBg=(*palette['card_bg'], 1),
            border=(*palette['menu_border'], 1),
            ink=(*palette['menu_fg'], 1),
            muted=(*palette['fg_secondary'], 1),
            accent=(*palette['accent_outline'], 1),
            accentFg=(*palette['accent_fg'], 1),
        )
        if ql_payload is not None:
            payload['quickLook'] = ql_payload
        self.layers.send('dockStack', **payload)

    def toggle(self, output=None):
        self.close_menu()
        self.close_stack()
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
        self.close_stack()
        self.context = dict(key=key, output=output, context=context,
                            offset=message.get('offset', 0), bottom=message.get('bottom', 80))
        self.refresh_menu(show=True)

    def refresh_menu(self, show=False):
        if not self.context:
            return
        ctx = self.context
        items = self.apps.menu_items(ctx['key'], ctx['context'], self.overflow.get(ctx['output'], ()),
                                     anchor=ctx)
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
            elif is_pair_key(key):
                self.close_stack()
                tp = getattr(self.desktop, 'tile_pairs', None)
                if tp is not None:
                    tp.activate_pair(pair_id_from_key(key), output_name=message.get('output'))
            elif is_folder_key(key):
                self.open_stack(key, message)
            elif key == MORE or self.apps.status(key)[0] > 1:
                self.menu(key, message, False)
            else:
                self.close_stack()
                self.apps.activate_app(key)
        elif kind == 'launcherTileDrag':
            self._dispatch_tile_drag(message)
        elif kind == 'launcherTileOpen':
            tp = getattr(self.desktop, 'tile_pairs', None)
            if tp is not None and key in self.apps.catalog.apps:
                self.search = None
                tp.open_app_tiled(
                    key,
                    int(message.get('layout', 0)),
                    int(message.get('cell', 0)),
                    output_name=message.get('output'),
                )
        elif kind == 'launcherPairRename':
            tp = getattr(self.desktop, 'tile_pairs', None)
            if tp is not None and message.get('action') == 'save':
                tp.rename_pair(message.get('pairId'), message.get('name', ''))
        elif kind == 'launcherContext':
            self.menu(key, message)
        elif kind == 'launcherAction' and message['generation'] == self.generation:
            i = message['index']
            if 0 <= i < len(self.actions):
                action = self.actions[i]
                self.close_menu()
                action()
        elif kind == 'launcherStack':
            self._dispatch_stack(message)
        elif kind == 'launcherDrop':
            target_path = folder_path_from_key(message.get('target', ''))
            paths = message.get('paths') or []
            if target_path and isinstance(paths, list):
                self.apps.drop_on_folder(target_path, paths, move=bool(message.get('move')))
        elif kind == 'launcherPinFolder':
            for path in (message.get('paths') or ()):
                if isinstance(path, str) and os.path.isdir(path):
                    self.apps.pin_folder(path)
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

    def _dispatch_tile_drag(self, message):
        tp = getattr(self.desktop, 'tile_pairs', None)
        if tp is None:
            return
        phase = message.get('phase')
        if phase == 'cancel':
            tp.cancel_drag()
            return
        out = message.get('output') or next(iter(self.layers.sizes), None)
        ow, oh = self.layers.sizes.get(out, (1280, 800))
        source = message.get('source', 'dock')
        dock_rect = None
        if source == 'dock':
            dock_w = float(message.get('dockWidth', 0))
            dock_h = float(message.get('dockHeight', 0))
            dx = float(message.get('dockX', 0))
            dy_from_bottom = float(message.get('dockY', 0))
            dock_left = (ow - dock_w) * 0.5
            dock_top = oh - dock_h - 8.0
            dock_rect = (dock_left, dock_top, dock_w, dock_h)
            x = dock_left + dx
            y = oh - 8.0 - dy_from_bottom
        else:
            x = float(message.get('x', -1))
            y = float(message.get('y', -1))
        key = message.get('key')
        if phase == 'move':
            if tp._drag is None and key and key in self.apps.catalog.apps:
                tp.start_drag(key, output_name=out, source=source, dock_rect=dock_rect)
            tp.update_drag(x, y, output_name=out, dock_rect=dock_rect)
        elif phase == 'drop':
            if source == 'launcher':
                self.search = None
            tp.commit_drag(x, y)

    def _dispatch_stack(self, message):
        action = message.get('action')
        if action == 'close':
            self.stack = None
            return
        if self.stack is None:
            return
        if message.get('serial') is not None and int(message['serial']) != self.stack_serial:
            return
        path = self.stack['path']
        if action == 'sort':
            mode = message.get('mode', 'recent')
            self.apps.set_folder_sort(path, mode)
            self._send_stack(present=True)
        elif action == 'select':
            self.stack['selected'] = int(message.get('index', 0))
            if self.stack.get('quickLook'):
                self._send_stack(present=True)
        elif action == 'quickLook':
            if 'open' in message:
                self.stack['quickLook'] = bool(message['open'])
            else:
                self.stack['quickLook'] = not bool(self.stack.get('quickLook'))
            if 'index' in message:
                self.stack['selected'] = int(message['index'])
            self._send_stack(present=True)
        elif action == 'openItem':
            item_path = message.get('path')
            self.close_stack()
            if item_path:
                open_item_default(self.desktop, item_path)
        elif action == 'openInFiles':
            self.close_stack()
            open_folder_in_files(self.desktop, path)
