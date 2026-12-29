# SPDX-License-Identifier: GPL-2.0-or-later
"""One session decision. Never issue Quit or close a window to test readiness."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import socket
import time

from gi.repository import Gio, GLib

from preferences import RESTORE_MODES
import session_restore

VERBS = {
    'restart': ('Restart this computer?', 'Restart'),
    'shutdown': ('Shut down this computer?', 'Shut Down'),
    'logout': ('Log out of LumenStep?', 'Log Out'),
    'end': ('End this nested session?', 'End Session'),
}

MAX_TERMINAL_JOBS = 3
_TERMINAL_BUS = 'org.lumenstep.terminal'
_TERMINAL_PATH = '/org/lumenstep/terminal'
_MCP_IFACE = 'org.lumenstep.MCP'


def _short_cwd(cwd):
    text = str(cwd or '').strip()
    if not text:
        return ''
    home = str(Path.home())
    if text == home:
        return '~'
    if home and text.startswith(home + '/'):
        text = '~' + text[len(home):]
    parts = [p for p in text.split('/') if p]
    if len(parts) > 3:
        prefix = '~/' if text.startswith('~/') else '…/'
        return prefix + '…/' + '/'.join(parts[-2:])
    return text


def running_terminal_commands(windows):
    """Return (items[:3], more_count) for local Terminal panes running a
    foreground command. Never auto-starts Terminal or blocks on failure."""
    if not any(w.get('app_id') == 'LumenTerminal' and not w.get('transient') for w in windows or ()):
        return [], 0
    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        raw, = bus.call_sync(
            _TERMINAL_BUS, _TERMINAL_PATH, _MCP_IFACE, 'GetContext',
            None, None, Gio.DBusCallFlags.NO_AUTO_START, 600, None).unpack()
        data = json.loads(raw) if isinstance(raw, str) else {}
    except (GLib.Error, OSError, ValueError, TypeError):
        return [], 0
    if not isinstance(data, dict) or not data.get('ok'):
        return [], 0
    jobs = []
    for entry in data.get('sessions') or ():
        if not isinstance(entry, dict) or not entry.get('running') or entry.get('host'):
            continue
        cmd = str(entry.get('foreground_command') or '').strip()
        sid = str(entry.get('session_id') or '').strip()
        if not cmd or not sid:
            continue
        tab = entry.get('tab')
        tab_num = int(tab) if isinstance(tab, int) and not isinstance(tab, bool) and tab > 0 else 0
        cwd = _short_cwd(entry.get('cwd') or '')
        if cwd and tab_num:
            meta = f'{cwd} · Tab {tab_num}'
        elif tab_num:
            meta = f'Tab {tab_num}'
        else:
            meta = cwd
        jobs.append(dict(id=sid, command=cmd[:32], meta=meta[:64], tab=tab_num))
    return jobs[:MAX_TERMINAL_JOBS], max(0, len(jobs) - MAX_TERMINAL_JOBS)


def focus_terminal_command(session_id):
    """Reveal a specific Terminal tab/pane via org.lumenstep.terminal."""
    if not session_id:
        return False
    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        bus.call_sync(
            _TERMINAL_BUS, _TERMINAL_PATH, _MCP_IFACE, 'Perform',
            GLib.Variant('(ss)', ('focus_session', json.dumps({'session_id': str(session_id)}))),
            None, Gio.DBusCallFlags.NO_AUTO_START, 1500, None)
        return True
    except (GLib.Error, OSError, ValueError, TypeError):
        return False


def _window_pids(windows):
    pids = set()
    for w in windows or ():
        if w.get('transient'):
            continue
        pid = w.get('pid')
        if isinstance(pid, int) and not isinstance(pid, bool) and pid > 0:
            pids.add(pid)
    return pids


def has_unmanaged_windows(windows):
    """Return True if any non-transient open window with pid > 0 does not
    register org.lumenstep.Session.p<pid> on the session bus."""
    pids = _window_pids(windows)
    if not pids:
        return False
    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        names = set(bus.call_sync(
            'org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
            'ListNames', None, None, Gio.DBusCallFlags.NO_AUTO_START, 1800, None).unpack()[0])
    except (GLib.Error, OSError):
        return True
    return any(f'org.lumenstep.Session.p{pid}' not in names for pid in pids)


def blocked_window(windows, revisions=None):
    """Only consult registered participants on the private session bus.
    A foreign app is never asked to close or assumed to have saved."""
    pids = {}
    for w in windows:
        if w.get('unresponsive'):
            return w, {}
        pid = w.get('pid', 0)
        if pid > 0:
            pids.setdefault(pid, w)
    checked = {}
    if not pids:
        return None, checked
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    def call(service, path, interface, method, params=None):
        return bus.call_sync(service, path, interface, method, params, None,
                             Gio.DBusCallFlags.NO_AUTO_START, 1800, None).unpack()
    def daemon(method, params=None):
        return call('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', method, params)[0]
    names = set(daemon('ListNames'))
    for pid, window in pids.items():
        name = f'org.lumenstep.Session.p{pid}'
        if name not in names:
            if revisions and pid in revisions:
                return window, {}
            continue
        try:
            owner = daemon('GetNameOwner', GLib.Variant('(s)', (name,)))
            if daemon('GetConnectionUnixProcessID', GLib.Variant('(s)', (owner,))) != pid:
                return window, {}
            ok, revision = call(owner, '/org/lumenstep/Session', 'org.lumenstep.Session',
                                'Prepare' if revisions is None else 'Validate')
            checked[pid] = (owner, revision)
            if not ok or (revisions is not None and revisions.get(pid) != checked[pid]):
                return window, {}
        except GLib.Error:
            return window, {}
    return None, checked


class SessionExit:
    def __init__(self, desktop, personal, seat, installed):
        self.desktop = desktop
        self.personal = personal
        self.logout_action = 'logout' if seat else 'end'
        self.installed = installed and personal and seat
        self.pending = None
        self.review = None
        self.terminal_jobs = ()
        self.terminal_jobs_more = 0
        self.capabilities = {}
        self.pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix='session-review')
        self.serial = int.from_bytes(os.urandom(8))
        self.next_check = 0
        self.channel = None
        fd = os.environ.pop('LUMEN_POWER_FD', None)
        if self.installed and fd:
            self.channel = socket.socket(fileno=int(fd))
            self.channel.set_inheritable(False)
            self.refresh()

    def later(self, work, done):
        def task():
            try:
                result = work()
            except (OSError, GLib.Error, TypeError, ValueError, RecursionError) as error:
                print('Session review:', error)
                result = None
            GLib.idle_add(done, result)
        self.pool.submit(task)

    def power(self, action, revision=None):
        if not self.channel:
            return dict(error='Seat service unavailable')
        self.serial += 1
        request = dict(action=action, serial=self.serial)
        if revision is not None:
            request['confirm'] = revision
        self.channel.send(json.dumps(request).encode())
        deadline = time.monotonic() + (150 if revision is not None else 12)
        while True:
            self.channel.settimeout(max(.01, deadline - time.monotonic()))
            reply = json.loads(self.channel.recv(1024))
            if reply['serial'] == self.serial:
                return reply

    def refresh(self):
        if not self.channel or self.pending or time.monotonic() < self.next_check:
            return
        if not getattr(self, 'checking', False):
            self.checking = True
            def updated(values):
                self.capabilities = values or {}
                self.next_check = time.monotonic() + 10
                self.checking = False
            self.later(lambda: {a: self.power(a) for a in ('suspend','restart','shutdown')}, updated)

    def choice(self, action, label):
        reason = self.capabilities.get(action, {}).get('error')
        if not self.channel:
            reason = 'Seat service unavailable'
        if reason:
            return f'{label} — {reason}', None
        return label, lambda: self.request(action)

    def request(self, action):
        if self.pending:
            return
        if action != self.logout_action and (not self.installed or action not in ('restart','shutdown','suspend')):
            return
        self.pending = action
        self.review = None
        if action == self.logout_action:
            self.ask({})
        else:
            self.later(lambda: self.power(action), self.ask)

    def ask(self, status):
        if status is None or 'error' in status:
            return self.error((status or {}).get('error', 'Could not check power availability.'))
        self.status = status
        if self.pending == 'suspend':
            return self.dispatch_power()
        windows = list(self.desktop.switcher.live_windows)
        self.known = {w.get('id') for w in windows}
        self.terminal_jobs = ()
        self.terminal_jobs_more = 0
        want_terminal = (
            bool(getattr(getattr(self.desktop, 'preferences', None), 'terminal_exit_warning', True))
            and any(w.get('app_id') == 'LumenTerminal' and not w.get('transient') for w in windows)
        )
        if not _window_pids(windows) and not want_terminal:
            return self._present_ask(status, False)
        action = self.pending
        def probe():
            unmanaged = has_unmanaged_windows(windows) if _window_pids(windows) else False
            jobs, more = running_terminal_commands(windows) if want_terminal else ([], 0)
            return unmanaged, jobs, more
        def finish(result):
            if self.pending != action or self.status is not status:
                return
            if result is None:
                unmanaged, jobs, more = bool(_window_pids(windows)), [], 0
            else:
                unmanaged, jobs, more = result
            self._present_ask(status, bool(unmanaged), jobs, more)
        self.later(probe, finish)

    def _present_ask(self, status, unmanaged, terminal_jobs=(), terminal_jobs_more=0):
        workspace = getattr(self.desktop, 'workspace', None)
        if workspace is not None:
            workspace.set_prompt_visible(False)
        self.terminal_jobs = tuple(terminal_jobs or ())
        self.terminal_jobs_more = max(0, int(terminal_jobs_more or 0))
        title, verb = VERBS[self.pending]
        if unmanaged:
            if status.get('shared'):
                body = 'Other people are signed in. They will be signed out too, and lose what they have not saved. Save your own work first.'
            else:
                body = 'Open apps will close. LumenStep’s own apps keep unsaved drafts. Save your work in the others first.'
        elif status.get('shared'):
            body = 'Other people are signed in. They will be signed out too, and lose what they have not saved.'
        elif self.personal and self.desktop.preferences.startup in RESTORE_MODES:
            body = 'Open apps will close. Your windows and unsaved drafts will be ready when you return.'
        else:
            body = 'Open apps will close. LumenStep’s own apps keep unsaved drafts.'
        if getattr(getattr(self.desktop, 'capture', None), 'state', None) in ('recording', 'paused'):
            body += ' The screen recording will stop and be saved.'
        if self.terminal_jobs:
            self.dialog(title, body, verb,
                        terminal_jobs=self.terminal_jobs,
                        terminal_jobs_more=self.terminal_jobs_more)
        else:
            self.dialog(title, body, verb)

    def dialog(self, title, body, primary, *, terminal_jobs=(), terminal_jobs_more=0):
        if terminal_jobs:
            self.desktop.layers.dialogs.offer_logout(
                title, body, primary,
                terminal_jobs=terminal_jobs,
                terminal_jobs_more=terminal_jobs_more,
            )
        else:
            self.desktop.layers.dialogs.offer_logout(title, body, primary)

    def show_terminal_job(self, index):
        jobs = self.terminal_jobs
        self.pending = None
        self.review = None
        self.terminal_jobs = ()
        self.terminal_jobs_more = 0
        workspace = getattr(self.desktop, 'workspace', None)
        if workspace is not None:
            workspace.set_prompt_visible(True)
        if not isinstance(index, int) or index < 0 or index >= len(jobs):
            return
        job = jobs[index]
        for w in getattr(self.desktop.switcher, 'live_windows', ()) or ():
            if w.get('app_id') == 'LumenTerminal' and not w.get('transient') and w.get('id') is not None:
                self.desktop.switcher.focus_view(w['id'])
                break
        self.later(lambda: focus_terminal_command(job['id']), lambda _r: None)

    def answer(self, accepted):
        self.terminal_jobs = ()
        self.terminal_jobs_more = 0
        if not accepted or not self.pending:
            self.pending = None
            self.review = None
            workspace = getattr(self.desktop, 'workspace', None)
            if workspace is not None:
                workspace.set_prompt_visible(True)
        elif self.review:
            target, self.review = self.review, None
            self.pending = None
            self.desktop.switcher.focus_view(target['id'])
        elif not self.personal:
            self.desktop.end_session()
        else:
            self.desktop.switcher.snapshot_session(self.prepare)

    def prepare(self, windows):
        if windows is None:
            return self.error('Could not check open windows. Your session is still open.')
        if any(w.get('id') not in self.known for w in windows):
            return self.ask(self.status)
        self.later(lambda: blocked_window(windows), self.prepared)

    def prepared(self, result, final=None):
        if result is None:
            return self.error('Could not check app readiness. Your session is still open.')
        if result[0]:
            self.review = result[0]
            ident = self.review.get('app_id')
            name = self.desktop.switcher.resolver.display_name(ident)[:48] if ident else 'An app'
            self.dialog('Review before continuing', f'{name} is still working or needs attention. '
                        'Review it and try again. No windows have been closed.', 'Review')
            return
        if final is None:
            self.revisions = result[1]
            self.desktop.switcher.snapshot_session(self.validate)
        else:
            self.commit(final)

    def validate(self, windows):
        if windows is None:
            return self.error('Could not recheck open windows. Please try again.')
        if any(w.get('id') not in self.known for w in windows):
            return self.ask(self.status)
        self.later(lambda: blocked_window(windows, self.revisions),
                   lambda result: self.prepared(result, windows))

    def commit(self, windows):
        if windows is None:
            return self.error('Could not capture the workspace. Please try again.')
        if any(w.get('id') not in self.known or w.get('unresponsive') for w in self.desktop.switcher.live_windows):
            return self.ask(self.status)
        workspace = self.desktop.workspace
        try:
            if self.desktop.preferences.startup in RESTORE_MODES:
                workspace.stop_checkpoints()
                snap = workspace.snapshot(windows)
                pending_prompt = isinstance(getattr(workspace, 'prompt_state', None), dict)
                close_prompt = getattr(workspace, 'close_prompt', None)
                if callable(close_prompt):
                    close_prompt(discard_saved=False)
                if not (pending_prompt and not snap['windows']):
                    session_restore.save(snap, workspace.path)
            else:
                workspace.forget()
        except (OSError, ValueError, TypeError, RecursionError) as error:
            if self.desktop.preferences.startup in RESTORE_MODES:
                workspace.start_checkpoints()
            # Retry repeats preparation and validation, including any edits
            # made while the disk was unavailable. Never retry a power call.
            self.dialog('Could not update your workspace',
                        f'Your session is still open. {error}', 'Retry')
            return
        if self.pending == self.logout_action:
            self.desktop.end_session()
        else:
            self.dispatch_power()

    def dispatch_power(self):
        capture = getattr(self.desktop, 'capture', None)
        if self.pending != 'suspend' and getattr(capture, 'state', None) in ('recording', 'paused', 'saving'):
            capture.save_recording_then(self.ask_power)
        else:
            self.ask_power()

    def ask_power(self):
        action, revision = self.pending, self.status['revision']
        if action == 'suspend':
            manager = getattr(getattr(self.desktop, 'settings', None), 'power_manager', None)
            prepare = getattr(manager, 'prepare_suspend', None)
            if callable(prepare):
                prepare()
        def finished(result):
            if not result or not result.get('accepted'):
                self.error((result or {}).get('error', 'No response from the seat service. Check before retrying.'))
            else:
                # Only logind ends the session. No logout fallback.
                self.pending = None
                if self.personal and self.desktop.preferences.startup in RESTORE_MODES:
                    self.desktop.workspace.start_checkpoints()
        self.later(lambda: self.power(action, revision), finished)

    def error(self, message):
        self.pending = None
        self.terminal_jobs = ()
        self.terminal_jobs_more = 0
        workspace = getattr(self.desktop, 'workspace', None)
        if workspace is not None:
            workspace.set_prompt_visible(True)
        if (self.personal and self.desktop.preferences.startup in RESTORE_MODES
                and not isinstance(getattr(workspace, 'prompt_state', None), dict)):
            self.desktop.workspace.start_checkpoints()
        self.desktop.settings.error(message)
