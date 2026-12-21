# SPDX-License-Identifier: GPL-2.0-or-later
"""Supervise seat services for the installed desktop and optional preview."""
import os
from pathlib import Path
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


def monitor(children, lock_cmd, delay_file):
    try:
        delay = int(delay_file.read_text()) if delay_file else 600
    except (OSError, ValueError):
        delay = 600
    if delay not in (60, 300, 600, 900, 1800, 0):
        delay = 600
    timeout = ['timeout', str(delay), lock_cmd] if delay else []
    return start(children, 'swayidle', '-w', *timeout,
                 'before-sleep', lock_cmd, 'lock', lock_cmd)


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


def run(*, base_root=None, runtime=None, installed=None, shell_cmd=None,
        lock_cmd=None, idle_monitor=None):
    base = root if base_root is None else Path(base_root)
    run_dir = _runtime_path() if runtime is None else Path(runtime)
    is_installed = _is_installed() if installed is None else bool(installed)
    lock = str(base / 'lock') if lock_cmd is None else str(lock_cmd)
    delay_file = Path.home() / '.config/lumenstep-idle' if is_installed else None
    children = []
    start_idle = idle_monitor or (lambda: monitor(children, lock, delay_file))

    os.environ.pop('LD_LIBRARY_PATH', None)
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as control:
            control.bind(str(run_dir / 'seat-control'))
            control.settimeout(.4)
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
                threading.Thread(target=seat_power.serve, args=(server, lock), daemon=True).start()
            else:
                shell = start(children, *cmd)
            while shell.poll() is None:
                children[:] = [child for child in children if child is idle or child.poll() is None]
                if idle is not None and idle.poll() is not None:
                    (run_dir / 'idle-failed').touch()
                try:
                    request = control.recv(64)
                except socket.timeout:
                    continue
                if request == b'lock':
                    if subprocess.run([lock]).returncode:
                        (run_dir / 'lock-failed').touch()
                elif is_installed and (request == b'suspend' or request.startswith((b'brightness ', b'kbd-brightness '))):
                    seat_power.handle(request, lock, run_dir)
                elif not is_installed and request in (b'dark', b'light'):
                    from desktop.input_devices import set_dark
                    set_dark(Path(os.environ["LUMEN_CONFIG_ROOT"]), request == b'dark')
                elif request == b'idle':
                    if idle is not None:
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
        _cleanup(children)


def main():
    def _stop(signum, _frame):
        raise SystemExit(128 + signum)

    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, _stop)
    raise SystemExit(run())


if __name__ == '__main__':
    main()
