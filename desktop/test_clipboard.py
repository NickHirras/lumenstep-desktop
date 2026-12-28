# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the real picker, shell, app and seat in desktop/clipboard-test only."""
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import threading
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import test_notifications as harness


class Seat:
    """Drive the picker with a keyboard, a pointer and accessibility names."""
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

    def clipboard_is(self, text):
        # An app copies a moment after the keys, and later on a busy computer.
        for _ in range(20):
            found = subprocess.check_output(['wl-paste', '-n'], timeout=5)
            if found == text.encode():
                return
            harness.pump(.1)
        self.fail(f'The clipboard has {found[:60]}, not {text[:60]!r}')

    def start(self):
        import shell
        with patch.object(shell, 'choose_startup_app', return_value=None):
            self.desktop = shell.Desktop()
        h = self.desktop.clipboard
        harness.wait(lambda: h.available)
        return h

    def hold_keyboard(self):
        keyboard = subprocess.Popen(['wtype', '-k', 'Shift_L', '-s', '180000'])
        self.addCleanup(keyboard.wait, 3)
        self.addCleanup(keyboard.terminate)
        harness.pump()


@unittest.skipUnless(os.getenv('LUMEN_CLIPBOARD_TEST'), 'requires private headless seat')
class Clipboard(Seat, unittest.TestCase):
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

    def check_menu_shortcut(self):
        rows = self.desktop.layers.panel.active.rows()
        edit = next((r for r in rows if r.get('title') == 'Edit'), None)
        self.assertIsNotNone(edit)
        history = next((r for r in edit.get('children', ()) if r.get('title') == 'Paste from History…'), None)
        self.assertIsNotNone(history)
        self.assertEqual(history.get('shortcut'), 'Super+V')

    def test_session(self):
        h = self.start()
        self.assertFalse(h.enabled)
        self.assertIsNotNone(self.desktop.layers)
        menu = [label for label, action in self.desktop.build_system_menu() if action]
        history = next(i for i, label in enumerate(menu) if (label or '').startswith('Clipboard History'))
        self.hold_keyboard()
        self.copy('before consent')
        self.assertFalse(h.indicator_visible())
        self.show()
        self.shot('enable')
        self.keys('-k', 'Return')
        harness.wait(lambda: h.enabled and not self.selected() and h.indicator_visible())
        self.assertEqual(h.count, 0)
        self.atspi('Clipboard History, empty')
        self.assertFalse(h.profile.exists())
        self.keys('-M', 'logo', '-k', 'F10', '-m', 'logo')
        harness.wait(lambda: self.desktop.layers.panel.popup)
        self.keys('-k', 'Home', *(['-k', 'Down'] * history), '-k', 'Return')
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
        harness.wait(lambda: h.count == 5)
        self.atspi('Clipboard History, 5 items')
        self.show()
        self.atspi('5 items')
        self.shot('copy')
        self.click(670, 365)
        self.click(895, 656)
        harness.wait(lambda: not self.selected())
        self.clipboard_is(address)
        self.desktop.open('Editor')
        harness.wait(lambda: self.selected('LumenEditor'), timeout=30)
        harness.pump(.6)
        self.check_menu_shortcut()
        self.keys('-M', 'shift', '-k', 'F10', '-m', 'shift')
        harness.pump(.25)
        self.shot('context-menu')
        self.keys('-k', 'Escape')
        harness.pump(.15)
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
        # Widgets can request geometry while the picker closes. Release every
        # queued callback so the seat also receives its paste validation.
        for callback in pending:
            self.desktop.switcher.snapshot_session(callback)
        harness.pump(.45)
        self.keys('-M', 'ctrl', '-k', 'a', '-k', 'c', '-m', 'ctrl')
        self.clipboard_is('replace this')
        self.desktop.settings.show('clipboard')
        harness.wait(lambda: self.selected('LumenSettings'), timeout=30)
        harness.pump(.5)
        self.shot('settings')
        self.image(Path('/seed/Afterglow.png').read_bytes())
        self.click(1106, 329)  # Remember Images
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
        self.click(1106, 329)  # Remember Images
        harness.wait(lambda: h.images)
        self.show()
        self.keys('text only')
        self.atspi('1 item')
        self.keys('-k', 'Escape')
        self.click(1106, 268)  # Clipboard History
        harness.wait(lambda: not h.enabled and not h.indicator_visible())
        self.click(1106, 268)  # Clipboard History
        harness.wait(lambda: h.enabled and h.indicator_visible())
        # Search for the panel and persistence preferences and toggle them by keyboard, then open the picker.
        self.keys('-M', 'ctrl', '-k', 'f', '-m', 'ctrl')
        self.keys('show in top panel')
        self.keys('-k', 'Return')
        harness.pump(.2)
        self.keys('-k', 'space')
        harness.wait(lambda: not h.panel and not h.indicator_visible())
        self.keys('-k', 'space')
        harness.wait(lambda: h.panel and h.indicator_visible())
        self.keys('-M', 'ctrl', '-k', 'f', '-m', 'ctrl')
        self.keys('keep history across logins')
        self.keys('-k', 'Return')
        harness.pump(.2)
        self.keys('-k', 'space')
        harness.wait(lambda: not h.persist)
        self.keys('-k', 'space')
        harness.wait(lambda: h.persist)
        self.keys('-k', 'Tab', '-k', 'Tab', '-k', 'space')
        harness.wait(self.selected)
        self.atspi('0 items')
        self.click(894, 697)
        harness.wait(lambda: not h.enabled)
        h.personal = True  # The profile is still a disposable container home.
        h.set_enabled(True)
        self.assertEqual(h.profile.read_bytes(), b'on\n')
        h.set_images(False)
        self.assertEqual(h.profile.read_bytes(), b'on-text\n')
        h.set_panel(False)
        self.assertEqual(h.profile.read_bytes(), b'on-text\nno-panel\n')
        h.set_panel(True)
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
        self.copy('keep across lock')
        self.show()
        self.keys('keep')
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
        self.atspi('2 items')
        self.keys('during lock')
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        # Opt-in Clear when screen locks purges both RAM and disk on lock and persists in the profile.
        store_dir = Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local/state') / 'lumenstep/clipboard-history'
        self.assertTrue((store_dir / 'index.bin').is_file())
        h.set_clear_on_lock(True)
        self.assertEqual(h.profile.read_bytes(), b'on\nlock-clear\n')
        lock.touch()
        harness.wait(lambda: h.count == 0)
        self.assertFalse(store_dir.exists())
        lock.unlink()
        harness.pump()
        self.show()
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        h.set_clear_on_lock(False)
        self.assertEqual(h.profile.read_bytes(), b'on\n')
        # Abnormal shell restarts reconnect to clipboard-seat and retain history.
        self.copy('survives shell restart')
        harness.wait(lambda: h.count == 1)
        daemon_pid = h.daemon_pid
        h.disconnect_for_restart()
        self.assertFalse(h.available)
        h.start()
        harness.wait(lambda: h.available and h.count == 1)
        self.assertEqual(h.daemon_pid, daemon_pid)
        self.show()
        self.atspi('1 item')
        self.keys('-k', 'Escape')
        # With persistence enabled (default), both text and images survive an abrupt crash (SIGKILL)
        # and a clean logout/reboot (shutdown + restart).
        photo_bytes = Path('/seed/Afterglow.png').read_bytes()
        self.image(photo_bytes)
        harness.wait(lambda: h.count == 2)
        self.copy('survives crash and reboot')
        harness.wait(lambda: h.count == 3)
        self.assertEqual(store_dir.stat().st_mode & 0o777, 0o700)
        self.assertEqual((store_dir / 'index.bin').stat().st_mode & 0o777, 0o600)
        os.kill(h.daemon_pid, signal.SIGKILL)
        harness.wait(lambda: not h.available)
        h.start()
        harness.wait(lambda: h.available and h.count == 3)
        self.show()
        self.atspi('3 items')
        self.keys('survives crash')
        self.atspi('1 item')
        self.keys('-k', 'Escape')
        # Clean logout + restart restores persisted entries including original image bytes.
        h.shutdown()
        harness.wait(lambda: not h.available and not h.socket_path.exists())
        h.start()
        harness.wait(lambda: h.available and h.count == 3)
        self.show()
        self.atspi('3 items')
        self.keys('png')
        self.atspi('1 item')
        self.keys('-k', 'Return')
        harness.wait(lambda: not self.selected())
        self.assertTrue(self.read_image() == photo_bytes)
        # Disabling persistence erases disk immediately while keeping RAM entries for this session,
        # and terminating the seat helper then restarts empty.
        h.set_persist(False)
        self.assertEqual(h.profile.read_bytes(), b'on\nno-persist\n')
        harness.pump(.15)
        self.assertFalse(store_dir.exists())
        self.assertEqual(h.count, 3)
        os.kill(h.daemon_pid, signal.SIGTERM)
        harness.wait(lambda: not h.available)
        self.show()
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        h.set_persist(True)
        self.assertEqual(h.profile.read_bytes(), b'on\n')
        # Panel indicator opens Clipboard History on click and Settings on right-click.
        self.desktop.layers.controls.dispatch({'kind': 'panelIndicator', 'key': 'clipboard',
                                               'button': 3, 'output': 'HEADLESS-1', 'x': 1200})
        harness.wait(lambda: self.selected('LumenSettings'))
        self.desktop.layers.controls.dispatch({'kind': 'panelIndicator', 'key': 'clipboard',
                                               'button': 1, 'output': 'HEADLESS-1', 'x': 1200})
        harness.wait(self.selected)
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
        self.assertFalse(any(b'survives shell restart' in f.read_bytes() for f in Path('/out').glob('*.log')))
        h.shutdown()
        harness.wait(lambda: not h.socket_path.exists())
        if self.desktop.layers:
            self.desktop.layers.stop()


