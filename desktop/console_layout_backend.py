# SPDX-License-Identifier: GPL-2.0-or-later
"""Shell side of /layout. Only live app labels and work-area geometry cross IPC."""
import hashlib
import json
import secrets

import console_scenes as scenes
import session_restore as restore
from demo_mode import private_window
from terminal_mcp import redact_terminal_scrollback
import tile_pairs as tiles


# A new shell must invalidate every outstanding action, even if IDs repeat.
_SESSION = secrets.token_bytes(16)
_RESIZE = {'wider': (1, 0), 'narrower': (-1, 0), 'taller': (0, 1), 'shorter': (0, -1)}


def _stamp(data):
    return hashlib.blake2s(json.dumps(data, sort_keys=True).encode(), key=_SESSION, digest_size=16).hexdigest()


def _label(value):
    text = redact_terminal_scrollback(value[:128])
    return ''.join(c if c.isprintable() else ' ' for c in text).strip()


def _visible(win):
    return (not any(win.get(k) for k in ('transient', 'omnipresent', 'protected', 'private'))
            and not private_window(win.get('app_id'), win.get('title') or ''))


def _frame(win):
    # placement stores the *natural* frame even while tiled or maximized.
    box = win.get('placement')
    if not restore.valid_placement(box):
        return None, None
    area = box[1:3]
    if win.get('minimized'):
        return area, None
    if win.get('fullscreen') or win.get('maximized'):
        return area, [0, 0, *area]
    if win.get('tile'):
        _, layout, cell, *cuts = win['tile']
        return area, tiles.tile_box(layout, cell, cuts, [0, 0, *area])
    return area, box[3:]


def _snapshot(desktop, windows):
    ws = desktop.workspaces
    desks = [dict(id=d['id'], number=d['number'], name=_label(d['name'])) for d in ws.workspaces]
    views, placements = [], {}
    for win in windows:
        if not _visible(win) or not scenes._valid_tile(win.get('tile')):
            continue
        if not restore.valid_workspace_index(win['workspace'], len(desks)):
            raise ValueError('Workspaces are changing. Refresh the map.')
        area, frame = _frame(win)
        # Restore also depends on a tiled window's hidden floating bounds.
        placements[win['id']] = [win.get('placement'), win.get('tile')]
        app = desktop.switcher.resolver.display_name(win['app_id'], '', win.get('instance', ''))
        state = next((k for k in ('minimized', 'fullscreen', 'maximized') if win.get(k)), None)
        if not state:
            state = scenes._describe(dict(maximized=False, tile=win.get('tile')))
        movable = scenes._eligible(win, windows)
        arrange = movable and win['workspace'] == ws.active
        positions = []
        if arrange:
            for position in ('left', 'right', 'top', 'bottom'):
                try:
                    plan = scenes._tile(desktop, windows, win, position)
                except ValueError:
                    continue
                if state != position and all(_visible(other) for other, _ in plan):
                    positions.append(position)
        views.append(dict(id=win['id'], app=_label(app) or 'Window', desk=desks[win['workspace']]['id'],
                          identity=_stamp([win['id'], win['app_id'], win.get('pid')]),
                          output=_label(win.get('output') or ''), area=area, frame=frame,
                          state=state, focused=win['focused'], movable=movable, arrange=arrange,
                          positions=positions))
    # Ignore focus and stacking changes. Bind the entire visible arrangement,
    # including destinations and the other participant of a paired placement.
    geometry = sorted((v['id'], {k: val for k, val in v.items() if k != 'focused'}) for v in views)
    return dict(desks=desks, active=ws.active_id, views=views, can_create=ws.count < ws.max_count,
                revision=_stamp([desks, ws.active_id, geometry, placements]))


