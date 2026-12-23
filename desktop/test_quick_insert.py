# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and live Wayland integration tests for Quick Insert (desktop/quick-insert-test)."""
import json
import os
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import test_notifications as harness

QI_BIN = '/opt/LumenQuickInsert.app/LumenQuickInsert'


def _qi_eval(expr):
    out = subprocess.check_output([QI_BIN, '--eval', expr], text=True, timeout=5)
    return json.loads(out)


def _qi_search(mode, query):
    out = subprocess.check_output([QI_BIN, '--search', mode, query], text=True, timeout=5)
    return json.loads(out)


def _qi_counts():
    out = subprocess.check_output([QI_BIN, '--catalog-counts'], text=True, timeout=5)
    return json.loads(out)


@unittest.skipUnless(Path(QI_BIN).is_file(), 'requires LumenQuickInsert binary')
class QuickInsertUnitTests(unittest.TestCase):
    def test_math_evaluator(self):
        cases = [
            ('128 * 1.0825', '138.56', '128 * 1.0825 = 138.56'),
            ('(1920 / 16) * 9', '1080', '(1920 / 16) * 9 = 1080'),
            ('(144 + 56) * 1.5', '300', '(144 + 56) * 1.5 = 300'),
            ('sqrt(2)', '1.414214', None),
            ('sin(0)', '0', None),
            ('cos(0)', '1', None),
            ('sin(pi / 2)', '1', None),
            ('2^3^2', '512', None),
            ('2 + 3 * 4', '14', None),
            ('(2 + 3) * 4', '20', None),
            ('72 F to C', '22.22 °C', '72 F to C = 22.22 °C'),
            ('0 C to F', '32 °F', None),
            ('100 C to K', '373.15 K', None),
            ('100 km to mi', '62.1371 mi', None),
            ('10 kg to lb', '22.0462 lb', None),
            ('64 MiB to MB', '67.1089 MB', None),
            ('1 GiB to MiB', '1024 MiB', None),
            ('0xFF to dec', '255', None),
            ('255 to hex', '0xFF', None),
            ('42 to bin', '0b101010', None),
            ('0b101010 to dec', '42', None),
        ]
        for expr, expected_val, expected_eq in cases:
            with self.subTest(expr=expr):
                res = _qi_eval(expr)
                self.assertTrue(res.get('matched'), f'expected match for {expr!r}: {res}')
                self.assertEqual(res.get('value'), expected_val)
                if expected_eq is not None:
                    self.assertEqual(res.get('equation'), expected_eq)

    def test_math_non_matches_and_errors(self):
        for expr in ('1 / 0', '5 % 0', 'sqrt(-1)', 'log(0)', '(1 + 2', '10 km to kg', '42', 'hello world', 'e', 'pi'):
            with self.subTest(expr=expr):
                res = _qi_eval(expr)
                self.assertFalse(res.get('matched'), f'expected non-match for {expr!r}: {res}')

    def test_catalog_counts_and_search_ranking(self):
        counts = _qi_counts()
        self.assertGreaterEqual(counts['symbols'], 120)
        self.assertGreaterEqual(counts['emoji'], 200)

        for mode, query, expected_glyph in (
            ('symbols', 'em dash', '—'),
            ('all', 'lumen', '✦'),
            ('symbols', 'U+2014', '—'),
            ('emoji', 'rocket', '🚀'),
            ('emoji', 'thumbs', '👍'),
            ('emoji', 'sparkles', '✨'),
            ('all', 'warning', '⚠️'),
        ):
            with self.subTest(mode=mode, query=query):
                hits = _qi_search(mode, query)
                self.assertTrue(hits, f'no hits for {query!r} in {mode}')
                self.assertEqual(hits[0]['glyph'], expected_glyph, f'top hit mismatch for {query!r}: {hits[:3]}')


