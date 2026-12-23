# SPDX-License-Identifier: GPL-2.0-or-later
import base64
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from user_profile import change, render, USER


@patch('user_profile.Gio.bus_get_sync')
class ProfileTests(unittest.TestCase):
    def test_updates(self, connect):
        bus = connect.return_value
        attrs = dict(UserName='guest', PasswordHint='private', AccountType=1)
        for action, value, method, arg in [('name', ' Example ', 'SetRealName', 'Example'),
                                           ('email', '', 'SetEmail', ''),
                                           ('remove', 'unused', 'SetIconFile', '')]:
            bus.call_sync.return_value.unpack.side_effect = [('/guest',), (), (attrs,)]
            result = change(action, value)
            lookup, update, read = [entry.args for entry in bus.call_sync.call_args_list[-3:]]
            self.assertEqual(lookup[4].unpack(), (os.getuid(),))
            self.assertEqual(update[1:4], ('/guest', USER, method))
            self.assertEqual(update[4].unpack(), (arg,))
            self.assertEqual(read[3], 'GetAll')
            self.assertTrue(result['admin'])
            self.assertNotIn('PasswordHint', result)

    def test_photo(self, connect):
        with tempfile.TemporaryDirectory() as folder:
            original = str(Path(folder)/'test.png')
            render('Dawn', 400, 200).write_to_png(original)
            bus = connect.return_value
            bus.call_sync.return_value.unpack.side_effect = [
                ('/guest',), (), (dict(UserName='guest', IconFile=original),)]
            result = change('photo', original)
            self.assertTrue(base64.b64decode(result['photo']).startswith(b'\x89PNG'))
            update = bus.call_sync.call_args_list[1].args
            self.assertEqual(update[3], 'SetIconFile')
            self.assertFalse(Path(update[4].unpack()[0]).exists())
            self.assertTrue(Path(original).exists())

    def test_invalid(self, connect):
        for action, value in [('password', ''), ('name', 'a:b'), ('name', 'a\nb'),
                              ('name', ''), ('email', 'invalid'), ('photo', 'relative.png')]:
            with self.assertRaises(ValueError):
                change(action, value)
        connect.return_value.call_sync.assert_not_called()


if __name__ == '__main__':
    unittest.main()
