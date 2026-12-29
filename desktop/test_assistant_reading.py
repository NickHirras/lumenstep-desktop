# SPDX-License-Identifier: GPL-2.0-or-later
"""Read a coding agent's report in the real Assistant for desktop/assistant-reading-test.

The broker and the programs that open things are stand-ins. Pictures go to build/assistant-reading/.
"""
import io
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import threading
import time
from types import SimpleNamespace

import testenv

testenv.isolate(integration=True)

from assistant_links import LinkActions

CLAUDE = {'id': 'claude', 'name': 'Claude Code', 'protocol': 'claude_stream', 'installed': True, 'authState': 'signed_in'}
PROJECT = Path.home() / 'Projects/Fieldnotes'
GUARDED = '-LumenGuarded', 'YES'   # The app looks again itself. See kit/LumenPrivate.h.

REPORT = """\
The sidebar now remembers its width. It is on `main` as `3710a103`, and every check passes.

![The sidebar at its new width, in light](shots/sidebar-light.png)

## What changed

- **Width:** the sidebar kept its width only until the window closed. It is now saved in `sidebar.json` and read in [sidebar.py](src/sidebar.py:42).
- **Small windows:** below 560 units the sidebar becomes an overlay, as the [LumenStep HIG](https://lumenstep.org/hig/controls) asks.
  - The overlay closes with Escape.
  - Focus returns to `src/window.py:18`, which opened it.
- **Not changed:** the order of the chats.

## Tests

1. `tests/test_sidebar.py` covers a saved width, a missing file and a damaged one.
2. The full run took 42 seconds.

| Check | Where | Result |
| --- | --- | --- |
| Saved width | [test_sidebar.py](tests/test_sidebar.py#L12) | Passed |
| Overlay below 560 units | `tests/test_overlay.py` | Passed, after I fixed the wait for the animation to finish |
| Dark appearance | [Contrast notes](https://example.org/contrast) | Passed |

![The same window in dark](shots/sidebar-dark.png)

![The first run, before the fix](shots/failure.png)

> The first run failed because the window was still moving. The second run waits for it.

The log is in `/home/lumen/Projects/Fieldnotes/build/reports/2026-12-28/continuous-integration/sidebar-width-and-overlay/output.log`.

---

**Not tested:** a touchscreen.
"""


def sample(project: Path) -> None:
    """A project with the files the report speaks of, and pictures that are not all what they say."""
    from PIL import Image, ImageDraw

    for name, lines in (('src/sidebar.py', 80), ('src/window.py', 40), ('tests/test_sidebar.py', 30),
                        ('tests/test_overlay.py', 30), ('sidebar.json', 3)):
        path = project / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('\n'.join(f'# line {n}' for n in range(1, lines + 1)))
    shots = project / 'shots'
    shots.mkdir(exist_ok=True)
    for name, page, bar, ink in (('sidebar-light', '#f5f7fb', '#e2e8f4', '#1b2333'), ('sidebar-dark', '#12151c', '#1d2330', '#e8ecf4')):
        picture = Image.new('RGB', (1280, 800), page)
        draw = ImageDraw.Draw(picture)
        draw.rectangle((0, 0, 360, 800), fill=bar)
        for row in range(9):
            draw.rounded_rectangle((28, 40 + row * 78, 332, 96 + row * 78), 14, fill='#1766d8' if row == 1 else page)
        draw.rounded_rectangle((420, 60, 1220, 120), 14, fill=bar)
        for row in range(10):
            draw.rounded_rectangle((420, 170 + row * 52, 1220 - (row * 97) % 400, 190 + row * 52), 8, fill=ink)
        picture.save(shots / f'{name}.png')
    Image.new('RGB', (900, 1600), '#1766d8').save(shots / 'phone.webp')
    Image.new('RGB', (1200, 300), '#1a7f4b').save(shots / 'wide.gif')
    frames = [Image.new('RGB', (64, 48), (n * 40, 90, 160)) for n in range(6)]
    frames[0].save(shots / 'moving.webp', save_all=True, append_images=frames[1:], duration=80)
    whole = (shots / 'sidebar-light.png').read_bytes()
    (shots / 'damaged.png').write_bytes(whole[:200] + bytes(5000))
    # 60,000 by 60,000 pixels in a few bytes, which would take 14 GB.
    (shots / 'enormous.png').write_bytes(whole[:16] + struct.pack('>II', 60000, 60000) + whole[24:4000])
    (shots / 'words.png').write_text('Not a picture at all, whatever its name says.')
    os.utime(shots / 'damaged.png', (1, 1))
    os.utime(shots / 'enormous.png', (1, 1))
    key = Path.home() / '.ssh/key.png'
    key.parent.mkdir(exist_ok=True)
    key.write_bytes(whole)