def _adjust(desktop, win, direction):
    goal = scenes._layout(win)
    oid, aw, ah, x, y, w, h = goal['placement']
    # Send only a bounded step relative to the live work area. The compositor
    # applies decorations, size hints and reachable-header constraints.
    if direction == 'center':
        x, y = (aw-w)//2, (ah-h)//2
    else:
        dx, dy = _RESIZE[direction]
        w = min(aw, max(1, w + dx * max(1, aw // 10))) if dx else w
        h = min(ah, max(1, h + dy * max(1, ah // 10))) if dy else h
    bounds = [oid, aw, ah, min(x, aw-w), min(y, ah-h), w, h]
    if bounds == goal['placement']:
        raise ValueError('Already at requested bounds.')
    goal['placement'] = bounds
    plan = [(win, goal)]
    scenes._place(desktop, plan, win['workspace'])
    return dict(lines=['Placement requested'], _verify=plan)


def _plan_tile(desktop, windows, data, revision, *targets):
    """Review and apply one arrangement against the same private layout map."""
    opposite = {'left': 'right', 'right': 'left', 'top': 'bottom', 'bottom': 'top'}
    if (len(targets) not in (2, 4) or targets[1] not in opposite
            or len(targets) == 4 and targets[3] != opposite[targets[1]]):
        raise ValueError('Choose one side or two opposite sides.')
    chosen = []
    for name in targets[::2]:
        matches = [v for v in data['views'] if v['desk'] == data['active'] and
                   (f"@{v['id']}" == name if name.startswith('@') else v['app'].casefold() == name.casefold())]
        if not matches:
            raise ValueError('No matching window on this workspace. Check /layout.')
        if len(matches) > 1:
            choices = ', '.join(f"@{v['id']}" for v in matches[:4])
            raise ValueError(f'Multiple windows. Edit the step with a window ID from /layout · {choices}')
        view = matches[0]
        if not view['arrange']:
            raise ValueError('Restore the window on this workspace before arranging it.')
        chosen.append(view)
    # Free the pair together, including when swapping sides. A third tiled
    # window must never be repositioned as an unreviewed divider partner.
    ids = {v['id'] for v in chosen}
    by_id = {w['id']: w for w in windows}
    outputs = {(by_id[i].get('output'), by_id[i]['placement'][0]) for i in ids}
    if len(ids) != len(chosen) or len(outputs) != 1:
        raise ValueError('Choose two different windows on the same display.')
    others = [w for w in windows if w['id'] not in ids]
    plan, lines = [], []
    for view, side in zip(chosen, targets[1::2]):
        win = by_id[view['id']]
        placement = scenes._tile(desktop, others, win, side)
        if len(placement) != 1:
            raise ValueError('Restore the other tiled window first or include it in this arrangement.')
        plan.extend(placement)
        lines.append(f"{view['app']} @{view['id']} → {side} · {view['output'] or 'Current display'}")

    stamp = _stamp([scenes._connection(desktop), data['revision'], targets])
    if revision == 'preview':
        return dict(lines=lines, revision=stamp)
    if revision != stamp:
        raise ValueError('Layout changed. Review the arrangement again.')
    scenes._place(desktop, plan, desktop.workspaces.active)
    return dict(lines=lines, _verify=plan)


def handle(desktop, args, windows):
    if desktop.notifications.private():
        return dict(lines=['Hidden while sharing'], redacted=True)
    data = _snapshot(desktop, windows)
    if not args:
        lines = []
        for desk in data['desks']:
            lines.append(('● ' if desk['id'] == data['active'] else '  ') + f"{desk['number']}  {desk['name']}")
            for v in data['views']:
                if v['desk'] == desk['id']:
                    bounds = ' '.join(map(str, v['frame'] or ()))
                    lines.append(f"  @{v['id']}  {v['app']}  ·  {v['state']}  {v['output']}  {bounds}".rstrip())
        return dict(data, lines=lines)
    revision, *action = args
    if revision == 'plan-tile' and action:
        return _plan_tile(desktop, windows, data, *action)
    if revision != data['revision']:
        raise ValueError('Layout changed. Select again.')
    if action == ['create']:
        return scenes._workspace(desktop, ['create'])
    dest = next((d for d in data['desks'] if action and str(d['id']) == action[-1]), None)
    if len(action) == 2 and action[0] == 'switch' and dest:
        scenes._sent(desktop.workspaces.switch(ws_id=dest['id']))
        return dict(lines=['Switch requested'])
    if len(action) >= 2:
        op, wid, *values = action
        view = scenes._one([v for v in data['views'] if str(v['id']) == wid], 'window')
        if op == 'focus' and not values:
            return scenes._windows(desktop, ['focus', wid], windows)
        if op == 'move' and len(values) == 1 and dest and view['movable']:
            return scenes._windows(desktop, ['move', wid, str(dest['number'])], windows)
        if len(values) == 1 and view['arrange']:
            value = values[0]
            if op == 'tile' and value in (*view['positions'], 'maximize', 'restore'):
                return scenes._windows(desktop, action, windows)
            if op == 'adjust' and value in (*_RESIZE, 'center') and view['state'] == 'floating':
                win = next(w for w in windows if w['id'] == view['id'])
                return _adjust(desktop, win, value)
    raise ValueError('Window action unavailable.')
