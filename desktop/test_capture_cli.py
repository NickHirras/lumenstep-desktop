# SPDX-License-Identifier: GPL-2.0-or-later
"""Only run live requests in desktop/capture-test's private synthetic seat."""
import json
import os
from pathlib import Path
import signal
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from capture_cli import endpoint, target

CLIENT = Path(__file__).with_name('lumen-capture')


class Validation(unittest.TestCase):
    def test_seat_and_permissions(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XDG_RUNTIME_DIR=tmp,
                                                              WAYLAND_DISPLAY='wayland-0'):
            one = endpoint()
            os.environ['WAYLAND_DISPLAY'] = 'wayland-1'
            self.assertNotEqual(one, endpoint())
            Path(tmp).chmod(0o755)
            with self.assertRaises(ValueError):
                endpoint()

    def test_no_fallback(self):
        outputs = [dict(name='A', x=-400, y=0, width=400, height=320),
                   dict(name='B', x=0, y=0, width=640, height=480)]
        for args in [dict(output='missing'), dict(region=[-401, 0, 10, 10]), dict(region=[0, 0, 1, 1]),
                     dict(region=[0, 0, True, 20]), dict(region=[-4, 20, 20, 20]), {}]:
            with self.assertRaises(ValueError):
                target(dict(command='record', **args), outputs)
        self.assertEqual(target(dict(command='screenshot', region=[-4, 20, 20, 20]), outputs),
                         (None, (-4, 20, 20, 20)))


@unittest.skipUnless(os.getenv('LUMEN_CAPTURE_TEST') and os.getenv('WLR_BACKENDS') == 'headless',
                     'Requires a disposable capture-test session')
class Session(unittest.TestCase):
    def cli(self, *args, success=True):
        result = subprocess.run([CLIENT, *args, '--json'], text=True, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0 if success else 1, result)
        data = json.loads(result.stdout)
        self.assertEqual('error' in data, not success, data)
        return data

    def wait_state(self, state):
        for _ in range(50):
            if self.cli('status')['state'] == state:
                return
            time.sleep(.06)
        self.fail(f'Expected {state}')

    def start(self):
        proc = subprocess.Popen([CLIENT, 'record', '--region', '100', '120', '320', '240'],
                                stdout=subprocess.PIPE, text=True)
        self.addCleanup(proc.communicate, timeout=10)
        self.addCleanup(proc.terminate)
        self.wait_state('recording')
        time.sleep(.45)
        return proc

    def test_pick_color(self):
        # Give GTK a keyboard capability on the synthetic seat before mapping.
        subprocess.run(["wtype", "-k", "Shift_L"], check=True)

        def pick():
            proc = subprocess.Popen([CLIENT, 'pick-color', '--json'], stdout=subprocess.PIPE, text=True)
            self.addCleanup(proc.communicate, timeout=5)
            self.addCleanup(proc.terminate)
            self.wait_state('picking')
            time.sleep(.35)
            return proc

        proc = pick()
        self.cli('pick-color', success=False)
        subprocess.run(['wtype', '-k', 'Escape'], check=True)
        self.assertEqual(json.loads(proc.communicate(timeout=5)[0]), {'cancelled': True})
        proc = pick()
        proc.terminate()
        proc.wait(timeout=5)
        self.wait_state('idle')
        proc = pick()
        subprocess.run(['wtype', '-k', 'Right', '-k', 'Return'], check=True)
        self.assertRegex(json.loads(proc.communicate(timeout=5)[0])['color'], '^#[0-9A-F]{6}$')
        proc = pick()
        lock = Path(os.getenv('LUMEN_RUN') or os.environ['XDG_RUNTIME_DIR']) / 'locked'
        lock.touch(exist_ok=False)
        try:
            self.assertEqual(json.loads(proc.communicate(timeout=5)[0]), {'cancelled': True})
        finally:
            lock.unlink()
        self.wait_state('idle')

    def test_capture(self):
        self.assertEqual(endpoint().stat().st_mode & 0o777, 0o600)
        output, = self.cli('outputs')['outputs']
        self.cli('record', '--output', 'missing', success=False)
        self.cli('record', '--duration', 'nan', success=False)
        self.cli('screenshot', '--region', '1', '2', '10000', '4', success=False)
        self.cli('screenshot', '--window', 'NoSuchWindow', success=False)
        bad_scroll = subprocess.run([CLIENT, 'screenshot', '--scroll', '--json'],
                                    text=True, capture_output=True, timeout=5)
        self.assertEqual(bad_scroll.returncode, 2)
        self.assertIn('error', json.loads(bad_scroll.stdout))
        shot = self.cli('screenshot', '--region', '100', '150', '312', '228', '--copy')['path']
        self.assertEqual(subprocess.check_output(['identify', '-format', '%wx%h', shot]), b'312x228')
        if shutil.which('wl-paste'):
            for _ in range(30):
                pasted = subprocess.run(['wl-paste', '--no-newline', '-t', 'image/png'],
                                        stdin=subprocess.DEVNULL, capture_output=True, timeout=3)
                if pasted.returncode == 0 and pasted.stdout == Path(shot).read_bytes():
                    break
                time.sleep(.05)
            else:
                self.fail('Clipboard never received the saved PNG')
        video = self.cli('record', '--region', '120', '100', '320', '240', '--duration', '0.8', '--copy')['path']
        self.assertEqual(subprocess.check_output(['wl-paste', '-n', '-t', 'text/uri-list'],
                                                 stdin=subprocess.DEVNULL, timeout=3),
                         (Path(video).as_uri() + '\r\n').encode('ascii'))
        streams = json.loads(subprocess.check_output(['ffprobe', '-v', 'error', '-show_streams',
                                                    '-of', 'json', video]))['streams']
        self.assertEqual([s['codec_type'] for s in streams], ['video'])
        self.assertEqual((streams[0]['width'], streams[0]['height']), (320, 240))
        proc = self.start()
        self.cli('screenshot', '--output', output['name'], success=False)
        path = self.cli('stop')['path']
        self.assertEqual(proc.communicate(timeout=10)[0].strip(), path)
        proc = self.start()
        proc.send_signal(signal.SIGINT)
        path, _ = proc.communicate(timeout=10)
        self.assertEqual(proc.returncode, 0)
        self.assertTrue(Path(path.strip()).is_file())
        proc = self.start()
        proc.kill()
        proc.wait(timeout=5)
        self.wait_state('idle')
        proc = self.start()
        lock = Path(os.getenv('LUMEN_RUN') or os.environ['XDG_RUNTIME_DIR']) / 'locked'
        lock.touch(exist_ok=False)
        try:
            self.cli('screenshot', success=False)
            proc.communicate(timeout=10)
        finally:
            lock.unlink()
        self.wait_state('idle')
        self.cli('stop', success=False)
        # The dialog still has the user's prior kind, delay and target.
        subprocess.run(['wtype', '-k', 'Print'], check=True)
        self.wait_state('dialog')
        self.cli('screenshot', success=False)
        # The private socket can be ready before the dialog has keyboard focus.
        for _ in range(60):
            active = subprocess.check_output(['wlrctl', 'toplevel', 'list', 'state:active'], text=True)
            if active.startswith('LumenCapture:'):
                break
            time.sleep(.1)
        else:
            self.fail('Capture dialog never received focus')
        subprocess.run(['wtype', '-k', 'Escape'], check=True)
        self.wait_state('idle')


if __name__ == '__main__':
    unittest.main()
