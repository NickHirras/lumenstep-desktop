# SPDX-License-Identifier: GPL-2.0-or-later
"""The limits of made-up agents, from the real broker to System Settings and Assistant, in a headless session.

Run by desktop/usage-session-test. LUMEN_ASSISTANT_TEST=1 answers with the samples of assistant_usage.py, so no
agent is started. The test counts what the broker reads and which windows it counts as watching.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import traceback
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/usage-session-test')
import testenv
testenv.isolate(integration=True)


def look(app: str, press: str = '') -> None:
    """Child process: the names on show in one app, or the press of a control as a screen reader does it."""
    import gi
    gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi
    Atspi.init()
    found = []

    def walk(node):
        name, box = node.get_name() or '', node.get_extents(Atspi.CoordType.WINDOW)
        if name and box.width > 1 and box.height > 1:
            found.append((name, node))
        for i in range(node.get_child_count()):
            if child := node.get_child_at_index(i):
                walk(child)
    desktop = Atspi.get_desktop(0)
    for i in range(desktop.get_child_count()):
        one = desktop.get_child_at_index(i)
        if one and app in (one.get_name() or ''):
            walk(one)
    if press:
        node = next(node for name, node in found if name == press or name.startswith(press) and press[-1] in ' …')
        assert node.get_action_iface().do_action(0), press
    print(json.dumps([name for name, _node in found]))


if sys.argv[1] == 'look':
    look(*sys.argv[2:])
    sys.exit()

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk

import assistant_usage
import shell

OUT, SAMPLE = Path(sys.argv[1]), Path(os.environ['XDG_RUNTIME_DIR'], 'lumen-assistant-test.json')
SETTINGS, ASSISTANT = 'Settings', 'Assistant'
CHANGED = 'The offer changed, so no early reset was used.'
ask_again = [0.0]
assistant_usage.SPREAD = 0      # else a round asks its agents over half a minute, and the next one waits for it


def pump(seconds: float, done=None, what: str = '') -> None:
    deadline = time.monotonic() + seconds
    while True:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        if done is not None and done():
            return
        if time.monotonic() >= deadline:
            break
        time.sleep(.01)
    assert done is None, f'Timed out waiting for {what}'


def run(*command: str) -> str:
    """A program that may need the shell to answer, so the shell goes on meanwhile."""
    child = subprocess.Popen(command, stdout=subprocess.PIPE, text=True)
    pump(20, lambda: child.poll() is not None, command[0])
    assert child.returncode == 0, command
    return child.stdout.read()


def names(app: str) -> list[str]:
    return json.loads(run(sys.executable, '-B', __file__, 'look', app))


def press(app: str, name: str) -> None:
    run(sys.executable, '-B', __file__, 'look', app, name)
    pump(.5)


def shows(app: str, *starts: str, wait: float = 8) -> list[str]:
    deadline = time.monotonic() + wait
    while True:
        seen = names(app)
        if all(any(name.startswith(start) for name in seen) for start in starts):
            return seen
        if time.monotonic() > deadline:
            run('grim', '-o', 'HEADLESS-1', str(OUT / 'not-found.png'))
            raise AssertionError(f'{app} does not show {starts}: {seen}')
        pump(.2)


def hides(app: str, start: str, wait: float = 5) -> None:
    deadline = time.monotonic() + wait
    while any(name.startswith(start) for name in names(app)):
        assert time.monotonic() < deadline, f'{app} still shows {start}'
        pump(.2)


def cards(app: str) -> set[str]:
    """What each card says as a whole, without its age."""
    return {re.sub(r' ?Checked [^.]*\.', '', name) for name in names(app)
            if re.match(r'(Claude Code|OpenAI Codex|Google Antigravity|GitHub Copilot|Grok Build), .*\. ', name)}


def shot(name: str, app: str = '') -> None:
    if app:
        window(app, 'focus')
    pump(.6)
    run('grim', '-o', 'HEADLESS-1', str(OUT / f'{name}.png'))


def window(app: str, verb: str) -> None:
    run('wlrctl', 'toplevel', verb, f'app_id:Lumen{app}')
    pump(.8)


def key(*arguments: str) -> None:
    run('wtype', *arguments)
    pump(.4)


def give(usage, **more) -> None:
    SAMPLE.write_text(json.dumps(dict(more, usage=usage)))


def check(app: str) -> None:
    """Check Again, once the broker takes one again."""
    pump(max(0, ask_again[0] - time.monotonic()))
    ask_again[0] = time.monotonic() + 10.2
    press(app, 'Check Again')


def say(what: str) -> None:
    print('Usage session:', what, flush=True)


def reads_nothing(what: str) -> None:
    """Hours pass on the broker's clock, and it looks at the time as it does every 30 seconds."""
    asked.clear()
    ahead[0] += 7200
    assistant._tick()
    pump(1)
    assert not asked and not usage._watching, (what, asked, usage._watching)


