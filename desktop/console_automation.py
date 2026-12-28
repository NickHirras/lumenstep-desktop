# SPDX-License-Identifier: GPL-2.0-or-later
"""Foreground subscriptions and explicitly reviewed shell-owned schedules."""
from collections import deque
from copy import deepcopy
from datetime import datetime
import json
import os
import re
import secrets
import shlex
import time

import console_storage as storage
import console_workflows as workflows


CONDITIONS = {
    'jobs': 'a live activity starts or ends',
    'windows': 'a window opens or closes',
    'workspace': 'the active workspace changes',
    'notifications': 'the count of New or Needs attention groups rises',
}
TOPICS = tuple(CONDITIONS)
_BURST = 5
_SECONDS = 10


def prepare(args):
    """Read once. The caller reviews and runs these steps, never a later lookup."""
    if len(args) != 2 or args[0] not in TOPICS:
        raise ValueError('Choose a topic (' + ', '.join(TOPICS) + ') and a saved workflow name.')
    topic, name = args
    steps = workflows.load(name)
    for step in steps:
        # Activating an app can both create a window and switch to its workspace.
        if topic in ('windows', 'workspace') and (step[0] == 'open' or step[:2] == ['settings', 'open']):
            raise ValueError(f'Choose a workflow without app launches for {topic} to avoid a loop.')
        if topic == 'workspace' and step[0] == 'workspace':
            raise ValueError('Choose a workflow without workspace switches to avoid a loop.')
    lines = [f'Run {name} when {CONDITIONS[topic]}.',
             'Only while armed in this console. The first snapshot does nothing.',
             f'Stops if more than {_BURST} matching changes arrive in {_SECONDS} seconds.',
             *workflows.preview(steps)]
    return dict(lines=lines, name=name, topic=topic, steps=steps)


def _state(topic, snapshot):
    # Keep only stable identities or counts. Never interpolate event data into
    # actions or retain titles, activity labels, progress or countdowns.
    if topic in ('windows', 'jobs'):
        rows = snapshot.get(topic)
        if not isinstance(rows, list):
            return None
        ids = set()
        for row in rows:
            ident = row.get('id') if isinstance(row, dict) else None
            if type(ident) not in (int, str) or not ident or ident in ids:
                return None
            ids.add(ident)
        return ids
    if topic == 'workspace':
        active = snapshot.get('active')
        desks = snapshot.get('workspaces')
        if type(active) is int and isinstance(desks, list) and 1 <= active <= len(desks):
            desk = desks[active - 1]
            if isinstance(desk, dict) and type(desk.get('id')) is int:
                return desk['id']
    if topic == 'notifications':
        counts = snapshot.get('attention'), snapshot.get('new')
        if all(type(n) is int and n >= 0 for n in counts):
            return counts
    return None


class Trigger:
    """One instance per explicit arming. Discard it when the stream ends."""

    def __init__(self, plan):
        self.topic = plan['topic']
        self.previous = None
        self.recent = deque(maxlen=_BURST)
        self.stopped = False

    def feed(self, snapshot):
        if self.stopped:
            return False
        if (not isinstance(snapshot, dict) or snapshot.get('topic', self.topic) != self.topic
                or snapshot.get('error') or snapshot.get('redacted') or snapshot.get('locked')
                or snapshot.get('sharing') or snapshot.get('offline')):
            self.previous = None
            return False
        previous = self.previous
        self.previous = current = _state(self.topic, snapshot)
        if previous is None or current is None or current == previous:
            return False
        if self.topic == 'notifications' and all(n <= old for n, old in zip(current, previous)):
            return False

        # A workflow could indirectly cause more events, including through
        # another armed console. Stop the subscription instead of queueing work.
        now = time.monotonic()
        if len(self.recent) == _BURST and now - self.recent[0] < _SECONDS:
            self.stopped = True
            raise ValueError('Trigger stopped after repeated changes. Check for a loop before arming it again.')
        self.recent.append(now)
        return True


_LIMIT = 16
_CLOCK = re.compile(r'(?:[01][0-9]|2[0-3]):[0-5][0-9]')
_STATES = {'armed': 'Armed', 'running': 'Started · completion unknown', 'failed': 'Stopped after failure',
           'loop': 'Stopped after repeated events', 'blocked': 'Stopped during a privacy change',
           'disabled': 'Disabled', 'interrupted': 'Interrupted · completion unknown'}
_HISTORY = 12
_OUTCOMES = {k: _STATES[k] for k in ('failed', 'loop', 'blocked', 'interrupted')}
_OUTCOMES.update(done='Completed', skipped='Skipped · AC power unconfirmed')
_BASE = {'id', 'when', 'steps', 'day', 'state', 'completed'}
_EXTRA = {'ac', 'weekdays', 'history'}


