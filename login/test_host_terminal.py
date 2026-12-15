# SPDX-License-Identifier: GPL-2.0-or-later
import os
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import host_terminal as host


class LaunchTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ, {
            'HOME': '/run/user/1000/private/home',
            'XDG_RUNTIME_DIR': '/run/user/1000/private',
            'XDG_CONFIG_HOME': '/run/user/1000/private/config',
            'XDG_DATA_HOME': '/run/user/1000/private/data',
            'WAYLAND_DISPLAY': 'wayland-1', 'LUMEN_SEAT_RUNTIME': '/run/user/1000',
            'LUMEN_PROFILE': '/home/example/LumenStep',
            'LD_LIBRARY_PATH': '/usr/lib/lumenstep/opt/lumen',
            'SHELL': '/bin/sh', 'LUMEN_ORIGINAL_XDG_DATA_HOME': '/home/example/data',
            'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/run/user/1000/bus',
        }, clear=True))
        self.user = self.enterContext(patch.object(host.os, 'getuid', return_value=1000))
        self.app = self.enterContext(patch.object(host.Path, 'is_file', return_value=True))
        self.enterContext(patch.object(host.pwd, 'getpwuid', return_value=SimpleNamespace(
            pw_name='example', pw_dir='/home/example', pw_shell='/bin/bash')))
        self.spawn = self.enterContext(patch.object(host.subprocess, 'Popen'))

    def test_preview(self):
        del os.environ['LUMEN_PROFILE']
        host.launch()
        self.spawn.assert_not_called()

    def test_no_root_or_missing_terminal(self):
        self.user.return_value = 0
        host.launch()
        self.user.return_value = 1000
        self.app.return_value = False
        host.launch()
        self.spawn.assert_not_called()

    def test_original_account_and_display(self):
        host.launch()
        args, options = self.spawn.call_args
        self.assertEqual(args[0][0], str(host.APP))
        self.assertNotIn('-c', args[0])
        self.assertEqual(options['cwd'], '/home/example')
        env = options['env']
        self.assertEqual(env['USER'], 'example')
        self.assertEqual(env['SHELL'], '/bin/bash')
        self.assertEqual(env['HOME'], options['cwd'])
        self.assertEqual(env['XDG_RUNTIME_DIR'], '/run/user/1000')
        self.assertEqual(env['XDG_DATA_HOME'], '/home/example/data')
        self.assertEqual(env['WAYLAND_DISPLAY'], '/run/user/1000/private/wayland-1')
        self.assertEqual(env['DBUS_SESSION_BUS_ADDRESS'], 'unix:path=/run/user/1000/bus')
        for name in ('LD_LIBRARY_PATH', 'LUMEN_PROFILE', 'XDG_CONFIG_HOME', 'LUMEN_SEAT_RUNTIME'):
            self.assertNotIn(name, env)


if __name__ == '__main__':
    unittest.main()