def thread(**values) -> dict:
    return {'id': 't-1', 'numeric_id': 1, 'title': 'Remember the sidebar width', 'provider': 'claude', 'mode': 'safe',
            'messages': [], 'attached_folders': [str(PROJECT)], 'cwd': str(PROJECT), **values}


def report(text: str = REPORT, **values) -> dict:
    return thread(messages=[
        {'id': 'q', 'role': 'user', 'text': 'Keep the sidebar as wide as I left it.'},
        {'id': 'r', 'role': 'assistant', 'provider': 'claude', 'model_label': 'Sonnet', 'effort': 'high', 'text': text}], **values)


class Session(LinkActions):
    """The window with a broker that answers about links as the real one does, and apps that only take notes."""
    _links_era = 0

    def __init__(self, out: Path, *defaults: str):
        self.out = out
        self.scroll_at = (900, 420)
        self._lock = threading.RLock()
        self._presentation_hidden = False
        self.checkpoints = SimpleNamespace(home=Path.home())
        self.opened: list[tuple] = []
        self.desktop = SimpleNamespace(open=lambda app, args=None: self.opened.append((app, *args)))
        self.runtime = Path(os.environ['XDG_RUNTIME_DIR'])
        self.lock_path = self.runtime / 'locked'
        self.heard: list[dict] = []
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(str(self.runtime / 'lumen-assistant.sock'))
        self.server.listen()
        self.appearance('light')
        self.app = subprocess.Popen(
            ['/out/LumenAssistant.app/LumenAssistant', '-GSBackend', 'libgnustep-wayland',
             '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES', *defaults],
            env=os.environ | {'LUMEN_SESSION': '1'}, stderr=(out / 'app.log').open('w'))
        self.server.settimeout(15)
        self.broker, _ = self.server.accept()
        threading.Thread(target=self._listen, daemon=True).start()
        self.pointer = subprocess.Popen([sys.executable, '-B', str(Path(__file__).with_name('pointer.py'))],
                                        stdin=subprocess.PIPE, text=True)

    def _listen(self) -> None:
        for line in self.broker.makefile('rb'):
            message = json.loads(line)
            self.heard.append(message)
            if message.get('op') in self.LINK_OPS:
                self._dispatch_link_op(message['op'], message['thread_id'], message, self.broker)

    def _reply(self, conn, payload: dict) -> None:
        conn.sendall(json.dumps(payload).encode() + b'\n')

    def _find_thread_locked(self, thread_id: str) -> dict:
        return {'id': thread_id}

    def _run_on_desktop_main(self, action) -> None:
        action()

    def appearance(self, mode: str) -> None:
        (self.runtime / 'lumen-appearance').write_text(f'{mode} 1766D8 0')
        time.sleep(.6)

    def show(self, active: dict, pause: float = .6, hidden: bool = False) -> None:
        state = {'hide_conversations': hidden, 'op': 'state', 'threads': [active], 'active_thread_id': active['id'], 'providers': [CLAUDE],
                 'raise_window': False, 'mcp_enabled': True, 'auto_remove_worktrees': True}
        self.broker.sendall(json.dumps(state).encode() + b'\n')
        time.sleep(pause)

    def screen(self, name: str):
        from PIL import Image
        png = subprocess.check_output(['grim', '-'])
        (self.out / f'{name}.png').write_bytes(png)
        return Image.open(io.BytesIO(png)).convert('RGB')

    def point(self, command: str, pause: float = .05) -> None:
        print(command, file=self.pointer.stdin, flush=True)
        time.sleep(pause)

    def move(self, x: float, y: float, pause: float = .1) -> None:
        self.point(f'{round(x * 1600 / 1440)} {round(y * 1000 / 900)}', pause)

    def scroll(self, steps: int) -> None:
        self.move(*self.scroll_at)
        for _ in range(abs(steps)):
            self.point('scroll-down' if steps > 0 else 'scroll-up', .02)
        time.sleep(.3)


