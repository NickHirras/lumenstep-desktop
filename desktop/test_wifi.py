# SPDX-License-Identifier: GPL-2.0-or-later
import unittest
from unittest.mock import patch
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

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

    def test_rows_for_settings(self):
        rows = '\n'.join([AP, r':00\:01\:02\:03\:04\:07:20::Cafe', r':00\:01\:02\:03\:04\:08:90:WPA2 802.1X:Office',
                          r'*:00\:01\:02\:03\:04\:09:70:WPA2:Home', r':00\:01\:02\:03\:04\:0A:10:WPA2:Cabin'])
        saved = '1:wifi:Home\n2:802-11-wireless:Cabin'
        with patch.object(wifi, 'nm', side_effect=[rows, saved]) as nm:
            entries = wifi.nearby_entries(rescan=False)
        self.assertEqual(nm.call_args_list[0].args[-2:], ('--rescan', 'no'))
        self.assertEqual([wifi.network_row(entry) for entry in entries], [
            dict(id='1', name='Home', bars=3, state='connected'),
            dict(id='2', name='Cabin', bars=1, state='saved'),
            dict(id='00:01:02:03:04:05', name='Office: North', bars=4, state='password'),
            dict(id='00:01:02:03:04:08', name='Office', bars=4, state='editor'),
            dict(id='00:01:02:03:04:07', name='Cafe', bars=1, state='open')])


if __name__ == '__main__':
    unittest.main()
