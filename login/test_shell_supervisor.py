# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and integration tests for login/shell_supervisor.py and login/seat.py."""
import io
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest

import seat
import shell_supervisor as sup


LOGIN_DIR = Path(__file__).resolve().parent


def _write_script(directory: Path, name: str, body: str) -> Path:
    path = directory / name
    path.write_text(f'#!{sys.executable}\n{body}\n', encoding='utf-8')
    path.chmod(0o755)
    return path


class _FakeWaylandServer:
    """Minimal listening AF_UNIX socket simulating an active Wayland compositor."""

    def __init__(self, runtime_dir: Path, name: str = 'wayland-test'):
        self.runtime_dir = runtime_dir
        self.name = name
        self.path = runtime_dir / name
        self._sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self._sock.bind(str(self.path))
        self._sock.listen(8)

    def close(self, *, unlink: bool = True) -> None:
        try:
            self._sock.close()
        except OSError:
            pass
        if unlink:
            self.path.unlink(missing_ok=True)


class ShellSupervisorTests(unittest.TestCase):
    def setUp(self) -> None:
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        self.tmp = Path(area.name)
        self.runtime = self.tmp / 'run'
        self.out = self.runtime / 'out'
        self.out.mkdir(parents=True)
        self.wayland = _FakeWaylandServer(self.runtime)
        self.addCleanup(self.wayland.close)

    def _base_env(self, **overrides: str | None) -> dict[str, str]:
        env = {
            'PATH': os.environ.get('PATH', '/usr/bin:/bin'),
            'XDG_RUNTIME_DIR': str(self.runtime),
            'WAYLAND_DISPLAY': self.wayland.name,
            'LUMEN_INSTALLED': '1',
            'LUMEN_OUT': str(self.out),
        }
        for key, value in overrides.items():
            if value is None:
                env.pop(key, None)
            else:
                env[key] = value
        return env

    def test_clean_exit_does_not_restart(self) -> None:
        log_file = self.tmp / 'runs.txt'
        script = _write_script(self.tmp, 'clean.py', f"""
import os
from pathlib import Path
with Path({str(log_file)!r}).open('a') as f:
    f.write(os.environ.get('LUMEN_SHELL_RESTART', 'NONE') + '\\n')
raise SystemExit(0)
""")
        err = io.StringIO()
        # Even if a stale LUMEN_SHELL_RESTART leaked in, initial run must clear it.
        rc = sup.supervise(
            [str(script)],
            env=self._base_env(LUMEN_SHELL_RESTART='1'),
            backoff_seconds=(0.0,),
            install_signals=False,
            stderr=err,
        )
        self.assertEqual(rc, 0)
        self.assertEqual(log_file.read_text().splitlines(), ['NONE'])
        self.assertEqual(err.getvalue(), '')

    def test_supervised_child_receives_valid_devnull_stdin_on_fd_zero(self) -> None:
        log_file = self.tmp / 'stdin_fd.txt'
        script = _write_script(self.tmp, 'check_stdin.py', f"""
import os
from pathlib import Path
st = os.fstat(0)
devnull = os.stat(os.devnull)
Path({str(log_file)!r}).write_text(f'{{st.st_rdev == devnull.st_rdev}}\\n')
""")
        # Simulate labwc spawning supervisor with fd 0 closed in a child probe.
        probe = _write_script(self.tmp, 'closed_stdin_probe.py', f"""
import os, sys
sys.path.insert(0, {str(LOGIN_DIR)!r})
import shell_supervisor as sup
os.close(0)
raise SystemExit(sup.supervise([{str(script)!r}], env={self._base_env()!r}, install_signals=False))
""")
        completed = subprocess.run([sys.executable, str(probe)], capture_output=True, text=True)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(log_file.read_text().strip(), 'True')

    def test_abnormal_exit_restarts_with_restart_flag_and_preserves_diagnostics(self) -> None:
        log_file = self.tmp / 'runs.txt'
        script = _write_script(self.tmp, 'crash_once.py', f"""
import os, sys
from pathlib import Path
p = Path({str(log_file)!r})
runs = p.read_text().splitlines() if p.exists() else []
with p.open('a') as f:
    f.write(os.environ.get('LUMEN_SHELL_RESTART', 'NONE') + '\\n')
if not runs:
    sys.stderr.write('simulated shell traceback\\n')
    raise SystemExit(7)
raise SystemExit(0)
""")
        err = io.StringIO()
        sleeps: list[float] = []
        rc = sup.supervise(
            [str(script)],
            env=self._base_env(),
            backoff_seconds=(0.5, 1.0, 2.0),
            sleep=sleeps.append,
            install_signals=False,
            stderr=err,
        )
        self.assertEqual(rc, 0)
        self.assertEqual(log_file.read_text().splitlines(), ['NONE', '1'])
        self.assertEqual(sleeps, [0.5])
        self.assertIn('exit status 7', err.getvalue())
        self.assertIn('restarting (1/3', err.getvalue())
        supervisor_log = (self.out / 'shell-supervisor.log').read_text()
        self.assertIn('exit status 7', supervisor_log)

    def test_signal_crash_restarts_and_normalizes_exit_code_on_limit(self) -> None:
        log_file = self.tmp / 'sig_runs.txt'
        script = _write_script(self.tmp, 'sig_crash.py', f"""
import os, signal
from pathlib import Path
with Path({str(log_file)!r}).open('a') as f:
    f.write(os.environ.get('LUMEN_SHELL_RESTART', 'NONE') + '\\n')
os.kill(os.getpid(), signal.SIGKILL)
""")
        err = io.StringIO()
        rc = sup.supervise(
            [str(script)],
            env=self._base_env(),
            max_restarts=2,
            backoff_seconds=(0.1, 0.2),
            sleep=lambda _: None,
            install_signals=False,
            stderr=err,
        )
        self.assertEqual(rc, 128 + signal.SIGKILL)
        self.assertEqual(log_file.read_text().splitlines(), ['NONE', '1', '1'])
        self.assertIn('SIGKILL', err.getvalue())
        self.assertIn('crash-loop limit reached', err.getvalue())

    def test_burst_limit_stops_crash_loop(self) -> None:
        log_file = self.tmp / 'loop.txt'
        script = _write_script(self.tmp, 'always_fail.py', f"""
import os
from pathlib import Path
with Path({str(log_file)!r}).open('a') as f:
    f.write(os.environ.get('LUMEN_SHELL_RESTART', 'NONE') + '\\n')
raise SystemExit(42)
""")
        err = io.StringIO()
        sleeps: list[float] = []
        now = [100.0]

        def fake_clock() -> float:
            now[0] += 1.0
            return now[0]

        rc = sup.supervise(
            [str(script)],
            env=self._base_env(),
            max_restarts=3,
            window_seconds=60.0,
            backoff_seconds=(0.5, 1.0, 2.0),
            clock=fake_clock,
            sleep=sleeps.append,
            install_signals=False,
            stderr=err,
        )
        self.assertEqual(rc, 42)
        # 1 initial launch + 3 restarts = 4 total invocations.
        self.assertEqual(log_file.read_text().splitlines(), ['NONE', '1', '1', '1'])
        self.assertEqual(sleeps, [0.5, 1.0, 2.0])
        self.assertIn('crash-loop limit reached (3 restarts within 60s)', err.getvalue())
        # Append-only log captures every crash and final give-up.
        log_lines = (self.out / 'shell-supervisor.log').read_text().splitlines()
        self.assertEqual(len(log_lines), 4)

    def test_burst_window_slides_after_stable_runtime(self) -> None:
        log_file = self.tmp / 'sliding.txt'
        script = _write_script(self.tmp, 'five_then_ok.py', f"""
import os
from pathlib import Path
p = Path({str(log_file)!r})
count = len(p.read_text().splitlines()) if p.exists() else 0
with p.open('a') as f:
    f.write(os.environ.get('LUMEN_SHELL_RESTART', 'NONE') + '\\n')
raise SystemExit(0 if count >= 4 else 1)
""")
        err = io.StringIO()
        # Advance clock by 25s each crash: within any 60s window there are <= 2 prior restarts.
        timestamps = iter([10.0, 35.0, 60.0, 85.0, 110.0])
        rc = sup.supervise(
            [str(script)],
            env=self._base_env(),
            max_restarts=3,
            window_seconds=60.0,
            backoff_seconds=(0.5,),
            clock=lambda: next(timestamps),
            sleep=lambda _: None,
            install_signals=False,
            stderr=err,
        )
        self.assertEqual(rc, 0)
        self.assertEqual(log_file.read_text().splitlines(), ['NONE', '1', '1', '1', '1'])

    def test_compositor_gone_stops_immediately(self) -> None:
        log_file = self.tmp / 'no_wayland.txt'
        script = _write_script(self.tmp, 'fail.py', f"""
from pathlib import Path
with Path({str(log_file)!r}).open('a') as f:
    f.write('run\\n')
raise SystemExit(1)
""")
        # Case 1: unlinked socket.
        self.wayland.close(unlink=True)
        err = io.StringIO()
        rc = sup.supervise(
            [str(script)],
            env=self._base_env(),
            backoff_seconds=(0.5,),
            sleep=lambda _: self.fail('should not sleep when compositor is gone'),
            install_signals=False,
            stderr=err,
        )
        self.assertEqual(rc, 1)
        self.assertEqual(log_file.read_text().splitlines(), ['run'])
        self.assertIn('Wayland display is unavailable', err.getvalue())

        # Case 2: stale socket file left on disk with no listening server.
        stale = _FakeWaylandServer(self.runtime, 'wayland-stale')
        stale.close(unlink=False)
        self.assertTrue(stale.path.exists())
        self.assertFalse(sup.compositor_alive(self._base_env(WAYLAND_DISPLAY='wayland-stale')))
        stale.path.unlink(missing_ok=True)

        # Case 3: WAYLAND_DISPLAY unset.
        self.assertFalse(sup.compositor_alive(self._base_env(WAYLAND_DISPLAY=None)))

    def test_compositor_disappears_during_backoff_aborts_restart(self) -> None:
        log_file = self.tmp / 'backoff_drop.txt'
        script = _write_script(self.tmp, 'fail_backoff.py', f"""
from pathlib import Path
with Path({str(log_file)!r}).open('a') as f:
    f.write('run\\n')
raise SystemExit(5)
""")
        err = io.StringIO()

        def drop_compositor(_delay: float) -> None:
            self.wayland.close(unlink=True)

        rc = sup.supervise(
            [str(script)],
            env=self._base_env(),
            backoff_seconds=(0.5,),
            sleep=drop_compositor,
            install_signals=False,
            stderr=err,
        )
        self.assertEqual(rc, 5)
        self.assertEqual(log_file.read_text().splitlines(), ['run'])
        self.assertIn('disappeared during restart backoff', err.getvalue())

    def test_preview_and_test_sessions_bypass_auto_restart(self) -> None:
        log_file = self.tmp / 'bypass.txt'
        script = _write_script(self.tmp, 'fail_once.py', f"""
from pathlib import Path
with Path({str(log_file)!r}).open('a') as f:
    f.write('run\\n')
raise SystemExit(3)
""")
        # Preview mode: LUMEN_INSTALLED unset.
        err = io.StringIO()
        rc = sup.supervise(
            [str(script)],
            env=self._base_env(LUMEN_INSTALLED=None),
            backoff_seconds=(0.0,),
            install_signals=False,
            stderr=err,
        )
        self.assertEqual(rc, 3)
        self.assertEqual(log_file.read_text().splitlines(), ['run'])
        self.assertIn('auto-restart disabled', err.getvalue())

        # Test run: LUMEN_SESSION_TEST set in installed mode.
        log_file.unlink()
        err = io.StringIO()
        rc = sup.supervise(
            [str(script)],
            env=self._base_env(LUMEN_SESSION_TEST='1'),
            backoff_seconds=(0.0,),
            install_signals=False,
            stderr=err,
        )
        self.assertEqual(rc, 3)
        self.assertEqual(log_file.read_text().splitlines(), ['run'])
        self.assertIn('auto-restart disabled', err.getvalue())

    def test_sigterm_stops_supervisor_and_child_without_restart(self) -> None:
        started = self.tmp / 'started'
        runs = self.tmp / 'runs'
        child = _write_script(self.tmp, 'long_child.py', f"""
import time
from pathlib import Path
with Path({str(runs)!r}).open('a') as f:
    f.write('run\\n')
Path({str(started)!r}).touch()
time.sleep(30)
""")
        proc = subprocess.Popen(
            [sys.executable, '-u', str(LOGIN_DIR / 'shell_supervisor.py'), '--', str(child)],
            env=self._base_env(),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        deadline = time.monotonic() + 5.0
        while not started.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertTrue(started.exists(), 'child did not start')

        proc.terminate()
        stdout, stderr = proc.communicate(timeout=5.0)
        self.assertEqual(proc.returncode, 128 + signal.SIGTERM, stderr)
        self.assertEqual(runs.read_text().splitlines(), ['run'])

    def test_seat_keeps_servicing_control_while_supervised_shell_restarts(self) -> None:
        setup_runs = self.tmp / 'setup.txt'
        shell_runs = self.tmp / 'shell.txt'
        lock_runs = self.tmp / 'lock.txt'
        gate = self.tmp / 'exit-gate'

        lock_script = _write_script(self.tmp, 'fake_lock.py', f"""
from pathlib import Path
with Path({str(lock_runs)!r}).open('a') as f:
    f.write('locked\\n')
""")
        idle_script = _write_script(self.tmp, 'fake_idle.py', """
import time
time.sleep(30)
""")
        fake_shell = _write_script(self.tmp, 'fake_shell.py', f"""
import os, time
from pathlib import Path
p = Path({str(shell_runs)!r})
runs = p.read_text().splitlines() if p.exists() else []
with p.open('a') as f:
    f.write(os.environ.get('LUMEN_SHELL_RESTART', 'NONE') + '\\n')
if not runs:
    raise SystemExit(9)
deadline = time.monotonic() + 5.0
while not Path({str(gate)!r}).exists() and time.monotonic() < deadline:
    time.sleep(0.05)
raise SystemExit(0)
""")
        # Mimic installed-session: one-time setup, then exec shell_supervisor.py.
        session_wrapper = self.tmp / 'fake-installed-session'
        session_wrapper.write_text(
            f'#!/bin/bash\n'
            f'set -eu\n'
            f'echo setup >> {str(setup_runs)!r}\n'
            f'exec {sys.executable!r} -u {str(LOGIN_DIR / "shell_supervisor.py")!r} -- {str(fake_shell)!r}\n',
            encoding='utf-8',
        )
        session_wrapper.chmod(0o755)

        old_env = os.environ.copy()
        os.environ.update(self._base_env(LUMEN_RUN=str(self.runtime)))
        self.addCleanup(lambda: (os.environ.clear(), os.environ.update(old_env)))

        result: list[int] = []

        def run_seat() -> None:
            rc = seat.run(
                runtime=self.runtime,
                installed=True,
                shell_cmd=(str(session_wrapper),),
                lock_cmd=str(lock_script),
                idle_monitor=lambda: subprocess.Popen([str(idle_script)]),
            )
            result.append(rc)

        thread = threading.Thread(target=run_seat, daemon=True)
        thread.start()

        # Wait until shell has crashed once and restarted with LUMEN_SHELL_RESTART=1.
        deadline = time.monotonic() + 6.0
        while time.monotonic() < deadline:
            if shell_runs.exists() and len(shell_runs.read_text().splitlines()) >= 2:
                break
            time.sleep(0.05)
        self.assertEqual(shell_runs.read_text().splitlines(), ['NONE', '1'])

        # Verify seat-control still handles requests after shell restart.
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as sock:
            sock.sendto(b'lock', str(self.runtime / 'seat-control'))

        deadline = time.monotonic() + 3.0
        while not lock_runs.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertEqual(lock_runs.read_text().splitlines(), ['locked'])

        # Let the restarted shell exit cleanly (0) and verify seat propagates 0.
        gate.touch()
        thread.join(timeout=5.0)
        self.assertFalse(thread.is_alive())
        self.assertEqual(result, [0])
        # One-time setup ran exactly once despite the shell restart!
        self.assertEqual(setup_runs.read_text().splitlines(), ['setup'])

    def test_default_command_pins_isolated_system_python(self) -> None:
        captured: list[list[str]] = []
        orig = sup.supervise
        try:
            sup.supervise = lambda command, **kwargs: (captured.append(list(command)) or 0)  # type: ignore[assignment]
            rc = sup.main([])
        finally:
            sup.supervise = orig
        self.assertEqual(rc, 0)
        self.assertEqual(
            captured,
            [['/usr/bin/python3', '-B', '-E', '-s', '-u', '/usr/lib/lumenstep/desktop/shell.py']],
        )

    def test_installed_entrypoints_ignore_custom_path_python_and_python_env(self) -> None:
        repo_root = LOGIN_DIR.parent
        for rel in ('login/installed-session', 'login/lumenstep-session', 'login/greeter/start'):
            text = (repo_root / rel).read_text(encoding='utf-8')
            for lineno, raw in enumerate(text.splitlines(), 1):
                line = raw.strip()
                if not line or line.startswith('#'):
                    continue
                for token in line.replace('"', ' ').replace("'", ' ').split():
                    self.assertNotEqual(
                        token,
                        'python3',
                        f'{rel}:{lineno} invokes bare python3 from PATH: {raw}',
                    )

        # Build a disposable root layout and poison PATH with a broken user python3
        # (simulating mise/pyenv/conda ahead of /usr/bin without Debian python3-gi)
        # plus bogus PYTHONPATH and PYTHONHOME.
        bad_bin = self.tmp / 'user-shims'
        bad_bin.mkdir()
        poison_py = bad_bin / 'python3'
        poison_py.write_text(
            '#!/bin/sh\n'
            'echo "poisoned user python3 invoked: $*" >&2\n'
            'exit 97\n',
            encoding='utf-8',
        )
        poison_py.chmod(0o755)
        for stub in ('dbus-update-activation-environment', 'xdg-user-dirs-update', 'xdg-user-dir', 'pkill', 'udiskie'):
            helper = bad_bin / stub
            helper.write_text('#!/bin/sh\nexit 0\n', encoding='utf-8')
            helper.chmod(0o755)

        fake_root = self.tmp / 'root'
        (fake_root / 'desktop').mkdir(parents=True)
        (fake_root / 'opt' / 'lumen').mkdir(parents=True)
        (fake_root / 'work').mkdir(parents=True)
        (fake_root / 'bin').mkdir(parents=True)
        (fake_root / 'runtime.conf').write_text('', encoding='utf-8')
        gpbs = fake_root / 'opt' / 'lumen' / 'gpbs'
        gpbs.write_text('#!/bin/sh\nexit 0\n', encoding='utf-8')
        gpbs.chmod(0o755)
        (fake_root / 'desktop' / 'toolkit-env').write_text('# stub toolkit-env\n', encoding='utf-8')
        (fake_root / 'shell_supervisor.py').write_text(
            (LOGIN_DIR / 'shell_supervisor.py').read_text(encoding='utf-8'),
            encoding='utf-8',
        )
        report = self.tmp / 'shell-report.txt'
        (fake_root / 'desktop' / 'shell.py').write_text(
            f'import os, pathlib, sys\n'
            f'assert os.path.realpath(sys.executable) == os.path.realpath("/usr/bin/python3"), sys.executable\n'
            f'assert sys.flags.ignore_environment == 1, sys.flags\n'
            f'assert sys.flags.no_user_site == 1, sys.flags\n'
            f'assert sys.flags.dont_write_bytecode == 1, sys.flags\n'
            'dirs = os.environ["XDG_DATA_DIRS"].split(":")\n'
            'assert dirs == ["/custom", "/var/lib/snapd/desktop",\n'
            '                os.environ["XDG_DATA_HOME"] + "/flatpak/exports/share",\n'
            '                "/var/lib/flatpak/exports/share", os.environ["LUMEN_RUN"] + "/open"], dirs\n'
            'assert os.environ["PATH"].split(":").count("/snap/bin") == 1\n'
            f'pathlib.Path({str(report)!r}).write_text("ok\\n", encoding="utf-8")\n',
            encoding='utf-8',
        )

        script_src = (LOGIN_DIR / 'installed-session').read_text(encoding='utf-8')
        self.assertIn('root=/usr/lib/lumenstep\n', script_src)
        patched_installed = self.tmp / 'installed-session'
        patched_installed.write_text(
            script_src.replace('root=/usr/lib/lumenstep\n', f'root={str(fake_root)}\n', 1)
            .replace('/usr/libexec/polkit-mate-authentication-agent-1', str(fake_root / 'no-polkit')),
            encoding='utf-8',
        )
        patched_installed.chmod(0o755)

        fake_home = self.tmp / 'home'
        fake_home.mkdir()
        env = self._base_env(
            HOME=str(fake_home),
            XDG_DATA_HOME=str(fake_home / 'App data'),
            XDG_DATA_DIRS='/custom:/var/lib/snapd/desktop',
            LUMEN_RUN=str(self.runtime),
            LUMEN_LOGS=str(self.out),
            PATH=f'{bad_bin}:/usr/bin:/bin',
            PYTHONPATH=str(self.tmp / 'bogus-pythonpath'),
            PYTHONHOME=str(self.tmp / 'bogus-pythonhome'),
        )
        completed = subprocess.run(
            ['/bin/bash', str(patched_installed)],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertNotIn('poisoned user python3', completed.stderr)
        self.assertEqual(report.read_text(encoding='utf-8').strip(), 'ok')


if __name__ == '__main__':
    unittest.main()
