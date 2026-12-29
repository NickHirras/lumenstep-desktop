# SPDX-License-Identifier: GPL-2.0-or-later
"""Usage and limits: what each agent says, what is kept and shown of it, and when it is asked.

Every agent here is made up: a script under a temporary home that plays the agent's own protocol. No test
starts a real agent, and every figure is invented.
"""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import json
import math
import os
from pathlib import Path
import re
import socket
import stat
import sys
import tempfile
import threading
import time
from types import SimpleNamespace as NS
import unittest
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import assistant_drivers as drivers
import assistant_usage as usage
from assistant_usage import DAY, HOUR, SESSION, WEEK, Unread

NOW = 1_900_000_000.0
LATER = int(NOW + 2 * DAY)
NAMES = {'claude': 'claude', 'codex': 'codex', 'antigravity': 'agy', 'copilot': 'copilot', 'grok': 'grok'}
SIGN_INS = ('.claude/.credentials.json', '.claude.json', '.codex/auth.json', '.grok/auth.json', '.copilot/config.json',
            '.gemini/antigravity-cli/antigravity-oauth-token')


def iso(seconds: float) -> str:
    return datetime.fromtimestamp(seconds, timezone.utc).isoformat()


# One script plays every agent, by the name it is started as. `how` says what it does, and all it hears is noted.
FAKE = r'''#!%(python)s -IS
import json, os, subprocess, sys, time
name, how, log = os.path.basename(sys.argv[0]), json.load(open(%(how)r)), open(%(log)r, 'a')
how = how.get(name, {})
def note(**what):
    log.write(json.dumps(dict(what, name=name, pid=os.getpid())) + '\n')
    log.flush()
note(argv=sys.argv[1:], cwd=os.getcwd(), files=os.listdir('.'), home=os.environ.get('HOME'),
     token='LUMEN_MCP_SESSION_TOKEN' in os.environ, session=os.getsid(0) == os.getpid())
mode = how.get('mode', '')
def say(message):
    raw = json.dumps(message).encode()
    out = sys.stdout.buffer
    out.write(b'Content-Length: %%d\r\n\r\n' %% len(raw) + raw if name == 'copilot' else raw + b'\n')
    out.flush()
if mode == 'child':   # leaves something behind that will not go by itself
    note(child=subprocess.Popen(['/usr/bin/sleep', '300']).pid)
    mode = 'hang'
if mode == 'hang':
    import signal
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    time.sleep(300)
if mode == 'silent':
    sys.exit(0)
if mode == 'huge':
    try:
        while True:
            sys.stdout.write('x' * 65536)
    except OSError:
        os._exit(0)
if mode == 'garbage':
    print('A new version is available!\n{"id": \n[1, 2]\n\x1b[31mno\x1b[0m')
    sys.exit(3)
def heard():
    while True:
        if name == 'copilot':
            size = 0
            while (line := sys.stdin.buffer.readline()).strip():
                size = int(line.split(b':')[1])
            if not line:
                return
            raw = sys.stdin.buffer.read(size)
        elif not (raw := sys.stdin.buffer.readline()):
            return
        message = json.loads(raw)
        note(heard=message)
        yield message
if name == 'agy':
    if sys.argv[1:] == ['--version']:
        print(how.get('version', '1.6.0'))
    else:
        print(how['raw'] if 'raw' in how else json.dumps(how.get('reply')))
elif name == 'claude':
    print('{"type":"system","subtype":"hook"}')
    if sys.argv[1:2] == ['-p'] and '--mcp-config' in sys.argv:   # a turn
        for event in how['events']:
            say(event)
        sys.exit(how.get('code', 0))
    for message in heard():
        request = message.get('request', {})
        if request.get('subtype') == 'initialize':
            say(dict(type='control_response', response=dict(subtype='success', request_id=message['request_id'],
                     response=dict(account=dict(email='ada@example.org', organization='Analytical')))))
        elif 'refuse' in how:
            say(dict(type='control_response', response=dict(subtype='error', request_id=message['request_id'], error=how['refuse'])))
        else:
            say(dict(type='control_response', response=dict(subtype='success', request_id='other', response={})))
            say(dict(type='control_response', response=dict(subtype='success', request_id=message['request_id'], response=how.get('reply'))))
else:
    if name == 'codex':
        say(dict(method='account/updated', params=dict(planType='plus')))
    for message in heard():
        method = message.get('method')
        if 'id' not in message or not method:
            continue
        def answer(**what):
            say(dict(jsonrpc='2.0', id=message['id'], **what))
        if name in how.get('asks', ()):
            say(dict(jsonrpc='2.0', id=77, method='fs/read', params={}))
        if method in ('initialize', 'ping'):
            answer(result=dict(protocolVersion=4, userAgent='x'))
        elif method == 'thread/start':
            answer(result=dict(thread=dict(id='t1')))
        elif method == 'turn/start':
            answer(result=dict(turn=dict(id='u1')))
            for event in how['events']:
                say(event)
        elif method in how.get('stall', ()):
            time.sleep(300)
        elif method in how.get('errors', {}):
            answer(error=how['errors'][method])
        elif method in how.get('replies', {}):
            answer(result=how['replies'][method])
        else:
            answer(error=dict(code=-32601, message='Method not found'))
'''


