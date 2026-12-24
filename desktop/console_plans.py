# SPDX-License-Identifier: GPL-2.0-or-later
"""Local desktop plans. Only a reviewed, resolved step can reach the executor."""
from collections import Counter
from dataclasses import dataclass
from datetime import datetime, time, timedelta
import re
import shlex

from console_intents import parse
from console_plan_targets import resolve

MAX_STEPS = 32
ERRORS = (ValueError, RuntimeError, OSError)


def command(argv):
    return argv[1] if argv[0] == '?' else '/' + shlex.join(argv)


def edit(text):
    """Editors accept one explicit plan command or an English replacement."""
    text = text.strip()
    if not text.startswith('/'):
        return parse(text)
    words = shlex.split(text[1:])
    if not words or words[0] == '?' or not text.isprintable():
        raise ValueError('Enter a desktop action.')
    return [words]


def instructions():
    """Both model paths propose the same restricted Lumen command language."""
    return ('Translate a desktop request into Lumen commands, one per line. '
            'Never use tools, execute commands or write shell code. '
            'Use only the requested actions and named targets. Never guess, add or omit steps.\n'
            'Choose from these forms. Quote names containing spaces. Use one change per setting.\n'
            '/open APP or /notes DOCUMENT (.md or .txt)\n'
            '/run WORKFLOW or /scene apply SCENE or /workspace switch DESK\n'
            '/windows tile APP SIDE [APP OPPOSITE_SIDE] for open windows on this desk. '
            'Use left/right or top/bottom. Do not combine with a scene or desk change.\n'
            '/theme dark|light|auto or /widgets enable|disable|peek\n'
            '/quiet on|off or /quiet DURATION (minutes or hours up to 24h, e.g. 45m) '
            'or /quiet until HH:MM (24-hour local time)\n'
            '/audio volume 0-100 or /audio mute|unmute or /audio use OUTPUT\n'
            '/bluetooth connect|disconnect DEVICE\n'
            '/power brightness 1-100 or /power awake on|off|30m|1h|2h|agents\n'
            '/power profile power-saver|balanced|performance or /power saver on|off')


def prompt(request):
    return (instructions() + f'\nPropose at most {MAX_STEPS} steps. If any part is conditional, ambiguous, '
            'unsupported or too long, ask for clarification without proposing any steps. '
            'Otherwise reply with just one block like this, one slash command per line.\n'
            '```lumen\n/theme dark\n/quiet 30m\n```\n'
            'Request: ' + request)


def decode_proposal(text):
    """Decode a whole reply or reject it. Only prepare() can resolve the steps."""
    invalid = 'Ask for just one lumen code block with one /command per line.'
    if not isinstance(text, str) or len(text) > 4096:
        raise ValueError(invalid)
    lines = text.replace('\r\n', '\n').strip(' \n').split('\n')
    if not 3 <= len(lines) <= MAX_STEPS + 2 or lines[0] != '```lumen' or lines[-1] != '```':
        raise ValueError(invalid)
    steps = []
    for row in lines[1:-1]:
        if (not row.isprintable() or not re.match(r'/[a-z][a-z0-9-]*(?: |$)', row)
                or re.search(r'[|;$`<>]|&&', row)):
            raise ValueError(invalid)
        try:
            steps.extend(edit(row))
        except ValueError:
            raise ValueError(invalid) from None
    return steps


def suggestion(state):
    """Import only one complete, explicitly marked proposal from the latest reply."""
    messages = state['messages']
    last = messages[-1] if messages else {}
    text = last.get('text')
    if (state['running'] or state['mode'] != 'safe' or last.get('role') != 'assistant'
            or last.get('failed') or last.get('copied') or not isinstance(text, str)
            or last.get('chars') != len(text)):
        raise ValueError('Choose a complete reply in an idle Safe Mode conversation.')
    return decode_proposal(text)


@dataclass(frozen=True)
class Step:
    argv: tuple
    lines: tuple
    revision: str = ''
    reversible: bool = False
    error: str = ''

    @property
    def label(self):
        return command(self.argv)


@dataclass(frozen=True)
class Plan:
    steps: tuple
    mask: str

    @property
    def ready(self):
        return bool(self.steps) and not any(step.error for step in self.steps)

    def report(self):
        lines = ['Desktop plan · preview only']
        rows = []
        for i, s in enumerate(self.steps, 1):
            lines.append(f'{i:2}  {s.label}')
            lines.extend('    ' + line for line in s.lines)
            if s.error:
                lines.append('    Needs editing · ' + s.error)
            rows.append(dict(argv=s.argv, details=s.lines, reversible=s.reversible, error=s.error or None))
        return dict(lines=lines, steps=rows, ready=self.ready, preview=True)


def _request(argv, mask, revision=None):
    if argv[0] == 'windows':
        return ['windows', 'layout', 'plan-tile', revision or 'preview', *argv[2:]]
    if argv[0] == 'scene':
        flags = ['--dry-run'] if revision is None else ['--revision', revision]
        return ['_plan_scene', argv[2], mask, *flags]
    return ['_plan', *(['preview'] if revision is None else ['apply', revision]), *argv]


