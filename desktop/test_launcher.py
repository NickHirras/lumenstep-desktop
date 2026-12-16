# SPDX-License-Identifier: GPL-2.0-or-later
"""Run with /usr/bin/python3 desktop/test_launcher.py. Never read the login profile."""
import os
from pathlib import Path
import runpy
import shutil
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
            for key, label in [('chrome-web', 'Gemini'), ('browser', 'Google Chrome'),
                               ('palette', 'Achromatic'), ('tools', 'Chromatic Tools')]:
                (apps / (key + '.desktop')).write_text(
                    f'[Desktop Entry]\nName={label}\nType=Application\nExec=/bin/true\nCategories=Office;\n')
            subprocess.run([sys.executable, '-B', '-c', """
from catalog import Catalog, Pins
c = Catalog()
assert c.search('') == ['palette.desktop', 'tools.desktop', 'first.desktop', 'chrome-web.desktop',
                        'browser.desktop', 'other.desktop', 'second.desktop'], c.apps
assert c.search(' Chr ') == ['tools.desktop', 'browser.desktop', 'palette.desktop', 'chrome-web.desktop']
assert c.search('CHROME', 'Office') == ['browser.desktop', 'chrome-web.desktop']
assert c.search('chrome', 'Games') == []
assert c.search('chr goo') == ['browser.desktop']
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

    @unittest.skipUnless(shutil.which('xvfb-run') and shutil.which('xauth'), 'requires Xvfb and xauth')
    def test_pin_preview(self):
        with TemporaryDirectory() as tmp:
            subprocess.run(['xvfb-run', '-a', sys.executable, '-B', '-c', """
from unittest.mock import Mock, patch
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from launcher import Gtk, PinnedApps

change = Mock()
window = Gtk.Window()
window.set_default_size(300, 80)
pins = PinnedApps(list('ABC'), change, 2)
window.add(pins)
for key in pins.keys:
    button = Gtk.Button(label=key)
    pins.add(button)
    pins.bind_pin(button, key)
window.show_all()

def order():
    return ''.join(b.key if b.get_child().get_opacity() else '_' for b in pins.get_children())

with patch.object(Gtk, 'drag_get_source_widget', return_value=button):
    for x, expected in [(50, '_AB'), (50, '_AB'), (150, 'A_B'), (250, 'AB_')]:
        pins.motion(pins, None, x, 40, 0)
        assert order() == expected, order()
    pins.drop(pins, None, 250, 40, None, 0, 0)
    assert order() == 'ABC'
    pins.motion(pins, None, 50, 40, 0)
    pins.reset()
    assert order() == 'ABC'
    change.assert_not_called()
    pins.motion(pins, None, 50, 40, 0)
    pins.drop(pins, None, 50, 40, None, 0, 0)
    change.assert_called_once_with('C', 'A')
window.destroy()
"""], cwd=HERE, env=dict(os.environ, HOME=tmp, GDK_BACKEND='x11', XDG_CONFIG_HOME=tmp,
                         DBUS_SESSION_BUS_ADDRESS='disabled:'), check=True)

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

    def test_running_windows_grouping_and_focus_cycling(self):
        sys.path.insert(0, str(HERE))
        try:
            import gi
            gi.require_version('Gtk', '3.0')
            gi.require_version('GtkLayerShell', '0.1')
            from launcher import SETTINGS, group_running_windows, pick_window_to_focus
            import switcher
        finally:
            sys.path.pop(0)

        class FakeApp:
            def __init__(self, name, exe, cmdline='', wm_class=''):
                self._name = name
                self._exe = exe
                self._cmdline = cmdline or exe
                self._wm_class = wm_class

            def get_display_name(self):
                return self._name

            def get_executable(self):
                return self._exe

            def get_commandline(self):
                return self._cmdline

            def get_string(self, key):
                return self._wm_class if key == 'StartupWMClass' else None

            def get_icon(self):
                return None

        gemini_id = 'gdfaincndogidkdcdkhapmbffkckbhhn'
        gemini_key = f'chrome-{gemini_id}-Default.desktop'
        apps = {
            'org.lumenstep.files.desktop': FakeApp('Files (LumenStep)', '/usr/lib/lumenstep/launch/files'),
            'org.lumenstep.calculator.desktop': FakeApp('Calculator (LumenStep)', '/usr/lib/lumenstep/launch/calculator'),
            gemini_key: FakeApp(
                'Gemini',
                '/opt/google/chrome/google-chrome',
                f'/opt/google/chrome/google-chrome --profile-directory=Default --app-id={gemini_id}',
                f'crx_{gemini_id}',
            ),
            'google-chrome.desktop': FakeApp(
                'Google Chrome', '/opt/google/chrome/google-chrome',
                '/opt/google/chrome/google-chrome %U', 'Google-chrome',
            ),
        }

        class FakeDesktop:
            class launcher:
                class catalog:
                    pass

        FakeDesktop.launcher.catalog.apps = apps
        resolver = switcher.AppResolver(FakeDesktop())
        pinned = ['org.lumenstep.files.desktop']

        # Open pinned Files, unpinned Calculator, Gemini PWA, Chrome, unknown app, and System Settings.
        windows = [
            {'id': 1, 'app_id': 'GWorkspace', 'instance': '', 'title': 'Files', 'minimized': False, 'focused': False},
            {'id': 2, 'app_id': 'LumenCalculator', 'instance': '', 'title': 'Calculator', 'minimized': False, 'focused': True},
            {'id': 3, 'app_id': f'chrome-{gemini_id}-Default', 'instance': '', 'title': 'Gemini', 'minimized': False, 'focused': False},
            {'id': 4, 'app_id': 'google-chrome', 'instance': '', 'title': 'New Tab', 'minimized': False, 'focused': False},
            {'id': 5, 'app_id': 'Tidewatch', 'instance': '', 'title': 'Tidewatch', 'minimized': False, 'focused': False},
            {'id': 6, 'app_id': 'LumenSettings', 'instance': '', 'title': 'System Settings', 'minimized': False, 'focused': False},
            {'id': 7, 'app_id': 'LumenCapture', 'instance': '', 'title': 'Screenshot & Recording'},
        ]
        by_key, transient, meta = group_running_windows(windows, resolver, pinned, (), skip_keys=(SETTINGS,))
        self.assertIn('org.lumenstep.files.desktop', by_key)
        self.assertIn(SETTINGS, by_key)
        self.assertEqual(transient, [
            'org.lumenstep.calculator.desktop',
            gemini_key,
            'google-chrome.desktop',
            'app:tidewatch',
        ])
        self.assertEqual(meta[gemini_key]['desktop_key'], gemini_key)
        self.assertIsNone(meta['app:tidewatch']['desktop_key'])

        # Reordering focus (MRU changes) must keep transient dock order stable.
        reordered = [windows[3], windows[2], windows[1], windows[4], windows[0]]
        _, transient2, _ = group_running_windows(reordered, resolver, pinned, transient, skip_keys=(SETTINGS,))
        self.assertEqual(transient2, transient)

        # Pinning Gemini removes it from transient while keeping its running windows tracked.
        by_key3, transient3, _ = group_running_windows(
            reordered, resolver, [*pinned, gemini_key], transient2, skip_keys=(SETTINGS,))
        self.assertIn(gemini_key, by_key3)
        self.assertNotIn(gemini_key, transient3)

        # Multi-window focus cycling picks the next window when one is focused.
        w1 = {'id': 10, 'app_id': 'LumenTerminal', 'focused': True, 'minimized': False}
        w2 = {'id': 11, 'app_id': 'LumenTerminal', 'focused': False, 'minimized': False}
        w3 = {'id': 12, 'app_id': 'LumenTerminal', 'focused': False, 'minimized': True}
        self.assertEqual(pick_window_to_focus([w1, w2, w3])['id'], 11)
        self.assertEqual(pick_window_to_focus([w3, w2])['id'], 11)
        self.assertEqual(pick_window_to_focus([w3])['id'], 12)


if __name__ == '__main__':
    unittest.main()