class Made(unittest.TestCase):
    """A temporary home with made-up agents in it, and no others in reach."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name)
        self.home, self.runtime = self.base / 'home', self.base / 'run'
        self.bin = self.home / '.local/bin'
        self.bin.mkdir(parents=True)
        self.runtime.mkdir(mode=0o700)
        for name in SIGN_INS:
            path = self.home / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('{"token": "SECRET-SIGN-IN"}')
        self.how, self.log = self.base / 'how.json', self.base / 'log.jsonl'
        self.how.write_text('{}')
        for name in NAMES.values():
            path = self.bin / name
            path.write_text(FAKE % dict(python=os.path.realpath(sys.executable), how=str(self.how), log=str(self.log)))
            path.chmod(0o755)
        self.enterContext(patch.dict(os.environ, {'HOME': str(self.home), 'PATH': f'{self.bin}:/usr/bin:/bin'}))
        os.environ.pop('LUMEN_ASSISTANT_TEST', None)
        self.live = set()

    def play(self, **how):
        self.how.write_text(json.dumps({NAMES[agent]: what for agent, what in how.items()}))

    def said(self, agent: str) -> list[dict]:
        if not self.log.exists():
            return []
        return [row for row in map(json.loads, self.log.read_text().splitlines()) if row['name'] == NAMES[agent]]

    def heard(self, agent: str) -> list[dict]:
        return [row['heard'] for row in self.said(agent) if 'heard' in row]

    def agent(self, agent: str, **more) -> dict:
        return dict(dict(id=agent, name=agent, binary=str(self.bin / NAMES[agent]), version=''), **more)

    def ask(self, agent: str, **more) -> dict:
        return usage.ask(self.agent(agent, **more), self.home, self.runtime, self.live, lambda: NOW)

    def why(self, agent: str, **more) -> tuple[str, str]:
        with self.assertRaises(Unread) as caught:
            self.ask(agent, **more)
        return caught.exception.note, caught.exception.version


def shown(read: dict, now: float = NOW) -> dict:
    """The limits of a reading as a window gets them, by id."""
    return {limit['id']: usage._shown(limit, now) for limit in read['limits']}


# Replies in the shapes that each agent was seen to give, with made-up figures.
CODEX = {
    'ordinaryUsageAllowed': True, 'accountId': 'account-of-ada', 'rateLimitUpsell': {'text': 'Buy more!'},
    'rateLimits': {
        'limitId': 'codex', 'limitName': None, 'normalModelSlug': None, 'secondary': None, 'planType': 'pro',
        'primary': {'usedPercent': 36, 'windowDurationMins': 10080, 'resetsAt': LATER},
        'credits': {'hasCredits': True, 'unlimited': False, 'balance': '12.5000'},
        'individualLimit': None, 'spendControlReached': False, 'rateLimitReachedType': None},
    'rateLimitResetCredits': {'availableCount': 2, 'credits': []}}
CODEX['rateLimitsByLimitId'] = {'codex': CODEX['rateLimits']}
CLAUDE = {
    'session': {'total_cost_usd': 0, 'total_api_duration_ms': 0, 'total_duration_ms': 800, 'model_usage': {}},
    'subscription_type': 'max', 'rate_limits_available': True, 'behaviors': None,
    'rate_limits': {
        'five_hour': None, 'seven_day': {'utilization': 41, 'resets_at': iso(LATER), 'utilization_precise': 40.6},
        'extra_usage': {'is_enabled': False, 'monthly_limit': None, 'used_credits': None, 'currency': None},
        'spend': {'used': {'amount_minor': 0, 'currency': 'USD', 'exponent': 2}, 'limit': None, 'enabled': False,
                  'disclaimer': '[Learn more](https://example.org)'},
        'limits': [
            {'kind': 'session', 'group': 'session', 'percent': 12, 'resets_at': iso(NOW + HOUR), 'scope': None},
            {'kind': 'weekly_all', 'group': 'weekly', 'percent': 41, 'percent_precise': 40.6, 'resets_at': iso(LATER), 'scope': None},
            {'kind': 'weekly_scoped', 'group': 'weekly', 'percent': 100, 'resets_at': iso(LATER),
             'scope': {'model': {'display_name': 'Opus', 'id': None}, 'surface': None}}],
        'cedar_ember': None, 'amber_ladder': None}}
AGY = {'status': 'SUCCESS', 'conversation_id': '', 'response': 'Gemini Models\tWeekly\t1%', 'command': {'name': 'usage', 'data': {
    'description': 'Within each group, models share a limit.', 'groups': [
        {'name': 'Gemini Models', 'description': 'Models within this group: Gemini Neon, Gemini Carbon, Orchestrator (Neon)', 'buckets': [
            {'id': 'gemini-weekly', 'window': 'weekly', 'remaining_fraction': 0.6249, 'reset_time': iso(LATER)},
            {'id': 'gemini-5h', 'window': '5h', 'remaining_fraction': 0.15, 'reset_time': iso(NOW + HOUR)}]},
        {'name': 'Claude and GPT models', 'description': 'Models within this group: Claude Opus 5.5, Claude Sonnet 5.5', 'buckets': [
            {'id': '3p-weekly', 'window': 'weekly', 'remaining_fraction': 1},
            {'id': '3p-5h', 'window': '5h', 'remaining_fraction': 1, 'reset_time': '1970-01-01T00:00:00Z'}]}]}}}
QUOTA = {'isUnlimitedEntitlement': False, 'entitlementRequests': 200, 'usedRequests': 3, 'overage': 0,
         'usageAllowedWithExhaustedQuota': False, 'overageAllowedWithExhaustedQuota': False,
         'remainingPercentage': 98.5, 'resetDate': iso(LATER), 'hasQuota': True, 'tokenBasedBilling': True}
NONE = dict(QUOTA, entitlementRequests=0, usedRequests=0, remainingPercentage=0, hasQuota=False)
COPILOT = {'quotaSnapshots': {'chat': QUOTA, 'completions': dict(QUOTA, remainingPercentage=0, usedRequests=200),
                              'premium_interactions': NONE}}
GROK = {'config': {'creditUsagePercent': 7.5, 'prepaidBalance': {'val': 0},
                   'currentPeriod': {'type': 'USAGE_PERIOD_TYPE_WEEKLY', 'start': iso(LATER - WEEK), 'end': iso(LATER)}},
        'subscription_tier': 'SuperGrok'}
GOOD = {
    'codex': dict(replies={'account/rateLimits/read': CODEX}), 'claude': dict(reply=CLAUDE), 'antigravity': dict(reply=AGY),
    'copilot': dict(replies={'account.getQuota': COPILOT}), 'grok': dict(replies={'_x.ai/billing': GROK})}


class ReaderTests(Made):
    def test_every_agent_is_read_through_its_own_interface(self):
        self.play(**GOOD)
        self.enterContext(patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='desk'))
        opened = []

        def audit(event, args):
            if event == 'open' and watching and isinstance(args[0], (str, bytes, os.PathLike)):
                opened.append(os.fsdecode(args[0]))
        watching = True
        sys.addaudithook(audit)
        try:
            read = {agent: self.ask(agent) for agent in GOOD}
        finally:
            watching = False

        self.assertTrue(opened)
        self.assertFalse([path for path in opened if any(path.endswith(name) for name in SIGN_INS)])
        self.assertNotIn('SECRET', json.dumps(read))
        self.assertNotIn('ada', json.dumps(read))
        self.assertEqual([p.name for p in self.runtime.iterdir()], [])   # its private folders are gone again
        self.assertFalse(self.live)
        for agent in GOOD:
            for start in (row for row in self.said(agent) if 'argv' in row):
                self.assertEqual((start['files'], start['home'], start['token'], start['session']),
                                 ([], str(self.home), False, True), agent)
                self.assertEqual(Path(start['cwd']).parent, self.runtime)
        starts = {agent: [row['argv'] for row in self.said(agent) if 'argv' in row] for agent in GOOD}
        self.assertEqual(starts['antigravity'], [['--version'], ['usage', '--json']])
        self.assertEqual(starts['codex'], [['app-server', '-c', 'mcp_servers={}']])
        self.assertEqual(starts['copilot'], [['--headless', '--no-auto-update', '--stdio']])
        self.assertEqual(starts['grok'], [['agent', 'stdio']])
        # Nothing was sent that starts a turn or has words for a model in it.
        asked = {agent: [m.get('method') or m['request']['subtype'] for m in self.heard(agent)] for agent in GOOD}
        self.assertEqual(asked, {
            'antigravity': [], 'claude': ['initialize', 'get_usage'], 'copilot': ['ping', 'account.getQuota'],
            'codex': ['initialize', 'initialized', 'account/rateLimits/read'], 'grok': ['initialize', '_x.ai/billing']})
        self.assertEqual({m['type'] for m in self.heard('claude')}, {'control_request'})
        self.assertIs(self.heard('claude')[1]['request']['skip_behaviors'], True)

        week = shown(read['codex'])['week']   # the first window is the week here, and the only one
        self.assertEqual(week, dict(id='week', kind='week', scope='', window=WEEK, resets=LATER, state='ok', left=64))
        self.assertEqual((read['codex']['plan'], read['codex']['early_resets'], len(read['codex']['limits'])), ('Pro', 2, 1))
        claude = shown(read['claude'])
        self.assertEqual({key: limit['left'] for key, limit in claude.items()}, {'session': 88, 'week': 59, 'week:opus': 0})
        self.assertEqual((claude['week:opus']['scope'], claude['week:opus']['state'], read['claude']['plan']), ('Opus', 'out', 'Max'))
        agy = shown(read['antigravity'])
        self.assertEqual({key: (limit['left'], limit.get('fresh', False)) for key, limit in agy.items()}, {
            'session:gemini-models': (15, False), 'week:gemini-models': (62, False),
            'session:claude-and-gpt-models': (100, True), 'week:claude-and-gpt-models': (100, True)})
        self.assertNotIn('Neon', json.dumps(agy))
        self.assertEqual(list(shown(read['copilot']).values()), [dict(
            id='month', kind='month', scope='', window=28 * DAY, resets=LATER, state='ok', left=98, used_count=3, limit_count=200)])
        self.assertEqual(shown(read['grok'])['week']['left'], 92)
        self.assertEqual((read['grok']['plan'], read['grok']['limits'][0]['window']), ('SuperGrok', WEEK))

    def test_an_agent_that_does_not_answer_well(self):
        self.enterContext(patch.object(usage, 'TIMEOUT', 1.0))
        self.enterContext(patch.object(usage, 'MOST_BYTES', 300_000))
        expected = {   # by what it does, then by agent where they differ
            'hang': 'no_answer', 'silent': 'no_answer', 'huge': 'not_understood', 'garbage': 'no_answer'}
        for mode, note in expected.items():
            self.play(**{agent: dict(mode=mode, version='1.6.0') for agent in GOOD})
            with ThreadPoolExecutor(5) as pool:
                got = dict(zip(GOOD, pool.map(lambda agent: self.why(agent, version='1.6.0'), GOOD)))
            for agent, (why, version) in got.items():
                want = 'not_understood' if (agent, mode) == ('antigravity', 'garbage') else note
                want = 'not_shared' if (agent, mode) == ('grok', 'huge') else want
                self.assertEqual((why, version), (want, ''), (agent, mode))
        self.assertFalse(self.live)

    def test_nothing_an_agent_started_is_left_running(self):
        self.enterContext(patch.object(usage, 'TIMEOUT', 0.8))
        self.play(codex=dict(mode='child'))
        self.assertEqual(self.why('codex')[0], 'no_answer')
        pids = [row['child'] for row in self.said('codex') if 'child' in row] + [self.said('codex')[0]['pid']]
        self.assertEqual(len(pids), 2)

        def runs(pid):
            try:
                return Path(f'/proc/{pid}/stat').read_text().rpartition(')')[2].split()[0] != 'Z'
            except OSError:
                return False
        for _ in range(100):
            if not any(map(runs, pids)):
                break
            time.sleep(0.02)
        self.assertEqual([pid for pid in pids if runs(pid)], [])

    def test_too_old_versions(self):
        self.play(antigravity=dict(version='agy 1.5.21 (stable)', reply=AGY), grok=dict(), copilot=dict(),
                  codex=dict(errors={'account/rateLimits/read': dict(code=-32600, message='Invalid request: unknown variant `account/…`')}),
                  claude=dict(refuse='Unsupported control request subtype: get_usage'))
        self.assertEqual(self.why('antigravity'), ('needs_update', '1.5.22'))
        self.assertEqual(self.why('antigravity', version='1.4.0'), ('needs_update', '1.5.22'))   # it looks again: it may be newer now
        self.assertEqual([row['argv'] for row in self.said('antigravity')], [['--version']] * 2)   # and never says "usage"
        self.assertEqual(self.why('codex'), ('needs_update', ''))
        self.assertEqual(self.why('copilot'), ('needs_update', ''))
        self.assertEqual(self.why('grok'), ('not_shared', ''))
        self.assertEqual(self.why('claude'), ('after_next_reply', ''))
        self.play(antigravity=dict(version='nightly', reply=AGY))
        self.assertEqual(self.why('antigravity'), ('not_understood', ''))
        self.assertNotIn(['usage', '--json'], [row['argv'] for row in self.said('antigravity')])
        self.play(antigravity=dict(version='1.5.22', reply=AGY))
        self.assertEqual(len(self.ask('antigravity')['limits']), 4)
        self.assertEqual(self.said('antigravity')[-1]['argv'], ['usage', '--json'])

    def test_a_question_back_is_refused_and_an_api_key_has_no_limits(self):
        refused = {'account/rateLimits/read': dict(code=-32600, message='chatgpt authentication required to read rate limits')}
        self.play(codex=dict(errors=refused, asks=['codex'], replies={'account/read': dict(account=dict(type='apiKey'))}))
        read = self.ask('codex')
        self.assertEqual((read['billed'], read['limits']), (True, []))
        self.assertIn(-32601, [m.get('error', {}).get('code') for m in self.heard('codex')])
        email = dict(account=dict(type='chatgpt', email='ada@example.org', planType='plus'))
        self.play(codex=dict(errors=refused, replies={'account/read': email}))
        self.assertEqual(self.why('codex')[0], 'no_answer')

    def test_reading_claude_code_that_was_not_free_stops(self):
        for session in (dict(total_cost_usd=0.01), dict(total_api_duration_ms=5), dict(model_usage={'opus': {}})):
            with self.assertRaisesRegex(Unread, 'spent'):
                usage.read_claude(dict(CLAUDE, session=session), NOW)


class ShapeTests(unittest.TestCase):
    """What the parts of a reply become, and that an unknown part becomes nothing."""

    def refuses(self, read, reply, note='not_understood'):
        with self.assertRaises(Unread) as caught:
            read(reply, NOW)
        self.assertEqual(caught.exception.note, note)

    def test_missing_and_wrong_fields_give_no_figure(self):
        odd = ({}, dict(rateLimits=None), dict(rateLimits=[1]), dict(status='SUCCESS'), dict(command='usage'),
               dict(rate_limits=dict(limits='many')), dict(rate_limits=dict(limits=[7, None, {}]), rate_limits_available=True),
               dict(quotaSnapshots=[]), dict(quotaSnapshots=dict(chat='all')), dict(config=3), dict(config=dict(currentPeriod=[])))
        for read in (usage.read_codex, usage.read_claude, usage.read_antigravity, usage.read_copilot, usage.read_grok):
            for reply in odd:
                self.refuses(read, reply)
        for value in ('36', True, None, float('nan'), -1, 10**400, [36], {'used': 36}):
            self.refuses(usage.read_codex, dict(CODEX, rateLimitsByLimitId=None, rateLimits=dict(
                CODEX['rateLimits'], primary=dict(usedPercent=value, windowDurationMins=300))))
            self.refuses(usage.read_grok, dict(GROK, config=dict(GROK['config'], creditUsagePercent=value)))
            changed = json.loads(json.dumps(AGY))
            for group in changed['command']['data']['groups']:
                for bucket in group['buckets']:
                    bucket['remaining_fraction'] = value
            self.refuses(usage.read_antigravity, changed)
        self.refuses(usage.read_antigravity, dict(AGY, status='ERROR'))
        self.refuses(usage.read_grok, dict(config=dict(GROK['config'], currentPeriod=dict(type='USAGE_PERIOD_TYPE_DAILY'))))

    def test_times_are_checked(self):
        for value, want in ((LATER, LATER), (iso(LATER), LATER), (iso(LATER).replace('+00:00', 'Z'), LATER), ('soon', 0), (True, 0),
                            (0, 0), ('1970-01-01T00:00:00Z', 0), (NOW + 900 * DAY, 0), (LATER * 1000, 0), (None, 0), (float('inf'), 0)):
            self.assertEqual(usage._when(value, NOW), want, value)

    def test_kind_comes_from_the_length_of_the_window(self):
        for minutes, kind in ((300, 'session'), (10080, 'week'), (43200, 'month'), (1440, 'other'), (None, 'other')):
            window = dict(usedPercent=10, windowDurationMins=minutes, resetsAt=LATER)
            for slot in ('primary', 'secondary'):
                read = usage.read_codex(dict(rateLimits={slot: window}), NOW)
                self.assertEqual([limit['kind'] for limit in read['limits']], [kind])

    def test_names_of_models(self):
        good = ('Opus', 'Claude and GPT models', 'GPT-5.3-Codex-Spark', 'Mod\u00e8le 3')
        bad = ('', ' ', '\u2014', 'x' * 25, 'Op\nus', 'Op\u202eus', 'Op\u2066us', '\x1b[31mOpus', 'Op\u00adus', None, 3, ['Opus'])
        self.assertEqual([usage._name(name) for name in good], list(good))
        self.assertEqual({usage._name(name) for name in bad}, {''})
        rows = [dict(kind='weekly_scoped', group='weekly', percent=99, scope=dict(model=dict(display_name=name))) for name in bad]
        rows += [dict(kind='weekly_all', group='weekly', percent=5, scope=None), dict(kind='weekly_scoped', group='weekly', percent=100, scope=None),
                 dict(kind='promo', group='Free drinks', percent=100, scope=None)]
        read = usage.read_claude(dict(CLAUDE, rate_limits=dict(limits=rows)), NOW)
        self.assertEqual([limit['id'] for limit in read['limits']], ['week'])   # none is mistaken for the general one

    def test_codex_buckets_plans_and_caps(self):
        spark = dict(limitId='codex_x', limitName='GPT-5.3-Codex-Spark', primary=dict(usedPercent=100, windowDurationMins=300, resetsAt=LATER))
        reply = dict(CODEX, rateLimitsByLimitId=dict(CODEX['rateLimitsByLimitId'], codex_x=spark, y=dict(spark, limitName=None)))
        self.assertEqual({key: limit['left'] for key, limit in shown(usage.read_codex(reply, NOW)).items()},
                         {'week': 64, 'session:gpt-5-3-codex-spark': 0})
        for change in (dict(ordinaryUsageAllowed=False), dict(rateLimits=dict(CODEX['rateLimits'], rateLimitReachedType='rate_limit_reached'))):
            limit = shown(usage.read_codex(dict(CODEX, **change), NOW))['week']
            self.assertEqual((limit['state'], limit['left']), ('out', 0))
        bare = dict(limitId='codex', planType='self_serve_business_usage_based')
        self.assertTrue(usage.read_codex(dict(rateLimits=bare), NOW)['billed'])
        self.refuses(usage.read_codex, dict(rateLimits=dict(bare, planType='team')))
        cap = dict(unit='usd', limit='50', used='45', remainingPercent=10, resetsAt=LATER)
        limit = shown(usage.read_codex(dict(rateLimits=dict(bare, planType='team', individualLimit=cap)), NOW))['month']
        self.assertEqual((limit['left'], limit['state'], limit['window']), (10, 'low', 28 * DAY))
        self.assertEqual(usage.read_codex(dict(CODEX, rateLimits=dict(CODEX['rateLimits'], planType='<b>gold')), NOW)['plan'], '')

    def test_claude_code_older_replies_and_extra_usage(self):
        limits = dict(five_hour=dict(utilization=20, resets_at=iso(NOW + HOUR)), seven_day=dict(utilization=100, resets_at=iso(LATER)),
                      seven_day_opus=dict(utilization=None), model_scoped=[dict(display_name='Fable', utilization=60, resets_at=iso(LATER))],
                      extra_usage=dict(is_enabled=True, monthly_limit=5000, used_credits=1240, currency='USD'))
        read = usage.read_claude(dict(CLAUDE, rate_limits=limits), NOW)
        self.assertEqual({key: limit['left'] for key, limit in shown(read).items()}, {'session': 80, 'week': 0, 'week:fable': 40})
        self.assertEqual(read['extra'], dict(on=True, used=12.4, limit=50.0, currency='USD'))
        spend = dict(enabled=True, used=dict(amount_minor=700, currency='JPY', exponent=0), limit=None)
        self.assertEqual(usage._claude_extra(dict(spend=spend)), dict(on=True, used=700.0, currency='JPY'))
        self.assertEqual(usage._claude_extra(dict(extra_usage=dict(is_enabled=True, used_credits=5, currency='<i>'))), dict(on=True))
        self.assertEqual(usage._claude_extra(dict(extra_usage=dict(is_enabled=True, spend_limit_reached=True))), dict(on=False))
        self.assertTrue(usage.read_claude(dict(CLAUDE, rate_limits_available=False, subscription_type=None), NOW)['billed'])
        self.refuses(usage.read_claude, dict(CLAUDE, rate_limits_available=False), 'after_next_reply')
        granted = dict(CLAUDE, rate_limits=dict(CLAUDE['rate_limits'], cedar_ember=dict(available_count=1)))
        self.assertEqual(usage.read_claude(granted, NOW)['early_resets'], 1)

    def test_copilot_allowances(self):
        def read(premium, chat=NONE):
            return usage.read_copilot(dict(quotaSnapshots=dict(premium_interactions=premium, chat=chat)), NOW)
        self.refuses(usage.read_copilot, dict(quotaSnapshots=dict(premium_interactions=NONE, chat=NONE)))
        endless = dict(QUOTA, isUnlimitedEntitlement=True, entitlementRequests=-1)
        self.assertEqual(shown(read(QUOTA, endless))['month']['limit_count'], 200)
        self.assertEqual(shown(read(endless, endless))['month'], dict(
            id='month', kind='month', scope='', window=0, resets=0, state='ok', unlimited=True))
        self.assertEqual(sorted(shown(read(QUOTA, QUOTA))), ['month', 'month:chat'])
        spent = dict(QUOTA, usedRequests=200, remainingPercentage=0, overage=4, overageAllowedWithExhaustedQuota=True)
        self.assertEqual((read(spent)['extra'], shown(read(spent))['month']['state']), (dict(on=True, used_count=4), 'out'))
        self.assertTrue(read(dict(NONE, overageAllowedWithExhaustedQuota=True))['billed'])
        old = shown(read({key: value for key, value in QUOTA.items() if key != 'hasQuota'} | dict(resetDate=iso(NOW - DAY))))['month']
        self.assertEqual((old['resets'], old['left'], old['window']), (0, 98, 0))   # only a coming date is one
        untouched = shown(read(dict(QUOTA, usedRequests=0, remainingPercentage=100, resetDate=None)))['month']
        self.assertEqual((untouched['fresh'], untouched['used_count']), (True, 0))

    def test_grok_leaves_a_zero_out(self):
        config = {key: value for key, value in GROK['config'].items() if key != 'creditUsagePercent'}
        self.assertEqual(shown(usage.read_grok(dict(config=config, subscription_tier='Gold'), NOW))['week']['left'], 100)
        month = dict(type='USAGE_PERIOD_TYPE_MONTHLY', end=iso(LATER))
        self.assertEqual(usage.read_grok(dict(config=dict(currentPeriod=month)), NOW)['limits'][0]['window'], 28 * DAY)


class RuleTests(unittest.TestCase):
    """What is said of a set of limits."""

    def verdict(self, *limits, extra=False):
        verdict = usage._verdict([usage._shown(limit, NOW) for limit in limits], extra)
        return verdict['state'], (verdict['binding'] or {}).get('id', ''), verdict['back'], verdict['scopes_out']

    def limit(self, kind, used, resets=LATER, scope='', **more):
        return usage.make_limit(kind, scope, used=used, window=dict(session=SESSION, week=WEEK).get(kind, 0), resets=resets, at=NOW, **more)

    def test_states_and_the_limit_that_decides(self):
        soon = int(NOW + HOUR)
        self.assertEqual(self.verdict(self.limit('session', 38, soon), self.limit('week', 79.5)), ('low', 'week', 0, []))
        self.assertEqual(self.verdict(self.limit('session', 38, soon), self.limit('week', 79)), ('ok', 'week', 0, []))
        self.assertEqual(self.verdict(self.limit('session', 50, soon), self.limit('week', 50)), ('ok', 'week', 0, []))   # a tie
        self.assertEqual(self.verdict(self.limit('session', 100, soon), self.limit('week', 90)), ('out', 'session', soon, []))
        self.assertEqual(self.verdict(self.limit('session', 100, soon), self.limit('week', 100)), ('out', 'week', LATER, []))
        self.assertEqual(self.verdict(self.limit('session', 100, 0), self.limit('week', 100)), ('out', 'session', 0, []))   # nobody knows
        self.assertEqual(self.verdict(self.limit('week', 100), extra=True)[0], 'over')
        self.assertEqual(self.verdict(self.limit('week', 40), extra=True)[0], 'ok')
        self.assertEqual(self.verdict(self.limit('week', 40), self.limit('week', 100, scope='Opus')), ('ok', 'week', 0, ['Opus']))
        self.assertEqual(self.verdict(), ('unknown', '', 0, []))
        self.assertEqual(self.verdict(usage.make_limit('month', unlimited=True)), ('ok', '', 0, []))

    def test_only_a_reached_limit_is_empty_and_only_an_unused_one_is_whole(self):
        for used, left in ((0, 100), (0.2, 99), (99.7, 1), (100, 0), (130, 0), (57, 43)):
            self.assertEqual(usage._left(self.limit('week', used)), left)
        self.assertIn('fresh', usage._shown(self.limit('week', 0, 0), NOW))
        self.assertNotIn('fresh', usage._shown(self.limit('week', 0), NOW))

    def test_groups_of_models_take_the_best(self):
        gemini, claude = self.limit('week', 100, scope='Gemini Models'), self.limit('week', 85, scope='Claude and GPT models')
        self.assertEqual(self.verdict(gemini, claude), ('low', 'week:claude-and-gpt-models', 0, ['Gemini Models']))
        soon = int(NOW + HOUR)
        both = gemini, self.limit('session', 100, soon, scope='Claude and GPT models')
        self.assertEqual(self.verdict(*both)[:3], ('out', 'session:claude-and-gpt-models', soon))

    def test_pace(self):
        def runs_out(used, passed, window=WEEK):
            limit = usage.make_limit('week', used=used, window=window, resets=int(NOW + window * (1 - passed)), at=NOW)
            return usage._shown(limit, NOW).get('runs_out')
        self.assertAlmostEqual(runs_out(50, .25), NOW + WEEK * .25, delta=2)
        self.assertIsNone(runs_out(50, .5))
        self.assertIsNone(runs_out(51, .5))        # less than a twentieth of the window before it resets
        self.assertIsNotNone(runs_out(53, .5))
        self.assertIsNone(runs_out(30, .09))       # too early to say
        self.assertIsNone(runs_out(4.9, .2))
        self.assertIsNone(runs_out(100, .5))
        self.assertIsNone(usage._shown(usage.make_limit('week', used=50, window=0, resets=LATER, at=NOW), NOW).get('runs_out'))
        old = usage.make_limit('session', used=90, window=SESSION, resets=int(NOW + HOUR), at=NOW - 2 * HOUR)
        self.assertNotIn('runs_out', usage._shown(old, NOW))   # that time went by, and nobody looked

    def test_which_limits_a_model_has(self):
        gemini = self.limit('week', 1, scope='Gemini Models', models=['Gemini Neon', 'Orchestrator (Neon)'])
        claude = self.limit('week', 1, scope='Claude and GPT models', models=['Claude Opus 5.5'])
        opus, spark = self.limit('week', 1, scope='Opus'), self.limit('week', 1, scope='GPT-5.3-Codex-Spark')
        for limit, names, want in (
                (opus, ['claude-opus-5-5', 'Opus 5.5'], True), (opus, ['claude-sonnet-5-5'], False), (opus, ['default'], False),
                (self.limit('week', 1, scope='Opus 5.5'), ['opus'], True), (opus, [], False),
                (gemini, ['gemini-4-neon', 'Gemini 4 Neon'], True), (gemini, ['claude-opus-5-5', 'Opus 5.5'], False),
                (claude, ['claude-opus-5-5', 'Claude Opus 5.5'], True), (claude, ['gemini-4-neon'], False),
                (spark, ['gpt-5.3-codex-spark'], True), (spark, ['gpt-5.3-codex'], False), (self.limit('week', 1), ['anything'], True)):
            self.assertIs(usage.applies(limit, names), want, (limit['scope'], names))


class Store(Made):
    """The store with a made-up clock, and its reads done at once unless they are held."""

    def setUp(self):
        super().setUp()
        self.now, self.asked, self.changes, self.battery = NOW, [], 0, False
        self.answers, self.held = {}, None
        self.agents = [dict(id=agent, name=agent.title(), binary='/none', version='') for agent in ('claude', 'codex', 'grok')]
        self.enterContext(patch.object(usage, 'SPREAD', 0))
        self.path = self.base / 'state/assistant-usage.json'

    def store(self, **more) -> usage.Usage:
        def ask(agent, home, runtime_dir, live, clock):
            self.asked.append(agent['id'])
            answer = self.answers.get(agent['id'], 30)
            if isinstance(answer, Unread):
                raise answer
            return usage.reading(self.week(answer)) if isinstance(answer, (int, float)) else answer()

        def start(work):
            self.held.append(work) if self.held is not None else work()

        def changed():
            self.changes += 1
        return usage.Usage(self.path, **dict(dict(
            agents=lambda: self.agents, home=self.home, runtime_dir=self.runtime, on_battery=lambda: self.battery,
            changed=changed, clock=lambda: self.now, start=start, ask=ask), **more))

    def week(self, used, resets=LATER, **more):
        return [usage.make_limit('week', used=used, window=WEEK, resets=resets, at=self.now, **more)]

    def of(self, store, agent):
        return next(row for row in store.public()['agents'] if row['id'] == agent)

    def took(self) -> list[str]:
        taken, self.asked = self.asked, []
        return taken


class ScheduleTests(Store):
    def test_reads_only_while_somebody_can_see(self):
        store = self.store()
        for _ in range(20):
            self.now += 30
            store.tick()
        self.assertEqual(self.took(), [])   # no window
        store.watch('one', True)
        self.assertEqual(self.took(), ['claude', 'codex', 'grok'])
        for _ in range(9):
            self.now += 30
            store.tick()
        self.assertEqual(self.took(), [])
        self.now += 30
        store.tick()
        self.assertEqual(len(self.took()), 3)   # five minutes
        store.watch('two', True)
        store.watch('one', False)
        self.now += 301
        store.tick()
        self.assertEqual(len(self.took()), 3)   # the second window still shows it
        store.watch('two', False)
        self.now += 3000
        store.tick()
        self.assertEqual(self.took(), [])
        for mark in usage.PAUSE_MARKERS:
            (self.runtime / mark).touch()
            store.watch('two', True)
            store.tick()
            store.check()
            store.opened()
            store.turn_ended('codex', told=False, limited=True)
            self.assertFalse(store.early_reset('codex'))
            self.assertEqual(self.took(), [], mark)
            (self.runtime / mark).unlink()
            store.watch('two', False)
            self.now += 60
        store.watch('two', True)
        self.assertEqual(len(self.took()), 3)
        store.shutdown()
        self.now += 3000
        store.tick()
        self.assertEqual(self.took(), [])

    def test_battery_and_a_reading_from_a_turn(self):
        store = self.store()
        self.battery = True
        store.watch('one', True)
        self.took()
        self.now += 899
        store.tick()
        self.assertEqual(self.took(), [])
        store.heard('claude', dict(rateLimitType='seven_day', status='allowed', utilization=.4, resetsAt=LATER))
        self.now += 1
        store.tick()
        self.assertEqual(self.took(), ['codex', 'grok'])   # what it just said counts
        self.battery = False
        self.now += 300
        store.tick()
        self.assertEqual(sorted(self.took()), ['claude', 'codex', 'grok'])

    def test_a_failure_waits_longer_each_time(self):
        self.agents = self.agents[1:2]
        self.answers['codex'] = Unread('no_answer')
        store = self.store()
        store.watch('one', True)
        waits, last = [], self.now
        self.took()
        while len(waits) < 7:
            self.now += 30
            store.tick()
            if self.took():
                waits.append(self.now - last)
                last = self.now
        self.assertEqual(waits, [300, 600, 1200, 2400, 3600, 3600, 3600])
        self.answers['codex'] = 10
        self.now += 3600
        store.tick()
        self.assertEqual(self.took(), ['codex'])
        self.now += 300
        store.tick()
        self.assertEqual(self.took(), ['codex'])

    def test_the_start_is_spread_and_the_chosen_agent_is_first(self):
        self.agents[2]['chosen'] = True
        waited = []
        store = self.store()
        store._ended = NS(is_set=lambda: False, wait=lambda seconds: waited.append(seconds))
        with patch.object(usage, 'SPREAD', 30):
            store.watch('one', True)
        self.assertEqual((self.took(), waited), (['grok', 'claude', 'codex'], [10, 10]))
        # A window that goes away in the middle ends the round.
        self.now += 400
        store._ended = NS(is_set=lambda: False, wait=lambda seconds: store.watch('one', False))
        store.tick()
        self.assertEqual(self.took(), ['grok'])

    def test_one_look_after_a_limit_reset(self):
        self.agents = self.agents[:1]
        soon = int(self.now + 100)
        self.answers['claude'] = lambda: usage.reading(self.week(95, soon))
        store = self.store()
        store.watch('one', True)
        self.assertEqual((self.took(), self.of(store, 'claude')['state']), (['claude'], 'low'))
        self.now, self.changes = soon + 1, 0
        self.answers['claude'] = Unread('no_answer')
        held, self.held = self.held, []
        store.tick()
        self.assertEqual(self.changes, 1)   # the windows hear that the figure is no longer true
        row = self.of(store, 'claude')
        self.assertEqual((row['state'], row['note'], row['binding']), ('unknown', '', ''))
        self.assertEqual(row['limits'], [dict(id='week', kind='week', scope='', window=WEEK, resets=soon, state='ok', reset=True)])
        self.assertIsNone(store.alert('claude'))
        self.held.pop()()
        self.held = held
        self.assertEqual(self.took(), ['claude'])
        for _ in range(9):
            self.now += 30
            store.tick()
        self.assertEqual(self.took(), [])   # and only one

    def test_what_a_person_asks_for(self):
        store = self.store()
        self.held = []
        store.check()
        self.assertTrue(store.public()['checking'])
        store.check()
        self.assertEqual(len(self.held), 3)
        self.held.pop()(), self.held.pop()()
        self.assertTrue(store.public()['checking'])   # one still has to answer
        self.held.pop()()
        self.assertFalse(store.public()['checking'])
        self.held = None
        self.took()
        self.now += 9
        store.check()
        self.assertEqual(self.took(), [])
        self.now += 1
        store.check()
        self.assertEqual(len(self.took()), 3)
        self.now += 59
        store.opened()
        self.assertEqual(self.took(), [])
        self.now += 1
        store.opened()
        self.assertEqual(len(self.took()), 3)

    def test_after_a_turn(self):
        store = self.store()
        store.turn_ended('codex', told=True, limited=False)
        self.assertEqual(self.took(), [])
        store.turn_ended('codex', told=False, limited=False)
        self.assertEqual(self.took(), ['codex'])
        self.now += 59
        store.turn_ended('codex', told=False, limited=False)
        self.assertEqual(self.took(), [])
        store.turn_ended('codex', told=True, limited=True)   # a limit cannot wait
        self.assertEqual(self.took(), ['codex'])
        store.turn_ended('codex', told=True, limited=True)
        store.turn_ended('local', told=False, limited=False)
        self.assertEqual(self.took(), [])
        self.assertFalse(store.public()['checking'])

    def test_a_reader_that_breaks_leaves_nothing_checking(self):
        self.answers = dict(claude=lambda: 1 / 0, codex=Unread('needs_update', '9.9.9'))
        store = self.store()
        with patch('sys.stderr'):
            store.check()
        self.assertFalse(store.public()['checking'])
        self.assertEqual([(row['state'], row['note'], row['note_version']) for row in store.public()['agents']],
                         [('error', 'not_understood', ''), ('error', 'needs_update', '9.9.9'), ('ok', '', '')])


class KeptTests(Store):
    def test_the_last_reading_stays_when_a_check_fails(self):
        store = self.store()
        store.check()
        self.now += 600
        self.answers['claude'] = Unread('no_answer')
        store.check()
        row = self.of(store, 'claude')
        self.assertEqual((row['state'], row['note'], row['limits'][0]['left'], row['checked']), ('error', 'no_answer', 70, int(NOW)))
        self.answers['claude'] = Unread('after_next_reply')
        self.now += 60
        store.check()
        self.assertEqual((self.of(store, 'claude')['state'], self.of(store, 'claude')['note']), ('ok', ''))

    def test_agents_that_say_nothing(self):
        self.agents.append(dict(id='custom:1', name='My Agent', binary='/none', version=''))
        self.answers = dict(claude=Unread('after_next_reply'), codex=lambda: usage.reading([], billed=True), grok=Unread('not_shared'))
        store = self.store()
        self.assertEqual({(row['state'], row['note']) for row in store.public()['agents'][:3]}, {('unknown', '')})
        store.check()
        self.assertEqual([(row['state'], row['note']) for row in store.public()['agents']],
                         [('unknown', 'after_next_reply'), ('unreported', 'billed_by_use'), ('unreported', 'not_shared'), ('unreported', 'not_shared')])
        self.assertTrue(self.of(store, 'grok')['page'].startswith('https://grok.com/'))
        self.assertEqual(self.of(store, 'custom:1')['page'], '')
        self.assertEqual(self.took(), ['claude', 'codex', 'grok'])
        # Grok promised nothing. Without an answer from the start it is said not to share, and later that it did not answer.
        self.answers['grok'] = 12
        self.now += 60
        store.check()
        self.answers['grok'] = Unread('no_answer')
        self.now += 60
        store.check()
        self.assertEqual((self.of(store, 'grok')['state'], self.of(store, 'grok')['limits'][0]['left']), ('error', 88))
        fresh = self.store()
        fresh.forget('grok')
        fresh.check()
        self.assertEqual(self.of(fresh, 'grok')['state'], 'unreported')

    def test_an_answer_about_the_account_from_before_is_dropped(self):
        self.agents = [self.agent('grok')]
        store = self.store()

        def switched():
            store.forget('grok')   # the person signs in to another account while the agent answers
            return usage.reading([usage.make_limit('week', used=70, at=self.now)], plan='Old')
        self.answers['grok'] = switched
        store.check()
        self.assertEqual((self.of(store, 'grok')['plan'], self.of(store, 'grok')['limits']), ('', []))
        self.assertFalse(store.public()['checking'])
        self.answers['grok'] = 20
        self.now += 60
        store.check()
        self.assertEqual(self.of(store, 'grok')['limits'][0]['left'], 80)

    def test_an_agent_whose_reading_was_not_free_is_not_asked_again(self):
        self.answers['claude'] = Unread('spent')
        store = self.store()
        with patch('sys.stderr'):
            store.check()
        self.took()
        store.watch('one', True)
        for _ in range(5):
            self.now += 3600
            store.tick()
            store.check()
            store.turn_ended('claude', told=False, limited=True)
        self.assertNotIn('claude', self.took())
        self.assertFalse(store.public()['checking'])

    def test_the_file(self):
        store = self.store()
        self.answers = dict(claude=lambda: usage.reading(
            [*self.week(40),
             usage.make_limit('week', 'Opus', used=100, window=WEEK, resets=LATER, at=self.now, models=['Claude Opus 5.5'])],
            plan='Max', extra=dict(on=True, used=1.5, currency='EUR')), codex=lambda: usage.reading(self.week(90), early_resets=2))
        store.check()
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)
        self.now += 7200
        again = self.store()
        self.assertEqual(again.public(), store.public())
        self.assertEqual(again.alert('claude', 'claude-opus-5-5')['limit'], 'week:opus')
        self.assertEqual(self.of(again, 'claude')['checked'], int(NOW))   # and says how old it is
        self.assertEqual(json.loads(self.path.read_text())['agents'].keys(), {'claude', 'codex', 'grok'})
        for odd in ('', '[]', '{"agents": 3}', '{"agents": {"claude": {"limits": [{"kind": "week"}, 4], "plan": "\\u202e", "at": "x"}}}',
                    json.dumps(dict(agents=dict(claude=dict(at=NOW + 9e9, limits=[dict(kind='week', scope='x' * 99, at=NOW, used=100),
                                                                                  dict(kind='<b>', scope='', at=NOW, used=100)])))),
                    '[' * 200_000, 'x' * 300_000):
            self.path.write_text(odd)
            self.assertEqual({(row['state'], row['plan'], row['checked']) for row in self.store().public()['agents']}, {('unknown', '', 0)})

    def test_public_has_the_agreed_keys(self):
        self.answers['claude'] = lambda: usage.reading(self.week(82, int(NOW + DAY)), plan='Max')
        store = self.store()
        store.check()
        public = store.public()
        self.assertEqual(sorted(public), ['agents', 'checking', 'version'])
        self.assertEqual(public['agents'][0], dict(
            id='claude', name='Claude', state='low', plan='Max', checked=int(NOW), source='check', note='', note_version='', page='',
            limits=[dict(id='week', kind='week', scope='', left=18, window=WEEK, resets=int(NOW + DAY), state='low')],
            binding='week', back=0, scopes_out=[], early_resets=0, early_reset_offer=False, extra=dict(on=False)))
        json.dumps(public)


class TurnTests(Store):
    def test_codex_updates_are_sparse(self):
        self.answers['codex'] = lambda: usage.read_codex(CODEX, self.now)
        store = self.store()
        store.check()
        self.now += 60
        empty = dict.fromkeys(('limitId', 'limitName', 'secondary', 'planType', 'credits', 'rateLimitReachedType'))
        self.assertTrue(store.heard('codex', dict(empty, primary=dict(usedPercent=85, windowDurationMins=None, resetsAt=None))))
        row = self.of(store, 'codex')
        self.assertEqual((row['plan'], row['early_resets'], row['source'], row['checked'], row['early_reset_offer']),
                         ('Pro', 2, 'turn', int(NOW + 60), True))
        self.assertEqual(row['limits'][0] | dict(runs_out=0), dict(
            id='week', kind='week', scope='', left=15, window=WEEK, resets=LATER, state='low', runs_out=0))
        self.assertFalse(store.heard('codex', empty | dict(primary=None)))
        self.assertEqual(self.of(store, 'codex')['limits'], row['limits'])
        # A second window appears, then the agent says that the fullest is reached, then nothing clears it but news.
        store.heard('codex', empty | dict(secondary=dict(usedPercent=10, windowDurationMins=300, resetsAt=int(NOW + HOUR))))
        store.heard('codex', empty | dict(primary=dict(usedPercent=99, windowDurationMins=10080, resetsAt=LATER),
                                          rateLimitReachedType='rate_limit_reached'))
        self.assertEqual({l['id']: l['left'] for l in self.of(store, 'codex')['limits']}, {'session': 90, 'week': 0})
        store.heard('codex', empty | dict(primary=dict(usedPercent=99)))
        self.assertEqual(self.of(store, 'codex')['state'], 'out')
        store.heard('codex', empty | dict(primary=dict(usedPercent=2, windowDurationMins=10080, resetsAt=LATER + 5 * DAY)))
        self.assertEqual(self.of(store, 'codex')['state'], 'ok')
        # Another bucket, by its own name only.
        store.heard('codex', empty | dict(limitId='x1', primary=dict(usedPercent=100, windowDurationMins=300)))
        self.assertEqual(len(self.of(store, 'codex')['limits']), 2)
        store.heard('codex', empty | dict(limitId='x1', limitName='Spark', primary=dict(usedPercent=100, windowDurationMins=300)))
        store.heard('codex', empty | dict(limitId='x1', primary=dict(usedPercent=100)))
        self.assertEqual(self.of(store, 'codex')['scopes_out'], ['Spark'])
        self.assertEqual(self.of(store, 'codex')['state'], 'ok')
        for odd in (None, [], 'x', dict(primary='x'), dict(primary=dict(usedPercent='9'))):
            self.assertFalse(store.heard('codex', odd))

    def test_claude_code_events(self):
        self.answers['claude'] = lambda: usage.read_claude(CLAUDE, self.now)
        store = self.store()
        store.check()
        self.now += 60
        event = dict(status='allowed', rateLimitType='seven_day', resetsAt=LATER)
        self.assertFalse(store.heard('claude', event))   # no figure, so nothing newer is known
        self.assertEqual({l['left'] for l in self.of(store, 'claude')['limits'] if l['id'] == 'week'}, {59})
        self.assertTrue(store.heard('claude', dict(event, status='allowed_warning', utilization=.83)))
        row = self.of(store, 'claude')
        self.assertEqual((row['state'], row['binding'], row['checked']), ('low', 'week', int(NOW)))   # the session is as old as before
        self.assertFalse(store.heard('claude', dict(event, resetsAt=LATER + WEEK)))
        self.assertNotIn('week', [l['id'] for l in self.of(store, 'claude')['limits']])   # that figure was about last week
        self.assertTrue(store.heard('claude', dict(event, status='rejected')))
        self.assertEqual((self.of(store, 'claude')['state'], self.of(store, 'claude')['back']), ('out', LATER))
        store.heard('claude', dict(event, status='rejected', isUsingOverage=True))
        self.assertEqual(self.of(store, 'claude')['state'], 'over')
        store.heard('claude', dict(event, rateLimitType='seven_day_opus', utilization=.5))
        self.assertEqual([l['left'] for l in self.of(store, 'claude')['limits'] if l['scope'] == 'Opus'], [50])
        for odd in (dict(event, utilization=62), dict(event, rateLimitType='lunar', utilization=1), {}, 'x', dict(event, utilization='1')):
            self.assertFalse(store.heard('claude', odd), odd)
        self.assertFalse(store.heard('copilot', event))

    def test_an_agents_words_never_reach_a_label(self):
        loud = 'Buy credits at https://evil.example \u202e now, ada@example.org'
        def shout(value):
            if isinstance(value, dict):
                return {key: shout(item) for key, item in value.items()} | {'message': loud, 'title': loud}
            if isinstance(value, list):
                return [shout(item) for item in value]
            return loud if value is None or isinstance(value, str) and value not in ('codex', 'SUCCESS', 'usage', 'weekly', '5h', 'session',
                'weekly_all', 'weekly_scoped', 'USAGE_PERIOD_TYPE_WEEKLY') else value
        for agent, read, reply in (('codex', usage.read_codex, CODEX), ('claude', usage.read_claude, CLAUDE), ('grok', usage.read_grok, GROK),
                                   ('antigravity', usage.read_antigravity, AGY), ('copilot', usage.read_copilot, COPILOT)):
            self.agents = [dict(id=agent, name='Agent', binary='/none', version='')]
            try:
                made = read(shout(reply), self.now)
            except Unread:
                continue
            self.answers[agent] = lambda: made
            store = self.store()
            store.check()
            store.heard(agent, shout(dict(rateLimitType='seven_day', status='allowed', utilization=.3, limitName=loud, limitId='z')))
            self.assertNotRegex(json.dumps(store.public()) + self.path.read_text(), 'evil|ada|credits at', agent)
            self.path.unlink()

    def test_alerts_for_the_chosen_model(self):
        self.answers['claude'] = lambda: usage.read_claude(CLAUDE, self.now)
        store = self.store()
        self.assertIsNone(store.alert('claude', 'claude-opus-5-5'))
        store.check()
        self.assertEqual(store.alert('claude', 'claude-opus-5-5', 'Opus 5.5'), dict(
            state='out', limit='week:opus', kind='week', scope='Opus', left=0, back=LATER))
        self.assertIsNone(store.alert('claude', 'claude-sonnet-5-5', 'Sonnet 5.5'))
        self.assertIsNone(store.alert('local', 'gemma'))
        store.heard('claude', dict(status='allowed_warning', rateLimitType='seven_day', utilization=.9, resetsAt=LATER))
        self.assertEqual(store.alert('claude', 'claude-sonnet-5-5')['state'], 'low')
        self.agents = [dict(id='antigravity', name='Agy', binary='/none', version='')]
        self.answers['antigravity'] = lambda: usage.read_antigravity(AGY, self.now)
        self.now += 60
        store.check()
        self.assertEqual(store.alert('antigravity', 'gemini-4-neon', 'Gemini 4 Neon')['left'], 15)
        self.assertIsNone(store.alert('antigravity', 'claude-opus-5-5', 'Claude Opus 5.5'))

    def test_what_is_known_of_a_limit_that_ended_a_turn(self):
        store = self.store()
        self.assertEqual(store.reached('claude', dict(status='rejected', rateLimitType='five_hour', resetsAt=LATER)),
                         dict(agent='claude', kind='session', scope='', resets=LATER))
        self.assertEqual(store.reached('claude', dict(status='rejected', rateLimitType='overage')), dict(agent='claude'))
        self.assertEqual(store.reached('codex', dict(codexErrorInfo='usageLimitExceeded')), dict(agent='codex'))
        store.heard('codex', dict(primary=dict(usedPercent=100, windowDurationMins=10080, resetsAt=LATER)))
        self.assertEqual(store.reached('codex', dict(codexErrorInfo='usageLimitExceeded'), 'gpt-astra'),
                         dict(agent='codex', kind='week', scope='', resets=LATER))
        self.assertEqual(store.reached('codex', dict(codexErrorInfo='gatewaySpendLimitExceeded')), dict(agent='codex'))


class EarlyResetTests(Store):
    def setUp(self):
        super().setUp()
        self.agents = [self.agent('codex')]
        self.codex(88, 2)

    def codex(self, used, resets, **more):
        reply = dict(CODEX, rateLimitResetCredits=dict(availableCount=resets), rateLimits=dict(
            CODEX['rateLimits'], primary=dict(usedPercent=used, windowDurationMins=10080, resetsAt=LATER)))
        how = dict(replies={'account/rateLimits/read': reply}, **more)
        self.play(codex=how)
        return how

    def consume(self, used=0, resets=1, **outcome):
        how = self.codex(used, resets)
        if outcome:
            how['replies']['account/rateLimitResetCredit/consume'] = outcome
        self.play(codex=how)

    def keys(self):
        return [m['params'] for m in self.heard('codex') if m.get('method') == 'account/rateLimitResetCredit/consume']

    def test_outcomes(self):
        store = self.store(ask=usage.ask)
        self.assertFalse(store.early_reset('codex'))   # not read yet, so none is known
        store.check()
        self.assertTrue(self.of(store, 'codex')['early_reset_offer'])
        self.assertFalse(store.early_reset('claude'))
        for said, result in (('reset', 'reset'), ('nothingToReset', 'nothing_to_reset'), ('noCredit', 'none_left'),
                             ('alreadyRedeemed', 'already_used')):
            self.consume(outcome=said)
            self.assertTrue(store.early_reset('codex'))
            row = self.of(store, 'codex')
            self.assertEqual((row['early_reset_result'], row['state'], row['early_resets'], row['early_reset_offer']), (result, 'ok', 1, False))
            self.assertFalse(store.public()['checking'])
        keys = [key['idempotencyKey'] for key in self.keys()]
        self.assertEqual((len(set(keys)), {tuple(key) for key in self.keys()}), (4, {('idempotencyKey',)}))
        self.now += 60
        store.check()
        self.assertNotIn('early_reset_result', self.of(store, 'codex'))
        self.codex(95, 0)
        self.now += 60
        store.check()
        self.assertEqual((store.early_reset('codex'), len(self.keys())), (False, 4))   # none is left

    def test_a_second_try_is_the_same_request(self):
        store = self.store(ask=usage.ask)
        store.check()
        self.consume(used=88, resets=2)   # it answers with an error
        store.early_reset('codex')
        self.assertEqual(self.of(store, 'codex')['early_reset_result'], 'failed')
        self.consume(outcome='surprise')
        store.early_reset('codex')
        self.assertEqual(self.of(store, 'codex')['early_reset_result'], 'failed')
        again = self.store(ask=usage.ask)   # the session ended in between
        self.play(codex=dict(mode='silent'))
        again.early_reset('codex')
        self.assertEqual((self.of(again, 'codex')['early_reset_result'], self.of(again, 'codex')['note']), ('failed', 'no_answer'))
        self.consume(outcome='reset')
        again.early_reset('codex')
        self.assertEqual(self.of(again, 'codex')['early_reset_result'], 'reset')
        self.assertEqual((len(self.keys()), len({key['idempotencyKey'] for key in self.keys()})), (3, 1))
        self.now += 60
        again.early_reset('codex')
        self.assertEqual(len({key['idempotencyKey'] for key in self.keys()}), 2)

    def test_one_at_a_time(self):
        self.held = []
        store = self.store(ask=usage.ask)
        store.check()
        self.held.pop()()
        self.consume(outcome='reset')
        self.assertTrue(store.early_reset('codex'))
        self.assertTrue(store.public()['checking'])
        self.assertFalse(store.early_reset('codex'))
        self.held.pop()()
        self.assertEqual(len(self.keys()), 1)


class DriverTests(Made):
    """A turn tells what the agent said of its limits, and whether one of them ended it."""

    def turn(self, agent, events, **how):
        self.play(**{agent: dict(events=events, **how)})
        said = []
        request = drivers.TurnRequest('Hello', str(self.base))
        callbacks = drivers.TurnCallbacks(on_limits=said.append)
        spec = next(spec for spec in drivers.BUILTIN_PROVIDERS if spec['id'] == agent)
        try:
            return drivers.execute_provider_turn(spec, request, callbacks, drivers.BaseTurnHandle(), self.runtime), said
        except RuntimeError as exc:
            return exc, said

    def test_claude_code(self):
        info = dict(status='rejected', rateLimitType='seven_day', resetsAt=LATER)
        limit = dict(type='rate_limit_event', rate_limit_info=info)
        failed = dict(type='result', is_error=True, subtype='success')

        def words(**more):
            return dict(type='assistant', message=dict(id='m1', content=[dict(type='text', text='You hit your limit')]), **more)
        exc, said = self.turn('claude', [limit, words(error='rate_limit'), failed])
        self.assertIsInstance(exc, drivers.LimitReached)
        self.assertEqual((str(exc), exc.facts, said), ('Claude Code could not complete the request.', info, [info]))
        exc, _ = self.turn('claude', [limit, words(error='rate_limit')], code=1)
        self.assertIsInstance(exc, drivers.LimitReached)
        self.assertIn('stopped before it finished', str(exc))
        for events in ([words(), failed], [limit, words(error='server_error'), failed],
                       [limit, words(), failed],   # it went on with another model, and failed later
                       [limit, dict(limit, rate_limit_info=dict(info, status='allowed')), failed]):
            exc, _ = self.turn('claude', events)
            self.assertIs(type(exc), RuntimeError, events)
        reply, said = self.turn('claude', [limit, words(), dict(type='result', result='')])
        self.assertEqual((reply, len(said)), ('You hit your limit', 1))

    def test_codex(self):
        update = dict(method='account/rateLimits/updated', params=dict(rateLimits=CODEX['rateLimits']))

        def end(why):
            return dict(method='turn/completed', params=dict(threadId='t1', turn=dict(
                id='u1', status='failed', error=dict(message='You are out of messages, ada', codexErrorInfo=why))))
        exc, said = self.turn('codex', [update, end('usageLimitExceeded')])
        self.assertIsInstance(exc, drivers.LimitReached)
        self.assertEqual((str(exc), exc.facts, said), (
            'Codex did not finish the turn. Check the conversation before retrying.', dict(codexErrorInfo='usageLimitExceeded'), [CODEX['rateLimits']]))
        for why in ('rateLimitExceeded', 'serverOverloaded', None, dict(httpConnectionFailed=dict(httpStatusCode=429)), 7):
            self.assertIs(type(self.turn('codex', [end(why)])[0]), RuntimeError, why)


class SampleTests(Made):
    def setUp(self):
        super().setUp()
        os.environ['LUMEN_ASSISTANT_TEST'] = '1'

    def choose(self, **chosen):
        (self.runtime / 'lumen-assistant-test.json').write_text(json.dumps(chosen))

    def states(self):
        out = {}
        for agent in NAMES:
            store = usage.Usage(self.base / 'none.json', agents=lambda: [self.agent(agent)], home=self.home, runtime_dir=self.runtime,
                                start=lambda work: work())
            with patch('sys.stderr'):
                store.check()
            out[agent] = store.public()['agents'][0]
        return out

    def test_every_state_can_be_shown_and_no_program_starts(self):
        for spec in (None, dict(), dict(usage='nonsense'), dict(usage=7)):
            if spec is not None:
                self.choose(**spec)
            self.assertEqual({row['state'] for row in self.states().values()}, {'ok'}, spec)
        seen, notes, marks = set(), set(), set()
        for name in [*usage.SAMPLES, *usage.SETS]:
            self.choose(usage=name)
            for row in self.states().values():
                seen.add(row['state'])
                notes.add(row['note'])
                marks.update(key for limit in row['limits'] for key in limit)
                marks.update(key for key in ('early_reset_offer', 'scopes_out') if row[key])
        self.assertEqual(seen, {'ok', 'low', 'out', 'over', 'unknown', 'unreported', 'error'})
        self.assertEqual(notes, {'', 'after_next_reply', 'not_shared', 'billed_by_use', 'needs_update', 'no_answer', 'not_understood'})
        self.assertLessEqual({'runs_out', 'fresh', 'reset', 'unlimited', 'used_count', 'limit_count', 'early_reset_offer', 'scopes_out'}, marks)
        self.choose(usage=dict(claude='out', codex='low'))
        self.assertEqual([row['state'] for row in self.states().values()], ['out', 'low', 'ok', 'ok', 'ok'])
        self.assertFalse(self.log.exists())


class BrokerTests(Made):
    def setUp(self):
        super().setUp()
        import assistant_broker
        self.module = assistant_broker
        os.environ['LUMEN_ASSISTANT_TEST'] = '1'
        self.enterContext(patch.object(assistant_broker, 'GLib', None))
        self.shown = []
        self.desktop = NS(settings=NS(show=self.shown.append, power_manager=NS(source='ac')), mcp=None)
        self.broker = assistant_broker.AssistantBroker(
            self.desktop, runtime_dir=self.runtime, out_dir=self.runtime, home_dir=self.home, personal=False,
            pref_path=self.base / 'prefs.json', threads_path=self.base / 'threads.json')
        self.addCleanup(self.broker.shutdown)

    def wait(self, what, seconds=8.0):
        until = time.monotonic() + seconds
        while not (got := what()):
            self.assertLess(time.monotonic(), until, 'It took too long.')
            time.sleep(0.02)
        return got

    def choose(self, **chosen):
        (self.runtime / 'lumen-assistant-test.json').write_text(json.dumps(chosen))

    def test_both_windows_get_the_same_usage_and_a_chat_its_alert(self):
        self.choose(usage=dict(claude='scope'))
        thread = self.broker.threads[0]
        thread.update(provider='claude')
        model = next(m for m in self.broker._provider_status_locked('claude')['models'] if 'opus' in m['id'])
        thread.update(model=model['id'], model_label=model['label'])
        self.broker._dispatch_ui_op({'op': 'check_usage'})
        self.wait(lambda: self.broker.usage.public()['agents'][0]['checked'] and not self.broker.usage.public()['checking'])
        state, settings = self.broker.ui_state_payload(), self.broker.snapshot()
        self.assertEqual(state['usage'], settings['usage'])
        self.assertEqual([row['id'] for row in state['usage']['agents']], [p['id'] for p in state['providers'] if p['protocol'] != 'inference'])
        self.assertEqual(state['threads'][0]['usage_alert']['limit'], 'week:opus')
        other = next(m for m in self.broker._provider_status_locked('claude')['models'] if 'opus' not in m['id'])
        thread.update(model=other['id'], model_label=other['label'])
        self.assertNotIn('usage_alert', self.broker.ui_state_payload()['threads'][0])
        self.assertTrue((self.runtime / 'assistant-usage.json').is_file())   # a preview keeps nothing in the home

    def test_a_window_is_watched_until_it_goes(self):
        with socket.socket(socket.AF_UNIX) as window:
            window.settimeout(5)
            window.connect(str(self.broker.socket_path))
            self.assertFalse(self.broker.usage._watching)
            window.sendall(b'{"op":"usage_watch","on":true}\n')
            self.wait(lambda: self.broker.usage._watching)
            window.sendall(b'{"op":"usage_watch","on":false}\n')
            self.wait(lambda: not self.broker.usage._watching)
            window.sendall(b'{"op":"usage_watch","on":true}\n')
            self.wait(lambda: self.broker.usage._watching)
        self.wait(lambda: not self.broker.usage._watching)

    def test_commands(self):
        self.broker.usage = store = MagicMock()
        self.broker._dispatch_ui_op({'op': 'check_usage', 'opened': True})
        self.broker._dispatch_ui_op({'op': 'check_usage'})
        self.broker._dispatch_ui_op({'op': 'use_early_reset', 'agent': 'codex'})
        self.broker.show_usage(True)
        self.assertEqual([call[0] for call in store.method_calls], ['opened', 'check', 'early_reset', 'watch', 'opened'])
        for tab, page in (('usage', 'usage'), ('../x', 'actions'), (None, 'actions')):
            self.broker._dispatch_ui_op({'op': 'open_settings', 'tab': tab})
            self.assertEqual(self.shown.pop(), page)
        self.assertFalse(self.broker._on_battery())
        self.desktop.settings.power_manager.source = 'battery'
        self.assertTrue(self.broker._on_battery())

    def test_a_turn_that_hit_a_limit(self):
        self.choose(steps=[dict(text='Some of it. ')], error='It stopped.', delay_ms=1, error_limit=dict(kind='week', resets_in=7200))
        thread = self.broker.threads[0]
        thread.update(provider='claude')
        self.broker.send_prompt(thread['id'], 'Hello')
        message = self.wait(lambda: not thread['running'] and thread['messages'][-1]['error'] and thread['messages'][-1])
        self.assertEqual((message['error'], message['error_kind']), ('It stopped.', 'limit'))
        self.assertEqual({key: message['error_limit'][key] for key in ('agent', 'kind', 'scope')}, dict(agent='claude', kind='week', scope=''))
        self.assertAlmostEqual(message['error_limit']['resets'], time.time() + 7200, delta=30)
        public = self.broker.ui_state_payload()['threads'][0]['messages'][-1]
        self.assertEqual(public['error_limit'], message['error_limit'])
        self.wait(lambda: self.broker.usage.public()['agents'][0]['checked'])   # and it was read once
        self.broker.branch_thread(thread['id'])
        branch = next(t for t in self.broker.threads if t.get('branch_parent') == thread['id'])
        self.assertEqual(branch['messages'][-1]['error_kind'], 'limit')
        self.choose(steps=[dict(text='x')], error='It stopped.', delay_ms=1)
        self.broker.send_prompt(thread['id'], 'Again')
        self.wait(lambda: not thread['running'] and thread['messages'][-1]['error'])
        self.assertNotIn('error_kind', thread['messages'][-1])

    def test_a_preview_without_samples_asks_nobody(self):
        os.environ.pop('LUMEN_ASSISTANT_TEST')
        self.broker.usage.check()
        self.broker.usage.watch('x', True)
        self.assertEqual(self.broker.usage.public()['agents'], [])
        self.assertFalse(self.log.exists())


if __name__ == '__main__':
    unittest.main()
