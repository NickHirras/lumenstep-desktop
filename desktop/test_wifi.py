# SPDX-License-Identifier: GPL-2.0-or-later
import time
import unittest
from unittest.mock import patch
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk, GLib
import wifi

AP = r':00\:01\:02\:03\:04\:05:95:WPA2:Office\: North'
ACTIVE = r'*:00\:01\:02\:03\:04\:06:55:WPA2:Office\: North'


class WifiTests(unittest.TestCase):
    def test_scan(self):
        with patch.object(wifi, 'nm', return_value='\n'.join([AP, ACTIVE, 'bad', AP])):
            self.assertEqual(wifi.nearby(), [(('Office: North', 'WPA2'), (True, 55, '00:01:02:03:04:06'))])

    def test_saved(self):
        with patch.object(wifi, 'nm', return_value=r'1:wifi:Office\: North' + '\n2:ethernet:Lab'):
            self.assertEqual(wifi.saved(), [('Office: North', '1')])

    def test_private_password(self):
        with patch.object(wifi.subprocess, 'run') as run:
            wifi.join('00:01:02:03:04:05', 'test secret')
            args = run.call_args.args[0]
            self.assertEqual(args[-2:], ['private', 'yes'])
            self.assertNotIn('test secret', args)
            self.assertEqual(run.call_args.kwargs['input'], 'test secret\n')
            with self.assertRaises(ValueError):
                wifi.join('00:01:02:03:04:05', 'a\nb')
            run.assert_called_once()

    def test_picker(self):
        parent = Gtk.Window()
        self.addCleanup(parent.destroy)
        with patch.object(wifi, 'nm', return_value=AP):
            picker = wifi.Picker(parent, lambda: None)
            deadline = time.monotonic() + 2
            while not picker.rows.get_children() and time.monotonic() < deadline:
                GLib.MainContext.default().iteration(False)
            line, = picker.rows.get_children()
            line.get_children()[-1].clicked()
            prompt, = [w for w in Gtk.Window.list_toplevels() if w.get_transient_for() == picker.window]
            field, = [w for w in prompt.get_content_area().get_children() if isinstance(w, Gtk.Entry)]
            self.assertFalse(field.get_visibility())
            prompt.response(Gtk.ResponseType.CANCEL)
            picker.window.destroy()


if __name__ == '__main__':
    unittest.main()
