# SPDX-License-Identifier: GPL-2.0-or-later
"""A tab whose program runs in a container, and New Tab in Container. See live.py.

There is no Podman here. kit/container-link-stand-in.c stands in for its two ends, and a script for the program
Terminal asks for a list and opens a shell with. Never point this at the host's Podman.
"""
import json
import os
from pathlib import Path
import shlex
import socket
import subprocess
import time

import live
from live import GLib, active, call, crash, exporter, run, sessions, start, tmux, types, until, work

if types:
    import gi
    gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi

WEB, DATABASE, SHELL_LESS = 'a1' * 32, 'b2' * 32, 'c3' * 32
pictures = Path('/out') if types else None
stand_ins = work / 'stand-ins'
asked, listing, program = stand_ins / 'asked', stand_ins / 'list', stand_ins / 'program'
helpers = []


def prepare():
    stand_ins.mkdir()
    source = Path(__file__).resolve().parents[2] / 'kit/container-link-stand-in.c'
    subprocess.run(['gcc', '-o', stand_ins / 'conmon', source], check=True)
    (stand_ins / 'podman').write_bytes((stand_ins / 'conmon').read_bytes())
    (stand_ins / 'podman').chmod(0o755)
    program.write_text(f'''#!/bin/bash
here={shlex.quote(str(stand_ins))}
printf '%s' "$1" >>"$here/asked"; printf '\\t%s' "${{@:2}}" | tr '\\n' ' ' >>"$here/asked"; echo >>"$here/asked"
case $1 in
ps) . "$here/list" ;;
exec)
    socket=$here/${{3:0:12}}
    if [ ! -S "$socket" ]; then echo 'Error: no such container' >&2; exit 125; fi
    echo 'made-up shell'
    LUMEN_STAND_IN_SOCKET=$socket exec "$here/podman" "$@" ;;
esac
''')
    program.chmod(0o755)
    asked.touch()
    live.env['LUMEN_TERMINAL_PODMAN'] = str(program)
    lists((WEB, 'web'), (DATABASE, 'database'))


def lists(*containers, raw=None):
    """What the stand-in answers from now on."""
    raw = raw if raw is not None else ''.join(f'{container}\t{name}\n' for container, name in containers)
    (stand_ins / 'answer').write_text(raw)
    listing.write_text('cat "$here/answer"\n')


def helper(container, name, at=None):
    """The end of a container that a client joins. Returns where."""
    path = stand_ins / (at or container[:12])        # the path of a socket is short
    helpers.append(subprocess.Popen(
        [stand_ins / 'conmon', '-c', container, '-n', name, '--exec-attach', '--socket', path], stdin=subprocess.PIPE))
    until(path.exists, 'no helper')
    return path


def asks(what):
    return [line.split('\t') for line in asked.read_text().splitlines() if line.split('\t')[0] == what]


def pane(sid):
    return next((p for p in sessions() if p['session_id'] == sid), {})


def types_in(sid, *keys):
    tmux('send-keys', '-t', f'{sid}:', *keys)


def in_container(sid, container, name):
    until(lambda: pane(sid).get('container') == container, f'not in {name}')
    assert pane(sid)['container_name'] == name, pane(sid)


def in_none(sid, seconds=0):
    """`seconds` to stay so."""
    until(lambda: pane(sid) and 'container' not in pane(sid), 'still in a container')
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        now = pane(sid)
        assert now and 'container' not in now and 'container_name' not in now, now
        time.sleep(0.1)


def join(path):
    return f'LUMEN_STAND_IN_SOCKET={path} {stand_ins}/podman exec -it made-up sh'


# --- What a person hears and sees ---

def nodes():
    """Everything Terminal says of itself, as (role, name, node)."""
    found, look = [], []
    desktop = Atspi.get_desktop(0)
    desktop.clear_cache()
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app and 'Terminal' in (app.get_name() or ''):
            look.append(app)
    while look:
        node = look.pop()
        try:
            node.clear_cache()
            found.append((node.get_role_name(), node.get_name() or '', node))
            look += [child for i in range(node.get_child_count()) if (child := node.get_child_at_index(i))]
        except GLib.Error:
            continue        # it went away while it was read
    return found


