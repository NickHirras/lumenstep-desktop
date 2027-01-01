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

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

HERE = Path(__file__).resolve().parent
LOGIN = HERE.parent / 'login'


class LauncherTest(unittest.TestCase):
    def test_exported_apps_appear_at_first_install_and_resolve_to_dock_pins(self):
        # GIO caches paths per process. Start before any of the export
        # directories exist, as on a first sign-in with no apps installed.
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'menus').mkdir()
            shutil.copy(HERE / 'lumenstep-applications.menu', root / 'menus')
            paths = [root / path for path in (
                'My data/flatpak/exports/share', 'var/lib/flatpak/exports/share', 'var/lib/snapd/desktop',
            )]
            subprocess.run([sys.executable, '-B', '-c', r"""
import os
from pathlib import Path
import gi
gi.require_version('GtkLayerShell', '0.1')
from catalog import Catalog, Gio, GLib
from switcher import AppResolver

shares = [Path(path) for path in os.environ['XDG_DATA_DIRS'].split(':')]
catalog = Catalog()
assert not catalog.apps, catalog.apps
loop = GLib.MainLoop()
monitor = Gio.AppInfoMonitor.get()
seen = []
def refresh(*args):
    # Re-arm as the shell's open_claims.Claims does.
    Gio.AppInfo.get_default_for_type('inode/directory', False)
    seen.append(Catalog())
    if len(seen[-1].apps) == 3:
        loop.quit()
monitor.connect('changed', refresh)
refresh()
for path, key, fields in zip(shares, ('org.example.Paper', 'org.example.Book-viewer', 'ink_ink'), (
        'X-Flatpak=org.example.Paper',
        'X-Flatpak=org.example.Book',
        'X-SnapInstanceName=ink\nX-SnapAppName=ink\nX-SnapCommonID=org.example.Ink.desktop')):
    apps = path / 'applications'
    apps.mkdir(parents=True)
    (apps / (key + '.desktop')).write_text(
        '[Desktop Entry]\nName=' + key + '\nType=Application\nExec=/bin/true\nCategories=Office;\n'
        + fields + '\nIcon=' + key + '\n')
GLib.timeout_add_seconds(4, loop.quit)
loop.run()
catalog = seen[-1]
assert len(catalog.apps) == 3, catalog.apps
resolver = AppResolver()
for ident, name in [('org.example.Paper', 'org.example.Paper'), ('org.example.Book', 'org.example.Book-viewer'),
                    ('ink', 'ink_ink'), ('org.example.Ink', 'ink_ink')]:
    key, info = resolver.match_catalog_entry(ident, catalog.apps, allow_fallback=True)
    assert key == name + '.desktop', (key, name)
    assert info.get_icon().get_names()[0] == name
    assert catalog.search(name, 'Office') == [key]
assert resolver.match_catalog_entry('ink', catalog.apps, allow_fallback=False) == (None, None)
catalog.apps['ink_2_ink.desktop'] = catalog.apps['ink_ink.desktop']
assert resolver.match_catalog_entry('ink', catalog.apps, allow_fallback=True) == (None, None)
"""], cwd=HERE, env=dict(os.environ, HOME=tmp, XDG_MENU_PREFIX='lumenstep-', XDG_CURRENT_DESKTOP='LumenStep',
                         XDG_CONFIG_HOME=tmp, XDG_CONFIG_DIRS=tmp + '/etc', XDG_DATA_HOME=str(root / 'My data'),
                         XDG_DATA_DIRS=os.pathsep.join(map(str, paths))), check=True, timeout=10)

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
p.change('other.desktop', 'first.desktop')  # Not pinned yet: goes before the target.
assert Pins([]).order == ['second.desktop', 'other.desktop', 'first.desktop']
p.change('other.desktop')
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

    def test_desktop_settings_routes(self):
        with TemporaryDirectory() as tmp:
            dest = Path(tmp) / 'show-settings'
            for installed in (False, True):
                env = {'LUMEN_OUT': tmp, 'PATH': os.defpath}
                if installed:
                    env.update(LUMEN_INSTALLED='1', LUMEN_RUN=tmp)
                    dest = Path(tmp) / 'out' / 'show-settings'
                    dest.parent.mkdir()
                for page in ('desktop', 'appearance', 'wallpaper', 'region', 'clock', 'displays', ''):
                    args = ['sh', LOGIN / 'show-apps', '--settings']
                    subprocess.run(args + ([page] if page else []), env=env, check=True)
                    self.assertEqual(dest.read_text().strip(), page)
                self.assertNotEqual(subprocess.run(args + ['unknown'], env=env).returncode, 0)
                self.assertEqual(dest.read_text().strip(), '')

    def test_default_pins(self):
        from launcher import default_pins
        package = lambda title: 'installer' if title == 'Install LumenStep' else title.split()[0].lower()
        dock = ['Files', 'Calendar', 'Store']
        ids = ['org.lumenstep.files.desktop', 'org.lumenstep.calendar.desktop', 'org.lumenstep.store.desktop']
        self.assertEqual(default_pins(dock, package), ids)
        # The browser that opens web links sits beside Files, once.
        self.assertEqual(default_pins(dock, package, 'firefox-esr.desktop'),
                         [ids[0], 'firefox-esr.desktop', *ids[1:]])
        self.assertEqual(default_pins(dock, package, ids[2]), ids)
        self.assertEqual(default_pins(['Store'], package, 'chromium.desktop'),
                         ['org.lumenstep.store.desktop', 'chromium.desktop'])
        # On the USB drive the installer leads, under its package's desktop ID.
        self.assertEqual(default_pins([*dock, 'Install LumenStep'], package, 'firefox-esr.desktop'),
                         ['org.lumenstep.installer.desktop', ids[0], 'firefox-esr.desktop', *ids[1:]])

    def test_notes_in_offline_office_menu(self):
        from catalog import Catalog
        key = 'org.lumenstep.notes.desktop'
        self.assertIn('Notes', (HERE / 'applications').read_text().splitlines())
        catalog = Catalog({key: ('Notes', 'LumenNotes')})
        self.assertEqual(catalog.search('notes', 'Office'), [key])

    def test_package_entries(self):
        sys.path.insert(0, str(LOGIN))
        try:
            entries = runpy.run_path(str(LOGIN / 'app-entries.py'))
        finally:
            sys.path.pop(0)
        packages = {line.split()[0].lower() for line in (HERE / 'applications').read_text().splitlines()}
        packages.remove('listen')
        packages.add('music')  # stable package and desktop ID
        packages.remove('watch')
        packages.add('tv')  # stable package and desktop ID
        packages.update('calendar contacts mail files store controls interface-builder projectcenter'.split())
        packages.add('installer')  # live session only, opened from its dock
        packages.add('virtual-machines')  # separate install, no desktop dependency
        packages.add('restore')  # its own package, for systems that keep saved copies
        packages.add('welcome')  # installed sessions only: it changes the real account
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
                if package == 'music':
                    self.assertIn('Name=Listen\n', entry.read_text())
                    self.assertEqual(os.readlink(root / 'usr/bin/lumen-listen'), os.readlink(root / 'usr/bin/lumen-music'))
                if package == 'tv':
                    self.assertIn('Name=Watch\n', entry.read_text())
                    self.assertEqual(os.readlink(root / 'usr/bin/lumen-watch'), os.readlink(root / 'usr/bin/lumen-tv'))
                if package == 'installer':
                    self.assertIn('Name=Install LumenStep\n', entry.read_text())
                if package == 'notes':
                    self.assertIn('Name=Notes\n', entry.read_text())
                    self.assertIn('StartupWMClass=LumenNotes\n', entry.read_text())
                    self.assertIn('Categories=Office;\n', entry.read_text())
                    for size in (16, 24):
                        art = root / 'usr/share/icons/hicolor' / f'{size}x{size}/apps' / (name + '.svg')
                        self.assertEqual(ET.parse(art).getroot().get('width'), str(size))
                if package == 'virtual-machines':
                    self.assertIn('Name=Virtual Machines\n', entry.read_text())
                    self.assertIn('application/x-cd-image;', entry.read_text())
                    self.assertIn('StartupWMClass=LumenVirtualMachines\n', entry.read_text())
                if package == 'restore':
                    self.assertIn('Name=Restore LumenStep\n', entry.read_text())
                if package == 'interface-builder':
                    self.assertIn('Name=Interface Builder\n', entry.read_text())
                    self.assertEqual(os.readlink(root / 'usr/bin/lumen-gorm'), os.readlink(root / 'usr/bin/lumen-interface-builder'))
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
            # A file or folder goes to the shared opener, which also answers
            # when no app opens it. An address never does.
            opener = root / 'lumen-open'
            opener.write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" >> "{root}/opened.txt"\n')
            opener.chmod(0o755)
            document = root / 'Budget for March.docx'
            document.write_bytes(b'sample')
            with_opener = dict(env, LUMEN_OPEN=str(opener))
            subprocess.run([str(wrapper), str(document)], env=with_opener, check=True)
            subprocess.run([str(wrapper), '--', document.as_uri()], env=with_opener, check=True)
            subprocess.run([str(wrapper), 'lumentest://oauth/callback?code=later'], env=with_opener, check=True)
            self.assertEqual((root / 'opened.txt').read_text().splitlines(),
                             ['--', str(document), '--', document.as_uri()])
            version = subprocess.run(
                [str(wrapper), '--version'], env=env, check=True, capture_output=True, text=True)
            self.assertIn('xdg-open', version.stdout)
            headless = dict(env, WAYLAND_DISPLAY='', DISPLAY='', BROWSER='echo')
            fallback = subprocess.run(
                [str(wrapper), 'https://example.invalid'], env=headless,
                check=True, capture_output=True, text=True)
            self.assertEqual(fallback.stdout.strip(), 'https://example.invalid')

    def test_a_failed_launch_and_a_full_disk_are_said_in_words(self):
        from types import SimpleNamespace
        from unittest.mock import Mock, patch
        import gi
        gi.require_version('GtkLayerShell', '0.1')
        import desktop_trash
        from launcher import Launcher
        full = OSError(28, 'No space left on device', '/home/someone/.config/lumenstep/dock.json')
        app = Launcher.__new__(Launcher)
        app.desktop = SimpleNamespace(settings=Mock())
        app.pins = Mock(**{'change.side_effect': full})
        app.change('org.example.Paper.desktop')
        gone = OSError(2, 'No such file or directory', '/usr/bin/paper')
        app._launch_failed(Mock(**{'get_display_name.return_value': 'Paper'}), gone)
        said = [call.args[0] for call in app.desktop.settings.error.call_args_list]
        self.assertIn('Could not change the Dock', said[0])
        self.assertIn('Paper could not open', said[1])
        with TemporaryDirectory() as tmp, patch.dict(os.environ, {'LUMEN_TRASH': f'{tmp}/Trash/files'}), \
                patch.object(desktop_trash, '_is_refused_path', return_value=''), \
                patch.object(desktop_trash.shutil, 'move', side_effect=full):
            sample = Path(tmp) / 'Letter.txt'
            sample.write_text('sample')
            moved, errors = desktop_trash.move_paths_to_trash([str(sample)])
            self.assertEqual((moved, errors), ([], ['Could not move Letter.txt to Trash: No space left on device']))
        for text in said + errors:
            self.assertNotRegex(text, r'Errno|/usr|/home')

    def test_recent_documents_respect_offline_launches(self):
        from unittest.mock import Mock, patch
        import launcher

        app = launcher.Launcher.__new__(launcher.Launcher)
        app.launch_offline = Mock(return_value=True)
        with patch.object(launcher, 'open_item_default') as open_default:
            app._open_recent('example.desktop', '/home/user/report')
            app.launch_offline.assert_called_once_with('example.desktop', args=('/home/user/report',))
            open_default.assert_not_called()

    def test_offline_policy_owns_the_launch_without_falling_back(self):
        from types import SimpleNamespace
        from unittest.mock import ANY, Mock, patch
        import gi
        gi.require_version('GtkLayerShell', '0.1')
        import launcher

        key = 'paper.desktop'
        info = Mock()
        app = launcher.Launcher.__new__(launcher.Launcher)
        app.desktop = SimpleNamespace(settings=Mock())
        app.programs = None
        app.catalog = SimpleNamespace(apps={key: info}, native={})
        app.native = {}
        native = launcher.offline_control()

        class ImmediateThread:
            def __init__(self, *, target, **_):
                self.target = target

            def start(self):
                self.target()

        with patch.object(native, 'blocked', return_value=True), patch.object(
                native, 'launch', side_effect=native.AppError(native.NOT_STARTED)) as isolated, patch.object(
                launcher.threading, 'Thread', ImmediateThread), patch.object(
                launcher.GLib, 'idle_add', side_effect=lambda call, arg: call(arg)):
            app.launch(key)
            isolated.assert_called_once_with(info, action=None, args=(), token=ANY, restore_env=None)
            self.assertTrue(isolated.call_args.kwargs['token'].startswith('lumen-'))
            app.desktop.settings.error.assert_called_once_with(native.NOT_STARTED)
            info.launch.assert_not_called()

    def test_a_folder_that_answers_late_does_not_hold_up_the_dock(self):
        sys.path.insert(0, str(HERE))
        self.addCleanup(sys.path.remove, str(HERE))
        import threading
        from unittest.mock import Mock, patch
        import gi
        gi.require_version('GtkLayerShell', '0.1')
        from gi.repository import GLib
        import launcher
        from dock_stacks import folder_accessible_label, folder_key
        with TemporaryDirectory() as tmp:
            Path(tmp, 'Letter.txt').write_text('sample')
            key, answers, scans = folder_key(tmp), threading.Event(), []

            def slow(path, **how):
                scans.append(path)
                answers.wait(10)
                return scan(path, **how)

            scan = launcher.scan_folder_stack
            app = launcher.Launcher.__new__(launcher.Launcher)
            app.desktop, app.pins, app._sync_windows, app._watch_folder = Mock(), Mock(), Mock(), Mock()
            app.pins.folder_sort.return_value = 'recent'
            app.pins.folder_paths.return_value = [tmp]
            app._folder_snapshots, app._reading_folders, app._folder_monitors = {}, {}, {}
            with patch.object(launcher, 'scan_folder_stack', slow):
                began = time.monotonic()
                app._sync_folder_monitors()
                first = app._folder_snapshot(key)
                app._read_folder(key)  # Two changes while it is being read
                app._read_folder(key)  # are one more look.
                self.assertLess(time.monotonic() - began, .5)
                self.assertTrue(first.unread)
                self.assertNotIn('empty', folder_accessible_label(first))
                answers.set()
                until = time.monotonic() + 10
                while (len(scans) < 2 or app._reading_folders) and time.monotonic() < until:
                    GLib.MainContext.default().iteration(False)
                    time.sleep(.005)
            self.assertEqual([e.name for e in app._folder_snapshot(key).entries], ['Letter.txt'])
            self.assertEqual(scans, [tmp, tmp])
            app._watch_folder.assert_called_with(tmp)

    def test_window_groups_and_named_choices(self):
        sys.path.insert(0, str(HERE))
        try:
            import gi
            gi.require_version('Gtk', '3.0')
            gi.require_version('GtkLayerShell', '0.1')
            from launcher import SETTINGS, group_running_windows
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
            'org.lumenstep.files.desktop': FakeApp('Files', '/usr/lib/lumenstep/launch/files'),
            'org.lumenstep.calculator.desktop': FakeApp('Calculator', '/usr/lib/lumenstep/launch/calculator'),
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
            {'id': 7, 'app_id': 'LumenCapture', 'instance': '', 'title': 'Screenshots & Recording'},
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

        # The compositor feed is in focus order. Stable IDs define creation
        # order, even with two minimized duplicates and a focused child.
        from launcher import Launcher, WindowNames
        import dock_place
        from unittest.mock import Mock
        group = 'org.lumenstep.files.desktop'
        drafts = [dict(id=i, title='Revised proof', app_id='GWorkspace', minimized=i != 10)
                  for i in (12, 11, 10)]
        drafts.append(dict(id=13, parent_id=10, title='Save', app_id='GWorkspace', focused=True))
        grouped, _, _ = group_running_windows(drafts, resolver, pinned)
        names = WindowNames()
        names.update(grouped)
        self.assertEqual([w['id'] for w in grouped[group]], [10, 11, 12])
        self.assertTrue(grouped[group][0]['focused'])
        self.assertTrue(grouped[group][0]['dialog'])
        app = Launcher.__new__(Launcher)
        app.desktop = Mock()
        app._windows_by_key = grouped
        app.native = {group: 'Files'}
        from native_launcher import NativeLauncher
        app.desktop.launcher = app
        launcher = NativeLauncher(Mock(desktop=app.desktop))
        launcher.menu = Mock()
        click = dict(kind='activate', key=group, output='screen')
        launcher.dispatch(click)
        launcher.menu.assert_called_once_with(group, click, False)
        app.desktop.switcher.focus_view.assert_not_called()
        rows = app.app_windows('Files')
        self.assertEqual(len(rows), 3)
        self.assertIn('✓', rows[0][1])
        self.assertIn('3  (Minimized)', rows[2][1])
        rows[2][2]()
        app.desktop.switcher.focus_view.assert_called_once_with(12)
        self.assertEqual(app.app_windows('Unrelated'), [])
        # Closing ordinal 1 and changing MRU never renumbers 2 and 3.
        app._windows_by_key, _, _ = group_running_windows(drafts[1::-1], resolver, pinned)
        names.update(app._windows_by_key)
        self.assertEqual(rows[2][:2], app.window_items(group)[1][:2])
        # Smooth scaling down to touch-friendly floor (44/32) before scrolling activates.
        full = dock_place.fit(1600, 40, 8, True, fixed_slots=3, place='bottom')
        self.assertEqual((full.icon_size, full.pitch, full.overflows), (40, 56, False))
        scaled = dock_place.fit(580, 40, 8, True, fixed_slots=3, place='bottom')
        self.assertFalse(scaled.overflows)
        self.assertGreaterEqual(scaled.pitch, dock_place.SLOT_MIN)
        self.assertLess(scaled.pitch, 56)
        self.assertGreaterEqual(scaled.icon_size, dock_place.ICON_MIN)
        self.assertLess(scaled.icon_size, 40)
        scrolled = dock_place.fit(480, 40, 8, True, fixed_slots=3, place='bottom')
        self.assertEqual((scrolled.icon_size, scrolled.pitch, scrolled.overflows),
                         (dock_place.ICON_MIN, dock_place.SLOT_MIN, True))
        side_scaled = dock_place.fit(864, 40, 14, True, fixed_slots=3, place='left')
        self.assertFalse(side_scaled.overflows)
        self.assertEqual(side_scaled.pitch, 49)
        side_over = dock_place.fit(364, 40, 8, True, fixed_slots=3, place='left')
        self.assertTrue(side_over.overflows)
        self.assertEqual((side_over.icon_size, side_over.pitch), (dock_place.ICON_MIN, dock_place.SLOT_MIN))

    @unittest.skipUnless(shutil.which('xvfb-run') and shutil.which('xauth'), 'requires Xvfb and xauth')
    def test_folder_stacks_actions_and_recent_files(self):
        with TemporaryDirectory() as tmp:
            subprocess.run([sys.executable, '-B', '-c', f"""
import json, os, time
from pathlib import Path
from gi.repository import Gio, GLib
from catalog import Pins
from dock_stacks import (
    RecentFilesStore,
    folder_accessible_label,
    folder_key,
    normalize_folder_path,
    parse_desktop_actions,
    sanitize_exec,
    scan_folder_stack,
    transfer_files_to_folder,
)

root = Path({tmp!r})
cfg = root / 'config' / 'lumenstep'
cfg.mkdir(parents=True)
dl = root / 'Downloads'
dl.mkdir()
docs = root / 'Documents'
docs.mkdir()

# 1. Backward-compatible dock.json migration (legacy list with folder:// URI).
dock_file = cfg / 'dock.json'
dock_file.write_text(json.dumps([
    'org.lumenstep.textedit.desktop',
    'folder://' + str(dl),
    'org.lumenstep.files.desktop',
]))
pins = Pins(['default.desktop'])
assert pins.order == ['org.lumenstep.editor.desktop', 'org.lumenstep.files.desktop'], pins.order
assert pins.folder_paths() == [str(dl)], pins.folder_paths()
assert pins.folder_sort(str(dl)) == 'recent'
assert pins.set_folder_sort(str(dl), 'name') is True
saved = json.loads(dock_file.read_text())
assert saved['apps'] == pins.order and saved['folders'] == [{{'path': str(dl), 'sort': 'name'}}], saved

# Pinning a folder on a fresh profile preserves defaults when apps key is absent.
dock_file.write_text(json.dumps({{'folders': [{{'path': str(dl), 'sort': 'recent'}}]}}))
pins2 = Pins(['default.desktop'])
assert pins2.order == ['default.desktop'] and pins2.folder_paths() == [str(dl)]
assert pins2.unpin_folder(str(dl)) is True
assert pins2.folder_paths() == []

# 2. Folder stack scanning excludes dotfiles and formats AT-SPI labels.
now = time.time()
for idx, (name, age) in enumerate([('Alpha.txt', 300), ('Field Notes.md', 60), ('Report.pdf', 120), ('Shot.png', 10)]):
    p = dl / name
    p.write_text(f'body-{{idx}}')
    os.utime(p, (now - age, now - age))
(dl / '.secret').write_text('hidden')
snap_recent = scan_folder_stack(str(dl), sort_mode='recent', now=now)
assert snap_recent.total_count == 4
assert [e.name for e in snap_recent.entries] == ['Shot.png', 'Field Notes.md', 'Report.pdf', 'Alpha.txt']
assert folder_accessible_label(snap_recent) == 'Downloads folder stack, 4 items'
snap_name = scan_folder_stack(str(dl), sort_mode='name', now=now)
assert [e.name for e in snap_name.entries] == ['Alpha.txt', 'Field Notes.md', 'Report.pdf', 'Shot.png']

# 3. Safe Keep Both collision drop never overwrites originals.
src_dup = docs / 'Field Notes.md'
src_dup.write_text('new incoming copy')
orig = (dl / 'Field Notes.md').read_text()
created, errors = transfer_files_to_folder([str(src_dup)], str(dl), move=False)
assert not errors and len(created) == 1
assert Path(created[0]).name == 'Field Notes (2).md'
assert (dl / 'Field Notes.md').read_text() == orig
assert Path(created[0]).read_text() == 'new incoming copy'
# Dropping a directory into itself is rejected cleanly.
bad_created, bad_errors = transfer_files_to_folder([str(dl)], str(dl), move=False)
assert not bad_created and bad_errors

# 4. Freedesktop [Desktop Action ...] parsing & field-code sanitization.
assert sanitize_exec('my-app --open %F %i %% %c', app_name='Demo', icon='demo-icon') == [
    'my-app', '--open', '--icon', 'demo-icon', '%', 'Demo'
]
desktop_file = root / 'demo.desktop'
desktop_file.write_text('''[Desktop Entry]
Type=Application
Name=Demo Editor
Exec=/bin/true %U
Actions=new-window;private;kde-only;hidden;

[Desktop Action new-window]
Name=New Window
Exec=/bin/true --new %F

[Desktop Action private]
Name=New Private Window
Exec=/bin/true --private %u

[Desktop Action kde-only]
Name=KDE Only
OnlyShowIn=KDE;
Exec=/bin/true --kde

[Desktop Action hidden]
Name=Hidden Action
Hidden=true
Exec=/bin/true --hidden
''')
app_info = Gio.DesktopAppInfo.new_from_filename(str(desktop_file))
actions = parse_desktop_actions(app_info, desktop_env='LumenStep')
assert [a.id for a in actions] == ['new-window', 'private'], actions
assert list(actions[0].argv) == ['/bin/true', '--new']

# 5. recently-used.xbel parsing, safety filters, 5-item cap, and Clear Recent.
from datetime import datetime, timezone
now = time.time()
valid_files = []
for i in range(6):
    fp = docs / f'Doc{{i}}.txt'
    fp.write_text(f'doc {{i}}')
    valid_files.append(fp)
hidden_fp = docs / '.dotfile.txt'
hidden_fp.write_text('secret')
private_fp = docs / 'Private.txt'
private_fp.write_text('private')
missing_fp = docs / 'Missing.txt'
tmp_fp = Path('/tmp/lumen-should-skip-recent.txt')
tmp_fp.write_text('temp')
try:
    xbel = root / 'recently-used.xbel'
    bms = []
    for i, fp in enumerate(valid_files):
        ts = datetime.fromtimestamp(now - 120 + i, timezone.utc).isoformat().replace('+00:00', 'Z')
        bms.append(
            f'<bookmark href="{{GLib.filename_to_uri(str(fp), None)}}" added="{{ts}}" modified="{{ts}}" visited="{{ts}}">'
            '<info><metadata owner="http://freedesktop.org">'
            '<mime:mime-type type="text/plain"/>'
            '<bookmark:applications><bookmark:application name="Demo Editor" exec="demo %f" modified="' + ts + '" count="1"/></bookmark:applications>'
            '</metadata></info></bookmark>'
        )
    for fp, extra in [(hidden_fp, ''), (missing_fp, ''), (tmp_fp, ''), (private_fp, '<bookmark:private/>')]:
        ts = datetime.fromtimestamp(now - 60, timezone.utc).isoformat().replace('+00:00', 'Z')
        bms.append(
            f'<bookmark href="{{GLib.filename_to_uri(str(fp), None)}}" added="{{ts}}" modified="{{ts}}" visited="{{ts}}">'
            f'<info><metadata owner="http://freedesktop.org">{{extra}}'
            '<mime:mime-type type="text/plain"/>'
            '<bookmark:applications><bookmark:application name="Demo Editor" exec="demo %f" modified="' + ts + '" count="1"/></bookmark:applications>'
            '</metadata></info></bookmark>'
        )
    xbel.write_text(
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<xbel version="1.0" xmlns:bookmark="http://www.freedesktop.org/standards/desktop-bookmarks" '
        'xmlns:mime="http://www.freedesktop.org/standards/shared-mime-info">' + ''.join(bms) + '</xbel>'
    )
    store = RecentFilesStore(xbel)
    recent = store.recent_for_app('demo.desktop', app_info)
    assert [r.name for r in recent] == [f'Doc{{i}}.txt' for i in range(5, 0, -1)], recent
    assert store.clear_for_app('demo.desktop', app_info) is True
    assert store.recent_for_app('demo.desktop', app_info) == []
finally:
    tmp_fp.unlink(missing_ok=True)
"""], cwd=HERE, env=dict(os.environ, HOME=tmp, XDG_CONFIG_HOME=tmp + '/config',
                         XDG_DATA_HOME=tmp + '/data', XDG_CURRENT_DESKTOP='LumenStep',
                         DBUS_SESSION_BUS_ADDRESS='disabled:'), check=True)

    def test_tile_pairs_dock_json_persistence(self):
        with TemporaryDirectory() as tmp:
            subprocess.run([sys.executable, '-B', '-c', f"""
import json
from pathlib import Path
from catalog import Pins

cfg = Path({tmp!r}) / 'lumenstep'
cfg.mkdir(parents=True)
dock_file = cfg / 'dock.json'

# 1. Fresh legacy list -> zero pairs, exact backward-compatible serialization.
dock_file.write_text(json.dumps(['org.lumenstep.editor.desktop', 'org.lumenstep.terminal.desktop']))
pins = Pins(['default.desktop'])
assert pins.pairs == []
assert pins.order == ['org.lumenstep.editor.desktop', 'org.lumenstep.terminal.desktop']

# 2. Pin pair with custom 60/40 cut -> persists cleanly under "pairs" alongside "apps".
p1 = pins.pin_pair(
    'Editor + Terminal', 0, [3600000, 4000000, 3000000],
    [{{'app': 'org.lumenstep.textedit.desktop', 'cell': 0}},
     {{'app': 'org.lumenstep.terminal.desktop', 'cell': 1}}],
)
assert p1 is not None and p1['members'][0]['app'] == 'org.lumenstep.editor.desktop'
data = json.loads(dock_file.read_text())
assert data['apps'] == ['org.lumenstep.editor.desktop', 'org.lumenstep.terminal.desktop']
assert len(data['pairs']) == 1 and data['pairs'][0]['cuts'] == [3600000, 4000000, 3000000]

# 3. Re-pinning same apps/cells updates ratio in place without duplicating.
p1_upd = pins.pin_pair(
    'Editor + Terminal', 0, [4200000, 4000000, 3000000],
    [{{'app': 'org.lumenstep.editor.desktop', 'cell': 0}},
     {{'app': 'org.lumenstep.terminal.desktop', 'cell': 1}}],
)
assert p1_upd['id'] == p1['id'] and len(pins.pairs) == 1
assert pins.get_pair(p1['id'])['cuts'][0] == 4200000

# 4. Pin second pair, rename, reorder, reload, and ignore malformed entries.
p2 = pins.pin_pair(
    'Files + Mail', 0, [3000000, 4000000, 3000000],
    [{{'app': 'org.lumenstep.files.desktop', 'cell': 0}},
     {{'app': 'org.lumenstep.mail.desktop', 'cell': 1}}],
)
assert pins.rename_pair(p1['id'], 'Coding Split') is True
assert pins.reorder_pair(p2['id'], p1['id']) is True
reloaded = Pins(['default.desktop'])
assert [p['id'] for p in reloaded.pairs] == [p2['id'], p1['id']]
assert reloaded.get_pair(p1['id'])['name'] == 'Coding Split'

# 5. Removing last pair returns cleanly to legacy list when explicit apps and no folders.
assert pins.unpin_pair(p1['id']) is True
assert pins.unpin_pair(p2['id']) is True
assert json.loads(dock_file.read_text()) == ['org.lumenstep.editor.desktop', 'org.lumenstep.terminal.desktop']

# 6. Pairs-only dock.json keeps default apps and filters malformed entries.
dock_file.write_text(json.dumps({{
    'pairs': [
        data['pairs'][0],
        {{'id': 'bad-layout', 'layout': 8, 'members': [{{'app': 'a', 'cell': 0}}, {{'app': 'b', 'cell': 1}}]}},
        {{'id': 'dup-cell', 'layout': 0, 'members': [{{'app': 'a', 'cell': 0}}, {{'app': 'b', 'cell': 0}}]}},
    ]
}}))
pins_def = Pins(['default.desktop'])
assert pins_def.order == ['default.desktop']
assert len(pins_def.pairs) == 1 and pins_def.pairs[0]['id'] == p1['id']
pins_non_persist = Pins((k for k in ['a.desktop', 'b.desktop']), persistent=False)
assert pins_non_persist.order == ['a.desktop', 'b.desktop']
"""], cwd=HERE, env=dict(os.environ, HOME=tmp, XDG_CONFIG_HOME=tmp,
                         DBUS_SESSION_BUS_ADDRESS='disabled:'), check=True)


if __name__ == '__main__':
    unittest.main()
