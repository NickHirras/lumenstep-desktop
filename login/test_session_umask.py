# SPDX-License-Identifier: GPL-2.0-or-later
"""Verify session launchers keep setup files private without leaking umask 077.

Run with: python3 -B -m unittest login/test_session_umask.py
"""
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import unittest

LOGIN_DIR = Path(__file__).resolve().parent
REPO_ROOT = LOGIN_DIR.parent
SESSION_SCRIPT = LOGIN_DIR / 'lumenstep-session'
DESKTOP_SESSION = REPO_ROOT / 'desktop' / 'session'


class SessionUmaskTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix='lumen-umask-test-'))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)

    def _build_fake_root(self, case_dir: Path, report_path: Path):
        fake_root = case_dir / 'root'
        (fake_root / 'desktop' / 'config').mkdir(parents=True)
        (fake_root / 'opt' / 'lumen').mkdir(parents=True)
        (fake_root / 'themes').mkdir(parents=True)
        (fake_root / 'version').write_text('0.7.0\n', encoding='utf-8')
        shutil.copy2(LOGIN_DIR / 'session-logs', fake_root / 'session-logs')

        for name in ('migrate.py', 'desktop/motion.py'):
            helper = fake_root / name
            helper.write_text(
                'import json, os, pathlib\n'
                f'report = pathlib.Path({str(report_path)!r})\n'
                'data = json.loads(report.read_text()) if report.exists() else {}\n'
                'mask = os.umask(0); os.umask(mask)\n'
                f'data[{name!r}] = f"{{mask:04o}}"\n'
                'report.write_text(json.dumps(data))\n',
                encoding='utf-8',
            )

        (fake_root / 'desktop' / 'input_devices.py').write_text(
            'import json, os, pathlib\n'
            f'report = pathlib.Path({str(report_path)!r})\n'
            'data = json.loads(report.read_text()) if report.exists() else {}\n'
            'mask = os.umask(0); os.umask(mask)\n'
            'data["input_devices.py"] = f"{mask:04o}"\n'
            'cfg = pathlib.Path(os.environ["LUMEN_RUN"]) / "input-config"\n'
            'cfg.mkdir(parents=True, exist_ok=True)\n'
            '(cfg / "rc.xml").write_text("<config/>")\n'
            'report.write_text(json.dumps(data))\n',
            encoding='utf-8',
        )

        # Fake compositor: inspects private runtime/log/config permissions while
        # the session is still alive, records its own umask and a child's umask,
        # and marks the session ready before exiting cleanly.
        compositor = fake_root / 'opt' / 'lumen' / 'labwc-native'
        compositor.write_text(
            '#!/bin/bash\n'
            'set -euo pipefail\n'
            '/usr/bin/python3 -IB - "$1" "$2" "$3" "$4" <<\'PY\'\n'
            'import json, os, pathlib, stat, subprocess, sys\n'
            f'report = pathlib.Path({str(report_path)!r})\n'
            'data = json.loads(report.read_text()) if report.exists() else {}\n'
            'mask = os.umask(0); os.umask(mask)\n'
            'data["compositor_umask"] = f"{mask:04o}"\n'
            'child_mask = subprocess.check_output(["/bin/bash", "-c", "umask"], text=True).strip()\n'
            'data["child_umask"] = child_mask\n'
            'def mode(p):\n'
            '    return oct(stat.S_IMODE(pathlib.Path(p).stat().st_mode))\n'
            'run = pathlib.Path(os.environ["LUMEN_RUN"])\n'
            'cfg_root = pathlib.Path(os.environ["LUMEN_CONFIG_ROOT"])\n'
            'modes = {\n'
            '    "runtime": mode(run),\n'
            '    "out": mode(run / "out"),\n'
            '    "config_root": mode(cfg_root),\n'
            '    "input_config": mode(cfg_root / "input-config"),\n'
            '    "input_rc": mode(cfg_root / "input-config" / "rc.xml"),\n'
            '}\n'
            'if os.environ.get("LUMEN_LOGS"):\n'
            '    logs = pathlib.Path(os.environ["LUMEN_LOGS"])\n'
            '    modes["logs_base"] = mode(logs.parent)\n'
            '    modes["logs_dir"] = mode(logs)\n'
            '    modes["session_log"] = mode(logs / "session.log")\n'
            'if not os.environ.get("LUMEN_INSTALLED"):\n'
            '    modes["preview_home"] = mode(run / "home")\n'
            '    modes["preview_passwd"] = mode(run / "passwd")\n'
            'data["modes"] = modes\n'
            'report.write_text(json.dumps(data))\n'
            '(run / "out" / "ready").write_text("ok\\n")\n'
            'PY\n',
            encoding='utf-8',
        )
        compositor.chmod(0o755)

        src = SESSION_SCRIPT.read_text(encoding='utf-8')
        self.assertIn('root=/usr/lib/lumenstep\n', src)
        patched = case_dir / 'lumenstep-session'
        patched.write_text(
            src.replace('root=/usr/lib/lumenstep\n', f'root={fake_root}\n', 1),
            encoding='utf-8',
        )
        patched.chmod(0o755)
        return patched

    def _run_lumenstep_session(self, caller_umask: str, args=()):
        case_dir = self.tmp / f'case-{caller_umask}-{"preview" if args else "installed"}'
        case_dir.mkdir()
        report = case_dir / 'report.json'
        script = self._build_fake_root(case_dir, report)
        home = case_dir / 'home'
        runtime = case_dir / 'runtime'
        stubs = self.tmp / 'stubs'
        home.mkdir()
        runtime.mkdir(mode=0o700)
        os.chmod(runtime, 0o700)
        stubs.mkdir(exist_ok=True)
        gsettings = stubs / 'gsettings'
        gsettings.write_text('#!/bin/sh\nexit 0\n', encoding='utf-8')
        gsettings.chmod(0o755)

        env = {
            'HOME': str(home),
            'XDG_RUNTIME_DIR': str(runtime),
            'XDG_STATE_HOME': str(home / '.local' / 'state'),
            'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/nonexistent',
            'PATH': f'{stubs}:/usr/bin:/bin',
        }
        cmd = ['/bin/bash', '-c', f'umask {caller_umask}; exec "$@"', '-', str(script), *args]
        result = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(report.read_text(encoding='utf-8'))

    def test_installed_session_restores_caller_umask_and_keeps_setup_private(self):
        for caller_umask in ('0002', '0022', '0027'):
            with self.subTest(caller_umask=caller_umask):
                data = self._run_lumenstep_session(caller_umask)
                # Setup helpers ran under umask 077.
                self.assertEqual(data['migrate.py'], '0077')
                self.assertEqual(data['desktop/motion.py'], '0077')
                self.assertEqual(data['input_devices.py'], '0077')
                # Runtime dirs, generated config, and session logs stayed private.
                modes = data['modes']
                self.assertEqual(modes['runtime'], '0o700')
                self.assertEqual(modes['out'], '0o700')
                self.assertEqual(modes['config_root'], '0o700')
                self.assertEqual(modes['input_config'], '0o700')
                self.assertEqual(modes['input_rc'], '0o600')
                self.assertEqual(modes['logs_base'], '0o700')
                self.assertEqual(modes['logs_dir'], '0o700')
                self.assertEqual(modes['session_log'], '0o600')
                # Compositor and its descendants inherit the caller's umask, not 0077.
                self.assertEqual(data['compositor_umask'], caller_umask)
                self.assertEqual(data['child_umask'], caller_umask)

    def test_preview_session_restores_caller_umask_and_keeps_sandbox_private(self):
        data = self._run_lumenstep_session('0002', args=('--preview',))
        self.assertEqual(data['input_devices.py'], '0077')
        modes = data['modes']
        self.assertEqual(modes['runtime'], '0o700')
        self.assertEqual(modes['out'], '0o700')
        self.assertEqual(modes['config_root'], '0o700')
        self.assertEqual(modes['input_config'], '0o700')
        self.assertEqual(modes['input_rc'], '0o600')
        self.assertEqual(modes['preview_home'], '0o700')
        self.assertEqual(modes['preview_passwd'], '0o600')
        self.assertEqual(data['compositor_umask'], '0002')
        self.assertEqual(data['child_umask'], '0002')

    def test_nested_personal_desktop_session_does_not_leak_umask_077(self):
        fake_desktop = self.tmp / 'desktop'
        fake_opt = self.tmp / 'opt-lumen'
        fake_out = self.tmp / 'out'
        fake_home = self.tmp / 'personal-home'
        stubs = self.tmp / 'nested-stubs'
        for d in (fake_desktop, fake_opt, fake_out, fake_home, stubs):
            d.mkdir(parents=True)
        os.chmod(fake_home, 0o700)
        (fake_desktop / 'toolkit-env').write_text('# stub\n', encoding='utf-8')
        (fake_desktop / 'Welcome.md').write_text('Welcome\n', encoding='utf-8')
        report = self.tmp / 'nested-shell-umask.txt'
        (fake_desktop / 'shell.py').write_text(
            'import os, pathlib\n'
            'mask = os.umask(0); os.umask(mask)\n'
            f'pathlib.Path({str(report)!r}).write_text(f"{{mask:04o}}\\n")\n',
            encoding='utf-8',
        )
        gpbs = fake_opt / 'gpbs'
        gpbs.write_text('#!/bin/sh\nexit 0\n', encoding='utf-8')
        gpbs.chmod(0o755)
        for name in ('xdg-user-dirs-update', 'gsettings', 'wlr-randr'):
            stub = stubs / name
            stub.write_text('#!/bin/sh\nexit 0\n', encoding='utf-8')
            stub.chmod(0o755)

        src = DESKTOP_SESSION.read_text(encoding='utf-8')
        patched = self.tmp / 'desktop-session'
        patched.write_text(
            src.replace('/desktop/', f'{fake_desktop}/')
            .replace('/opt/lumen', str(fake_opt))
            .replace('/out/', f'{fake_out}/'),
            encoding='utf-8',
        )
        patched.chmod(0o755)

        env = {
            'HOME': str(fake_home),
            'LUMEN_PERSONAL': '1',
            'LUMEN_LOGIN': '1',
            'WAYLAND_DISPLAY': 'wayland-0',
            'PATH': f'{stubs}:/usr/bin:/bin',
        }
        result = subprocess.run(
            ['/bin/bash', '-c', 'umask 0002; exec /bin/bash "$1"', '-', str(patched)],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        # Personal profile skeleton stays private.
        self.assertEqual(stat.S_IMODE((fake_home / 'Documents').stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((fake_home / '.config').stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((fake_home / 'Documents' / 'Archive').stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((fake_home / '.config' / 'lumenstep-initialized').stat().st_mode), 0o600)
        # Shell and apps started from it do not inherit umask 077.
        self.assertEqual(report.read_text(encoding='utf-8').strip(), '0002')


if __name__ == '__main__':
    unittest.main()
