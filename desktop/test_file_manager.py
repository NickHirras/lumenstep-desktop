# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for org.freedesktop.FileManager1, lumenstep-mimeapps.list, Default Apps, and lumen-open-dispatch."""
import os
import runpy
import shutil
import subprocess
import sys
import tempfile
import time
import types
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

HERE = Path(__file__).resolve().parent
LOGIN = HERE.parent / 'login'
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
import testenv
testenv.isolate()

from gi.repository import Gio, GLib
import file_manager as fm
import preferences as prefs_mod


class FileManagerBridgeTests(unittest.TestCase):
    def test_normalize_file_uris(self):
        uris = fm.normalize_file_uris([
            '/home/nick/Videos/LumenStep-Promo',
            'file:///home/nick/My%20Docs/Notes.md',
            'file://localhost/tmp/sample',
            'file://remote.host/tmp/rejected',
            'https://lumenstep.org',
            'relative/path',
            '',
            None,
            '/home/nick/Videos/LumenStep-Promo',
        ])
        self.assertEqual(uris, [
            'file:///home/nick/Videos/LumenStep-Promo',
            'file:///home/nick/My%20Docs/Notes.md',
            'file:///tmp/sample',
        ])

    def test_cli_args_for_file_manager(self):
        u = ['file:///tmp/a']
        self.assertEqual(fm.cli_args_for_file_manager(u, None), ['file:///tmp/a'])
        self.assertEqual(fm.cli_args_for_file_manager(u, 'select'), ['--select', 'file:///tmp/a'])
        self.assertEqual(fm.cli_args_for_file_manager(u, 'properties'), ['--properties', 'file:///tmp/a'])

    def _make_desktop_stub(self, live_windows=()):
        desktop = types.SimpleNamespace()
        desktop.apps = {}
        desktop.leaving = types.SimpleNamespace(dialog_window=None)
        desktop.open = MagicMock()
        desktop.focus_window = MagicMock()
        desktop._running_windows = lambda ident: [
            w for w in desktop.switcher.live_windows
            if (w.get('app_id') or '').casefold() == ident.casefold()
        ]
        resolver = types.SimpleNamespace(
            resolve_desktop_entry=lambda app_id, _inst: (
                ('org.lumenstep.files.desktop', None) if app_id == 'GWorkspace' else (None, None)
            )
        )
        desktop.switcher = types.SimpleNamespace(
            live_windows=list(live_windows),
            resolver=resolver,
        )
        desktop.launcher = types.SimpleNamespace(
            native={'org.lumenstep.files.desktop': 'Files'}
        )
        return desktop

    def test_cold_dispatch_opens_files_with_args(self):
        desktop = self._make_desktop_stub()
        bridge = fm.FileManagerBridge.__new__(fm.FileManagerBridge)
        bridge.desktop = desktop
        bridge.programs = {'Files': ('GWorkspace', ['bash', 'files/start'])}
        bridge.bus = None
        bridge.dispatch_files(['/tmp/Folder'], action=None, startup_id='tok-123')
        desktop.open.assert_called_once_with(
            'Files', args=['file:///tmp/Folder'], startup_id='tok-123'
        )

    def test_cold_reveal_passes_select_flag(self):
        desktop = self._make_desktop_stub()
        bridge = fm.FileManagerBridge.__new__(fm.FileManagerBridge)
        bridge.desktop = desktop
        bridge.programs = {'Files': ('GWorkspace', ['bash', 'files/start'])}
        bridge.bus = None
        self.assertTrue(bridge.reveal_path('/tmp/capture.png'))
        desktop.open.assert_called_once_with(
            'Files', args=['--select', 'file:///tmp/capture.png'], startup_id=''
        )

    def test_focus_app_prefers_pid_and_respects_session_modal(self):
        win_bg = {'id': 7, 'pid': 500, 'app_id': 'GWorkspace', 'minimized': True, 'focused': False}
        desktop = self._make_desktop_stub([win_bg])
        bridge = fm.FileManagerBridge.__new__(fm.FileManagerBridge)
        bridge.desktop = desktop
        bridge.programs = {'Files': ('GWorkspace', ['bash', 'files/start'])}
        self.assertTrue(bridge.focus_app('org.lumenstep.files', 500, retries=0))
        desktop.focus_window.assert_called_once_with(win_bg)

        desktop.focus_window.reset_mock()
        desktop.leaving.dialog_window = object()
        self.assertFalse(bridge.focus_app('org.lumenstep.files', 500, retries=0))
        desktop.focus_window.assert_not_called()


