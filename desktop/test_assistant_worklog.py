# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the real Assistant for desktop/assistant-worklog-test. The broker here is a stand-in.

A coding turn at work, finished and opened again, action by action, with the pointer and with the keyboard.
Pictures in light and dark go to build/assistant-worklog/. WORKLOG_ONLY="detail cost" runs some parts.
"""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import sys
import threading
import time

import testenv

testenv.isolate(integration=True)

import assistant_approvals

HOME = '/home/lumen'
FOLDER = HOME + '/Projects/lumenstep-desktop'
CLAUDE = {'id': 'claude', 'name': 'Claude Code', 'protocol': 'claude_stream', 'installed': True, 'authState': 'signed_in',
          'models': [{'id': 'opus', 'label': 'Opus', 'efforts': ['low', 'medium', 'high']}]}
ASK = {'id': 'q', 'role': 'user', 'text': 'The dock changes size when I connect my second display. Please fix it.'}
ANSWER = (
    'The dock now keeps its size when a second display is connected.\n\n**What was wrong.** `NativeDock.inc` read the saved '
    'size before it knew the display’s scale, so a size of 48 was taken as 96 on the second display.\n\n**What I changed**\n\n'
    '- `desktop/NativeDock.inc` reads the size after the scale is known.\n'
    '- `desktop/test_dock.py` covers connecting and removing a display.\n\n'
    'I ran the dock and panel tests. I could not try a real second display.')
LONG = "python3 -B -m unittest desktop/test_dock.py desktop/test_panel.py desktop/test_displays.py -v 2>&1 | grep -v '^ok' | tail -40"
OUTPUT = ''.join(f'test_size_{n:02} (desktop.test_dock.Dock.test_size_{n:02}) ... \033[32mok\033[0m\n' for n in range(1, 60)) \
    + '\n' + '-' * 70 + '\nRan 59 tests in 4.2s\n\nOK'
FAILURE = ''.join(f'  File "/usr/lib/python3.14/unittest/case.py", line {n}, in run\n    self._callTestMethod(testMethod)\n'
                  for n in range(560, 580)) + 'AssertionError: 96 != 48 : the size after connecting a display\n\nFAILED (failures=1)'
DIFF = ('@@ -118,9 +118,12 @@ static CGFloat dockSize(void)\n'
        ' static void readDockSize(NativeDock *dock) {\n'
        '-    CGFloat size = [defaults doubleForKey:@"DockSize"];\n'
        '-    dock->size = size * dock->scale;\n'
        '+    // The display has to say its scale first.\n'
        '+    if (!dock->scale) return;\n'
        '+    CGFloat size = [defaults doubleForKey:@"DockSize"];\n'
        '+    dock->size = size > 0 ? size : LMSizeDock;\n'
        '     [dock setNeedsLayout:YES];\n }')
GONE = 'The details of this action are no longer kept.'
CUT = 'The rest of these changes was too long to keep.'


def text(n: int, words: str) -> dict:
    return {'id': f's{n}', 'kind': 'text', 'text': words}


def tool(n, kind: str, label: str, title: str, state: str = 'done', took: float = .4, **more) -> dict:
    began = 1798500000 + (n if isinstance(n, int) else 0) * 3
    return {'id': f't{n}', 'kind': 'tool', 'tool': kind, 'label': label, 'title': title, 'state': state,
            'started': began, 'detail': True, **({} if state == 'running' else {'ended': began + took}), **more}


def command(n, title: str, **more) -> dict:
    return tool(n, 'command', 'Bash', title, **{'exit': 0, **more})


def turn(steps: list, **more) -> dict:
    words = '\n\n'.join(s['text'] for s in steps if s['kind'] == 'text')
    actions = [{'label': s['label'], 'state': s['state']} for s in steps if s['kind'] == 'tool']
    return {'id': 'r', 'role': 'assistant', 'provider': 'claude', 'model_label': 'Opus', 'effort': 'high',
            'started': 1798500000, 'text': words, 'tools': actions, 'steps': steps, **more}


def thread(*messages: dict, **more) -> dict:
    return {'id': 't-1', 'numeric_id': 1, 'title': 'Dock size on a second display', 'provider': 'claude', 'model': 'opus',
            'effort': 'high', 'mode': 'safe', 'messages': [ASK, *messages], 'running': False, 'attached_folders': [FOLDER],
            'cwd': FOLDER, **more}


# What the agent did, in order. Every kind of action, a thought, a notice, and something said between them.
FIRST = [
    text(1, 'I’ll start by looking at how the dock measures its icons.'),
    command(2, 'git fetch -q origin; git status -sb | head -3', note='Fetch origin and check status', took=1.2),
    command(3, 'git log --oneline -20 -- desktop/NativeDock.inc'),
    command(4, 'ls desktop | grep -i dock'),
    text(5, 'The size comes from two places. Let me check which one wins.'),
    tool(6, 'read', 'Read', FOLDER + '/desktop/NativeDock.inc:1–240'),
    tool(7, 'read', 'Read', FOLDER + '/desktop/displays.py'),
    {'id': 's8', 'kind': 'thinking', 'text': 'The preference is read in one place and scaled in another. If the scale is '
     'still zero when the preference arrives, the later multiplication doubles the size, which is what the person sees when '
     'the second display is connected.'},
    tool(9, 'read', 'Read', HOME + '/.config/lumenstep/dock.json'),
    tool(10, 'search', 'Grep', 'dockSize|DockSize'),
    text(11, 'Found it: `NativeDock.inc` reads the preference before the display’s scale is known.'),
]
EDIT = tool(12, 'edit', 'Edit', FOLDER + '/desktop/NativeDock.inc', added=4, removed=2)
THEN = [
    EDIT,
    text(13, 'Now I’ll build it and run the dock’s tests.'),
    command(14, './lumen build', took=92),
    command(15, LONG, took=8.4, state='error', exit=1, note='Run the tests that cover the dock'),
    text(16, 'One test expected the old order. That expectation was wrong, so I’ll fix the test.'),
    tool(17, 'edit', 'Edit', FOLDER + '/desktop/test_dock.py', added=31, removed=4),
    tool(18, 'edit', 'Write', FOLDER + '/desktop/test_displays.py', added=58),
    {'id': 's19', 'kind': 'note', 'text': 'Context compacted'},
    command(20, LONG, took=8.1),
    tool(21, 'plan', 'TodoWrite', ''),
]
DONE = [*FIRST, *THEN, text(22, ANSWER)]
SAID_8 = 'Worked for 6 minutes 47 seconds, 8 actions'
SAID = 'Worked for 6 minutes 47 seconds, 14 actions, 1 failed'


def eyes() -> None:
    """Child process: for each line that comes in, print Assistant's controls as assistive technology has them."""
    import gi
    gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi
    Atspi.init()
    states = {'expanded': Atspi.StateType.EXPANDED, 'focused': Atspi.StateType.FOCUSED, 'enabled': Atspi.StateType.SENSITIVE}

    def tree(node, found):
        try:
            box = node.get_extents(Atspi.CoordType.WINDOW)
            has = node.get_state_set()
            if node.get_name() and box.width > 1 and box.height > 1:
                found.append({'name': node.get_name(), 'role': node.get_role_name(), 'at': [box.x, box.y, box.width, box.height],
                              **{key: has.contains(state) for key, state in states.items()}})
            for i in range(node.get_child_count()):
                child = node.get_child_at_index(i)
                if child:
                    tree(child, found)
        except Exception:  # it went away while it was read
            pass

    for _ in sys.stdin:
        found, desktop = [], Atspi.get_desktop(0)
        desktop.clear_cache()
        for i in range(desktop.get_child_count()):
            app = desktop.get_child_at_index(i)
            if app and 'Assistant' in (app.get_name() or ''):
                tree(app, found)
        print(json.dumps(found), flush=True)


