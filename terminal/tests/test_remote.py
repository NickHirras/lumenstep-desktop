# SPDX-License-Identifier: GPL-2.0-or-later
"""Remote SSH tab context and OSC 7 folder tracking in live Terminal + tmux. See live.py.

Uses a compiled C stand-in binary named `ssh` (so /proc/<pid>/comm is `ssh` and argv[0] ends in `/ssh`).
Never connects to the network or the host's SSH.
"""
import os
from pathlib import Path
import shlex
import subprocess
import time

import live
from live import GLib, active, run, sessions, start, tmux, types, until, work

if types:
    import gi
    gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi

pictures = Path('/out') if types else None
stand_ins = work / 'stand-ins'
fake_ssh = stand_ins / 'ssh'

FAKE_SSH_C = r'''
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    const char *hold = getenv("LUMEN_FAKE_SSH_HOLD");
    if (hold && hold[0] == '1') {
        sleep(5);
        return 0;
    }
    if (!isatty(0) || !isatty(1)) {
        return 0;
    }
    const char *osc7 = getenv("LUMEN_FAKE_SSH_OSC7");
    if (osc7 && osc7[0]) {
        printf("\033]7;%s\007", osc7);
        fflush(stdout);
    }
    const char *osc0 = getenv("LUMEN_FAKE_SSH_OSC0");
    if (osc0 && osc0[0]) {
        printf("\033]0;%s\007", osc0);
        fflush(stdout);
    }
    const char *banner = getenv("LUMEN_FAKE_SSH_BANNER");
    if (banner && banner[0]) {
        printf("%s\n", banner);
        fflush(stdout);
    }
    char buf[256];
    while (read(0, buf, sizeof(buf)) > 0) {
        for (int i = 0; i < (int)sizeof(buf) && buf[i]; i++) {
            if (buf[i] == 4) return 0; // Ctrl+D
        }
        memset(buf, 0, sizeof(buf));
    }
    return 0;
}
'''


def prepare():
    stand_ins.mkdir(parents=True, exist_ok=True)
    src = stand_ins / 'ssh.c'
    src.write_text(FAKE_SSH_C)
    subprocess.run(['gcc', '-O2', '-Wall', '-Wextra', '-o', str(fake_ssh), str(src)], check=True)
    fake_ssh.chmod(0o755)


def pane(sid):
    return next((p for p in sessions() if p['session_id'] == sid), {})


def types_in(sid, *keys):
    tmux('send-keys', '-t', f'{sid}:', *keys)


def wait_attached(sid):
    until(lambda: sid in tmux('list-clients', '-F', '#{session_name}'), 'shell did not attach')


def is_remote(sid, host, name):
    until(lambda: pane(sid).get('remote_host') == host and pane(sid).get('remote_name') == name,
          f'expected remote {host} -> {name}, got {pane(sid)}')


def is_local(sid, seconds=0):
    until(lambda: pane(sid) and 'remote_host' not in pane(sid) and 'remote_name' not in pane(sid),
          f'still remote: {pane(sid)}')
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        now = pane(sid)
        assert now and 'remote_host' not in now and 'remote_name' not in now, now
        time.sleep(0.1)


def set_appearance(mode):
    (work / 'lumen-appearance').write_text(f'{mode} 1766D8 0')
    time.sleep(0.5)


def nodes():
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
            continue
    return found


def named(*words):
    return next((node for _kind, name, node in nodes() if all(word in name for word in words)), None)


def hears(*words):
    return until(lambda: named(*words), f'nothing is called {words}: {[(r, n) for r, n, _ in nodes()][:60]}')


def key(*names, held=()):
    words = ['wtype', '-s', '120']
    for name in held:
        words += ['-M', name]
    for name in names:
        words += ['-k', name, '-s', '60']
    for name in reversed(held):
        words += ['-m', name]
    subprocess.run(words, check=True)
    time.sleep(0.25)


def type_text(text):
    subprocess.run(['wtype', '-d', '15', text], check=True)
    time.sleep(0.2)


def picture(name):
    if types and live.exporter == 'app':
        time.sleep(0.5)
        subprocess.run(['grim', str(pictures / f'{name}.png')], check=True)


