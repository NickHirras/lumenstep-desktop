# SPDX-License-Identifier: GPL-2.0-or-later
"""Mac sleep hooks with simulated sysfs and BlueZ."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from mac.rootfs import bluetooth_sleep as bt


class BluetoothSleep(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.driver = root = Path(tmp.name)
        self.state = root / 'state'
        self.pci = root / bt.PCI
        self.pci.mkdir()
        (self.pci / 'vendor').write_text('0x14e4')
        (self.pci / 'device').write_text('0x5f71')
        (root / 'hci0').mkdir()
        (root / 'hci0/device').symlink_to(self.pci)
        self.adapter = {'Address': 'mac', 'Powered': True}
        self.keyboard = dict(Adapter='/hci0', Paired=True, Trusted=True, Connected=True,
                             Address='keyboard', UUIDs=[sorted(bt.HID)[0]])
        self.objects = {'/hci0': {bt.ADAPTER: self.adapter}, '/kbd': {bt.DEVICE: self.keyboard}}

    def prepare(self):
        bt.prepare(self.objects, self.driver, self.state, self.driver)

    def test_skip_off_or_different_hardware(self):
        self.adapter['Powered'] = False
        self.prepare()
        self.adapter['Powered'] = True
        (self.pci / 'device').write_text('0x0000')
        self.prepare()
        self.assertFalse(self.state.exists())
        self.assertFalse((self.driver / 'unbind').exists())
        bt.restore(None, self.driver, self.state)
        self.assertFalse((self.driver / 'bind').exists())

    @patch.object(bt.time, 'sleep')
    def test_restore_only_previously_connected_trusted_input(self, sleep):
        for key, change in [('audio', dict(UUIDs=[])), ('other', dict(Adapter='/hci1')),
                            ('idle', dict(Connected=False)), ('untrusted', dict(Trusted=False)),
                            ('blocked', dict(Blocked=True)), ('unpaired', dict(Paired=False))]:
            self.objects[key] = {bt.DEVICE: dict(self.keyboard, Address=key, **change)}
        self.prepare()
        self.assertEqual((self.driver / 'unbind').read_text(), bt.PCI)
        self.pci.rename(self.driver / 'detached')
        self.objects['/hci2'] = self.objects.pop('/hci0')
        for props in self.objects.values():
            if bt.DEVICE in props:
                props[bt.DEVICE].update(self.keyboard, Address=props[bt.DEVICE]['Address'],
                                        Adapter='/hci2', Connected=False)
        attempts = []

        def call(path, interface, method):
            if method == 'GetManagedObjects':
                return (self.objects,)
            attempts.append((path, method))
            if len(attempts) == 1:
                raise RuntimeError('busy')
            self.keyboard['Connected'] = True

        bt.restore(call, self.driver, self.state)
        self.assertEqual((self.driver / 'bind').read_text(), bt.PCI)
        self.assertEqual(attempts, [('/kbd', 'Connect')] * 2)
