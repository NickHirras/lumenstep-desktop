# SPDX-License-Identifier: GPL-2.0-or-later
"""Run with /usr/bin/python3 desktop/test_launcher.py. Never read the login profile."""
import os
from pathlib import Path
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
LOGIN = HERE.parent / 'login'


class LauncherTest(unittest.TestCase):
    def test_menu_and_pins(self):
        # GIO caches XDG locations, so isolate the entire process.
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            menus = root / 'menus'
            menus.mkdir()
            (menus / 'lumenstep-applications.menu').write_bytes(
                (HERE / 'lumenstep-applications.menu').read_bytes())
            apps = root / 'applications'
            apps.mkdir()
            for name, extra in [('first', 'Categories=Office;'), ('second', 'Categories=Game;'),
                                ('private', 'OnlyShowIn=KDE;'), ('hidden', 'Hidden=true'),
                                ('missing', 'TryExec=/does/not/exist'), ('quiet', 'NoDisplay=true'),
                                ('other', '')]:
                (apps / (name + '.desktop')).write_text(
                    f'[Desktop Entry]\nName={name}\nType=Application\nExec=/bin/true\n'
                    f'Keywords=Blue;Green;\n{extra}\n')
            subprocess.run([sys.executable, '-B', '-c', """
from catalog import Catalog, Pins
c = Catalog()
assert sorted(c.apps) == ['first.desktop', 'other.desktop', 'second.desktop'], c.apps
assert c.search('BLue fir', 'Office') == ['first.desktop']
assert c.search('', 'Games') == ['second.desktop']
assert c.search('', 'Other') == ['other.desktop']
p = Pins(['first.desktop'])
p.change('second.desktop')
p.change('second.desktop', 'first.desktop')
assert Pins([]).order == ['second.desktop', 'first.desktop']
p.change('second.desktop')
p.change('first.desktop')
assert Pins(['first.desktop']).order == []
p.path.write_text('invalid')
assert Pins(['first.desktop']).order == ['first.desktop']
"""], cwd=HERE, env=dict(os.environ, XDG_MENU_PREFIX='lumenstep-', XDG_CURRENT_DESKTOP='LumenStep',
                         XDG_CONFIG_HOME=tmp, XDG_CONFIG_DIRS=tmp + '/etc',
                         XDG_DATA_HOME=tmp, XDG_DATA_DIRS=tmp + '/share'), check=True)

    def test_stock_launchers(self):
        from unittest.mock import Mock
        from catalog import native_entries
        def app(name, root='/usr/share/applications/'):
            return Mock(get_filename=lambda: root+name+'.desktop', get_executable=lambda: name)
        entries = {name+'.desktop': app(name) for name in
                   ('TextEdit', 'SystemPreferences', 'Cynthiune', 'ViewPDF', 'Zipper', 'Gorm', 'Other')}
        entries['org.lumenstep.textedit.desktop'] = app('lumen-textedit')
        entries['SystemPreferences.desktop'] = app('SystemPreferences', '/custom/')
        self.assertEqual(native_entries(entries), {'Gorm.desktop': 'Gorm'})
        self.assertEqual(set(entries), {'org.lumenstep.textedit.desktop', 'Other.desktop',
                                        'Gorm.desktop', 'SystemPreferences.desktop'})

    def test_package_entries(self):
        sys.path.insert(0, str(LOGIN))
        try:
            entries = runpy.run_path(str(LOGIN / 'app-entries.py'))
        finally:
            sys.path.pop(0)
        packages = {line.split()[0].lower() for line in (HERE / 'applications').read_text().splitlines()}
        packages.update('calendar contacts mail files store textedit controls gorm projectcenter'.split())
        self.assertEqual(packages, set(entries['APPS']))
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            for package in packages:
                entries['install'](package, root)
                script = root / 'usr/lib/lumenstep/launch' / package
                self.assertTrue(os.access(script, os.X_OK))
                self.assertEqual(os.readlink(root/'usr/bin'/('lumen-'+package)),
                                 '/usr/lib/lumenstep/launch/'+package)
                subprocess.run(['sh', '-n', script], check=True)
                name = 'org.lumenstep.' + package
                entry = root / 'usr/share/applications' / (name + '.desktop')
                self.assertIn('Icon=' + name + '\n', entry.read_text())
                self.assertNotIn('OnlyShowIn', entry.read_text())
                ET.parse(root / 'usr/share/icons/hicolor/scalable/apps' / (name + '.svg'))
                subprocess.run(['desktop-file-validate', entry], check=True)


if __name__ == '__main__':
    unittest.main()