def run_remote_tests():
    prepare()
    if types and live.exporter == 'app':
        set_appearance('light')
    start()
    sid = until(active, 'no first tab')
    wait_attached(sid)
    is_local(sid, 1.0)
    ssh_cmd = shlex.quote(str(fake_ssh))
    local_user = os.environ.get('USER') or 'lumen'

    # 1. Bare host -> shows host only, suppresses local ssh — <path> fallback.
    types_in(sid, f'{ssh_cmd} z16', 'Enter')
    is_remote(sid, 'z16', 'z16')
    if types:
        hears('1  z16', 'on z16', 'tab 1 of 1')
        assert not named('ssh — '), 'must suppress local ssh fallback title'
    types_in(sid, 'C-d')
    is_local(sid)

    # 2. Different user via user@host and -l user -> shows user@host.
    types_in(sid, f'{ssh_cmd} deploy@z16', 'Enter')
    is_remote(sid, 'deploy@z16', 'deploy@z16')
    if types:
        hears('1  deploy@z16', 'on deploy@z16', 'tab 1 of 1')
    types_in(sid, 'C-d')
    is_local(sid)

    types_in(sid, f'{ssh_cmd} -p 2222 -l deploy z16', 'Enter')
    is_remote(sid, 'deploy@z16', 'deploy@z16')
    types_in(sid, 'C-d')
    is_local(sid)

    # 3. Remote OSC 7 updates live tab title to host · remote folder.
    types_in(sid, f'LUMEN_FAKE_SSH_OSC7=file://z16/home/nick/project {ssh_cmd} z16', 'Enter')
    is_remote(sid, 'z16', 'z16')
    if types:
        hears('z16 · /home/nick/project', 'on z16')
    else:
        until(lambda: 'file://z16/home/nick/project' in tmux('display-message', '-p', '-t', f'{sid}:', '#{pane_path}'),
              'tmux did not record OSC 7 pane_path')
    types_in(sid, 'C-z')
    is_local(sid, 0.5)
    types_in(sid, 'fg', 'Enter')
    is_remote(sid, 'z16', 'z16')
    if types:
        hears('z16 · /home/nick/project', 'on z16')
    # Exit abruptly via SIGKILL (leaving tmux pane_path stale) and verify `ssh nas` does not leak z16's folder.
    tmux('send-keys', '-t', f'{sid}:', 'C-\\')
    is_local(sid, 0.5)
    types_in(sid, f'{ssh_cmd} nas', 'Enter')
    is_remote(sid, 'nas', 'nas')
    if types:
        hears('1  nas, on nas')
        assert not named('/home/nick/project'), 'stale OSC 7 leaked across hosts'
    types_in(sid, 'C-d')
    is_local(sid)

    # 4. Redundant remote OSC 0 prefix matching localuser@host is stripped.
    types_in(sid, f'LUMEN_FAKE_SSH_OSC0="{local_user}@z16: ~/work" {ssh_cmd} z16', 'Enter')
    is_remote(sid, 'z16', 'z16')
    if types:
        hears('z16 · ~/work', 'on z16')
        assert not named(f'{local_user}@z16:'), 'redundant user@host prefix was not stripped'
    types_in(sid, 'C-d')
    is_local(sid)

    # 5. Non-TTY pipe and -N tunnel must never trigger remote status while alive.
    types_in(sid, f'echo x | LUMEN_FAKE_SSH_HOLD=1 {ssh_cmd} z16 | cat', 'Enter')
    is_local(sid, 2.0)
    types_in(sid, 'C-c')
    types_in(sid, f'LUMEN_FAKE_SSH_HOLD=1 {ssh_cmd} -N z16', 'Enter')
    is_local(sid, 2.0)
    types_in(sid, 'C-c')

    # 6. Wayland multi-tab screenshots: local tab 1, active remote z16 tab 2, deploy@z16 tab 3 + Search Tabs.
    if types and live.exporter == 'app':
        types_in(sid, 'printf "\\033]0;bash — ~/lumenstep-desktop\\007"; clear', 'Enter')
        hears('~/lumenstep-desktop')
        key('t', held=['ctrl', 'shift'])
        sid2 = until(lambda: (now := active()) != sid and now, 'tab 2 did not open')
        wait_attached(sid2)
        types_in(sid2,
                 f'LUMEN_FAKE_SSH_OSC7=file://z16/home/nick/project '
                 f'LUMEN_FAKE_SSH_BANNER="Connected to z16 (nick@z16:/home/nick/project)" '
                 f'{ssh_cmd} z16', 'Enter')
        is_remote(sid2, 'z16', 'z16')
        hears('z16 · /home/nick/project', 'on z16')

        key('t', held=['ctrl', 'shift'])
        sid3 = until(lambda: (now := active()) not in (sid, sid2) and now, 'tab 3 did not open')
        wait_attached(sid3)
        types_in(sid3,
                 f'LUMEN_FAKE_SSH_BANNER="Connected as deploy on z16" '
                 f'{ssh_cmd} deploy@z16', 'Enter')
        is_remote(sid3, 'deploy@z16', 'deploy@z16')
        hears('deploy@z16', 'on deploy@z16')

        # Focus tab 2 (z16 · /home/nick/project) for Light & Dark captures.
        key('2', held=['alt'])
        until(lambda: active() == sid2, 'did not switch to tab 2')
        set_appearance('light')
        picture('remote-light')
        set_appearance('dark')
        picture('remote-dark')

        # Open Search Tabs (Ctrl+Shift+L) and type z16 to verify live host filtering.
        key('l', held=['ctrl', 'shift'])
        type_text('z16')
        time.sleep(0.4)
        picture('remote-search-dark')
        key('Escape')
        set_appearance('light')


if __name__ == '__main__':
    run(run_remote_tests, 'Remote SSH')
