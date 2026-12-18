# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the real picker, shell, app and seat in desktop/clipboard-test only."""
import os
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import test_notifications as harness


@unittest.skipUnless(os.getenv('LUMEN_CLIPBOARD_TEST'), 'requires private headless seat')
class Clipboard(unittest.TestCase):
    keys = harness.Session.keys
    click = harness.Session.click
    atspi = harness.Session.atspi
    shot = harness.Session.shot

    def selected(self, name='LumenClipboard'):
        return any(w['app_id'] == name and w.get('focused') for w in self.desktop.switcher.live_windows)

    def show(self):
        self.keys('-M', 'logo', '-k', 'v', '-m', 'logo')
        harness.wait(self.selected)
        harness.pump(.2)

    def copy(self, text, *extra):
        subprocess.run(['wl-copy', '--type', 'text/plain', *extra], input=text.encode(), check=True)
        harness.pump(.07)

    def image(self, data, mime='image/png'):
        subprocess.run(['wl-copy', '--type', mime], input=data, check=True)
        harness.pump(.35)

    def read_image(self, mime='image/png'):
        return subprocess.check_output(['wl-paste', '-n', '-t', mime], timeout=5)

    def exercise_images(self):
        self.desktop.clipboard.set_enabled(False)
        self.desktop.clipboard.set_enabled(True)
        harness.pump()
        # The same CLI and Copy path used for a screenshot from Print Screen.
        job = subprocess.Popen(['lumen-capture', 'screenshot', '--copy'], stdout=subprocess.PIPE)
        harness.wait(lambda: job.poll() is not None, timeout=12)
        self.assertEqual(job.returncode, 0)
        capture = Path(job.stdout.read().decode().strip())
        job.stdout.close()
        screenshot = capture.read_bytes()
        self.assertGreater(len(screenshot), 65536)
        self.assertTrue(self.read_image() == screenshot)
        capture.unlink()  # History retains pixels independently of the save folder.
        photo = Path('/seed/Afterglow.png').read_bytes()
        jpeg = subprocess.check_output(['convert', '/seed/Afterglow.png', 'jpeg:-'])
        self.copy('Studio opening at 6 pm')
        self.image(jpeg, 'image/jpeg')
        self.copy('#FF795E')
        self.image(screenshot)  # Duplicate moves to the top.
        self.image(photo[:-18])  # Incomplete PNG and JPEG stay out.
        self.image(jpeg[:100], 'image/jpeg')
        self.copy('https://example.org/night-market')
        self.show()
        self.atspi('5 items')
        self.keys('-k', 'Down')
        self.atspi('Copy Image')
        self.shot('images')
        self.keys('1440')
        self.atspi('1 item')
        self.keys('-k', 'Return')
        harness.wait(lambda: self.selected('LumenEditor'))
        self.assertTrue(self.read_image() == screenshot)
        # Verify a separate GTK clipboard consumer can actually paste the restored image.
        from gi.repository import Gdk, Gtk
        receiver = Gtk.Window(title='Image recipient')
        receiver.show_all()
        harness.wait(receiver.is_active)
        pasted = Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD).wait_for_image()
        receiver.destroy()
        harness.wait(lambda: self.selected('LumenEditor'))
        self.assertIsNotNone(pasted)
        self.assertEqual((pasted.get_width(), pasted.get_height()), (1440, 900))
        self.show()
        self.keys('image')
        self.atspi('2 items')
        self.shot('image-search')
        self.keys('-k', 'Down', '-k', 'Return')
        harness.wait(lambda: self.selected('LumenEditor'))
        self.assertTrue(self.read_image('image/jpeg') == jpeg)
        self.show()
        self.keys('png')
        self.keys('-k', 'Delete')
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        self.assertTrue(self.read_image('image/jpeg') == jpeg)
        # Avoid contaminating the following text selection tests.
        self.desktop.clipboard.set_enabled(False)
        self.desktop.clipboard.set_enabled(True)
        harness.pump()

    def clipboard_is(self, text):
        result = subprocess.check_output(['wl-paste', '-n'], timeout=2)
        self.assertTrue(result == text.encode(), 'Unexpected clipboard contents')

    def test_session(self):
        import shell
        self.renderer = os.environ['LUMEN_SHELL_UI']
        with patch.object(shell, 'choose_startup_app', return_value=None):
            self.desktop = shell.Desktop()
        h = self.desktop.clipboard
        harness.wait(lambda: h.available)
        self.assertFalse(h.enabled)
        if self.renderer == 'appkit':
            self.assertIsNotNone(self.desktop.layers)
        self.assertTrue(any('Clipboard History' in (label or '') for label, _ in self.desktop.build_system_menu()))
        keyboard = subprocess.Popen(['wtype', '-k', 'Shift_L', '-s', '180000'])
        self.addCleanup(keyboard.wait, 3)
        self.addCleanup(keyboard.terminate)
        harness.pump()
        self.copy('before consent')
        self.show()
        self.shot('enable')
        self.keys('-k', 'Return')
        harness.wait(lambda: h.enabled and not self.selected())
        self.assertFalse(h.profile.exists())
        self.keys('-M', 'logo', '-k', 'F10', '-m', 'logo')
        harness.pump(.35)
        self.keys('-k', 'Home', '-k', 'Down', '-k', 'Return')
        harness.wait(self.selected)
        self.keys('-k', 'Escape')
        self.copy('only primary', '--primary')
        sources = []
        for mime in ('application/x-lumen-sensitive', 'x-kde-passwordManagerHint',
                     'application/x-private', 'org.nspasteboard.ConcealedType',
                     'application/x-lumen-history', 'text/uri-list', 'image/svg+xml'):
            types = [mime] if mime == 'image/svg+xml' else ['image/png', mime, 'image/jpeg']
            source = subprocess.Popen(['/out/offer', *types], stdout=subprocess.PIPE)
            self.assertEqual(source.stdout.read(1), b'!')
            source.stdout.close()
            sources.append(source)
            harness.pump(.08)
        self.assertFalse(Path('/tmp/requested').exists())
        self.copy('x'*65537)
        for source in sources:
            self.assertEqual(source.wait(2), 0)
        self.show()
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        self.clipboard_is('x'*65537)
        self.copy('a'*65536)
        self.show()
        self.atspi('1 item')
        self.keys('-k', 'Delete')
        self.keys('-k', 'Escape')
        self.clipboard_is('a'*65536)
        first = 'Studio opening at 6 pm'
        address = 'Orchard Lane\nPortland, Oregon'
        for value in [first, 'https://example.org/gallery', '#156D82', 'Sunday brunch', address, 'Sunday brunch']:
            self.copy(value)
        self.show()
        self.atspi('5 items')
        self.shot('copy')
        self.click(670, 365)
        self.click(895, 656)
        harness.wait(lambda: not self.selected())
        self.clipboard_is(address)
        self.desktop.open('Editor')
        harness.wait(lambda: self.selected('LumenEditor'))
        harness.pump(.6)
        self.exercise_images()
        for value in [first, 'https://example.org/gallery', '#156D82', 'Sunday brunch', address]:
            self.copy(value)
        self.keys('replace this')
        self.keys('-M', 'ctrl', '-k', 'a', '-m', 'ctrl')
        self.clipboard_is(address)
        self.show()
        self.atspi('Paste')
        self.atspi('5 items')
        self.shot('paste')
        self.keys('STUDIO')
        self.atspi('1 item')
        self.shot('search')
        self.keys('-k', 'Return')
        harness.wait(lambda: self.selected('LumenEditor'))
        harness.pump(.4)
        self.clipboard_is(address)
        self.keys('-M', 'ctrl', '-k', 'a', '-k', 'c', '-m', 'ctrl')
        self.clipboard_is(first)
        self.keys('-M', 'ctrl', '-k', 'z', '-m', 'ctrl')
        self.keys('-M', 'ctrl', '-k', 'a', '-k', 'c', '-m', 'ctrl')
        self.clipboard_is('replace this')
        self.keys('-M', 'ctrl', '-k', 'v', '-m', 'ctrl')
        self.keys('-M', 'ctrl', '-k', 'a', '-m', 'ctrl')
        self.show()
        self.keys('studio')
        # Hold the compositor revalidation until Editor has moved its caret.
        pending = []
        with patch.object(self.desktop.switcher, 'snapshot_session', pending.append):
            self.keys('-k', 'Return')
            harness.wait(lambda: pending and self.selected('LumenEditor'))
            self.keys('-k', 'Right')
        self.desktop.switcher.snapshot_session(pending[0])
        harness.pump(.45)
        self.keys('-M', 'ctrl', '-k', 'a', '-k', 'c', '-m', 'ctrl')
        self.clipboard_is('replace this')
        self.desktop.settings.show('clipboard')
        harness.wait(lambda: self.selected('LumenSettings'))
        harness.pump(.5)
        self.shot('settings')
        self.image(Path('/seed/Afterglow.png').read_bytes())
        self.click(1114, 339)
        harness.wait(lambda: not h.images and h.enabled)
        self.show()
        self.keys('png')
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        # Text-only mode must not even request an image with a text fallback.
        source = subprocess.Popen(['/out/offer', 'image/png'], stdout=subprocess.PIPE)
        self.assertEqual(source.stdout.read(1), b'!')
        source.stdout.close()
        harness.pump(.3)
        self.assertFalse(Path('/tmp/requested').exists())
        self.copy('text only')
        self.assertEqual(source.wait(2), 0)
        self.click(1114, 339)
        harness.wait(lambda: h.images)
        self.show()
        self.keys('text only')
        self.atspi('1 item')
        self.keys('-k', 'Escape')
        self.click(1114, 244)
        harness.wait(lambda: not h.enabled)
        self.click(1114, 244)
        harness.wait(lambda: h.enabled)
        self.click(825, 513)
        harness.wait(self.selected)
        self.atspi('0 items')
        self.click(894, 697)
        harness.wait(lambda: not h.enabled)
        h.personal = True  # The profile is still a disposable container home.
        h.set_enabled(True)
        self.assertEqual(h.profile.read_bytes(), b'on\n')
        h.set_images(False)
        self.assertEqual(h.profile.read_bytes(), b'on-text\n')
        h.set_images(True)
        self.copy('unmarked private')
        private = Path(os.environ['XDG_RUNTIME_DIR'])/'clipboard-private'
        private.touch()
        private.unlink()
        harness.pump()
        self.show()
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        for index in range(21):
            self.copy('sample %02d' % index)
        self.show()
        self.atspi('20 items')
        self.keys('sample 00')
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        self.show()
        self.click(555, 696)
        self.shot('clear')
        self.keys('-k', 'Escape')
        self.atspi('20 items')
        self.click(555, 696)
        self.keys('-k', 'Tab', '-k', 'space')
        self.atspi('0 items')
        self.clipboard_is('sample 20')
        self.keys('-k', 'Escape')
        self.image(Path('/seed/Afterglow.png').read_bytes())
        self.copy('erase on lock')
        self.show()
        self.keys('erase')
        lock = Path(os.environ['XDG_RUNTIME_DIR'])/'locked'
        lock.touch()
        harness.wait(lambda: not self.selected())
        self.copy('during lock')
        self.image(Path('/seed/Afterglow.png').read_bytes())
        h.show()
        harness.pump(.3)
        self.assertFalse(self.selected())
        lock.unlink()
        harness.pump()
        self.show()
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        self.copy('forget after restart')
        h.process.terminate()
        h.process.wait(3)
        harness.wait(lambda: not h.available)
        self.show()
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        self.desktop.settings.appearance.set_mode('dark')
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1600x1200', '--scale', '2'], check=True)
        harness.pump(.6)
        for value in [first, 'https://example.org/gallery', '#156D82', address]:
            self.copy(value)
        self.show()
        self.keys('-k', 'Escape')
        self.image(Path('/seed/Afterglow.png').read_bytes())
        self.show()
        self.shot('dark-2x')
        self.atspi('5 items')
        self.keys('-k', 'Escape')
        self.assertEqual(h.profile.read_bytes(), b'on\n')
        self.assertFalse(any(b'Studio opening' in f.read_bytes() for f in Path('/out').glob('*.log')))
        h.channel.shutdown(2)
        self.assertEqual(h.process.wait(3), 0)
        if self.desktop.layers:
            self.desktop.layers.stop()


if __name__ == '__main__':
    unittest.main()
