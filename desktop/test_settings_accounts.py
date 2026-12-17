# SPDX-License-Identifier: GPL-2.0-or-later
"""Run with /usr/bin/python3 desktop/test_settings_accounts.py. Needs PyGObject, never a real session."""
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import MagicMock, patch

os.environ.setdefault('XDG_RUNTIME_DIR', tempfile.mkdtemp())
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
import launcher
import settings


class SettingsAccountsTest(unittest.TestCase):
    def stub(self):
        stub = settings.Settings.__new__(settings.Settings)
        stub.channel, stub.last, stub.note = object(), None, ''
        stub.appearance, stub.inputs = MagicMock(), None
        stub.online, stub.publish = MagicMock(), MagicMock()
        stub.popover, stub.process = MagicMock(), MagicMock()
        stub.process.poll.return_value = None
        return stub

    def test_account_messages_reach_the_model(self):
        stub = self.stub()
        stub.dispatch(stub.channel, ['accounts.toggle', ['id', 'mail', True]])
        stub.online.action.assert_called_once_with('toggle', ['id', 'mail', True])
        stub.publish.assert_called_once()
        self.assertEqual(stub.note, '')

    def test_bad_account_message_is_reported_not_raised(self):
        stub = self.stub()
        stub.online.action.side_effect = ValueError()
        stub.dispatch(stub.channel, ['accounts.toggle', 'nonsense'])
        self.assertIn('Could not apply', stub.note)

    def test_pages_open_by_name_and_refresh_accounts(self):
        self.assertEqual(settings.PAGES['accounts'], 9)
        self.assertEqual(settings.PAGES['users'], 11)
        stub = self.stub()
        with patch.object(settings.subprocess, 'Popen'):
            stub.show('Accounts')
            stub.show('unknown')
        self.assertEqual([c.args for c in stub.publish.call_args_list], [(9,), (0,)])
        stub.online.refresh.assert_called_once_with()

    def test_show_settings_request_names_a_page(self):
        with tempfile.TemporaryDirectory() as folder:
            request = Path(folder) / 'show-settings'
            for content, page in (('accounts\n', 'accounts'), ('', 0)):
                shell = MagicMock()
                view = MagicMock(settings_request=request, desktop=shell)
                request.write_text(content)
                launcher.Launcher.open_settings(view)
                self.assertFalse(request.exists())
                shell.settings.show.assert_called_once_with(page)
            request.write_bytes(b'\xff\xfe')
            shell = MagicMock()
            launcher.Launcher.open_settings(MagicMock(settings_request=request, desktop=shell))
            shell.settings.show.assert_called_once_with(0)


if __name__ == '__main__':
    unittest.main()
