# SPDX-License-Identifier: GPL-2.0-or-later
"""One shell-owned, directly executed Lumen console on this Wayland seat."""
import os
from pathlib import Path
import re
import secrets

from gi.repository import Gio, GLib

from demo_mode import private_window
import input_devices
from session_restore import valid_placement

APP_ID = 'LumenSummon'
# Terminal strips private session variables in installed logins. Pass only the
# opt-in marker to this one direct command, never to a normal Terminal shell.
ARGS = ['-T', 'Lumen', '-e', '/usr/bin/env', 'LUMEN_SUMMON=1', '/usr/bin/lumen']


def _identity(win):
    return win['id'], win.get('pid'), win['app_id']


def _eligible(win, desk):
    app = win.get('app_id', '')
    return (app and app != APP_ID and re.fullmatch(r'[A-Za-z0-9_.-]{1,128}', app)
            and win.get('workspace') == desk and win.get('pid', 0) > 0
            and not any(win.get(k) for k in ('transient', 'omnipresent', 'minimized', 'private', 'protected'))
            and not private_window(app, win.get('title') or ''))


def _recovered(pid):
    # A shell restart loses our Popen. A title or a client-chosen app ID
    # alone must never authorize moving, minimizing or focusing another app.
    if not pid or pid < 1:
        return False
    proc = Path('/proc') / str(pid)
    try:
        exe = (proc / 'exe').readlink()
        if exe not in (Path('/opt/LumenTerminal.app/LumenTerminal'),
                       Path('/usr/lib/lumenstep/opt/LumenTerminal.app/LumenTerminal'),
                       Path('/work/build/terminal/LumenTerminal.app/LumenTerminal')):
            return False
        with (proc / 'cmdline').open('rb') as f:
            return f.read(4096).endswith(('\0' + '\0'.join(ARGS) + '\0').encode())
    except OSError:
        return False


