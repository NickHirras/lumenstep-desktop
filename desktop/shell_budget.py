#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""What the shell may cost, and whether a run of `desktop/profile-shell session` kept to it.

    python3 desktop/shell_budget.py build/shell-budget/session.json

The limits sit a little above what docs/shell-performance.md records. Lower one when the shell gets cheaper. Raise one
only together with what the cost buys, in that document.
"""
import json
import sys

# phase: (private memory in MB, wakeups in a second, percent of one core, programs started in a second)
AT_REST = {
    'quiet': (43, 8, .5, 0),
    'programs starting': (43, 14, .8, 0),
    'microphone in use': (44, 12, .8, 0),
    'quiet after use': (63, 12, .5, 0),
}
# The longest that the desktop stood still, in milliseconds, while something was opened for the first time.
FIRST_USE = 120
# All processes of the session together, in MB, each page counted once.
SESSION, SESSION_AFTER = 222, 275


def over(report):
    """Each limit that a run went past, in words."""
    found = [f'{name} failed {count} times' for name, count in report['failures'].items()]
    phases = {phase['phase']: phase for phase in report['phases']}
    for name, limits in AT_REST.items():
        phase = phases.get(name)
        if phase is None:
            found.append(f'{name}: was not measured')
            continue
        cost = (phase['memory']['private_kib'] / 1024, phase['shell']['wakes'], phase['shell']['cpu'],
                sum(phase['commands'].values()))
        for value, limit, unit in zip(cost, limits, ('MB private', 'wakeups/s', '% of a core', 'programs started/s')):
            if value > limit:
                found.append(f'{name}: {value:.2f} {unit}, more than {limit}')
    if report['services']:
        found.append('Made with nobody asking: ' + ', '.join(report['services']))
    for name, stall in report['stalls'].items():
        if stall['worst_ms'] > FIRST_USE:
            found.append(f"{name}: stood still for {stall['worst_ms']:.0f} ms, more than {FIRST_USE}")
    for key, limit in (('session', SESSION), ('session_after', SESSION_AFTER)):
        total = sum(process['pss_kib'] for process in report[key].values()) / 1024
        if total > limit:
            found.append(f'{key}: {total:.0f} MB in all processes, more than {limit}')
    return found


if __name__ == '__main__':
    with open(sys.argv[1]) as file:
        problems = over(json.load(file))
    print('\n'.join(problems) or 'The shell kept to its budget.')
    sys.exit(bool(problems))