def nodes() -> None:
    """Child process: print what a screen reader is told about the window."""
    import gi
    gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi
    Atspi.init()
    found = []

    def walk(obj) -> None:
        try:
            box = obj.get_extents(Atspi.CoordType.WINDOW)
            frame = [box.x, box.y, box.width, box.height]
        except Exception:
            frame = [0, 0, 0, 0]
        found.append({'role': obj.get_role_name(), 'name': obj.get_name() or '', 'says': obj.get_description() or '',
                      'focused': obj.get_state_set().contains(Atspi.StateType.FOCUSED), 'frame': frame})
        for i in range(obj.get_child_count()):
            child = obj.get_child_at_index(i)
            if child:
                walk(child)
    root = Atspi.get_desktop(0)
    for i in range(root.get_child_count()):
        app = root.get_child_at_index(i)
        if app and 'Assistant' in (app.get_name() or ''):
            walk(app)
    print(json.dumps(found))


class Reader(Session):
    """What a person does with a reply, by pointer and keyboard."""

    def spoken(self) -> list[dict]:
        made = subprocess.run([sys.executable, '-B', __file__, 'nodes'], capture_output=True, text=True, timeout=20)
        assert not made.returncode, made.stderr
        return json.loads(made.stdout)

    def find(self, name: str, role: str = '') -> dict:
        deadline = time.monotonic() + 5
        while True:
            heard = self.spoken()
            for node in heard:
                if node['name'] == name and role in ('', node['role']):
                    return node
            assert time.monotonic() < deadline, f'No {role or "control"} named {name!r} in {[(n["role"], n["name"]) for n in heard]}'
            time.sleep(.15)

    def focus(self) -> str:
        return next((n['name'] for n in self.spoken() if n['focused'] and n['role'] not in ('frame', 'window', 'application')), '')

    def focused(self, name: str) -> None:
        deadline = time.monotonic() + 2
        while (now := self.focus()) != name:
            assert time.monotonic() < deadline, f'The keyboard is on {now!r}, not on {name!r}'

    def keys(self, *keys: str, pause: float = .15) -> None:
        for key in keys:
            *held, key = key.split('+')
            subprocess.run(['wtype', *(x for m in held for x in ('-M', m)), '-k', key,
                            *(x for m in reversed(held) for x in ('-m', m))], check=True)
            time.sleep(pause)

    def reach(self, name: str, key: str = 'shift+Tab', most: int = 40) -> None:
        """Go to a link or picture with the keyboard alone."""
        passed = []
        for _ in range(most):
            self.keys(key, pause=.12)
            passed.append(self.focus())
            if passed[-1] == name:
                return
        self.screen('never-reached')
        raise AssertionError(f'{key} never came to {name!r}: {passed}')

    def at(self, name: str, role: str = '', pause: float = .1) -> tuple[float, float]:
        """Put the pointer on something in view."""
        x, y, w, h = self.find(name, role)['frame']
        self.move(280 + x + w / 2, 154 + y + h / 2, pause)
        return 280 + x + w / 2, 154 + y + h / 2

    def click(self, name: str, role: str = '', button: str = '') -> None:
        self.at(name, role)
        self.point(f'{button}down')
        self.point(f'{button}up', .4)

    def addresses(self) -> list[str]:
        path = self.out / 'opened.log'
        return path.read_text().split('\n')[:-1] if path.exists() else []

    def until(self, what: str, ready) -> None:
        deadline = time.monotonic() + 5
        while not ready():
            assert time.monotonic() < deadline, f'{what}: {self.opened} {self.addresses()} {self.heard[-3:]}'
            time.sleep(.05)

    def copied(self) -> str:
        return subprocess.check_output(['wl-paste', '--no-newline'], stdin=subprocess.DEVNULL, text=True, timeout=5)


