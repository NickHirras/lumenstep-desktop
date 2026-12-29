# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the engine cache without downloading Debian or running Podman."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class EngineCache(unittest.TestCase):
    def test_reuse_and_invalidation(self):
        source = Path(__file__).resolve().parents[1]
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name in ('iso/snapshot', 'installer/build-engine', 'installer/Containerfile.engine'):
                (root / name).parent.mkdir(exist_ok=True)
                shutil.copyfile(source / name, root / name)
            shutil.copytree(source / 'installer/engine', root / 'installer/engine')
            (root / 'dpkg').write_text('#!/bin/sh\necho amd64\n')
            (root / 'podman').write_text("""#!/bin/sh
set -eu
case "$1" in
    build) echo build >>calls ;;
    create) echo container ;;
    cp)
        mkdir -p "$3/modules/partition"
        echo version >"$3/calamares-version"
        echo module >"$3/modules/partition/module.desc"
        echo binary >"$3/modules/partition/libcalamares_viewmodule_lumenpilot.so" ;;
    rm) ;;
    *) exit 1 ;;
esac
""")
            for name in ('dpkg', 'podman'):
                (root / name).chmod(0o755)

            def run(*args):
                return subprocess.check_output(
                    ['bash', 'installer/build-engine', *args], cwd=root, text=True, stderr=subprocess.PIPE,
                    env=dict(os.environ, PATH=f"{root}:{os.environ['PATH']}"))

            key = run('--key')
            run()
            run()
            self.assertEqual((root / 'calls').read_text().splitlines(), ['build'])
            for name in ('iso/snapshot', 'installer/engine/Pilot.cpp', 'installer/Containerfile.engine'):
                with (root / name).open('a') as f:
                    f.write('change')
                self.assertNotEqual(run('--key'), key)
                key = run('--key')
                run()
            (root / 'build/installer-engine/calamares-version').write_text('corrupt')
            run()
            (root / 'build/installer-engine/modules/partition/module.desc').unlink()
            run()
            run()
            self.assertEqual((root / 'calls').read_text().splitlines(), ['build'] * 6)

    def test_architectures(self):
        source = Path(__file__).resolve().parents[1]
        for arch, expected_rc in (('arm64', 0), ('riscv64', 2)):
            with self.subTest(arch=arch), tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                for name in ('iso/snapshot', 'installer/build-engine', 'installer/Containerfile.engine'):
                    (root / name).parent.mkdir(exist_ok=True)
                    shutil.copyfile(source / name, root / name)
                shutil.copytree(source / 'installer/engine', root / 'installer/engine')
                (root / 'dpkg').write_text(f'#!/bin/sh\necho {arch}\n')
                (root / 'podman').write_text("""#!/bin/sh
set -eu
case "$1" in
    build) ;;
    create) echo container ;;
    cp)
        mkdir -p "$3/modules/partition"
        echo version >"$3/calamares-version"
        echo module >"$3/modules/partition/module.desc"
        echo binary >"$3/modules/partition/libcalamares_viewmodule_lumenpilot.so" ;;
    rm) ;;
    *) exit 1 ;;
esac
""")
                for name in ('dpkg', 'podman'):
                    (root / name).chmod(0o755)
                proc = subprocess.run(
                    ['bash', 'installer/build-engine'], cwd=root, text=True,
                    capture_output=True, env=dict(os.environ, PATH=f"{root}:{os.environ['PATH']}"))
                self.assertEqual(proc.returncode, expected_rc, proc.stderr)
                if expected_rc == 2:
                    self.assertIn('amd64 and arm64 only', proc.stderr)