def reads(what: str) -> None:
    pump(6, lambda: usage._watching and not usage._round, what)
    asked.clear()
    ahead[0] += 7200
    assistant._tick()
    pump(4, lambda: asked, what)


def both(sample='mixed') -> None:
    """System Settings with its Usage tab, and Assistant beside it."""
    give(sample)
    settings.show('usage')
    pump(15, lambda: usage._watching == {'settings'}, 'the tab to say that it shows')
    shows(SETTINGS, 'Grok Build, ')
    assistant.show()
    pump(15, lambda: len(usage._watching) == 2, 'Assistant to say that it shows')
    shows(ASSISTANT, 'Message composer')


def part_reading() -> None:
    both()
    # The tab opened and read every agent once. The sheet shows the same without another read.
    assert sorted(asked) == ['antigravity', 'claude', 'codex', 'copilot', 'grok'], asked
    shot('settings', SETTINGS)
    chip = 'Claude Code usage: This week · Opus, used up until '
    shows(ASSISTANT, chip)
    press(ASSISTANT, chip)
    shows(ASSISTANT, 'Use Early Reset…', 'Grok Build, ')
    assert len(asked) == 5, asked
    assert len(cards(SETTINGS)) == 5 and cards(SETTINGS) == cards(ASSISTANT), cards(SETTINGS) ^ cards(ASSISTANT)
    shot('assistant', ASSISTANT)
    say('one reading for both windows, and every card says the same in each')

    # Check Again in one is seen in the other, from Checking… to the new figures.
    give('low', usage_ms=3000)
    check(SETTINGS)
    shows(ASSISTANT, 'Checking…')
    shows(ASSISTANT, 'Claude Code, Max plan, Running low', 'Check Again')
    shows(SETTINGS, 'Claude Code, Max plan, Running low', 'Check Again')
    assert len(cards(SETTINGS)) == 5 and cards(SETTINGS) == cards(ASSISTANT)
    give('errors', usage_ms=3000)
    check(ASSISTANT)
    shows(SETTINGS, 'Checking…')
    failed = shows(SETTINGS, 'Google Antigravity, Couldn’t check. Couldn’t check Google Antigravity. It needs version 1.5.22 or newer.',
                   'Open Usage Page', 'Check Again')
    assert any('Grok Build doesn’t share its limits with other apps.' in name for name in failed), failed
    shows(ASSISTANT, 'Open Usage Page', 'Check Again')
    assert cards(SETTINGS) == cards(ASSISTANT)
    shot('errors', SETTINGS)
    say('Check Again in each updates the other, also where agents cannot be checked')


def ask_reset(app: str) -> None:
    shows(app, 'Use Early Reset…')
    press(app, 'Use Early Reset…')
    shows(app, 'Use an early reset for OpenAI Codex?')