def _directory(**options):
    return storage.private_directory(workflows.folder().parent/'schedules', 'schedule', **options)


def _names(fd):
    return storage.names(fd, workflows._NAME.fullmatch, _LIMIT, 'schedule')


def names():
    with _directory() as fd:
        return _names(fd)


def _safe(steps):
    # Check again on every load. No launches, hardware IDs, generic settings,
    # nested commands, external resources or values derived from an event.
    from console_plan_targets import resolve
    seen = set()
    if not isinstance(steps, list) or not 1 <= len(steps) <= 2:
        raise ValueError('Schedule up to one /theme and one /quiet action.')
    for step in steps:
        if (not workflows.recordable(step) or step[0] not in ('theme', 'quiet')
                or step[0] in seen):
            raise ValueError('Schedule only one /theme and one /quiet action at most.')
        resolve(step, None)
        seen.add(step[0])


def validate(when, weekdays, ac, steps):
    if type(ac) is not bool or type(weekdays) is not bool or not isinstance(when, str):
        raise ValueError('Invalid schedule condition.')
    if not _CLOCK.fullmatch(when) and (weekdays or when not in TOPICS):
        raise ValueError('Choose a local time such as 09:30 or a desktop event.')
    _safe(steps)


def _valid_history(history):
    if not isinstance(history, list) or len(history) > _HISTORY:
        return False
    for stamp, outcome, completed, steps in history:
        if (not re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}', stamp)
                or outcome not in _OUTCOMES or type(completed) is not int or not 0 <= completed <= len(steps)):
            return False
        _safe(steps)
    return True


def _load(fd, name):
    workflows.location(name)
    raw, _ = storage.read(fd, name, 'schedule', 4096)
    if raw is None:
        raise ValueError('No such schedule. Use /schedule list.')
    try:
        rule = json.loads(raw)
        if isinstance(rule, dict) and set(rule) == _BASE:
            rule.update(ac=False, weekdays=False, history=[])
        if (len(raw) <= 4096 and isinstance(rule, dict) and set(rule) == _BASE | _EXTRA
                and re.fullmatch('[a-f0-9]{32}', rule['id'])
                and (rule['day'] == '' or re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}', rule['day']))
                and rule['state'] in _STATES and type(rule['completed']) is int
                and 0 <= rule['completed'] <= len(rule['steps']) and _valid_history(rule['history'])):
            validate(rule['when'], rule['weekdays'], rule['ac'], rule['steps'])
            # Progress can change during a stop review. Every edit or change
            # of authority gets a new id, even when re-enabling the same steps.
            return rule, (rule['id'], rule['when'], rule['weekdays'], rule['ac'], rule['steps'])
    except (ValueError, TypeError, RecursionError):
        pass
    raise ValueError('Unsupported schedule. No actions were run.')


def read(name):
    with _directory() as fd:
        return _load(fd, name)


def history(rule):
    for stamp, outcome, completed, steps in reversed(rule['history']):
        yield f'{stamp} · {_OUTCOMES[outcome]} · {completed}/{len(steps)}'
        yield '  ' + ' → '.join('/' + shlex.join(step) for step in steps)
        if outcome == 'failed' and completed < len(steps):
            yield f'  Check step {completed+1} before enabling again.'
        elif outcome == 'interrupted':
            yield '  Check the desktop. A change may already have taken effect.'


def _write(fd, name, rule, *, replace=True):
    storage.publish(fd, name, json.dumps(rule).encode(), replace=replace)


def condition(rule):
    when = rule['when']
    if when in TOPICS:
        return 'When ' + CONDITIONS[when]
    return ('Weekdays' if rule['weekdays'] else 'Daily') + f' at {when} local time'


def _summary(name, rule, *, reviewing=False):
    guard = ' · AC power only' if rule['ac'] else ''
    progress = (f" · {rule['completed']} of {len(rule['steps'])} completed"
                if rule['state'] not in ('armed', 'disabled') else '')
    state = 'Review' if reviewing else _STATES[rule['state']]
    return f'{name} · {state} · {condition(rule)}{guard}{progress}'


def _check_seat():
    from console_cli import rpc
    status = rpc(['status'])
    if (not isinstance(status, dict) or status.get('sharing') is not False or os.getenv('LUMEN_MCP_SESSION_TOKEN')
            or any(status.get(k) for k in ('locked', 'offline', 'redacted', 'error', 'unavailable'))):
        raise ValueError('Use an unlocked desktop and end screen sharing before arming.')


