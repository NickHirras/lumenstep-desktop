# SPDX-License-Identifier: GPL-2.0-or-later
"""Check the SSH greeting's layout, fallbacks and login-shell guards."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_welcome as welcome

ROWS = [('host', None, 'dusk · 192.0.2.7', False), ('uptime', None, '3 h 4 min', False),
        ('memory', .5, '8.0 of 16 GiB', False), ('disk', .95, '475 of 500 GB', True)]
ALERTS = [('1 device has a firmware upgrade available', 'fwupdmgr get-upgrades')]
SGR = re.compile(r'\033\[[0-9;]*m')


class WelcomeTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ, {}, clear=True))

    def frame(self, columns, rich=True):
        return welcome.compose(welcome.Ink(rich), columns, ROWS, ALERTS, 'LumenStep 1.2.3', 'Debian 13.8')

    def test_every_width_fits_and_resets_color(self):
        for columns in (20, 40, 56, 80, 95, 110, 111, 113, 200):
            for line in self.frame(columns).splitlines():
                self.assertLess(len(SGR.sub('', line)), columns)
                self.assertIn((SGR.findall(line) or ['\033[0m'])[-1], ('\033[0m', '\033[0;0m'))
        for columns in (40, 80, 113):
            text = SGR.sub('', self.frame(columns))
            for part in ('LumenStep 1.2.3', 'Debian 13.8', '192.0.2.7', '8.0 of 16 GiB', '475 of 500 GB'):
                self.assertIn(part, text)

    def test_landscape_needs_room_and_color(self):
        self.assertIn('48;5;', self.frame(113))
        with patch.dict(os.environ, COLORTERM='truecolor'):
            self.assertIn('48;2;', self.frame(113))
        self.assertIn('▀', SGR.sub('', self.frame(113)))
        self.assertNotIn('38;5;', self.frame(113, rich=False))
        self.assertNotIn('█', self.frame(40))

    def test_untrusted_text_cannot_emit_controls(self):
        text = welcome.compose(welcome.Ink(False), 80, [('host', None, 'a\033]0;x\007b', False)], [], 'n', 'b')
        self.assertNotIn('\033]', text)
        self.assertNotIn('\007', text)

    def test_readings(self):
        self.assertEqual(welcome.memory('MemTotal: 100 kB\nMemAvailable: 25 kB'), (76800, 102400))
        self.assertIsNone(welcome.memory(''))
        self.assertEqual([welcome.duration(s) for s in (59, 3700, 90000)], ['0 min', '1 h 1 min', '1 d 1 h'])
        with tempfile.TemporaryDirectory() as tmp:
            self.assertIsNone(welcome.battery(tmp))
            self.assertIsNone(welcome.temperature(tmp))
            cell = Path(tmp, 'BAT0')
            cell.mkdir()
            (cell / 'capacity').write_text('81\n')
            (cell / 'status').write_text('Discharging\n')
            self.assertEqual(welcome.battery(tmp), (81, 'discharging'))
            for name, value in (('current_now', '-1000000'), ('voltage_now', '11400000')):
                (cell / name).write_text(value)
            self.assertEqual(welcome.battery(tmp), (81, 'discharging, 11.4 W'))
            (cell / 'power_now').write_text('8250000\n')
            self.assertEqual(welcome.battery(tmp), (81, 'discharging, 8.2 W'))
            (cell / 'capacity').write_text('9')
            with patch.object(welcome, 'battery', return_value=welcome.battery(tmp)):
                self.assertIn(('battery', .09, '9% (discharging, 8.2 W)', True), welcome.facts())
            (cell / 'status').write_text('Not charging')
            (cell / 'charge_control_end_threshold').write_text('80')
            self.assertEqual(welcome.battery(tmp), (9, 'not charging'))
            (cell / 'capacity').write_text('80')
            self.assertEqual(welcome.battery(tmp), (80, 'not charging, 80% limit'))
        with patch.object(welcome, 'output', return_value='a.service loaded failed failed A'):
            self.assertEqual(welcome.notices()[0], ('Failed: a.service', 'systemctl --failed'))

    def test_hook_is_silent_outside_an_interactive_ssh_login(self):
        hook = Path(__file__).with_name('lumenstep-welcome.sh')
        for shell in ('sh', 'bash'):
            for env in ({}, {'SSH_TTY': '/dev/pts/0', 'TERM': 'xterm-256color'}):
                done = subprocess.run([shell, '-euc', f'. "{hook}"; echo ok'], capture_output=True, text=True,
                                      env={'PATH': os.defpath, 'HOME': '/nonexistent', **env})
                self.assertEqual((done.returncode, done.stdout, done.stderr), (0, 'ok\n', ''))

    def test_ssh_bash_osc7_hook_emits_encoded_paths_and_clears_on_exit(self):
        import pty
        hook = Path(__file__).with_name('lumenstep-welcome.sh')
        self.assertEqual(subprocess.run(['sh', '-n', str(hook)], capture_output=True).returncode, 0)
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp, 'my dir', 'café')
            target.mkdir(parents=True)
            for initial_pc in ('PROMPT_COMMAND="true"', 'PROMPT_COMMAND=(true)'):
                with self.subTest(initial_pc=initial_pc):
                    master, slave = pty.openpty()
                    env = {'PATH': os.defpath, 'HOME': tmp, 'SSH_TTY': '/dev/pts/0',
                           'TERM': 'tmux-256color', 'HOSTNAME': 'z16', 'PS1': '$ '}
                    proc = subprocess.Popen(['bash', '--noprofile', '--norc', '-i'],
                                            stdin=slave, stdout=slave, stderr=slave,
                                            env=env, start_new_session=True)
                    os.close(slave)
                    script = (f'{initial_pc}\n. "{hook}"\n. "{hook}"\n'
                              f'cd "{target}"\nfalse\necho status=$?\nexit\n')
                    os.write(master, script.encode('utf-8'))
                    chunks = []
                    while True:
                        try:
                            chunk = os.read(master, 4096)
                            if not chunk:
                                break
                            chunks.append(chunk)
                        except OSError:
                            break
                    os.close(master)
                    self.assertEqual(proc.wait(timeout=5), 0)
                    raw = b''.join(chunks)
                    osc7 = [part.split(b'\x07', 1)[0] for part in raw.split(b'\x1b]7;')[1:] if b'\x07' in part]
                    expected = f'file://z16{tmp}/my%20dir/caf%C3%A9'.encode('ascii')
                    self.assertIn(expected, osc7)
                    self.assertEqual(osc7[-1], b'')
                    self.assertIn(b'status=1', raw)


if __name__ == '__main__':
    unittest.main()