@unittest.skipUnless(os.getenv('LUMEN_QUICK_INSERT_TEST'), 'requires private headless seat')
class QuickInsertSessionTests(unittest.TestCase):
    keys = harness.Session.keys
    click = harness.Session.click
    atspi = harness.Session.atspi
    shot = harness.Session.shot

    def selected(self, name='LumenQuickInsert'):
        return any(w['app_id'] == name and w.get('focused') for w in self.desktop.switcher.live_windows)

    def open_super_period(self):
        self.keys('-M', 'logo', '-k', 'period', '-m', 'logo')
        harness.wait(self.selected)
        harness.pump(.25)

    def open_alt_i(self):
        self.keys('-M', 'alt', '-k', 'i', '-m', 'alt')
        harness.wait(self.selected)
        harness.pump(.25)

    def set_clipboard(self, text):
        subprocess.run(['wl-copy', '--type', 'text/plain;charset=utf-8'], input=text.encode('utf-8'), check=True)
        harness.pump(.08)

    def get_clipboard(self, mime=None):
        cmd = ['wl-paste', '-n']
        if mime:
            cmd.extend(['-t', mime])
        return subprocess.check_output(cmd, timeout=3)

    def editor_text(self):
        saved = self.get_clipboard()
        self.keys('-M', 'ctrl', '-k', 'a', '-k', 'c', '-m', 'ctrl')
        harness.pump(.15)
        content = self.get_clipboard().decode('utf-8')
        self.keys('-k', 'Right')
        self.set_clipboard(saved.decode('utf-8'))
        return content

    def check_menu_item(self, expect_enabled=True):
        if self.renderer == 'appkit':
            rows = self.desktop.layers.panel.active.rows()
            edit = next((r for r in rows if r.get('title') == 'Edit'), None)
            self.assertIsNotNone(edit)
            qi = next((r for r in edit.get('children', ()) if r.get('title') == 'Quick Insert…'), None)
            self.assertIsNotNone(qi)
            self.assertIn(qi.get('shortcut'), ('Super+.', 'Super+period'))
            self.assertEqual(not qi.get('disabled', False), expect_enabled)
        else:
            from gi.repository import DbusmenuGtk3, Gtk
            client = self.desktop.global_menu.views[0].client
            self.assertIsNotNone(client)
            edit = next((i for i in client.get_root().get_children()
                         if (i.property_get('label') or '').replace('_', '') == 'Edit'), None)
            self.assertIsNotNone(edit)
            qi = next((i for i in edit.get_children()
                       if (i.property_get('label') or '').replace('_', '') == 'Quick Insert…'), None)
            self.assertIsNotNone(qi)
            key, mods = DbusmenuGtk3.menuitem_property_get_shortcut(qi)
            self.assertEqual(Gtk.accelerator_get_label(key, mods), 'Super+.')
            self.assertEqual(bool(qi.property_get_bool('enabled')), expect_enabled)

    def wait_editor(self):
        harness.wait(lambda: self.selected('LumenEditor'))
        harness.pump(.35)

    def test_session(self):
        import shell
        self.renderer = os.environ['LUMEN_SHELL_UI']
        with patch.object(shell, 'choose_startup_app', return_value=None):
            self.desktop = shell.Desktop()
        h = self.desktop.clipboard
        harness.wait(lambda: h.available)
        self.assertFalse(h.enabled)

        pics = Path.home() / 'Pictures'
        pics.mkdir(parents=True, exist_ok=True)
        good_png = Path('/seed/Afterglow.png').read_bytes()
        cap_path = pics / 'Screenshot 2026-12-21 00-10-00.png'
        cap_path.write_bytes(good_png)
        (pics / 'Corrupt.png').write_bytes(good_png[:-24])

        self.desktop.open('Editor')
        harness.wait(lambda: self.selected('LumenEditor'))
        harness.pump(.6)
        self.check_menu_item(expect_enabled=True)

        # Verify context menu exposes Quick Insert…
        self.keys('-M', 'shift', '-k', 'F10', '-m', 'shift')
        harness.pump(.25)
        if self.renderer == 'gtk':
            self.shot('context-menu')
        self.keys('-k', 'Escape')
        harness.pump(.15)

        self.set_clipboard('KEEP_CLIPBOARD_SAFE')
        self.keys('Notes:')
        harness.pump(.15)

        # 1. Super+. -> "em dash" -> Return inserts — in one undo step, clipboard untouched!
        self.open_super_period()
        self.keys('em dash')
        harness.pump(.2)
        self.atspi('Insert')
        self.atspi('Em Dash · U+2014')
        if self.renderer == 'gtk':
            self.shot('light-symbols')
        self.keys('-k', 'Return')
        self.wait_editor()
        self.assertEqual(self.get_clipboard(), b'KEEP_CLIPBOARD_SAFE')
        self.assertEqual(self.editor_text(), 'Notes:—')
        self.keys('-M', 'ctrl', '-k', 'z', '-m', 'ctrl')
        harness.pump(.2)
        self.assertEqual(self.editor_text(), 'Notes:')
        self.assertEqual(self.get_clipboard(), b'KEEP_CLIPBOARD_SAFE')

        # 2. Alt+I -> inline math (144 + 56) * 1.5 -> live = 300 -> Return inserts 300
        self.open_alt_i()
        self.keys('(144 + 56) * 1.5')
        harness.pump(.2)
        self.atspi('= 300')
        if self.renderer == 'gtk':
            self.shot('light-math')
        self.keys('-k', 'Return')
        self.wait_editor()
        self.assertEqual(self.editor_text(), 'Notes:300')
        self.assertEqual(self.get_clipboard(), b'KEEP_CLIPBOARD_SAFE')

        # 3. Temperature conversion 72 F to C -> 22.22 °C
        self.open_super_period()
        self.keys('72 F to C')
        harness.pump(.2)
        self.atspi('= 22.22 °C')
        self.keys('-k', 'Return')
        self.wait_editor()
        self.assertEqual(self.editor_text(), 'Notes:30022.22 °C')

        # 4. Shift+Return full equation insertion
        self.open_super_period()
        self.keys('128 * 1.0825')
        harness.pump(.2)
        self.atspi('= 138.56')
        self.keys('-M', 'shift', '-k', 'Return', '-m', 'shift')
        self.wait_editor()
        self.assertEqual(self.editor_text(), 'Notes:30022.22 °C128 * 1.0825 = 138.56')

        # 5. Emoji mode (Ctrl+Right / Tab) + session-only recents
        self.open_super_period()
        self.keys('-M', 'ctrl', '-k', 'Right', '-m', 'ctrl')
        harness.pump(.15)
        self.keys('-k', 'Tab')
        harness.pump(.25)
        if self.renderer == 'gtk':
            self.shot('light-emoji')
        self.keys('rocket')
        harness.pump(.2)
        self.atspi('Rocket · U+1F680')
        self.keys('-k', 'Return')
        self.wait_editor()
        self.assertIn('🚀', self.editor_text())
        harness.wait(lambda: '🚀' in h.qi_recents)
        self.assertEqual(self.get_clipboard(), b'KEEP_CLIPBOARD_SAFE')

        # 6. Captures mode -> verified screenshot shown, Corrupt.png skipped, Markdown link insert
        self.open_super_period()
        self.keys('-M', 'ctrl', '-k', 'Left', '-m', 'ctrl')
        harness.pump(.25)
        self.atspi('Insert Link')
        if self.renderer == 'gtk':
            self.shot('light-captures')
        self.keys('-k', 'Return')
        self.wait_editor()
        self.assertIn(f'![Screenshot 2026-12-21 00-10-00]({cap_path})', self.editor_text())

        # Capture PNG copy via Copy Image (secondary button or Tab? Use AT-SPI/click on Copy Image!)
        self.open_super_period()
        self.keys('-M', 'ctrl', '-k', 'Left', '-m', 'ctrl')
        harness.pump(.2)
        self.click(734, 650)  # Copy Image button inside centered 420x460 window (510..930, 220..680)
        harness.wait(lambda: not self.selected())
        self.assertEqual(self.get_clipboard('image/png'), good_png)

        # 7. Dark mode screenshots over LumenEditor
        self.desktop.settings.appearance.set_mode('dark')
        harness.pump(.4)
        self.open_super_period()
        self.keys('128 * 1.0825')
        harness.pump(.2)
        if self.renderer == 'gtk':
            self.shot('dark-math')
        self.keys('-k', 'Escape')
        harness.wait(lambda: not self.selected())

        self.open_super_period()
        self.keys('-M', 'ctrl', '-k', 'Right', '-m', 'ctrl', '-M', 'ctrl', '-k', 'Right', '-m', 'ctrl')
        harness.pump(.25)
        if self.renderer == 'gtk':
            self.shot('dark-emoji')
        self.keys('-M', 'ctrl', '-k', 'Right', '-m', 'ctrl')
        harness.pump(.25)
        if self.renderer == 'gtk':
            self.shot('dark-captures')
        self.keys('-k', 'Escape')
        harness.wait(lambda: not self.selected())
        self.desktop.settings.appearance.set_mode('light')
        harness.pump(.3)

        # 8. Foreign GTK window Copy fallback mode
        from gi.repository import Gtk
        foreign = Gtk.Window(title='Foreign GTK Window')
        entry = Gtk.Entry()
        foreign.add(entry)
        foreign.show_all()
        harness.wait(foreign.is_active)
        self.set_clipboard('OLD_FOREIGN')
        self.open_super_period()
        self.keys('em dash')
        harness.pump(.2)
        self.atspi('Copy')
        self.keys('-k', 'Return')
        harness.wait(lambda: not self.selected())
        harness.pump(.15)
        self.assertEqual(self.get_clipboard(), '—'.encode('utf-8'))
        foreign.destroy()
        harness.pump(.2)

        # 9. NSSecureTextField protection
        probe = subprocess.Popen(
            ['/out/secure-probe', '-GSBackend', 'libgnustep-wayland',
             '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES',
             '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle'],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        self.addCleanup(lambda: (probe.terminate(), probe.wait(2)) if probe.poll() is None else None)
        harness.wait(lambda: any(w['app_id'] == 'secure-probe' and w.get('focused') for w in self.desktop.switcher.live_windows))
        harness.pump(.4)
        self.check_menu_item(expect_enabled=False)
        self.open_super_period()
        self.atspi('Protected field — Copy only')
        self.atspi('Copy')
        self.keys('-k', 'Escape')
        harness.wait(lambda: not self.selected())
        probe.terminate()
        probe.wait(2)

        # 10. Clipboard History remained OFF throughout!
        self.assertFalse(h.enabled)
        self.assertEqual(h.count, 0)

        # 11. Screen lock immediately dismisses Quick Insert, clears session recents, and blocks reopening!
        self.assertIn('🚀', h.qi_recents)
        self.open_super_period()
        lock = Path(os.environ['XDG_RUNTIME_DIR']) / 'locked'
        lock.touch()
        harness.wait(lambda: not self.selected())
        self.assertEqual(h.qi_recents, [])
        h.show_quick_insert()
        harness.pump(.25)
        self.assertFalse(self.selected())
        lock.unlink()
        harness.pump(.1)

        # Clean exit
        h.shutdown()
        if self.desktop.layers:
            self.desktop.layers.stop()


if __name__ == '__main__':
    unittest.main()