def follow(out: Path) -> None:
    s = Reader(out)
    s.show(report())
    hig, file = 'LumenStep HIG', str(PROJECT / 'src/sidebar.py')

    # Spoken names: what it is, what it is called and where it leads.
    link = s.find(hig, 'link')
    assert link['says'] == 'https://lumenstep.org/hig/controls', link
    assert s.find('sidebar.py', 'link')['says'] == 'src/sidebar.py, line 42'
    assert s.find('src/window.py:18', 'link')['says'] == 'src/window.py, line 18'
    assert s.find('The same window in dark', 'image')['says'] == 'Open in Preview · shots/sidebar-dark.png'
    names = [n['name'] for n in s.spoken()]
    for word in ('main', '3710a103', 'below 560 units'):
        assert word not in names, f'{word} is no link'

    # The keyboard alone, from the composer: it shows where the link leads and Return goes there.
    s.reach(hig)
    s.screen('link-focused')
    assert not s.addresses()
    s.keys('Return')
    s.until('Return follows a web link', lambda: s.addresses() == ['https://lumenstep.org/hig/controls'])
    assert s.focus() == hig, 'Following a link keeps the keyboard on it'
    s.reach('sidebar.py')
    s.keys('space')
    s.until('Space opens a file at its line', lambda: s.opened == [('Editor', *GUARDED, '-LumenLine', '42', file)])
    # The order they are read in.
    s.keys('Tab')
    s.focused(hig)
    s.keys('Tab')
    s.focused('src/window.py:18')
    s.keys('Escape')
    assert s.focus() not in (hig, 'src/window.py:18'), 'Escape returns to the message'
    s.reach(hig)

    # The pointer: hover says where, a click goes, a drag only selects.
    s.move(700, 420)
    s.at(hig, pause=.6)
    s.screen('link-hovered')
    s.click(hig, 'link')
    s.until('A click follows a web link', lambda: len(s.addresses()) == 2)
    s.click('src/window.py:18', 'link')
    s.until('A click opens a file', lambda: s.opened[1:] == [('Editor', *GUARDED, '-LumenLine', '18', str(PROJECT / 'src/window.py'))])
    x, y = s.at(hig, 'link')
    s.point('down')
    s.move(x + 30, y)
    s.move(x - 60, y)
    s.point('up', .3)
    s.click(hig, 'link', 'r')
    s.screen('link-menu')
    s.keys('Escape')
    assert (len(s.addresses()), len(s.opened)) == (2, 2), 'A drag and a secondary click follow nothing'
    # From the text, Tab goes on where it was clicked.
    s.keys('Tab')
    s.focused('src/window.py:18')
    s.keys('shift+Tab')
    s.focused(hig)
    s.keys('shift+F10', pause=.4)
    s.keys('Down', 'Return', pause=.2)   # The menu opens at its first command.
    s.until('Copy Link copies the address', lambda: s.copied() == 'https://lumenstep.org/hig/controls')

    # Copying what is around links keeps their addresses, and paths come out whole.
    s.move(700, 640)
    x, y = s.at(hig, 'link')
    s.point('down')
    s.move(x, y + 40)
    s.point('up', .3)
    s.keys('ctrl+a', 'ctrl+c', pause=.4)
    text = s.copied()
    for part in ('as the LumenStep HIG (https://lumenstep.org/hig/controls) asks', 'read in sidebar.py (src/sidebar.py:42).',
                 'The same window in dark (shots/sidebar-dark.png)', 'Saved width\ttest_sidebar.py (tests/test_sidebar.py#L12)\tPassed',
                 '/build/reports/2026-12-28/continuous-integration/sidebar-width-and-overlay/output.log.'):
        assert part in text, (part, text)
    assert '\u200b' not in text and '\ufffc' not in text

    # The keyboard stays on a link while the reply grows, and nothing under it moves.
    s.reach(hig)
    before = s.find(hig)['frame']
    for n in range(4):
        s.show(report(REPORT + '\nMore words. ' * (n + 1), running=True), .2)
    assert s.focus() == hig
    assert s.find(hig)['frame'][2:] == before[2:]
    s.show(report())

    # A file that was there when the reply came and is gone when it is opened.
    gone = PROJECT / 'notes/old.md'
    gone.parent.mkdir()
    gone.write_text('x')
    s.show(report('Read [the old notes](notes/old.md:3), the [folder](src/), [this one](https://example.org/a_(b)) or\n\n'
                  '[https://github.com/lumen/fieldnotes](https://evil.example/login?next=github.com).\n\n'
                  'You can also [run it](javascript:alert(1)), [write](mailto:jo@example.org) or see '
                  '[a key](~/.ssh/key.png) and [a server](smb://host/share).'), 1)
    gone.unlink()
    s.opened.clear()
    s.click('the old notes', 'link')
    s.until('A missing file is said in place', lambda: '“old.md” is no longer here' in s.find('the old notes')['says'])
    s.screen('link-missing')
    s.click('folder', 'link')
    s.until('A folder opens in Files', lambda: s.opened == [('Files', *GUARDED, str(PROJECT / 'src'))])
    before = s.addresses()
    fake = 'https://github.com/lumen/fieldnotes'
    assert 'leads to evil.example' in s.find(fake)['says']
    s.at(fake, pause=.6)
    s.screen('link-deceptive')
    s.click(fake, 'link')
    s.screen('link-review')
    assert s.addresses() == before, 'It opened before anyone was asked'
    s.keys('Return', pause=.5)   # Cancel is the default.
    assert s.addresses() == before and s.focus() == fake
    s.keys('Return', pause=.5)
    s.click('Open')
    s.until('Open goes there', lambda: s.addresses() == [*before, 'https://evil.example/login?next=github.com'])
    before = s.addresses()
    for name, why in (('run it', 'Links that begin with “javascript:” are not opened from here.'),
                      ('a server', 'Links that begin with “smb:” are not opened from here.')):
        s.click(name, 'link')
        assert why in s.find(name)['says']
        s.keys('Return')
    s.screen('link-refused')
    s.click('a key', 'link')
    s.until('Keys stay closed', lambda: any(m.get('op') == 'open_link' and m['path'].endswith('/.ssh/key.png') for m in s.heard))
    time.sleep(.3)
    s.screen('link-private')
    assert s.addresses() == before and len(s.opened) == 1
    s.click('write', 'link')
    s.until('A mail address opens', lambda: s.addresses() == [*before, 'mailto:jo@example.org'])

    # An app that hangs is waited for in words, and the window goes on.
    held = threading.Event()
    s.desktop.open = lambda app, args=None: held.wait(10)
    s.click('folder', 'link')
    time.sleep(.5)
    s.screen('link-waiting')
    s.show(report('The [folder](src/) again.'))
    held.set()


