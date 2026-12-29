# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive System Settings -> Actions & AI -> Usage, as desktop/usage-ui-test runs it.

The shell's side is hand-written state on the private socket. The words themselves are held to
desktop/usage-cards-test.m; this covers the page: every state's picture, the keyboard, what is spoken, and that
news which changes nothing moves nothing.
"""
from __future__ import annotations

import hashlib
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/usage-ui-test')
import testenv
testenv.isolate(integration=True)

from settings_ui_driver import OUT, Driver  # noqa: E402
from usage_samples import DAY, agent, limit, samples, usage  # noqa: E402

import gi  # noqa: E402
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi  # noqa: E402

MIRRORED = bool(os.environ.get('ROW_NOTES_RTL'))
WHOLE = os.environ.get('LUMEN_TEST_APPEARANCE') != 'dark' and not MIRRORED
CHECK, WATCH = 'assistant.usage.check', 'assistant.usage.watch'


class Page:
    def __init__(self, d, *agents, **more):
        self.d, self.reading, self.more = d, usage(*agents), dict(dict(page=17, tab=5), **more)
        self.first = self.show()
        self.more = {key: value for key, value in self.more.items() if key not in ('page', 'tab')}

    def show(self, *agents, checking=None, **more):
        if agents:
            self.reading = usage(*agents, checking=self.reading['checking'])
        if checking is not None:
            self.reading = dict(self.reading, checking=checking)
        self.more.update(more)
        return self.d.push({}, assistant=dict(usage=self.reading), **self.more)

    def cards(self):
        """The panels of the cards and what each says, in reading order."""
        return [node for node in self.d.nodes() if node.get_role() == Atspi.Role.PANEL and '. ' in node.get_name()]

    def meters(self):
        return [node.get_name() for node in self.d.nodes() if node.get_role() == Atspi.Role.LEVEL_BAR]


def pixels(d):
    """The window as it is, without the insertion point: nothing on this page has one."""
    return hashlib.sha256(subprocess.check_output(['import', '-window', d.window, 'rgb:-'])).hexdigest()


def mix():
    s = samples()
    return s['out'], s['low'], s['groups'], s['requests'], s['silent']


def check_mix(d):
    page = Page(d, *mix())
    assert [WATCH, True] in page.first and [CHECK, ''] not in page.first, page.first    # the service reads what is old by itself
    d.shot('mix')
    names = d.names()
    summary = next(name for name in names if name.startswith('Claude Code is used up until'))
    assert 'OpenAI Codex is running low.' in summary and 'Google Antigravity and GitHub Copilot have room.' in summary, summary
    cards = [node.get_name() for node in page.cards()]
    # The order of Accounts, whatever their state.
    assert [name.split(',')[0] for name in cards] == ['Claude Code', 'OpenAI Codex', 'Google Antigravity', 'GitHub Copilot', 'Field Agent'], cards
    assert cards[0].startswith('Claude Code, Pro plan, Used up. This session’s limit is used up. Back '), cards[0]
    assert 'Running low' in cards[1] and '2 early resets available.' in cards[1] and cards[1].endswith('Checked 2 minutes ago.'), cards[1]
    # Each limit is one stop that says one sentence.
    meters = page.meters()
    assert len(meters) == 8 and meters[0].startswith('Session, used up, resets '), meters
    assert any(name.startswith('This month, 29% left, 212 of 300 requests used, resets ') for name in meters), meters
    assert 'Session, Gemini Models, 100% left, not used yet' in meters, meters
    d.resize(872, 640)
    d.shot('mix-window')
    print('Usage: the summary, the cards in the order of Accounts and one spoken sentence for each limit')


def check_states(d):
    page = Page(d, samples()['plenty'])
    d.resize(872, 420)
    for name, one in samples().items():
        page.show(one)
        d.shot('state-' + name)
        cards = page.cards()
        assert len(cards) == 1, (name, d.names())
        said, box = cards[0].get_name(), cards[0].get_extents(Atspi.CoordType.WINDOW)
        assert '(null)' not in said and 'nil' not in said.split(), said
        meters = page.meters()
        known = [row for row in one['limits'] if row.get('left') is not None and not 0 < row['resets'] < time.time()]
        assert len(meters) == (6 if name == 'many' else len(known)) - (name == 'many'), (name, meters)
        assert box.height > 60, (name, box.height)
    print('Usage: every state has its picture, and only a known amount has a meter')


def check_keyboard(d):
    s = samples()
    page = Page(d, s['many'], s['low'], s['silent'])
    page.show()
    d.goto('usage')
    d.focused('Check Again')
    assert d.press('Return') == [[CHECK, '']], d.last
    d.key('Tab')
    d.focused('Show 4 More Limits')
    before = len(page.meters())
    d.key('space')
    assert len(page.meters()) == before + 4, page.meters()
    d.focused('Show Fewer Limits')
    # The next reading does not fold it again.
    page.show(dict(s['many'], checked=int(time.time())), s['low'], s['silent'])
    d.focused('Show Fewer Limits')
    d.shot('many-open')
    d.key('space')
    assert len(page.meters()) == before
    d.key('Tab')
    d.focused('Use Early Reset…')
    d.key('Tab')
    d.focused('Open Usage Page')
    assert d.press('space') == [], d.last        # it opens the browser, and the shell has nothing to do with it
    assert Path(OUT, 'opened.log').read_text().split() == ['https://example.com/usage']
    d.key('shift+Tab')
    d.focused('Use Early Reset…')
    d.goto('early reset')
    d.focused('Use Early Reset…')
    print('Usage: Tab reaches every control in reading order, and an opened list stays open')


def check_steady(d):
    """The page is redrawn every few seconds by news that is about something else."""
    s = samples()
    many = [s['many'], s['groups'], s['low'], s['plenty'], s['requests']]
    page = Page(d, *many)
    d.resize(872, 500)
    d.goto('early reset')
    time.sleep(0.8)
    before, at = pixels(d), d.frame('usage.reset.codex')
    for _ in range(4):
        page.show()
    assert pixels(d) == before and d.frame('usage.reset.codex') == at, 'the same reading changed the page'
    d.focused('Use Early Reset…')
    # Newer, but nothing a person could tell apart.
    page.show(*(dict(one, checked=one['checked'] + 1) for one in many))
    assert pixels(d) == before, 'a reading a second newer changed the page'
    # A new figure for one agent: the focus and the place on the page stay.
    many[2] = dict(many[2], limits=[limit('week', 11, 4 * DAY)])
    page.show(*many)
    d.focused('Use Early Reset…')
    assert any('11% left' in name for name in page.meters()) and d.frame('usage.reset.codex')[0] == at[0], page.meters()
    assert pixels(d) != before
    print('Usage: the same news leaves the page as it was, and a new figure keeps the focus and the place')


def check_again(d):
    page = Page(d, *mix())
    keys = ['usage.check', 'usage.card.claude', 'usage.card.codex', 'usage.card.antigravity', 'usage.card.copilot']
    at = [d.frame(key) for key in keys]
    assert [CHECK, ''] in d.click('usage.check'), d.last
    d.goto('usage limits')      # and by keyboard, which it keeps
    d.focused('Check Again')
    assert [CHECK, ''] in d.press('space'), d.last
    page.show(checking=True)
    time.sleep(0.6)     # an indicator waits a moment, so that a quick answer shows none
    d.shot('checking')
    assert [d.frame(key) for key in keys] == at, 'checking moved the cards'
    assert 'Checking…' in d.names(), d.names()
    assert [CHECK, ''] not in d.click('usage.check'), 'pressed again while it checks'
    d.focused('Checking…')
    page.show(checking=False)
    assert [d.frame(key) for key in keys] == at
    d.focused('Check Again')
    # Nothing was read before: the card says that it is being read.
    page.show(samples()['unread'], checking=True)
    assert any('Checking now.' in node.get_name() for node in page.cards()), d.names()
    # Leaving the tab, or the window, tells the shell that nobody looks any more.
    assert [WATCH, False] in d.push({}, page=2, idle=1, lock=1), d.last
    print('Usage: Check Again works in place, once at a time, and the shell hears when nobody looks')


def check_reset(d):
    s = samples()
    page = Page(d, s['plenty'], s['low'])
    d.click('usage.reset.codex')
    d.shot('reset-sheet')
    names = d.names()
    assert 'Use an early reset for OpenAI Codex?' in names, names
    assert any(name.startswith('Its weekly limit resets now instead of ') and name.endswith(' This uses one of your 2 early resets.')
               for name in names), names
    d.focused('Cancel')
    assert d.press('Return') == [], d.last
    d.goto('early reset')
    d.press('space')
    assert d.press('Escape') == [], d.last
    d.focused('Use Early Reset…')
    d.press('space')
    # News while the question is open leaves the question alone.
    page.show(s['plenty'], dict(s['low'], checked=int(time.time())))
    d.key('Tab')
    d.focused('Use Reset')
    assert d.press('space') == [['assistant.usage.early_reset', 'codex']], d.last
    done = agent('OpenAI Codex', 'ok', limit('week', 100, 7 * DAY), id='codex', plan='Plus', binding='week', early_resets=1, checked=0) | {
        'checked': int(time.time()), 'early_reset_result': 'reset'}
    page.show(s['plenty'], done)
    d.shot('reset-done')
    card = page.cards()[1].get_name()
    assert 'The early reset was used.' in card and '1 early reset available.' in card, card
    d.focused('Check Again')        # the button that asked is gone
    for result, words in dict(nothing_to_reset='There was nothing to reset', none_left='No early resets are left',
                              already_used='already used', failed='couldn’t be confirmed').items():
        page.show(s['plenty'], dict(s['low'], early_reset_result=result))
        assert words in page.cards()[1].get_name(), page.cards()[1].get_name()
    d.shot('reset-failed')
    print('Usage: an early reset asks first, Cancel sends nothing, and the card says what became of it')


def check_nobody(d):
    page = Page(d)
    assert 'No agents are signed in. Sign in to one under AI Accounts to see its limits here.' in d.names(), d.names()
    d.shot('nobody')
    d.click('usage.accounts')
    assert 'AI Accounts' in d.names(), d.names()
    d.goto('usage limits')
    d.focused('Show AI Accounts')
    # A broker that has not said anything yet.
    page.d.push({}, assistant={})
    assert 'No limits have been read yet.' in d.names(), d.names()
    print('Usage: with nobody signed in it says so and leads to the accounts')


def check_sizes(d):
    s = samples()
    page = Page(d, *mix())
    for name, size, font in (('large', (872, 1240), 28), ('smallest', (320, 1240), 14), ('smallest-large', (320, 1240), 28)):
        d.resize(*size)
        page.show(font_size=font)
        time.sleep(0.5)
        d.shot(name)
        for node in page.cards():
            box = node.get_extents(Atspi.CoordType.WINDOW)
            assert box.x >= 0 and box.x + box.width <= size[0], (name, node.get_name(), box.x, box.width)
    page.show(s['groups'], s['low'])
    d.shot('groups-smallest-large')
    d.resize(320, 300)
    d.goto('early reset')
    time.sleep(0.5)
    d.shot('smallest-focus')
    d.focused('Use Early Reset…')
    print('Usage: at 200% text and in the smallest window every card stays inside it')


def check_still(_):
    """Reduce Motion: an indicator that stands still, and nothing else that ever moved."""
    d = Driver(LUMEN_REDUCED_MOTION='1')
    try:
        page = Page(d, *mix())
        page.show(checking=True)
        time.sleep(0.8)
        before = pixels(d)
        time.sleep(0.4)
        assert pixels(d) == before, 'something moved under Reduce Motion'
        d.shot('checking-still')
    finally:
        d.close()
    print('Usage: with Reduce Motion nothing on the page moves')


CHECKS = [check_mix, check_states, check_keyboard, check_steady, check_again, check_reset, check_nobody, check_sizes, check_still]
LOOKS = [check_mix, check_states, check_again, check_reset, check_sizes]


def main():
    only = os.environ.get('ROW_NOTES_ONLY', '').split()
    failed = []
    for check in CHECKS if WHOLE else LOOKS:
        if only and check.__name__[6:] not in only:
            continue
        d = Driver()
        try:
            check(d)
        except Exception as error:
            print(f'FAILED {check.__name__}: {error!r}'[:2500], 'last messages:', d.last)
            failed.append(check.__name__)
            d.shot('failure-' + check.__name__[6:])
        finally:
            d.close()
    assert not failed, failed
    print('Verified the Usage tab')


main()