def named(*words, role=None):
    return next((node for kind, name, node in nodes()
                 if all(word in name for word in words) and (not role or role == kind)), None)


def hears(*words):
    return until(lambda: named(*words), f'nothing is called {words}: {[(r, n) for r, n, _ in nodes()][:60]}')


def key(*names, held=()):
    words = ['wtype', '-s', '150']
    for name in held:
        words += ['-M', name]
    for name in names:
        words += ['-k', name, '-s', '60']
    for name in reversed(held):
        words += ['-m', name]
    subprocess.run(words, check=True)
    time.sleep(0.3)


def picture(name):
    if exporter == 'app':
        time.sleep(0.5)
        subprocess.run(['grim', pictures / f'{name}.png'], check=True)


def rows():
    """The rows of the open context menus."""
    return [name for kind, name, _ in nodes() if kind == 'menu item' or kind == 'menu']


def focus_plus():
    plus = next(node for kind, name, node in nodes() if name == 'New Tab' and 'button' in kind)
    assert plus.get_component_iface().grab_focus()
    time.sleep(0.2)


def open_menu():
    """New Tab in Container under the + button, by keyboard."""
    focus_plus()
    key('F10', held=['shift'])
    until(lambda: 'New Tab in Container' in rows(), f'no context menu: {[(r, n) for r, n, _ in nodes()][:60]}')
    key('Down', 'Return')


def close_menu():
    key('Escape', 'Escape', 'Escape')
    until(lambda: 'New Tab in Container' not in rows(), 'the menu is still open')


def bar():
    """Terminal's menu as the panel shows it, by title: (id, enabled, children). Returns how to ask, and to read it."""
    owner = live.bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'GetNameOwner',
                               GLib.Variant('(s)', (live.BUS,)), None, 0, 3000, None).unpack()[0]

    def ask(method, args):
        return live.bus.call_sync(owner, '/org/lumenstep/MenuBar', 'com.canonical.dbusmenu', method, args, None, 0, 5000, None)

    def tree(node):
        return {p.get('label', ''): (i, p.get('enabled', True), tree((i, p, c))) for i, p, c in node[2]}

    def layout():
        return tree(ask('GetLayout', GLib.Variant('(iias)', (0, -1, []))).unpack()[1])
    terminal, told = layout()['Terminal'][0], 0

    def read():
        """Terminal's menu while it is open: the panel asks again each second."""
        nonlocal told
        if time.monotonic() - told > 1:
            time.sleep(0.15)
            ask('AboutToShow', GLib.Variant('(i)', (terminal,)))
            told = time.monotonic()
        return layout()['Terminal'][2]
    return ask, read


# --- Tests ---

