# SPDX-License-Identifier: GPL-2.0-or-later
"""Query a private udev database. Never trigger devices or use the system database."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


KEYBOARD = 'AT Translated Set 2 keyboard'
PHYS = 'isa0060/serio0/input0'
DMI = 'dmi:bvncoreboot:bvrtest:bd01/01/2026:svnGoogle:pnTaeko:pvrrev9:rvnGoogle:rnTaeko:rvrrev9:'


class LockKeyTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.hwdb = ['systemd-hwdb', '--root', str(root)]
        folder = root / 'usr/lib/udev/hwdb.d'
        folder.mkdir(parents=True)
        shutil.copy(Path(__file__).parent / 'systemd/60-lumenstep-taeko.hwdb', folder)
        subprocess.run([*self.hwdb, '--strict', '--usr', 'update'], check=True)

    def lookup(self, name=KEYBOARD, phys=PHYS, dmi=DMI):
        # 60-evdev.rules tries these forms in order on an AT keyboard.
        matches = [f'evdev:atkbd:{dmi}', f'evdev:name:{name}:{dmi}',
                   f'evdev:name:{name}:phys:{phys}:ev:120013:{dmi}']
        return [line for match in matches for line in subprocess.check_output(
            [*self.hwdb, 'query', match], text=True).splitlines()]

    def test_only_the_translated_padlock_changes(self):
        self.assertCountEqual(self.lookup(), ['KEYBOARD_KEY_df=screenlock', 'LUMENSTEP_PADLOCK=1'])
        # The virtual device has already received the corrected key from atkbd.
        self.assertEqual(self.lookup(name='keyd virtual keyboard', phys=''), ['LUMENSTEP_PADLOCK=1'])

    def test_no_side_button_or_external_keyboard_mapping(self):
        for name in ('Power Button', 'cros_ec_buttons', 'Intel Virtual Buttons',
                     'keyd virtual pointer', 'USB Keyboard', 'AT Raw Set 2 keyboard'):
            with self.subTest(name=name):
                self.assertEqual(self.lookup(name=name), [])
        for phys in ('', 'usb-0:1/input0', 'isa0060/serio1/input0'):
            with self.subTest(phys=phys):
                self.assertEqual(self.lookup(phys=phys), [])

    def test_require_the_identified_machine(self):
        for field in ('svnGoogle', 'pnTaeko', 'rnTaeko'):
            with self.subTest(field=field):
                other = DMI.replace(field, field + 'Other')
                self.assertEqual(self.lookup(dmi=other), [])
                self.assertEqual(self.lookup(name='keyd virtual keyboard', dmi=other), [])
        self.assertEqual(self.lookup(dmi=''), [])


if __name__ == '__main__':
    unittest.main()