def _preview(argv, mask, fetch):
    reply = fetch(_request(argv, mask))
    if reply.get('redacted'):
        raise ValueError('Hidden while sharing.')
    if not reply.get('revision'):
        raise ValueError('Update the desktop to review this step.')
    lines = list(reply['lines'])
    if argv[0] == 'scene' and mask:
        labels = {'audio': 'audio output', 'theme': 'appearance', 'quiet': 'Do Not Disturb', 'awake': 'Keep Awake'}
        lines.append('Set separately · ' + ', '.join(labels[k] for k in mask.split(',')))
    return Step(tuple(argv), tuple(lines), reply['revision'],
                reply.get('reversible', bool(reply.get('changes'))))


def _kind(argv):
    """Name the setting a step changes. Battery Saver also selects the power mode."""
    if argv[0] == 'power' and len(argv) == 3:
        return {'profile': 'power mode', 'saver': 'power mode'}.get(argv[1], argv[1])
    if argv[0] == 'widgets':
        return 'Quick Peek' if argv[1:] == ['peek'] else 'widgets'
    return argv[0]


def _resolve(argv, lookup):
    # A layout review needs a single shell snapshot for both windows. Never
    # route plan steps through the immediate /windows tile command.
    if argv[:2] == ['windows', 'tile'] and len(argv) in (4, 6):
        for name, side in zip(argv[2::2], argv[3::2]):
            if (not isinstance(name, str) or not name.strip() or name.startswith('-') or not name.isprintable()
                    or len(name) > 128 or side not in ('left', 'right', 'top', 'bottom')):
                raise ValueError('Choose a window and a side.')
        return [argv]
    if len(argv) == 3 and argv[:2] == ['quiet', 'until']:
        value = argv[2]
        if not isinstance(value, str) or not re.fullmatch(r'(?:[0-9]{4}-[0-9]{2}-[0-9]{2}T)?[0-9]{2}:[0-9]{2}', value):
            raise ValueError('Choose a local time such as 16:00.')
        if 'T' not in value:
            # Freeze the date on the first draft. Review, validation and apply
            # must never roll an expired timer into the following day.
            now = datetime.now()
            end = datetime.combine(now.date(), time.fromisoformat(value))
            if end <= now:
                end += timedelta(days=1)
            value = end.isoformat(timespec='minutes')
        return [['quiet', 'until', value]]
    return resolve(argv, lookup)


def prepare(commands, fetch):
    """Resolve names once. Editing operates on the expanded, visible steps."""
    if not 1 <= len(commands) <= MAX_STEPS:
        raise ValueError(f'Choose between 1 and {MAX_STEPS} steps.')
    cache = {}

    def lookup(args):
        key = tuple(args)
        if key not in cache:
            cache[key] = fetch(args)
        return cache[key]

    entries = []
    for argv in commands:
        try:
            if argv[0] == '?':
                raise ValueError('Could not match this request. Edit or remove this step.')
            expanded = _resolve(argv, lookup)
            if not expanded:
                raise ValueError('This workflow has no actions.')
            entries.extend((item, '') for item in expanded)
        except ERRORS as exc:
            entries.append((argv, str(exc)))
        if len(entries) > MAX_STEPS:
            raise ValueError(f'Expanded plans can contain at most {MAX_STEPS} steps.')

    # Multiple changes to one setting cannot all be approved against the same
    # baseline. An explicit action takes precedence over a scene preference.
    counts = Counter(_kind(argv) for argv, error in entries if not error)
    mask = ','.join(sorted(counts.keys() & {'theme', 'quiet', 'audio', 'awake'}))
    steps = []
    for argv, error in entries:
        kind = _kind(argv)
        if not error and kind in ('theme', 'quiet', 'audio', 'scene', 'workspace', 'brightness',
                                  'power mode', 'awake', 'widgets', 'Quick Peek') and counts[kind] > 1:
            error = f'Keep just one {kind} step.'
        if not error and kind == 'workspace' and counts['scene']:
            error = 'A scene already targets a workspace. Choose one destination.'
        if not error and kind == 'windows' and (counts[kind] > 1 or counts['scene'] or counts['workspace']):
            error = 'Review one arrangement on the current workspace at a time.'
        if not error and kind == 'bluetooth' and sum(
                a[0] == kind and a[-1] == argv[-1] and not e for a, e in entries) > 1:
            error = 'Choose one action for this Bluetooth device.'
        if not error:
            try:
                steps.append(_preview(argv, mask, fetch))
                continue
            except ERRORS as exc:
                error = str(exc)
        steps.append(Step(tuple(argv), (), error=error))
    return Plan(tuple(steps), mask)


def validate(plan, fetch):
    """Preflight every step before the first effect, then recheck each on dispatch."""
    if not plan.ready:
        raise ValueError('Resolve the remaining steps before running.')
    for index, step in enumerate(plan.steps, 1):
        try:
            if _preview(step.argv, plan.mask, fetch) != step:
                raise ValueError('Target or effects changed. Review again.')
        except ERRORS as exc:
            raise ValueError(f'Step {index} · {exc}') from exc


@dataclass(frozen=True)
class Receipt:
    label: str
    token: str


def apply_step(plan, index, fetch):
    if not plan.ready:
        raise ValueError('Review the plan first.')
    step = plan.steps[index]
    reply = fetch(_request(step.argv, plan.mask, step.revision))
    if reply.get('redacted'):
        raise ValueError('Hidden while sharing. Check the desktop before trying again.')
    return reply


def undo(receipt, fetch):
    return fetch(['_plan', 'undo', receipt.token])