def review(name, when, weekdays, ac, steps, *, enable, previous=None, source=None):
    """Freeze a draft. Only explicit approval can publish this exact copy."""
    workflows.location(name)
    validate(when, weekdays, ac, steps)
    old, identity = previous or (None, None)
    if old and old['state'] == 'armed':
        raise ValueError('Disable this automation before editing.')
    rule = dict(id=secrets.token_hex(16), when=when, weekdays=weekdays, ac=ac,
                steps=deepcopy(steps), day=old['day'] if old and old['when'] == when else '',
                history=old['history'] if old else [], state='armed' if enable else 'disabled', completed=0)
    lines = [_summary(name, rule, reviewing=True), *workflows.preview(rule['steps'])]
    if old and old['state'] != 'disabled':
        lines.extend([_summary(name, old), 'Check earlier changes first. A future run starts at step 1.'])
    if enable:
        lines.extend(['Run this copy in future desktop sessions, even after closing Lumen.',
                      'Skip while locked or sharing. Missed runs are never queued.',
                      'Disable in /automate or remove with /schedule stop ' + shlex.quote(name)])
    else:
        lines.append('Keep this copy disabled. No actions will run.')

    def apply():
        if enable:
            _check_seat()
        if source and workflows.snapshot(source[0])[1] != source[1]:
            raise ValueError('The workflow changed. Review it again.')
        with _directory(create=True) as fd:
            if old:
                current, key = _load(fd, name)
                if key != identity or current != old:
                    raise ValueError('The schedule changed. Review it again.')
            elif len(_names(fd)) >= _LIMIT:
                raise ValueError(f'Up to {_LIMIT} schedules. Stop one first.')
            try:
                _write(fd, name, rule, replace=bool(old))
            except FileExistsError:
                raise ValueError('This schedule already exists. Review it again.') from None
        return dict(lines=[_summary(name, rule)], actions=[('/schedule stop ' + shlex.quote(name), 'Disarm')])

    return dict(name=name, lines=lines, confirm='Arm schedule' if enable else 'Save disabled', apply=apply, actions=[])


def disable(name, previous):
    rule, identity = previous
    if rule['state'] != 'armed':
        raise ValueError('Only an enabled automation can be disabled.')
    lines = [_summary(name, rule), *workflows.preview(rule['steps']),
             'Stop future runs. Keep the steps, history and completed changes.']

    def apply():
        with _directory() as fd:
            current, key = _load(fd, name)
            if key != identity or current['state'] != 'armed':
                raise ValueError('The schedule changed. Review it again.')
            current.update(id=secrets.token_hex(16), state='disabled')
            _write(fd, name, current)

    return dict(lines=lines, apply=apply)


def schedule(args):
    """Only the interactive console invokes apply after a separate review."""
    match args:
        case [] | ['list']:
            with _directory() as fd:
                saved = _names(fd)
                lines = []
                for name in saved:
                    try:
                        lines.append(_summary(name, _load(fd, name)[0]))
                    except ValueError:
                        lines.append(f'{name} · Unavailable')
            return dict(schedules=saved, lines=lines or ['No schedules. Try /schedule daily 09:00 Focus.'],
                        actions=[('/schedule show ' + shlex.quote(n), 'Inspect schedule') for n in saved])
        case ['show' | 'stop', name]:
            with _directory() as fd:
                rule, identity = _load(fd, name)
            lines = [_summary(name, rule), *workflows.preview(rule['steps'])]
            if args[0] == 'show':
                return dict(name=name, lines=[*lines, *history(rule)], steps=rule['steps'],
                            actions=[('/schedule stop ' + shlex.quote(name), 'Disarm and remove')])

            def stop():
                with _directory() as fd:
                    if _load(fd, name)[1] != identity:
                        raise ValueError('The schedule changed. Review it again.')
                    os.unlink(name + '.json', dir_fd=fd)
                return dict(lines=[f'Stopped and removed schedule {name}.'], actions=[])

            lines.append('Disarm and remove this schedule. Keep the workflow and completed changes.')
            return dict(name=name, lines=lines, confirm='Stop schedule', apply=stop, actions=[])
        case ['daily', when, name] if _CLOCK.fullmatch(when):
            pass
        case ['on', when, name] if when in TOPICS:
            pass
        case _:
            raise ValueError('Use /schedule list, show NAME, daily HH:MM NAME, on TOPIC NAME or stop NAME.')

    steps, original = workflows.snapshot(name)
    if name in names():
        raise ValueError('Stop the existing schedule first with /schedule stop ' + shlex.quote(name))
    return review(name, when, False, False, steps, enable=True, source=(name, original))