class Summon:
    def __init__(self, desktop, launch):
        self.desktop = desktop
        self.switcher = desktop.switcher
        self.launch = launch
        self.proc = self.view = self.previous = self.connection = None
        self.revoke_selection()
        self.height = None
        self.starting = self.busy = self.pending = False
        self.switcher.add_windows_listener(self.changed)

    def watch(self, path):
        # Consume each file once, regardless of how many Gio events touch emits.
        self.trigger = path
        # Revoke even if the marker disappears between two panel refreshes.
        directory = Gio.File.new_for_path(str(self.desktop.notifications.runtime))
        try:
            self.privacy_monitor = directory.monitor_directory(Gio.FileMonitorFlags.NONE, None)
            self.privacy_monitor.connect('changed', self._privacy_changed)
        except GLib.Error:
            self.privacy_monitor = None
        try:
            self.monitor = Gio.File.new_for_path(str(path)).monitor_file(Gio.FileMonitorFlags.NONE, None)
            self.monitor.connect('changed', self._consume)
        except GLib.Error:
            GLib.timeout_add(300, self._consume)
        self._consume()

    def _consume(self, *_):
        try:
            self.trigger.unlink()
        except FileNotFoundError:
            pass
        else:
            self.toggle()
        return True

    def _blocked(self):
        return self.desktop.capture.locked() or self.desktop.file_manager._session_modal_blocking()

    def _privacy_changed(self, monitor, file, other, event):
        if any(f and f.get_basename() in ('locked', 'sharing', 'presenting') for f in (file, other)):
            self.revoke_selection()

    def revoke_selection(self):
        self.selection_id = self.selection_review = None
        self.selection_focused = False

    def forget(self):
        self.revoke_selection()
        self.previous = None

    def menu_label(self):
        focused = any(w.get('focused') and _identity(w) == self.view for w in self.switcher.live_windows)
        label = 'Hide Lumen' if focused else 'Summon Lumen'
        inputs = self.desktop.settings.inputs
        key = inputs.values.get('summon', '') if inputs else ''
        return label if key == 'off' else label + '     ' + input_devices.SUMMON[key]

    def _prior(self, windows):
        if self.previous and self.connection is self.switcher.sock and self.connection is not None:
            for win in windows:
                if _identity(win) == self.previous and _eligible(win, self.desktop.workspaces.active):
                    return win
        return None

    def target(self):
        """Expose only a live app label and identity while this console has focus."""
        if self._blocked() or self.desktop.notifications.sharing_privacy:
            return {}
        windows = self.switcher.live_windows
        if not any(w.get('focused') and _identity(w) == self.view for w in windows):
            return {}
        prior = self._prior(windows)
        if not prior:
            return {}
        app = self.switcher.resolver.display_name(prior['app_id'], '')
        if not app or not app.isprintable() or len(app) > 128:
            return {}
        return dict(id=prior['id'], app_id=prior['app_id'], app=app)

    def changed(self, windows):
        if self.starting and any(w.get('app_id') == APP_ID for w in windows):
            self.switcher.snapshot_session(self._mapped)
        elif self.view:
            current = next((w for w in windows if w.get('id') == self.view[0]), None)
            if not current or _identity(current) != self.view or current.get('minimized') or not self._prior(windows):
                self.forget()
            elif current.get('focused'):
                self.selection_focused = True
            elif self.selection_focused:
                self.revoke_selection()
            if not current:
                self.view = None

    def toggle(self):
        if self._blocked():
            self.forget()
            return
        if self.busy or self.starting:
            self.pending = not self.pending
            return
        self.busy = True
        self.switcher.snapshot_session(self._toggle)

    def _toggle(self, windows):
        self.busy = False
        if windows is None or self._blocked():
            self.pending = False
            self.forget()
            return
        if self.connection is not self.switcher.sock:
            self.forget()
            self.connection = self.switcher.sock
        win = self._find(windows)
        if win and win.get('focused') and not win.get('minimized'):
            prior = self._prior(windows)
            self.forget()
            if self.switcher.minimize_view(win['id']) and prior:
                self.switcher.focus_view(prior['id'])
        else:
            source = next((w for w in windows if w.get('focused')), None)
            self.previous = (_identity(source) if source and _eligible(source, self.desktop.workspaces.active)
                             else None)
            if win:
                self._show(win, windows)
            else:
                try:
                    self.proc = self.launch(ARGS)
                except OSError:
                    self._failed()
                    return
                self.starting = True
                GLib.child_watch_add(self.proc.pid, self._exited, self.proc)
                GLib.timeout_add_seconds(10, self._timeout, self.proc)
                return
        self._drain()

    def _find(self, windows):
        for win in windows:
            if win.get('app_id') != APP_ID or win.get('transient'):
                continue
            if self.proc:
                if win.get('pid') == self.proc.pid:
                    return win
            elif _recovered(win.get('pid')):
                return win
        return None

    def _exited(self, pid, status, proc):
        proc.returncode = os.waitstatus_to_exitcode(status)
        if self.proc is proc:
            self.proc = None
            self.view = None
            self.forget()
            if self.starting:
                self._failed()

    def _timeout(self, proc):
        if self.proc is proc and self.starting:
            # A slow map or a lost compositor event isn't a process exit.
            # Keep ownership until child_watch fires, even on a slow machine.
            self.switcher.snapshot_session(self._mapped)
        return False

    def _failed(self):
        self.starting = self.pending = False
        self.forget()
        self.desktop.notifications.notify(None, 'Lumen', 0, '', 'Could not open Lumen',
                                          'Check that LumenStep Terminal is installed.', [],
                                          {'desktop-entry': 'org.lumenstep.lumen'}, -1)

    def _mapped(self, windows):
        if self.starting and windows is not None and (win := self._find(windows)):
            self.starting = False
            if self._blocked():
                self.forget()
                self.switcher.minimize_view(win['id'])
            else:
                self._show(win, windows)
            self._drain()

    def _drain(self):
        if self.pending:
            self.pending = False
            self.toggle()

    def _show(self, win, windows):
        wid = win['id']
        desk = self.desktop.workspaces.active
        if win.get('workspace') != desk and not win.get('omnipresent'):
            self.switcher.send_command(f'move_view_workspace {wid} {desk}')
        prior = self._prior(windows)
        box = win.get('placement')
        target = prior.get('placement') if prior else None
        if not valid_placement(target):
            target = box
        if valid_placement(box) and valid_placement(target) and not win.get('fullscreen'):
            output, aw, ah = target[:3]
            inputs = self.desktop.settings.inputs
            percent = (inputs.values if inputs else {}).get('summonHeight', input_devices.DEFAULTS['summonHeight'])
            width = min(box[5], aw)
            # A manual resize survives hiding. Apply a changed preference on
            # the next summon and adapt to a different display's work area.
            if self.view != _identity(win) or percent != self.height or box[:3] != target[:3]:
                height = max(1, ah * percent // 100)
            else:
                height = min(ah, box[6])
            self.height = percent
            x, y = (aw - width) // 2, (ah - height) // 6
            self.switcher.send_command(f'restore_view {wid} {output} {aw} {ah} {x} {y} {width} {height} 0 0 summon')
        self.view = _identity(win)
        self.revoke_selection()
        if prior and self.desktop.notifications.private() is False:
            self.selection_id = secrets.token_urlsafe(16)
        self.switcher.focus_view(wid)
