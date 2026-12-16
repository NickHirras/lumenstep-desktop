# SPDX-License-Identifier: GPL-2.0-or-later
"""Run with /usr/bin/python3 desktop/test_launcher.py. Never read the login profile."""
import os
from pathlib import Path
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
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
p.path.write_text('["first.desktop", "org.lumenstep.textedit.desktop", "org.lumenstep.editor.desktop"]')
assert Pins([]).order == ["first.desktop", "org.lumenstep.editor.desktop"]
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
                   ('SimpleAgenda', 'SystemPreferences', 'Cynthiune', 'ViewPDF', 'Zipper', 'Gorm', 'Other')}
        entries['org.lumenstep.calendar.desktop'] = app('lumen-calendar')
        entries['SystemPreferences.desktop'] = app('SystemPreferences', '/custom/')
        self.assertEqual(native_entries(entries), {'Gorm.desktop': 'Gorm'})
        self.assertEqual(set(entries), {'org.lumenstep.calendar.desktop', 'Other.desktop',
                                        'Gorm.desktop', 'SystemPreferences.desktop'})

    def test_package_entries(self):
        sys.path.insert(0, str(LOGIN))
        try:
            entries = runpy.run_path(str(LOGIN / 'app-entries.py'))
        finally:
            sys.path.pop(0)
        packages = {line.split()[0].lower() for line in (HERE / 'applications').read_text().splitlines()}
        packages.update('calendar contacts mail files store controls gorm projectcenter'.split())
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

    def test_xdg_open_wrapper(self):
        wrapper = LOGIN / 'xdg-open'
        self.assertTrue(os.access(wrapper, os.X_OK))
        subprocess.run(['sh', '-n', wrapper], check=True)
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            app_dir = root / 'My App (Nightly)'
            app_dir.mkdir()
            received = root / 'received.txt'
            handler = app_dir / 'handler'
            handler.write_text(f'#!/bin/sh\nprintf "%s\\n" "$1" >> "{received}"\n')
            handler.chmod(0o755)
            apps = root / 'data/applications'
            apps.mkdir(parents=True)
            (apps / 'com.example.TestApp.desktop').write_text(
                '[Desktop Entry]\nType=Application\nName=Test App (Nightly)\n'
                f'Exec="{handler}" %U\nNoDisplay=true\n'
                'MimeType=x-scheme-handler/lumentest;\n')
            config = root / 'config'
            config.mkdir()
            (config / 'mimeapps.list').write_text(
                '[Default Applications]\n'
                'x-scheme-handler/lumentest=com.example.TestApp.desktop\n')
            env = dict(os.environ, XDG_CURRENT_DESKTOP='LumenStep',
                       WAYLAND_DISPLAY='wayland-test', DISPLAY='',
                       XDG_CONFIG_HOME=str(config), XDG_CONFIG_DIRS=str(root / 'etc'),
                       XDG_DATA_HOME=str(root / 'data'), XDG_DATA_DIRS=str(root / 'share'),
                       BROWSER='false')
            expected = [
                'lumentest://oauth/callback?code=abc123',
                'lumentest://oauth/callback?code=dash',
            ]
            for args in [[expected[0]], ['--', expected[1]]]:
                subprocess.run([str(wrapper), *args], env=env, check=True)
            deadline = time.monotonic() + 2.0
            lines = []
            while time.monotonic() < deadline:
                if received.exists():
                    lines = received.read_text().splitlines()
                    if len(lines) >= len(expected):
                        break
                time.sleep(0.02)
            self.assertEqual(lines, expected)
            version = subprocess.run(
                [str(wrapper), '--version'], env=env, check=True, capture_output=True, text=True)
            self.assertIn('xdg-open', version.stdout)
            headless = dict(env, WAYLAND_DISPLAY='', DISPLAY='', BROWSER='echo')
            fallback = subprocess.run(
                [str(wrapper), 'https://example.invalid'], env=headless,
                check=True, capture_output=True, text=True)
            self.assertEqual(fallback.stdout.strip(), 'https://example.invalid')


if __name__ == '__main__':
    unittest.main()
