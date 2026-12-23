# SPDX-License-Identifier: GPL-2.0-or-later
"""Run only in a disposable container with PulseAudio and the built helper."""
import os
from pathlib import Path
import select
import subprocess
import tempfile
import unittest
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()


@unittest.skipUnless(os.getenv('LUMEN_MIC_TEST_HELPER') and os.getenv('LUMEN_PODMAN_INTEGRATION'),
                     'needs a disposable PulseAudio server')
class PeakTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.env = dict(os.environ, HOME=temp.name, XDG_RUNTIME_DIR=temp.name,
                        PULSE_SERVER=f'unix:{self.root}/server')
        self.env.pop('PULSE_COOKIE', None)
        self.env.pop('DBUS_SESSION_BUS_ADDRESS', None)
        server = subprocess.Popen([
            'pulseaudio', '-n', '--use-pid-file=false', '--exit-idle-time=-1',
            '-L', f'module-native-protocol-unix socket={self.root}/server auth-anonymous=true',
            '-L', 'module-null-source source_name=studio',
            '-L', 'module-null-source source_name=other',
        ], env=self.env, stderr=subprocess.DEVNULL)
        self.addCleanup(server.wait, 2)
        self.addCleanup(server.terminate)
        import time
        for _ in range(80):
            if server.poll() is not None:
                self.fail('private sound server exited')
            if (self.root / 'server').exists():
                break
            time.sleep(.025)
        self.pactl('set-default-source', 'studio')

    def pactl(self, *args):
        return subprocess.check_output(['pactl', *args], env=self.env, text=True, timeout=2)

    def start(self, index=0):
        process = subprocess.Popen([self.env['LUMEN_MIC_TEST_HELPER'], 'studio', str(index), self.root],
                                   stdout=subprocess.PIPE, env=self.env)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait, 2)
        self.addCleanup(process.kill)
        return process

    def running(self):
        process = self.start()
        self.assertTrue(select.select([process.stdout], [], [], 2)[0])
        self.assertEqual(process.stdout.read(1), b'\0')
        self.assertEqual(self.pactl('list', 'short', 'source-outputs').split()[1], '0')
        return process

    def test_reject_mismatch_lock_and_mute(self):
        self.assertNotEqual(self.start(1).wait(2), 0)
        (self.root / 'locked').touch()
        self.assertNotEqual(self.start().wait(2), 0)
        (self.root / 'locked').unlink()
        self.pactl('set-source-mute', 'studio', '1')
        self.assertNotEqual(self.start().wait(2), 0)
        self.assertIn('yes', self.pactl('get-source-mute', 'studio'))

    def test_stop_on_mute_default_change_and_lock(self):
        process = self.running()
        self.pactl('set-source-mute', 'studio', '1')
        process.wait(1)
        self.pactl('set-source-mute', 'studio', '0')
        process = self.running()
        self.pactl('set-default-source', 'other')
        process.wait(1)
        self.assertFalse(self.pactl('list', 'short', 'source-outputs'))
        self.pactl('set-default-source', 'studio')
        process = self.running()
        (self.root / 'locked').touch()
        process.wait(1)

    def test_disconnect_never_follows_another_source(self):
        process = self.running()
        module = self.pactl('list', 'short', 'modules')
        studio = next(line.split()[0] for line in module.splitlines() if 'source_name=studio' in line)
        self.pactl('unload-module', studio)
        process.wait(1)
        self.assertFalse(self.pactl('list', 'short', 'source-outputs'))

    def test_hard_deadline(self):
        process = self.running()
        process.wait(11)
        self.assertFalse(self.pactl('list', 'short', 'source-outputs'))

    def test_monitor_mode_nondefault_and_mute_transitions(self):
        # Set default to studio, but monitor the non-default 'other' source (index 1).
        process = subprocess.Popen(
            [self.env['LUMEN_MIC_TEST_HELPER'], 'other', '1', self.root, '--monitor'],
            stdout=subprocess.PIPE, env=self.env,
        )
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait, 2)
        self.addCleanup(process.kill)
        self.assertTrue(select.select([process.stdout], [], [], 2)[0])
        self.assertEqual(process.stdout.read(1), b'\x00')
        # Mute transitions emit 0xFF and unmuting emits 0x00 without exiting.
        self.pactl('set-source-mute', 'other', '1')
        got_mute = False
        for _ in range(10):
            if select.select([process.stdout], [], [], 0.5)[0]:
                if process.stdout.read(1) == b'\xff':
                    got_mute = True
                    break
        self.assertTrue(got_mute)
        self.assertIsNone(process.poll())
        self.pactl('set-source-mute', 'other', '0')
        got_unmute = False
        for _ in range(10):
            if select.select([process.stdout], [], [], 0.5)[0]:
                if process.stdout.read(1) == b'\x00':
                    got_unmute = True
                    break
        self.assertTrue(got_unmute)
        self.assertIsNone(process.poll())
        # Lock marker immediately terminates monitor mode.
        (self.root / 'locked').touch()
        process.wait(1)
        self.assertFalse(self.pactl('list', 'short', 'source-outputs'))


if __name__ == '__main__':
    unittest.main()
