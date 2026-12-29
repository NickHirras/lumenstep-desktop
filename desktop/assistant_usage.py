# SPDX-License-Identifier: GPL-2.0-or-later
"""How much of each agent's allowance is left, for Settings and Assistant.

An agent's own program is the only one asked, through an interface it has for this. No reader opens a
credential file, calls a provider's web address, sends a prompt or starts a turn:

- Codex: `account/rateLimits/read` of `codex app-server`, and `account/rateLimits/updated` during a turn.
- Claude Code: the control request `get_usage` in streaming JSON, and `rate_limit_event` during a turn.
- Google Antigravity: `agy usage --json`, from version 1.5.22 on.
- GitHub Copilot: `account.getQuota` of its headless server. GitHub calls it experimental.
- Grok: the extension method `_x.ai/billing` of `grok agent stdio`. It is undocumented, so any answer
  but the one we know counts as an agent that does not share its limits.
- Custom agents have no interface for it.

What an agent says is data. It becomes numbers, times and our own words. The names of models are the one
exception, and `_name` holds them to 24 plain characters. A reply that does not look as expected gives
"couldn't check", never a guess.

`Usage` keeps the readings and decides when to look again. It makes no timer: the broker's own look, every
30 seconds, calls `tick`, which does nothing while no window shows Assistant or the Usage tab.

Sample readings. With `LUMEN_ASSISTANT_TEST=1` no program is started and every agent has room. To see
something else, write `lumen-assistant-test.json` in the runtime folder and press **Check Again**:

    {"usage": "mixed"}                                  one of SETS, or one of SAMPLES for every agent
    {"usage": {"claude": "scope", "codex": "low"}}      one of SAMPLES for each agent
    {"usage": "low", "usage_ms": 3000}                  answer late, to see that it checks
    {"error": "It stopped.", "error_limit": {"kind": "week", "resets_in": 7200}}     a turn that hits a limit

A sample of an error keeps the reading from before it, as a real one does.
"""
from __future__ import annotations

import copy
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import re
import select
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time
import uuid

from adaptive_brightness import PAUSE_MARKERS   # what the seat puts in the runtime folder while nobody looks
import assistant_drivers as drivers
from assistant_timeline import private_folder

TIMEOUT = 10.0            # seconds an agent has to answer
MOST_BYTES = 4 << 20      # what it may say in that time
MOST_KEPT = 256 << 10     # of our own file
INTERVAL = 300            # between background reads on wall power
ON_BATTERY = 900
LONGEST = 3600            # between tries of an agent that keeps failing
SPREAD = 30               # seconds over which a background round starts its agents
OPENED = 60               # a person who opens a window gets a reading no older than this
AFTER_TURN = 60
AFTER_LIMIT = 10
AGAIN = 10                # between two presses of Check Again
LAST_SAVE = 2.0           # that the end of the session waits for the disk
LOW = 20                  # percent left

HOUR, DAY = 3600, 86400
SESSION, WEEK = 5 * HOUR, 7 * DAY

AGY_FIRST = (1, 5, 22)    # the first version whose `usage --json` is documented
PAGES = {'grok': 'https://grok.com/?_s=billing'}   # from Grok's own FAQ

_CODEX_PLANS = {
    'free': 'Free', 'go': 'Go', 'plus': 'Plus', 'pro': 'Pro', 'prolite': 'Pro Lite', 'promax': 'Pro Max',
    'team': 'Team', 'self_serve_business_prolite': 'Business', 'self_serve_business_usage_based': 'Business',
    'business': 'Business', 'enterprise_cbp_automation': 'Enterprise', 'enterprise_cbp_usage_based': 'Enterprise',
    'enterprise': 'Enterprise', 'edu': 'Edu', 'edu_plus': 'Edu Plus', 'edu_pro': 'Edu Pro',
}
_CODEX_BY_USE = ('self_serve_business_usage_based', 'enterprise_cbp_usage_based', 'hc_consumption')
_CLAUDE_PLANS = {'pro': 'Pro', 'max': 'Max', 'ultra': 'Ultra', 'team': 'Team', 'enterprise': 'Enterprise'}
_GROK_PLANS = {'supergrok': 'SuperGrok', 'supergroklite': 'SuperGrok Lite', 'supergrokheavy': 'SuperGrok Heavy',
               'xpremium': 'X Premium', 'xpremiumplus': 'X Premium+'}
# Why Codex says that a limit is reached.
_CODEX_REACHED = ('rate_limit_reached', 'workspace_owner_credits_depleted', 'workspace_member_credits_depleted',
                  'workspace_owner_usage_limit_reached', 'workspace_member_usage_limit_reached')
# The rows of `get_usage` that we know: kind, length and whether it is for one model.
_CLAUDE_ROWS = {'session': ('session', SESSION, False), 'weekly_all': ('week', WEEK, False),
                'weekly_scoped': ('week', WEEK, True)}
# The limits Claude Code names in an event: kind, scope and length.
_CLAUDE_EVENTS = {
    'five_hour': ('session', '', SESSION), 'seven_day': ('week', '', WEEK),
    'seven_day_opus': ('week', 'Opus', WEEK), 'seven_day_sonnet': ('week', 'Sonnet', WEEK),
}
_RESET_OUTCOMES = {'reset': 'reset', 'nothingToReset': 'nothing_to_reset', 'noCredit': 'none_left',
                   'alreadyRedeemed': 'already_used'}
_KINDS = ('session', 'week', 'month', 'other')


class Unread(Exception):
    """Why an agent gave no reading: needs_update, no_answer, not_understood, not_shared or after_next_reply."""

    def __init__(self, note: str, version: str = ''):
        super().__init__(note)
        self.note, self.version = note, version


class Refused(Exception):
    """An agent answered a request with an error. Its words are never shown."""

    def __init__(self, error):
        error = error if isinstance(error, dict) else {}
        self.code = error.get('code') if type(error.get('code')) is int else 0
        words = str(error.get('message') or '').casefold()
        self.unknown = self.code == -32601 or 'unknown variant' in words or 'method not found' in words
        super().__init__(self.code)


class Stopped(Exception):
    """Nothing was asked: the screen is locked or dark, the session ends, or the account is another by now."""


# ============================================================================
# What an agent said, as numbers, times and names
# ============================================================================

def _number(value, low: float = 0.0, high: float = 1e12) -> float | None:
    """A real number in a range. True, NaN and a number in quotes are none."""
    return float(value) if type(value) in (int, float) and low <= value <= high else None


def _percent(value) -> float | None:
    """A share from 0 to 100, or None where it was left out. With anything else there, the reply is not understood."""
    share = _number(value, 0, 100)
    if share is None and value is not None:
        raise Unread('not_understood')
    return share


def _count(value) -> int | None:
    return value if type(value) is int and 0 <= value < 10**9 else None


def _when(value, now: float) -> int:
    """Epoch seconds from a number or an ISO date, or 0 when it is neither or cannot be the end of a limit."""
    if isinstance(value, str) and len(value) <= 40:
        try:
            moment = datetime.fromisoformat(value)
            value = (moment if moment.tzinfo else moment.replace(tzinfo=timezone.utc)).timestamp()
        except (ValueError, OverflowError):
            return 0
    # A limit that ended long ago has not started again.
    return int(value) if _number(value) is not None and now - 32 * DAY < value < now + 400 * DAY else 0


def _name(value) -> str:
    """A model's name that is fit to show, or ''. `isprintable` is false for control and bidi characters."""
    text = value.strip() if isinstance(value, str) else ''
    fits = len(text) <= 24 and text.isprintable() and '@' not in text and any(c.isalnum() for c in text)
    return text if fits else ''


def _opaque(value) -> str:
    """An id of theirs as one of ours. It is only ever compared, and could hold anything, such as an address."""
    if not isinstance(value, str) or not value:
        return ''
    return value if value == 'codex' else hashlib.sha256(value.encode('utf-8', 'surrogatepass')).hexdigest()[:16]


def _dict(value) -> dict:
    return value if isinstance(value, dict) else {}


def _rows(value) -> list[dict]:
    return [row for row in value[:64] if isinstance(row, dict)] if isinstance(value, list) else []


def _slug(text: str) -> str:
    return re.sub(r'[^a-z0-9]+', '-', text.casefold()).strip('-') or 'model'


def _kind(seconds: float) -> str:
    if 0 < seconds <= 12 * HOUR:
        return 'session'
    if 6 * DAY <= seconds <= 8 * DAY:
        return 'week'
    return 'month' if 27 * DAY <= seconds <= 32 * DAY else 'other'


