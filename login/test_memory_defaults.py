# SPDX-License-Identifier: GPL-2.0-or-later
"""Check LumenStep's zram and systemd-oomd packaging defaults."""
import configparser
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parent.parent


class MemoryDefaultsTest(unittest.TestCase):
    def test_zram_dropin(self):
        cfg = configparser.ConfigParser()
        cfg.read(ROOT / 'login/systemd/60-lumenstep-zram.conf')
        self.assertIn('zram0', cfg)
        self.assertEqual(cfg['zram0']['zram-size'], 'min(ram, 8192)')
        self.assertEqual(cfg['zram0']['compression-algorithm'], 'zstd')
        self.assertEqual(cfg['zram0']['swap-priority'], '100')

    def test_sysctl_dropin(self):
        lines = [
            line.strip()
            for line in (ROOT / 'login/systemd/60-lumenstep-memory.conf').read_text().splitlines()
            if line.strip() and not line.lstrip().startswith('#')
        ]
        self.assertEqual(lines, ['vm.page-cluster = 0'])

    def test_oom_slice_dropin(self):
        cfg = configparser.ConfigParser()
        cfg.read(ROOT / 'login/systemd/60-lumenstep-oom.conf')
        self.assertIn('Slice', cfg)
        self.assertEqual(cfg['Slice']['ManagedOOMPreference'], 'avoid')

    def test_session_memory_protection_dropins(self):
        user_cfg = configparser.ConfigParser()
        user_cfg.read(ROOT / 'login/systemd/60-lumenstep-user-slice-memory.conf')
        self.assertEqual(user_cfg['Slice']['MemoryLow'], '192M')

        sess_cfg = configparser.ConfigParser()
        sess_cfg.read(ROOT / 'login/systemd/60-lumenstep-session-memory.conf')
        self.assertEqual(sess_cfg['Scope']['MemoryLow'], '192M')
        self.assertEqual(sess_cfg['Scope']['ManagedOOMPreference'], 'omit')

    def test_recommends_and_iso_in_sync(self):
        recommends = (ROOT / 'login/recommends').read_text()
        self.assertIn('desktop=systemd-oomd | earlyoom', recommends)
        self.assertIn('desktop=systemd-zram-generator | zram-config', recommends)

        live = (ROOT / 'iso/Containerfile.live').read_text()
        self.assertIn('systemd-oomd', live)
        self.assertIn('systemd-zram-generator', live)

    def test_package_installs_dropins(self):
        package = (ROOT / 'login/package').read_text()
        for target in (
            '/usr/lib/systemd/zram-generator.conf.d/60-lumenstep.conf',
            '/usr/lib/sysctl.d/60-lumenstep-memory.conf',
            '/usr/lib/systemd/user/session.slice.d/60-lumenstep-oom.conf',
            '/usr/lib/systemd/system/user.slice.d/60-lumenstep-memory.conf',
            '/usr/lib/systemd/system/user-.slice.d/60-lumenstep-memory.conf',
            '/usr/lib/systemd/system/session-.scope.d/60-lumenstep-memory.conf',
        ):
            self.assertIn(target, package)


if __name__ == '__main__':
    unittest.main()