def part_reset() -> None:
    both()
    press(ASSISTANT, 'Claude Code usage: ')
    # From each window, with its result in both.
    for app in (SETTINGS, ASSISTANT):
        ask_reset(app)
        shot(f'reset-{app.lower()}', app)
        press(app, 'Use Reset')
        pump(5, lambda: used, 'the broker to use it')
        for each in (SETTINGS, ASSISTANT):
            assert any('The early reset was used.' in name for name in shows(each, 'OpenAI Codex, Pro plan, Plenty left'))
        shot(f'reset-{app.lower()}-done', app)
        assert used == ['codex'], used
        used.clear()
        give('mixed')
        check(app)
    say('an early reset is used once from either window, and both show what became of it')

    # Withdrawn while the question is open: nothing is sent.
    for app, other in ((SETTINGS, ASSISTANT), (ASSISTANT, SETTINGS)):
        ask_reset(app)
        give({'codex': 'room'})
        check(other)
        hides(other, 'Use Early Reset…')
        press(app, 'Use Reset')
        shows(app, CHANGED)
        shot(f'withdrawn-{app.lower()}', app)
        assert not used, used
        give('mixed')
        check(app)
        shows(app, 'Use Early Reset…')
        hides(app, CHANGED)      # the person did what it says
    # Withdrawn where only the agent knows: the broker looks once more, and uses none.
    ask_reset(SETTINGS)
    give({'codex': 'room'})
    press(SETTINGS, 'Use Reset')
    assert any('No early resets are left.' in name for name in shows(SETTINGS, 'OpenAI Codex, Pro plan, Plenty left'))
    say('none is used once its offer ended, whoever knows it first')


def part_chip() -> None:
    both(dict(claude='out', codex='low', copilot='counted_over'))
    shows(ASSISTANT, 'Claude Code usage: Session, used up until ')
    shot('chip-out', ASSISTANT)
    press(ASSISTANT, 'Claude Code')
    listed = shows(ASSISTANT, 'Claude Code, Used up until ', 'OpenAI Codex, Running low', 'GitHub Copilot, Extra usage')
    assert 'Google Antigravity' in listed and 'Grok Build' in listed, listed
    shot('menu', ASSISTANT)
    key('-k', 'Escape')
    for sample, words in (('low', 'Claude Code usage: This week, 14% left'), ('over', 'Claude Code usage: This week, used up. Extra usage is on')):
        give(sample)
        check(SETTINGS)
        shows(ASSISTANT, words)
        shot(f'chip-{sample}', ASSISTANT)
    give('room')
    check(SETTINGS)
    hides(ASSISTANT, 'Claude Code usage: ')
    say('the chip and the agent menu follow the real alert')


def part_expiry() -> None:
    both('low')
    press(ASSISTANT, 'Claude Code usage: This week, 14% left')
    with usage._lock:
        for limit in usage._records['claude']['limits']:
            limit['resets'] = int(time.time()) + 9
    usage._changed()
    shows(SETTINGS, 'This week, 14% left')
    asked.clear()
    pump(max(0, limit['resets'] + .7 - time.time()))
    if not asked:   # the broker's own look, every 30 seconds, may come first
        said = [next(name for name in shows(app, 'Claude Code, Max plan, Not checked') if name.startswith('Claude Code, Max plan'))
                for app in (SETTINGS, ASSISTANT)]
        assert said[0] == said[1] and 'This week’s limit reset at ' in said[0] and '14% left' not in said[0], said
        usage._changed()    # and so says the broker, which leaves the old figure out from now on
        pump(1)
        assert cards(SETTINGS) == cards(ASSISTANT)
        assert 'This week’s limit reset at ' in ' '.join(cards(SETTINGS)), cards(SETTINGS)
    shot('expired', SETTINGS)
    give('room')
    assistant._tick()
    shows(SETTINGS, 'Claude Code, Max plan, Plenty left')
    assert asked == ['claude'], asked
    press(ASSISTANT, 'Done')
    hides(ASSISTANT, 'Claude Code usage: ')
    say('a limit that resets is said in both at that moment, and read once more')