def _month_before(end: int) -> int:
    """The length of the month that ends then."""
    if not end:
        return 0
    last = datetime.fromtimestamp(end, timezone.utc)
    year, month = (last.year, last.month - 1) if last.month > 1 else (last.year - 1, 12)
    for day in range(last.day, last.day - 4, -1):
        try:
            return int(end - last.replace(year=year, month=month, day=day).timestamp())
        except ValueError:   # the 31st of a shorter month
            continue
    return 0


def make_limit(kind: str, scope: str = '', *, used: float | None = None, window: float = 0, resets: int = 0,
               at: float = 0, **more) -> dict:
    """One limit as it is kept. `used` is a percentage, and what is shown is made from it by `_shown`."""
    limit = dict(id=kind + (':' + _slug(scope) if scope else ''), kind=kind, scope=scope, window=int(window),
                 resets=int(resets), at=float(at))
    if used is not None:
        limit['used'] = max(0.0, float(used))
    limit.update({key: value for key, value in more.items() if value or type(value) is int})
    return limit


def _apart(limits: list[dict]) -> list[dict]:
    """No limit twice, and always in one order. Of two with one name, the fuller one counts."""
    kept: dict[str, dict] = {}
    for limit in limits:
        old = kept.get(limit['id'])
        if old is None or limit.get('used', -1) > old.get('used', -1):
            kept[limit['id']] = limit
    return sorted(kept.values(), key=lambda limit: (limit['scope'].casefold(), limit['window'] or math.inf))


def reading(limits: list[dict], *, plan: str = '', early_resets: int = 0, extra: dict | None = None,
            billed: bool = False) -> dict:
    return dict(limits=_apart(limits), plan=plan, early_resets=early_resets, extra=extra or {'on': False},
                billed=billed)


def _reach(limits: list[dict]) -> None:
    """The agent says that a limit is reached. That is the fullest one."""
    if limits:
        max(limits, key=lambda limit: (limit.get('used', -1), limit['window']))['reached'] = True


# --- Codex ---

def _codex_windows(bucket: dict, name: str, scope: str, now: float, old=()) -> list[dict]:
    """The windows of one bucket. Their length says what they are: the first one may be the week.

    An update may leave a length or a time out. `old` has the limits it is about.
    """
    found = []
    for slot in ('primary', 'secondary'):
        window = _dict(bucket.get(slot))
        used = _percent(window.get('usedPercent'))
        if used is None:
            continue
        source = f'{name}/{slot}'
        before = next((limit for limit in old if limit.get('source') == source), {})
        minutes = _number(window.get('windowDurationMins'), 1, 60 * 24 * 400)
        length = minutes * 60 if minutes else before.get('window', 0)
        resets = _when(window.get('resetsAt'), now) or (before.get('resets', 0) if before.get('resets', 0) > now else 0)
        limit = make_limit(_kind(length), scope, used=used, window=length, resets=resets, at=now, source=source,
                           models=[slug] if scope and (slug := _name(bucket.get('normalModelSlug'))) else None)
        if before.get('reached') and before['resets'] == limit['resets'] and used >= before.get('used', 0):
            limit['reached'] = True
        found.append(limit)
    if bucket.get('rateLimitReachedType') in _CODEX_REACHED:
        _reach(found)
    return found


def read_codex(reply: dict, now: float) -> dict:
    general = _dict(reply.get('rateLimits'))
    if not general:
        raise Unread('not_understood')
    name = _opaque(general.get('limitId')) or 'codex'
    limits = _codex_windows(general, name, '', now)
    if reply.get('ordinaryUsageAllowed') is False:
        _reach(limits)
    by_use = general.get('planType') in _CODEX_BY_USE or _dict(general.get('credits')).get('unlimited') is True
    if not limits and (own := _dict(general.get('individualLimit'))):
        # A workspace may give each person a sum for the month in place of windows.
        left, resets = _percent(own.get('remainingPercent')), _when(own.get('resetsAt'), now)
        if own.get('limit') == 'unlimited':
            limits = [make_limit('month', resets=resets, at=now, unlimited=True)]
        elif left is not None:
            limits = [make_limit('month', used=100 - left, window=_month_before(resets), resets=resets, at=now,
                                 reached=general.get('spendControlReached') is True)]
    if not limits and not by_use:
        raise Unread('not_understood')
    for key, bucket in list(_dict(reply.get('rateLimitsByLimitId')).items())[:16]:
        # The general limit is listed here again. One without a name we can show is left out.
        bucket, key = _dict(bucket), _opaque(key)
        if name not in (key, _opaque(bucket.get('limitId'))) and (scope := _name(bucket.get('limitName'))):
            limits += _codex_windows(bucket, key, scope, now)
    resets = _count(_dict(reply.get('rateLimitResetCredits')).get('availableCount')) or 0
    return reading(limits, plan=_CODEX_PLANS.get(str(general.get('planType')), ''), early_resets=min(resets, 99),
                   billed=not limits)


def _codex_update(record: dict, snapshot: dict, now: float) -> bool:
    """Merge what Codex says during a turn. It leaves out what it does not know, which clears nothing."""
    limits = record['limits']
    known = {limit['source'].rpartition('/')[0]: limit['scope'] for limit in limits if limit.get('source')}
    name = _opaque(snapshot.get('limitId')) or next((bucket for bucket, scope in known.items() if not scope), 'codex')
    scope = known.get(name, '' if name == 'codex' else _name(snapshot.get('limitName')))
    if not scope and name != 'codex' and name not in known:
        return False
    found = _codex_windows(snapshot, name, scope, now, limits)
    if found:
        gone = {limit['source'] for limit in found}
        record['limits'] = _apart(found + [limit for limit in limits if limit.get('source') not in gone])
    elif snapshot.get('rateLimitReachedType') in _CODEX_REACHED:
        _reach([limit for limit in limits if limit['scope'] == scope])
    record['plan'] = _CODEX_PLANS.get(str(snapshot.get('planType')), '') or record['plan']
    return bool(found)


# --- Claude Code ---

def _money(value, digits) -> float | None:
    amount, digits = _number(value), digits if type(digits) is int and 0 <= digits <= 4 else 2
    return None if amount is None else round(amount / 10**digits, digits)


def _claude_extra(limits: dict) -> dict:
    """Billing past the plan's limits. Its sums are in the smallest unit of the currency."""
    spend, older = _dict(limits.get('spend')), _dict(limits.get('extra_usage'))
    on = (spend.get('enabled') is True or older.get('is_enabled') is True) and older.get('spend_limit_reached') is not True
    extra: dict = {'on': on}
    if on:
        used, limit = _dict(spend.get('used')), _dict(spend.get('limit'))
        if not used:
            same = dict(exponent=older.get('decimal_places'), currency=older.get('currency'))
            used, limit = (dict(same, amount_minor=older.get(key)) for key in ('used_credits', 'monthly_limit'))
        code = used.get('currency')
        if isinstance(code, str) and re.fullmatch('[A-Z]{3}', code):   # a sum without its currency says nothing
            extra['currency'] = code
            for key, sum_ in (('used', used), ('limit', limit)):
                if (amount := _money(sum_.get('amount_minor'), sum_.get('exponent'))) is not None:
                    extra[key] = amount
    return extra


def _claude_was_free(session) -> None:
    """Refuse an answer that does not show in full that asking used no model."""
    session = _dict(session)
    used = [_number(session.get(key)) for key in ('total_cost_usd', 'total_api_duration_ms')]
    models = session.get('model_usage')
    if any(used) or isinstance(models, dict) and models:
        raise Unread('spent')   # see Usage._settle
    if used != [0, 0] or models != {}:
        raise Unread('not_understood')


def read_claude(reply: dict, now: float) -> dict:
    _claude_was_free(reply.get('session'))
    available, plan = reply.get('rate_limits_available'), reply.get('subscription_type')
    if available is False:
        if plan is None:
            return reading([], billed=True)
        raise Unread('after_next_reply')
    said = _dict(reply.get('rate_limits'))
    found = []   # kind, scope, length, percent used, and the row with the rest
    for row in _rows(said.get('limits')):
        kind, window, scoped = _CLAUDE_ROWS.get(str(row.get('kind')), ('', 0, False))
        scope = _name(_dict(_dict(row.get('scope')).get('model')).get('display_name'))
        if kind and (row.get('scope') is not None) == scoped == bool(scope):   # one for a part we cannot name is left out
            found.append((kind, scope, window, row.get('percent_precise'), row.get('percent'), row))
    if not found:   # a version from before that list
        older = [(*what, _dict(said.get(key))) for key, what in _CLAUDE_EVENTS.items()]
        older += [('week', name, WEEK, row) for row in _rows(said.get('model_scoped'))
                  if (name := _name(row.get('display_name')))]
        found = [(*what, row.get('utilization_precise'), row.get('utilization'), row) for *what, row in older]
    limits = []
    for kind, scope, window, precise, whole, row in found:
        used = _percent(precise)
        used = _percent(whole) if used is None else used
        if used is not None:
            limits.append(make_limit(kind, scope, used=used, window=window, resets=_when(row.get('resets_at'), now), at=now))
    if not limits:
        raise Unread('not_understood')
    # Where a grant of early resets shows. Nothing we may use can redeem one, so it is only told.
    grants = _count(_dict(said.get('cedar_ember')).get('available_count')) or 0
    return reading(limits, plan=_CLAUDE_PLANS.get(str(plan), ''), extra=_claude_extra(said), early_resets=min(grants, 99))