class AssistantSocket:
    """Stand in for the broker: write a large state first, then read one request."""
    def __init__(self, path):
        self.messages = []
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(str(path))
        self.server.listen(4)
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        while True:
            peer, _ = self.server.accept()
            with peer:
                peer.sendall(json.dumps({'op': 'state', 'threads': ['x'*1000]*600}).encode() + b'\n')
                data = b''.join(iter(lambda: peer.recv(65536), b''))
            self.messages += [json.loads(line) for line in data.splitlines()]


@unittest.skipUnless(os.getenv('LUMEN_CLIPBOARD_TEST'), 'requires private headless seat')
class SmartClipboard(Seat, unittest.TestCase):
    """Secrets, text in images, pins, clean paste and unsent Assistant drafts."""
    BODY = 'a1B2c3D4e5F6g7H8i9J0'

    def ctrl(self, key, *extra):
        mods = [m for name in ('ctrl', *extra) for m in ('-M', name)]
        self.keys(*mods, '-k', key, *[m for name in (*extra, 'ctrl') for m in ('-m', name)])

    def closed(self):
        harness.wait(lambda: not self.selected())

    def stored(self, text):
        files = [f for f in self.store.rglob('*') if f.is_file()] if self.store.exists() else []
        return any(text.encode() in f.read_bytes() for f in files)

    def restart_seat(self):
        h = self.desktop.clipboard
        count = h.count
        os.kill(h.daemon_pid, signal.SIGKILL)
        harness.wait(lambda: not h.available)
        h.start()
        harness.wait(lambda: h.available and h.count == count)

    def look(self, mode):
        self.desktop.settings.appearance.set_mode(mode)
        harness.pump(.5)

    def test_smart_history(self):
        assistant_path = Path('/tmp/assistant.sock')
        os.environ['LUMEN_ASSISTANT_SOCKET'] = str(assistant_path)
        self.store = Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local/state') / 'lumenstep/clipboard-history'
        h = self.start()
        h.personal = True  # The profile is still a disposable container home.
        h.set_enabled(True)
        self.hold_keyboard()

        # With nothing in the list, its shortcuts do nothing. Ctrl+Shift+C used to end the picker.
        self.show()
        self.atspi('0 items')
        for key, *extra in (('c', 'shift'), ('a', 'shift'), ('p',), ('r',)):
            self.ctrl(key, *extra)
        self.assertTrue(self.selected())
        self.atspi('0 items')
        self.shot('nothing-kept')
        self.keys('-k', 'Escape')
        self.closed()

        # A pin anchors the snippet. Return still acts on the newest copy.
        snippet = 'Orchard Lane 14, side gate opens at 7'
        self.copy(snippet)
        self.copy('Sunday brunch')
        self.show()
        self.keys('-k', 'Down')
        self.ctrl('p')
        self.atspi('Unpin')
        self.atspi('Pinned, 37 characters, ' + snippet)
        self.keys('-k', 'Escape')
        self.show()
        self.keys('-k', 'Return')
        self.closed()
        self.clipboard_is('Sunday brunch')

        # The image is usable at once. Its words turn up in the open picker.
        poster = subprocess.check_output([
            'convert', '-size', '900x420', 'xc:#f4f6fb', '-font', 'DejaVu-Sans', '-fill', '#1d2433',
            '-pointsize', '34', '-annotate', '+48+90', 'Boarding pass', '-pointsize', '22',
            '-annotate', '+48+160', 'Gate B42 boards 18:35', '-annotate', '+48+210', 'Seat 14C Portland', 'png:-'])
        self.image(poster)
        self.assertEqual(h.count, 3)
        self.show()
        self.atspi('3 items')
        self.keys('gate b42')
        self.atspi('1 item')
        self.atspi('Copy Extracted Text')
        self.shot('text-in-image')
        self.ctrl('c', 'shift')
        self.closed()
        words = subprocess.check_output(['wl-paste', '-n'], timeout=2).decode()
        self.assertEqual([line for line in words.splitlines() if line],
                         ['Boarding pass', 'Gate B42 boards 18:35', 'Seat 14C Portland'])
        self.assertTrue(self.stored('Gate B42 boards'))
        self.show()
        self.keys('gate b42 boards')
        self.atspi('1 item')
        self.keys('-k', 'Return')
        self.closed()
        self.assertTrue(self.read_image() == poster)

        # Unmarked secrets: masked, never on disk, no pin, no Assistant.
        secrets = {'ghp_': 'ghp_' + self.BODY*2, 'sk-': 'sk-' + self.BODY*2,
                   'OPENSSH PRIVATE KEY ': '-----BEGIN OPENSSH PRIVATE KEY-----\n' + self.BODY*3 +
                                           '\n-----END OPENSSH PRIVATE KEY-----'}
        for label, value in secrets.items():
            self.copy(value)
            self.show()
            tail = '' if ' ' in label else 'i9J0'
            self.atspi(f'Secret · 5m · RAM only, {label}••••••••{tail}')
            self.atspi('Reveal')
            self.ctrl('p')
            self.atspi('Secrets are never saved, so they can’t be pinned.')
            self.ctrl('a', 'shift')
            self.assertTrue(self.selected())
            self.keys('-k', 'Escape')
        self.assertEqual(h.count, 6)
        self.show()
        self.ctrl('r')
        self.atspi('Hide')
        self.shot('secret-revealed')
        self.ctrl('r')
        self.atspi('Reveal')
        self.keys('ghp_')
        self.atspi('1 item')
        self.keys('-k', 'Return')
        self.closed()
        self.clipboard_is(secrets['ghp_'])
        types = subprocess.check_output(['wl-paste', '--list-types'], timeout=2).decode().split()
        self.assertIn('application/x-lumen-sensitive', types)
        self.assertEqual(h.count, 6)
        self.assertFalse(self.stored(self.BODY))
        self.assertTrue(self.stored(snippet))

        self.shoot_kinds(poster, secrets['sk-'])

        # Clear when screen locks is off, and secrets still go.
        self.assertFalse(h.clear_on_lock)
        lock = Path(os.environ['XDG_RUNTIME_DIR'])/'locked'
        lock.touch()
        harness.wait(lambda: h.count == 4)
        lock.unlink()
        harness.pump()
        self.show()
        self.keys('secret')
        self.atspi('0 items')
        self.keys('-k', 'Escape')

        # A secret that runs out under the open picker leaves nothing chosen: Return
        # must not hand over the copy that moved into its place.
        self.copy('elm street 9')
        h.env['LUMEN_CLIPBOARD_SECRET_SECONDS'] = '4'
        self.restart_seat()
        self.copy(secrets['sk-'])
        self.show()
        harness.pump(4)
        self.atspi('That secret was forgotten. Choose another item.')
        self.shot('secret-gone')
        self.keys('-k', 'Return')
        harness.pump(.5)
        self.assertTrue(self.selected())
        self.keys('-k', 'Down')
        self.atspi('Paste in the app with its usual shortcut.')
        self.keys('-k', 'Return')
        self.closed()
        self.clipboard_is('elm street 9')
        del h.env['LUMEN_CLIPBOARD_SECRET_SECONDS']

        # Pins outlast twenty newer copies, a crash and Clear History.
        for index in range(21):
            self.copy('sample %02d' % index)
        self.restart_seat()
        self.show()
        self.atspi('20 items')
        self.keys('orchard')
        self.atspi('1 item')
        self.atspi('Unpin')
        self.keys('-k', 'Escape')
        self.show()
        self.click(555, 696)
        self.shot('clear-unpinned')
        self.keys('-k', 'Tab', '-k', 'space')
        self.atspi('1 item')
        self.click(555, 696)
        self.keys('-k', 'Tab', '-k', 'space')
        self.atspi('0 items')
        self.keys('-k', 'Escape')
        self.assertFalse(self.store.exists())

        # Clean text goes into the original selection. The clipboard keeps the raw copy.
        self.desktop.open('Editor')
        harness.wait(lambda: self.selected('LumenEditor'), timeout=30)
        harness.pump(.6)
        for raw, expected, button in (
                ('\n\x1b[1;31mred\x1b[0m alert\n\n', 'red alert', 'Paste Plain'),
                ('{"seat":"14C","legs":[1,2.50]}',
                 '{\n  "seat": "14C",\n  "legs": [\n    1,\n    2.50\n  ]\n}', 'Format JSON')):
            self.copy(raw)
            self.show()
            self.atspi(button)
            self.keys('-M', 'shift', '-k', 'Return', '-m', 'shift')
            harness.wait(lambda: self.selected('LumenEditor'))
            harness.pump(.4)
            self.clipboard_is(raw)
            self.ctrl('a')
            self.ctrl('c')
            self.clipboard_is(expected)
            self.keys('-k', 'BackSpace')

        # One unsent attachment on the private socket, once something listens there.
        question = 'Ask about "this" \\ path\n\tline two – naïve'
        self.copy(question)
        self.show()
        self.ctrl('a', 'shift')
        self.atspi('Assistant isn’t running. Open it, then try again.')
        self.keys('-k', 'Escape')
        mock = AssistantSocket(assistant_path)
        self.show()
        self.ctrl('a', 'shift')
        self.closed()
        harness.wait(lambda: mock.messages)
        message, = mock.messages
        self.assertRegex(message['attachment'].pop('id'), '^att-[0-9a-f]{16}$')
        self.assertEqual(message, {
            'op': 'stage_attachment', 'prompt': None, 'new_thread': True, 'auto_send': False,
            'attachment': {'kind': 'context', 'title': 'Clipboard Snippet', 'text': question}})
        big = 'é\n'*(65536//3)
        self.copy(big)
        self.show()
        self.click(876, 616)
        self.closed()
        harness.wait(lambda: len(mock.messages) == 2)
        self.assertEqual(mock.messages[1]['attachment']['text'], big)
        self.image(subprocess.check_output(['convert', 'png:-', 'jpeg:-'], input=poster), 'image/jpeg')
        self.show()
        self.keys('portland')
        self.atspi('1 item')
        self.ctrl('a', 'shift')
        self.closed()
        harness.wait(lambda: len(mock.messages) == 3)
        attachment = mock.messages[2]['attachment']
        self.assertEqual((attachment['kind'], attachment['format'], attachment['width'], attachment['height']),
                         ('image', 'PNG', 900, 420))
        self.assertIn('Gate B42', attachment['text'])
        staged = Path(attachment['image_path'])
        self.assertEqual((staged.stat().st_mode & 0o777, staged.parent.stat().st_mode & 0o777), (0o600, 0o700))
        self.assertEqual(staged.stat().st_size, attachment['size_bytes'])
        self.assertEqual(self.desktop.assistant._staged_path(attachment), staged)
        # The session's own broker opens an unsent draft with the same request.
        del h.env['LUMEN_ASSISTANT_SOCKET']
        self.restart_seat()
        self.show()
        self.keys('portland')
        self.atspi('1 item')
        self.ctrl('a', 'shift')
        self.closed()
        broker = self.desktop.assistant
        harness.wait(lambda: any(t['attachments'] for t in broker.threads))
        thread = next(t for t in broker.threads if t['attachments'])
        self.assertEqual((thread['attachments'][0]['kind'], thread['messages'], thread['running']), ('image', [], False))
        harness.wait(lambda: any('ssistant' in w['app_id'] for w in self.desktop.switcher.live_windows), timeout=12)
        harness.pump(1.2)
        self.shot('assistant-draft')
        logs = b''.join(f.read_bytes() for f in Path('/out').glob('*.log'))
        for text in (self.BODY, snippet, 'Gate B42'):
            self.assertNotIn(text.encode(), logs)
        h.shutdown()
        harness.wait(lambda: not h.socket_path.exists())
        if self.desktop.layers:
            self.desktop.layers.stop()

    def shoot_kinds(self, poster, secret):
        """A pinned snippet, a secret and a screenshot with text in one view, light and dark."""
        self.copy('https://example.org/gallery')
        self.image(poster)
        self.copy(secret)
        for mode in ('light', 'dark'):
            self.look(mode)
            self.show()
            self.shot('kinds-' + mode)
            self.keys('gate b42')
            self.atspi('1 item')
            self.shot('text-in-image-' + mode)
            self.keys('-k', 'Escape')
        for size in ('640x480', '360x640'):
            subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', size], check=True)
            harness.pump(.5)
            self.show()
            self.keys('gate b42')
            self.atspi('1 item')
            self.shot('compact-' + size)
            self.keys('-k', 'Escape')
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1440x900'], check=True)
        self.look('light')


HELPER = '/opt/LumenClipboard.app/clipboard-preview'


@unittest.skipUnless(os.path.exists(HELPER), 'requires the clipboard helper')
class CameraPhotos(unittest.TestCase):
    """The picture of a camera lies as its sensor saw it. Exif says how it was held."""
    # For each way to hold it, what turns an upright picture into the stored one.
    STORED = {1: [], 2: ['-flop'], 3: ['-rotate', '180'], 4: ['-flip'], 5: ['-transpose'],
              6: ['-rotate', '-90'], 7: ['-transverse'], 8: ['-rotate', '90']}

    def photo(self, *edits, exif=b''):
        """A tall picture: red, green above blue, white."""
        jpeg = subprocess.check_output(['convert', '-size', '40x60', 'xc:red', 'xc:lime', '+append',
                                        '(', '-size', '40x60', 'xc:blue', 'xc:white', '+append', ')', '-append',
                                        *edits, '-sampling-factor', '4:4:4', '-quality', '95', 'jpeg:-'])
        marker = b'Exif\0\0' + exif
        return jpeg[:2] + b'\xff\xe1' + (len(marker)+2).to_bytes(2, 'big') + marker + jpeg[2:]

    @staticmethod
    def exif(held, order='big', count=1, at=8, kind=3):
        n = lambda value, size: value.to_bytes(size, order)
        return ((b'MM' if order == 'big' else b'II') + n(42, 2) + n(at, 4) + n(count, 2) +
                n(0x0112, 2) + n(kind, 2) + n(1, 4) + n(held, 2) + bytes(2) + bytes(4))

    def look(self, data, *task):
        """The size it says, the size it draws, and the colors of the four corners."""
        reply = subprocess.run([HELPER, 'image/jpeg', *task], input=data, stdout=subprocess.PIPE, timeout=5, check=True).stdout
        drawn = subprocess.check_output(['convert', 'png:-', '-depth', '8', 'ppm:-'], input=reply[8:])
        w, h, pixels = self.ppm(drawn)
        corner = lambda x, y: ''.join('1' if c > 128 else '0' for c in pixels[3*(y*w+x):3*(y*w+x)+3])
        return ([int.from_bytes(reply[i:i+4], sys.byteorder) for i in (0, 4)], (w, h),
                [corner(x, y) for y in (4, h-5) for x in (4, w-5)])

    @staticmethod
    def ppm(data):
        head, pixels = data.split(b'\n255\n', 1)
        _, w, h = head.split()
        return int(w), int(h), pixels

    UPRIGHT = ['100', '010', '001', '111']

    def test_every_way_to_hold_a_camera(self):
        for held, edits in self.STORED.items():
            for order in ('big', 'little'):
                photo = self.photo(*edits, exif=self.exif(held, order))
                with self.subTest(held=held, order=order):
                    self.assertEqual(self.look(photo), ([80, 120], (64, 96), self.UPRIGHT))
                    self.assertEqual(self.look(photo, 'stage'), ([80, 120], (80, 120), self.UPRIGHT))

    def test_what_a_photo_says_of_itself_is_not_trusted(self):
        good = self.exif(6)
        for exif in (b'', good[:8], good[:13], good[:20], b'MM' + good[2:4] + b'\xff'*4 + good[8:], b'XX' + good[2:],
                     self.exif(0), self.exif(9), self.exif(6, kind=4), self.exif(6, count=65535)[:15], self.exif(6, at=21),
                     bytes(range(256))*200):
            with self.subTest(exif=exif[:24]):
                self.assertEqual(self.look(self.photo(exif=exif))[1:], ((64, 96), self.UPRIGHT))


if __name__ == '__main__':
    unittest.main()
