# SPDX-License-Identifier: GPL-2.0-or-later
"""No system bus. Simulate a second session arriving between clicks."""
from unittest.mock import Mock
import unittest

from power import CONFIRM_OTHERS, Gio, request


class PowerTests(unittest.TestCase):
    def test_confirm(self):
        for action in ('PowerOff', 'Reboot'):
            bus = Mock()
            sessions = [('1', 123, '_greetd', 'seat0', '/session/1')]
            bus.call_sync.return_value.unpack.return_value = (sessions,)
            self.assertEqual(request(bus, action, 'check', 123), 0)
            sessions.append(('2', 1000, 'fixture', '', '/session/2'))
            for confirmation in ('check', 'alone'):
                self.assertEqual(request(bus, action, confirmation, 123), CONFIRM_OTHERS)
            self.assertEqual([c.args[3] for c in bus.call_sync.call_args_list], ['ListSessions'] * 3)
            self.assertEqual(request(bus, action, 'shared', 123), 0)
            args = bus.call_sync.call_args.args
            self.assertEqual(args[3], action)
            self.assertEqual(args[4].unpack(), (True,))
            self.assertEqual(args[6], Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION)

    def test_invalid(self):
        bus = Mock()
        self.assertEqual(request(bus, 'Other', 'alone', 123), 1)
        self.assertEqual(request(bus, 'PowerOff', '', 123), 1)
        bus.call_sync.assert_not_called()


if __name__ == '__main__':
    unittest.main()