def _claude_event(record: dict, info: dict, now: float) -> bool:
    """Merge a `rate_limit_event`. It is about one limit and has a figure only sometimes."""
    what = _CLAUDE_EVENTS.get(str(info.get('rateLimitType')))
    if info.get('status') not in ('allowed', 'allowed_warning', 'rejected'):
        return False
    if info.get('isUsingOverage') is True or info.get('overageInUse') is True:
        record['extra'] = {**record['extra'], 'on': True}
    elif info.get('status') == 'rejected' and info.get('overageStatus') == 'rejected':
        record['extra'] = {'on': False}
    if what is None:
        return False
    kind, scope, window = what
    used, resets = _number(info.get('utilization'), 0, 1), _when(info.get('resetsAt'), now)   # 1 is all of it
    new = make_limit(kind, scope, used=None if used is None else used * 100, window=window, resets=resets, at=now)
    # An event says "opus" where a reading has the model's own name.
    old = next((limit for limit in record['limits'] if limit['kind'] == kind
                and (scope.casefold() in limit['scope'].casefold() if scope else not limit['scope'])), None)
    if info.get('status') == 'rejected':
        new.update(used=max(100.0, new.get('used', 0.0)), reached=True)
    elif used is None:
        if old is not None and resets and abs(old['resets'] - resets) > 60:
            record['limits'].remove(old)   # a new window, and the figure was about the one before
        return False
    if old is not None:
        new.update(id=old['id'], scope=old['scope'], resets=resets or (old['resets'] if old['resets'] > now else 0))
    record['limits'] = _apart([new] + [limit for limit in record['limits'] if limit is not old])
    return True


# --- Google Antigravity ---

def read_antigravity(reply: dict, now: float) -> dict:
    command = _dict(reply.get('command'))
    if reply.get('status') != 'SUCCESS' or command.get('name') != 'usage':
        raise Unread('not_understood')
    limits = []
    for group in _rows(_dict(command.get('data')).get('groups')):
        scope, about = _name(group.get('name')), str(group.get('description') or '')[:2000]
        # The group's name does not have its models' names in it. They serve to find the group of a chosen model.
        models = [name for part in about.partition(':')[2].split(',')[:32] if (name := _name(part))]
        for bucket in _rows(group.get('buckets')):
            kind, window = {'5h': ('session', SESSION), 'weekly': ('week', WEEK)}.get(str(bucket.get('window')), ('', 0))
            left = _number(bucket.get('remaining_fraction'), 0, 1)
            if left is None and bucket.get('remaining_fraction') is not None:
                raise Unread('not_understood')
            if scope and kind and left is not None and bucket.get('disabled') is not True:
                limits.append(make_limit(kind, scope, used=100 * (1 - left), window=window,
                                         resets=_when(bucket.get('reset_time'), now), at=now, models=models))
    if not limits:
        raise Unread('not_understood')
    return reading(limits)


# --- GitHub Copilot ---

def read_copilot(reply: dict, now: float) -> dict:
    shots = _dict(reply.get('quotaSnapshots'))
    limits, endless, by_use, extra = [], False, False, {'on': False}
    # `completions` are the suggestions of an editor, which Assistant does not use.
    for key, scope in (('premium_interactions', ''), ('chat', 'Chat')):
        if shots.get(key) is None:
            continue
        shot = _dict(shots[key])
        total, used = _count(shot.get('entitlementRequests')), _number(shot.get('usedRequests'), 0, 1e9)
        pays_on = shot.get('overageAllowedWithExhaustedQuota') is True
        if shot.get('hasQuota') is False:   # this plan has no such allowance
            by_use |= pays_on
            continue
        if shot.get('hasQuota') is not True:
            raise Unread('not_understood')
        if shot.get('isUnlimitedEntitlement') is True or shot.get('entitlementRequests') == -1:
            endless = True
            continue
        if not total:
            by_use |= pays_on
            continue
        left = _percent(shot.get('remainingPercentage'))
        if left is None and used is not None:
            left = max(0.0, 100 * (1 - used / total))
        if left is None:
            continue
        if pays_on and not limits:
            extra = {'on': True, 'used_count': _count(shot.get('overage')) or 0}
        resets = _when(shot.get('resetDate'), now)
        resets = resets if resets > now else 0
        limits.append(make_limit('month', scope if limits else '', used=100 - left, window=_month_before(resets),
                                 resets=resets, at=now, limit_count=total,
                                 used_count=None if used is None else math.ceil(used)))
    if not limits and endless:
        limits = [make_limit('month', at=now, unlimited=True)]
    if not limits and not by_use:
        raise Unread('not_understood')
    return reading(limits, extra=extra, billed=not limits)


# --- Grok ---

def read_grok(reply: dict, now: float) -> dict:
    config = _dict(reply.get('config'))
    period = _dict(config.get('currentPeriod'))
    kind = {'USAGE_PERIOD_TYPE_WEEKLY': 'week', 'USAGE_PERIOD_TYPE_MONTHLY': 'month'}.get(str(period.get('type')))
    start, end = _when(period.get('start'), now), _when(period.get('end'), now)
    used = _percent(config.get('creditUsagePercent', 0))   # it leaves a zero out
    if not kind or not end or used is None:
        raise Unread('not_understood')
    window = end - start if start and _kind(end - start) == kind else WEEK if kind == 'week' else _month_before(end)
    tier = re.sub(r'[^a-z]', '', str(reply.get('subscription_tier') or '').casefold().replace('+', 'plus'))
    return reading([make_limit(kind, used=used, window=window, resets=end, at=now)], plan=_GROK_PLANS.get(tier, ''))


# ============================================================================
# Asking an agent's program
# ============================================================================

class Children:
    """The programs that run for a question. None starts once nobody may look, and none outlives the desktop."""

    def __init__(self, may=lambda: True):
        self._may, self._lock = may, threading.Lock()
        self._all: set[_Cli] = set()
        self._closed = False

    def start(self, cli: _Cli, cmd: list[str], **how) -> None:
        with self._lock:   # so that `close` meets every program that was started
            if self._closed or not self._may():
                raise Stopped
            cli.proc = subprocess.Popen(cmd, **how)
            self._all.add(cli)

    def left(self) -> int:
        with self._lock:
            return len(self._all)

    def drop(self, cli: _Cli) -> None:
        with self._lock:
            self._all.discard(cli)

    def close(self) -> None:
        with self._lock:
            self._closed, running = True, list(self._all)
        for cli in running:
            cli.kill()


