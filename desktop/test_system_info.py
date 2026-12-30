# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for desktop/system_info.py using synthetic sysfs/procfs fixtures."""
import os
from pathlib import Path
import tempfile
import subprocess
import unittest
from unittest.mock import MagicMock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import as_root
import system_info


def _write(base, rel, content):
    path = Path(base) / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    if isinstance(content, bytes):
        path.write_bytes(content)
    else:
        path.write_text(content, encoding='utf-8')
    return path


class SystemInfoTest(unittest.TestCase):
    def test_brand_detection_recognized_manufacturers(self):
        cases = [
            (dict(vendor='LENOVO', product='21D4000LUS', family='ThinkPad Z16 Gen 1'),
             'lenovo-thinkpad', 'LENOVO · THINKPAD', 'E2231A'),
            (dict(vendor='LENOVO', product='82YM', family='IdeaPad Pro 5'),
             'lenovo', 'LENOVO', 'E2231A'),
            (dict(vendor='Dell Inc.', product='XPS 13 9315'),
             'dell', 'DELL', '007DB8'),
            (dict(vendor='HP', product='HP EliteBook 840 G9'),
             'hp', 'HP', '0096D6'),
            (dict(vendor='Hewlett-Packard', product='HP ZBook Studio'),
             'hp', 'HP', '0096D6'),
            (dict(vendor='Framework', product='Laptop 13 (AMD Ryzen 7040Series)'),
             'framework', 'FRAMEWORK', 'F15A24'),
            (dict(vendor='Apple Inc.', product='MacBookPro16,1', family='MacBook Pro'),
             'apple', 'APPLE', '6E6E73'),
            (dict(vendor='System76', product='Galago Pro'),
             'system76', 'SYSTEM76', 'D97706'),
            (dict(vendor='ASUSTeK COMPUTER INC.', product='Zenbook 14'),
             'asus', 'ASUS', '00539B'),
            (dict(vendor='Microsoft Corporation', product='Surface Laptop 5'),
             'microsoft', 'MICROSOFT', '0078D4'),
            (dict(vendor='Acer', product='Swift 3'),
             'acer', 'ACER', '65A30D'),
            (dict(vendor='QEMU', product='Standard PC (Q35 + ICH9, 2009)'),
             'vm', 'VIRTUAL MACHINE', '64738B'),
            (dict(vendor='Custom Builder', product='Workstation One'),
             'generic', 'LUMENSTEP', ''),
        ]
        for kwargs, expected_id, expected_badge, expected_accent in cases:
            brand = system_info.detect_brand(**kwargs)
            self.assertEqual(brand['id'], expected_id, kwargs)
            self.assertEqual(brand['badge'], expected_badge, kwargs)
            self.assertEqual(brand['accent'], expected_accent, kwargs)

    def test_date_and_uptime_formatting(self):
        self.assertEqual(system_info.format_dmi_date('08/13/2026'), 'August 13, 2026')
        self.assertEqual(system_info.format_dmi_date('2025-03-04'), 'March 4, 2025')
        self.assertEqual(system_info.format_dmi_date('Not Specified'), '')
        self.assertEqual(system_info.format_uptime(45), '0 minutes')
        self.assertEqual(system_info.format_uptime(3665), '1 hour, 1 minute')
        self.assertEqual(system_info.format_uptime(90060), '1 day, 1 hour, 1 minute')

    def test_full_synthetic_thinkpad_snapshot(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sysfs = root / 'sys'
            procfs = root / 'proc'
            etc = root / 'etc'
            pci_ids = root / 'pci.ids'

            # DMI fields (Lenovo ThinkPad style: product_name=MTM, product_version=friendly name)
            _write(sysfs, 'class/dmi/id/sys_vendor', 'LENOVO\n')
            _write(sysfs, 'class/dmi/id/product_name', '21D4000LUS\n')
            _write(sysfs, 'class/dmi/id/product_version', 'ThinkPad Z16 Gen 1\n')
            _write(sysfs, 'class/dmi/id/product_family', 'ThinkPad Z16 Gen 1\n')
            _write(sysfs, 'class/dmi/id/product_sku', 'LENOVO_MT_21D4_BU_Think\n')
            _write(sysfs, 'class/dmi/id/board_vendor', 'LENOVO\n')
            _write(sysfs, 'class/dmi/id/board_name', '21D4000LUS\n')
            _write(sysfs, 'class/dmi/id/board_version', 'Not Defined\n')
            _write(sysfs, 'class/dmi/id/bios_vendor', 'LENOVO\n')
            _write(sysfs, 'class/dmi/id/bios_version', 'N3GET81W (1.81 )\n')
            _write(sysfs, 'class/dmi/id/bios_date', '08/13/2026\n')
            _write(sysfs, 'class/dmi/id/ec_firmware_release', '1.70\n')
            _write(sysfs, 'class/dmi/id/chassis_type', '10\n')
            _write(sysfs, 'class/dmi/id/product_serial', 'PF3EXAMPLE\n')

            # UEFI + Secure Boot on + TPM 2.0
            _write(sysfs, 'firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c',
                   bytes([6, 0, 0, 0, 1]))
            _write(sysfs, 'class/tpm/tpm0/tpm_version_major', '2\n')

            # Built-in eDP EDID (week 14, year 2023 -> byte 17 = 33)
            edid = bytearray(128)
            edid[0:8] = b'\x00\xff\xff\xff\xff\xff\xff\x00'
            edid[16] = 14
            edid[17] = 33
            _write(sysfs, 'class/drm/card0-eDP-1/edid', bytes(edid))

            # Dual GPUs
            pci_ids.write_text(
                '1002  Advanced Micro Devices, Inc. [AMD/ATI]\n'
                '\t743f  Navi 24 [Radeon RX 6500M]\n'
                '\t1681  Rembrandt [Radeon 680M]\n',
                encoding='utf-8',
            )
            _write(sysfs, 'class/drm/card0/device/vendor', '0x1002\n')
            _write(sysfs, 'class/drm/card0/device/device', '0x743f\n')
            _write(sysfs, 'class/drm/card0/device/mem_info_vram_total', str(4 * 1024 ** 3))
            _write(sysfs, 'class/drm/card1/device/vendor', '0x1002\n')
            _write(sysfs, 'class/drm/card1/device/device', '0x1681\n')
            _write(sysfs, 'class/drm/card1/device/mem_info_vram_total', str(512 * 1024 ** 2))

            # CPU
            _write(procfs, 'cpuinfo', (
                'processor\t: 0\nmodel name\t: AMD Ryzen 9 PRO 6950H with Radeon Graphics\n'
                'physical id\t: 0\ncore id\t\t: 0\ncpu cores\t: 2\n\n'
                'processor\t: 1\nmodel name\t: AMD Ryzen 9 PRO 6950H with Radeon Graphics\n'
                'physical id\t: 0\ncore id\t\t: 0\ncpu cores\t: 2\n\n'
                'processor\t: 2\nmodel name\t: AMD Ryzen 9 PRO 6950H with Radeon Graphics\n'
                'physical id\t: 0\ncore id\t\t: 1\ncpu cores\t: 2\n\n'
                'processor\t: 3\nmodel name\t: AMD Ryzen 9 PRO 6950H with Radeon Graphics\n'
                'physical id\t: 0\ncore id\t\t: 1\ncpu cores\t: 2\n'
            ))
            _write(sysfs, 'devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq', '4940000\n')
            _write(procfs, 'meminfo', 'MemTotal:       32106180 kB\n')
            _write(procfs, 'uptime', '7320.5 24000.0\n')

            # Storage (NVMe + ignored loop device)
            _write(sysfs, 'block/nvme0n1/size', str(4_000_000_000))
            _write(sysfs, 'block/nvme0n1/device/model', 'WD PC SN810\n')
            _write(sysfs, 'block/nvme0n1/queue/rotational', '0\n')
            _write(sysfs, 'block/loop0/size', '100000\n')

            # Battery health
            _write(sysfs, 'class/power_supply/BAT0/type', 'Battery\n')
            _write(sysfs, 'class/power_supply/BAT0/present', '1\n')
            _write(sysfs, 'class/power_supply/BAT0/energy_full', '68400000\n')
            _write(sysfs, 'class/power_supply/BAT0/energy_full_design', '72000000\n')
            _write(sysfs, 'class/power_supply/BAT0/cycle_count', '42\n')
            _write(sysfs, 'class/power_supply/BAT0/technology', 'Li-poly\n')

            _write(etc, 'os-release', 'PRETTY_NAME="Debian GNU/Linux 13 (trixie)"\n')

            udev_out = '\n'.join([
                'ID_VENDOR_FROM_DATABASE=Lenovo',
                'MEMORY_DEVICE_0_SIZE=17179869184',
                'MEMORY_DEVICE_0_TYPE=LPDDR5',
                'MEMORY_DEVICE_0_CONFIGURED_SPEED_MTS=6400',
                'MEMORY_DEVICE_0_MANUFACTURER=Micron Technology',
                'MEMORY_DEVICE_1_SIZE=17179869184',
                'MEMORY_DEVICE_1_TYPE=LPDDR5',
                'MEMORY_DEVICE_1_CONFIGURED_SPEED_MTS=6400',
                'MEMORY_DEVICE_1_MANUFACTURER=Micron Technology',
            ])

            info = system_info.read_system_info(
                sysfs=sysfs, procfs=procfs, etc=etc, root_path=str(root),
                pci_ids_paths=(pci_ids,), udev_runner=lambda: udev_out,
                personal=True, displays=['Built-in Display (eDP-1) · 3840 × 2400 @ 60 Hz'],
                xwayland=False,
            )

            self.assertEqual(info['brand']['id'], 'lenovo-thinkpad')
            self.assertEqual(info['model'], 'ThinkPad Z16 Gen 1')
            self.assertEqual(info['modelNumber'], '21D4000LUS')
            self.assertEqual(info['serial'], 'PF3EXAMPLE')
            self.assertEqual(info['bios'], 'LENOVO · N3GET81W (1.81)')
            self.assertEqual(info['firmwareMode'], 'UEFI · Secure Boot on')
            self.assertEqual(info['firmwareDate'], 'August 13, 2026')
            self.assertEqual(info['ecFirmware'], '1.70')
            self.assertEqual(info['panelDate'], 'Week 14, 2023')
            self.assertEqual(info['tpm'], 'TPM 2.0')
            self.assertIn('2 cores, 4 threads, up to 4.94 GHz', info['cpu'])
            self.assertEqual(len(info['gpus']), 2)
            self.assertIn('AMD Radeon RX 6500M · 4 GB VRAM', info['gpus'][0])
            self.assertIn('AMD Radeon 680M · 512 MB VRAM', info['gpus'][1])
            self.assertEqual(info['memory'], '32 GB LPDDR5 · 6400 MT/s (2 × 16 GB, Micron Technology)')
            self.assertEqual(info['battery'], '95% health · 42 cycles · Li-poly')
            self.assertEqual(len(info['disks']), 1)
            self.assertIn('WD PC SN810', info['disks'][0])
            self.assertEqual(info['os'], 'Debian GNU/Linux 13 (trixie)')
            self.assertEqual(info['renderer'], 'AppKit (native)')
            self.assertEqual(info['windowing'], 'Wayland (native)')
            self.assertEqual(info['uptime'], '2 hours, 2 minutes')
            self.assertIn('Serial Number: PF3EXAMPLE', info['copyText'])

    def test_preview_mode_hides_serial_and_placeholders_stripped(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sysfs = root / 'sys'
            procfs = root / 'proc'
            etc = root / 'etc'
            _write(sysfs, 'class/dmi/id/sys_vendor', 'To be filled by O.E.M.\n')
            _write(sysfs, 'class/dmi/id/product_name', 'Default string\n')
            _write(sysfs, 'class/dmi/id/product_serial', 'SECRET-SERIAL-123\n')
            _write(procfs, 'meminfo', 'MemTotal:       16384000 kB\n')
            _write(etc, 'os-release', 'NAME="Debian"\n')

            info = system_info.read_system_info(
                sysfs=sysfs, procfs=procfs, etc=etc, root_path=str(root),
                pci_ids_paths=(), udev_runner=lambda: '',
                personal=False, can_reveal_serial=True,
            )
            self.assertEqual(info['brand']['id'], 'generic')
            self.assertEqual(info['model'], 'Linux Computer')
            self.assertEqual(info['serial'], '')
            self.assertFalse(info['canRevealSerial'])
            self.assertEqual(info['hostname'], 'lumenstep-preview')
            self.assertNotIn('SECRET-SERIAL-123', info['copyText'])

    def test_protected_serial_offers_reveal_only_when_allowed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sysfs = root / 'sys'
            procfs = root / 'proc'
            etc = root / 'etc'
            _write(sysfs, 'class/dmi/id/sys_vendor', 'Framework\n')
            _write(sysfs, 'class/dmi/id/product_name', 'Laptop 13\n')
            serial_path = _write(sysfs, 'class/dmi/id/product_serial', 'FRAN1234\n')
            os.chmod(serial_path, 0)
            try:
                info = system_info.read_system_info(
                    sysfs=sysfs, procfs=procfs, etc=etc, root_path=str(root),
                    pci_ids_paths=(), udev_runner=lambda: '',
                    personal=True, can_reveal_serial=True,
                )
                if os.geteuid() != 0:
                    self.assertTrue(info['serialProtected'])
                    self.assertTrue(info['canRevealSerial'])
                    self.assertEqual(info['serial'], '')
                revealed = system_info.read_system_info(
                    sysfs=sysfs, procfs=procfs, etc=etc, root_path=str(root),
                    pci_ids_paths=(), udev_runner=lambda: '',
                    personal=True, can_reveal_serial=True, revealed_serial='FRAN1234',
                )
                self.assertEqual(revealed['serial'], 'FRAN1234')
                self.assertFalse(revealed['canRevealSerial'])
            finally:
                os.chmod(serial_path, 0o600)

    def test_branded_os_release_avoids_duplicate_hero_os(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sysfs = root / 'sys'
            procfs = root / 'proc'
            etc = root / 'etc'
            _write(procfs, 'meminfo', 'MemTotal:       16384000 kB\n')
            _write(etc, 'os-release', 'PRETTY_NAME="LumenStep 0.11.0 (26.04 LTS)"\nNAME="LumenStep"\nID=lumenstep\n')
            _write(root, 'usr/lib/os-release.distrib', 'PRETTY_NAME="Ubuntu 26.04.1 LTS"\nID=ubuntu\n')
            info = system_info.read_system_info(
                sysfs=sysfs, procfs=procfs, etc=etc, root_path=str(root),
                pci_ids_paths=(), udev_runner=lambda: '',
            )
            self.assertEqual(info['os'], 'LumenStep 0.11.0 (26.04 LTS)')
            self.assertEqual(info['heroOs'], f"{info['desktop']} · Ubuntu 26.04.1 LTS")

            os.unlink(root / 'usr/lib/os-release.distrib')
            info_no_distrib = system_info.read_system_info(
                sysfs=sysfs, procfs=procfs, etc=etc, root_path=str(root),
                pci_ids_paths=(), udev_runner=lambda: '',
            )
            self.assertNotIn(' · LumenStep', info_no_distrib['heroOs'])
            self.assertTrue(info_no_distrib['heroOs'].startswith('LumenStep'))

    def reveal(self, answer):
        """Reveal the serial number with root's answer made up, and polkit's way standing by."""
        gio = MagicMock()
        gio.Gio.bus_get_sync.return_value.call_sync.return_value.unpack.return_value = ('FROM-POLKIT',)
        with patch.object(as_root, 'call', side_effect=[answer]), \
                patch.dict(sys.modules, {'gi': MagicMock(repository=gio), 'gi.repository': gio}):
            try:
                serial = system_info.reveal_hardware_serial()
            except (ValueError, subprocess.SubprocessError):
                serial = None
        return serial, gio.Gio.bus_get_sync.called

    def test_serial_asks_polkit_only_when_a_password_is_needed(self):
        self.assertEqual(self.reveal(['FRAN1234']), ('FRAN1234', False))
        self.assertEqual(self.reveal(None), ('FROM-POLKIT', True))
        # Firmware without a serial number is an answer: a password would not change it.
        self.assertEqual(self.reveal(['Default string']), (None, False))
        self.assertEqual(self.reveal(subprocess.CalledProcessError(1, 'as-root')), (None, False))


class HeldSpaceTest(unittest.TestCase):
    """Deleted files that are still open, read from this test's own process and never from the computer's."""

    def setUp(self):
        self.had = os.environ.pop('LUMEN_TEST_HELD_SPACE', None)
        build = Path(__file__).resolve().parent.parent / 'build'
        build.mkdir(exist_ok=True)
        self.folder = tempfile.TemporaryDirectory(dir=build)
        self.root = Path(self.folder.name)
        # A made-up process whose open files are this test's own.
        self.proc = self.root / 'proc'
        _write(self.proc, '4242/comm', 'made-up\n')
        os.symlink(f'/proc/{os.getpid()}/fd', self.proc / '4242' / 'fd')
        self.open = []

    def tearDown(self):
        for file in self.open:
            file.close()
        self.folder.cleanup()
        if self.had is not None:
            os.environ['LUMEN_TEST_HELD_SPACE'] = self.had

    def read(self):
        return system_info._read_held_space(procfs=self.proc, apps=[self.root / 'applications'], worth=0)

    def app(self, app_id, name, program, more=''):
        _write(self.root, f'applications/{app_id}.desktop',
               f'[Desktop Entry]\nType=Application\nName={name}\nExec={program} %U\n{more}\n'
               f'[Desktop Action new]\nName=New Window\nExec={program} --new\n')

    def hold(self, size, delete=True, folder=None):
        path = Path(folder or self.root) / f'held-{len(self.open)}'
        file = open(path, 'w+b')
        file.write(os.urandom(size))
        file.flush()
        os.fsync(file.fileno())
        if delete:
            path.unlink()
        self.open.append(file)
        return file

    def test_counts_each_deleted_file_on_a_disk_once(self):
        if system_info._in_memory(self.root):
            self.skipTest('the checkout is kept in memory')
        self.assertEqual(self.read(), (0, '', []))
        first = self.hold(3 << 20)
        self.hold(1 << 20, delete=False)
        again = os.dup(first.fileno())
        try:
            size, name, rows = self.read()
        finally:
            os.close(again)
        self.assertGreaterEqual(size, 3 << 20)
        self.assertLess(size, 4 << 20)
        self.assertEqual(name, 'made-up')
        self.assertEqual(rows, [{'name': 'made-up', 'bytes': size, 'size': system_info._format_history_bytes(size)}])
        first.close()
        self.open.remove(first)
        self.assertEqual(self.read(), (0, '', []))

    def test_leaves_out_files_in_memory(self):
        if not os.path.isdir('/dev/shm') or not system_info._in_memory('/dev/shm'):
            self.skipTest('no folder in memory')
        self.hold(2 << 20, folder='/dev/shm')
        self.assertEqual(self.read(), (0, '', []))

    def test_names_a_program_only_when_quitting_it_frees_most(self):
        if system_info._in_memory(self.root):
            self.skipTest('the checkout is kept in memory')
        self.hold(1 << 20)
        # A second process of the same program holds the same file: one program to quit.
        _write(self.proc, '4243/comm', 'made-up\n')
        os.symlink(f'/proc/{os.getpid()}/fd', self.proc / '4243' / 'fd')
        size, name, rows = self.read()
        self.assertGreaterEqual(size, 1 << 20)
        self.assertLess(size, 2 << 20)
        self.assertEqual(name, 'made-up')
        self.assertEqual([row['name'] for row in rows], ['made-up'])
        # Another program holds it too, so quitting either one frees nothing: the room is in the shared row.
        _write(self.proc, '4243/comm', 'other\n')
        total, name, rows = self.read()
        self.assertEqual(name, '')
        self.assertEqual([(row['name'], row['bytes']) for row in rows], [('Held by more than one app', total)])

    def test_rows_add_up_to_the_whole(self):
        gb = 1_000_000_000
        total, name, rows = system_info._held_answer(
            {'Google Chrome': 9 * gb, 'Slack': 4 * gb, 'Files': 3 * gb, 'tiny': 5_000_000, 'small': 7_000_000}, 2 * gb)
        self.assertEqual(total, 18 * gb + 12_000_000)
        self.assertEqual(name, '')
        self.assertEqual([(row['name'], row['size']) for row in rows],
                         [('Google Chrome', '9.0 GB'), ('Slack', '4.0 GB'), ('Files', '3.0 GB'),
                          ('Other apps', '12.0 MB'), ('Held by more than one app', '2.0 GB')])
        self.assertEqual(sum(row['bytes'] for row in rows), total)
        self.assertEqual(system_info._held_detail(rows).splitlines()[0], 'Google Chrome · 9.0 GB')
        self.assertEqual(system_info._held_detail(rows[:1]), '')
        # One app that frees more than half is still named, with the others behind the link.
        self.assertEqual(system_info._held_answer({'Google Chrome': 12 * gb, 'Slack': 4 * gb}, 0)[1], 'Google Chrome')
        # Many apps make no more rows than a sheet can hold: the smallest go to Other apps.
        many = system_info._held_answer({f'App {n:02}': gb for n in range(30)}, 0)[2]
        self.assertEqual(len(many), 13)
        self.assertEqual(many[-1], {'name': 'Other apps', 'bytes': 18 * gb, 'size': '18.0 GB'})

    def test_says_the_name_of_the_app(self):
        if system_info._in_memory(self.root):
            self.skipTest('the checkout is kept in memory')
        self.hold(1 << 20)
        process = self.proc / '4242'
        # By the unit the app was started in, with and without the name of what started it.
        self.app('org.example.Painter', 'Painter', 'painter-bin')
        for unit in ('app-org.example.Painter-91ab.scope', 'app-gnome-org.example.Painter-4242.scope',
                     'app-org.example.Painter@3f.service'):
            _write(process, 'cgroup', f'0::/user.slice/user-1000.slice/user@1000.service/app.slice/{unit}\n')
            self.assertEqual(self.read()[1], 'Painter', unit)
        self.app('made_up-app', 'Dashed', 'dashed')
        _write(process, 'cgroup', '0::/user.slice/app.slice/app-made_up\\x2dapp-12.scope\n')
        self.assertEqual(self.read()[1], 'Dashed')
        _write(process, 'cgroup', '0::/user.slice/user-1000.slice/session-2.scope\n')
        self.assertEqual(self.read()[1], 'made-up')
        # By a launcher beside the program, as a browser in a folder of its own has.
        suite = self.root / 'opt' / 'browser'
        launcher = _write(suite, 'browser-launcher', '#!/bin/sh\n')
        os.symlink(suite / 'browser', process / 'exe')
        self.app('made-up-browser', 'Made-Up Browser', str(launcher))
        self.assertEqual(self.read()[1], 'Made-Up Browser')
        # By the program's own name, and for one that was replaced while it ran.
        (process / 'exe').unlink()
        os.symlink('/usr/bin/sketcher (deleted)', process / 'exe')
        self.app('sketch', 'Sketcher', 'env LANG=C /usr/bin/sketcher')
        self.assertEqual(self.read()[1], 'Sketcher')
        # By the class of its windows, or nothing: then the process's name.
        (process / 'exe').unlink()
        self.app('viewer', 'Made-Up Viewer', 'viewer-start', 'StartupWMClass=Made-Up')
        self.assertEqual(self.read()[1], 'Made-Up Viewer')
        (self.root / 'applications' / 'viewer.desktop').unlink()
        _write(self.root, 'applications/broken.desktop', b'\xff\xfe[Desktop Entry\nName=\n')
        self.assertEqual(self.read()[1], 'made-up')

    def test_looks_for_a_name_only_when_there_is_something_to_say(self):
        if system_info._in_memory(self.root):
            self.skipTest('the checkout is kept in memory')
        self.hold(1 << 20)
        with patch.object(system_info, '_AppNames', side_effect=AssertionError('read the apps')):
            size, name, rows = system_info._read_held_space(procfs=self.proc)
        self.assertGreaterEqual(size, 1 << 20)
        self.assertEqual((name, rows), ('', []))

    def test_skips_what_cannot_be_read(self):
        _write(self.proc, '77/comm', 'gone\n')
        _write(self.proc, 'not-a-process/fd/1', '')
        os.symlink(self.root / 'nowhere', self.proc / '4242' / 'fd-broken')
        (self.proc / '78' / 'fd').mkdir(parents=True)
        os.symlink(self.root / 'nowhere', self.proc / '78' / 'fd' / '5')
        self.assertEqual(system_info._read_held_space(procfs=self.root / 'missing'), (0, '', []))
        self.assertEqual(self.read()[0], 0)

    def test_says_it_only_when_it_is_worth_saying(self):
        self.assertEqual(system_info._held_summary(99_000_000, 'chrome'), '')
        self.assertEqual(system_info._held_summary(4_100_000_000, 'chrome'),
                         'Deleted files still open · 4.1 GB, freed when chrome quits')
        self.assertEqual(system_info._held_summary(4_100_000_000, ''),
                         'Deleted files still open · 4.1 GB, freed when apps quit')

    def test_about_shows_it_in_storage_and_the_copy(self):
        info = system_info.read_system_info(personal=False, root_path='/', history_bytes=0,
                                            held=system_info._held_answer({'chrome': 4_100_000_000}, 0))
        self.assertEqual(info['held_bytes'], 4_100_000_000)
        self.assertEqual(info['storage']['heldBytes'], 4_100_000_000)
        self.assertEqual(info['storage']['heldSummary'], info['heldSummary'])
        self.assertIn('Deleted Files Still Open: 4.1 GB, freed when chrome quits', info['copyText'])
        self.assertEqual(info['storage']['heldDetail'], '')
        several = system_info.read_system_info(
            personal=False, root_path='/', history_bytes=0,
            held=system_info._held_answer({'Painter': 3_000_000_000, 'Sketcher': 3_000_000_000}, 1_000_000_000))
        self.assertEqual(several['heldSummary'], 'Deleted files still open · 7.0 GB, freed when apps quit')
        self.assertEqual(several['storage']['heldDetail'],
                         'Painter · 3.0 GB\nSketcher · 3.0 GB\nHeld by more than one app · 1.0 GB')
        self.assertIn('Deleted Files Still Open: 7.0 GB, freed when apps quit\n  Painter · 3.0 GB\n', several['copyText'])
        quiet = system_info.read_system_info(personal=False, root_path='/', history_bytes=0,
                                             held=system_info._held_answer({'x': 5_000_000}, 0))
        self.assertEqual(quiet['heldSummary'], '')
        self.assertNotIn('heldBytes', quiet['storage'])
        self.assertNotIn('Deleted Files', quiet['copyText'])

    def test_a_test_reads_nothing_of_the_computer(self):
        os.environ['LUMEN_TEST_HELD_SPACE'] = ''
        self.assertEqual(system_info._read_held_space(), (0, '', []))
        os.environ['LUMEN_TEST_HELD_SPACE'] = '4100000000:chrome'
        self.assertEqual(system_info._read_held_space()[:2], (4_100_000_000, 'chrome'))
        os.environ['LUMEN_TEST_HELD_SPACE'] = 'Made-Up Painter=3000000000,Sketcher=2000000000,*=1000000000'
        total, name, rows = system_info._read_held_space()
        self.assertEqual((total, name, len(rows)), (6_000_000_000, '', 3))
        os.environ['LUMEN_TEST_HELD_SPACE'] = 'nonsense'
        self.assertEqual(system_info._read_held_space(), (0, '', []))
        del os.environ['LUMEN_TEST_HELD_SPACE']


if __name__ == '__main__':
    unittest.main()