class Scheduler:
    """Sample the shell's existing local models. No background process or RPC."""

    def __init__(self, desktop):
        self.desktop = desktop
        self.attention = False
        self.baselines = {}
        self.minute = None
        self.idle = False      # The library was read and has no schedule.

    def _blocked(self):
        d = self.desktop
        return (d.capture.locked() or d.file_manager._session_modal_blocking() or d.notifications.private())

    def _snapshot(self, topic):
        d = self.desktop
        if topic == 'workspace':
            return dict(workspaces=d.workspaces.workspaces, active=d.workspaces.active + 1)
        if topic == 'windows':
            return dict(windows=d.switcher.live_windows)
        if topic == 'jobs':
            return dict(jobs=[dict(id=item.started_seq) for item in d.activities.items()])
        attention, new = d.notifications.counts()
        return dict(attention=attention, new=new)

    def _on_ac(self):
        controls = getattr(getattr(self.desktop, 'settings', None), 'power_controls', None)
        state = getattr(controls, 'state', None)
        return isinstance(state, dict) and state.get('acOnline') is True

    def _record(self, fd, name, rule, stamp, outcome):
        entry = [stamp, outcome, rule['completed'], rule['steps']]
        rule['history'] = [*rule['history'], entry][-_HISTORY:]
        _write(fd, name, rule)
        if outcome not in ('done', 'skipped'):
            self.attention = True

    def _run(self, fd, name, rule, stamp):
        import console_services
        rule['completed'] = 0
        if rule['ac'] and not self._on_ac():
            self._record(fd, name, rule, stamp, 'skipped')
            return
        # Claim before effects. Interrupted or failed work stays disarmed.
        rule['state'] = 'running'
        _write(fd, name, rule)
        for step in rule['steps']:
            try:
                if self._blocked():
                    rule['state'] = 'blocked'
                    break
                if rule['ac'] and not self._on_ac():
                    rule['state'] = 'failed'
                    break
                console_services.handle(self.desktop, step)
                rule['completed'] += 1
            except Exception:
                rule['state'] = 'failed'
                break
        else:
            rule['state'] = 'armed'
        outcome = 'done' if rule['state'] == 'armed' else rule['state']
        self._record(fd, name, rule, stamp, outcome)

    def _notify(self):
        if self.attention and not self._blocked():
            self.attention = False
            # A failure notice must not fire a notification-count rule.
            self.baselines = {k: v for k, v in self.baselines.items() if k[-1] != 'notifications'}
            self.desktop.notifications.notify(None, 'Lumen', 0, '', 'Automation stopped',
                                              'Check run history in /automate before enabling again.',
                                              [], {'desktop-entry': 'org.lumenstep.lumen'}, -1)

    def tick(self):
        """Never block the shell waiting for a competing writer."""
        self.idle = False
        try:
            with _directory(nonblocking=True) as fd:
                saved = _names(fd)
                self.idle = not saved
                if not saved or self._blocked():
                    self.baselines.clear()
                    self.minute = None
                    return True
                now = datetime.now()
                day, minute = now.date().isoformat(), now.strftime('%H:%M')
                stamp = (day, minute)
                label = day + ' ' + minute
                current = {}
                for name in saved:
                    try:
                        rule, _ = _load(fd, name)
                    except ValueError:
                        continue
                    if rule['state'] == 'running':
                        # A previous owner left a claim without a final result.
                        rule['state'] = 'interrupted'
                        self._record(fd, name, rule, label, 'interrupted')
                    if rule['state'] != 'armed':
                        continue
                    when = rule['when']
                    key = (name, rule['id'], rule['weekdays'], rule['ac'], when)
                    if when in TOPICS:
                        trigger = current[key] = self.baselines.get(key) or Trigger(dict(topic=when))
                        try:
                            due = trigger.feed(self._snapshot(when))
                        except ValueError:
                            rule.update(state='loop', completed=0)
                            self._record(fd, name, rule, label, 'loop')
                            continue
                    else:
                        # First sample after login, lock or arming is a baseline.
                        current[key] = None
                        due = (key in self.baselines and minute == when and self.minute != stamp
                               and day > rule['day'] and (not rule['weekdays'] or now.weekday() < 5))
                        if due:
                            rule['day'] = day
                    if due:
                        self._run(fd, name, rule, label)
                self.baselines = current
                self.minute = stamp
            self._notify()
        except Exception:
            # A missing model, denied file or busy library gives no authority.
            self.baselines.clear()
            self.minute = None
        return True