def a_tab_says_where_it_is():
    terminal = start()
    sid = until(active, 'no first tab')
    until(lambda: sid in tmux('list-clients', '-F', '#{session_name}'), 'no shell')
    in_none(sid, 1.5)
    if not types:
        assert pane(sid)['elevated']        # this container's account is root

    web = helper(WEB, 'web')
    types_in(sid, join(web), 'Enter')
    in_container(sid, WEB, 'web')
    if types:
        hears('1  web · ', 'in container web', 'tab 1 of 1')
        picture('tab-shell-light')
    else:
        assert pane(sid)['elevated']
    # Put away it is no longer what the tab shows, and back it is.
    types_in(sid, 'C-z')
    in_none(sid, 1)
    types_in(sid, 'fg', 'Enter')
    in_container(sid, WEB, 'web')
    types_in(sid, 'C-d')
    in_none(sid)
    if types:
        until(lambda: not named('in container'), 'the tab still says it')

    # In the background it is not in front either.
    types_in(sid, f'sleep 900 | {join(web)} >/dev/null &', 'Enter')
    in_none(sid, 2)
    types_in(sid, 'kill %1; clear', 'Enter')

    # A script that comes to it late, in a group whose leader is another program.
    types_in(sid, f'sh -c "sleep 2; echo now; {join(web)}; :"', 'Enter')
    in_none(sid, 1)
    in_container(sid, WEB, 'web')
    types_in(sid, 'C-d')
    in_none(sid)

    # Podman at other work, joined to something that is no container.
    path = stand_ins / 'elsewhere'
    with socket.socket(socket.AF_UNIX) as other:
        other.bind(str(path))
        other.listen()
        types_in(sid, join(path), 'Enter')
        other.accept()
        in_none(sid, 3)
        types_in(sid, 'C-d')

    # A container chooses its name. It is shown on one line, in its own order and not too long.
    odd = helper(DATABASE, 'a\u202eb\x1b[31m\nc' + 'x' * 100, at='odd')
    types_in(sid, join(odd), 'Enter')
    until(lambda: 'container' in pane(sid), 'not in the odd one')
    name = pane(sid)['container_name']
    assert name.startswith('a b [31m c') and '…' in name and len(name) <= 49 and name.isprintable(), repr(name)
    types_in(sid, 'C-d')
    in_none(sid)
    return terminal, sid


ITEM = 'New Tab in Container'
LOOKING, NONE, SILENT, FAILED = ('Looking for containers…', 'No containers are running', 'Podman is not answering',
                                 'Containers could not be listed')


def fresh(terminal, *args):
    """Terminal as it starts, with nothing asked yet and its tabs back."""
    crash(terminal)
    asked.write_text('')
    terminal = start(*args)
    until(active, 'the tabs did not come back')
    time.sleep(1)
    return terminal


class Menu:
    """New Tab in Container where this run looks: in the menu bar, or by keyboard under the + button."""

    def __enter__(self):
        if exporter == 'menus':
            self.ask, self.read = bar()
        else:
            open_menu()
        return self

    def __exit__(self, *_):
        if exporter == 'app' and ITEM in rows():
            close_menu()

    def rows(self):
        """What is listed, in order."""
        if exporter == 'menus':
            return list(self.read()[ITEM][2])
        now = rows()[::-1]
        return [row for row in now if row not in ('New Tab', ITEM)]

    def lists(self, *names, seconds=20):
        until(lambda: self.rows() == list(names), f'not {names}: {self.rows()}', seconds)

    def choose(self, name):
        if exporter == 'menus':
            number = self.read()[ITEM][2][name][0]
            self.ask('Event', GLib.Variant('(isvu)', (number, 'clicked', GLib.Variant('s', ''), 0)))
        else:
            key(*['Down'] * self.rows().index(name), 'Return')


def new_tab(name, container):
    """Choose one, and return its session."""
    before, tabs = len(asks('exec')), {p['session_id'] for p in sessions()}
    with Menu() as menu:
        until(lambda: name in menu.rows(), f'not listed: {menu.rows()}')
        menu.choose(name)
    until(lambda: len(asks('exec')) > before, 'nothing was started')
    command, = asks('exec')[before:]
    # Podman gets the number and Terminal's own words, never the name.
    assert command[1:5] == ['-it', container, 'sh', '-c'] and len(command) == 6 and command[5], command
    sid = until(lambda: (now := active()) not in (None, *tabs) and now, 'no new tab')
    assert sid in tmux('list-sessions', '-F', '#{session_name}'), 'it would not outlive Terminal'
    return sid


def gone(sid):
    until(lambda: sid not in tmux('list-sessions', '-F', '#{session_name}'), 'the session did not end')
    until(lambda: pane(sid).get('running') in (None, False), 'the tab did not notice')


