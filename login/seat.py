# SPDX-License-Identifier: GPL-2.0-or-later
"""Supervise seat services for the installed desktop and optional preview."""
import os
from pathlib import Path
import shlex
import shutil
import signal
import socket
import subprocess


import seat_power


root = Path('/usr/lib/lumenstep')


def _runtime_path():
    return Path(os.environ['LUMEN_RUN'])


def _is_installed():
    return bool(os.getenv('LUMEN_INSTALLED'))


def start(children, *args):
    child = subprocess.Popen(args, stdin=subprocess.DEVNULL)
    children.append(child)
    return child


# swayidle runs commands through a shell. Pass only a quoted path and a fixed
# verb. A session that is closing has no listener, which is not an error.
SEND = ('import socket,sys;s=socket.socket(socket.AF_UNIX,socket.SOCK_DGRAM);'
        's.setblocking(False);s.connect_ex(sys.argv[1]) or s.send(sys.argv[2].encode())')


def _request_command(runtime_dir, verb):
    return shlex.join(('/usr/bin/python3', '-I', '-S', '-c', SEND,
                       str(Path(runtime_dir) / 'seat-control'), verb))


def build_swayidle_args(lock_cmd, policy, *, runtime_dir=None, wlopm_bin=None):
    """Return swayidle's arguments for a policy from seat_power.load_power_policy."""
    lock = shlex.quote(str(lock_cmd))
    args = ['-w']
    if not policy['keep_unlocked']:
        if (runtime_dir and policy['dim_delay'] > 0
                and 1 <= policy['dim_percent'] < policy['restore_percent'] <= 100):
            args += ['timeout', str(policy['dim_delay']), _request_command(runtime_dir, 'dim-apply'),
                     'resume', _request_command(runtime_dir, 'dim-restore')]
        wlopm = wlopm_bin or shutil.which('wlopm')
        if policy['display_off'] > 0 and wlopm:
            wlopm = shlex.quote(str(wlopm))
            off, on = f"{wlopm} --off '*'", f"{wlopm} --on '*'"
            if runtime_dir:
                marker = shlex.quote(str(Path(runtime_dir) / 'display-off'))
                off += f' && touch {marker}'
                on += f' && rm -f {marker}'
            args += ['timeout', str(policy['display_off']), off, 'resume', on]
        if policy['lock_delay'] > 0:
            args += ['timeout', str(policy['lock_delay']), lock]
        if runtime_dir and policy['sleep_delay'] > 0 and not policy['keep_awake']:
            verb = 'hybrid-sleep' if policy['sleep_action'] == 'hybrid-sleep' else 'suspend'
            args += ['timeout', str(policy['sleep_delay']), _request_command(runtime_dir, verb)]
    return [*args, 'before-sleep', lock, 'lock', lock]


def monitor(children, lock_cmd, delay_file, runtime_dir=None):
    policy = seat_power.load_power_policy(runtime_dir, delay_file)
    return start(children, 'swayidle',
                 *build_swayidle_args(lock_cmd, policy, runtime_dir=runtime_dir))


def _cleanup(children):
    for child in children:
        if child.poll() is None:
            try:
                child.terminate()
            except OSError:
                pass
    for child in children:
        try:
            child.wait(timeout=3)
        except subprocess.TimeoutExpired:
            try:
                child.kill()
            except OSError:
                pass
            child.wait()


def waiting_requests(control):
    """The next request and all that queued behind it.

    A slider asks for a new level many times a second, and logind can take
    longer than that. Of several levels in a row for one light only the last
    is kept, so the light never trails behind the hand. The same goes for
    several requests to read the idle policy again.
    """
    kept = [control.recv(64)]
    control.settimeout(0)
    try:
        for _ in range(64):
            request = control.recv(64)
            verb = request.partition(b' ')[0]
            if verb in (b'brightness', b'kbd-brightness', b'idle') and verb == kept[-1].partition(b' ')[0]:
                kept[-1] = request
            else:
                kept.append(request)
    except BlockingIOError:
        pass
    finally:
        control.settimeout(.4)
    return kept


def run(*, base_root=None, runtime=None, installed=None, shell_cmd=None,
        lock_cmd=None, idle_monitor=None):
    base = root if base_root is None else Path(base_root)
    run_dir = _runtime_path() if runtime is None else Path(runtime)
    is_installed = _is_installed() if installed is None else bool(installed)
    lock = str(base / 'lock') if lock_cmd is None else str(lock_cmd)
    delay_file = Path.home() / '.config/lumenstep-idle' if is_installed else None
    children = []
    start_idle = idle_monitor or (lambda: monitor(children, lock, delay_file, run_dir))
    inhibitors = seat_power.InhibitorManager() if is_installed else None

    def update_inhibitors():
        if inhibitors is not None:
            inhibitors.update(seat_power.load_power_policy(run_dir, delay_file))

    os.environ.pop('LD_LIBRARY_PATH', None)
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as control:
            control.bind(str(run_dir / 'seat-control'))
            control.settimeout(.4)
            update_inhibitors()
            idle = start_idle()
            if idle is not None and idle not in children:
                children.append(idle)
            cmd = (base / 'start-shell',) if shell_cmd is None else tuple(shell_cmd)
            if is_installed and shell_cmd is None:
                import threading
                server, client = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
                with client:
                    fd = client.fileno()
                    shell = subprocess.Popen(cmd, stdin=subprocess.DEVNULL,
                                             env=dict(os.environ, LUMEN_POWER_FD=str(fd)),
                                             pass_fds=(fd,))
                    children.append(shell)
                threading.Thread(target=seat_power.serve, args=(server, lock, inhibitors), daemon=True).start()
            else:
                shell = start(children, *cmd)
            while shell.poll() is None:
                children[:] = [child for child in children if child is idle or child.poll() is None]
                if idle is not None and idle.poll() is not None:
                    (run_dir / 'idle-failed').touch()
                try:
                    requests = waiting_requests(control)
                except socket.timeout:
                    continue
                for request in requests:
                    if request == b'lock':
                        if subprocess.run([lock]).returncode:
                            (run_dir / 'lock-failed').touch()
                    elif is_installed and seat_power.accepts(request):
                        if request in (b'suspend', b'hybrid-sleep') and inhibitors is not None:
                            inhibitors.release_sleep()
                        seat_power.handle(request, lock, run_dir)
                    elif not is_installed and request in (b'dark', b'light'):
                        from desktop.input_devices import set_dark
                        set_dark(Path(os.environ["LUMEN_CONFIG_ROOT"]), request == b'dark')
                    elif request == b'idle':
                        update_inhibitors()
                        if idle is not None:
                            # swayidle runs pending resume commands before it exits,
                            # so a new policy never strands a dark or dimmed display.
                            idle.terminate()
                            idle.wait()
                            if idle in children:
                                children.remove(idle)
                        (run_dir / 'idle-failed').unlink(missing_ok=True)
                        idle = start_idle()
                        if idle is not None and idle not in children:
                            children.append(idle)
            rc = shell.returncode
            return 128 - rc if rc < 0 else rc
    finally:
        try:
            _cleanup(children)
        finally:
            if inhibitors is not None:
                inhibitors.close()
                # The control socket is gone, so restore an idle dim directly.
                seat_power.handle(b'dim-restore', lock, run_dir)


def main():
    def _stop(signum, _frame):
        raise SystemExit(128 + signum)

    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, _stop)
    raise SystemExit(run())


if __name__ == '__main__':
    main()