class _Cli:
    """An agent's program for one question: a deadline and a bound for all that is said, and nothing left behind."""

    def __init__(self, cmd: list[str], env: dict, cwd: str, until: float, live: Children, *, framed: bool = False):
        self.until, self.framed, self._live = until, framed, live
        self._buffer, self._total, self._next = b'', 0, 0
        self._reaping = threading.Lock()   # its number means its own group only until it is reaped
        try:
            # Its errors may name the account, so nobody keeps them.
            live.start(self, cmd, cwd=cwd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                       stderr=subprocess.DEVNULL, start_new_session=True, bufsize=0)
        except (OSError, ValueError):
            raise Unread('no_answer') from None
        self._in, self._out = self.proc.stdin.fileno(), self.proc.stdout.fileno()
        os.set_blocking(self._in, False)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def _ready(self, writing: bool = False) -> set[int]:
        """Wait until it says something, or listens. Its ends that are ready."""
        poll, left = select.poll(), self.until - time.monotonic()
        poll.register(self._out, select.POLLIN)
        if writing:
            poll.register(self._in, select.POLLOUT)
        ready = {end for end, _what in poll.poll(left * 1000)} if left > 0 else ()
        if not ready:
            raise Unread('no_answer')
        return ready

    def _read(self) -> bool:
        """Take what it said. False at its end."""
        chunk = os.read(self._out, 65536)
        self._buffer += chunk
        self._total += len(chunk)
        if self._total > MOST_BYTES:
            raise Unread('not_understood')
        return bool(chunk)

    def _more(self) -> bool:
        self._ready()
        return self._read()

    def everything(self) -> bytes:
        self.proc.stdin.close()
        while self._more():
            pass
        return self._buffer

    def send(self, message: dict) -> None:
        """Say all of it by the deadline. It is heard out meanwhile, or both could wait for each other."""
        raw = json.dumps(message, separators=(',', ':')).encode()
        raw = b'Content-Length: %d\r\n\r\n%s' % (len(raw), raw) if self.framed else raw + b'\n'
        while raw:
            ready = self._ready(writing=True)
            if self._out in ready and not self._read():
                raise Unread('no_answer')
            if self._in in ready:
                try:
                    raw = raw[os.write(self._in, raw):]
                except BlockingIOError:
                    pass
                except OSError:
                    raise Unread('no_answer') from None

    def _take(self) -> bytes | None:
        """One message, once all of it is there."""
        head, mark, rest = self._buffer.partition(b'\r\n\r\n' if self.framed else b'\n')
        if not mark:
            return None
        if not self.framed:
            self._buffer = rest
            return head
        size = re.search(rb'(?im)^content-length: *(\d{1,8})\s*$', head)
        if size is None:
            raise Unread('not_understood')
        if len(rest) < int(size[1]):
            return None
        self._buffer = rest[int(size[1]):]
        return rest[:int(size[1])]

    def hear(self) -> dict:
        """The next message. A line that is none, such as a notice of a new version, is passed over."""
        while True:
            raw = self._take()
            if raw is None:
                if not self._more():
                    raise Unread('no_answer')
                continue
            try:
                message = json.loads(raw)
            except (ValueError, RecursionError):
                continue
            if isinstance(message, dict):
                return message

    def call(self, method: str, params: dict | None = None) -> dict:
        """Ask in JSON-RPC. What it asks back is refused, if its number is one that we would give back."""
        self._next += 1
        self.send({'jsonrpc': '2.0', 'id': self._next, 'method': method, **({} if params is None else {'params': params})})
        while True:
            message = self.hear()
            if 'method' in message:
                number = message.get('id')
                if type(number) is int and abs(number) < 1 << 63 or isinstance(number, str) and 0 < len(number) <= 64:
                    self.send({'jsonrpc': '2.0', 'id': number,
                               'error': {'code': -32601, 'message': 'Not available.'}})
            elif message.get('id') == self._next:
                if 'error' in message:
                    raise Refused(message['error'])
                return _dict(message.get('result'))

    def _gone(self, seconds: float) -> bool:
        """Whether it ends in time. It stays a zombie, so its number still means its own group."""
        until = time.monotonic() + seconds
        while True:
            try:
                if os.waitid(os.P_PID, self.proc.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None:
                    return True
            except ChildProcessError:
                return True
            if time.monotonic() >= until:
                return False
            time.sleep(0.02)

    def _signal(self, number: int) -> None:
        with self._reaping:
            if self.proc.returncode is None:
                try:
                    os.killpg(self.proc.pid, number)
                except OSError:
                    pass

    def kill(self) -> None:
        """End it now, from any thread. The one that asks wakes up and closes the rest: its ends may be in use there."""
        self._signal(signal.SIGKILL)

    def close(self) -> None:
        """Let it leave by itself for a moment, then end it with all it started."""
        self.proc.stdin.close()
        for number, patience in ((signal.SIGTERM, 0.5), (signal.SIGKILL, 1.5)):
            self._gone(patience)
            self._signal(number)
        if self._gone(1.0):
            with self._reaping:
                self.proc.wait()
        self.proc.stdout.close()
        self._live.drop(self)


class _Asker:
    """How to start one agent for a question, in an empty folder of its own."""

    def __init__(self, agent: dict, home: Path, folder: str, live: Children):
        self.id, self.binary = agent['id'], agent['binary']
        self.folder, self.live, self.until = folder, live, time.monotonic() + TIMEOUT
        self.request = drivers.TurnRequest('', folder, title_only=True)   # no desktop tools
        self.env = drivers._child_env(self.request, is_agy=self.id == 'antigravity', is_copilot=self.id == 'copilot')
        self.env['HOME'] = str(home)

    def program(self) -> tuple:
        """What tells the program on disk from one that takes its place."""
        try:
            info = os.stat(self.binary)
        except OSError:
            raise Unread('no_answer') from None
        return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns

    def open(self, *args: str, framed: bool = False) -> _Cli:
        return _Cli([self.binary, *args], self.env, self.folder, self.until, self.live, framed=framed)


def _codex_server(asker: _Asker) -> _Cli:
    cli = asker.open(*drivers.build_codex_command('', asker.request)[1:])
    try:
        cli.call('initialize', {'clientInfo': {'name': 'LumenAssistant', 'version': '0.10.0'}})
        cli.send({'jsonrpc': '2.0', 'method': 'initialized'})
    except BaseException:
        cli.close()
        raise
    return cli


def _codex_limits(cli: _Cli, now: float) -> dict:
    try:
        reply = cli.call('account/rateLimits/read')
    except Refused as exc:
        if exc.unknown:
            raise Unread('needs_update') from None
        # A sign-in with a key has no limits of a plan. Only its type is looked at.
        kind = _dict(cli.call('account/read', {}).get('account')).get('type')
        if isinstance(kind, str) and kind != 'chatgpt':
            return reading([], billed=True)
        raise Unread('no_answer') from None
    return read_codex(reply, now)


def ask_codex(asker: _Asker, now: float) -> dict:
    with _codex_server(asker) as cli:
        return _codex_limits(cli, now)


def ask_claude(asker: _Asker, now: float) -> dict:
    """Ask for the limits of the plan alone.

    Claude Code starts a turn only for a message of type `user`, and this function has no way to write one: both
    lines it sends are control requests. The Agent SDK's types describe `get_usage` with `skip_behaviors` as the
    way for a usage meter. An answer that reports any cost or model time is refused in `read_claude`.
    """
    asker.env['DISABLE_AUTOUPDATER'] = '1'   # it ends again too soon for that
    with asker.open('-p', '--verbose', '--input-format', 'stream-json', '--output-format', 'stream-json',
                    '--no-session-persistence', '--setting-sources', 'project', '--strict-mcp-config', '--tools', '') as cli:
        for subtype, more in (('initialize', {}), ('get_usage', {'skip_behaviors': True})):
            cli.send({'type': 'control_request', 'request_id': subtype, 'request': {'subtype': subtype, **more}})
            while True:   # the first answer has the account in it, and is dropped here
                message = cli.hear()
                answer = _dict(message.get('response'))
                if message.get('type') == 'control_response' and answer.get('request_id') == subtype:
                    break
            if answer.get('subtype') != 'success':
                raise Unread('after_next_reply')   # a version that cannot say. It still does during a turn
        return read_claude(_dict(answer.get('response')), now)


def _version(text: str) -> tuple[int, ...]:
    match = re.search(r'(?<![\d.])(\d{1,4})\.(\d{1,4})\.(\d{1,4})', text)
    return tuple(int(part) for part in match.groups()) if match else ()


def ask_antigravity(asker: _Asker, now: float) -> dict:
    # An older one could take "usage" for a prompt. The program may have been replaced since anybody looked, so the one
    # that is there now says its version first, every time.
    program = asker.program()
    with asker.open('--version') as cli:
        said = cli.everything()[:200].decode('utf-8', 'replace')
    version = _version(said)
    if not version:
        raise Unread('not_understood' if said.strip() else 'no_answer')
    if version < AGY_FIRST:
        raise Unread('needs_update', '.'.join(map(str, AGY_FIRST)))
    if asker.program() != program:
        raise Unread('no_answer')
    with asker.open('usage', '--json') as cli:
        raw = cli.everything()
    try:
        return read_antigravity(_dict(json.loads(raw)), now)
    except (ValueError, RecursionError):
        raise Unread('not_understood' if raw.strip() else 'no_answer') from None


def ask_copilot(asker: _Asker, now: float) -> dict:
    with asker.open('--headless', '--no-auto-update', '--stdio', framed=True) as cli:
        try:
            cli.call('ping', {'message': ''})
            return read_copilot(cli.call('account.getQuota', {}), now)
        except Refused as exc:
            raise Unread('needs_update' if exc.unknown else 'no_answer') from None


def ask_grok(asker: _Asker, now: float) -> dict:
    with asker.open('agent', 'stdio') as cli:
        try:
            cli.call('initialize', {'protocolVersion': 1, 'clientCapabilities': {}})
            return read_grok(cli.call('_x.ai/billing', {}), now)
        except (Refused, Unread) as exc:
            # Nobody promised this method. An answer we do not know is no error of the person's.
            raise Unread('no_answer' if getattr(exc, 'note', '') == 'no_answer' else 'not_shared') from None


READERS = {'codex': ask_codex, 'claude': ask_claude, 'antigravity': ask_antigravity, 'copilot': ask_copilot,
           'grok': ask_grok}
RESETS = ('codex',)   # agents whose early reset can be used from here


def ask(agent: dict, home: Path, runtime_dir: Path, live: Children | None = None, clock=time.time) -> dict:
    """Read one agent now. Raises `Unread`, or `Stopped` when nothing may start."""
    now = clock()   # a figure is no newer than the question
    if drivers.test_mode_enabled():
        return sample(agent['id'], runtime_dir, now)
    with tempfile.TemporaryDirectory(prefix='usage-', dir=runtime_dir) as folder:
        try:
            return READERS[agent['id']](_Asker(agent, home, folder, live or Children()), now)
        except Refused:
            raise Unread('no_answer') from None


def redeem(agent: dict, key: str, home: Path, runtime_dir: Path, live: Children | None = None, clock=time.time,
           may=lambda: True) -> tuple[str, dict | None, bool]:
    """Use an early reset, if the account still has one to offer.

    Returns the outcome, or 'failed' when none came, a new reading if there is one, and whether the agent said how
    this request ended. Raises `Unread` when the limits could not be read before, and `Stopped` when `may`, asked
    last of all, says no. Nothing was used then.
    """
    def refused(before):
        if _offered(before, clock()):
            return None
        return 'nothing_to_reset' if before['early_resets'] else 'none_left', before, False

    if drivers.test_mode_enabled():
        if no := refused(sample(agent['id'], runtime_dir, clock())):
            return no
        if not may():
            raise Stopped
        return 'reset', sample(agent['id'], runtime_dir, clock(), after_reset=True), True
    with tempfile.TemporaryDirectory(prefix='usage-', dir=runtime_dir) as folder:
        try:
            with _codex_server(_Asker(agent, home, folder, live or Children())) as cli:
                if no := refused(_codex_limits(cli, clock())):
                    return no
                if not may():
                    raise Stopped
                outcome, fresh = 'failed', None
                cli.until = time.monotonic() + TIMEOUT
                try:
                    said = cli.call('account/rateLimitResetCredit/consume', {'idempotencyKey': key}).get('outcome')
                    outcome = _RESET_OUTCOMES.get(said if isinstance(said, str) else '', 'failed')
                except (Refused, Unread):
                    pass
                cli.until = time.monotonic() + TIMEOUT
                try:
                    fresh = _codex_limits(cli, clock())
                except (Refused, Unread):
                    pass
                return outcome, fresh, outcome != 'failed'
        except Refused:
            raise Unread('no_answer') from None


# ============================================================================
# Sample readings
# ============================================================================

def _sample_limits(now: float, session: float | None, week: float | None, *, began: float = 0.5) -> list[dict]:
    """`began` is how much of each window has passed."""
    return [make_limit(kind, used=used, window=window, resets=int(now + window * (1 - began)), at=now)
            for kind, used, window in (('session', session, SESSION), ('week', week, WEEK)) if used is not None]


def _sample_scope(now: float, scope: str, used: float, **more) -> dict:
    return make_limit('week', scope, used=used, window=WEEK, resets=int(now + 3 * DAY), at=now, **more)


def _sample_month(now: float, used: int, total: int, **more) -> dict:
    return reading([make_limit('month', used=100 * used / total, window=30 * DAY, resets=int(now + 11 * DAY), at=now,
                               used_count=used, limit_count=total)], **more)


def _fail(note: str, version: str = ''):
    def fail(_now):
        raise Unread(note, version)
    return fail


SAMPLES = {
    'room': lambda now: reading(_sample_limits(now, 31, 24), plan='Pro'),
    'low': lambda now: reading(_sample_limits(now, 44, 86, began=0.9), plan='Pro'),
    'out': lambda now: reading(_sample_limits(now, 100, 58), plan='Pro'),
    'over': lambda now: reading(_sample_limits(now, 12, 100), plan='Pro',
                                extra={'on': True, 'used': 12.4, 'limit': 50.0, 'currency': 'USD'}),
    'scope': lambda now: reading([*_sample_limits(now, 38, 45), _sample_scope(now, 'Opus', 100)], plan='Pro'),
    'pace': lambda now: reading(_sample_limits(now, 20, 62, began=0.4), plan='Pro'),
    'fresh': lambda now: reading([make_limit('session', used=0, window=SESSION, at=now),
                                  *_sample_limits(now, None, 9)], plan='Pro'),
    'reset': lambda now: reading([dict(limit, resets=int(now) - HOUR, at=now - 2 * HOUR)
                                  for limit in _sample_limits(now, None, 91)], plan='Pro'),
    'early_reset': lambda now: reading(_sample_limits(now, 52, 88), plan='Pro', early_resets=2),
    'groups': lambda now: reading([
        _sample_scope(now, 'Gemini Models', 27, models=['Gemini Neon', 'Gemini Carbon']),
        make_limit('session', 'Gemini Models', used=0, window=SESSION, at=now, models=['Gemini Neon', 'Gemini Carbon']),
        _sample_scope(now, 'Claude and GPT models', 100, models=['Claude Opus 5.5', 'Claude Sonnet 5.5'])]),
    'counted': lambda now: _sample_month(now, 212, 300),
    'counted_over': lambda now: _sample_month(now, 300, 300, extra={'on': True, 'used_count': 17}),
    'unlimited': lambda now: reading([make_limit('month', at=now, unlimited=True)]),
    'billed_by_use': lambda now: reading([], billed=True),
    'unknown': _fail('after_next_reply'), 'not_shared': _fail('not_shared'), 'no_answer': _fail('no_answer'),
    'not_understood': _fail('not_understood'), 'needs_update': _fail('needs_update', '.'.join(map(str, AGY_FIRST))),
}
_ROOM = {   # what has room looks different for these
    'antigravity': lambda now: reading([dict(limit, used=min(limit['used'], 34.0))
                                        for limit in SAMPLES['groups'](now)['limits']]),
    'copilot': lambda now: _sample_month(now, 64, 300),
    'grok': lambda now: reading(_sample_limits(now, None, 18), plan='Pro'),
}
_SAMPLE_PLANS = {'claude': 'Max', 'codex': 'Pro', 'grok': 'SuperGrok'}
SETS = {
    'mixed': dict(claude='scope', codex='early_reset', antigravity='groups', grok='pace', copilot='counted_over'),
    'errors': dict(claude='unknown', codex='no_answer', antigravity='needs_update', grok='not_shared',
                   copilot='not_understood'),
}


def sample(agent_id: str, runtime_dir: Path, now: float, *, after_reset: bool = False) -> dict:
    """The made-up reading that the test file asks for. An agent it does not name has room."""
    try:
        chosen = _dict(json.loads((Path(runtime_dir) / 'lumen-assistant-test.json').read_text(encoding='utf-8')))
    except (OSError, ValueError):
        chosen = {}
    time.sleep((_number(chosen.get('usage_ms'), 0, 10_000) or 0) / 1000)
    name = chosen.get('usage')
    name = SETS.get(name, name) if isinstance(name, str) else name
    name = name.get(agent_id) if isinstance(name, dict) else name
    if after_reset:
        return reading(_sample_limits(now, 0, 0, began=0), plan='Pro', early_resets=1)
    known = isinstance(name, str) and name in SAMPLES and name != 'room'
    made = (SAMPLES[name] if known else _ROOM.get(agent_id, SAMPLES['room']))(now)
    return dict(made, plan=_SAMPLE_PLANS.get(agent_id, '') if made['plan'] else '')


# ============================================================================
# What a person sees of a reading
# ============================================================================

def _left(limit: dict) -> int | None:
    """Whole percent left. Only a limit that is reached has none, and one that was used is never whole."""
    used = limit.get('used')
    if limit.get('reached') or used is not None and used >= 100:
        return 0
    return None if used is None else max(1, math.floor(100 - used + 1e-6))


def _runs_out(limit: dict, now: float) -> int:
    """When a limit ends at the pace so far, if that is well before it resets and the pace says anything yet."""
    window, resets, used = limit['window'], limit['resets'], limit.get('used', 0)
    begun = resets - window
    passed = limit['at'] - begun
    if not window or not resets or used < 5 or passed < window / 10:
        return 0
    end = begun + passed * 100 / used
    return int(end) if now < end < resets - window / 20 else 0


def _shown(limit: dict, now: float) -> dict:
    """One limit as the windows get it."""
    out = {key: limit[key] for key in ('id', 'kind', 'scope', 'window', 'resets')}
    out['state'] = 'ok'
    if limit.get('unlimited'):
        out['unlimited'] = True
    elif 0 < limit['resets'] <= now:
        out['reset'] = True   # the figure was about the time before
    elif (left := _left(limit)) is not None:
        out.update(left=left, state='out' if not left else 'low' if left <= LOW else 'ok')
        out.update({key: limit[key] for key in ('used_count', 'limit_count') if key in limit})
        if left == 100 and not limit['resets']:
            out['fresh'] = True
        if left and (end := _runs_out(limit, now)):
            out['runs_out'] = end
    return out


def _judge(limits: list[dict], extra_on: bool = False) -> dict:
    """The state of limits that all apply at once: the limit that says it, and when work can go on."""
    out = [limit for limit in limits if limit['state'] == 'out']
    if out:
        last = max(out, key=lambda limit: (limit['resets'] or math.inf, limit['window']))
        return dict(state='over' if extra_on else 'out', binding=last, back=last['resets'])
    known = [limit for limit in limits if 'left' in limit]
    if known:
        least = min(known, key=lambda limit: (limit['left'], -limit['window']))
        return dict(state=least['state'], binding=least, back=0)
    return dict(state='ok' if any(limit.get('unlimited') for limit in limits) else 'unknown', binding=None, back=0)


def _verdict(limits: list[dict], extra_on: bool) -> dict:
    """What applies to everything decides. An agent that has only groups of models is as good as its best one."""
    groups: dict[str, list[dict]] = {}
    for limit in limits:
        groups.setdefault(limit['scope'], []).append(limit)
    verdicts = {scope: _judge(group, extra_on and not scope) for scope, group in groups.items()}
    order = ('ok', 'low', 'over', 'out', 'unknown')
    best = verdicts[''] if '' in verdicts else min(verdicts.values(), default=_judge([]), key=lambda verdict: (
        order.index(verdict['state']), verdict['back'] or math.inf, -(verdict['binding'] or {}).get('left', 0)))
    return dict(best, scopes_out=[scope for scope, verdict in verdicts.items() if scope and verdict['state'] == 'out'])


def _offered(read: dict, now: float) -> bool:
    """Whether an early reset would help: one is left, and a limit that counts for everything is low."""
    return read['early_resets'] > 0 and any(
        not limit['scope'] and _shown(limit, now).get('left', 100) <= LOW for limit in read['limits'])


def _words(name: str) -> set[str]:
    """The words of a model's name or id. A version is one word, so that 5 is not 5.5, and `5-5` is."""
    return {word.replace('-', '.') for word in re.findall(r'[^\W\d_]+|\d{4,}|\d{1,3}(?:[.-]\d{1,3}(?!\d))*', name.casefold())}


# What a name may have beside another and still mean the same model. `mini` or `spark` make another one of it.
_SAME_MODEL = {'claude', 'anthropic', 'gpt', 'openai', 'gemini', 'google', 'grok', 'xai', 'models', 'model', 'thinking',
               'preview', 'latest', 'low', 'medium', 'high'}


def _same(scope: str, name: str) -> bool:
    of, chosen = _words(scope), _words(name)
    letters = {word for word in of if not word[0].isdigit()}
    if not letters or not chosen:
        return False
    if of <= chosen:   # one word names a family, such as Opus. More of them name a model
        return len(of) == 1 or all(word[0].isdigit() or word in _SAME_MODEL for word in chosen - of)
    return len(chosen) == 1 and chosen == letters   # `opus`, for the newest of a family


def applies(limit: dict, names: list[str]) -> bool:
    """Whether a limit counts for a model, given by its id and its label."""
    return not limit['scope'] or any(
        _same(scope, name) for scope in (limit['scope'], *limit.get('models', ())) for name in names)


# ============================================================================
# The store and its schedule
# ============================================================================

def _since(then: float, now: float) -> float:
    """Seconds since then. A clock that was set back makes everything old."""
    return now - then if 0 < then <= now else math.inf


def _oldest(record: dict) -> float:
    """When the oldest figure was taken. A turn may tell one limit and leave the others as they were."""
    return min((limit['at'] for limit in record['limits']), default=record['at'])


def _blank() -> dict:
    return dict(limits=[], plan='', early_resets=0, extra={'on': False}, billed=False, at=0.0, source='',
                note='', version='', tried=0.0, failures=0, key='', result='', heard=set())


def _thread(work) -> None:
    threading.Thread(target=work, name='assistant-usage', daemon=True).start()


class Usage:
    """The readings of every agent, kept from one session to the next, and when to look again.

    Any thread may call it. It never calls out while it holds its lock, and never waits for an agent.
    """

    def __init__(self, path: Path, *, agents, home: Path, runtime_dir: Path, on_battery=lambda: False,
                 changed=lambda: None, clock=time.time, start=_thread, ask=ask, redeem=redeem):
        path = Path(path)   # someone may keep `~/.local` on another disk. From the folder itself on, no link is followed
        self.path = Path(os.path.realpath(path.parent.parent)) / path.parent.name / path.name
        self.home, self.runtime_dir = Path(home), Path(runtime_dir)
        self._agents = agents   # the signed-in online ones, in the order of the Accounts tab
        self._on_battery, self._changed, self._clock = on_battery, changed, clock
        self._start, self._ask, self._redeem = start, ask, redeem
        self._lock, self._saving = threading.RLock(), threading.Lock()
        self._ended = threading.Event()
        self._records: dict[str, dict] = {}
        self._watching: set = set()     # the windows that show Assistant or the Usage tab
        self._reading: set[str] = set()
        self._asked: set[str] = set()   # agents a person waits for
        self._never: set[str] = set()   # agents not to ask again in this session
        self._accounts: dict[str, int] = {}    # how often the account of an agent may have changed
        self._signing_in: set[str] = set()     # agents whose account may change at any moment
        self._live = Children(lambda: not self._away())   # their programs
        self._checked = self._looked = 0.0
        self._round = self._dirty = False
        self._load()

    # --- The file ---

    def _read_file(self) -> bytes:
        """The file, if it is one, and ours. Anything else in its place is not waited for and not followed."""
        with private_folder(self.path.parent) as folder:
            fd = os.open(self.path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=folder)
        with os.fdopen(fd, 'rb') as file:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > MOST_KEPT:
                return b''
            return file.read(MOST_KEPT)

    def _load(self) -> None:
        """Take over the last readings. Whatever is odd in the file is left out."""
        try:
            saved = _dict(json.loads(self._read_file()))
        except (OSError, ValueError, RecursionError):
            return
        now = self._clock()
        for agent_id, row in list(_dict(saved.get('agents')).items())[:64]:
            row, record = _dict(row), _blank()
            for limit in _rows(row.get('limits')):
                kind, scope, at = limit.get('kind'), limit.get('scope'), _number(limit.get('at'), 0, now)
                if kind not in _KINDS or scope != '' and _name(scope) != scope or at is None:
                    continue
                more = {key: limit[key] for key in ('reached', 'unlimited') if limit.get(key) is True}
                more |= {key: limit[key] for key in ('used_count', 'limit_count') if _count(limit.get(key)) is not None}
                if re.fullmatch('(codex|[0-9a-f]{16})/(primary|secondary)', str(limit.get('source'))):
                    more['source'] = limit['source']
                if isinstance(limit.get('models'), list):
                    more['models'] = [name for name in limit['models'][:32] if _name(name)]
                record['limits'].append(make_limit(
                    kind, scope, used=_number(limit.get('used'), 0, 100), window=_number(limit.get('window')) or 0,
                    resets=int(_number(limit.get('resets')) or 0), at=at, **more))
            extra = _dict(row.get('extra'))
            record['extra'] = {'on': extra.get('on') is True, **{
                key: extra[key] for key in ('used', 'limit', 'used_count') if _number(extra.get(key)) is not None}}
            if re.fullmatch('[A-Z]{3}', str(extra.get('currency'))):
                record['extra']['currency'] = extra['currency']
            record.update(plan=_name(row.get('plan')), billed=row.get('billed') is True,
                          at=_number(row.get('at'), 0, now) or 0.0, early_resets=_count(row.get('early_resets')) or 0,
                          source='turn' if row.get('source') == 'turn' else 'check')
            if re.fullmatch('[0-9a-f-]{36}', str(row.get('key'))):
                record['key'] = row['key']
            self._records[str(agent_id)[:80]] = record

    def _save(self, *, last: bool = False) -> bool:
        """Write the readings, and say whether they will still be there after a power cut.

        A disk can be slow, so this is no work for the main loop, and no window waits for it. Once the session ends,
        only the last one is made, and only if there is something new.
        """
        kept = ('limits', 'plan', 'early_resets', 'extra', 'billed', 'at', 'source', 'key')
        name = f'.{self.path.name}.{uuid.uuid4().hex}'
        with self._saving:
            if not self._dirty if last else self._ended.is_set():
                return False
            try:
                with self._lock:
                    raw = json.dumps({'version': 1, 'agents': {
                        agent_id: {key: record[key] for key in kept} for agent_id, record in self._records.items()
                        if record['at'] or record['key']}}).encode()
                    self._dirty = False
                with private_folder(self.path.parent, create=True) as folder:
                    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC
                    fd = os.open(name, flags, 0o600, dir_fd=folder)
                    try:
                        with os.fdopen(fd, 'wb') as file:
                            file.write(raw)
                            file.flush()
                            os.fsync(fd)
                        os.replace(name, self.path.name, src_dir_fd=folder, dst_dir_fd=folder)
                    except BaseException:
                        os.unlink(name, dir_fd=folder)
                        raise
                    os.fsync(folder)
                return True
            except Exception as exc:   # the readings still count until the session ends
                print(f'Assistant usage was not saved: {type(exc).__name__}', file=sys.stderr)
                self._dirty = True
                return False

    # --- What the windows get ---

    def _record(self, agent_id: str) -> dict:
        return self._records.setdefault(agent_id, _blank())

    def public(self) -> dict:
        """`state.assistant.usage` in Settings and `usage` in Assistant."""
        agents, now = self._agents(), self._clock()
        with self._lock:
            return dict(version=1, checking=bool(self._asked), agents=[self._public(agent, now) for agent in agents])

    def _public(self, agent: dict, now: float) -> dict:
        agent_id = agent['id']
        record = self._records.get(agent_id) or _blank()
        limits = [_shown(limit, now) for limit in record['limits']]
        verdict = _verdict(limits, record['extra']['on'])
        state, note = verdict['state'], record['note']
        if agent_id not in READERS:
            state, note = 'unreported', 'not_shared'
        elif note == 'not_shared' or record['billed'] and not note:
            state, note, limits, verdict = 'unreported', note or 'billed_by_use', [], _verdict([], False)
        elif note == 'after_next_reply':
            note = note if state == 'unknown' and not limits else ''
        elif note:
            state = 'error'
        out = dict(
            id=agent_id, name=agent['name'], state=state, plan=record['plan'],
            checked=int(_oldest(record)),   # so that no figure looks newer than it is
            source=record['source'], note=note, note_version=record['version'],
            page=PAGES.get(agent_id, '') if state == 'unreported' else '', limits=limits,
            binding=(verdict['binding'] or {}).get('id', ''), back=verdict['back'] if verdict['state'] == 'out' else 0,
            scopes_out=verdict['scopes_out'], early_resets=record['early_resets'],
            early_reset_offer=agent_id in RESETS and _offered(record, now), extra=dict(record['extra']))
        if record['result']:
            out['early_reset_result'] = record['result']
        return out

    def alert(self, agent_id: str, model: str = '', label: str = '') -> dict | None:
        """What a chat with this agent and model has to say about its limits, or None. Ask only for a signed-in agent."""
        now = self._clock()
        with self._lock:
            verdict = self._for_model(agent_id, model, label, now)
        if verdict['state'] not in ('low', 'out', 'over'):
            return None
        limit = verdict['binding']
        return dict(state=verdict['state'], limit=limit['id'], kind=limit['kind'], scope=limit['scope'],
                    left=limit['left'], back=verdict['back'])

    def _for_model(self, agent_id: str, model: str, label: str, now: float) -> dict:
        record = self._records.get(agent_id) or _blank()
        names, limits = [name for name in (model, label) if name], [_shown(limit, now) for limit in record['limits']]
        if not names:
            return _verdict(limits, record['extra']['on'])
        # A model that belongs to no group has nothing said about it.
        about = [shown for shown, limit in zip(limits, record['limits']) if applies(limit, names)]
        return _judge(about, record['extra']['on'])

    # --- What an agent says during a turn ---

    def _looks(self, agent_id: str, now: float) -> dict:
        """What a window would draw. It says how old a reading is in minutes."""
        public = self._public(dict(id=agent_id, name=''), now)
        return dict(public, checked=public['checked'] // 60)

    def heard(self, agent_id: str, said: dict) -> bool:
        """Merge what an agent said about its limits. True when it gave a figure."""
        merge = {'claude': _claude_event, 'codex': _codex_update}.get(agent_id)
        if merge is None or not isinstance(said, dict):
            return False
        now = self._clock()
        with self._lock:
            record = self._record(agent_id)
            before = self._looks(agent_id, now)
            after = copy.deepcopy(record)
            try:
                told = merge(after, said, now)
            except Unread:
                return False
            # A check that is under way asked before this was said. See `_take`.
            was, is_ = ({limit['id']: limit for limit in each['limits']} for each in (record, after))
            record['heard'] |= {limit_id for limit_id in was.keys() | is_.keys() if was.get(limit_id) != is_.get(limit_id)}
            if after['extra'] != record['extra']:
                record['heard'].add('extra')
            record.update({key: after[key] for key in ('limits', 'extra', 'plan')})
            if told:
                record.update(at=now, source='turn', note='', version='', billed=False)
                self._dirty = True
            news = self._looks(agent_id, now) != before
        if news:
            self._changed()
        return told

    def reached(self, agent_id: str, facts: dict, model: str = '', label: str = '') -> dict:
        """`error_limit` of a turn that hit a limit: what is known of it, and nothing that is not."""
        now, limit = self._clock(), None
        if 'rateLimitType' in facts:
            kind, scope, _window = _CLAUDE_EVENTS.get(str(facts['rateLimitType']), ('', '', 0))
            limit = dict(kind=kind, scope=scope, resets=_when(facts.get('resetsAt'), now)) if kind else None
        elif facts.get('kind') in _KINDS:   # a sample
            limit = dict(kind=facts['kind'], scope=_name(facts.get('scope')),
                         resets=int(now + (_number(facts.get('resets_in'), 0, 400 * DAY) or 0)))
        elif facts.get('codexErrorInfo') == 'usageLimitExceeded':
            with self._lock:   # Codex says which one just before, in an update
                verdict = self._for_model(agent_id, model, label, now)
            limit = verdict['binding'] if verdict['state'] == 'out' else None
        out = {'agent': agent_id}
        if limit:
            out.update(kind=limit['kind'], scope=limit['scope'], **({'resets': limit['resets']} if limit['resets'] else {}))
        return out

    def turn_ended(self, agent_id: str, *, told: bool, limited: bool) -> None:
        """Read an agent that said nothing of its limits, or that just hit one."""
        if self._dirty:
            self._save()
        agent = next((agent for agent in self._agents() if agent['id'] == agent_id), None)
        if agent is None or told and not limited or self._away():
            return
        with self._lock:
            if _since(self._record(agent_id)['tried'], self._clock()) < (AFTER_LIMIT if limited else AFTER_TURN):
                return
        self._begin([agent])

    # --- When to look ---

    def _away(self) -> bool:
        """The screen is locked, dimmed or off, or the session ends."""
        return self._ended.is_set() or any((self.runtime_dir / mark).exists() for mark in PAUSE_MARKERS)

    def _due(self, agent: dict, now: float, interval: float) -> bool:
        record = self._record(agent['id'])
        if agent['id'] not in READERS or agent['id'] in self._never or agent['id'] in self._reading:
            return False
        if any(record['tried'] < limit['resets'] <= now and limit['at'] < limit['resets'] for limit in record['limits']):
            return True   # one look at what a limit became after it reset
        wait = min(interval * 2 ** min(record['failures'] - 1, 8), LONGEST) if record['failures'] else interval
        return _since(record['tried'], now) >= wait and _since(_oldest(record), now) >= interval

    def tick(self) -> None:
        """Look at the time. The broker calls it every 30 seconds, on its main loop."""
        now = self._clock()
        with self._lock:
            before, self._looked = self._looked, now
            passed = any(before < limit['resets'] <= now
                         for record in self._records.values() for limit in record['limits'])
            watched = bool(self._watching) and not self._round
        if passed and before:
            self._changed()   # what the windows show is no longer true
        if not watched or self._away():
            return
        interval, agents = ON_BATTERY if self._on_battery() else INTERVAL, self._agents()
        with self._lock:
            due = [agent for agent in agents if self._due(agent, now, interval)]
            if not due or self._round:
                return
            self._round = True
        due.sort(key=lambda agent: not agent.get('chosen'))
        self._start(lambda: self._go_round(due, interval))

    def _go_round(self, agents: list[dict], interval: float) -> None:
        """Read one after the other, so that a computer is not asked to start them all at once."""
        begun = time.monotonic()
        try:
            for number, agent in enumerate(agents):
                wait = begun + SPREAD * number / len(agents) - time.monotonic()   # however long the ones before took
                if number and self._ended.wait(max(0.0, wait)) or not self._watching or self._away():
                    return
                with self._lock:
                    if not self._due(agent, self._clock(), interval):   # a person was quicker
                        continue
                    self._mark(agent['id'])
                self._look(agent)
        finally:
            self._round = False

    def _mark(self, agent_id: str) -> dict:
        """The agent is about to be asked."""
        self._reading.add(agent_id)
        record = self._record(agent_id)
        record.update(tried=self._clock(), heard=set())
        return record

    def watch(self, who, on: bool) -> None:
        """A window shows Assistant or the Usage tab, or no longer does. `who` tells the windows apart."""
        with self._lock:
            if on == (who in self._watching):
                return
            (self._watching.add if on else self._watching.discard)(who)
        if on:
            self.tick()

    def opened(self) -> None:
        """A person looks at the figures. Read again what is older than a minute."""
        self._check(OPENED)

    def check(self) -> None:
        """A person pressed Check Again."""
        with self._lock:
            now = self._clock()
            if _since(self._checked, now) < AGAIN:
                return
            self._checked = now
        self._check(0)

    def _check(self, older_than: float) -> None:
        if self._away():
            return
        agents, now, due = self._agents(), self._clock(), []
        with self._lock:
            for record in self._records.values():
                record['result'] = ''
            for agent in agents:
                record = self._record(agent['id'])
                if agent['id'] in self._reading:   # the person waits for that one
                    self._asked.add(agent['id'])
                elif min(_since(record['tried'], now), _since(_oldest(record), now)) >= older_than:
                    due.append(agent)
        self._begin(due, asked=True)

    def _begin(self, agents: list[dict], *, asked: bool = False) -> None:
        with self._lock:
            agents = [agent for agent in agents if agent['id'] in READERS and agent['id'] not in self._never
                      and agent['id'] not in self._reading]
            for agent in agents:
                self._mark(agent['id'])
                if asked:
                    self._asked.add(agent['id'])
        if asked:
            self._changed()
        for agent in agents:
            self._start(lambda agent=agent: self._look(agent))

    def _look(self, agent: dict) -> None:
        """Read one agent, on a thread of its own, and keep what it said."""
        fresh, why = None, None
        with self._lock:
            record = self._record(agent['id'])
        try:
            if self._away():   # since it was decided
                raise Stopped
            fresh = self._ask(agent, self.home, self.runtime_dir, self._live, self._clock)
        except Stopped:
            with self._lock:
                record['tried'] = 0.0
        except Unread as exc:
            why = exc
        except Exception as exc:   # an odd reply or a full disk must not leave the page checking
            print(f'Assistant usage of {agent["id"]}: {type(exc).__name__}', file=sys.stderr)
            why = Unread('not_understood')
        self._settle(agent['id'], record, fresh, why)

    def _settle(self, agent_id: str, record: dict, fresh: dict | None, why: Unread | None) -> None:
        """An agent answered, or did not. With neither a reading nor a reason it was not asked."""
        with self._lock:
            self._reading.discard(agent_id)
            self._asked.discard(agent_id)
            if self._records.get(agent_id) is not record:
                pass   # forgotten meanwhile: the answer is about the account from before
            elif fresh is not None:
                self._take(record, fresh)
                self._dirty = True
            elif why is not None:
                note = why.note
                if note == 'spent':
                    # Measuring must be free. Until the next session this agent is heard during turns only.
                    print(f'Assistant usage: asking {agent_id} was not free, so it is not asked again.', file=sys.stderr)
                    self._never.add(agent_id)
                    note = 'not_understood'
                elif note == 'no_answer' and agent_id == 'grok' and not record['at']:
                    note = 'not_shared'
                if note == 'not_shared':
                    record.update(limits=[], at=0.0, plan='', billed=False)
                if not record['heard']:   # what a turn told since is no failure
                    record.update(note=note, version=why.version)
                record['failures'] += 1
        if self._ended.is_set():
            return
        if fresh is not None:
            self._save()
        self._changed()

    def _take(self, record: dict, fresh: dict) -> None:
        """Keep a reading, except where a turn told something newer while it was on its way."""
        heard = record['heard']
        told = [limit for limit in record['limits'] if limit['id'] in heard]
        limits = _apart(told + [limit for limit in fresh['limits'] if limit['id'] not in heard])
        record.update(fresh, limits=limits, billed=fresh['billed'] and not limits,
                      extra=record['extra'] if 'extra' in heard else fresh['extra'], at=self._clock(),
                      source='turn' if told else 'check', note='', version='', failures=0)

    # --- The account ---

    def signing_in(self, agent_id: str) -> None:
        """A person is signing in, perhaps to another account. A reset they asked for was meant for this one."""
        with self._lock:
            self._accounts[agent_id] = self._accounts.get(agent_id, 0) + 1
            self._signing_in.add(agent_id)

    def signed_in(self, agent_id: str) -> None:
        """They are done, and another account may be signed in from now on."""
        with self._lock:
            self._signing_in.discard(agent_id)
        self.forget(agent_id)

    def forget(self, agent_id: str) -> None:
        """The figures are about an account, so they go with it."""
        with self._lock:
            self._accounts[agent_id] = self._accounts.get(agent_id, 0) + 1
            if self._records.pop(agent_id, None) is None:
                return
            self._dirty = True
        self._start(self._save)
        self._changed()

    # --- An early reset ---

    def early_reset(self, agent_id: str) -> bool:
        """Use one of the resets that the agent gave, if there is an offer. The window has asked the person before."""
        agent = next((agent for agent in self._agents() if agent['id'] == agent_id), None)
        if agent is None or self._away():
            return False
        with self._lock:
            if agent_id in self._signing_in or agent_id not in RESETS:
                return False
            # A person said yes, so they are told when none is used: the agent is being read, or the offer is gone.
            refused = ('busy' if agent_id in self._reading else
                       '' if self._public(agent, self._clock())['early_reset_offer'] else 'changed')
            record = self._record(agent_id)
            if refused:
                record['result'] = record['result'] or refused   # how the last one ended stays
            else:
                self._mark(agent_id)
                account = self._accounts.get(agent_id, 0)
                self._asked.add(agent_id)
                # Until it says how one ended, a second try is the same request and cannot use a second reset.
                record.update(key=record['key'] or str(uuid.uuid4()), result='')
        self._changed()
        if refused:
            return False
        self._start(lambda: self._use_reset(agent, record, account))
        return True

    def _use_reset(self, agent: dict, record: dict, account: int) -> None:
        agent_id, outcome, fresh, ended, why = agent['id'], 'failed', None, False, None

        def may() -> bool:
            """Whether the request still stands. It is asked last of all before the reset is used."""
            with self._lock:
                if self._away() or self._records.get(agent_id) is not record or self._accounts.get(agent_id, 0) != account:
                    return False
                record['heard'] = set()   # what was said until now is about the time before the reset
                return True

        try:
            if may() and self._save():   # with no key on the disk, a lost answer could cost a second reset
                outcome, fresh, ended = self._redeem(
                    agent, record['key'], self.home, self.runtime_dir, self._live, self._clock, may)
                why = Unread('no_answer')
        except Stopped:
            pass
        except Unread as exc:
            why = exc
        except Exception as exc:
            print(f'Assistant early reset: {type(exc).__name__}', file=sys.stderr)
        with self._lock:
            record['result'] = outcome
            if outcome != 'failed':
                record['early_resets'] = 0   # there is no offer until a reading says how many are left
            if ended:
                record['key'] = ''
            self._dirty = True
        self._settle(agent_id, record, fresh, why)
        self._save()

    def shutdown(self) -> None:
        """The session ends: stop every program, and wait a moment for what is being written, so that no part is left."""
        self._ended.set()
        self._live.close()
        last = threading.Thread(target=lambda: self._save(last=True), name='assistant-usage', daemon=True)
        last.start()
        last.join(LAST_SAVE)