def a_new_tab(terminal):
    with Menu() as menu:
        menu.lists('database', 'web')
        picture('menu-light')
    sid = new_tab('web', WEB)
    in_container(sid, WEB, 'web')
    # The tab is called like its container, and says so once.
    hears('  web, in container web, tab 2 of 2')
    picture('tab-light')
    # It outlives Terminal, and comes back as what it was.
    crash(terminal)
    terminal = start()
    in_container(sid, WEB, 'web')
    until(lambda: active() == sid, 'another tab is in front')
    hears('  web, in container web, tab 2 of 2')
    assert len(asks('exec')) == 1
    # The shell ends, and with it the session, as any other.
    time.sleep(0.5)
    key('d', held=['ctrl'])
    gone(sid)
    hears('Exited · web', 'exited', 'tab 2 of 2')
    # Only the tab that opened it knows how to go there again.
    again = new_tab('web', WEB)
    in_container(again, WEB, 'web')
    key('d', held=['ctrl'])
    gone(again)
    assert hears('Restart Shell').get_action_iface().do_action(0)
    until(lambda: len(asks('exec')) == 3, 'it did not go there again')
    assert asks('exec')[2] == asks('exec')[1]
    in_container(active(), WEB, 'web')
    hears('  web, in container web')
    until(lambda: active() in tmux('list-clients', '-F', '#{session_name}'), 'not attached')
    time.sleep(0.5)
    key('d', held=['ctrl'])
    gone(active())
    return terminal


def a_container_that_does_not_open():
    lists((SHELL_LESS, 'broken'), (WEB, 'web'))
    time.sleep(5.2)         # what was listed a moment ago is good for that long
    with Menu() as menu:
        menu.lists('broken', 'web')
    sid = new_tab('broken', SHELL_LESS)
    screen = until(lambda: 'Press Return' in (now := tmux('capture-pane', '-p', '-t', f'{sid}:')) and now, 'no reason')
    for said in ('This container could not be opened.', 'It may have been stopped or removed', 'Error: no such container'):
        assert said in screen, screen
    assert 'container' not in pane(sid), pane(sid)
    picture('refused-light')
    key('Return')
    gone(sid)


def names_that_are_not_nice(terminal):
    evil, plain, unnamed, twin = 'e5' * 32, 'f6' * 32, '07' * 32, '18' * 32
    letters = '\u202e'
    lists(raw=f'{evil}\t$(touch {stand_ins}/bad);\x1b]0;x\x07{letters}--help\n'
              f'{plain}\tsame\n{twin}\tsame\n{unnamed}\t\n'
              f'--privileged\targ\n{"A1" * 32}\tcapitals\n{"a1" * 31}\tshort\n{WEB}x\tlong\n{WEB};id\tmore\n'
              f'not a line\n\n\t\t\n{evil}\tagain\n')
    terminal = fresh(terminal)
    shown = f'$(touch {stand_ins}/bad); ]0;x --help'
    if len(shown) > 48:
        shown = shown[:24] + '…' + shown[-24:]
    with Menu() as menu:
        menu.lists(*sorted([shown, unnamed[:12], 'same', f'same ({twin[:12]})'], key=str.lower))
    helper(evil, 'evil')
    sid = new_tab(shown, evil)
    in_container(sid, evil, 'evil')
    assert not (stand_ins / 'bad').exists()
    key('d', held=['ctrl'])
    gone(sid)
    # Bytes that are no text, and more than a menu can show.
    (stand_ins / 'answer').write_bytes(f'{WEB}\t'.encode() + b'\xff\xfe\n' +
                                       b''.join(b'%064x\tbox %03d\n' % (i, i) for i in range(140)))
    terminal = fresh(terminal)
    with Menu() as menu:
        until(lambda: '41 more are running' in menu.rows(), f'not cut: {menu.rows()}')
        assert len(menu.rows()) == 101
    return terminal