class Window:
    """Assistant's window, and the broker it talks to."""

    def __init__(self, out: Path, *options: str, watched: bool = False, real: bool = False):
        self.out, self.runtime, self.heard, self.replies = out, Path(os.environ['XDG_RUNTIME_DIR']), [], {}
        self.corner, self.middle, self.width = (280, 154), 550, 880
        self.places = {}  # a path in a reply to what is there
        path = self.runtime / 'lumen-assistant.sock'
        path.unlink(missing_ok=True)
        self.broker = server = None
        if real:
            self.start_broker()
        else:
            server = socket.socket(socket.AF_UNIX)
            server.bind(str(path))
            server.listen()
            server.settimeout(15)
        self.appearance('light')
        self.app = subprocess.Popen(['/out/LumenAssistant.app/LumenAssistant', '-GSBackend', 'libgnustep-wayland', '-GSTheme',
                                     '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES', *options],
                                    env=os.environ | {'LUMEN_SESSION': '1'} | (  # the watch itself wakes the app
                                        {'LUMEN_STALL_LOG': str(out / 'stalls.log'), 'LUMEN_STALL_MS': '100'} if watched else {}), stderr=(out / 'app.log').open('a'))
        if server:
            self.broker, _ = server.accept()
            server.close()
            threading.Thread(target=self.listen, daemon=True).start()
        here = str(Path(__file__))
        self.eyes = subprocess.Popen([sys.executable, '-B', here, 'eyes'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.pointer = subprocess.Popen([sys.executable, '-B', str(Path(here).with_name('pointer.py'))], stdin=subprocess.PIPE, text=True)

    def start_broker(self) -> None:
        """The broker of the session, with its scripted agent. This container has no other."""
        self.broker = subprocess.Popen([sys.executable, '-B', __file__, 'broker'], stdout=subprocess.PIPE, stderr=(self.out / 'broker.log').open('a'),
                                       env=os.environ | {'LUMEN_ASSISTANT_TEST': '1'})
        assert self.broker.stdout.readline(), (self.out / 'broker.log').read_text()

    def script(self, *steps: dict, **more) -> None:
        """What the scripted agent does with the next message."""
        (self.runtime / 'lumen-assistant-test.json').write_text(json.dumps({'delay_ms': 20, 'steps': steps, **more}), encoding='utf-8')

    def send(self, words: str) -> None:
        self.press(300, 530, .2)
        subprocess.run(['wtype', words], check=True)
        self.chord('ctrl', 'Return', pause=.1)

    def listen(self) -> None:
        for line in self.broker.makefile('rb'):
            said = json.loads(line)
            self.heard.append(said)
            if said['op'] == 'look_at_links':
                self.tell({**said, 'ok': True, 'found': {path: self.places.get(path, {'kind': 'missing'}) for path in said['paths']}})
            # A list has an answer for each time it is asked, the last one for good.
            answers = self.replies.get(said.get('step_id'))
            if said['op'] == 'get_step_detail' and answers:
                delay, result = answers if isinstance(answers, tuple) else answers.pop(0) if len(answers) > 1 else answers[0]
                threading.Timer(delay, self.tell, [{**said, 'result': result}]).start()

    def tell(self, news: dict) -> None:
        self.broker.sendall(json.dumps(news).encode() + b'\n')

    def show(self, active: dict, *others: dict, pause: float = .5) -> None:
        self.tell({'op': 'state', 'threads': [active, *others], 'active_thread_id': active['id'], 'providers': [CLAUDE],
                   'raise_window': False, 'mcp_enabled': True, 'auto_remove_worktrees': True})
        time.sleep(pause)

    def close(self) -> None:
        assert self.app.poll() is None, f'Assistant quit: {(self.out / "app.log").read_text()[-3000:]}'
        self.app.kill()
        self.app.wait()
        if isinstance(self.broker, subprocess.Popen):
            self.broker.kill()
            self.broker.wait()
        for child in (self.eyes, self.pointer):
            child.stdin.close()
            child.wait(5)

    # --- Seeing ---

    def appearance(self, mode: str) -> None:
        (self.runtime / 'lumen-appearance').write_text(f'{mode} 1766D8 0')

    def picture(self, name: str):
        from PIL import Image
        path = self.out / f'{name}.png'
        subprocess.run(['grim', str(path)], check=True)
        return Image.open(path).convert('RGB')

    def both(self, name: str) -> None:
        self.away()
        for mode in ('light', 'dark'):
            self.appearance(mode)
            time.sleep(.6)
            self.picture(f'{name}-{mode}')
        self.appearance('light')
        time.sleep(.4)

    def away(self) -> None:
        """Leave whatever the pointer is over, by way of the title bar, so nothing stays lit."""
        self.move(300, 24)
        self.point('20 990', .3)

    def controls(self) -> list[dict]:
        print('look', file=self.eyes.stdin, flush=True)
        return json.loads(self.eyes.stdout.readline())

    def find(self, name: str, wanted: bool = True) -> dict | None:
        """A control by the start of its name. It has to come up within a few seconds, or stay away."""
        for _ in range(12 if wanted else 1):
            seen = self.controls()
            for control in seen:
                if control['name'] == name or control['name'].startswith(name + ', '):
                    assert wanted, f'{control} is there'
                    return control
            time.sleep(.25)
        assert not wanted, f'No control named {name!r} in {[c["name"] for c in seen]}'
        return None

    def tab_to(self, name: str) -> None:
        """Walk back from the composer to a control."""
        for _ in range(30):
            if (self.focus() + ', ').startswith(name + ', '):
                return
            self.chord('shift', 'Tab', pause=.1)
        raise AssertionError(f'{name!r} was not reached: {self.focus()!r}')

    def named(self, name: str, seconds: float = 6) -> list[dict]:
        """All controls, as soon as one has this name."""
        until = time.monotonic() + seconds
        while True:
            seen = self.controls()
            if any(c['name'] == name for c in seen):
                return seen
            assert time.monotonic() < until, f'No control named {name!r} in {[c["name"] for c in seen]}'

    def row(self, name: str, shot: str):
        """The picture of a line of the conversation, without the mark that moves before its words."""
        x, y, width, height = self.find(name)['at']
        left, top = self.corner
        return self.picture(shot).crop((left + x + 28, top + y, left + x + width, top + y + height))

    def focus(self) -> str:
        return next((c['name'] for c in self.controls() if c['focused'] and c['role'] != 'frame'), '')

    # --- Acting ---

    def point(self, what: str, pause: float = .05) -> None:
        print(what, file=self.pointer.stdin, flush=True)
        time.sleep(pause)

    def move(self, x: float, y: float, pause: float = .05) -> None:
        self.point(f'{round((self.corner[0] + x) * 1600 / 1440)} {round((self.corner[1] + y) * 1000 / 900)}', pause)

    def reveal(self, name: str) -> list[int]:
        """Turn the wheel until a line of the conversation is in its pane, between the bars above and below."""
        for _ in range(80):
            x, y, w, h = self.find(name)['at']
            end = self.find('Message composer')['at'][1] - 12
            if y >= 92 and y + min(h, 40) <= end:
                return [x, y, w, h]
            self.move(self.middle, 200, .02)
            for _ in range(max(1, min(12, int((92 - y if y < 92 else y + 40 - end) / 150)))):
                self.point('wheel-up' if y < 92 else 'wheel-down', .02)
            time.sleep(.15)
        raise AssertionError(f'{name!r} did not come into view')

    def click(self, name: str, pause: float = .4) -> None:
        """Press a line or a button of the conversation."""
        x, y, w, h = self.reveal(name)
        self.press(x + min(w / 2, 200), y + h / 2, pause)

    def press(self, x: float, y: float, pause: float = .4) -> None:
        self.move(x, y, .15)
        self.point('down')
        self.point('up', pause)

    def turn_to(self, title: str) -> None:
        """Choose another conversation at the side."""
        row = re.escape(title) + r', (.*, )?\d+ of \d+'  # the row says what its chat is doing in between
        x, y, width, height = next(c['at'] for c in self.controls() if re.fullmatch(row, c['name']))
        self.press(x + width / 2, y + height / 2, .6)

    def choose(self, command: str) -> None:
        """Press a command of the menu that is open."""
        x, y, width, height = self.find(command)['at']
        self.press(x + width / 2, y + height / 2)

    def log(self) -> str:
        return (self.out / 'app.log').read_text(errors='replace')

    def keys(self, *keys: str, pause: float = .35) -> None:
        subprocess.run(['wtype', *(word for key in keys for word in ('-k', key))], check=True)
        time.sleep(pause)

    def chord(self, *keys: str, pause: float = .35) -> None:
        *held, key = keys
        subprocess.run(['wtype', *(w for h in held for w in ('-M', h)), '-k', key, *(w for h in reversed(held) for w in ('-m', h))], check=True)
        time.sleep(pause)

    def copied(self) -> str:
        time.sleep(.2)
        return subprocess.run(['wl-paste', '--no-newline'], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10).stdout

    def asked(self) -> list[str]:
        return [said['step_id'] for said in self.heard if said['op'] == 'get_step_detail']


def working(*steps: dict, began: float = 131, **more) -> dict:
    """A turn at work whose last step has been running for 42 seconds."""
    now = time.time()
    steps = [dict(s, started=now - 42) if s.get('state') == 'running' else s for s in steps]
    return thread(turn(steps, started=now - began), running=True, status='Bash', **more)


def finished(steps: list = DONE, **more) -> dict:
    return thread(turn(steps, **{'ended': 1798500407.9, **more}))


def part_live(w: Window) -> None:
    """The log is open while the agent works. Its groups fold as the next one begins."""
    w.show(working(*FIRST[:4]))
    w.find('Ran 3 commands, open')
    w.show(working(*FIRST, EDIT, text(13, THEN[1]['text']), command(14, './lumen build', state='running')))
    w.find('9 actions so far, open')
    w.find('Ran 3 commands, closed')
    w.find('Running ./lumen build')
    w.both('working')
    # The time goes on, and nothing else moves.
    before = w.picture('time')
    time.sleep(1.1)
    from PIL import ImageChops
    moved = ImageChops.difference(before, w.picture('time-later')).crop((490, 230, 1158, 640)).getbbox()
    line = w.find('Running ./lumen build')['at']
    assert moved and moved[1] + 230 >= 154 + line[1] and moved[3] + 230 <= 154 + line[1] + line[3], (moved, line)
    # Something it needs an answer to is never part of the log.
    asks = working(*FIRST, EDIT, command(14, 'rm -r build', state='running'), pending_approval={
        'id': 'perm-1', **assistant_approvals.request('Bash', {'command': 'rm -r build', 'description': 'Remove the old build'})})
    w.show(asks)
    w.find('Allow Once')
    w.find('Running rm -r build', wanted=False)
    w.both('asks')
    # Several at once, and then an answer that is being written.
    several = [dict(command(f'x{n}', f'./lumen {name}'), state='running') for n, name in enumerate(('kit-test', 'files-test'))]
    w.show(working(*FIRST, EDIT, *several))
    w.find('Running 2 commands')
    w.both('several')
    w.show(working(*FIRST, *THEN, text(22, ANSWER[:120])) | {'status': 'Responding…'})
    w.find('Writing…')
    w.find('14 actions so far, 1 failed, open')
    w.both('writing')
    # The turn is over. Its log folds, and the answer stands alone.
    w.show(finished())
    w.find(SAID + ', closed')
    w.find('Ran 3 commands', wanted=False)
    w.both('finished')


def part_detail(w: Window) -> None:
    """Open the log, a group and one action after the other with the pointer."""
    w.replies = {
        't15': (.1, {'ok': True, 'input': LONG, 'output': FAILURE, 'omitted': 0}),
        't20': (2.5, {'ok': True, 'input': LONG, 'output': OUTPUT, 'omitted': 0}),
        't12': (.1, {'ok': True, 'diff': DIFF, 'path': FOLDER + '/desktop/NativeDock.inc', 'omitted': 0}),
        't6': (.1, {'ok': True, 'path': FOLDER + '/desktop/NativeDock.inc', 'output': 'x', 'omitted': 0}),
        't18': (.1, {'ok': True, 'diff': DIFF, 'path': FOLDER + '/desktop/test_displays.py', 'omitted': 9000}),
        't3': (.1, {'ok': False, 'error': GONE}),
    }
    w.show(finished())
    w.click(SAID)
    w.find(SAID + ', open')
    w.both('log')
    assert not w.asked(), 'Details were fetched before anybody asked for them'
    w.click('Ran 3 commands')
    w.find('Command git fetch -q origin; git status -sb | head -3, closed')
    w.both('group')
    w.click('Command git log --oneline -20 -- desktop/NativeDock.inc')
    w.find(GONE)
    w.both('gone')
    w.click('Command git log --oneline -20 -- desktop/NativeDock.inc')
    w.find(GONE, wanted=False)
    w.click('4 actions: 3 reads, 1 search')
    w.click('Read desktop/NativeDock.inc:1–240')
    w.click('Open NativeDock.inc in Editor')
    assert w.heard[-1]['op'] == 'open_outcome' and w.heard[-1]['outcome']['path'] == FOLDER + '/desktop/NativeDock.inc', w.heard[-1]
    w.both('read')
    w.click('Edit desktop/NativeDock.inc')
    w.find('Changes in desktop/NativeDock.inc')
    w.both('edit')
    w.click('Copy changes')
    assert w.copied() == DIFF, w.copied()
    w.click('4 actions: 2 edits, 1 command, 1 plan update')
    w.click('Command ' + LONG)
    w.find('Getting the details…')
    w.picture('waiting')
    w.find('Copy output')
    w.both('command')
    # At the end of the output the wheel goes on to the conversation.
    row = w.find('Command ' + LONG)['at']
    w.click('Copy output')
    x, y, width, height = w.find('Copy output')['at']
    w.move(x - 100, y + height + 60, .1)
    for _ in range(3):
        w.point('wheel-down', .05)
    assert w.find('Command ' + LONG)['at'] == row, 'The conversation moved before the output did'
    for _ in range(24):
        w.point('wheel-down', .02)
    time.sleep(.3)
    assert w.find('Command ' + LONG)['at'] != row, 'A long output holds the wheel at its end'
    w.click('Copy output')
    assert w.copied() == re.sub('\033\\[\\d+m', '', OUTPUT), w.copied()
    w.click('Copy command')
    assert w.copied() == LONG, w.copied()
    # News of the same reply leaves everything where it is.
    w.away()
    time.sleep(1.5)  # the check mark of a copy goes away
    w.show(finished())
    before = w.picture('refresh').crop((490, 230, 1158, 640)).tobytes()
    for _ in range(4):
        w.show(finished(), pause=.1)
    time.sleep(.4)
    assert w.picture('refresh-later').crop((490, 230, 1158, 640)).tobytes() == before, 'More news moved an opened action'
    w.click('Edit desktop/NativeDock.inc')
    w.find(CUT, wanted=False)
    w.click('Edit desktop/test_displays.py')
    w.find(CUT)
    w.both('cut')
    assert w.asked().count('t20') == 1, w.asked()


def part_keys(w: Window) -> None:
    """Every line is reached, opened and closed from the keyboard, and its text is copied."""
    w.replies = {'t15': (.1, {'ok': True, 'input': LONG, 'output': FAILURE, 'omitted': 0})}
    w.show(finished())

    def tab_to(name: str, *held: str) -> dict:
        for step in range(40):
            if (w.focus() + ', ').startswith(name + ', '):
                break
            w.chord(*held, 'Tab', pause=.12)
        if not step:  # it kept the keyboard while the wheel went elsewhere
            w.chord('Tab')
            w.chord('shift', 'Tab')
        control = w.find(name)
        assert control['focused'], f'Tab does not reach {name!r}: {w.focus()!r}'
        if control['role'] == 'text':  # longer than its well
            return control
        top, end = control['at'][1], w.find('Message composer')['at'][1]
        assert 88 <= top and top + min(control['at'][3], 40) <= end, f'{name!r} has the keyboard out of sight: {control}'
        return control

    tab_to(SAID, 'shift')  # from the message composer
    w.keys('space')
    assert w.focus() == SAID + ', open', w.focus()
    w.keys('Return')
    assert w.focus() == SAID + ', closed', w.focus()
    w.keys('Return')
    tab_to('Ran 2 commands, 1 failed')
    w.keys('space')
    failed = f'Command {LONG}, Failed, exit code 1, 8 seconds'
    tab_to(failed)
    w.both('keys-row')
    w.keys('Return')
    w.find('Copy output')
    assert w.focus() == failed + ', open', w.focus()
    tab_to('Copy command')
    tab_to('Copy output')
    tab_to('Output')
    at = w.picture('keys-output')
    w.keys('Home', pause=.5)
    assert w.picture('keys-output-start').tobytes() != at.tobytes(), 'The output does not scroll from the keyboard'
    tab_to(failed, 'shift')
    w.keys('space')
    w.find('Copy output', wanted=False)
    assert w.focus() == failed + ', closed', w.focus()
    # What is copied is what is shown: the answer alone, or what the agent wrote and what was opened.
    w.click('Copy this reply')
    copied = w.copied()
    assert copied.startswith('I’ll start by looking') and '$ ' not in copied, copied
    assert copied.index('One test expected') < copied.index('The dock now keeps'), copied
    tab_to(failed)
    w.keys('space')
    w.find('Copy output')
    w.click('Copy this reply')
    copied = w.copied()
    assert copied.index('$ ' + LONG) < copied.index('AssertionError: 96 != 48') < copied.index('One test expected'), copied
    tab_to(SAID, 'shift')
    w.keys('space')
    w.find('Copy output', wanted=False)
    w.click('Copy this reply')
    copied = w.copied()
    assert copied.startswith('The dock now keeps') and 'Worked for' not in copied and 'look' not in copied, copied


def part_reader(w: Window) -> None:
    """News never moves what somebody reads, and what they opened stays open."""
    w.replies = {'t2': (.1, {'ok': True, 'input': 'git fetch -q origin; git status -sb | head -3', 'output': OUTPUT, 'omitted': 0})}
    build = command(14, './lumen build', state='running')
    w.show(working(*FIRST, *THEN[:2], build))
    w.find('Running ./lumen build')
    w.find('Jump to latest message', wanted=False)
    group = '4 actions: 3 reads, 1 search'
    w.move(w.middle, 200)
    for _ in range(4):
        w.point('wheel-up', .1)
    time.sleep(.3)
    at = w.find(group)['at']
    w.show(working(*FIRST, *THEN[:-1], command(20, LONG, state='running')))
    assert w.find(group)['at'] == at, 'News moved the conversation under somebody who had scrolled up'
    w.find('Jump to latest message')
    w.picture('scrolled-up')
    # An action somebody opened stays in place while the turn goes on and when it ends.
    w.click('Ran 3 commands')
    w.click('Command git fetch -q origin; git status -sb | head -3')
    w.find('Copy output')
    at = w.find('Copy output')['at']
    w.show(working(*FIRST, *THEN, text(22, ANSWER[:200])) | {'status': 'Responding…'})
    assert w.find('Copy output')['at'] == at, 'News moved an opened action'
    w.show(finished())
    assert w.find('Copy output')['at'] == at, 'The end of the turn moved an opened action'
    w.find(SAID + ', open')
    # The other groups folded or not, the one opened by hand is as it was left, also after another conversation.
    other = thread(turn([text(1, 'Something else.')], ended=1798500003), id='t-2', numeric_id=2, title='Another chat')
    w.show(finished(), other)
    w.turn_to('Another chat')
    w.find(SAID + ', open', wanted=False)
    w.turn_to('Dock size on a second display')
    w.find('Ran 3 commands, open')
    # Somebody who follows sees the newest work, and Latest brings them back to it.
    w.click('Jump to latest message') if any(c['name'].startswith('Jump') for c in w.controls()) else None
    # Without a choice by hand the log folds at the end of the turn.
    w.show(thread(turn([*FIRST, build], started=time.time() - 50), id='t-3', numeric_id=3, running=True, status='Bash'))
    w.find('Ran 3 commands, closed')
    w.show(thread(turn(DONE, ended=1798500407.9), id='t-3', numeric_id=3))
    w.find(SAID + ', closed')
    # A group that is done folds above its next one, but not over somebody who has scrolled into it.
    builds = [command(n, f'make part-{n}') for n in range(30, 38)]
    w.show(working(*FIRST, *builds[:-1], builds[-1] | {'state': 'running'}) | {'id': 't-4', 'numeric_id': 4})
    w.move(w.middle, 200)
    w.point('wheel-up', .4)
    at = w.find('Command make part-34')['at']
    for more in ([text(40, 'Built.')], [text(40, 'Built.'), command(41, 'ls')], [text(40, 'Built.'), command(41, 'ls'), command(42, 'make', state='running')]):
        w.show(working(*FIRST, *builds, *more) | {'id': 't-4', 'numeric_id': 4}, pause=.3)
        assert w.find('Command make part-34')['at'] == at, 'The next group moved the one that somebody reads'
    w.click('Jump to latest message')
    w.show(working(*FIRST, *builds, *more, command(43, 'make', state='running')) | {'id': 't-4', 'numeric_id': 4})
    w.find('Ran 8 commands, closed')


def part_ends(w: Window) -> None:
    """Turns that were stopped or failed, and conversations from before steps were kept."""
    stopped = [*FIRST, EDIT, text(13, THEN[1]['text']), command(14, './lumen build', state='cancelled', took=31)]
    w.show(finished(stopped, stopped=True, ended=1798500102))
    w.find('Stopped after 1 minute 42 seconds, 9 actions, closed')
    w.both('stopped')
    w.click('Stopped after 1 minute 42 seconds, 9 actions')
    w.find('Command ./lumen build, Stopped, 31 seconds, closed')
    w.both('stopped-log')
    # A step that was left running when the turn ended does not go on.
    lost = [*FIRST, command(14, './lumen build', state='running')]
    w.show(thread(turn(lost, ended=1798500102, error='Claude Code stopped before it finished. Try again.'), id='t-2', numeric_id=2))
    w.click('Worked for 1 minute 42 seconds, 8 actions')
    w.find('Command ./lumen build, Stopped, closed')
    w.both('failed-turn')
    # What stood open while the agent worked is folded in the finished log.
    w.show(working(*FIRST[:4]) | {'id': 't-5', 'numeric_id': 5})
    w.find('Ran 3 commands, open')
    w.show(finished([*FIRST[:4], text(5, 'Done.')]) | {'id': 't-5', 'numeric_id': 5})
    w.click('Worked for 6 minutes 47 seconds, 3 actions')
    w.find('Ran 3 commands, closed')
    old = [{'label': label, 'state': 'done'} for label in ['Bash', 'Read', 'Bash', 'Edit'] * 12 + ['Bash'] * 16]
    old[30]['state'] = 'error'
    w.show(thread({'id': 'r', 'role': 'assistant', 'provider': 'claude', 'model_label': 'Opus', 'effort': 'high',
                   'text': ANSWER, 'tools': old}, id='t-3', numeric_id=3))
    w.find('64 actions: Bash 40, Read 12, Edit 12 · 1 failed')
    w.both('old')
    # A reply without actions has no line for them.
    w.show(thread(turn([text(1, ANSWER)], ended=1798500003), id='t-4', numeric_id=4))
    assert not [c for c in w.controls() if re.search(r'\d actions?|Worked', c['name'])], w.controls()
    w.both('plain')


def walk(w: Window) -> None:
    """The same work in another shape of window: at work, folded, open and with opened actions."""
    w.replies = {'t15': (.1, {'ok': True, 'input': LONG, 'output': FAILURE, 'omitted': 0}),
                 't12': (.1, {'ok': True, 'diff': DIFF, 'path': FOLDER + '/desktop/NativeDock.inc', 'omitted': 0})}
    w.show(working(*FIRST, *THEN[:-1], command(20, LONG, state='running', note='Run the tests that cover the dock')))
    w.both('working')
    w.show(finished())
    w.both('finished')
    w.click(SAID)
    w.click('4 actions: 3 reads, 1 search')
    w.both('log')
    w.click('Edit desktop/NativeDock.inc')
    w.find('Changes in desktop/NativeDock.inc')
    w.both('edit')
    w.click('Ran 2 commands, 1 failed')
    w.click('Command ' + LONG)
    w.find('Copy output')
    w.both('command')
    pane = w.find('Message composer')['at']
    for control in w.controls():
        x, y, width, height = control['at']
        if y > 92 and y + height < pane[1]:
            assert x >= 0 and x + width <= w.width, f'{control} is cut off'


def part_small(w: Window) -> None:
    """The smallest window."""
    w.show(finished())
    w.move(881, 641, .3)
    w.point('down', .1)
    for step in range(1, 41):
        w.move(881 - 14 * step, 641 - 5 * step, .01)
    w.point('up', .5)
    w.middle, w.width = 180, 362
    walk(w)


def part_large(w: Window) -> None:
    """Text at 200%."""
    w.width = 880
    walk(w)


def part_wide(w: Window) -> None:
    """A maximized window keeps its lines short."""
    w.show(finished())
    x, y, width, height = w.find('Maximize')['at']
    w.move(x + width / 2, y + height / 2, .2)
    w.point('down')
    w.point('up', .8)
    w.corner, w.middle, w.width = (0, 0), 800, 1440
    walk(w)


def part_still(w: Window) -> None:
    """With Reduce Motion a still mark stands beside the words."""
    w.show(working(*FIRST, *THEN[:2], command(14, './lumen build', state='running')))
    w.away()
    line = w.find('Running ./lumen build')['at']
    box = (280 + line[0], 154 + line[1], 280 + line[0] + 24, 154 + line[1] + line[3])
    marks = {w.picture('still').crop(box).tobytes() for _ in range(8)}
    assert len(marks) == 1, 'The mark moves'
    w.click('9 actions so far')
    w.picture('still-closed')


def part_times(w: Window) -> None:
    """A time that is missing or cannot be right is not said."""
    now, build = time.time(), command(14, './lumen build', state='running')
    name = 'Running ./lumen build'
    said = {}
    for case, began in {'missing': ..., 'null': None, 'words': 'soon', 'list': [now], 'object': {'at': now}, 'true': True,
                        'zero': 0, 'tomorrow': now + 86400, 'text': str(now - 131), 'number': now - 131}.items():
        steps = [*FIRST, {k: v for k, v in {**build, 'started': began}.items() if v is not ...}]
        message = {k: v for k, v in {**turn(steps), 'started': began}.items() if v is not ...}
        w.show(thread(message, running=True, status='Bash'))
        w.away()
        said[case] = w.row(name, 'times-' + case)
    plain = said.pop('missing')
    end = plain.crop((plain.width // 2, 0, plain.width, plain.height))
    assert len(end.getcolors()) == 1, 'A time is said that nobody sent'
    for case, row in said.items():
        assert (row.tobytes() == plain.tobytes()) == (case not in ('text', 'number')), f'{case} is read wrong'
    # The same for a turn that is over. An end that was not sent has not come.
    for case, times in enumerate(({'started': ...}, {'ended': ...}, {'started': None}, {'ended': None}, {'ended': [1798500407.9]}, {'started': {}},
                                  {'started': True}, {'ended': 1798400000}, {'ended': 1798500000}, {'ended': 'later'})):
        for stopped in (False, True):
            message = {k: v for k, v in {**turn(DONE), 'ended': 1798500407.9, 'stopped': stopped, 'id': f'r{case}{stopped}', **times}.items()
                       if v is not ...}
            w.show(thread(message), pause=.1)
            w.named(('Stopped, ' if stopped else '') + '14 actions, 1 failed, closed')


def part_wrong(w: Window) -> None:
    """Whatever a message or a step holds, the conversation around it shows."""
    odd = {'null': None, 'a number': 7, 'a string': 'x:y', 'a list': [1, 'x'], 'an object': {'x': 1}}
    step = command(3, 'git log --oneline', note='Look back', added=3, removed=1, text='Words')
    message = turn([text(1, 'I look first.'), command(2, 'ls'), step, text(4, 'Done.')], ended=1798500020, stopped=False, model='opus',
                   error='It stopped.', provenance='From Mail', attached_count=1, outcomes=[{'label': 'Open notes in Editor'}],
                   checkpoint={'files_changed': 1, 'added_lines': 3})
    good = turn([text(1, 'All is well.'), command(2, 'make')], id='after')
    count = 0

    def survives(broken, what: str) -> None:
        """Its place is the middle of a conversation, and then the end of one, at work."""
        nonlocal count
        for messages in ([ASK, broken, good], [ASK, good, broken]):
            count += 1
            w.show(thread() | {'messages': messages, 'running': True, 'status': f'Check {count}…'}, pause=0)
            w.named(f'Check {count}…')
            log = w.log()
            assert 'xception' not in log and 'could not' not in log, f'{what}: {log[-1500:]}'

    # It is open, down to one action, so that everything a step says is laid out.
    w.replies = {'t3': (.1, {'ok': True, 'input': 'git log --oneline', 'output': OUTPUT, 'omitted': 0})}
    w.show(thread(message, good) | {'running': True, 'status': 'Ready…'})
    w.click('Worked for 20 seconds, 2 actions')
    w.click('Ran 2 commands')
    w.click('Command git log --oneline')
    w.find('Copy output')
    for name, value in odd.items():
        for field in step:
            survives(message | {'steps': [s if s is not step else step | {field: value} for s in message['steps']]}, f'{field} of a step is {name}')
        survives(message | {'steps': [*message['steps'][:2], value, *message['steps'][2:]]}, f'a step is {name}')
    w.find('Copy output')  # and it is open still


def part_messages(w: Window) -> None:
    """The same for each field of a message, and for the message itself."""
    odd = {'null': None, 'a number': 7, 'a string': 'x:y', 'a list': [1, 'x'], 'an object': {'x': 1}}
    message = turn([text(1, 'I look first.'), command(2, 'ls'), command(3, 'make', state='running'), text(4, 'Done.')], ended=1798500020,
                   stopped=False, model='opus', error='It stopped.', provenance='From Mail', attached_count=1,
                   outcomes=[{'label': 'Open notes in Editor'}], checkpoint={'files_changed': 1, 'added_lines': 3})
    good, count = turn([text(1, 'All is well.'), command(2, 'make')], id='after'), 0
    for name, value in odd.items():
        for field in (*message, None):
            broken = value if field is None else message | {field: value}
            for messages in ([ASK, broken, good], [ASK, good, broken]):
                count += 1
                w.show(thread() | {'messages': messages, 'running': True, 'status': f'Check {count}…'}, pause=0)
                # The step that is left running takes the last line where the broken message is the last and still at work.
                busy = messages[-1] is broken and isinstance(broken, dict) and broken.get('steps') == message['steps']
                w.named('Copy this reply' if busy else f'Check {count}…')
                log = w.log()
                assert 'xception' not in log and 'could not' not in log, f'{field or "a message"} is {name}: {log[-1500:]}'


def part_ids(w: Window) -> None:
    """Steps that share an id or have none are still steps of their own."""
    w.replies = {'x': (.05, {'ok': True, 'input': 'make', 'output': 'Built.', 'omitted': 0})}
    same = [command('x', f'make part-{n}') | {'id': 'x'} for n in range(4)]
    same[1]['state'] = 'error'
    none = [command('x', f'ls folder-{n}') | {'id': ''} for n in range(2)]
    missing = {k: v for k, v in command('x', 'ls folder-2').items() if k != 'id'}
    said = [text(1, f'Word {n}.') | {'id': 'said'} for n in range(3)]
    steps = [said[0], *same, said[1], *none, missing, said[2]]
    w.show(finished(steps))
    w.click('Worked for 6 minutes 47 seconds, 7 actions, 1 failed')
    w.click('Ran 4 commands, 1 failed')
    w.click('Ran 3 commands')
    for title in [s['title'] for s in (*same, *none, missing)]:
        w.find(f'Command {title}')
    w.click('Copy this reply')
    assert re.findall(r'Word \d', w.copied()) == ['Word 0', 'Word 1', 'Word 2'], w.copied()
    # Opening them asks for what the broker can tell apart, once, and an answer never asks again.
    for n in (1, 0, 2):
        w.click(f'Command make part-{n}')
    w.find('Copy output')
    time.sleep(1)
    assert w.asked() == ['x'], w.asked()
    for _ in range(5):
        w.show(finished(steps), pause=.1)
    assert w.asked() == ['x'], w.asked()
    # Two replies with one id are two replies.
    twice = [turn([text(1, f'Answer {n}.'), command(2, f'make all-{n}'), text(3, f'Done {n}.')], ended=1798500020 + n) for n in range(2)]
    w.show(thread(*twice, id='t-2', numeric_id=2))
    w.click('Worked for 20 seconds, 1 action')
    w.find('Worked for 21 seconds, 1 action, closed')
    w.find('Command make all-0')
    w.find('Command make all-1', wanted=False)


def part_answers(w: Window) -> None:
    """The newest answer counts, and what somebody reads stays until it comes."""
    half, whole = OUTPUT[:3000], OUTPUT + '\nThat was all.'
    reply = lambda output: {'ok': True, 'input': LONG, 'output': output, 'omitted': 0}
    begun = [*FIRST, command(20, LONG, state='running')]
    over = finished([*FIRST, command(20, LONG, took=30), text(22, ANSWER)])
    # The first request is answered after the second.
    w.replies = {'t20': [(2, reply(half)), (.1, reply(whole))]}
    w.show(working(*begun))
    w.click('Running ' + LONG)
    w.show(over)
    w.find('Copy output')
    time.sleep(2)
    w.click('Copy output')
    assert w.copied().endswith('That was all.'), f'An older answer took the place of the newest: {w.copied()[-80:]!r}'
    assert w.asked().count('t20') == 2, w.asked()
    # What was printed so far is read, scrolled and marked while the command ends.
    w.replies = {'t20': [(.05, reply(half)), (2, reply(whole))]}
    w.show(working(*begun) | {'id': 't-2', 'numeric_id': 2})
    w.click('Running ' + LONG)
    w.click('Copy output')
    w.tab_to('Output')
    w.keys('Home', 'Next', pause=.3)
    w.chord('ctrl', 'a')
    w.away()

    def lines(shot: str) -> tuple:
        # An action that has ended may leave its group, and is then less far in. Its lines stay where they are.
        x, y, _width, height = w.find('Output')['at']
        return y, w.picture(shot).crop((280 + x + 24, 154 + max(y, 92) + 4, 280 + x + 430, 154 + min(y + height, 330) - 4)).tobytes()

    before = lines('answers-before')
    w.show(over | {'id': 't-2', 'numeric_id': 2}, pause=.6)
    assert w.focus() == 'Output', f'The end of a command took the keyboard away: {w.focus()!r}'
    assert lines('answers-ended') == before, 'The end of a command moved its output'
    time.sleep(2)
    assert w.focus() == 'Output', f'The rest of the output took the keyboard away: {w.focus()!r}'
    assert lines('answers-after') == before, 'The rest of the output moved what was read'
    w.chord('ctrl', 'c')
    copied = w.copied()
    assert copied and copied in re.sub('\033\\[\\d+m', '', whole), copied
    w.click('Copy output')
    assert w.copied().endswith('That was all.'), w.copied()[-80:]
    # What there is nothing more about has no chevron, at work and after it.
    w.replies = {'t20': (.05, reply(whole))}
    w.show(working(*FIRST, begun[-1] | {'detail': False}) | {'id': 't-3', 'numeric_id': 3})
    assert not w.find('Running ' + LONG)['enabled']
    w.show(finished([*FIRST, command(20, LONG, took=30), text(22, ANSWER)]) | {'id': 't-3', 'numeric_id': 3})
    w.click(SAID_8)
    w.click('Command ' + LONG)
    w.find('Copy output')
    # What an action printed turns out to be a protected file: the broker takes the details back, and so does the window.
    w.tab_to('Copy output')
    w.show(finished([*FIRST, command(20, LONG, took=30, detail=False), text(22, ANSWER)]) | {'id': 't-3', 'numeric_id': 3})
    w.find('Copy output', wanted=False)
    assert w.focus() == SAID_8 + ', open', w.focus()


def part_withheld(w: Window) -> None:
    """A row with nothing more to show has no chevron, and one that keeps only the name of a protected file says so."""
    env = [tool(n, kind, kind.capitalize(), f'{word} · .env', detail=False) for n, (kind, word) in enumerate((
        ('edit', 'Edit'), ('command', 'Command'), ('read', 'Read'), ('other', 'Tool')))]
    shut = command(5, 'grep -r KEY .', detail=False)
    app = tool(6, 'app', 'lumen-mcp · calendar_list_events', 'Calendar · list events · 2026-07-04')
    skill = tool(7, 'other', 'Skill', 'pdf')
    git = tool(8, 'other', 'Tool', 'main')
    copied = [tool(n, kind, label, '', detail=False) for n, kind, label in (
        (9, 'app', 'lumen-mcp · notes_read'), (10, 'command', 'Bash'), (11, 'read', 'Read'))]
    w.show(finished([*env, shut, app, skill, git, *copied, text(12, ANSWER)]))
    w.click('Worked for 6 minutes 47 seconds, 11 actions')
    w.click('11 actions: 1 edit, 3 commands, 2 reads, 3 others, 2 app actions')
    seen = {c['name']: c for c in w.controls()}
    for name in ('Edit, .env', 'Command, .env', 'Read, .env', 'Tool, .env', 'Command grep -r KEY .', 'App Notes, read', 'Command Bash', 'Read'):
        assert name in seen and not seen[name]['enabled'], (name, seen.get(name), list(seen))
    for name in ('App Calendar, list events, 2026-07-04, closed', 'Tool Skill: pdf, closed', 'Tool: main, closed'):
        assert name in seen and seen[name]['enabled'], (name, list(seen))
    # A press on such a line does nothing, and the keyboard goes past it.
    line = w.reveal('Command, .env')
    w.press(line[0] + 60, line[1] + line[3] / 2)
    w.find('Copy command', wanted=False)
    w.press(300, 530)  # the composer
    w.tab_to('Tool: main')
    w.chord('shift', 'Tab')
    w.chord('shift', 'Tab')
    assert w.focus() == 'App Calendar, list events, 2026-07-04, closed', w.focus()
    w.chord('shift', 'Tab')
    assert w.focus() == '11 actions: 1 edit, 3 commands, 2 reads, 3 others, 2 app actions, open', w.focus()
    w.tab_to('Git & Worktrees')  # past the first reply, to the bar above the conversation
    assert not w.asked(), w.asked()
    w.both('withheld')
    # While it is at work it is not said to run a command by that name.
    w.show(working(*FIRST, env[1] | {'state': 'running'}))
    assert not w.find('Command · .env')['enabled']
    # One change of several files counts as a change, since its title does not name them all.
    many = [tool(1, 'edit', 'Edit', 'a.c, b.c and 3 more'), tool(2, 'edit', 'Edit', 'a.c')]
    w.show(finished([*many, text(3, ANSWER)], id='many'))
    w.click('Worked for 6 minutes 47 seconds, 2 actions')
    w.find('2 edits, closed')


def part_patience(w: Window) -> None:
    """A wait for details has an end, and a way to try again."""
    w.show(finished())
    w.click(SAID)
    w.click('Ran 3 commands')
    w.click('Command git log --oneline -20 -- desktop/NativeDock.inc')
    w.find('Getting the details…')
    began = time.monotonic()
    w.named('The details did not arrive.', 14)
    assert w.asked() == ['t3'], w.asked()
    w.find('Getting the details…', wanted=False)
    w.both('late')
    assert time.monotonic() - began < 16
    w.replies = {'t3': (.4, {'ok': True, 'input': 'git log', 'output': '363e5dbe A commit', 'omitted': 0})}
    w.click('Try Again')
    w.find('Copy output')
    w.find('The details did not arrive.', wanted=False)
    assert w.asked() == ['t3', 't3'], w.asked()
    # The rest of an output that does not come leaves what there was, and says so.
    w.replies = {'t20': [(.05, {'ok': True, 'input': LONG, 'output': 'Half of it', 'omitted': 0}), (.3, {'ok': False, 'error': GONE})]}
    w.show(working(*FIRST, command(20, LONG, state='running')) | {'id': 't-2', 'numeric_id': 2})
    w.click('Running ' + LONG)
    w.find('Copy output')
    w.show(finished([*FIRST, command(20, LONG, took=30), text(22, ANSWER)]) | {'id': 't-2', 'numeric_id': 2})
    half = 'This is what there was while it ran. '
    w.find(half + GONE)
    w.find('Copy output')
    w.both('half')
    # Try Again asks once, says that it waits below what there is, and comes back when that was in vain.
    asked = lambda: w.asked().count('t20')
    before = asked()
    w.replies['t20'] = (2, {'ok': False, 'error': GONE})
    at = w.reveal('Try Again')
    w.press(at[0] + at[2] / 2, at[1] + at[3] / 2, .5)
    w.find('Getting the details…')
    w.find('Copy output')
    for name in ('Try Again', half + GONE):
        w.find(name, wanted=False)
    w.press(at[0] + at[2] / 2, at[1] + at[3] / 2, .2)
    assert asked() == before + 1, w.asked()
    w.both('half-again')
    w.find(half + GONE)
    w.find('Getting the details…', wanted=False)
    # The same after no answer at all.
    w.replies = {}
    w.click('Try Again')
    w.find('Getting the details…')
    w.named(half + 'The details did not arrive.', 14)
    w.replies = {'t20': (1.5, {'ok': True, 'input': LONG, 'output': OUTPUT, 'omitted': 0})}
    w.click('Try Again')
    w.find('Getting the details…')
    w.find(half + 'The details did not arrive.', wanted=False)
    w.find('Copy output')
    time.sleep(1.5)
    w.find('Getting the details…', wanted=False)
    w.find('Try Again', wanted=False)
    assert asked() == before + 3, w.asked()


def part_focus(w: Window) -> None:
    """When a line with the keyboard folds away, the line that opened it gets the keyboard."""
    w.show(working(*FIRST[:4]))
    w.tab_to('Command git log --oneline -20 -- desktop/NativeDock.inc')
    w.show(working(*FIRST[:7]))
    w.find('Ran 3 commands, closed')
    assert w.focus() == 'Ran 3 commands, closed', w.focus()
    w.show(working(*FIRST, command(14, './lumen build', state='running')))
    for _ in range(12):
        if w.focus().startswith('Running ./lumen build'):
            break
        w.chord('Tab', pause=.1)
    assert w.focus().startswith('Running ./lumen build'), w.focus()
    # Between two actions the live line does nothing, so the group above it gets the keyboard.
    w.show(working(*FIRST, command(14, './lumen build', took=30)))
    w.find('Thinking…')
    assert w.focus() == 'Ran 1 command, open', w.focus()
    w.keys('space')
    w.find('Ran 1 command, closed')
    w.show(finished([*FIRST, command(14, './lumen build', took=30), text(22, ANSWER)]) | {'id': 't-2', 'numeric_id': 2})
    # So does the group of an action whose details are taken back.
    w.click(SAID_8)
    w.click('Ran 3 commands')
    w.tab_to('Command git log --oneline -20 -- desktop/NativeDock.inc')
    w.show(finished([s | {'detail': False} if s['id'] == 't3' else s for s in FIRST] + [command(14, './lumen build', took=30),
                    text(22, ANSWER)]) | {'id': 't-2', 'numeric_id': 2})
    assert w.focus() == 'Ran 3 commands, open', w.focus()


def part_links(w: Window) -> None:
    """The links of a reply stand between the lines of its log, and give the keyboard back to them."""
    site, inc = 'https://example.org/scale', 'desktop/NativeDock.inc'
    w.places = {FOLDER + '/' + inc: {'kind': 'file', 'path': FOLDER + '/' + inc, 'mark': '1'}}
    said = text(5, f'The size comes from two places, as [the notes on scale]({site}) say. Let me check which one wins.')
    steps = [FIRST[0], *FIRST[1:4], said, *FIRST[5:10]]
    answer = text(22, ANSWER.replace('**What I changed**', f'[The notes on scale]({site}#order) say which comes first.\n\n**What I changed**'))
    links = lambda: [c['name'] for c in w.controls() if c['role'] == 'link']
    w.show(working(*steps))
    w.find('the notes on scale')
    w.tab_to('the notes on scale')
    # News keeps it, and Tab goes on from it to the lines around it.
    w.show(working(*steps, command(14, './lumen build', state='running')))
    assert w.focus() == 'the notes on scale', w.focus()
    w.chord('Tab')
    after = w.focus()
    w.chord('shift', 'Tab')
    w.chord('shift', 'Tab')
    assert (after, w.focus()) == ('4 actions: 3 reads, 1 search, open', 'Ran 3 commands, closed'), (after, w.focus())
    w.chord('Tab')
    assert w.focus() == 'the notes on scale', w.focus()
    # The log folds over it, and its line gets the keyboard.
    done = finished([*steps, command(14, './lumen build', took=30), answer])
    w.show(done)
    assert w.focus() == SAID_8 + ', closed', w.focus()
    for _ in range(12):
        if len(links()) == 2:
            break
        time.sleep(.25)
    assert links() == ['The notes on scale', inc], links()
    w.both('links-closed')
    w.click(SAID_8)
    w.click('Ran 3 commands')
    w.find('the notes on scale')
    assert links() == ['the notes on scale', 'The notes on scale', inc], links()
    # Assistive technology reads all of it from the top to the bottom.
    order = [c for c in w.controls() if c['role'] == 'link' or c['name'].startswith(('Worked', 'Ran', 'Command', '4 actions'))]
    assert order == sorted(order, key=lambda c: c['at'][1] + (8 if c['role'] == 'link' else 0)), order
    # Both ways: with the keyboard from the lines of the log, and the menu of a link has the whole reply below it.
    w.both('links')
    x, y, width, height = w.reveal('the notes on scale')
    w.move(x + width / 2, y + height / 2, .2)
    w.point('rdown')
    w.point('rup', .5)
    names = [c['name'] for c in w.controls() if c['name'] in ('Open Link', 'Copy Link', 'Copy', 'Copy Message')]
    assert names == ['Open Link', 'Copy Link', 'Copy', 'Copy Message'], names
    w.choose('Copy Message')
    copied = w.copied()
    assert f'as the notes on scale ({site}) say' in copied and copied.endswith('a real second display.'), copied
    # A log that is closed by hand takes the keyboard from a link in it, too.
    w.press(300, 530)
    w.tab_to('the notes on scale')
    x, y, width, height = w.reveal(SAID_8)
    w.press(x + 100, y + height / 2)
    assert w.focus() == SAID_8 + ', closed', w.focus()


def part_names(w: Window) -> None:
    """A group is named for what has finished. What runs or waits is only counted."""
    needs = {'pending_approval': {'id': 'p', 'title': 'Run a command?', 'detail': 'Command: make'}}
    run = lambda *states, kind=command: [dict(kind(n, f'make part-{n}'), state=state) for n, state in enumerate(states)]
    read = lambda *titles: [tool(n, 'read', 'Read', title) for n, title in enumerate(titles)]
    said = text(90, 'Next.')
    for number, (steps, more, name) in enumerate((
            (run('running'), needs, '1 command waiting'),
            (run('done', 'done', 'running'), needs, 'Ran 2 commands, 1 waiting'),
            (run('running', 'running'), {}, 'Running 2 commands'),
            (run('done', 'error', 'running', 'running'), {}, 'Ran 2 commands, 2 running, 1 failed'),
            ([tool(1, 'edit', 'Edit', 'a.c', state='running'), tool(2, 'edit', 'Edit', 'b.c', state='running')], {}, 'Editing 2 files'),
            ([tool(1, 'edit', 'Edit', 'a.c', state='running'), command(2, 'make', state='running')], {}, '2 actions running'),
            ([tool(1, 'edit', 'Edit', 'a.c'), command(2, 'make'), command(3, 'ls', state='running')], needs, '2 actions: 1 edit, 1 command, 1 waiting'),
            (read('', '', ''), {}, '3 reads'),
            (read('a.c:1–40', 'a.c:300–320', 'b.c'), {}, 'Read 2 files'),
            (read('log 12:30', 'log 12:45'), {}, 'Read 2 files'),
            (read('notes:today', 'notes:tomorrow', 'notes'), {}, 'Read 3 files'))):
        w.show(thread(turn(steps, id=f'r{number}', started=time.time() - 50), running=True, status='Working…', **more), pause=.1)
        w.named(name + ', open')
    # When the turn was cut off, nothing in it waits or runs.
    w.show(finished([*run('done', 'cancelled', 'running'), said], id='cut'))
    w.click('Worked for 6 minutes 47 seconds, 3 actions')
    w.find('Ran 1 command, 2 stopped, closed')
    w.both('names')


def part_asks(w: Window) -> None:
    """At 200% the words of a question look the same below a reply as without one."""
    asks = {'running': True, 'status': 'Bash', 'pending_approval': {
        'id': 'perm-1', **assistant_approvals.request('Bash', {'command': 'rm -r build', 'description': 'Remove the old build'})}}

    def card(shot: str):
        x, y, width, height = w.find('Allow Once')['at']
        # The words above the buttons. The card itself is narrower where the conversation scrolls.
        return w.picture(shot).crop((280 + x - 2, 154 + y - 118, 280 + x + 440, 154 + y + height + 2)).tobytes()

    w.show(thread(**asks))
    w.away()
    alone = card('asks-alone')
    w.show(thread(turn([text(1, 'I will remove it.'), command(2, 'rm -r build', state='running')]), **asks))
    w.away()
    assert card('asks-below') == alone, 'A reply changes the text of the question below it'


def part_copy(w: Window) -> None:
    """Copy Message copies the whole reply, from anywhere on it."""
    def message(x: float, y: float) -> str:
        subprocess.run(['wl-copy', 'nothing'], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
        w.move(x, y, .15)
        w.point('rdown')
        w.point('rup', .5)
        w.choose('Copy Message')
        return w.copied()

    w.show(finished())
    head = w.find(SAID)['at']
    w.click('Copy this reply')
    answer = w.copied()
    assert answer.startswith('The dock now keeps') and answer.endswith('second display.'), answer
    for place, (x, y) in {'the heading': (head[0] + 60, head[1] - 14), 'the line of the log': (head[0] + 120, head[1] + 12),
                          'the answer': (head[0] + 120, head[1] + 60)}.items():
        assert message(x, y) == answer, f'From {place}: {w.copied()!r}'
    w.click(SAID)
    w.click('Copy this reply')
    everything = w.copied()
    assert everything.startswith('I’ll start by looking') and everything.endswith(answer), everything
    row = w.find('Ran 3 commands')['at']
    for place, (x, y) in {'the heading': (head[0] + 60, head[1] - 14), 'narration': (row[0] + 60, row[1] - 16),
                          'a group': (row[0] + 60, row[1] + 12)}.items():
        assert message(x, y) == everything, f'From {place}, opened: {w.copied()!r}'
    # A live log closed by hand, and no answer yet: Copy takes the words there are.
    w.show(working(*FIRST, command(14, './lumen build', state='running')) | {'id': 't-2', 'numeric_id': 2})
    w.click('8 actions so far')
    subprocess.run(['wl-copy', 'nothing'], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
    w.click('Copy this reply')
    assert w.copied().startswith('I’ll start by looking'), w.copied()


def part_notes(w: Window) -> None:
    """A notice is never lost, a stale line cannot be pressed, and what is opened is in sight."""
    note = {'id': 's2', 'kind': 'note', 'text': 'Context compacted'}
    thought = {'id': 's3', 'kind': 'thinking', 'text': 'I need the size first.'}
    w.show(thread(turn([text(1, 'Let me see.'), note, thought, text(4, ANSWER)], ended=1798500003)))
    w.find('Context compacted')
    w.find('Thought: I need the size first.', wanted=False)
    w.both('notice')
    w.show(thread(turn([note], id='r2', started=time.time() - 5), running=True, status='Thinking…'))
    w.find('Context compacted')
    # The person has written again. What ran before that is not what happens now.
    w.show(working(*FIRST, command(14, './lumen build', state='running')))
    w.find('Running ./lumen build')
    asked = working(*FIRST, command(14, './lumen build', state='running'))
    asked['messages'].append(ASK | {'id': 'q2', 'text': 'And the panel?'})
    w.show(asked)
    w.find('Running ./lumen build', wanted=False)
    now = w.find('Bash')['at']
    w.press(now[0] + 100, now[1] + 10)
    w.find('Bash')
    # A long thought at the end opens into view.
    long = {'id': 's9', 'kind': 'thinking', 'text': ' '.join(FIRST[7]['text'] for _ in range(6))}
    w.show(working(*FIRST, *THEN[:2], command(14, './lumen build'), long, command(15, 'ls', state='running')) | {'id': 't-2', 'numeric_id': 2})
    name = next(c['name'] for c in w.controls() if c['name'].startswith('Thought: ') and c['name'].endswith('…, closed'))
    before = w.reveal(name)
    w.press(before[0] + 100, before[1] + 10)
    after = next(c for c in w.controls() if c['name'] == name.replace(', closed', ', open'))['at']
    end = w.find('Message composer')['at'][1]
    assert end - after[1] > 130, f'The thought opened below the edge: {before} {after} {end}'
    w.picture('thought')


def part_gone(w: Window) -> None:
    """What was opened is forgotten with its conversation, and only then."""
    other = thread(turn([text(1, 'Something else.')], ended=1798500003), id='t-2', numeric_id=2, title='Another chat')
    w.show(finished(), other)
    w.click(SAID)
    w.turn_to('Another chat')
    w.turn_to('Dock size on a second display')
    w.find(SAID + ', open')
    w.show(other)
    w.show(finished(), other)
    w.turn_to('Dock size on a second display')
    w.find(SAID + ', closed')
    w.click(SAID)
    w.show(thread(turn([text(1, 'It is another reply.')], id='new', ended=1798500003)), other)
    w.show(finished(), other)
    w.find(SAID + ', closed')


def part_long(w: Window) -> None:
    """A long run of actions shows its newest, and the earlier ones when somebody asks."""
    w.show(run_of(300))
    w.find('292 earlier actions')
    assert len([c for c in w.controls() if c['name'].startswith(('Command ', 'Read '))]) == 7
    w.both('long')
    w.show(run_of(301))
    w.find('293 earlier actions')
    # Somebody scrolls up and reads: the lines on show stay, and new ones come below.
    w.click('293 earlier actions')
    w.find('193 earlier actions')
    first = w.find('Command grep -rn dock193 desktop')['at']
    for n in range(302, 306):
        w.show(run_of(n), pause=.1)
    time.sleep(.3)
    w.find('193 earlier actions')
    assert w.find('Command grep -rn dock193 desktop')['at'] == first, 'News moved an earlier action'
    # Over, its groups open at their end too.
    done = run_of(300)['messages'][1]
    done['steps'][-1] |= {'state': 'done', 'ended': done['steps'][-1]['started'] + 1}
    w.show(finished([*done['steps'], text(999, ANSWER)], id='over'))
    w.click('Worked for 6 minutes 47 seconds, 300 actions')
    w.click('300 actions: 100 reads, 200 commands')
    w.click('200 earlier actions')
    w.click('100 earlier actions')
    w.find('Read desktop/file0.py:1–240')
    assert not [c for c in w.controls() if 'earlier action' in c['name']]
    w.picture('long-all')

    # The count stands for the rows it hides, and for none that matters now: not one at work, that waits, that failed
    # or that a person opened.
    count = lambda: [c['name'].removesuffix(', closed') for c in w.controls() if 'earlier action' in c['name']]
    grep = lambda *numbers, **more: [command(n, f'grep -rn dock{n} desktop', **more) for n in numbers]
    helper = tool(1, 'agent', 'Task', 'Look for other readers of the size', state='running')
    helps, says = 'Helper agent Look for other readers of the size', 'Helper agent at work: Look for other readers of the size'
    w.replies = {name: (.1, {'ok': True, 'input': 'Look for them', 'output': 'Two so far', 'omitted': 0}) for name in ('t1', 't22')}
    chat = lambda n, *steps, **more: working(*steps, **more) | {'id': f't-{n}', 'numeric_id': n}
    seen = lambda name: 92 <= w.find(name)['at'][1] < w.find('Message composer')['at'][1] - 40
    w.show(chat(2, helper, *grep(*range(2, 14))))
    assert count() == ['4 earlier actions'], count()
    # The live line shows the action it names, however long ago that began, and closes it again.
    w.click(says)
    w.find(helps + ', Running, open')
    w.find('Copy result')
    w.find(says + ', open')
    assert seen(helps) and seen('Copy result'), 'The live line opened something out of sight'
    w.both('long-helper')
    w.click(says)
    w.find('Copy result', wanted=False)
    w.find(says + ', closed')
    # Also in a log that was closed by hand.
    w.click('13 actions so far')
    w.find('Ran 12 commands', wanted=False)
    w.click(says)
    w.find('13 actions so far, open')
    w.find('Copy result')
    # Somebody who closes the log has closed the action in it, and the line opens both again.
    w.click('13 actions so far')
    w.find(says + ', closed')
    w.click(says)
    w.find('Copy result')
    # And in a group that folded when the agent went on, far above what is in view.
    w.show(chat(3, helper, *grep(2, 3, 4), text(5, ' '.join([THEN[1]['text']] * 60)), *grep(*range(6, 20))))
    w.find('Ran 3 commands, closed')
    w.click(says)
    w.find('Copy result')
    assert seen(helps), 'The live line opened something out of sight'
    # What was opened by hand stays while others come, also for somebody who follows them, and so does what failed.
    begun = [*grep(*range(1, 5)), command(5, 'make check', state='error', exit=2), *grep(*range(6, 30))]
    w.show(chat(4, *begun[:22], *grep(23, state='running')))
    assert count() == ['14 earlier actions'], count()
    w.find('Command make check, Failed, exit code 2, closed')
    w.click('Command grep -rn dock22 desktop')
    w.find('Copy output')
    w.click('Jump to latest message')
    w.show(chat(4, *begun, *grep(*range(30, 36)), *grep(36, state='running')))
    w.find('Jump to latest message', wanted=False)
    w.find('Command grep -rn dock22 desktop, open')
    w.find('Command make check, Failed, exit code 2, closed')
    assert count() == ['26 earlier actions'], count()
    w.both('long-kept')
    # Nor does it hide what waits for an answer.
    needs = {'pending_approval': {'id': 'p', 'title': 'Run a command?', 'detail': 'Command: make'}}
    w.show(chat(5, *grep(1, 2), command(3, 'make install', state='running'), *grep(*range(4, 20)), **needs))
    w.find('Command make install, Waiting, closed')
    assert count() == ['10 earlier actions'], count()


def part_sight(w: Window) -> None:
    """Time stands still in a window that is covered, and goes on when it is in sight again without the keyboard."""
    w.show(working(*FIRST, command(14, './lumen build', state='running')))
    w.away()
    cover = subprocess.Popen([sys.executable, '-B', __file__, 'cover'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    say = lambda word: (print(word, file=cover.stdin, flush=True), cover.stdout.readline())
    say('small')
    time.sleep(1)
    assert w.row('Running ./lumen build', 'sight-1').tobytes() != (time.sleep(1.2), w.row('Running ./lumen build', 'sight-2'))[1].tobytes(), 'No time goes on'
    say('cover')
    time.sleep(6)
    before, began = spent(w), time.monotonic()
    time.sleep(6)
    print(f'  out of sight: {(spent(w) - before) / (time.monotonic() - began):.1f} ms a second')
    say('uncover')
    time.sleep(3)
    here = w.row('Running ./lumen build', 'sight-3')
    time.sleep(1.2)
    assert here.tobytes() != w.row('Running ./lumen build', 'sight-4').tobytes(), 'The time stands still in a window in sight'
    cover.kill()


def cover() -> None:
    """Child process: a small window of another app that keeps the keyboard, and one that covers the screen."""
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import GLib, Gtk
    windows = {}

    def heard(*_):
        word = sys.stdin.readline().strip()
        if word == 'uncover':
            windows['cover'].destroy()
        elif word:
            windows[word] = window = Gtk.Window(title=word, default_width=200, default_height=100)
            window.add(Gtk.Label(label=word))
            if word == 'cover':
                window.fullscreen()
            window.show_all()
        print('done', flush=True)
        return bool(word)

    GLib.io_add_watch(sys.stdin, GLib.IO_IN, heard)
    Gtk.main()


def part_inside() -> None:
    """What only the app itself can tell: desktop/assistant-worklog-test.m."""
    out = Path(sys.argv[1])
    subprocess.run(['/out/LumenWorkLogTest', '-GSBackend', 'libgnustep-wayland', '-GSTheme', '/work/build/Lumen.theme',
                    '-GSSuppressAppIcon', 'YES'], env=os.environ | {'LUMEN_SESSION': '1'}, stderr=(out / 'app.log').open('w'), check=True, timeout=60)


def part_real(w: Window) -> None:
    """The session's own broker, its scripted turn of sixty-one actions, and what it does with odd ones."""
    script = w.runtime / 'lumen-assistant-test.json'
    subprocess.run([sys.executable, '-B', str(Path(__file__).with_name('test_assistant_timeline.py')), 'fixture', str(script)], check=True)
    names = lambda: [c['name'] for c in w.controls()]

    def heading(replies: int) -> str:
        """The line of the newest reply, when this many of them are over."""
        until = time.monotonic() + 20
        while len(found := [n for n in names() if n.startswith(('Worked for ', 'Stopped after ', 'Stopped, '))]) < replies:
            assert time.monotonic() < until, names()
            time.sleep(.2)
        return found[-1].removesuffix(', closed').removesuffix(', open')

    w.send('High tide is an hour off in summer. Please fix it.')
    w.away()
    seen, counts, shots = set(), [], ['light', 'dark']
    while not any(n.startswith('Worked for ') for n in now) if (now := names()) else True:
        so_far = [int(n.split()[0]) for n in now if ' so far' in n]
        counts += so_far
        seen |= {n for n in now if n.startswith(('Running ', 'Reading ', 'Editing ', 'Helper agent at work', 'Opening '))}
        if shots and so_far and so_far[0] > (16 if shots[0] == 'light' else 34):
            w.appearance(shots[0])
            time.sleep(.3)
            w.picture(f'real-turn-{shots.pop(0)}')
    assert counts == sorted(counts) and len(set(counts)) > 8 and not shots, counts
    assert any(n.startswith('Running python3 -m') for n in seen), seen
    said = heading(1)
    assert re.fullmatch(r'Worked for \d+ seconds, 61 actions, 2 failed', said), said
    w.both('real-closed')
    w.click(said)
    # Each action once, in the order that the broker kept, under groups which count them.
    groups = [n for n in names() if re.search('(Ran|Read|Edited|Searched|actions:).*, (open|closed)$', n)]
    assert groups == [n + ', closed' for n in (
        '14 actions: 1 plan update, 7 reads, 6 searches', '10 actions: 2 commands, 8 reads, 1 failed',
        '13 actions: 11 edits, 1 command, 1 plan update',
        '24 actions: 1 helper agent, 12 reads, 1 page, 1 search, 1 app action, 7 commands, 1 edit, 1 failed')], groups
    w.both('real-log')
    w.click('13 actions: 11 edits, 1 command, 1 plan update')
    w.click('Command python3 -m pytest -v tests')
    w.find('Copy output')
    w.both('real-output')
    w.click('Copy output')
    output = w.copied()
    assert output.startswith('tests/test_table.py::test_station[1] PASSED') and output.endswith('1612 passed in 9.80s') and ' characters left out …' in output
    w.click('Command python3 -m pytest -v tests')
    w.click('Edit tides/table.py')
    w.find('Copy changes')
    w.both('real-diff')
    w.click('Copy changes')
    assert '+        when = when.replace(tzinfo=station.zone)' in w.copied(), w.copied()
    assert 'could not' not in w.log() and 'xception' not in w.log(), w.log()[-2000:]
    # A protected file keeps its name alone, before and after the action ends. So does one that a result prints.
    w.script({'text': 'I look at the settings.'},
             {'tool': 'Bash', 'input': {'command': 'cat .env', 'description': 'Read the token'}, 'output': 'TOKEN=made-up', 'ms': 1500},
             {'tool': 'Bash', 'input': {'command': 'head *'}, 'output': '==> .env <==\nTOKEN=made-up'},
             {'tool': 'mcp__lumenstep__calendar_list_events', 'input': {'date': '2026-07-04'}, 'output': 'No events.'},
             {'tool': 'mcp__git__status', 'input': {'verbose': True}, 'output': 'clean'}, {'text': 'It is all there.'})
    w.send('What do the settings say?')
    w.named('Command · .env')
    said = heading(2)
    assert said.endswith(', 4 actions'), said
    w.click(said)
    w.click('4 actions: 2 commands, 1 app action, 1 other')
    seen = {c['name']: c for c in w.controls()}
    assert not seen['Command, .env']['enabled'] and not seen['Command head *']['enabled'], list(seen)
    assert seen['App Calendar, list events, 2026-07-04, closed']['enabled'] and seen['Tool, closed']['enabled'], list(seen)
    assert not [n for n in seen if 'made-up' in n or 'token' in n]
    w.both('real-protected')
    # Stopped during a command.
    w.script({'text': 'I build it.'}, {'tool': 'Bash', 'input': {'command': './lumen build'}, 'ms': 60000})
    w.send('Build it.')
    w.named('Running ./lumen build')
    w.press(*(lambda x, y, width, height: (x + width / 2, y + height / 2))(*w.find('Stop generation')['at']))
    said = heading(3)
    assert re.fullmatch('Stopped(| after .*), 1 action', said), said
    w.click(said)
    w.find('Command ./lumen build, Stopped')
    # The broker is gone in the middle of a command, and is back.
    w.send('Build it again.')
    w.named('Running ./lumen build')
    w.broker.kill()
    w.broker.wait()
    w.start_broker()
    assert heading(4) == 'Stopped, 1 action', names()
    assert not [n for n in names() if n.startswith('Running')], names()
    w.both('real-back')


def broker() -> None:
    """Child process: the broker, as the session has it, in this container's own home folder."""
    from gi.repository import GLib
    from assistant_broker import AssistantBroker
    folder = Path.home() / 'tides'
    folder.mkdir(exist_ok=True)
    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    kept = AssistantBroker(runtime_dir=runtime, out_dir=runtime, personal=True)
    if not kept.threads[0].get('messages'):
        kept.threads[0]['cwd'] = str(folder)
    print('ready', flush=True)
    GLib.MainLoop().run()


part_large.options = ('-LumenTextScale', '2')
part_asks.options = ('-LumenTextScale', '2')
part_still.options = ('-LumenReducedMotion', 'YES')


def spent(w: Window) -> float:
    """Milliseconds of processor time the app's main thread has used."""
    return int(Path(f'/proc/{w.app.pid}/task/{w.app.pid}/schedstat').read_text().split()[0]) / 1e6


def long_turn(words: str, **more) -> dict:
    steps = []
    for n in range(0, 300, 6):
        steps += [text(n, f'Step {n}: the size comes from two places, so I’ll check `NativeDock.inc` and what reads it.'),
                  command(n + 1, LONG), tool(n + 2, 'read', 'Read', f'{FOLDER}/desktop/file{n}.py:1–240'),
                  tool(n + 3, 'edit', 'Edit', f'{FOLDER}/desktop/file{n}.py', added=n, removed=3),
                  command(n + 4, './lumen build', took=80), command(n + 5, f'grep -rn dock{n} desktop')]
    return turn([*steps, text(999, words)], **more)


def part_cost(w: Window) -> None:
    """A turn of 300 steps never holds the window up for a tenth of a second."""
    stalls = lambda: len((w.out / 'stalls.log').read_text()) if (w.out / 'stalls.log').exists() else 0
    words, costs = ANSWER * 6, []
    before = spent(w)
    w.show(thread(long_turn(words[:200], started=time.time() - 131), running=True, status='Responding…'), pause=1)
    print(f'  300 steps shown at first: {spent(w) - before:.0f} ms')
    stood = stalls()
    for n in range(48):  # twelve times a second, as the broker does
        before, began = spent(w), time.monotonic()
        w.show(thread(long_turn(words[:200 + n * 40], started=time.time() - 131), running=True, status='Responding…'), pause=0)
        time.sleep(max(0, 1 / 12 - (time.monotonic() - began)))
        costs.append(spent(w) - before)
    time.sleep(.5)
    print(f'  an answer after 300 steps: {sum(costs) / len(costs):.0f} ms an update, {max(costs):.0f} ms at most')
    assert max(costs) < 100 and stalls() == stood, (costs, (w.out / 'stalls.log').read_text())
    over = thread(long_turn(words, ended=1798500407.9))
    before = spent(w)
    w.show(over, pause=1)
    ended = spent(w)
    time.sleep(1)  # the watch for stalls wakes the app too, and is no part of it
    print(f'  the end of the turn: {2 * ended - before - spent(w):.0f} ms')
    if not os.environ.get('WORKLOG_PLAIN'):  # an Assistant from before the log has none to open
        w.click('Worked for 6 minutes 47 seconds, 250 actions')
        before = spent(w)
        for _ in range(12):
            w.show(over, pause=.1)
        print(f'  news of the same turn with its log open: {(spent(w) - before) / 12:.0f} ms')


def run_of(n: int, words: str = '', **more) -> dict:
    """A turn of `n` actions with nothing said between them, the last of them at work."""
    steps = [command(i, f'grep -rn dock{i} desktop') if i % 3 else tool(i, 'read', 'Read', f'{FOLDER}/desktop/file{i}.py:1–240')
             for i in range(n)]
    steps[-1] = {k: v for k, v in steps[-1].items() if k != 'ended'} | {'state': 'running', 'started': time.time() - 1}
    return thread(turn(steps, started=time.time() - 131), running=True, status='Bash', **more)


def part_runs(w: Window) -> None:
    """Hundreds of actions in a row stay light while they arrive."""
    for many in (300, 2000):
        before = spent(w)
        w.show(run_of(many), pause=1.5)
        first, costs = spent(w) - before, []
        for n in range(24):
            before, began = spent(w), time.monotonic()
            w.show(run_of(many + n // 2), pause=0)
            time.sleep(max(0, 1 / 6 - (time.monotonic() - began)))
            costs.append(spent(w) - before)
        time.sleep(1)
        print(f'  {many} actions in a row: {first:.0f} ms at first, then {sum(costs) / len(costs):.0f} ms an update, {max(costs):.0f} ms at most')
        assert max(costs) < 100, costs


def part_rest(w: Window) -> None:
    """A finished turn costs nothing at rest, and no time is counted in a window that nobody sees."""
    slices = lambda: int(Path(f'/proc/{w.app.pid}/task/{w.app.pid}/schedstat').read_text().split()[2])

    def rest(name: str, show: dict) -> float:
        w.show(show, pause=1.5)
        before, woke = spent(w), slices()
        time.sleep(5)
        cost, woken = (spent(w) - before) / 5, (slices() - woke) / 5
        print(f'  {name}: {cost:.1f} ms and {woken:.0f} wakeups a second')
        return woken

    now = working(*FIRST, command(14, './lumen build', state='running'))
    w.show(finished())
    w.away()
    rest('a finished turn', finished())
    rest('a command at work', now)
    x, y, width, height = w.find('Minimize')['at']
    w.move(x + width / 2, y + height / 2, .2)
    w.point('down')
    w.point('up', 1)
    still = rest('a finished turn, minimized', finished())
    assert rest('a command at work, minimized', now) < still + 4, 'Something goes on in a minimized window'


PARTS = {name[5:]: part for name, part in list(globals().items()) if name.startswith('part_')}


def main(out: Path) -> None:
    for name in (os.environ.get('WORKLOG_ONLY') or ' '.join(PARTS)).split():
        part = PARTS[name]
        if part is part_inside:
            part()
            print(f'{name}: {part.__doc__}')
            continue
        window = Window(out, *getattr(part, 'options', ()), watched=part is part_cost, real=part is part_real)
        try:
            part(window)
            window.close()
            print(f'{name}: {part.__doc__.splitlines()[0]}')
        except BaseException:
            window.picture('failed-' + name)
            window.app.kill()
            raise


if __name__ == '__main__':
    if sys.argv[1] in ('eyes', 'cover', 'broker'):
        globals()[sys.argv[1]]()
    else:
        main(Path(sys.argv[1]))
