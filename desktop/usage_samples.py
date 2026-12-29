# SPDX-License-Identifier: GPL-2.0-or-later
"""Made-up readings of agents' limits, for the tests that draw them. Nothing here was ever read from an agent."""
from __future__ import annotations

import time

HOUR, DAY = 3600, 86400
WINDOWS = dict(session=5 * HOUR, week=7 * DAY, month=30 * DAY, other=3 * DAY)


def limit(kind, left, resets=0, scope='', **more):
    """One limit. `left` is None when it is not known and `resets` is seconds from now, or 0."""
    row = dict(id=f'{kind}:{scope.lower()}' if scope else kind, kind=kind, scope=scope, window=WINDOWS[kind],
               resets=int(time.time() + resets) if resets else 0)
    if left is not None:
        row |= dict(left=left, state='out' if left <= 0 else 'low' if left <= 20 else 'ok')
    return row | more


def agent(name, state, *limits, id=None, checked=130, **more):
    """One agent, last read `checked` seconds ago, or never when it is 0."""
    return dict(dict(id=id or name.split()[0].lower(), name=name, state=state, plan='', source='check', note='', note_version='',
                     page='', checked=int(time.time() - checked) if checked else 0, limits=list(limits), binding='', back=0,
                     scopes_out=[], early_resets=0, early_reset_offer=False, extra=dict(on=False)), **more)


def usage(*agents, checking=False):
    return dict(version=1, checking=checking, agents=list(agents))


def samples():
    """An agent in every state a person can meet, by a name for its picture."""
    now = time.time()
    session = limit('session', 88, 3 * HOUR)
    group, other = 'Gemini Models', 'Claude and GPT models'
    return dict(
        plenty=agent('Claude Code', 'ok', session, limit('week', 62, 4 * DAY), plan='Max', binding='week'),
        single=agent('Grok', 'ok', limit('week', 71, 5 * DAY), plan='SuperGrok', binding='week'),
        low=agent('OpenAI Codex', 'low', limit('week', 12, 4 * DAY, runs_out=int(now + 2 * DAY)), id='codex', plan='Plus', binding='week',
                  early_resets=2, early_reset_offer=True),
        last=agent('OpenAI Codex', 'low', session, limit('week', 1, 4 * DAY), id='codex', plan='Plus', binding='week', early_resets=1),
        out=agent('Claude Code', 'out', limit('session', 0, 2 * HOUR), limit('week', 55, 4 * DAY), plan='Pro', binding='session',
                  back=int(now + 2 * HOUR)),
        over=agent('Claude Code', 'over', session, limit('week', 0, 4 * DAY), plan='Max', binding='week', back=int(now + 4 * DAY),
                   extra=dict(on=True, used=12.4, limit=50, currency='USD')),
        scoped=agent('Claude Code', 'ok', session, limit('week', 58, 4 * DAY), limit('week', 0, 4 * DAY, 'Opus'), plan='Max', binding='week',
                     scopes_out=['Opus'], extra=dict(on=True, used=3, limit=20, currency='USD')),
        groups=agent('Google Antigravity', 'ok', limit('week', 41, 4 * DAY, group), limit('session', 100, 0, group, fresh=True),
                     limit('week', 90, 6 * DAY, other), limit('session', 76, 2 * HOUR, other), id='antigravity', plan='Google AI Pro',
                     binding='week:gemini models'),
        requests=agent('GitHub Copilot', 'ok', limit('month', 29, 9 * DAY, used_count=212, limit_count=300), id='copilot', plan='Pro',
                       binding='month'),
        requests_over=agent('GitHub Copilot', 'over', limit('month', 0, 9 * DAY, used_count=300, limit_count=300), id='copilot', plan='Pro',
                            binding='month', back=int(now + 9 * DAY), extra=dict(on=True, used_count=17)),
        unlimited=agent('GitHub Copilot', 'ok', limit('month', None, unlimited=True), id='copilot', plan='Business'),
        fresh=agent('Grok', 'ok', limit('week', 100, fresh=True), plan='SuperGrok', binding='week'),
        reset=agent('Claude Code', 'low', limit('week', 12, -5 * HOUR), plan='Max', binding='week', checked=20 * HOUR),
        waiting=agent('Claude Code', 'unknown', plan='', note='after_next_reply', checked=0),
        unread=agent('OpenAI Codex', 'unknown', id='codex', checked=0),
        silent=agent('Field Agent', 'unreported', id='custom:field', note='not_shared', page='https://example.com/usage', checked=0),
        billed=agent('Claude Code', 'unreported', note='billed_by_use', checked=0),
        update=agent('Google Antigravity', 'error', id='antigravity', note='needs_update', note_version='1.5.22', checked=0),
        failed=agent('OpenAI Codex', 'error', session, limit('week', 47, 4 * DAY), id='codex', plan='Plus', note='no_answer', binding='week',
                     checked=3 * HOUR),
        many=agent('Field Agent', 'ok', session, limit('week', 64, 4 * DAY),
                   *(limit('week', left, 4 * DAY, f'Model {n}') for n, left in enumerate((80, 75, 90, 61, 7, 55, 99), 1)),
                   id='custom:many', binding='week'),
    )