def nothing_to_list(terminal):
    lists()
    terminal = fresh(terminal)
    with Menu() as menu:
        menu.lists(NONE)
        picture('none-light')
    listing.write_text('echo broken >&2; exit 125\n')
    terminal = fresh(terminal)
    with Menu() as menu:
        menu.lists(FAILED)
    # An answer that takes its time comes into the menu that is open.
    lists((WEB, 'web'))
    listing.write_text('sleep 2; cat "$here/answer"\n')
    terminal = fresh(terminal)
    with Menu() as menu:
        menu.lists(LOOKING, seconds=1.5)
        menu.lists('web')
    # Without Podman there is nothing to offer.
    live.env['LUMEN_TERMINAL_PODMAN'] = '/nowhere/podman'
    terminal = fresh(terminal)
    if exporter == 'menus':
        assert ITEM not in bar()[1]()
    else:
        focus_plus()
        key('F10', held=['shift'])
        until(lambda: rows().count('New Tab') >= 1, 'no menu')
        assert ITEM not in rows()
        key('Escape')
    live.env['LUMEN_TERMINAL_PODMAN'] = str(program)
    return terminal


def one_that_hangs(terminal):
    """The window goes on while Podman does not answer, and gives up on it after a few seconds."""
    listing.write_text('trap "" TERM; sleep 60 & wait; wait\n')
    terminal = fresh(terminal)
    worst, quiet = 0, 0
    for _ in range(20):
        began = time.monotonic()
        sessions()
        quiet = max(quiet, time.monotonic() - began)
        time.sleep(0.05)
    with Menu() as menu:
        menu.lists(LOOKING, seconds=2)
        picture('looking-light')
        end = time.monotonic() + 3
        while time.monotonic() < end:
            began = time.monotonic()
            assert sessions()
            worst = max(worst, time.monotonic() - began)
            time.sleep(0.02)
        menu.lists(SILENT)
    print(f'answers within {worst * 1000:.0f} ms while Podman hangs, {quiet * 1000:.0f} ms before')
    assert worst < 0.25, worst
    return terminal


def at_rest(terminal):
    """Podman is asked when somebody looks, not while they type."""
    lists((WEB, 'web'))
    terminal = fresh(terminal)
    sid = active()
    subprocess.run(['wtype', '-s', '150', '-d', '40', 'echo what a person types in a while'], check=True)
    key('Return')
    for name in 'f', 'f':
        key(name, held=['ctrl', 'shift'])
        key('Escape')
    key('t', held=['ctrl', 'shift'])
    until(lambda: active() != sid, 'no new tab')
    time.sleep(1.5)
    key('d', held=['ctrl'])
    subprocess.run(['wlrctl', 'pointer', 'move', '40', '40'], check=True)
    time.sleep(1.5)
    assert not asks('ps'), asks('ps')
    return terminal


def looks(terminal, first):
    """Pictures for a person to judge."""
    long = helper('d4' * 32, 'a-container-with-quite-a-long-name-for-a-tab')
    lists((WEB, 'web'), (DATABASE, 'database'), ('d4' * 32, 'a-container-with-quite-a-long-name-for-a-tab'))
    for name, mode, options in (('dark', 'dark', []), ('large', 'light', ['-LumenTextScale', '2'])):
        (work / 'lumen-appearance').write_text(f'{mode} 1766D8 0')
        terminal = fresh(terminal, *options)
        with Menu() as menu:
            until(lambda: 'web' in menu.rows(), 'not listed')
            picture(f'menu-{name}')
        sid = new_tab('web', WEB)
        in_container(sid, WEB, 'web')
        types_in(first, join(long), 'Enter')
        in_container(first, 'd4' * 32, 'a-container-with-quite-a-long-name-for-a-tab')
        picture(f'tab-{name}')
        types_in(first, 'C-d')
        key('d', held=['ctrl'])
        gone(sid)
    return terminal


prepare()


def test():
    terminal, first = a_tab_says_where_it_is()
    if not types:
        return
    terminal = a_new_tab(terminal)
    a_container_that_does_not_open()
    terminal = names_that_are_not_nice(terminal)
    terminal = nothing_to_list(terminal)
    terminal = one_that_hangs(terminal)
    terminal = at_rest(terminal)
    if exporter == 'app':
        looks(terminal, first)


try:
    run(test, 'Container')
except BaseException:
    if types:
        subprocess.run(['grim', pictures / 'failed.png'], check=False)
    raise
finally:
    for proc in helpers:
        proc.kill()
