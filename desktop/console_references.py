# SPDX-License-Identifier: GPL-2.0-or-later
"""Resolve local window and process references without searching for replacements."""
import os
import time
import weakref

import console_cli
import console_diagnose as diagnose
import console_find as find
import console_monitor as monitor
import console_plans as plans
from console_plan_view import Planner

_CHANGED = 'Window changed. Select it again in /windows or /layout.'
_ROLES = {
    'lumenshell': 'LumenShell runs the desktop panel, Dock and notifications.',
    'lumenterminal': 'Terminal hosts shells and commands. Closing it can interrupt running jobs.',
    'lumeneditor': 'Editor can hold unsaved text documents.',
    'lumenfiles': 'Files may be copying or moving documents.',
    'lumenmusic': 'Listen manages playback and the music library.',
    'lumen': 'The Lumen console can have active plans and jobs.',
}


def layout():
    data = console_cli.rpc(['windows', 'layout'])
    if find._private(data) or not data.get('revision') or not isinstance(data.get('views'), list):
        raise ValueError('Cannot verify the current windows. Check /layout.')
    return data


def window_identity(win):
    return win['identity'], win['desk'], win['app']


def window(data, target, expected):
    matches = [w for w in data['views'] if f"@{w['id']}" == target]
    if len(matches) != 1 or window_identity(matches[0]) != expected:
        raise ValueError(_CHANGED)
    return matches[0]


class WindowPlan(Planner):
    """Keep the original selection until the reviewed tile step succeeds."""
    def __init__(self, view, index, data, side, beside):
        results = view.matches
        context = weakref.ref(results)
        row = results.rows[index]
        target = row.id[-1]
        anchor = window(data, target, results.identities.get(row.id))
        expected = {target: window_identity(anchor)}
        if beside:
            matches = [w for w in data['views'] if w['desk'] == data['active'] and
                       (f"@{w['id']}" == beside if beside.startswith('@') else w['app'].casefold() == beside)]
            if not matches:
                raise ValueError('Open that window on this workspace first. Check /layout.')
            if len(matches) != 1:
                raise ValueError('Multiple windows. Use a window ID from /layout instead of the app name.')
            other = f"@{matches[0]['id']}"
            if target == other:
                raise ValueError('Choose two different windows in /layout.')
            expected[other] = window_identity(matches[0])
            side = 'right' if anchor['state'] == 'right' else 'left'
        command = ['windows', 'tile', target, side]
        if beside:
            command.extend([other, 'left' if side == 'right' else 'right'])

        def fetch(argv):
            # The planner can refresh a draft on Return. Never let a replacement
            # with the same numeric ID become the subject of the new preview.
            current_results = context()
            if (not current_results or view.matches is not current_results or time.monotonic() >= current_results.expires
                    or os.getenv('LUMEN_MCP_SESSION_TOKEN') or not view.private_desktop()):
                raise ValueError('Selection expired or hidden. Select a window again.')
            if argv[:3] == ['windows', 'layout', 'plan-tile']:
                current = layout()
                for key, identity in expected.items():
                    if window(current, key, identity)['desk'] != current['active']:
                        raise ValueError(_CHANGED)
            return console_cli.rpc(argv)

        super().__init__(fetch, plans.prepare([command], fetch), source='Selected window', private=True)
        self.context, self.selection, self.command = context, index, tuple(command)

    def tick(self, view):
        running = self.running
        super().tick(view)
        if running and self.phase == 'done' and view.matches and self.context() is view.matches:
            for i, step in enumerate(self.plan.steps):
                if step.argv == self.command and self.outcomes.get(i, ('',))[0] in ('Done', 'No change'):
                    view.matches.index = self.selection


def process_details(row, personal, safety):
    """Re-read a single process instance in the same sample or login scope."""
    if diagnose.personal_login(console_cli.rpc) != personal:
        raise ValueError('Desktop changed. Check memory use again.')
    rows = monitor.process_rows({})[0] if personal else monitor.sample_processes()
    proc = next((p for p in rows if p.identity == row.id[1] and p.name == row.label), None)
    if not proc or diagnose.personal_login(console_cli.rpc) != personal:
        raise ValueError('Process changed or exited. Check memory use again.')
    state = {'S': 'Sleeping', 'R': 'Running', 'D': 'Waiting for I/O', 'T': 'Stopped',
             'Z': 'Exited'}.get(proc.state, 'State unknown')
    threads = '1 thread' if proc.threads == 1 else f'{proc.threads} threads'
    lines = [f'PID {proc.identity[0]} · {state} · {threads}',
             f'{monitor.size(proc.memory)} resident memory']
    name = proc.name.casefold()
    if safety:
        if name in ('lumenshell', 'labwc', 'labwc-native', 'systemd', 'dbus-daemon', 'dbus-broker'):
            lines.append('Leave it running. This name is used by a desktop or session service. '
                         'Stopping it could interrupt your session.')
        elif proc.state == 'Z':
            lines.append('This process already exited. Its parent has yet to collect the result.')
        else:
            lines.append('Memory use alone cannot tell whether it is safe to close. '
                         'If you recognize the app, save your work, check for running tasks and use Quit in the app. '
                         'Leave unfamiliar processes running.')
    else:
        if name in _ROLES:
            lines.append(_ROLES[name])
        lines.append('Resident memory is the part currently in RAM. It can include pages shared with other processes.')
        lines.append('Ask “Is it safe to close?” for guidance.')
    return lines
