# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the Mac development version with small real Debian packages."""
from pathlib import Path
import subprocess
import tempfile
import unittest

from mac.dev_packages import rebuild


class MacPackages(unittest.TestCase):
    def test_version_and_pins(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tree = root / 'tree'
            control = tree / 'DEBIAN/control'
            control.parent.mkdir(parents=True)
            base = '26.04.1-3'
            version = base + '+local.20270101.010203.gabcdef123456'
            control.write_text(f"""Package: lumenstep-session
Version: {base}
Architecture: all
Maintainer: Test <test@example.org>
Depends: lumenstep-shell (= {base}), other (= {base}), lumenstep-theme (= {base})
Recommends: lumenstep-inference
Description: Test session
""")
            marker = Path('usr/lib/lumenstep/version')
            (tree / marker).parent.mkdir(parents=True)
            (tree / marker).write_text(base + '\n')
            deb = root / f'lumenstep-session_{base}_all.deb'
            subprocess.run(['dpkg-deb', '--build', tree, deb], check=True)
            output = root / 'packages'
            output.mkdir()
            rebuild(deb, output, base, version)
            built, = output.glob('*.deb')
            fields = subprocess.check_output(['dpkg-deb', '-f', built], text=True)
            self.assertIn(f'Version: {version}\n', fields)
            self.assertIn(f'lumenstep-shell (= {version}), other (= {base}), '
                          f'lumenstep-theme (= {version})', fields)
            self.assertIn('Recommends: lumenstep-inference\n', fields)
            subprocess.run(['dpkg-deb', '-x', built, root / 'installed'], check=True)
            self.assertEqual((root / 'installed' / marker).read_text(), version + '\n')
            for older, newer in [(base, version), (version, '26.04.1-4')]:
                subprocess.run(['dpkg', '--compare-versions', older, 'lt', newer], check=True)
            with self.assertRaises(ValueError):
                rebuild(deb, output, '26.04.1-4', version)
