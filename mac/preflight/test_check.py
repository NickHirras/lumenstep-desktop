# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the macOS check without ever enumerating the test machine's disks."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
PROGRAM = (HERE / 'check').read_text()
MOCK = '''#!/usr/bin/env python3
import json, os, plistlib, sys
command = os.path.basename(sys.argv[0])
arguments = sys.argv[1:]
if command == 'plutil':
    assert arguments == ['-extract', arguments[1], 'raw', '-expect', arguments[4], '-o', '-', '-']
    value = plistlib.loads(sys.stdin.buffer.read())
    try:
        for key in arguments[1].split('.'):
            value = value[int(key)] if isinstance(value, list) else value[key]
    except (IndexError, KeyError):
        sys.exit(1)
    if type(value) is not dict(bool=bool, integer=int, array=list, string=str)[arguments[4]]:
        sys.exit(1)
    print(len(value) if isinstance(value, list) else str(value).lower() if isinstance(value, bool) else value)
else:
    name = ' '.join([command, *arguments])
    fixture = json.loads(os.environ['FIXTURE'])
    if name not in fixture:
        open(os.environ['UNEXPECTED'], 'w').write(name)
        sys.exit(1)
    value = fixture[name]
    if isinstance(value, dict):
        sys.stdout.buffer.write(plistlib.dumps(value))
    else:
        print(value)
'''


class Check(unittest.TestCase):
    def setUp(self):
        self.disk = dict(Internal=False, WholeDisk=True, BusProtocol='USB', MediaName='PNY RP60 PSSD',
                         DeviceIdentifier='disk8', TotalSize=2048408248320, VolumeName='PRIVATE')
        self.drives = [dict(DeviceIdentifier='disk8', Partitions=[dict(Content='EFI'), dict(Content='Apple_APFS', VolumeName='PRIVATE')])]
        self.fixture = {'uname -s': 'Darwin', 'sysctl -n hw.model': 'MacBookPro18,1',
                        'sw_vers -productVersion': '26.2',
                        'diskutil info -plist /System/Volumes/Data': {'Internal': True},
                        'df -kP /System/Volumes/Data': 'header\nPRIVATE 999999999 100 100000000 1% /',
                        'diskutil list -plist external physical': {'AllDisksAndPartitions': self.drives},
                        'diskutil info -plist disk8': self.disk}

    def check(self, code, message):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for tool in ('diskutil', 'plutil', 'uname', 'sysctl', 'sw_vers', 'df'):
                path = root / tool
                path.write_text(MOCK)
                path.chmod(0o755)
            # No fallback to real disk tools even if a mock is missing.
            (root / 'awk').symlink_to('/usr/bin/awk')
            (root / 'python3').symlink_to(sys.executable)
            unexpected = root / 'unexpected'
            source = PROGRAM.replace('PATH=/usr/bin:/bin:/usr/sbin:/sbin', 'PATH="$MOCK_PATH"')
            self.assertNotEqual(source, PROGRAM)
            result = subprocess.run(['/bin/bash'], input=source, text=True, capture_output=True,
                                    env={'MOCK_PATH': folder, 'FIXTURE': json.dumps(self.fixture),
                                         'UNEXPECTED': str(unexpected)})
            if unexpected.exists():
                self.fail(unexpected.read_text())
            self.assertEqual(result.returncode, code, result.stdout + result.stderr)
            self.assertNotIn('PRIVATE', result.stdout + result.stderr)
            self.assertNotIn('disk8', result.stdout)
            self.assertIn(message, result.stdout)
            return result.stdout

    def test_inventory(self):
        result = self.check(0, 'Existing partitions found (2)')
        self.assertIn('102 GB', result)
        self.assertIn('2 TB over USB', result)

    def test_unknown_layout(self):
        del self.drives[0]['Partitions']
        self.check(0, 'may still contain data')

    def test_ambiguous(self):
        self.drives *= 2
        self.check(1, 'Leave only')
        self.drives.clear()
        self.check(1, 'Connect the external')

    def test_identity(self):
        for key, value in [('WholeDisk', False), ('Internal', True), ('DeviceIdentifier', 'disk0'),
                           ('MediaName', 'PRIVATE'), ('TotalSize', 1000000000000), ('TotalSize', 2100000000000),
                           ('BusProtocol', 'PCI-Express'), ('Internal', 'false')]:
            with self.subTest(key=key):
                original = self.disk[key]
                self.disk[key] = value
                self.check(1, 'Check stopped')
                self.disk[key] = original

    def test_wrong_mac(self):
        self.fixture['sysctl -n hw.model'] = 'MacBookPro18,3'
        self.check(1, '16-inch')

    def test_external_macOS(self):
        self.fixture['diskutil info -plist /System/Volumes/Data']['Internal'] = False
        self.check(1, 'internal macOS')


if __name__ == '__main__':
    unittest.main()