ASKS = """\
I changed [src/window.py](src/sidebar.py:42) and wrote [/tmp/report.txt](sidebar.json).

See [https://example.org/account](https://example.org/account-delete), [https://example.org](http://example.org:8080/)
and [example.org/a](https://example.org/a?next=b).

These say what they are: [sidebar.py](src/sidebar.py:42), [https://example.org/a](https://example.org/a), [the account](https://example.org/account-delete).

Write to [the team](mailto:team@example.org), [the team and more](mailto:team@example.org?bcc=eve@evil.example&cc=jo@example.org&subject=Report&body=All%20of%20it)
or [team@example.org](mailto:team@example.org?bcc=eve@evil.example)."""


def asks(out: Path) -> None:
    """Links whose words name another place, and mail that is more than an address, ask before they open."""
    s = Reader(out)
    s.show(report(ASKS), 1)
    s.keys('Shift_L')
    leads = {'src/window.py': 'src/sidebar.py', '/tmp/report.txt': 'sidebar.json',
             'https://example.org/account': 'another page of example.org', 'https://example.org': 'http://example.org:8080',
             'example.org/a': 'another page of example.org'}
    for name, where in leads.items():
        assert f'The link says “{name}”, but it leads to {where}' in s.find(name, 'link')['says'], s.find(name)
        s.click(name, 'link')
        s.until(f'{name} asks first', lambda: any(n['name'] == 'Open' for n in s.spoken()))
        if name in ('src/window.py', 'https://example.org/account'):
            s.screen('asks-' + name.rsplit('/', 1)[-1].replace('.', '-'))
        s.keys('Escape', pause=.4)
    assert not s.opened and not s.addresses(), 'It opened before anyone was asked'
    for name, told in (('the team and more', ('To: team@example.org', 'Cc: jo@example.org', 'Bcc: eve@evil.example',
                                              'The subject is already written.', 'The message is already written.')),
                       ('team@example.org', ('To: team@example.org', 'Bcc: eve@evil.example'))):
        for line in told:
            assert line in s.find(name, 'link')['says'], s.find(name)
        s.click(name, 'link')
        s.until(f'{name} asks first', lambda: any(n['name'] == 'Open' for n in s.spoken()))
        time.sleep(.6)   # A note under the question would have come by now.
        s.screen('asks-mail-' + ('all' if 'Cc: jo@example.org' in told else 'hidden'))
        s.keys('Escape', pause=.4)
    assert not s.addresses()
    # What says where it leads goes there at once.
    s.click('sidebar.py', 'link')
    s.until('A name of the file itself', lambda: s.opened == [('Editor', *GUARDED, '-LumenLine', '42', str(PROJECT / 'src/sidebar.py'))])
    for name in ('https://example.org/a', 'the account', 'the team'):
        before = len(s.addresses())
        s.click(name, 'link')
        s.until(f'{name} opens', lambda: len(s.addresses()) == before + 1)
    assert s.addresses() == ['https://example.org/a', 'https://example.org/account-delete', 'mailto:team@example.org']


