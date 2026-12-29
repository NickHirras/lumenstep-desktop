# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive what Assistant shows of each agent's limits, for desktop/assistant-usage-test. The broker here is a stand-in.

The Usage sheet by pointer and keyboard, an early reset, a limit that resets, the chip that speaks for the chosen agent and model, the agent
menu, a turn that ran into a limit, and what the broker hears about being looked at. Pictures go to build/assistant-usage-ui/.
"""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time
import unittest

if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/assistant-usage-test')
import testenv

testenv.isolate(integration=True)

from usage_samples import DAY, HOUR, limit, samples, usage

CHECK = {'op': 'check_usage'}
OPENED = {'op': 'check_usage', 'opened': True}   # reads only what is older than a minute
NAMES = {'claude': 'Claude Code', 'codex': 'OpenAI Codex', 'antigravity': 'Google Antigravity', 'copilot': 'GitHub Copilot',
         'grok': 'Grok'}
TALK = [{'id': 'm1', 'role': 'user', 'text': 'Chart the tides for the harbor page'},
        {'id': 'm2', 'role': 'assistant', 'provider': 'claude', 'model_label': 'Opus', 'text': 'I started with the high tides.'}]


def provider(key: str, **values) -> dict:
    return {'id': key, 'name': NAMES[key], 'protocol': 'claude_stream', 'installed': True, 'authState': 'signed_in',
            'models': [{'id': 'opus', 'label': 'Opus'}, {'id': 'sonnet', 'label': 'Sonnet'}], **values}


class Window:
    def __init__(self, out: Path, *options: str):
        self.out, self.heard = out, []
        self.runtime = Path(os.environ['XDG_RUNTIME_DIR'])
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(str(self.runtime / 'lumen-assistant.sock'))
        self.server.listen()
        self.server.settimeout(20)
        self.appearance('light')
        subprocess.Popen(['wtype', '-s', '3600000', '-k', 'Shift_L'])  # a keyboard, before any window opens
        self.pointer = subprocess.Popen([sys.executable, '-B', str(Path(__file__).with_name('pointer.py'))], stdin=subprocess.PIPE, text=True)
        s = samples()
        self.reading = usage(s['out'], s['low'], s['groups'], s['requests'])
        self.providers = [provider(key) for key in ('claude', 'codex', 'antigravity', 'copilot')] + [
            provider('grok', authState='needs_login')]
        self.thread = {'id': 't-1', 'numeric_id': 1, 'title': 'Tide tables', 'provider': 'antigravity', 'model': 'opus', 'mode': 'safe',
                       'messages': TALK, 'starters': []}
        self.app = subprocess.Popen(['/out/LumenAssistant.app/LumenAssistant', '-GSBackend', 'libgnustep-wayland', '-GSTheme',
                                     '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault',
                                     'NSWindows95InterfaceStyle', *options],
                                    env=os.environ | {'LUMEN_SESSION': '1'}, stderr=(out / 'app.log').open('a'))
        self.connect()

    def connect(self) -> None:
        self.broker, _ = self.server.accept()
        threading.Thread(target=self.listen, args=(self.broker,), daemon=True).start()
        self.show(pause=2.5)

    def listen(self, connection) -> None:
        try:
            for line in connection.makefile('rb'):
                self.heard.append(json.loads(line))
        except OSError:
            pass

    def appearance(self, mode: str) -> None:
        (self.runtime / 'lumen-appearance').write_text(f'{mode} 1766D8 0')

    def show(self, *agents: dict, checking: bool | None = None, pause: float = .7, hide: bool = False, **thread) -> None:
        if agents:
            self.reading = usage(*agents, checking=self.reading['checking'])
        if checking is not None:
            self.reading = dict(self.reading, checking=checking)
        self.thread = {key: value for key, value in (self.thread | thread).items() if value is not None}
        state = {'op': 'state', 'threads': [self.thread], 'active_thread_id': 't-1', 'providers': self.providers, 'raise_window': False,
                 'mcp_enabled': True, 'auto_remove_worktrees': True, 'usage': self.reading, 'hide_conversations': hide}
        self.broker.sendall(json.dumps(state).encode() + b'\n')
        time.sleep(pause)

    def shot(self, name: str, *, both: bool = False) -> None:
        for mode in ('light', 'dark') if both else ('light',):
            if both:
                self.appearance(mode)
                time.sleep(.8)
            subprocess.run(['grim', str(self.out / f'{name}-{mode}.png')], check=True)
        if both:
            self.appearance('light')
            time.sleep(.4)

    def seen(self) -> list:
        probe = subprocess.run([sys.executable, '-B', str(Path(__file__).with_name('test_assistant_sidebar.py')), 'controls'],
                               capture_output=True, text=True, timeout=20, check=True)
        return json.loads(probe.stdout)

    def names(self) -> list[str]:
        return [item[0] for item in self.seen()]

    def find(self, start: str, wait: float = 4) -> list:
        deadline = time.monotonic() + wait
        while True:
            found = self.seen()
            for item in found:
                if item[0].startswith(start):
                    return item
            if time.monotonic() >= deadline:
                self.shot('not-found')
                raise AssertionError(f'No {start!r} among {[item[0] for item in found]}')
            time.sleep(.4)

    def absent(self, start: str) -> None:
        assert not [name for name in self.names() if name.startswith(start)], f'{start!r} is still there'

    def at(self, x: float, y: float, pause: float = .2) -> None:
        """A place in the window, which opens in the middle: 880 by 640 at 280,154, and shrinks towards that corner."""
        self.point(f'{round((280 + x) * 1600 / 1440)} {round((154 + y) * 1000 / 900)}', pause)

    def point(self, command: str, pause: float = .05) -> None:
        print(command, file=self.pointer.stdin, flush=True)
        time.sleep(pause)

    def click(self, start: str, exactly: bool = False) -> None:
        self.find(start)
        _, _, x, y, w, h = next(item for item in self.seen() if item[0] == start or not exactly and item[0].startswith(start))
        self.at(x + w / 2, y + h / 2)
        self.point('down')
        self.point('up', .5)

    def key(self, *arguments: str, pause: float = .4) -> None:
        subprocess.run(['wtype', *arguments], check=True)
        time.sleep(pause)

    def picture(self, start: str) -> tuple[list[bytes], int]:
        """The pixels of a control, row by row from the top, and how wide it is."""
        _, _, x, y, w, h = self.find(start)
        self.point('0 0', .3)      # nothing under the pointer
        raw = subprocess.run(['grim', '-t', 'ppm', '-g', f'{280 + round(x)},{154 + round(y)} {round(w)}x{round(h)}', '-'],
                             check=True, capture_output=True).stdout
        _, size, _, data = raw.split(b'\n', 3)
        wide = int(size.split()[0])
        return [data[i:i + 3] for i in range(0, len(data), 3)], wide

    def focus(self) -> str | None:
        return next((item[0] for item in self.seen() if item[1]), None)

    def smallest(self) -> None:
        """The smallest window, by its right and lower edges."""
        for start, end in (((882, 346), (280, 346)), ((140, 642), (140, 246))):
            self.at(*start)
            self.point('down', .1)
            for step in range(1, 11):
                self.at(start[0] + (end[0] - start[0]) * step / 10, start[1] + (end[1] - start[1]) * step / 10, .05)
            self.point('up', .6)

    def sent(self, op: str) -> list[dict]:
        return [message for message in self.heard if message['op'] == op]


def part_sheet(w: Window) -> None:
    """The sheet, as opened from the chip."""
    s = samples()
    w.show(provider='codex', usage_alert=dict(state='low', limit='week', kind='week', scope='', left=12, back=0))
    before = len(w.sent('check_usage'))
    w.click('OpenAI Codex usage: This week, 12% left')
    w.find('Check Again')
    assert w.sent('check_usage')[before:] == [OPENED], w.heard[-3:]
    w.shot('sheet', both=True)
    names = w.names()
    cards = [name for name in names if ' plan, ' in name]
    # The chat's agent is on top. The others keep the order of Accounts.
    assert [name.split(',')[0] for name in cards[:2]] == ['OpenAI Codex', 'Claude Code'], cards
    assert any(name.startswith('Claude Code is used up until') for name in names), names
    assert any(name.startswith('This week, 12% left, resets ') for name in names), names

    # The keyboard: Done has it, then the settings, then the body from the top.
    w.key('-k', 'Tab')
    assert w.focus() == 'Open Usage Settings…', w.focus()
    w.key('-k', 'Tab')
    assert w.focus() == 'Check Again', w.focus()
    w.key('-k', 'space')
    assert w.sent('check_usage')[before + 1:] == [CHECK], w.heard[-3:]
    w.show(checking=True)
    w.shot('checking')
    assert w.focus() == 'Checking…', w.focus()
    w.key('-k', 'space')
    assert len(w.sent('check_usage')) == before + 2, 'asked again while it checks'
    w.show(checking=False)
    w.key('-k', 'Tab')
    assert w.focus() == 'Use Early Reset…', w.focus()

    # An early reset asks first. Cancel comes back to the sheet and sends nothing.
    w.key('-k', 'space', pause=.8)
    names = w.names()
    assert 'Use an early reset for OpenAI Codex?' in names, names
    assert any(name.startswith('Its weekly limit resets now instead of ') for name in names), names
    w.shot('early-reset', both=True)
    w.key('-k', 'Escape', pause=.8)
    w.find('Check Again')
    assert not w.sent('use_early_reset')
    w.click('Use Early Reset…')
    w.click('Use Reset')
    assert w.sent('use_early_reset') == [dict(op='use_early_reset', agent='codex')], w.heard[-3:]
    assert len(w.sent('check_usage')) == before + 2, 'coming back checked again, which would clear the outcome'
    done = s['low'] | dict(state='ok', limits=[limit('week', 100, 7 * DAY)], early_resets=1, early_reset_offer=False, early_reset_result='reset')
    w.show(s['out'], done, s['groups'], s['requests'])
    w.find('OpenAI Codex, Plus plan, Plenty left.')
    assert any('The early reset was used.' in name for name in w.names()), w.names()
    w.shot('early-reset-done')

    # News that says the same moves nothing and takes no focus.
    w.key('-k', 'Tab')
    w.key('-k', 'Tab')
    at = w.focus()
    w.show(done | dict(checked=done['checked'] + 1), pause=.4)
    assert w.focus() == at == 'Check Again', (at, w.focus())
    w.show(s['silent'], s['many'], s['update'])
    w.shot('sheet-more')
    for _ in range(9):              # what the keyboard reaches is scrolled into view
        if (w.focus() or '').startswith('Show '):
            break
        w.key('-k', 'Tab')
    w.key('-k', 'space')
    assert w.focus() == 'Show Fewer Limits', w.focus()
    w.shot('sheet-many')
    w.find('Open Usage Page')
    w.click('Open Usage Settings…')
    assert w.heard[-1] == dict(op='open_settings', tab='usage'), w.heard[-1]
    w.absent('Check Again')

    # Nobody signed in, from the menu bar's document menu, and Escape.
    w.reading = usage()
    w.show(usage_alert=dict(state='out', limit='week', kind='week', scope='', left=0, back=int(time.time() + DAY)))
    w.click('OpenAI Codex usage: This week, used up until ')
    w.find('No agents are signed in.')
    w.absent('Check Again')
    w.shot('nobody')
    w.key('-k', 'Escape')
    w.absent('No agents are signed in.')


def part_chip(w: Window) -> None:
    """The chip for the chosen agent and model, the agent menu, and a turn that ran into a limit."""
    now = time.time()
    folder = dict(attached_folders=['/home/lumen/Projects/Tidewatch'])
    w.show(provider='claude')
    w.absent('Claude Code usage: ')
    w.shot('chip-none')
    alerts = dict(
        low=(dict(state='low', limit='week', kind='week', scope='', left=12, back=0), 'Claude Code usage: This week, 12% left'),
        out=(dict(state='out', limit='week:opus', kind='week', scope='Opus', left=0, back=int(now + 4 * DAY)),
             'Claude Code usage: This week · Opus, used up until '),
        over=(dict(state='over', limit='week', kind='week', scope='', left=0, back=int(now + 4 * DAY)),
              'Claude Code usage: This week, used up. Extra usage is on'))
    looks = {}
    for name, (alert, words) in alerts.items():
        w.show(usage_alert=alert, **folder)
        w.find(words)
        w.shot(f'chip-{name}', both=True)
        looks[name] = w.picture('Claude Code usage: ')
    # It reports, and is no red button: only its picture has a color, and each state has a picture of its own.
    middle = {name: data[wide * (len(data) // wide // 2) + 5] for name, (data, wide) in looks.items()}
    assert len(set(middle.values())) == 1, middle
    icon = {name: [data[y * wide + x] != middle[name] for y in range(8, len(data) // wide - 8) for x in range(5, 32)]
            for name, (data, wide) in looks.items()}
    assert len({tuple(mask) for mask in icon.values()}) == 3, 'two states have the same picture'
    w.show(usage_alert=None)
    w.absent('Claude Code usage: ')

    # The agent menu says a state only where there is something to say.
    w.click('Claude Code')
    time.sleep(.3)
    names = w.names()
    assert any(name.startswith('Claude Code, Used up until ') for name in names), names
    assert 'OpenAI Codex, Running low' in names and 'Google Antigravity' in names and 'Grok, Sign in' in names, names
    w.shot('menu', both=True)
    w.key('-k', 'Escape')

    # A turn that failed on a limit says so in our words. Unknown parts are left out, and any other failure is as it was.
    failed = TALK[:1] + [TALK[1] | dict(id='m3', text='', error='limit reached (raw)', error_kind='limit', error_limit=dict(
        agent='claude', kind='week', scope='', resets=int(now + 4 * DAY)))]
    w.show(messages=failed)
    w.shot('failure', both=True)
    w.click('Show what is left of each agent’s limits')
    assert w.heard[-1] == OPENED, w.heard[-1]
    w.find('Check Again')
    w.key('-k', 'Escape')
    w.show(messages=failed[:1] + [failed[1] | dict(error_limit=None)])
    w.shot('failure-raw')
    w.find('Show what is left of each agent’s limits')
    w.show(messages=failed[:1] + [failed[1] | dict(error_kind=None, error_limit=None)])
    w.absent('Show what is left of each agent’s limits')

    # The smallest window keeps the chip, as a picture if it must.
    w.show(messages=TALK, usage_alert=alerts['out'][0])
    w.smallest()
    w.find('Claude Code usage: This week · Opus, used up until ')
    w.shot('chip-smallest', both=True)
    assert w.find('Claude Code usage: ')[4] < 50, 'the smallest window has room for the words'
    w.click('Claude Code usage: ')
    w.shot('sheet-smallest')
    w.key('-k', 'Escape')
    # With room again it has its words again, without any news from the broker.
    subprocess.run(['wlrctl', 'toplevel', 'maximize', 'title:Tide tables — Assistant'], check=True)
    time.sleep(1)
    assert w.find('Claude Code usage: ')[4] > 100, w.find('Claude Code usage: ')
    w.shot('chip-wide-again', both=True)


def part_still(w: Window) -> None:
    """With Reduce Motion a question is gone at once. Its answer still leads back, and only what it said is used."""
    s = samples()
    low = s['low']
    week = low['limits'][0]
    others = s['out'], s['groups']
    w.show(s['out'], low, s['groups'], provider='codex', usage_alert=dict(state='low', limit='week', kind='week', scope='', left=12, back=0))
    w.click('OpenAI Codex usage: ')
    w.find('Check Again')

    def ask() -> None:
        w.click('Use Early Reset…')
        w.find('Use an early reset for OpenAI Codex?')

    ask()
    w.key('-k', 'Escape')
    w.find('Check Again')
    assert w.focus() == 'Done', w.focus()
    ask()
    w.click('Use Reset')
    w.find('Check Again')
    assert w.sent('use_early_reset') == [dict(op='use_early_reset', agent='codex')], w.heard[-3:]
    # The offer changes while its question is open.
    for now in ((), (dict(low, early_resets=1),), (dict(low, limits=[limit('session', 5, 2 * HOUR), week], binding='session'),)):
        ask()
        w.show(*others, *now)
        w.find('Use an early reset for OpenAI Codex?', 1)
        w.click('Use Reset')
        w.find('The offer changed, so no early reset was used.')
        assert len(w.sent('use_early_reset')) == 1, (now, w.heard[-3:])
        w.shot(f'offer-changed-{len(now) and now[0]["binding"]}')
        w.key('-k', 'Escape')
        w.show(s['out'], low, s['groups'])
        w.click('OpenAI Codex usage: ')
        w.find('Check Again')
    # The broker takes no request while it reads an agent.
    ask()
    w.show(checking=True)
    w.click('Use Reset')
    w.find('The limits are being checked, so no early reset was used.')
    assert len(w.sent('use_early_reset')) == 1, w.heard[-3:]
    w.show(checking=False)
    w.key('-k', 'Escape')
    w.click('OpenAI Codex usage: ')
    w.find('Check Again')
    # A button that goes away hands the keyboard on, also where not one word of its card differs.
    for _ in range(3):
        w.key('-k', 'Tab')
    assert w.focus() == 'Use Early Reset…', w.focus()
    w.show(s['out'], dict(low, early_reset_offer=False), s['groups'])
    w.absent('Use Early Reset…')
    assert w.focus() == 'Check Again', w.focus()
    # What arrives from outside is held to what can be shown, and the next state is not lost.
    odd = '\u202e'
    for reading in (dict(checking=[], agents=[dict(low, id={}), 7]), [], dict(checking=False, agents=[dict(
            low, plan=f'Pl{odd}us', scopes_out=[f'Op{odd}us'], limits=[week, dict(week, id='a', scope='Opus', left=171), dict(week, id='b', scope=f'Op{odd}us')])])):
        w.reading, kept = reading, w.reading
        w.show(usage_alert=dict(state='low', limit='week', kind='week', scope=f'Op{odd}us', left=171, back=0))
        said = ' '.join(w.names())
        assert odd not in said and '171' not in said, said
        w.reading = kept
        w.show()
        w.find('OpenAI Codex, Plus plan')


def part_expiry(w: Window) -> None:
    """A limit resets with the sheet closed: its chip and its note in the menu go at that moment, without news from the broker."""
    s = samples()
    now = int(time.time())
    low = dict(s['low'], limits=[dict(limit('week', 12), resets=now + 14)])
    out = dict(s['out'], limits=[dict(limit('session', 0), resets=now + 14)], back=now + 14)
    w.show(out, low, provider='codex', usage_alert=dict(state='low', limit='week', kind='week', scope='', left=12, back=0))
    w.find('OpenAI Codex usage: This week, 12% left')
    w.click('OpenAI Codex', exactly=True)
    names = w.names()
    assert 'OpenAI Codex, Running low' in names and any(name.startswith('Claude Code, Used up until ') for name in names), names
    assert time.time() < now + 13, 'too slow to have seen it before'
    time.sleep(now + 16 - time.time())
    w.shot('menu-expired')
    names = w.names()                # with the menu still open
    assert 'OpenAI Codex' in names and 'Claude Code' in names and not [name for name in names if 'Used up' in name or 'Running low' in name], names
    w.key('-k', 'Escape')
    w.absent('OpenAI Codex usage: ')
    w.shot('chip-expired')


def part_watch(w: Window) -> None:
    """The broker hears when somebody can see the window, and when nobody can."""
    watched = lambda: [message['on'] for message in w.sent('usage_watch')]
    assert watched() == [True], w.heard
    w.show()
    w.show(usage_alert=dict(state='low', limit='week', kind='week', scope='', left=12, back=0))
    assert watched() == [True], 'told again with nothing new'
    subprocess.run(['wlrctl', 'toplevel', 'minimize', 'title:Tide tables — Assistant'], check=True)
    time.sleep(1)
    assert watched() == [True, False], watched()
    subprocess.run(['wlrctl', 'toplevel', 'focus', 'title:Tide tables — Assistant'], check=True)
    time.sleep(1)
    assert watched() == [True, False, True], watched()
    # Covered whole by another window is out of sight too.
    cover = subprocess.Popen([sys.executable, '-B', str(Path(__file__).with_name('test_assistant_worklog.py')), 'cover'],
                             stdin=subprocess.PIPE, text=True)
    for word, wanted in (('cover', False), ('uncover', True)):
        print(word, file=cover.stdin, flush=True)
        time.sleep(4)
        assert watched()[-1] is wanted, (word, watched())
    cover.kill()
    # The broker starts again: a new connection has been told nothing.
    w.heard.clear()
    w.broker.shutdown(socket.SHUT_RDWR)
    w.broker.close()
    w.connect()
    assert watched() == [True], w.heard
    # Conversations hidden while the screen is shared: no chip and no sheet.
    w.click('Google Antigravity usage: ')
    w.find('Check Again')
    w.show(hide=True)
    w.absent('Check Again')
    w.absent('Google Antigravity usage: ')


def part_large(w: Window) -> None:
    """200% text, and then the smallest window too."""
    w.show(provider='antigravity', usage_alert=dict(state='low', limit='week', kind='week', scope='Gemini Models', left=12, back=0))
    w.click('Google Antigravity usage: This week · Gemini Models, 12% left')
    w.find('Check Again')
    w.shot('sheet-large', both=True)
    w.key('-k', 'Escape')
    now = time.time()
    w.show(messages=TALK[:1] + [TALK[1] | dict(id='m3', text='', error='x', error_kind='limit', error_limit=dict(
        agent='antigravity', kind='session', scope='Gemini Models', resets=int(now + 2 * HOUR)))])
    w.shot('failure-large')
    w.smallest()
    w.shot('failure-smallest-large')
    w.click('Google Antigravity usage: ')
    w.shot('sheet-smallest-large')
    for _ in range(8):
        w.key('-k', 'Page_Down', pause=.2)
    w.shot('sheet-smallest-large-end')


part_large.options = ('-LumenTextScale', '2', '-LumenReducedMotion', 'YES')
part_still.options = ('-LumenReducedMotion', 'YES')

out = Path(sys.argv[1])
part = globals()['part_' + out.name]
part(Window(out, *getattr(part, 'options', ())))
print(f'Assistant usage, {out.name}: passed')
