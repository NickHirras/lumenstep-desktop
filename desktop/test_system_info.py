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

import computer_name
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

    def reveal(self, *replies):
        """Reveal the serial number with sudo's replies made up, and polkit's way standing by."""
        gio = MagicMock()
        gio.Gio.bus_get_sync.return_value.call_sync.return_value.unpack.return_value = ('FROM-POLKIT',)
        with patch.object(computer_name.subprocess, 'run', side_effect=replies) as run, \
                patch.dict(sys.modules, {'gi': MagicMock(repository=gio), 'gi.repository': gio}):
            try:
                serial = system_info.reveal_hardware_serial()
            except ValueError:
                serial = None
        for call in run.call_args_list:
            self.assertEqual(call.args[0][:3], ['/usr/bin/sudo', '-k', '-n'])
        return serial, gio.Gio.bus_get_sync.called

    def test_serial_asks_polkit_only_when_sudo_needs_a_password(self):
        def said(text):
            return subprocess.CompletedProcess([], 0, stdout=text)
        refused = subprocess.CalledProcessError(1, 'sudo')
        self.assertEqual(self.reveal(said(''), said('{"type":"s","data":["FRAN1234"]}')), ('FRAN1234', False))
        # Firmware without a serial number is an answer: a password would not change it.
        self.assertEqual(self.reveal(said(''), said('{"type":"s","data":["Default string"]}')), (None, False))
        for replies in ((refused,), (said(''), refused), (FileNotFoundError(),), (said(''), said('nonsense')),
                        (subprocess.TimeoutExpired('sudo', 15),)):
            self.assertEqual(self.reveal(*replies), ('FROM-POLKIT', True))


if __name__ == '__main__':
    unittest.main()