def part_watch() -> None:
    reads_nothing('no window yet')
    ahead[0] = 0
    both()
    press(SETTINGS, 'Connections')
    pump(4, lambda: 'settings' not in usage._watching, 'another tab to end the watch')
    press(SETTINGS, 'Usage')
    pump(4, lambda: 'settings' in usage._watching, 'the tab to start it again')
    settings.show('sound')
    pump(4, lambda: 'settings' not in usage._watching, 'another page to end the watch')
    settings.show('usage')
    pump(4, lambda: 'settings' in usage._watching, 'the page to start it again')
    window(SETTINGS, 'minimize')
    pump(4, lambda: 'settings' not in usage._watching, 'a minimized System Settings to end the watch')
    reads('Assistant still watches')
    window(ASSISTANT, 'minimize')
    pump(4, lambda: not usage._watching, 'a minimized Assistant to end the watch')
    reads_nothing('both minimized')
    window(ASSISTANT, 'focus')
    reads('Assistant is back')
    window(SETTINGS, 'focus')
    window(SETTINGS, 'maximize')
    pump(4, lambda: usage._watching == {'settings'}, 'a covered Assistant to end its watch')
    reads('the tab')
    settings.process.terminate()
    pump(6, lambda: settings.channel is None and 'settings' not in usage._watching, 'a closed System Settings to end the watch')
    pump(4, lambda: len(usage._watching) == 1, 'Assistant, no longer covered')
    window(ASSISTANT, 'close')
    pump(5, lambda: not usage._watching, 'a closed Assistant to end its watch')
    reads_nothing('both closed')
    say('nothing is read while no window shows the figures, and both start again by themselves')


def part_failure() -> None:
    give({'claude': 'out'}, steps=[], error='It stopped.', error_limit=dict(kind='week', resets_in=7200))
    assistant.show()
    shows(ASSISTANT, 'Message composer', wait=15)
    pump(5, lambda: usage._watching, 'Assistant to say that it shows')
    pump(1)
    asked.clear()
    ahead[0] = 60       # it was not asked in the last seconds
    window(ASSISTANT, 'focus')
    key('-d', '25', 'Chart the tides')
    key('-M', 'ctrl', '-k', 'Return', '-m', 'ctrl')
    shows(ASSISTANT, 'Show what is left of each agent’s limits', wait=15)
    with assistant._lock:       # the sentence itself is drawn, so it is read in the picture
        reply = dict(assistant._find_thread_locked(assistant.active_thread_id)['messages'][-1])
    assert reply['error_kind'] == 'limit' and reply['error_limit']['kind'] == 'week', reply
    pump(5, lambda: 'claude' in asked, 'the agent to be read after it hit a limit')
    shot('failure', ASSISTANT)
    press(ASSISTANT, 'Show what is left of each agent’s limits')
    shows(ASSISTANT, 'Open Usage Settings…')
    press(ASSISTANT, 'Open Usage Settings…')
    pump(15, lambda: 'settings' in usage._watching, 'System Settings to open its Usage tab')
    shows(SETTINGS, 'Claude Code, Max plan, Used up')
    shot('from-failure', SETTINGS)
    say('a turn that hit a limit names it, and leads to the Usage tab')


subprocess.Popen(['wtype', '-s', '3600000', '-k', 'Shift_L'])   # a keyboard, before any window opens
with patch.object(shell, 'choose_startup_app', return_value=None):
    desktop = shell.Desktop()
    settings, assistant = desktop.settings, desktop.assistant
    usage, asked, used, ahead = assistant.usage, [], [], [0]
    ask, redeem = usage._ask, usage._redeem
    usage._clock = lambda: time.time() + ahead[0]
    usage._ask = lambda agent, *rest: (asked.append(agent['id']), ask(agent, *rest))[1]
    usage._redeem = lambda agent, *rest: (used.append(agent['id']), redeem(agent, *rest))[1]
    failed = False
    try:
        pump(2)
        globals()[f'part_{sys.argv[2]}']()
    except BaseException:
        traceback.print_exc()
        failed = True
    finally:
        if settings.process and settings.process.poll() is None:
            settings.process.terminate()
        settings.time_zone_follower.stop()
        settings.printer_service.shutdown()
        settings.bluetooth_service.shutdown()
        assistant.shutdown()
        if desktop.layers:
            desktop.layers.stop()
sys.stdout.flush()
os._exit(failed)     # a thread of the shell that still waits holds nothing up
