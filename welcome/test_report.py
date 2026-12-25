# SPDX-License-Identifier: GPL-2.0-or-later
"""The hardware report names the parts and never who or which.

The computer here is made up, in a temporary folder. It carries serial
numbers, hardware addresses and the names of a person, a computer and a
network in every place a real one keeps them, and none may reach the report.
Looking is all the report does, and only at fields that cannot hold any of
those. Every file it opens is on a list here, so a new one is a decision.
"""
import os
import sys
import tempfile
import unittest
from pathlib import Path

import report

PLANTED = ('PF4SERIAL77', 'BOARDSERIAL88', 'CHASSIS99', '4c4c4544-0042-4810-8052-b4c04f4e4e32',
           '00:13:ef:d0:12:34', '0013efd01234', 'a4:c3:f0:11:22:33', 'alexs-laptop', 'Alex', 'Rivera', 'arivera',
           'Rivera Home Wi-Fi', 'EDIDSERIAL55', 'CAMSERIAL66', 'BATSERIAL44', 'Desk Webcam', 'alexs-radio',
           'a4:c3:f0:44:55:66', 'Pocket Speaker', 'FPSERIAL22')
# Files that can say who or which. They sit beside the ones the report reads, and none is ever opened.
TRAPS = ('product_serial', 'board_serial', 'chassis_serial', 'product_uuid', 'hostname', 'home.nmconnection',
         'address', 'name', 'edid', 'product', 'serial', 'serial_number', 'manufacturer', 'model_name', 'id')
# Every file the report may open. `devices` is the kernel's list of input devices, read for the lines that
# carry numbers, never for the line that carries a name.
READ = {'sys_vendor', 'product_name', 'product_version', 'cpuinfo', 'cpuinfo_max_freq', 'meminfo', 'osrelease',
        'pci.ids', 'usb.ids', 'fingerprints.hwdb', 'class', 'vendor', 'device', 'idVendor', 'idProduct',
        'bInterfaceClass', 'bInterfaceSubClass', 'bInterfaceProtocol', 'status', 'modes', 'type', 'soft', 'hard',
        'scope', 'present', 'capacity', 'mem_sleep', 'devices', Path(report.SECURE_BOOT).name}
_watching, _opened = [], []


def _note(event, arguments):
    if event == 'open' and _watching and isinstance(arguments[0], (str, bytes, os.PathLike)):
        _opened.append(os.fsdecode(arguments[0]))


sys.addaudithook(_note)


# The made-up laptop's report. welcome/app/test/fake-helper gives the app's tests the same text.
SAMPLE = '''LumenStep hardware report 2

Computer: Northwind Aurora 14
Processor: Northwind Cascade 7 1260 (4 cores, 8 threads)
Memory: 16 GB usable
Graphics: Intel Iris Xe Graphics [8086:46a6], driver i915, render device present
Screen: 2880 × 1800, built in
Brightness: control present
Wi-Fi: Intel Alder Lake-P PCH CNVi WiFi [8086:51f0], driver iwlwifi; interface present, switched on
Bluetooth: Intel Corp. AX211 Bluetooth [8087:0033], driver btusb; adapter present, switched on
Sound: Intel Alder Lake PCH-P High Definition Audio Controller [8086:51c8], driver snd_hda_intel; 2 playback devices
Camera: Chicony Electronics Co., Ltd Integrated Camera [04f2:b76c], driver uvcvideo; capture device present
Touchpad: [04f3:3195], recognized
Fingerprint reader: Shenzhen Goodix Technology Co.,Ltd. Fingerprint Reader [27c6:658c], libfprint driver goodixmoc
Battery: present, reporting its charge
Sleep: s2idle, deep; deep in use
Secure Boot: on
LumenStep: 0.11.0
Kernel: 6.12.122+deb13-amd64
'''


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
                                   '\tb76c  Integrated Camera\n27c6  Shenzhen Goodix Technology Co.,Ltd.\n'
                                   '\t658c  Fingerprint Reader\n')
        put(self.root / 'fingerprints.hwdb', '# Supported by libfprint driver goodixmoc\nusb:v27C6p658C*\n'
                                             ' ID_AUTOSUSPEND=1\n ID_PERSIST=0\n\n# Known unsupported devices\n'
                                             'usb:v138Ap0091*\n ID_AUTOSUSPEND=1\n ID_PERSIST=0\n')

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

    def switch(self, number, kind, soft=0, hard=0):
        """A radio's switch, as rfkill shows it. Its name can be the adapter's own."""
        entry = self.sys / f'class/rfkill/rfkill{number}'
        for name, value in dict(type=kind, soft=soft, hard=hard, name='alexs-radio').items():
            put(entry / name, f'{value}\n')

    def battery(self, name='BAT0', **fields):
        entry = self.sys / 'class/power_supply' / name
        for field, value in dict(dict(type='Battery', present=1, capacity=83, serial_number='BATSERIAL44',
                                      manufacturer='Rivera Cells', model_name='BATSERIAL44-A'), **fields).items():
            if value is not None:
                put(entry / field, f'{value}\n')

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
        self.switch(0, 'wlan')
        self.pci('0000:00:1f.3', '0x040300', '8086', '51c8', 'snd_hda_intel')
        # Two outputs and a microphone. A card's name can be one someone gave a paired speaker.
        for entry in ('pcmC0D0p', 'pcmC0D3p', 'pcmC0D0c', 'controlC0'):
            (self.sys / 'class/sound' / entry).mkdir(parents=True)
        put(self.sys / 'class/sound/card0/id', 'Pocket Speaker\n')

        bluetooth = self.usb('1-10', '8087', '0033', ('e0', '01', '01'), 'btusb')
        hci = self.sys / 'class/bluetooth/hci0'
        hci.mkdir(parents=True)
        (hci / 'device').symlink_to(bluetooth)
        put(hci / 'address', 'a4:c3:f0:11:22:33\n')
        put(hci / 'name', 'alexs-laptop\n')
        self.switch(1, 'bluetooth')
        put(self.sys / 'class/rfkill/rfkill1/device/address', 'a4:c3:f0:44:55:66\n')
        self.usb('1-6', '04f2', 'b76c', ('0e', '01', '00'), 'uvcvideo')
        put(self.sys / 'class/video4linux/video0/name', 'Desk Webcam\n')
        reader = self.usb('1-9', '27c6', '658c', ('ff', '00', '00')).parent
        put(reader / 'serial', 'FPSERIAL22\n')
        self.battery()
        # A wireless mouse reports a battery of its own.
        self.battery('hidpp_battery_0', scope='Device', model_name="Alex's Mouse")
        put(self.sys / 'class/power_supply/AC/type', 'Mains\n')
        (self.sys / 'class/backlight/intel_backlight').mkdir(parents=True)
        put(self.sys / 'power/mem_sleep', 's2idle [deep]\n')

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
                               fingerprints=self.root / 'fingerprints.hwdb', version='0.11.0')
        return report.render(lines, private)


