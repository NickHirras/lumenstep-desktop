# SPDX-License-Identifier: GPL-2.0-or-later
"""Review a workflow once and match events for one foreground subscription."""
from collections import deque
import time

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
                or snapshot.get('error') or snapshot.get('redacted') or snapshot.get('locked')):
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
