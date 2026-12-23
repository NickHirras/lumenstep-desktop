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

    @unittest.skipUnless(shutil.which('xvfb-run') and shutil.which('xauth'), 'requires Xvfb and xauth')
    def test_pin_motion(self):
        with TemporaryDirectory() as tmp:
            subprocess.run(['xvfb-run', '-a', sys.executable, '-B', '-c', """
from unittest.mock import Mock, patch
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from launcher import Gtk, PinnedApps
import cairo
import time

window = Gtk.OffscreenWindow()
window.set_default_size(300, 80)
pins = PinnedApps(list('ABC'), Mock(return_value=None), 0)
window.add(pins)
for key in pins.keys:
    button = Gtk.Button()
    child = Gtk.DrawingArea()
    child.set_size_request(26, 26)
    child.set_halign(Gtk.Align.CENTER)
    if key == 'A':
        def paint(_, ctx):
            ctx.set_source_rgb(1, 0, 1)
            ctx.paint()
        child.connect('draw', paint)
    button.add(child)
    pins.add(button)
    pins.bind_pin(button, key)
window.show_all()

def frame():
    while Gtk.events_pending():
        Gtk.main_iteration()
    pb = window.get_pixbuf()
    data = pb.get_pixels()
    line = 40 * pb.get_rowstride()
    xs = [x for x in range(300)
          if data[line+x*4:line+x*4+3] == bytes((255, 0, 255))]
    assert xs, 'moving icon disappeared'
    return (min(xs) + max(xs)) / 2

def follow():
    t = time.monotonic()
    positions = []
    while time.monotonic() - t < .4:
        positions.append(frame())
        time.sleep(.006)
    return positions

origin = frame()
with patch.object(Gtk, 'drag_get_source_widget', return_value=button):
    pins.motion(pins, None, 50, 40, 0)
    forward = follow()
    assert len(set(forward)) >= 4 and abs(forward[-1]-origin-100) < 2, forward
    assert not pins.ticking
    pins.reset()
    reverse = follow()
    assert len(set(reverse)) >= 4 and reverse[-1] == origin, reverse
    pins.motion(pins, None, 50, 40, 0)
    time.sleep(.05)
    frame()
    x, speed = pins.drift['A']
    pins.motion(pins, None, 250, 40, 0)
    assert pins.drift['A'] == (1+x, speed)
    pins.reset()
    follow()
    pins.get_settings().set_property('gtk-enable-animations', False)
    pins.motion(pins, None, 50, 40, 0)
    assert not pins.ticking
    pins.drop(pins, None, 50, 40, None, 0, 0)
    assert pins.keys == list('CAB')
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

    def test_desktop_settings_routes(self):
        with TemporaryDirectory() as tmp:
            dest = Path(tmp) / 'show-settings'
            for installed in (False, True):
                env = {'LUMEN_OUT': tmp, 'PATH': os.defpath}
                if installed:
                    env.update(LUMEN_INSTALLED='1', LUMEN_RUN=tmp)
                    dest = Path(tmp) / 'out' / 'show-settings'
                    dest.parent.mkdir()
                for page in ('desktop', 'appearance', 'displays', ''):
                    args = ['sh', LOGIN / 'show-apps', '--settings']
                    subprocess.run(args + ([page] if page else []), env=env, check=True)
                    self.assertEqual(dest.read_text().strip(), page)
                self.assertNotEqual(subprocess.run(args + ['unknown'], env=env).returncode, 0)
                self.assertEqual(dest.read_text().strip(), '')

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
                    self.assertIn('Name=Listen (LumenStep)', entry.read_text())
                    self.assertEqual(os.readlink(root / 'usr/bin/lumen-listen'), os.readlink(root / 'usr/bin/lumen-music'))
                if package == 'tv':
                    self.assertIn('Name=Watch (LumenStep)', entry.read_text())
                    self.assertEqual(os.readlink(root / 'usr/bin/lumen-watch'), os.readlink(root / 'usr/bin/lumen-tv'))
                if package == 'interface-builder':
                    self.assertIn('Name=Interface Builder (LumenStep)', entry.read_text())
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
            version = subprocess.run(
                [str(wrapper), '--version'], env=env, check=True, capture_output=True, text=True)
            self.assertIn('xdg-open', version.stdout)
            headless = dict(env, WAYLAND_DISPLAY='', DISPLAY='', BROWSER='echo')
            fallback = subprocess.run(
                [str(wrapper), 'https://example.invalid'], env=headless,
                check=True, capture_output=True, text=True)
            self.assertEqual(fallback.stdout.strip(), 'https://example.invalid')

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

        # The compositor feed is in focus order. Stable IDs define creation
        # order, even with two minimized duplicates and a focused child.
        from launcher import Launcher, WindowNames, dock_layout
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
        app.popup = Mock()
        app.activate_app(group, 'screen')
        app.popup.assert_called_once_with('screen', group, context=False)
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
        # Overflow never consumes the fixed end slots.
        pins = list(range(7))
        self.assertEqual(dock_layout(1600, 40, pins, [7]), (pins, [7], []))
        self.assertEqual(dock_layout(480, 40, pins, [7]), (pins[:4], [], [4, 5, 6, 7]))
        self.assertEqual(dock_layout(320, 52, pins, []), (pins[:1], [], pins[1:]))

    @unittest.skipUnless(shutil.which('xvfb-run') and shutil.which('xauth'), 'requires Xvfb and xauth')
    def test_dock_icon_vertical_centering(self):
        with TemporaryDirectory() as tmp:
            subprocess.run(['xvfb-run', '-a', sys.executable, '-B', '-c', """
from types import SimpleNamespace
import cairo
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
gi.require_version('GdkPixbuf', '2.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gtk, Gdk, GdkPixbuf
import appearance
import launcher
import shell

screen = Gdk.Screen.get_default()
for priority, data in (
    (800, shell._STYLE_DATA),
    (810, launcher.STYLE),
    (820, appearance.build_shell_css(appearance.compute_palette('dark', '1766D8', False), 'Inter', 14).encode()),
):
    provider = Gtk.CssProvider()
    provider.load_from_data(data)
    Gtk.StyleContext.add_provider_for_screen(screen, provider, priority)

for size in (32, 40, 52):
    win = Gtk.OffscreenWindow()
    outer = Gtk.Box()
    outer.set_margin_top(16)
    outer.set_margin_bottom(16)
    outer.set_margin_start(16)
    outer.set_margin_end(16)
    win.add(outer)

    dock = Gtk.Box(spacing=2)
    dock.set_name('dock')
    outer.add(dock)

    # 1. Gtk.Image dock icon (launcher.py add() path) with bright magenta square.
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
    c = cairo.Context(surf)
    c.set_source_rgb(1.0, 0.0, 1.0)
    c.paint()
    pb_icon = Gdk.pixbuf_get_from_surface(surf, 0, 0, size, size)

    img_btn = Gtk.Button()
    img = Gtk.Image.new_from_pixbuf(pb_icon)
    img.set_size_request(size, size + 16)
    img.set_valign(Gtk.Align.FILL)
    img.connect_after('draw', lambda w, ctx: launcher.draw_status(
        ctx, w.get_allocated_width(), w.get_allocated_height(), 1, False, (255,255,255), (0,0,0)))
    img_btn.add(img)
    dock.pack_start(img_btn, False, False, 0)

    # 2. Separator between pinned and transient apps.
    sep = Gtk.Box()
    sep.get_style_context().add_class('dock-sep')
    sep.set_valign(Gtk.Align.CENTER)
    sep.set_size_request(1, max(12, size - 6))
    dock.pack_start(sep, False, False, 0)

    # 3. Fallback DrawingArea icon (launcher.py draw_icon path).
    fb_surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
    fc = cairo.Context(fb_surf)
    fc.set_source_rgb(0.0, 1.0, 0.0)
    fc.paint()
    fake_launcher = SimpleNamespace(art=lambda *_: fb_surf, status=lambda *_: (0, False),
        desktop=SimpleNamespace(settings=SimpleNamespace(appearance=SimpleNamespace(effective_palette=lambda:
            dict(fg_primary=(255,255,255), accent_outline=(0,0,0))))))
    fb_btn = Gtk.Button()
    fb_area = Gtk.DrawingArea()
    fb_area.set_size_request(size, size + 16)
    fb_area.connect('draw', lambda a, ctx, fl=fake_launcher, s=size: launcher.Launcher.draw_icon(fl, a, ctx, 'app:test', s))
    fb_btn.add(fb_area)
    dock.pack_start(fb_btn, False, False, 0)

    win.show_all()
    while Gtk.events_pending():
        Gtk.main_iteration()

    pb = win.get_pixbuf()
    rs, nc = pb.get_rowstride(), pb.get_n_channels()
    data = pb.get_pixels()
    dock_a = dock.get_allocation()
    img_a = img.get_allocation()
    fb_a = fb_area.get_allocation()
    sep_a = sep.get_allocation()

    def col_span(x, pred):
        ys = []
        for y in range(dock_a.y, dock_a.y + dock_a.height):
            i = y * rs + x * nc
            if pred(data[i], data[i + 1], data[i + 2]):
                ys.append(y)
        return min(ys), max(ys)

    # Check magenta Gtk.Image icon vertical centering inside dock.
    img_cx = img_a.x + img_a.width // 2
    img_top, img_bot = col_span(img_cx, lambda r, g, b: r > 220 and b > 220 and g < 40)
    top_gap = img_top - dock_a.y
    bot_gap = (dock_a.y + dock_a.height - 1) - img_bot
    assert img_bot - img_top + 1 == size, (size, img_top, img_bot)
    assert abs(top_gap - bot_gap) <= 1, f'size={size}: top_gap={top_gap} != bot_gap={bot_gap}'

    # Check green fallback DrawingArea icon matches Gtk.Image vertical bounds exactly.
    fb_cx = fb_a.x + fb_a.width // 2
    fb_top, fb_bot = col_span(fb_cx, lambda r, g, b: g > 220 and r < 40 and b < 40)
    assert (fb_top, fb_bot) == (img_top, img_bot), (size, (fb_top, fb_bot), (img_top, img_bot))

    # Check running line lies strictly below icon and strictly above dock bottom border.
    line_ys = [
        y for y in range(img_bot + 1, dock_a.y + dock_a.height - 1)
        if tuple(data[y * rs + img_cx * nc : y * rs + img_cx * nc + 4]) == (255, 255, 255, 255)
    ]
    assert line_ys, f'size={size}: running line not found below icon'
    assert min(line_ys) >= img_bot + 3, f'size={size}: line overlaps icon ({min(line_ys)} vs {img_bot})'
    assert max(line_ys) <= dock_a.y + dock_a.height - 5, f'size={size}: line too close to border'

    # Check separator is vertically centered inside dock.
    sep_top_gap = sep_a.y - dock_a.y
    sep_bot_gap = (dock_a.y + dock_a.height) - (sep_a.y + sep_a.height)
    assert abs(sep_top_gap - sep_bot_gap) <= 1, (size, sep_top_gap, sep_bot_gap)

    win.destroy()
"""], cwd=HERE, env=dict(os.environ, HOME=tmp, GDK_BACKEND='x11', XDG_CONFIG_HOME=tmp,
                         DBUS_SESSION_BUS_ADDRESS='disabled:'), check=True)

    @unittest.skipUnless(shutil.which('xvfb-run') and shutil.which('xauth'), 'requires Xvfb and xauth')
    def test_launcher_grid_row_height(self):
        with TemporaryDirectory() as tmp:
            subprocess.run(['xvfb-run', '-a', sys.executable, '-B', '-c', f"""
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch
import cairo
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gtk, Gdk
import appearance
import launcher
import shell

screen = Gdk.Screen.get_default()
for priority, data in (
    (800, shell._STYLE_DATA),
    (820, appearance.build_shell_css(appearance.compute_palette('light', '1766D8', False), 'Inter', 14).encode()),
):
    provider = Gtk.CssProvider()
    provider.load_from_data(data)
    Gtk.StyleContext.add_provider_for_screen(screen, provider, priority)

native = {{}}
programs = {{}}
for i in range(25):
    prefix = 'Wave' if i < 5 else 'Beta' if i < 15 else 'Zeta'
    name = f'{{prefix}}{{i:02d}}'
    native[f'org.lumenstep.app{{i:02d}}.desktop'] = name
    programs[name] = (name, None)

desktop = SimpleNamespace(
    global_menu=SimpleNamespace(window_items=None),
    switcher=SimpleNamespace(add_windows_listener=Mock(), resolver=Mock()),
    layers=None,
    views={{}},
)
surface_icon = cairo.ImageSurface(cairo.FORMAT_ARGB32, 44, 44)

with patch.object(launcher.Layer, 'set_keyboard_mode'), patch.object(launcher.Layer, 'set_monitor'):
    app = launcher.Launcher(
        desktop,
        lambda *_: Gtk.OffscreenWindow(),
        Path({tmp!r}),
        [],
        native,
        programs,
    )
    app.art = lambda *_: surface_icon
    monitor = SimpleNamespace(get_geometry=lambda: SimpleNamespace(width=1280, height=800))
    app.toggle(target=monitor)

    def pump(child=None):
        import time
        deadline = time.monotonic() + 1.0
        while time.monotonic() < deadline:
            while Gtk.events_pending():
                Gtk.main_iteration()
            app.window.get_pixbuf()
            if child is None or child.get_allocation().y >= 0:
                return
            time.sleep(0.01)

    # Fewer than 4 rows (1 item, 1 full row of 5, 2 rows of 10) must keep 96px tiles at the top.
    for query, expected_count in (('Wave00', 1), ('Wave', 5), ('Beta', 10), ('', 26)):
        app.search.set_text(query)
        children = app.rows.get_children()
        assert len(children) == expected_count, (query, len(children), expected_count)
        pump(children[0])
        assert app.scroll.get_allocation().height == 396, app.scroll.get_allocation().height
        first = children[0].get_allocation()
        assert first.y == 0, (query, first.y)
        assert first.height == 96, (query, first.height)
        assert app.selected() is children[0]

    # Overflowing results still scroll when selecting a tile below the 4-row viewport.
    app.select(25)
    pump()
    assert app.scroll.get_vadjustment().get_value() > 0
    app.select(0)
    pump()
    assert app.scroll.get_vadjustment().get_value() == 0
    app.window.destroy()
"""], cwd=HERE, env=dict(os.environ, HOME=tmp, GDK_BACKEND='x11', XDG_CONFIG_HOME=tmp,
                         DBUS_SESSION_BUS_ADDRESS='disabled:'), check=True)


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
