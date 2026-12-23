# SPDX-License-Identifier: GPL-2.0-or-later
"""Supervise desktop/shell.py with bounded auto-restart for installed sessions."""
from __future__ import annotations

from datetime import datetime, timezone
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time
from typing import Callable, Mapping, Sequence, TextIO

MAX_RESTARTS = 3
WINDOW_SECONDS = 60.0
BACKOFF_SECONDS = (0.5, 1.0, 2.0)
RESTART_ENV = 'LUMEN_SHELL_RESTART'


class _StopRequested(BaseException):
    """Internal control-flow exception raised when the supervisor receives a stop signal."""


def should_supervise(env: Mapping[str, str] | None = None) -> bool:
    """Return True only for installed, non-test sessions."""
    environ = os.environ if env is None else env
    return bool(environ.get('LUMEN_INSTALLED')) and 'LUMEN_SESSION_TEST' not in environ


def wayland_socket_path(env: Mapping[str, str] | None = None) -> Path | None:
    """Resolve the active Wayland display socket path from the environment."""
    environ = os.environ if env is None else env
    display = environ.get('WAYLAND_DISPLAY', '')
    if not display:
        return None
    path = Path(display)
    if path.is_absolute():
        return path
    runtime = environ.get('XDG_RUNTIME_DIR', '')
    if not runtime:
        return None
    return Path(runtime) / display


def compositor_alive(env: Mapping[str, str] | None = None, *, timeout: float = 0.5) -> bool:
    """Verify the Wayland compositor is still accepting connections."""
    path = wayland_socket_path(env)
    if path is None:
        return False
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.settimeout(timeout)
            sock.connect(str(path))
        return True
    except OSError:
        return False


def normalize_exit_code(returncode: int) -> int:
    """Map Popen return codes (negative for signals) to POSIX exit codes."""
    if returncode < 0:
        return 128 + (-returncode)
    return returncode


def describe_exit(returncode: int) -> str:
    """Return a human-readable description of a process exit status or signal."""
    if returncode < 0:
        sig = -returncode
        try:
            name = signal.Signals(sig).name
        except ValueError:
            return f'signal {sig}'
        return f'signal {sig} ({name})'
    return f'exit status {returncode}'


def _log(message: str, *, stderr: TextIO, out_dir: str | None) -> None:
    stderr.write(f'lumenstep-shell-supervisor: {message}\n')
    stderr.flush()
    if out_dir:
        try:
            log_path = Path(out_dir) / 'shell-supervisor.log'
            if log_path.parent.is_dir():
                stamp = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
                with log_path.open('a', encoding='utf-8') as handle:
                    handle.write(f'{stamp} {message}\n')
        except OSError:
            pass


def _terminate_child(proc: subprocess.Popen[bytes] | None) -> None:
    if proc is None or proc.poll() is not None:
        return
    try:
        proc.terminate()
    except OSError:
        return
    try:
        proc.wait(timeout=3.0)
    except subprocess.TimeoutExpired:
        try:
            proc.kill()
        except OSError:
            pass
        try:
            proc.wait(timeout=3.0)
        except subprocess.TimeoutExpired:
            pass


def supervise(
    command: Sequence[str],
    *,
    env: Mapping[str, str] | None = None,
    max_restarts: int = MAX_RESTARTS,
    window_seconds: float = WINDOW_SECONDS,
    backoff_seconds: Sequence[float] = BACKOFF_SECONDS,
    clock: Callable[[], float] = time.monotonic,
    sleep: Callable[[float], None] = time.sleep,
    check_compositor: Callable[[Mapping[str, str]], bool] = compositor_alive,
    install_signals: bool = True,
    stderr: TextIO | None = None,
) -> int:
    """Run command and restart it on abnormal exits within a bounded crash window."""
    if not command:
        raise ValueError('command must not be empty')

    base_env = dict(os.environ if env is None else env)
    err = sys.stderr if stderr is None else stderr
    out_dir = base_env.get('LUMEN_OUT')
    allow_restart = should_supervise(base_env)

    active_proc: list[subprocess.Popen[bytes] | None] = [None]
    stop_signal: list[int | None] = [None]
    previous_handlers: dict[int, object] = {}

    def _on_stop(signum: int, _frame: object) -> None:
        stop_signal[0] = signum
        raise _StopRequested()

    if install_signals:
        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            previous_handlers[sig] = signal.getsignal(sig)
            signal.signal(sig, _on_stop)

    restart_times: list[float] = []
    attempt = 0

    try:
        while True:
            if stop_signal[0] is not None:
                return 128 + stop_signal[0]

            child_env = dict(base_env)
            if attempt == 0:
                child_env.pop(RESTART_ENV, None)
            else:
                child_env[RESTART_ENV] = '1'

            try:
                fd = child_env.get('LUMEN_POWER_FD')
                proc = subprocess.Popen(list(command), stdin=subprocess.DEVNULL, env=child_env,
                                        pass_fds=(int(fd),) if fd else ())
            except OSError as exc:
                _log(f'failed to launch shell ({exc})', stderr=err, out_dir=out_dir)
                return 127

            active_proc[0] = proc
            rc = proc.wait()
            active_proc[0] = None

            if stop_signal[0] is not None:
                return 128 + stop_signal[0]

            if rc == 0:
                return 0

            exit_code = normalize_exit_code(rc)
            reason = describe_exit(rc)

            if not allow_restart:
                _log(f'shell exited abnormally ({reason}); auto-restart disabled',
                     stderr=err, out_dir=out_dir)
                return exit_code

            if not check_compositor(base_env):
                _log(f'shell exited abnormally ({reason}); Wayland display is unavailable, stopping session',
                     stderr=err, out_dir=out_dir)
                return exit_code

            now = clock()
            restart_times = [t for t in restart_times if now - t <= window_seconds]
            if len(restart_times) >= max_restarts:
                _log(
                    f'shell exited abnormally ({reason}); crash-loop limit reached '
                    f'({max_restarts} restarts within {int(window_seconds)}s), stopping session',
                    stderr=err,
                    out_dir=out_dir,
                )
                return exit_code

            delay = backoff_seconds[min(len(restart_times), len(backoff_seconds) - 1)] if backoff_seconds else 0.0
            restart_times.append(now)
            attempt += 1
            _log(
                f'shell exited abnormally ({reason}); restarting '
                f'({len(restart_times)}/{max_restarts} in {int(window_seconds)}s) after {delay:.1f}s',
                stderr=err,
                out_dir=out_dir,
            )

            if delay > 0:
                sleep(delay)

            if stop_signal[0] is not None:
                return 128 + stop_signal[0]

            if not check_compositor(base_env):
                _log('Wayland display disappeared during restart backoff, stopping session',
                     stderr=err, out_dir=out_dir)
                return exit_code
    except _StopRequested:
        _terminate_child(active_proc[0])
        active_proc[0] = None
        return 128 + (stop_signal[0] or signal.SIGTERM)
    finally:
        _terminate_child(active_proc[0])
        active_proc[0] = None
        for sig, handler in previous_handlers.items():
            signal.signal(sig, handler)


def main(argv: Sequence[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if args and args[0] == '--':
        args = args[1:]
    if not args:
        args = ['/usr/bin/python3', '-B', '-E', '-s', '-u', '/usr/lib/lumenstep/desktop/shell.py']
    return supervise(args)


if __name__ == '__main__':
    raise SystemExit(main())