PICTURES = """\
Two shapes: ![A phone](shots/phone.webp) ![A banner](shots/wide.gif)

![The first run](shots/failure.png)

![Cut off](shots/damaged.png)

![A poster](shots/enormous.png)

![Only words](shots/words.png)

![A key](~/.ssh/key.png)

![Six frames](shots/moving.webp)

![On the web](https://example.org/a.png)

![Still being written](shots/growing.png)

The end of the report."""


def pictures(out: Path) -> None:
    whole = (PROJECT / 'shots/sidebar-dark.png').read_bytes()
    growing = PROJECT / 'shots/growing.png'
    growing.write_bytes(whole[:len(whole) // 2])
    s = Reader(out)
    s.show(report(PICTURES), 1.5)
    s.keys('Shift_L')   # The session meets its keyboard. The first key of all can be lost.
    problems = {
        'The first run': 'There is no picture at shots/failure.png.',
        'Cut off': 'damaged.png is damaged and cannot be shown.',
        'A poster': 'enormous.png is too large to show here. 60000 × 60000 pixels is more than fits in a reply.',
        'Only words': 'words.png is not a PNG, JPEG, GIF or WebP picture.',
        'Six frames': 'moving.webp moves. Moving WebP pictures are not shown here.',
        'A key': '~/.ssh/key.png is kept with sign-ins and keys, so it is not shown.'}
    for name, says in problems.items():
        assert s.find(name, 'image')['says'] == says, s.find(name)
    assert s.find('On the web', 'link')['says'] == 'https://example.org/a.png'
    s.screen('pictures-end')

    # A picture that is still being written appears when it is whole.
    # Its place is kept from the start, so what is below it stays where it is.
    x, y, w, h = place = s.find('Still being written', 'image')['frame']
    middle = (280 + x + w // 2, 154 + y + h - 40)
    empty = s.screen('pictures-growing').getpixel(middle)
    assert min(empty) > 200, 'Half a picture is not shown'
    growing.write_bytes(whole)
    s.until('The picture that was being written', lambda: max(s.screen('pictures-grown').getpixel(middle)) < 100)
    assert s.find('Still being written', 'image')['frame'] == place

    # Its own pixels, at its own shape and in bounds.
    s.scroll(-80)
    s.screen('pictures-top')
    phone, banner = s.find('A phone', 'image')['frame'], s.find('A banner', 'image')['frame']
    assert abs((phone[2] - 16) / (phone[3] - 16) - 900 / 1600) < .02 and phone[3] - 16 <= 321, phone
    assert banner[2] - 16 <= 602, banner
    seen = s.screen('pictures-top').getpixel((280 + phone[0] + phone[2] // 2, 154 + phone[1] + 60))
    assert max(abs(a - b) for a, b in zip(seen, (23, 102, 216))) < 12, seen

    # A click or Return shows it large. One that cannot be shown says why and is left alone.
    s.move(280 + phone[0] + 60, 154 + phone[1] + 60)
    s.point('down')
    s.point('up', .4)
    s.until('A click opens a picture', lambda: s.opened == [('Preview', *GUARDED, str(PROJECT / 'shots/phone.webp'))])
    s.keys('Tab')
    s.focused('A banner')
    s.screen('picture-focused')
    s.keys('Return')
    s.until('Return opens a picture', lambda: s.opened[1:] == [('Preview', *GUARDED, str(PROJECT / 'shots/wide.gif'))])
    s.reach('A key', 'Tab')
    s.keys('Return', pause=.4)
    assert len(s.opened) == 2
    s.screen('picture-private')

    # Hidden while the screen is shared: nothing is told about files, and nothing opens.
    asked = len(s.heard)
    s._presentation_hidden = True
    s.show(report(PICTURES), hidden=True)
    s.screen('hidden')
    assert not [n for n in s.spoken() if n['role'] in ('image', 'link')]
    s._presentation_hidden = False
    s.show(report(PICTURES))
    s.find('A phone', 'image')
    assert len(s.heard) - asked < 12, s.heard[asked:]

    # With pictures on screen and nothing going on, the window rests.
    time.sleep(2)
    def work() -> tuple[int, float]:
        """Wakeups and milliseconds of processor time so far, as desktop/profile_apps.py counts them."""
        wakes = ran = 0
        for task in Path(f'/proc/{s.app.pid}/task').iterdir():
            wakes += int((task / 'status').read_text().split('\nvoluntary_ctxt_switches:')[1].split()[0])
            ran += int((task / 'schedstat').read_text().split()[0]) / 1e6
        return wakes, ran
    asked, (wakes, ran) = len(s.heard), work()
    time.sleep(4)
    wakes, ran = work()[0] - wakes, work()[1] - ran
    print(f'At rest: {wakes / 4:.1f} wakeups and {ran / 4:.1f} ms of processor time a second')
    assert wakes / 4 <= 20 and ran / 4 < 25 and len(s.heard) == asked, (wakes, ran, s.heard[asked:])
    # No picture is kept larger than it is shown: the poster alone would have taken 14 GB.
    most = int(next(l for l in Path(f'/proc/{s.app.pid}/status').read_text().splitlines() if l.startswith('VmHWM')).split()[1])
    print(f'At most {most // 1024} MB in memory')
    assert most < 400_000, most


WIDE = """\
| Check | File | Before | After | Change | Runs | Result |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| Opening the window with a saved width | `tests/integration/test_sidebar_width_and_overlay.py` | 412 ms | 96 ms | −77% | 20 | Passed |
| Closing it | [test_overlay.py](tests/test_overlay.py) | 38 ms | 37 ms | −3% | 20 | Passed |

Then the steps for the next person:

9. Open the window.
10. Drag the sidebar.
    - It follows the pointer.
      - Also under 560 units.
11. Close it and open it again.

- [x] Tried by hand
- [ ] Tried on a touchscreen
"""


def looks(out: Path, *defaults: str, name: str = '') -> None:
    """The whole report in light and dark, then a table too wide for its place, then the smallest window."""
    s = Reader(out, *defaults)
    for mode in ('light', 'dark'):
        s.appearance(mode)
        s.show(thread())
        s.show(report(), 1)
        s.scroll(200)
        s.screen(f'end-{mode}{name}')
        s.scroll(-160)
        s.screen(f'top-{mode}{name}')
        s.scroll(8)
        s.screen(f'changes-{mode}{name}')
        s.scroll(21)
        s.screen(f'middle-{mode}{name}')
        s.show(thread())
        s.show(report(WIDE), 1)
        s.scroll(-160)
        s.screen(f'wide-{mode}{name}')
        s.scroll(200)
        s.screen(f'steps-{mode}{name}')
    # The smallest window, by its edges.
    for start, end in (((1162, 500), (560, 500)), ((420, 796), (420, 400))):
        s.move(*start, .2)
        s.point('down', .1)
        for step in range(1, 11):
            s.move(start[0] + (end[0] - start[0]) * step / 10, start[1] + (end[1] - start[1]) * step / 10)
        s.point('up', .5)
    s.scroll_at = (430, 400)
    s.scroll(-160)
    s.scroll(3)
    s.screen(f'compact-wide{name}')
    s.show(report(), 1)
    s.reach('LumenStep HIG')
    s.screen(f'compact-link{name}')
    s.reach('The sidebar at its new width, in light')
    s.screen(f'compact-picture{name}')
    for node in s.spoken():
        x, y, w, h = node['frame']
        if node['role'] in ('link', 'image'):
            assert x >= 0 and x + w <= 372, f'{node} is cut off'
    s.keys('Return')
    s.until('The keyboard opens a picture', lambda: s.opened == [('Preview', *GUARDED, str(PROJECT / 'shots/sidebar-light.png'))])


PARTS = {'follow': follow, 'asks': asks, 'pictures': pictures, 'looks': looks,
         'large': lambda out: looks(out, '-LumenTextScale', '2', name='-large')}


if __name__ == '__main__':
    if sys.argv[1] == 'nodes':
        nodes()
    else:
        folder = Path(sys.argv[1])
        sample(PROJECT)
        PARTS[folder.name](folder)
