# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive Assistant's chat list for desktop/assistant-sidebar-test. The broker here is a stand-in.

What each row says while chats work, wait, finish, fail and grow old; the closed folder, the
keyboard, spoken names, the narrowest and collapsed list, large text and Reduce Motion.
Pictures go to build/assistant-sidebar/.
"""
import io
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time

import testenv

testenv.isolate(integration=True)

CLAUDE = {'id': 'claude', 'name': 'Claude Code', 'protocol': 'claude_stream', 'installed': True, 'authState': 'signed_in'}
SECRET = 'git push https://x:SECRET-TOKEN@example.invalid'
# Every phrase the list once accepted from a chat's status. An agent can title a tool with any.
PHRASES = ('Starting…', 'Responding…', 'Working…', 'Resuming…', 'Reading text in the image on this device…',
           'Question skipped', 'Permission denied', 'Summarizing section 1 of 3 ·', 'Using a tool')
TALL = 'Can we make the input box a little taller?'
DOCK = 'Add a vertical Dock on the left or right'
MEMORY = 'Identify Python memory use'
TIMER = 'Fix the flaky timer test'
EXPORT = 'Rename the export menu'
TRAIN = 'Plan the train trip to the coast'
LOGO = 'Sketch a logo'
STYLUS = 'Stylus notes and sketching'
BATTERY = 'Pen and stylus battery status'


def controls() -> None:
    """Child process: every named control on screen, with its frame and whether it has the keyboard."""
    import gi
    gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi
    Atspi.init()
    found = []

    def walk(obj):
        name = obj.get_name() or ''
        focused = obj.get_state_set().contains(Atspi.StateType.FOCUSED)
        if name or focused:
            box = obj.get_extents(Atspi.CoordType.WINDOW)
            if focused and not name:
                name = f'(unnamed {obj.get_role_name()} at {box.x},{box.y} {box.width}x{box.height})'
            if box.width > 1 and box.height > 1:
                found.append([name, focused, box.x, box.y, box.width, box.height])
        for i in range(obj.get_child_count()):
            child = obj.get_child_at_index(i)
            if child:
                walk(child)

    desktop = Atspi.get_desktop(0)
    for i in range(desktop.get_child_count()):
        application = desktop.get_child_at_index(i)
        if application and 'Assistant' in (application.get_name() or ''):
            walk(application)
    print(json.dumps(found))


def elsewhere() -> None:
    """Child process: a window of another app, to take the keyboard from Assistant."""
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gtk
    window = Gtk.Window(title='Elsewhere')
    window.set_default_size(360, 240)
    window.show()
    Gtk.main()


def chats(now: float) -> list[dict]:
    def chat(number: int, title: str, age: float, **values) -> dict:
        return {'id': f't-{number}', 'numeric_id': number, 'title': title, 'provider': 'claude', 'mode': 'safe',
                'messages': [{'id': f'u{number}', 'role': 'user', 'text': title},
                             {'id': f'a{number}', 'role': 'assistant', 'provider': 'claude', 'text': 'Done.'}],
                'starters': [], 'updated_at': now - age, 'activity_at': now - age, **values}

    working = chat(1, TALL, 420, running=True, turn_started=now - 420, status=SECRET, activity={'kind': 'tool'})
    working['messages'][-1]['tools'] = [{'id': 'x', 'label': SECRET, 'state': 'running'}]
    failed = chat(4, TIMER, 180, unread='a4')
    failed['messages'][-1]['error'] = 'The agent stopped before it finished.'
    stopped = chat(5, EXPORT, 3700, unread='a5')
    stopped['messages'][-1]['stopped'] = True
    return [working,
            chat(2, DOCK, 130, running=True, turn_started=now - 300,
                 pending_question={'id': 'q', 'question': SECRET, 'options': ['Left', 'Right']}),
            chat(3, MEMORY, 16 * 60, unread='a3'),
            failed, stopped,
            chat(6, TRAIN, 2 * 3600),
            chat(7, STYLUS, 300, group_id='release', group_title='Release work', running=True,
                 turn_started=now - 300, status=SECRET, activity={'kind': 'responding'}),
            chat(8, BATTERY, 3 * 86400, group_id='release', group_title='Release work'),
            chat(9, LOGO, 20 * 86400)]


def main(out: Path) -> None:
    from PIL import Image

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    server = socket.socket(socket.AF_UNIX)
    server.bind(str(runtime / 'lumen-assistant.sock'))
    server.listen()
    server.settimeout(20)
    heard: list[dict] = []
    now = time.time()
    threads = chats(now)
    active = 't-6'
    app = broker = None

    def appearance(mode: str) -> None:
        (runtime / 'lumen-appearance').write_text(f'{mode} 1766D8 0')

    def listen(connection) -> None:
        try:
            for line in connection.makefile('rb'):
                heard.append(json.loads(line))
        except OSError:
            pass

    def show(pause: float = .8) -> None:
        state = {'op': 'state', 'threads': threads, 'active_thread_id': active, 'providers': [CLAUDE],
                 'raise_window': False, 'mcp_enabled': True, 'auto_remove_worktrees': True}
        broker.sendall(json.dumps(state).encode() + b'\n')
        time.sleep(pause)

    def start(*options: str) -> None:
        """Start Assistant afresh, with the same chats as old as at the beginning."""
        nonlocal app, broker, threads, active
        threads, active = chats(time.time()), 't-6'
        if app:
            app.kill()  # it lives on for its broker after a polite request
            app.wait(10)
            broker.close()
        appearance('light')
        app = subprocess.Popen(['/out/LumenAssistant.app/LumenAssistant', '-GSBackend', 'libgnustep-wayland',
                                '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES', *options],
                               env=os.environ | {'LUMEN_SESSION': '1'},  # loads the accessibility bridge
                               stderr=(out / 'app.log').open('a'))
        broker, _ = server.accept()
        threading.Thread(target=listen, args=(broker,), daemon=True).start()
        show(2.5)

    def chat(title: str) -> dict:
        return next(t for t in threads if t['title'] == title)

    def screen(name: str | None = None) -> Image.Image:
        png = subprocess.check_output(['grim', '-'])
        if name:
            (out / f'{name}.png').write_bytes(png)
        return Image.open(io.BytesIO(png)).convert('RGB')

    def both(name: str) -> None:
        for mode in ('light', 'dark'):
            appearance(mode)
            time.sleep(.8)
            screen(f'{name}-{mode}')
        appearance('light')
        time.sleep(.4)

    def seen() -> list:
        probe = subprocess.run([sys.executable, '-B', __file__, 'controls'], capture_output=True, text=True,
                               timeout=20, check=True)
        return json.loads(probe.stdout)

    def find(start_of_name: str, wait: float = 4, *, scrolled: bool = False) -> list:
        """A control by the start of its name. scrolled also finds one out of the list's view."""
        deadline = time.monotonic() + wait
        while True:
            all_names = seen()
            for item in all_names:
                # One replaced by a state update lies above the window until it leaves the tree.
                if item[0].startswith(start_of_name) and (scrolled or item[3] > 0):
                    return item
            if time.monotonic() >= deadline:
                screen('not-found')
                raise AssertionError(f'No {start_of_name!r} among {[i[0] for i in all_names]}')
            time.sleep(.5)

    pointer = subprocess.Popen([sys.executable, '-B', str(Path(__file__).with_name('pointer.py'))],
                               stdin=subprocess.PIPE, text=True)

    def point(command: str, pause: float = .05) -> None:
        print(command, file=pointer.stdin, flush=True)
        time.sleep(pause)

    def at(x: float, y: float, pause: float = .2) -> None:
        """Move to a place in the window, which opens in the middle: 880 by 640 at 280,154."""
        point(f'{round((280 + x) * 1600 / 1440)} {round((154 + y) * 1000 / 900)}', pause)

    def away() -> None:
        at(700, 300)

    def click(start_of_name: str) -> None:
        _, _, x, y, w, h = find(start_of_name)
        at(x + w / 2, y + h / 2)
        point('down')
        point('up', .5)

    def key(*arguments: str, pause: float = .4) -> None:
        subprocess.run(['wtype', *arguments], check=True)
        time.sleep(pause)

    def side(width: int = 224) -> bytes:
        return screen().crop((280, 154, 280 + width - 2, 794)).tobytes()

    def moving(width: int = 224) -> bool:
        first = side(width)
        for _ in range(4):
            time.sleep(.19)
            if side(width) != first:
                return True
        return False

    def check_rows() -> None:
        for start_of_name in (
                f'{TALL}, Working for 7 minutes, Using a tool, ',
                f'{DOCK}, Needs answer 2 minutes ago, ',
                f'{MEMORY}, Finished 16 minutes ago, not yet seen, ',
                f'{TIMER}, Failed 3 minutes ago, not yet seen, ',
                f'{EXPORT}, Stopped 1 hour ago, not yet seen, ',
                f'{TRAIN}, Claude Code, last active 2 hours ago, ',
                f'{LOGO}, Claude Code, last active on ',
                'Open Release work, 2 chats, 1 working',
                f'Go to {STYLUS}, Working for 5 minutes'):
            find(start_of_name, scrolled=True)
        said = [item[0] for item in seen() if 'SECRET' in item[0] or 'git push' in item[0]]
        assert not said, f'A command reached the list: {said}'

    # With no keyboard on the seat, as on a touch-only tablet, no window is ever told it has one:
    # a reply counts as seen once the person presses in the window. This runs before any typing.
    start()
    away()
    chat(TRAIN)['unread'] = 'a6'
    show()
    read = {'op': 'mark_read', 'thread_id': 't-6', 'message_id': 'a6'}
    assert read not in heard, 'Read with nobody at the window'
    point('down')
    point('up', 1)
    assert read in heard, heard[-4:]

    # A computer with a keyboard has it before any window opens, and then only the compositor's
    # word counts. A headless seat has none until something types: keep one connected to the end.
    subprocess.Popen(['wtype', '-s', '3600000', '-k', 'Shift_L'])
    start()
    away()
    check_rows()
    assert moving(), 'The mark of a working chat stands still'
    both('list')
    # The tooltip is the spoken name.
    _, _, x, y, w, h = find(f'{TALL}, ')
    at(x + w / 2, y + h / 2, 1.2)
    screen('tooltip-light')
    away()

    # A turn starts, and a minute passes with no word from the broker.
    chat(LOGO).update(running=True, turn_started=time.time() - 40, updated_at=time.time() - 40,
                      activity_at=time.time() - 40, status=SECRET, activity={'kind': 'starting'})
    show()
    find(f'{LOGO}, Working, Starting, ')
    screen('turn-starts-light')
    find(f'{LOGO}, Working for 1 minute, Starting, ', wait=75)
    screen('minute-passes-light')

    # It finishes while another chat is shown, and opening it clears the mark.
    chat(LOGO).update(running=False, unread='a9', status='', activity_at=time.time())
    chat(LOGO).pop('turn_started')
    show()
    find(f'{LOGO}, Finished just now, not yet seen, ')
    both('finished')
    click(f'{LOGO}, ')
    assert {'op': 'select_thread', 'thread_id': 't-9'} in heard, heard[-4:]
    active = 't-9'
    show()
    assert {'op': 'mark_read', 'thread_id': 't-9', 'message_id': 'a9'} in heard, heard[-4:]
    chat(LOGO)['unread'] = ''
    away()
    show()
    find(f'{LOGO}, Claude Code, last active ')
    screen('opened-light')

    # Inside its folder a chat's row says the same.
    click('Open Release work')
    away()
    find(f'{STYLUS}, Working for ')
    find(f'{BATTERY}, Claude Code, last active 3 days ago, ')
    both('folder')
    click('All chats')
    away()

    # The keyboard's way into the list is Search Tabs, as before: the rows there say the same,
    # arrows move through them and Return opens one.
    key('-M', 'ctrl', '-M', 'shift', '-k', 'a', '-m', 'shift', '-m', 'ctrl')
    away()
    check = [f'{TALL}, Working for ', f'{DOCK}, Needs answer ', f'{TIMER}, Failed ']
    for start_of_name in check:
        find(start_of_name)
    both('search')
    before = len(heard)
    key('-k', 'Down')
    key('-k', 'Down')
    screen('search-keyboard-light')
    key('-k', 'Return', pause=.8)
    chosen = [m['thread_id'] for m in heard[before:] if m['op'] == 'select_thread']
    assert chosen and chosen[0] != 't-6', heard[before:]
    active = chosen[0]
    show()
    key('-M', 'ctrl', '-M', 'shift', '-k', 'a', '-m', 'shift', '-m', 'ctrl')
    key('-d', '20', 'timer')
    find(f'{TIMER}, ')
    screen('search-timer-light')
    key('-k', 'Escape')

    # The narrowest list, then collapsed.
    def drag_edge(start_x: float, end_x: float, y: float) -> None:
        at(start_x, y)
        point('down')
        at((start_x + end_x) / 2, y)
        at(end_x, y)
        point('up', .6)
        _, _, x, _, w, _ = find('Resize navigation pane')
        assert x + w / 2 < 200, f'The list did not narrow: {x}, {w}'


    start()
    away()

    # Whatever an agent calls a tool, none of it reaches the list or its search.
    for phrase in PHRASES:
        chat(TALL)['status'] = chat(STYLUS)['status'] = f'{phrase} {SECRET}'
        chat(TALL)['messages'][-1]['tools'][0]['label'] = f'{phrase} {SECRET}'
        show(.4)
        find(f'{TALL}, Working for 7 minutes, Using a tool, ')
        names = [item[0] for item in seen()]
        said = [name for name in names if 'SECRET' in name or 'git push' in name]
        assert not said, f'{phrase}: {said}'
    # Nor does anything but a known word with whole numbers in range.
    for activity, words in (({'kind': 'summarizing', 'part': 2, 'of': 5}, ', Summarizing section 2 of 5'),
                            ({'kind': 'summarizing', 'part': SECRET, 'of': 3}, ''),
                            ({'kind': 'summarizing', 'part': 5, 'of': 3}, ''),
                            ({'kind': 'summarizing', 'part': 1.5, 'of': 3}, ''),
                            ({'kind': SECRET}, ''), (SECRET, '')):
        chat(STYLUS)['activity'] = activity
        show(.6)
        name = find(f'Go to {STYLUS}, ', scrolled=True)[0]
        assert name == f'Go to {STYLUS}, Working for 5 minutes{words}', (activity, name)
    key('-M', 'ctrl', '-M', 'shift', '-k', 'a', '-m', 'shift', '-m', 'ctrl')
    key('-d', '20', 'SECRET')
    find('No matching tabs')
    key('-k', 'Escape')

    # A commit's checks say how they ended, and Search Tabs finds a chat by what its row says.
    for title, outcome, words in ((MEMORY, 'passed', 'CI passed'), (TIMER, 'failed', 'CI failed'),
                                  (EXPORT, 'unfinished', 'CI did not finish'), (LOGO, '', 'CI watch ended')):
        chat(title).update(unread='ci', ci_outcome=outcome, activity_at=time.time() - 120,
                           ci_status='CI · 111111111111 · 1 failure, 2 success')
    show()
    for title, words in ((MEMORY, 'CI passed'), (TIMER, 'CI failed'), (EXPORT, 'CI did not finish'),
                         (LOGO, 'CI watch ended')):
        find(f'{title}, {words} 2 minutes ago, not yet seen, ', scrolled=True)
    screen('ci-light')
    for term, title in (('did not finish', EXPORT), ('needs answer', DOCK), ('CI passed', MEMORY)):
        key('-M', 'ctrl', '-M', 'shift', '-k', 'a', '-m', 'shift', '-m', 'ctrl')
        key('-d', '20', term)
        find(f'{title}, ')
        find('1 of 9 tabs')
        key('-k', 'Escape')

    # Two windows. A reply is seen only in a window that has the keyboard, so going back to
    # one window must not read what another still shows unread.
    start()
    active = 't-9'
    show()
    find(f'{LOGO}, ')
    click(f'{LOGO}, ')
    show()
    active = 't-6'
    show()
    key('-M', 'ctrl', '-M', 'shift', '-k', 'n', '-m', 'shift', '-m', 'ctrl', pause=2.5)
    show()

    def titles() -> list[str]:
        return subprocess.check_output(['wlrctl', 'toplevel', 'list'], text=True).splitlines()

    def focus(title: str) -> None:
        subprocess.run(['wlrctl', 'toplevel', 'focus', f'title:{title}'], check=True)
        time.sleep(1.2)

    first, second = f'{LOGO} — Assistant', f'{TRAIN} — Assistant'
    assert sum(' — Assistant' in line for line in titles()) == 2, titles()
    assert any(first in line for line in titles()) and any(second in line for line in titles()), titles()
    other = subprocess.Popen([sys.executable, '-B', __file__, 'elsewhere'])
    time.sleep(2)

    def read_logo() -> list:
        return [m for m in heard if m['op'] == 'mark_read' and m['thread_id'] == 't-9']

    try:
        focus(first)
        focus('Elsewhere')
        before = len(read_logo())
        chat(LOGO).update(unread='b9', activity_at=time.time())
        show()
        assert len(read_logo()) == before, 'Read with the keyboard in another app'
        focus(second)
        show()
        assert len(read_logo()) == before, 'Read by going to the other Assistant window'
        screen('two-windows-light')
        focus(first)
        show()
        assert read_logo()[before:] == [{'op': 'mark_read', 'thread_id': 't-9', 'message_id': 'b9'}], read_logo()
        chat(LOGO)['unread'] = ''
        # The same with a reply that arrives while the other window is in use.
        focus(second)
        before = len(read_logo())
        chat(LOGO).update(unread='c9', activity_at=time.time())
        show()
        assert len(read_logo()) == before, 'Read behind the window with the keyboard'
        focus(first)
        show()
        assert len(read_logo()) == before + 1, read_logo()
    finally:
        other.kill()
        other.wait(5)

    # Minimized, a time is not redrawn, and it is brought up to date on the way back.
    start()
    away()
    chat(LOGO).update(activity_at=time.time() - 50)
    show()
    find(f'{LOGO}, Claude Code, last active just now')
    subprocess.run(['wlrctl', 'toplevel', 'minimize', f'title:{TRAIN} — Assistant'], check=True)
    time.sleep(20)
    subprocess.run(['wlrctl', 'toplevel', 'focus', f'title:{TRAIN} — Assistant'], check=True)
    time.sleep(1.5)
    find(f'{LOGO}, Claude Code, last active 1 minute ago')
    screen('back-from-minimized-light')

    start()
    away()
    drag_edge(219, 187, 320)
    away()
    both('narrowest')
    check_rows()
    key('-M', 'ctrl', '-k', 'b', '-m', 'ctrl', pause=1)
    away()
    both('collapsed')
    find(f'{TALL}, Working for 7 minutes, Using a tool, ')
    find(f'{TIMER}, Failed ')
    assert moving(48), 'The collapsed list lost the working mark'
    key('-M', 'ctrl', '-k', 'b', '-m', 'ctrl', pause=1)

    # Reduce Motion: the mark stands still and everything else is the same.
    start('-LumenReducedMotion', 'YES')
    away()
    check_rows()
    time.sleep(1)
    assert not moving(), 'The list moves under Reduce Motion'
    screen('reduce-motion-light')

    # Large text, at the usual width and at the narrowest.
    start('-LumenTextScale', '2')
    away()
    check_rows()
    both('large-text')
    drag_edge(219, 187, 320)
    away()
    both('large-text-narrowest')
    key('-M', 'ctrl', '-M', 'shift', '-k', 'a', '-m', 'shift', '-m', 'ctrl')
    key('-d', '20', 'Stylus')
    find(f'{STYLUS}, ')
    screen('large-text-search')
    key('-k', 'Return', pause=.8)
    active = 't-7'
    show()
    away()
    screen('large-text-folder')


if __name__ == '__main__':
    if sys.argv[1] == 'controls':
        controls()
    elif sys.argv[1] == 'elsewhere':
        elsewhere()
    else:
        main(Path(sys.argv[1]))
