# SPDX-License-Identifier: GPL-2.0-or-later
"""Dynamic virtual desktops (workspaces) controller and panel model."""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket

from gi.repository import GLib

from input_devices import desktop_keys
from notification_ui import reduced_motion
from workspace_names import default_name

MAX_WORKSPACES = 8
MAX_NAME_LEN = 32
POPOVER_WIDTH = 300


def sanitize_name(raw: str | None) -> str:
    """Trim whitespace, remove control characters, and cap length."""
    if not isinstance(raw, str):
        return ''
    cleaned = ''.join(ch for ch in raw if ord(ch) >= 0x20 and ord(ch) != 0x7f).strip()
    if len(cleaned) > MAX_NAME_LEN:
        cleaned = cleaned[:MAX_NAME_LEN].rstrip()
    return cleaned


def accessible_label(workspaces: list[dict], active: int) -> str:
    """Return the HIG-required accessible label for the top-panel pill."""
    count = max(1, len(workspaces))
    idx = max(0, min(count - 1, int(active)))
    if not workspaces:
        return 'Workspaces, 1 of 1'
    name = sanitize_name(workspaces[idx].get('name')) or default_name(idx)
    if name == default_name(idx):
        return f'Workspaces, {idx + 1} of {count}'
    return f'Workspaces, {name} ({idx + 1} of {count})'


def build_popover_state(
    state: dict,
    *,
    renaming_index: int | None = None,
    focused_row: int | None = None,
    draft_name: str = '',
) -> dict:
    """Normalize workspace state for popover rendering."""
    workspaces = list(state.get('workspaces') or ())
    count = len(workspaces)
    active = max(0, min(max(0, count - 1), int(state.get('active', 0))))
    focused = active if focused_row is None else max(0, min(count, int(focused_row)))
    return {
        'active': active,
        'count': count,
        'max': int(state.get('max', MAX_WORKSPACES)),
        'canCreate': count < int(state.get('max', MAX_WORKSPACES)),
        'canRemove': count > 1,
        'renamingIndex': renaming_index if (renaming_index is not None and 0 <= renaming_index < count) else -1,
        'draftName': sanitize_name(draft_name),
        'focusedRow': focused,
        'reducedMotion': bool(state.get('reduced_motion', False)),
        'workspaces': [
            {
                'index': i,
                'number': i + 1,
                'id': int(ws.get('id', i + 1)),
                'name': sanitize_name(ws.get('name')) or default_name(i),
                'active': i == active,
                'windows': max(0, int(ws.get('windows', 0))),
                'tiled': max(0, int(ws.get('tiled', 0))),
            }
            for i, ws in enumerate(workspaces)
        ],
    }