class Report(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.computer = Computer(folder.name)

    def test_a_laptop_is_described_by_its_parts(self):
        self.computer.laptop()
        self.assertEqual(self.computer.report(), SAMPLE)
        # The app's tests show the same report.
        self.assertIn(f"REPORT = '''{SAMPLE}'''", (Path(__file__).parent / 'app/test/fake-helper').read_text())

    def test_nothing_says_who_or_which(self):
        self.computer.laptop()
        text = self.computer.report(private=()).lower()
        for planted in PLANTED:
            self.assertNotIn(planted.lower(), text)

    def test_only_fields_that_cannot_name_anyone_are_opened(self):
        self.computer.laptop()
        planted = [path for path in self.computer.root.rglob('*') if path.is_file() and path.name in TRAPS]
        self.assertGreater(len(planted), 20)
        del _opened[:]
        _watching.append(True)
        try:
            self.computer.report()
        finally:
            _watching.pop()
        root = os.path.realpath(self.computer.root)
        inside = {os.path.realpath(path) for path in _opened if os.path.realpath(path).startswith(root + os.sep)}
        self.assertGreater(len(inside), 30)
        self.assertEqual({os.path.basename(path) for path in inside} - READ, set())
        self.assertEqual(inside & {os.path.realpath(path) for path in planted}, set())

    def test_a_part_nothing_runs_is_still_named(self):
        self.computer.laptop()
        self.computer.pci('0000:02:00.0', '0x028000', '14e4', '4433')
        self.computer.usb('1-7', '0bda', '5411', ('0e', '01', '00'))
        text = self.computer.report()
        self.assertIn('; Broadcom Inc. BCM4387 Wireless [14e4:4433], no driver; interface present, switched on\n', text)
        self.assertIn('; [0bda:5411], no driver; capture device present\n', text)

    def test_a_chip_with_a_driver_and_nothing_to_show_for_it_says_so(self):
        # Each has its driver, and none came up: no interface, no adapter, no output, no capture device.
        self.computer.pci('0000:00:14.3', '0x028000', '8086', '51f0', 'iwlwifi')
        self.computer.usb('1-10', '8087', '0033', ('e0', '01', '01'), 'btusb')
        self.computer.pci('0000:00:1f.3', '0x040300', '8086', '51c8', 'snd_hda_intel')
        (self.computer.sys / 'class/sound/pcmC0D0c').mkdir(parents=True)
        self.computer.usb('1-6', '04f2', 'b76c', ('0e', '01', '00'), 'uvcvideo')
        text = self.computer.report()
        self.assertIn('Wi-Fi: Intel Alder Lake-P PCH CNVi WiFi [8086:51f0], driver iwlwifi; no interface\n', text)
        self.assertIn('Bluetooth: Intel Corp. AX211 Bluetooth [8087:0033], driver btusb; no adapter\n', text)
        self.assertIn('[8086:51c8], driver snd_hda_intel; no playback device\n', text)
        self.assertIn('[04f2:b76c], driver uvcvideo; no capture device\n', text)

    def test_a_radio_that_is_switched_off_says_how(self):
        self.computer.laptop()
        self.computer.switch(0, 'wlan', soft=1)
        # One switch of two is enough to silence the radio, and a switch on the computer outranks the system's.
        self.computer.switch(2, 'bluetooth', soft=1, hard=1)
        text = self.computer.report()
        self.assertIn('driver iwlwifi; interface present, switched off\n', text)
        self.assertIn('driver btusb; adapter present, switched off in hardware\n', text)
        # Another kind of radio says nothing about these two.
        self.computer.switch(0, 'wwan', soft=1)
        self.assertIn('driver iwlwifi; interface present\n', self.computer.report())

    def test_a_camera_wired_to_the_processor_is_counted(self):
        self.computer.pci('0000:00:05.0', '0x048000', '8086', 'a75d')
        # Another maker's part of the same class is not a camera.
        self.computer.pci('0000:04:00.5', '0x048000', '1022', '15e2', 'snd_pci_acp6x')
        self.assertIn('Camera: Intel [8086:a75d], no driver; no capture device\n', self.computer.report())

    def test_a_fingerprint_reader_says_whether_debian_runs_it(self):
        self.assertIn('Fingerprint reader: none found\n', self.computer.report())
        self.computer.usb('1-9', '27c6', '658c', ('ff', '00', '00'))
        self.computer.usb('1-8', '138a', '0091', ('ff', '00', '00'))
        self.assertIn('Fingerprint reader: [138a:0091], no libfprint driver; Shenzhen Goodix Technology Co.,Ltd. '
                      'Fingerprint Reader [27c6:658c], libfprint driver goodixmoc\n', self.computer.report())
        # Without the table there is no telling a reader from any other part.
        (self.computer.root / 'fingerprints.hwdb').unlink()
        self.assertIn('Fingerprint reader: none found\n', self.computer.report())

    def test_a_battery_is_the_computers_own_and_says_whether_it_reports(self):
        self.computer.battery('hidpp_battery_0', scope='Device')
        self.assertIn('Battery: none found\n', self.computer.report())
        self.computer.battery(capacity=None)
        self.assertIn('Battery: present, not reporting its charge\n', self.computer.report())
        self.computer.battery('BAT1')
        self.computer.battery()
        self.assertIn('Battery: 2 present, reporting its charge\n', self.computer.report())
        # A bay with no battery in it.
        self.computer.battery('BAT1', present=0)
        self.assertIn('Battery: present, reporting its charge\n', self.computer.report())

    def test_sleep_names_the_modes_on_offer(self):
        self.assertIn('Sleep: none offered\n', self.computer.report())
        put(self.computer.sys / 'power/mem_sleep', '[s2idle]\n')
        self.assertIn('Sleep: s2idle\n', self.computer.report())
        put(self.computer.sys / 'power/mem_sleep', 's2idle shallow [deep]\n')
        self.assertIn('Sleep: s2idle, shallow, deep; deep in use\n', self.computer.report())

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

    def test_a_driver_that_only_shows_a_picture_has_no_render_device(self):
        device = self.computer.sys / 'devices/platform/simple-framebuffer.0'
        (device / 'drm/card0').mkdir(parents=True)
        driven(device, 'simple-framebuffer')
        (self.computer.sys / 'class/drm').mkdir(parents=True)
        (self.computer.sys / 'class/drm/card0').symlink_to(device / 'drm/card0')
        (device / 'drm/card0/device').symlink_to(device)
        text = self.computer.report()
        self.assertIn('Graphics: simple-framebuffer, driver simple-framebuffer, no render device\n', text)

    def test_a_computer_with_nothing_to_read_still_reports(self):
        bare = Computer.__new__(Computer)
        with tempfile.TemporaryDirectory() as folder:
            bare.root = Path(folder)
            text = report.render(report.collect(folder, pci_ids=(), usb_ids=(), fingerprints=bare.root / 'none',
                                                version=''))
        for line in ('Computer: unknown', 'Processor: unknown', 'Memory: unknown', 'Graphics: none found',
                     'Screen: none found', 'Brightness: no control found', 'Wi-Fi: none found',
                     'Bluetooth: none found', 'Sound: none found', 'Camera: none found', 'Touchpad: none found',
                     'Fingerprint reader: none found', 'Battery: none found', 'Sleep: none offered',
                     'Secure Boot: not available', 'LumenStep: unknown', 'Kernel: unknown'):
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