class MimeDefaultsAndPreferencesTests(unittest.TestCase):
    def test_lumenstep_mimeapps_resolves_defaults_only_under_lumenstep(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sys.path.insert(0, str(LOGIN))
            try:
                entries = runpy.run_path(str(LOGIN / 'app-entries.py'))
            finally:
                sys.path.pop(0)
            for pkg in ('files', 'editor', 'preview', 'music', 'tv', 'fonts', 'mail', 'calendar', 'contacts', 'store', 'reader'):
                entries['install'](pkg, root)
            apps_dir = root / 'usr/share/applications'
            # GIO checks TryExec. Resolve it in this disposable installation, even
            # on a machine that has never had LumenStep installed.
            for path in apps_dir.glob('org.lumenstep.*.desktop'):
                path.write_text(path.read_text().replace('/usr/lib/lumenstep/', f'{root}/usr/lib/lumenstep/'))
            shutil.copy(LOGIN / 'lumenstep-mimeapps.list', apps_dir / 'lumenstep-mimeapps.list')
            # Add competing stock entries to ensure lumenstep-mimeapps.list wins in LumenStep
            # and does NOT hijack non-LumenStep desktops.
            (apps_dir / 'Zipper.desktop').write_text(
                '[Desktop Entry]\nType=Application\nName=Zipper\nExec=/bin/true %f\nMimeType=inode/directory;\n'
            )
            (apps_dir / 'brave-browser.desktop').write_text(
                '[Desktop Entry]\nType=Application\nName=Brave\nExec=/bin/true %u\n'
                'MimeType=x-scheme-handler/http;x-scheme-handler/https;text/html;application/xhtml+xml;\n'
            )
            (apps_dir / 'firefox-esr.desktop').write_text(
                '[Desktop Entry]\nType=Application\nName=Firefox ESR\nExec=/bin/true %u\n'
                'MimeType=x-scheme-handler/http;x-scheme-handler/https;text/html;application/xhtml+xml;\n'
            )
            subprocess.run(['update-desktop-database', str(apps_dir)], check=False)

            probe = (
                'import gi\n'
                'from gi.repository import Gio\n'
                'checks = {\n'
                '  "inode/directory": "org.lumenstep.files.desktop",\n'
                '  "text/plain": "org.lumenstep.editor.desktop",\n'
                '  "application/pdf": "org.lumenstep.preview.desktop",\n'
                '  "audio/mpeg": "org.lumenstep.music.desktop",\n'
                '  "audio/flac": "org.lumenstep.music.desktop",\n'
                '  "audio/vnd.wave": "org.lumenstep.music.desktop",\n'
                '  "video/mp4": "org.lumenstep.tv.desktop",\n'
                '  "video/x-matroska": "org.lumenstep.tv.desktop",\n'
                '  "video/webm": "org.lumenstep.tv.desktop",\n'
                '  "video/quicktime": "org.lumenstep.tv.desktop",\n'
                '  "video/mp2t": "org.lumenstep.tv.desktop",\n'
                '  "x-scheme-handler/http": "brave-browser.desktop",\n'
                '  "x-scheme-handler/https": "brave-browser.desktop",\n'
                '  "text/html": "brave-browser.desktop",\n'
                '  "application/xhtml+xml": "brave-browser.desktop",\n'
                '  "x-scheme-handler/mailto": "org.lumenstep.mail.desktop",\n'
                '  "text/calendar": "org.lumenstep.calendar.desktop",\n'
                '  "text/vcard": "org.lumenstep.contacts.desktop",\n'
                '  "application/vnd.debian.binary-package": "org.lumenstep.store.desktop",\n'
                '  "application/vnd.flatpak": "org.lumenstep.store.desktop",\n'
                '  "application/vnd.flatpak.ref": "org.lumenstep.store.desktop",\n'
                '  "application/vnd.flatpak.repo": "org.lumenstep.store.desktop",\n'
                '  "text/x-opml": "org.lumenstep.reader.desktop",\n'
                '  "application/zip": "org.lumenstep.files.desktop",\n'
                '  "application/gzip": "org.lumenstep.files.desktop",\n'
                '  "application/x-7z-compressed": "org.lumenstep.files.desktop",\n'
                '}\n'
                'for mime, expected in checks.items():\n'
                '  app = Gio.AppInfo.get_default_for_type(mime, False)\n'
                '  assert app is not None and app.get_id() == expected, (mime, app and app.get_id(), expected)\n'
            )
            env = dict(
                os.environ,
                XDG_CURRENT_DESKTOP='LumenStep',
                XDG_CONFIG_HOME=str(root / 'empty-cfg'),
                XDG_CONFIG_DIRS=str(root / 'empty-etc'),
                XDG_DATA_HOME=str(root / 'empty-data'),
                XDG_DATA_DIRS=str(root / 'usr/share'),
            )
            subprocess.run([sys.executable, '-c', probe], env=env, check=True)

    def test_web_links_go_to_a_browser_that_ubuntu_installed_as_a_snap(self):
        """The dock's pin, Default Apps and xdg-open all ask GIO who opens a web link.

        Ubuntu's Firefox and Chromium are snaps. Their entries carry the snap's name twice and sit in
        snapd's own folder, which a session has on its XDG_DATA_DIRS."""
        if not shutil.which('gio'):
            self.skipTest('needs gio')
        entry = ('[Desktop Entry]\nType=Application\nName={name}\nExec={run} %u\n'
                 'MimeType=x-scheme-handler/http;x-scheme-handler/https;text/html;application/xhtml+xml;\n')
        probe = ('from gi.repository import Gio\n'
                 'print(Gio.AppInfo.get_default_for_uri_scheme("https").get_id(),'
                 ' Gio.AppInfo.get_default_for_type("text/html", False).get_id())\n')
        snap, ubuntu = 'var/lib/snapd/desktop/applications', 'usr/share/applications'
        for present, expected in (
            ({snap: ['firefox_firefox']}, 'firefox_firefox'),
            ({snap: ['firefox_firefox'], ubuntu: ['org.gnome.Epiphany']}, 'firefox_firefox'),
            ({snap: ['firefox_firefox', 'chromium_chromium']}, 'chromium_chromium'),
            ({snap: ['chromium_chromium'], ubuntu: ['google-chrome']}, 'google-chrome'),
            # GNOME Web, which the ISO installs, before a browser nobody here has heard of.
            ({ubuntu: ['org.gnome.Epiphany', 'another-browser']}, 'org.gnome.Epiphany'),
        ):
            with self.subTest(present=present), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                opened = root / 'opened'
                run = root / 'run'
                run.write_text(f'#!/bin/sh\nprintf "%s\\n" "$0 $1" >{opened}\n')
                run.chmod(0o755)
                (root / ubuntu).mkdir(parents=True)
                shutil.copy(LOGIN / 'lumenstep-mimeapps.list', root / ubuntu / 'lumenstep-mimeapps.list')
                for folder, names in present.items():
                    (root / folder).mkdir(parents=True, exist_ok=True)
                    for name in names:
                        # Each entry starts a program of its own name, so the one that ran can be told.
                        (root / name).symlink_to(run)
                        (root / folder / f'{name}.desktop').write_text(entry.format(name=name, run=root / name))
                    # What update-desktop-database writes when a package or a snap is installed.
                    (root / folder / 'mimeinfo.cache').write_text('[MIME Cache]\n' + ''.join(
                        f'{kind}={";".join(f"{name}.desktop" for name in sorted(names))};\n'
                        for kind in ('x-scheme-handler/http', 'x-scheme-handler/https', 'text/html')))
                env = dict(
                    os.environ,
                    XDG_CURRENT_DESKTOP='LumenStep',
                    XDG_CONFIG_HOME=str(root / 'empty-cfg'),
                    XDG_CONFIG_DIRS=str(root / 'empty-etc'),
                    XDG_DATA_HOME=str(root / 'empty-data'),
                    XDG_DATA_DIRS=f'{root}/usr/share:{root}/var/lib/snapd/desktop',
                    HOME=str(root),
                    WAYLAND_DISPLAY='none',
                    LUMEN_OPEN=str(root / 'no-opener'),
                )
                chosen = subprocess.run([sys.executable, '-c', probe], env=env, check=True, capture_output=True, text=True)
                self.assertEqual(chosen.stdout.split(), [f'{expected}.desktop'] * 2)
                subprocess.run(['sh', str(LOGIN / 'xdg-open'), 'https://example.org/sample'], env=env, check=True)
                for _ in range(100):
                    if opened.exists() and opened.read_text().endswith('\n'):
                        break
                    time.sleep(0.05)
                self.assertEqual(opened.read_text().split(), [str(root / expected), 'https://example.org/sample'])

    def test_store_early_launch_receives_one_local_package(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / 'home'
            home.mkdir()
            env = dict(os.environ, HOME=str(home), LUMEN_APP_ID='org.lumenstep.files', WAYLAND_DISPLAY='sample')
            subprocess.run([sys.executable, '-B', LOGIN / 'app-entries.py', 'store', root], check=True)
            prefix = root / 'usr/lib/lumenstep'
            target = prefix / 'work/store/start-installed'
            target.parent.mkdir(parents=True)
            target.write_text('#!/bin/sh\nprintf "%s\\n" "$LUMEN_APP_ID" "$@"\n')
            target.chmod(0o755)
            launcher = prefix / 'launch/store'
            launcher.write_text(launcher.read_text().replace('/usr/lib/lumenstep', str(prefix)))
            for ext in ('flatpak', 'flatpakref', 'flatpakrepo', 'deb'):
                name = 'An app.' + ext
                args = subprocess.check_output([launcher, name], env=env, cwd=root, text=True)
                self.assertEqual(args.splitlines(), [
                    'org.lumenstep.store', '-GSBackend', 'libgnustep-wayland', str(root / name),
                ])

    def test_media_launchers_forward_ordered_files_under_the_player_id(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / 'home'
            home.mkdir()
            env = dict(os.environ, HOME=str(home), LUMEN_APP_ID='org.lumenstep.files')
            for package, names in (
                ('music', ['one track.mp3']),
                ('music', ['two tracks.flac', 'one track.mp3']),
                ('tv', ['New Movie.mp4']),
            ):
                dest = root / f'{package}-{len(names)}'
                subprocess.run([sys.executable, '-B', str(LOGIN / 'app-entries.py'), package, str(dest)], check=True)
                prefix = dest / 'usr/lib/lumenstep'
                target = prefix / 'work' / package / 'start-installed'
                target.parent.mkdir(parents=True)
                target.write_text('#!/bin/sh\nprintf "%s\\n" "$LUMEN_APP_ID" "$@"\n')
                target.chmod(0o755)
                launcher = prefix / 'launch' / package
                launcher.write_text(launcher.read_text().replace('/usr/lib/lumenstep', str(prefix)))
                result = subprocess.check_output([str(launcher), *names], env=env, cwd=root, text=True)
                self.assertEqual(result.splitlines(), [f'org.lumenstep.{package}', *(str(root / n) for n in names)])

    def test_preferences_filters_suppressed_stock_entries_and_updates_companions(self):
        def fake_app(app_id, name, types, filename=None):
            a = MagicMock()
            a.get_id.return_value = app_id
            a.get_display_name.return_value = name
            a.get_supported_types.return_value = types
            a.get_filename.return_value = filename or f'/usr/share/applications/{app_id}'
            a.should_show.return_value = True
            a.equal.side_effect = lambda other: other is not None and other.get_id() == app_id
            return a

        files_app = fake_app('org.lumenstep.files.desktop', 'Files',
                             ('inode/directory', 'application/zip', 'application/gzip'))
        zipper_app = fake_app('Zipper.desktop', 'Zipper', ('inode/directory', 'application/zip'))
        gws_app = fake_app('GWorkspace.desktop', 'GWorkspace', ('inode/directory',))
        listen_app = fake_app('org.lumenstep.music.desktop', 'Listen', ('audio/mpeg', 'audio/flac'))
        cyn_app = fake_app('Cynthiune.desktop', 'Cynthiune', ('audio/mpeg',))

        # lumen-open's hidden entry for kinds no app opens: PDF has no app here,
        # and GIO also names the entry for a kind underneath one it claims.
        open_app = fake_app('org.lumenstep.open.desktop', 'Find an App', ('application/pdf', 'application/zip'),
                            filename='/run/user/1000/lumenstep.sample/open/applications/org.lumenstep.open.desktop')
        open_app.should_show.return_value = False

        all_apps = [files_app, zipper_app, gws_app, listen_app, cyn_app, open_app]
        with patch.object(prefs_mod.Gio.AppInfo, 'get_all', return_value=all_apps), \
             patch.object(prefs_mod.Gio.AppInfo, 'get_all_for_type', side_effect=lambda m: [
                 a for a in all_apps if m in a.get_supported_types()
             ]), \
             patch.object(prefs_mod.Gio.AppInfo, 'get_default_for_type', side_effect=lambda m, _: (
                 zipper_app if m == 'inode/directory'
                 else files_app if m == 'application/zip'
                 else listen_app if m == 'audio/mpeg'
                 else None
             )):
            p = prefs_mod.Preferences(MagicMock(), False, {})
            defaults = p.defaults()
            self.assertEqual(defaults['Folders'], {'names': ['Files'], 'index': -1})
            self.assertEqual(defaults['Archives'], {'names': ['Files'], 'index': 0})
            self.assertEqual(defaults['Audio'], {'names': ['Listen'], 'index': 0})
            self.assertNotIn('PDF', defaults)
            self.assertFalse([key for key, row in defaults.items() if 'Find an App' in row.get('names', ())])
            p.update('Archives', 0)
            arc_mimes = [c.args[0] for c in files_app.set_as_default_for_type.call_args_list]
            self.assertIn('application/zip', arc_mimes)
            self.assertIn('application/gzip', arc_mimes)
            p.update('Audio', 0)
            set_mimes = [c.args[0] for c in listen_app.set_as_default_for_type.call_args_list]
            self.assertIn('audio/mpeg', set_mimes)
            self.assertIn('audio/flac', set_mimes)

    def test_dynamic_terminal_protocols_and_xdg_terminal_exec(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cfg_home = root / 'cfg'
            data_dir = root / 'usr/share'
            apps_dir = data_dir / 'applications'
            term_cfg_dir = data_dir / 'xdg-terminal-exec'
            bin_dir = root / 'bin'
            for d in (cfg_home, apps_dir, term_cfg_dir, bin_dir):
                d.mkdir(parents=True, exist_ok=True)

            lumen_term_bin = bin_dir / 'lumen-terminal'
            alacritty_bin = bin_dir / 'alacritty'
            for b in (lumen_term_bin, alacritty_bin):
                b.write_text('#!/bin/sh\nexit 0\n')
                b.chmod(0o755)

            (apps_dir / 'org.lumenstep.terminal.desktop').write_text(
                '[Desktop Entry]\n'
                'Type=Application\n'
                'Name=Terminal\n'
                f'TryExec={lumen_term_bin}\n'
                f'Exec={lumen_term_bin}\n'
                'Categories=System;TerminalEmulator;\n'
                'X-TerminalArgExec=-e\n'
                'X-TerminalArgTitle=-T\n'
                'X-TerminalArgDir=--working-directory=\n'
            )
            (apps_dir / 'Alacritty.desktop').write_text(
                '[Desktop Entry]\n'
                'Type=Application\n'
                'Name=Alacritty\n'
                f'TryExec={alacritty_bin}\n'
                f'Exec={alacritty_bin}\n'
                'Categories=System;TerminalEmulator;\n'
            )
            shutil.copy(LOGIN / 'lumenstep-xdg-terminals.list', term_cfg_dir / 'lumenstep-xdg-terminals.list')

            env = dict(
                os.environ,
                XDG_CURRENT_DESKTOP='LumenStep',
                XDG_CONFIG_HOME=str(cfg_home),
                XDG_CONFIG_DIRS=str(root / 'etc-xdg'),
                XDG_DATA_HOME=str(root / 'data-home'),
                XDG_DATA_DIRS=str(data_dir),
                PATH=f'{bin_dir}:{os.environ.get("PATH", "/usr/bin:/bin")}',
            )

            # 1. Out of the box, xdg-terminal-exec resolves Lumen Terminal under LumenStep.
            out = subprocess.check_output(
                [sys.executable, str(LOGIN / 'xdg-terminal-exec'), '--print-cmd', '--dir=/tmp', '-T', 'btop++', 'btop'],
                env=env, text=True,
            ).strip()
            self.assertEqual(
                out,
                f'{lumen_term_bin} --working-directory=/tmp -T btop++ -e btop',
            )

            # 2. Verify dynamic Terminal, protocol handler, and MIME discovery in Preferences.
            def fake_app(app_id, name, types=(), categories='', nodisplay=False):
                a = MagicMock()
                a.get_id.return_value = app_id
                a.get_display_name.return_value = name
                a.get_supported_types.return_value = types
                a.get_categories.return_value = categories
                a.get_filename.return_value = f'/usr/share/applications/{app_id}'
                a.should_show.return_value = not nodisplay
                a.get_nodisplay.return_value = nodisplay
                a.equal.side_effect = lambda other: other is not None and other.get_id() == app_id
                return a

            lumen_t = fake_app('org.lumenstep.terminal.desktop', 'Terminal', (), 'System;TerminalEmulator;')
            alac_t = fake_app('Alacritty.desktop', 'Alacritty', (), 'System;TerminalEmulator;')
            t3_a = fake_app('com.t3tools.T3Code.desktop', 'T3 Code', ('x-scheme-handler/t3code',))
            t3_b = fake_app('t3code.desktop', 'T3 Code (Dev)', ('x-scheme-handler/t3code',))
            oauth_internal = fake_app('oauth.desktop', 'OAuth Helper', ('x-scheme-handler/goa-oauth2',), nodisplay=True)
            svg_viewer = fake_app('org.lumenstep.preview.desktop', 'Preview', ('image/svg+xml',))
            inkscape = fake_app('org.inkscape.Inkscape.desktop', 'Inkscape', ('image/svg+xml',))
            all_apps = [lumen_t, alac_t, t3_a, t3_b, oauth_internal, svg_viewer, inkscape]

            with patch.dict(os.environ, env, clear=False), \
                 patch.object(prefs_mod.Gio.AppInfo, 'get_all', return_value=all_apps), \
                 patch.object(prefs_mod.Gio.AppInfo, 'get_all_for_type', side_effect=lambda m: [
                     a for a in all_apps if m in a.get_supported_types()
                 ]), \
                 patch.object(prefs_mod.Gio.AppInfo, 'get_default_for_type', side_effect=lambda m, _: (
                     t3_a if m == 'x-scheme-handler/t3code' else svg_viewer if m == 'image/svg+xml' else None
                 )):
                p = prefs_mod.Preferences(MagicMock(), False, {})
                defs = p.defaults()
                self.assertEqual(defs['Terminal'], {'names': ['Terminal', 'Alacritty'], 'index': 0})
                # Dynamic URI protocol discovered; internal single-provider NoDisplay OAuth helper filtered out.
                proto_keys = [r['key'] for r in p.sections['protocols']]
                self.assertIn('scheme:t3code', proto_keys)
                self.assertNotIn('scheme:goa-oauth2', proto_keys)
                self.assertEqual(defs['scheme:t3code'], {'names': ['T3 Code', 'T3 Code (Dev)'], 'index': 0})
                # Dynamic file type discovered and flagged multi=True because 2 apps support image/svg+xml.
                svg_rows = [r for r in p.sections['types'] if r['key'] == 'mime:image/svg+xml']
                self.assertEqual(len(svg_rows), 1)
                self.assertTrue(svg_rows[0]['multi'])

                # Switch default terminal to Alacritty and verify xdg-terminal-exec follows it immediately.
                p.update('Terminal', 1)
                defs2 = p.defaults()
                self.assertEqual(defs2['Terminal']['index'], 1)
                self.assertTrue(p.sections['hasCustom'])

            out_alacritty = subprocess.check_output(
                [sys.executable, str(LOGIN / 'xdg-terminal-exec'), '--print-cmd', 'btop'],
                env=env, text=True,
            ).strip()
            self.assertEqual(out_alacritty, f'{alacritty_bin} -e btop')

            # Reset restores Lumen Terminal as default.
            with patch.dict(os.environ, env, clear=False):
                p.update('defaults.reset', 1)
            out_reset = subprocess.check_output(
                [sys.executable, str(LOGIN / 'xdg-terminal-exec'), '--print-cmd', 'btop'],
                env=env, text=True,
            ).strip()
            self.assertEqual(out_reset, f'{lumen_term_bin} -e btop')


class OpenDispatchBinaryTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('gcc') and shutil.which('dbus-run-session'), 'gcc and dbus-run-session required')
    def test_lumen_open_dispatch_forwards_to_running_owner_and_exits_1_when_unowned(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / 'lumen-open-dispatch'
            cflags = subprocess.check_output(['pkg-config', '--cflags', 'gio-2.0'], text=True).split()
            libs = subprocess.check_output(['pkg-config', '--libs', 'gio-2.0'], text=True).split()
            subprocess.run(
                ['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-std=gnu11',
                 str(HERE / 'lumen-open-dispatch.c'), '-o', str(binary), *cflags, *libs],
                check=True,
            )
            harness = Path(tmp) / 'harness.py'
            harness.write_text(f"""
import json, os, subprocess, sys, threading
from gi.repository import Gio, GLib

BIN = {str(binary)!r}
TMP = {str(tmp)!r}

# 1. No owner on bus -> must exit 1 for cold start.
rc = subprocess.run([BIN, 'org.lumenstep.files', '/tmp']).returncode
assert rc == 1, f'expected 1 when unowned, got {{rc}}'

# 2. Register a mock org.lumenstep.files owner and verify Open, Activate, and ActivateAction.
calls = []
errors = []
xml = '''<node><interface name="org.freedesktop.Application">
  <method name="Activate"><arg type="a{{sv}}" name="platform_data" direction="in"/></method>
  <method name="Open"><arg type="as" name="uris" direction="in"/><arg type="a{{sv}}" name="platform_data" direction="in"/></method>
  <method name="ActivateAction"><arg type="s" name="action_name" direction="in"/><arg type="av" name="parameter" direction="in"/><arg type="a{{sv}}" name="platform_data" direction="in"/></method>
</interface><interface name="org.lumenstep.MCP">
  <method name="Perform"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="out"/></method>
</interface></node>'''

loop = GLib.MainLoop()
bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
node = Gio.DBusNodeInfo.new_for_xml(xml)

def on_call(conn, sender, path, iface, method, params, inv):
    calls.append((method, params.unpack()))
    inv.return_value(GLib.Variant('(s)', ('{{"ok":true}}',)) if method == 'Perform' else None)

bus.register_object('/org/lumenstep/files', node.interfaces[0], on_call, None, None)
bus.register_object('/org/lumenstep/store', node.interfaces[0], on_call, None, None)
bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
              GLib.Variant('(su)', ('org.lumenstep.store', 0)), None, Gio.DBusCallFlags.NONE, -1, None)
bus.register_object('/org/lumenstep/preview', node.interfaces[0], on_call, None, None)
bus.register_object('/org/lumenstep/preview', node.interfaces[1], on_call, None, None)
bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
              GLib.Variant('(su)', ('org.lumenstep.preview', 0)), None, Gio.DBusCallFlags.NONE, -1, None)

def run_clients():
    try:
        env = dict(os.environ, XDG_ACTIVATION_TOKEN='tok-xyz', LUMEN_CALLER_PWD=TMP)
        assert subprocess.run([BIN, 'org.lumenstep.files'], env=env).returncode == 0
        assert subprocess.run([BIN, 'org.lumenstep.files', '-GSBackend', 'libgnustep-wayland', 'sub/folder'], env=env).returncode == 0
        assert subprocess.run([BIN, 'org.lumenstep.files', '--select', 'note.txt'], env=env).returncode == 0
        assert subprocess.run([BIN, 'org.lumenstep.files', '--expressive-check'], env=env).returncode == 1
        page = [BIN, 'org.lumenstep.preview', '-Document', 'manual.pdf', '-Page', '2']
        assert subprocess.run(page, env=env).returncode == 0
        assert subprocess.run(page + ['-LumenNoRecent', 'YES'], env=env).returncode == 0
        assert subprocess.run([BIN, 'org.lumenstep.preview', '-LumenNoRecent', 'YES', 'manual.pdf'],
                              env=env).returncode == 0
        guarded = [BIN, 'org.lumenstep.preview', '-LumenGuarded', 'YES']
        assert subprocess.run(guarded + ['-LumenLine', '42', 'notes.py'], env=env).returncode == 0
        for ext in ('flatpakref', 'flatpakrepo', 'flatpak'):
            subprocess.run([BIN, 'org.lumenstep.store', '-GSBackend', 'libgnustep-wayland',
                            'An app.' + ext], env=env, check=True)
    except BaseException as exc:
        errors.append(exc)
    finally:
        GLib.idle_add(loop.quit)

Gio.bus_own_name_on_connection(
    bus, 'org.lumenstep.files', Gio.BusNameOwnerFlags.NONE,
    lambda *_: threading.Thread(target=run_clients, daemon=True).start(), None
)
GLib.timeout_add_seconds(5, lambda: (loop.quit(), False)[1])
loop.run()
if errors:
    raise errors[0]

assert len(calls) == 10, calls
assert calls[0][0] == 'Activate' and calls[0][1][0]['activation-token'] == 'tok-xyz'
assert calls[1][0] == 'Open' and calls[1][1][0] == [f'file://{{TMP}}/sub/folder']
assert calls[2][0] == 'ActivateAction' and calls[2][1][0] == 'select' and calls[2][1][1] == [[f'file://{{TMP}}/note.txt']]
for call in calls[3:5]:
    assert call[0] == 'Perform' and call[1][0] == 'open_page'
    assert json.loads(call[1][1])['path'] == f'{{TMP}}/manual.pdf' and json.loads(call[1][1])['page'] == 2
assert json.loads(calls[3][1][1])['user_open'] is True
assert 'user_open' not in json.loads(calls[4][1][1])
assert calls[5][0] == 'Open' and calls[5][1][1]['lumen-no-recent'] == 'yes'
assert calls[6][0] == 'Open' and calls[6][1][1]['lumen-guarded'] == 'yes' and calls[6][1][1]['lumen-line'] == '42', calls[6]
assert 'lumen-guarded' not in calls[5][1][1]
for call, ext in zip(calls[7:], ('flatpakref', 'flatpakrepo', 'flatpak')):
    assert call[0] == 'Open' and call[1][0] == [f'file://{{TMP}}/An%20app.' + ext], call
""")
            subprocess.run(['dbus-run-session', '--', sys.executable, str(harness)], check=True)


if __name__ == '__main__':
    unittest.main()