class WorkspaceController:
    """Track compositor workspaces and update the AppKit panel and popover."""

    def __init__(self, desktop):
        self.desktop = desktop
        self.sock: socket.socket | None = None
        self.io_watch = None
        self.reconnect_source = None
        self.rx_buf = b''
        self.listeners = []

        self.workspaces: list[dict] = [
            {'index': 0, 'number': 1, 'id': 1, 'name': default_name(0), 'active': True, 'windows': 0, 'tiled': 0}
        ]
        self.active = 0
        self.active_id = 1
        self.count = 1
        self.max_count = MAX_WORKSPACES
        self.reduced_motion = False
        self.last_switch = {'from': 0, 'to': 0, 'direction': 0, 'reduced_motion': False, 'seq': 0}

        self.focused_row = 0
        self.renaming_index: int | None = None
        self.native_output: str | None = None
        self.native_anchor = 0
        self.serial = 0

        self._load_state_file()
        self._connect()

    def _runtime_dir(self) -> Path | None:
        raw = os.environ.get('XDG_RUNTIME_DIR')
        return Path(raw) if raw else None

    def _socket_path(self) -> Path | None:
        rt = self._runtime_dir()
        return rt / 'lumen-workspaces.sock' if rt else None

    def _state_path(self) -> Path | None:
        rt = self._runtime_dir()
        return rt / 'lumen-workspaces' if rt else None

    def is_reduced_motion(self) -> bool:
        if self.reduced_motion or reduced_motion():
            return True
        rt = self._runtime_dir()
        if rt and (rt / 'lumen-reduced-motion').exists():
            return True
        return False

    def _load_state_file(self) -> None:
        path = self._state_path()
        if path is None:
            return
        try:
            data = json.loads(path.read_text(encoding='utf-8'))
            if isinstance(data, dict) and data.get('type') == 'state':
                self._apply_state(data, notify=False)
        except (OSError, ValueError):
            pass

    def _connect(self) -> bool:
        self.reconnect_source = None
        path = self._socket_path()
        if path is None:
            return False
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.setblocking(False)
        try:
            s.connect(str(path))
        except OSError:
            s.close()
            self.reconnect_source = GLib.timeout_add(300, self._connect)
            return False
        self.sock = s
        self.rx_buf = b''
        self.io_watch = GLib.io_add_watch(
            s.fileno(),
            GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR,
            self._on_socket_event,
        )
        return False

    def _disconnect(self, reconnect: bool = True) -> None:
        if self.io_watch is not None:
            GLib.source_remove(self.io_watch)
            self.io_watch = None
        if self.sock is not None:
            try:
                self.sock.close()
            except OSError:
                pass
            self.sock = None
        self.rx_buf = b''
        if reconnect and self.reconnect_source is None:
            self.reconnect_source = GLib.timeout_add(600, self._connect)

    def shutdown(self) -> None:
        self.hide()
        if self.reconnect_source is not None:
            GLib.source_remove(self.reconnect_source)
            self.reconnect_source = None
        self._disconnect(reconnect=False)

    def _send(self, payload: dict) -> bool:
        if self.sock is None:
            return False
        try:
            self.sock.sendall((json.dumps(payload, separators=(',', ':')) + '\n').encode('utf-8'))
            return True
        except OSError:
            self._disconnect(reconnect=True)
            return False

    def _on_socket_event(self, _fd, condition) -> bool:
        if self.sock is None:
            return False
        if condition & (GLib.IOCondition.HUP | GLib.IOCondition.ERR):
            self._disconnect(reconnect=True)
            return False
        try:
            chunk = self.sock.recv(16384)
        except BlockingIOError:
            return True
        except OSError:
            self._disconnect(reconnect=True)
            return False
        if not chunk:
            self._disconnect(reconnect=True)
            return False
        self.rx_buf += chunk
        while b'\n' in self.rx_buf:
            raw_line, self.rx_buf = self.rx_buf.split(b'\n', 1)
            if raw_line:
                self._handle_line(raw_line)
        return True

    def _handle_line(self, raw_line: bytes) -> None:
        try:
            msg = json.loads(raw_line.decode('utf-8', 'replace'))
        except ValueError:
            return
        if not isinstance(msg, dict):
            return
        kind = msg.get('type')
        if kind == 'state':
            self._apply_state(msg)
        elif kind == 'popover':
            self._handle_popover_signal(str(msg.get('output') or ''))

    def _apply_state(self, msg: dict, *, notify: bool = True) -> None:
        items = msg.get('workspaces')
        if not isinstance(items, list) or not items:
            return
        self.workspaces = [dict(w) for w in items if isinstance(w, dict)]
        if not self.workspaces:
            return
        self.count = len(self.workspaces)
        self.active = max(0, min(self.count - 1, int(msg.get('active', 0))))
        self.active_id = int(msg.get('active_id', self.workspaces[self.active].get('id', 1)))
        self.max_count = max(1, int(msg.get('max', MAX_WORKSPACES)))
        self.reduced_motion = bool(msg.get('reduced_motion', False))
        ls = msg.get('last_switch')
        if isinstance(ls, dict):
            self.last_switch = dict(ls)


        if self.renaming_index is not None and self.renaming_index >= self.count:
            self.renaming_index = None
        if self.focused_row > self.count:
            self.focused_row = self.active

        if not notify:
            return
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
            if self.native_output is not None:
                self._send_native(present=True)
        for cb in list(self.listeners):
            cb(self.snapshot_state())

    def _handle_popover_signal(self, output_name: str) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            target = output_name or next(iter(layers.sizes), '')
            if target:
                w = layers.sizes.get(target, (1280, 800))[0]
                self.toggle_native(layers, target, max(160, w - 220))

    # --- Public commands ---

    def add_listener(self, cb) -> None:
        if cb not in self.listeners:
            self.listeners.append(cb)

    def remove_listener(self, cb) -> None:
        if cb in self.listeners:
            self.listeners.remove(cb)

    def accessible_label(self) -> str:
        return accessible_label(self.workspaces, self.active)

    def snapshot_state(self) -> dict:
        return {
            'active': self.active,
            'active_id': self.active_id,
            'count': self.count,
            'max': self.max_count,
            'reduced_motion': self.is_reduced_motion(),
            'last_switch': dict(self.last_switch),
            'workspaces': [dict(w) for w in self.workspaces],
        }

    def panel_model(self) -> dict:
        name = sanitize_name(self.workspaces[self.active].get('name')) if self.workspaces else ''
        return {
            'visible': self.count > 1,
            'active': self.active,
            'activeId': self.active_id,
            'count': self.count,
            'max': self.max_count,
            'name': name or default_name(self.active),
            'accessibleLabel': self.accessible_label(),
            'shortcuts': desktop_keys(self.desktop)['workspaces'],
            'reducedMotion': self.is_reduced_motion(),
            'switchSeq': int(self.last_switch.get('seq', 0)),
        }

    def switch(self, *, index: int | None = None, ws_id: int | None = None,
               to: str | None = None, create: bool = False) -> bool:
        if ws_id is not None:
            return self._send({'cmd': 'switch', 'id': int(ws_id)})
        if index is not None:
            return self._send({'cmd': 'switch', 'index': int(index)})
        if to:
            return self._send({'cmd': 'switch', 'to': str(to), 'create': bool(create)})
        return False

    def switch_relative(self, delta: int) -> bool:
        return self.switch(to='next' if delta > 0 else 'prev', create=False)

    def create(self, name: str | None = None, switch: bool = True) -> bool:
        payload: dict = {'cmd': 'create', 'switch': bool(switch)}
        clean = sanitize_name(name)
        if clean:
            payload['name'] = clean
        return self._send(payload)

    def rename(self, index: int, name: str) -> bool:
        clean = sanitize_name(name)
        if not clean:
            return False
        return self._send({'cmd': 'rename', 'index': int(index), 'name': clean})

    def remove(self, index: int) -> bool:
        if self.count <= 1:
            return False
        return self._send({'cmd': 'remove', 'index': int(index)})

    def move_window(self, view_id: int = 0, *, index: int | None = None,
                    to: str | None = None, follow: bool = True,
                    preserve_tile: bool = False) -> bool:
        payload: dict = {
            'cmd': 'move_window',
            'view_id': int(view_id),
            'follow': bool(follow),
            'preserve_tile': bool(preserve_tile),
        }
        if index is not None:
            payload['index'] = int(index)
        elif to:
            payload['to'] = str(to)
        return self._send(payload)

    def pin_window(self, view_id: int, omnipresent: bool) -> bool:
        return self._send({'cmd': 'pin_window', 'view_id': int(view_id), 'omnipresent': bool(omnipresent)})

    def restore_workspaces(self, names: list[str], active: int = 0) -> bool:
        cleaned = [sanitize_name(n) or default_name(i) for i, n in enumerate(names[:MAX_WORKSPACES])]
        if not cleaned:
            return False
        idx = max(0, min(len(cleaned) - 1, int(active)))
        return self._send({'cmd': 'restore_workspaces', 'names': cleaned, 'active': idx})

    def sync_appearance(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
            if self.native_output is not None:
                self._send_native(present=True)

    # --- Popover coordination ---

    def is_open(self) -> bool:
        return self.native_output is not None

    def hide(self) -> None:
        self.renaming_index = None
        if self.native_output is not None:
            layers = getattr(self.desktop, 'layers', None)
            self.native_output = None
            if layers is not None:
                layers.send('workspaceControls', present=False, serial=self.serial)
                layers.panel.redraw()

    def _close_competing(self) -> None:
        if getattr(self.desktop, 'notifications', None) and self.desktop.notifications.history:
            self.desktop.notifications.hide()
        if getattr(self.desktop, 'clock_popover', None) and self.desktop.clock_popover.is_open():
            self.desktop.clock_popover.hide()
        if getattr(self.desktop, 'privacy', None) and self.desktop.privacy.is_open():
            self.desktop.privacy.hide()

    # --- AppKit popover bridge ---

    def _send_native(self, present: bool) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is None:
            return
        if not present:
            layers.send('workspaceControls', present=False, serial=self.serial)
            return
        payload = build_popover_state(
            self.snapshot_state(),
            renaming_index=self.renaming_index,
            focused_row=self.focused_row,
        )
        layers.send(
            'workspaceControls',
            present=True,
            serial=self.serial,
            output=self.native_output,
            x=self.native_anchor,
            createShortcuts=desktop_keys(self.desktop)['workspace'],
            **payload,
        )

    def toggle_native(self, layers, output: str, anchor_x: int) -> None:
        if self.native_output == output:
            self.hide()
            return
        self._close_competing()
        qs = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True and qs.is_open():
            qs.hide()
        pc = self.desktop.settings.power_controls
        if pc.output is not None:
            pc.output = None
            layers.send('powerControls', present=False, serial=pc.serial)
        self.serial += 1
        self.native_output = output
        self.native_anchor = int(anchor_x)
        self.focused_row = self.active
        self.renaming_index = None
        self._send_native(present=True)
        layers.panel.redraw()

    def dispatch_native(self, message: dict) -> None:
        if message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            if self.native_output is not None:
                self.native_output = None
                layers = getattr(self.desktop, 'layers', None)
                if layers is not None:
                    layers.panel.redraw()
            return
        if action == 'switch':
            self.switch(index=int(message.get('index', 0)))
            self.hide()
        elif action == 'create':
            self.create(name=message.get('name'), switch=True)
        elif action == 'rename':
            self.rename(int(message.get('index', 0)), str(message.get('name') or ''))
        elif action == 'remove':
            self.remove(int(message.get('index', 0)))
