# SPDX-License-Identifier: GPL-2.0-or-later
"""The hardware report names the parts and never who or which.

The computer here is made up, in a temporary folder. It carries serial
numbers, hardware addresses and the names of a person, a computer and a
network in every place a real one keeps them, and none may reach the report.
"""
import os
import tempfile
import unittest
from pathlib import Path

import report

PLANTED = ('PF4SERIAL77', 'BOARDSERIAL88', 'CHASSIS99', '4c4c4544-0042-4810-8052-b4c04f4e4e32',
           '00:13:ef:d0:12:34', '0013efd01234', 'a4:c3:f0:11:22:33', 'alexs-laptop', 'Alex', 'Rivera', 'arivera',
           'Rivera Home Wi-Fi', 'EDIDSERIAL55', 'CAMSERIAL66')


def put(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def driven(device, name):
    """Bind a made-up device to a driver, the way sysfs shows it."""
    (device / 'driver').symlink_to(f'../../../bus/drivers/{name}')


class Computer:
    def __init__(self, root):
        self.root = Path(root)
        self.sys, self.proc = self.root / 'sys', self.root / 'proc'
        dmi = self.sys / 'class/dmi/id'
        for name, value in dict(sys_vendor='Northwind', product_name='Aurora 14', product_version='To be filled by O.E.M.',
                                product_serial='PF4SERIAL77', board_serial='BOARDSERIAL88', chassis_serial='CHASSIS99',
                                product_uuid='4c4c4544-0042-4810-8052-b4c04f4e4e32').items():
            put(dmi / name, value + '\n')
        put(self.proc / 'cpuinfo', ''.join(
            f'processor\t: {i}\nmodel name\t: Northwind Cascade 7 1260\nphysical id\t: 0\ncore id\t: {i // 2}\ncpu cores\t: 4\n\n'
            for i in range(8)))
        put(self.proc / 'meminfo', 'MemTotal:       16270000 kB\nMemFree:         1000000 kB\n')
        put(self.proc / 'sys/kernel/osrelease', '6.12.122+deb13-amd64\n')
        put(self.proc / 'sys/kernel/hostname', 'alexs-laptop\n')
        put(self.root / 'etc/hostname', 'alexs-laptop\n')
        put(self.root / 'etc/NetworkManager/system-connections/home.nmconnection', '[wifi]\nssid=Rivera Home Wi-Fi\n')
        put(self.root / 'pci.ids', '8086  Intel Corporation\n\t46a6  Alder Lake-P GT2 [Iris Xe Graphics]\n'
                                   '\t51f0  Alder Lake-P PCH CNVi WiFi\n\t51c8  Alder Lake PCH-P High Definition Audio Controller\n'
                                   '14e4  Broadcom Inc.\n\t4433  BCM4387 Wireless\n')
        put(self.root / 'usb.ids', '8087  Intel Corp.\n\t0033  AX211 Bluetooth\n04f2  Chicony Electronics Co., Ltd\n'
                                   '\tb76c  Integrated Camera\n')

    def pci(self, slot, kind, vendor, product, driver=None):
        device = self.sys / 'devices/pci0000:00' / slot
        for name, value in (('class', kind), ('vendor', '0x' + vendor), ('device', '0x' + product)):
            put(device / name, value + '\n')
        if driver:
            driven(device, driver)
        link = self.sys / 'bus/pci/devices' / slot
        link.parent.mkdir(parents=True, exist_ok=True)
        link.symlink_to(device)
        return device

    def usb(self, port, vendor, product, kind, driver=None):
        device = self.sys / 'devices/pci0000:00/0000:00:14.0/usb1' / port
        put(device / 'idVendor', vendor + '\n')
        put(device / 'idProduct', product + '\n')
        # What the device calls itself, and its number, are never read.
        put(device / 'product', "Alex's Phone Camera\n")
        put(device / 'serial', 'CAMSERIAL66\n')
        function = device / f'{port}:1.0'
        for name, value in zip(('bInterfaceClass', 'bInterfaceSubClass', 'bInterfaceProtocol'), kind):
            put(function / name, value + '\n')
        if driver:
            driven(function, driver)
        for entry in (device, function):
            link = self.sys / 'bus/usb/devices' / entry.name
            link.parent.mkdir(parents=True, exist_ok=True)
            link.symlink_to(entry)
        return function

    def laptop(self):
        graphics = self.pci('0000:00:02.0', '0x030000', '8086', '46a6', 'i915')
        (graphics / 'drm/card1').mkdir(parents=True)
        (graphics / 'drm/renderD128').mkdir()
        (self.sys / 'class/drm').mkdir(parents=True)
        (self.sys / 'class/drm/card1').symlink_to(graphics / 'drm/card1')
        (graphics / 'drm/card1/device').symlink_to(graphics)
        panel = self.sys / 'class/drm/card1-eDP-1'
        put(panel / 'status', 'connected\n')
        put(panel / 'modes', '2880x1800\n1920x1200\n')
        put(panel / 'edid', 'EDIDSERIAL55')
        put(self.sys / 'class/drm/card1-HDMI-A-1/status', 'disconnected\n')

        wifi = self.pci('0000:00:14.3', '0x028000', '8086', '51f0', 'iwlwifi')
        # A wireless adapter's name can be its hardware address.
        radio = self.sys / 'class/net/wlx0013efd01234'
        (radio / 'wireless').mkdir(parents=True)
        (radio / 'device').symlink_to(wifi)
        put(radio / 'address', '00:13:ef:d0:12:34\n')
        self.pci('0000:00:1f.3', '0x040300', '8086', '51c8', 'snd_hda_intel')

        bluetooth = self.usb('1-10', '8087', '0033', ('e0', '01', '01'), 'btusb')
        hci = self.sys / 'class/bluetooth/hci0'
        hci.mkdir(parents=True)
        (hci / 'device').symlink_to(bluetooth)
        put(hci / 'address', 'a4:c3:f0:11:22:33\n')
        put(hci / 'name', 'alexs-laptop\n')
        self.usb('1-6', '04f2', 'b76c', ('0e', '01', '00'), 'uvcvideo')

        put(self.proc / 'bus/input/devices', '\n\n'.join((
            'I: Bus=0018 Vendor=04f3 Product=3195 Version=0100\nN: Name="ELAN0676:00 04F3:3195 Touchpad"\n'
            'H: Handlers=mouse1 event7\nB: PROP=5\nB: EV=1b\nB: KEY=e520 10000 0 0 0 0\nB: ABS=2e0800000000003',
            # The same pad seen as a mouse, a mouse on the keyboard port, a pointing stick, and someone's own
            # trackpad paired over Bluetooth.
            'I: Bus=0018 Vendor=04f3 Product=3195 Version=0100\nN: Name="ELAN0676:00 04F3:3195 Mouse"\n'
            'H: Handlers=mouse0 event6\nB: PROP=0\nB: EV=17\nB: REL=3',
            'I: Bus=0011 Vendor=0002 Product=0013 Version=0006\nN: Name="VirtualPS/2 VMware VMMouse"\n'
            'H: Handlers=mouse4 event5\nB: PROP=1\nB: EV=7\nB: KEY=70000 0 0 0 0\nB: REL=3',
            'I: Bus=0011 Vendor=0002 Product=000a Version=0000\nN: Name="TPPS/2 Elan TrackPoint"\n'
            'H: Handlers=mouse2 event8\nB: PROP=21\nB: EV=7',
            'I: Bus=0005 Vendor=004c Product=0265 Version=0100\nN: Name="Alex Rivera\'s Trackpad"\n'
            'U: Uniq=a4:c3:f0:11:22:33\nH: Handlers=mouse3 event9\nB: PROP=5\nB: EV=1b\nB: ABS=2608000 3')) + '\n')
        (self.sys / 'firmware/efi/efivars').mkdir(parents=True)
        (self.sys / report.SECURE_BOOT).write_bytes(bytes((6, 0, 0, 0, 1)))

    def report(self, private=('arivera', 'Alex', 'Rivera')):
        lines = report.collect(self.root, pci_ids=(self.root / 'pci.ids',), usb_ids=(self.root / 'usb.ids',),
                               version='0.11.0')
        return report.render(lines, private)


class Report(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.computer = Computer(folder.name)

    def test_a_laptop_is_described_by_its_parts(self):
        self.computer.laptop()
        self.assertEqual(self.computer.report(), '''LumenStep hardware report 1

Computer: Northwind Aurora 14
Processor: Northwind Cascade 7 1260 (4 cores, 8 threads)
Memory: 16 GB usable
Graphics: Intel Iris Xe Graphics [8086:46a6], driver i915, accelerated
Screen: 2880 × 1800, built in
Wi-Fi: Intel Alder Lake-P PCH CNVi WiFi [8086:51f0], driver iwlwifi
Bluetooth: Intel Corp. AX211 Bluetooth [8087:0033], driver btusb
Sound: Intel Alder Lake PCH-P High Definition Audio Controller [8086:51c8], driver snd_hda_intel
Camera: Chicony Electronics Co., Ltd Integrated Camera [04f2:b76c], driver uvcvideo
Touchpad: [04f3:3195], works
Secure Boot: on
LumenStep: 0.11.0
Kernel: 6.12.122+deb13-amd64
''')

    def test_nothing_says_who_or_which(self):
        self.computer.laptop()
        text = self.computer.report(private=()).lower()
        for planted in PLANTED:
            self.assertNotIn(planted.lower(), text)

    def test_a_part_nothing_runs_is_still_named(self):
        self.computer.laptop()
        self.computer.pci('0000:02:00.0', '0x028000', '14e4', '4433')
        self.computer.usb('1-7', '0bda', '5411', ('0e', '01', '00'))
        text = self.computer.report()
        self.assertIn('; Broadcom Inc. BCM4387 Wireless [14e4:4433], no driver\n', text)
        self.assertIn('; [0bda:5411], no driver\n', text)

    def test_a_mouse_alone_is_not_a_touchpad(self):
        put(self.computer.proc / 'bus/input/devices',
            'I: Bus=0011 Vendor=0002 Product=0013 Version=0006\nN: Name="VirtualPS/2 VMware VMMouse"\n'
            'H: Handlers=mouse0 event2\nB: PROP=1\nB: EV=7\nB: KEY=70000 0 0 0 0\nB: REL=3\n\n'
            'I: Bus=0011 Vendor=0002 Product=0013 Version=0006\nN: Name="VirtualPS/2 VMware VMMouse"\n'
            'H: Handlers=mouse1 event3\nB: PROP=0\nB: EV=b\nB: KEY=70000 0 0 0 0\nB: ABS=3\n')
        self.assertIn('Touchpad: none found\n', self.computer.report())

    def test_secure_boot_says_what_the_firmware_offers(self):
        variables = (self.computer.sys / report.SECURE_BOOT).parent
        variables.mkdir(parents=True)
        # Nothing to read yet, as when the variables are not mounted.
        self.assertIn('Secure Boot: unknown\n', self.computer.report())
        (variables / 'Boot0000-8be4df61-93ca-11d2-aa0d-00e098032b8c').write_bytes(bytes(8))
        self.assertIn('Secure Boot: not supported\n', self.computer.report())
        (variables / Path(report.SECURE_BOOT).name).write_bytes(bytes((6, 0, 0, 0, 0)))
        self.assertIn('Secure Boot: off\n', self.computer.report())
        (variables / Path(report.SECURE_BOOT).name).write_bytes(bytes((6, 0, 0, 0, 1)))
        self.assertIn('Secure Boot: on\n', self.computer.report())

    def test_basic_display_is_not_accelerated(self):
        device = self.computer.sys / 'devices/platform/simple-framebuffer.0'
        (device / 'drm/card0').mkdir(parents=True)
        driven(device, 'simple-framebuffer')
        (self.computer.sys / 'class/drm').mkdir(parents=True)
        (self.computer.sys / 'class/drm/card0').symlink_to(device / 'drm/card0')
        (device / 'drm/card0/device').symlink_to(device)
        text = self.computer.report()
        self.assertIn('Graphics: simple-framebuffer, driver simple-framebuffer, not accelerated\n', text)

    def test_a_computer_with_nothing_to_read_still_reports(self):
        bare = Computer.__new__(Computer)
        with tempfile.TemporaryDirectory() as folder:
            bare.root = Path(folder)
            text = report.render(report.collect(folder, pci_ids=(), usb_ids=(), version=''))
        for line in ('Computer: unknown', 'Processor: unknown', 'Memory: unknown', 'Graphics: none found',
                     'Screen: none found', 'Wi-Fi: none found', 'Bluetooth: none found', 'Sound: none found',
                     'Camera: none found', 'Touchpad: none found', 'Secure Boot: not available',
                     'LumenStep: unknown', 'Kernel: unknown'):
            self.assertIn(line + '\n', text)

    def test_the_second_check_takes_out_an_address_or_a_name_a_maker_wrote_in(self):
        self.computer.laptop()
        dmi = self.computer.sys / 'class/dmi/id'
        (dmi / 'product_name').write_text('Aurora 14 00-13-EF-D0-12-34\n')
        (dmi / 'product_version').write_text("arivera's build for Alex\n")
        text = self.computer.report()
        self.assertIn(f"Computer: Northwind Aurora 14 {report.LEFT_OUT} ({report.LEFT_OUT}'s build for {report.LEFT_OUT})\n", text)
        # Short words and parts of longer ones are left alone, and so is a number pair.
        self.assertEqual(report.scrub('Maxim MAX98373 [8086:51c8]', ('Max', 'al', '')), 'Maxim MAX98373 [8086:51c8]')

    def test_the_account_is_scrubbed_and_the_computer_name_is_not(self):
        import pwd
        import socket
        words = report.private_words()
        self.assertIn(pwd.getpwuid(os.getuid()).pw_name, words)
        self.assertNotIn(socket.gethostname(), words)


if __name__ == '__main__':
    unittest.main()
