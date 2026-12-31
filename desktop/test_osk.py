# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless Wayland session tests for LumenStep On-Screen Keyboard & Touchscreen."""
from __future__ import annotations

import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] == ['shell'])

import osk as osk_mod
from osk_engine import OSKEngine


class OSKUnitTests(unittest.TestCase):
    def _make_rig(self, *, personal=False, config_path=None, user_words_path=None):
        sent: list[dict] = []
        layers_sent: list[tuple] = []
        dic = MagicMock()
        dic.snapshot.return_value = {'enabled': True, 'state': 'idle'}
        clip = MagicMock()
        layers = SimpleNamespace(
            sizes={'HEADLESS-1': (1440, 900)},
            send=lambda kind, **kw: layers_sent.append((kind, kw)),
            panel=MagicMock(),
            dock=MagicMock(),
        )
        desktop = SimpleNamespace(
            layers=layers,
            dictation=dic,
            clipboard=clip,
            settings=SimpleNamespace(inputs=None, channel=None, quick_settings=None),
        )
        with tempfile.TemporaryDirectory() as tmp:
            rt = Path(tmp)
            engine = OSKEngine(
                aspell_path=None,
                user_words_path=user_words_path,
                personal=personal,
                load_aspell_async=False,
            )
            svc = osk_mod.OSKService(
                desktop,
                runtime=rt,
                personal=personal,
                config_path=config_path,
                spawn_helper=False,
                engine=engine,
            )
            svc._send_vkbd = lambda payload: (sent.append(payload), True)[1]
            return svc, sent, layers_sent, dic, clip, rt

    def test_prefs_persistence_and_permissions(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / 'osk.json'
            words = Path(tmp) / 'words.json'
            svc, _sent, _layers, _dic, _clip, _rt = self._make_rig(
                personal=True, config_path=cfg, user_words_path=words
            )
            svc.set_preference('osk.activation', 1)
            svc.set_preference('osk.panelButton', True)
            svc.set_preference('osk.swipe', False)
            automatic_options = ('adaptLayout', 'autoCaps', 'doubleSpace')
            for option in automatic_options:
                svc.set_preference(f'osk.{option}', 0)
            self.assertEqual(stat.S_IMODE(cfg.stat().st_mode), 0o600)
            restarted, *_ = self._make_rig(personal=True, config_path=cfg, user_words_path=words)
            self.assertEqual(restarted.prefs['activation'], 'touch')
            snapshot = restarted.snapshot()
            self.assertEqual(tuple(snapshot[key] for key in automatic_options), (0, 0, 0))
            self.assertTrue(snapshot['panelButton'])
            self.assertFalse(snapshot['swipe'])
            self.assertTrue(restarted.panel_button_visible())
            for option in automatic_options:
                restarted.set_preference(f'osk.{option}', 1)
            reopened, *_ = self._make_rig(personal=True, config_path=cfg, user_words_path=words)
            snapshot = reopened.snapshot()
            self.assertEqual(tuple(snapshot[key] for key in automatic_options), (1, 1, 1))
            # A file from before the choices were renamed.
            cfg.write_text(json.dumps({'activation': 'always'}))
            self.assertEqual(osk_mod.load_prefs(cfg)['activation'], 'touch')

            svc.engine.record_user_word('lumenstep')
            self.assertGreaterEqual(svc.engine.learned_word_count(), 1)
            msg = svc.set_preference('osk.clearWords', None)
            self.assertEqual(msg, 'Learned words cleared.')
            self.assertEqual(svc.engine.learned_word_count(), 0)

    def test_the_keyboard_comes_by_itself_only_with_nothing_to_type_on(self):
        with tempfile.TemporaryDirectory() as tmp:
            svc, _sent, _layers, _dic, _clip, _rt = self._make_rig()
            svc.runtime = Path(tmp)
            seq = [0]

            def computer(*, touched=False, **state):
                seq[0] += touched
                said = dict(has_touch=True, tablet_mode=False, typing_keyboards=1,
                            last_input='touch' if touched else 'pointer', touch_seq=seq[0])
                said.update(state)
                (svc.runtime / osk_mod.TABLET_STATE_FILE).write_text(json.dumps(said))
                svc._read_tablet_state()

            def field(active=True):
                svc._handle_helper_event({'type': 'ime', 'active': active, 'purpose': 0, 'hint': 0})
                if not active and svc._focus_timer:
                    osk_mod.GLib.source_remove(svc._focus_timer)
                    svc._finish_focus_loss()

            # No touchscreen: nothing shows, not the button either.
            computer(has_touch=False)
            field()
            self.assertEqual((svc.visible, svc.panel_button_visible(), svc.when_it_opens()),
                             (False, False, 'Opens only when you ask'))

            # A touchscreen beside a keyboard: a finger on a field brings nothing, the button does.
            computer(touched=True)
            self.assertEqual((svc.visible, svc.panel_button_visible(), svc.snapshot()['tabletMode']), (False, True, 0))
            svc.toggle()
            field(False)
            self.assertTrue(svc.visible, 'a keyboard that was asked for left with the field')
            svc.toggle()
            self.assertFalse(svc.visible)

            # Folded into a tablet: it comes with a field and goes with it.
            computer(tablet_mode=True, last_input='keyboard')
            self.assertEqual((svc.visible, svc.when_it_opens()), (False, 'Opens at a text field'))
            field()
            self.assertTrue(svc.visible)
            field(False)
            self.assertFalse(svc.visible)
            # Sent away, it stays away for this field and comes back at the next.
            field()
            svc.toggle()
            computer(tablet_mode=True, touched=True)
            self.assertFalse(svc.visible, 'a keyboard that was sent away came back to the same field')
            field(False)
            field()
            self.assertTrue(svc.visible)
            # Asked for where no field is, it stays until the keys fold back out.
            field(False)
            svc.toggle()
            self.assertTrue(svc.visible)
            computer()
            self.assertEqual((svc.visible, svc.manual_open), (False, False))

            # A tablet has no switch and no keys with letters, whatever buttons its case has.
            computer(typing_keyboards=0)
            field()
            self.assertEqual((svc.visible, svc.snapshot()['tabletMode']), (True, 1))
            # A compositor that does not count them says nothing about a tablet.
            said = dict(has_touch=True, tablet_mode=False, last_input='pointer', touch_seq=seq[0])
            (svc.runtime / osk_mod.TABLET_STATE_FILE).write_text(json.dumps(said))
            svc._read_tablet_state()
            self.assertFalse(svc.visible)

            # When I touch a text field: a finger brings it beside a keyboard, and a key sends it away.
            svc.set_preference('osk.activation', 'touch')
            self.assertEqual((svc.visible, svc.when_it_opens()), (False, 'Opens when you touch a text field'))
            computer(touched=True)
            self.assertTrue(svc.visible)
            computer(last_input='keyboard')
            self.assertFalse(svc.visible)

            # Only when I ask: not even folded.
            svc.set_preference('osk.activation', 'manual')
            computer(tablet_mode=True, touched=True)
            self.assertEqual((svc.visible, svc.when_it_opens()), (False, 'Opens only when you ask'))
            svc.toggle()
            self.assertTrue(svc.visible)

    def test_auto_show_password_and_terminal_policies(self):
        svc, sent, layers_sent, _dic, _clip, _rt = self._make_rig()
        self.assertFalse(svc.visible)

        # IME focus alone without touch/tablet does not auto-show in 'auto'.
        svc._handle_helper_event({'type': 'ime', 'active': True, 'purpose': 0, 'hint': 0})
        self.assertFalse(svc.visible)

        # Tablet mode brings OSK up automatically.
        svc.tablet_mode = True
        svc._evaluate_visibility()
        self.assertTrue(svc.visible)
        self.assertTrue(layers_sent and layers_sent[-1][0] == 'oskState' and layers_sent[-1][1]['present'] == 1)

        # Password field suppresses predictions, swipe, and word learning.
        svc._handle_helper_event({'type': 'ime', 'active': True, 'purpose': osk_mod.PURPOSE_PASSWORD, 'hint': 0})
        self.assertFalse(svc._predictions_active())
        p = svc.payload()
        self.assertEqual(p['sensitive'], 1)
        self.assertEqual(p['passwordDigits'], 1)
        self.assertEqual(p['swipeEnabled'], 0)
        self.assertEqual(p['candidates'], ['', '', ''])
        sent.clear()
        svc.handle_swipe(svc.engine.ideal_swipe_path('hello'))
        self.assertEqual(sent, [])

        # As real fields report themselves (measured): GTK and WebKit, Qt, and Qt's many-line text.
        for purpose, hint, hides in ((8, 0xc0, True), (0, 0xc0, True), (9, 0, True), (0, 0x207, False)):
            svc._handle_helper_event({'type': 'ime', 'active': True, 'purpose': purpose, 'hint': hint})
            self.assertEqual((svc.hides_text(), svc._predictions_active()), (hides, not hides))
            self.assertEqual(svc.payload()['passwordDigits'], int(hides and purpose != 9))
        # A code from another device: Return says Done, and sheets know that fingers will answer them.
        svc._handle_helper_event({'type': 'ime', 'active': True, 'purpose': osk_mod.PURPOSE_PIN, 'hint': 0xc0})
        self.assertEqual((svc.payload()['actionLabel'], svc.snapshot()['touch']), ('Done', 1))

        # Terminal shows the extra keys by itself and suppresses predictions.
        svc._handle_helper_event({'type': 'ime', 'active': True, 'purpose': osk_mod.PURPOSE_TERMINAL, 'hint': 0})
        self.assertTrue(svc._show_modifiers())
        self.assertFalse(svc._predictions_active())

        # Screen lock hides OSK and clears modifiers immediately.
        svc.ctrl_state = 1
        svc._set_locked(True)
        self.assertFalse(svc.visible)
        self.assertEqual(svc.ctrl_state, 0)

    def test_field_override_pin_privacy_and_focus_transitions(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / 'osk.json'
            config.write_text('{"auto_capitalize": false, "double_space_period": false}')
            svc, sent, layers, _dic, _clip, _rt = self._make_rig(personal=True, config_path=config)
            self.assertEqual((svc.snapshot()['adaptLayout'], svc.snapshot()['autoCaps'],
                              svc.snapshot()['doubleSpace']), (1, 0, 0))
            svc.set_preference('osk.autoCaps', True)
            svc.set_preference('osk.doubleSpace', True)
            self.assertTrue(osk_mod.load_prefs(config)['auto_caps'])
            svc.tablet_mode = True

            def field(purpose, **kwargs):
                svc._handle_helper_event(dict(type='ime', active=True, purpose=purpose, **kwargs))

            def choose(choice):
                svc.dispatch_native(dict(kind='oskChooseKeyboard', choice=choice,
                                         focusGeneration=svc.focus_generation))

            field(osk_mod.PURPOSE_URL)
            self.assertEqual(svc.payload()['keyboardMode'], 'url')
            choose('phone')
            self.assertEqual(svc.payload()['keyboardMode'], 'phone')
            field(osk_mod.PURPOSE_EMAIL, activated=False)
            self.assertEqual(svc.payload()['keyboardMode'], 'phone')
            old_field = svc.focus_generation
            self.assertEqual(osk_mod.load_prefs(config)['pinned_layout'], 'automatic')

            timers = SimpleNamespace(timeout_add=MagicMock(return_value=10), source_remove=MagicMock())
            with patch.object(osk_mod, 'GLib', timers), patch.object(svc, '_keep_words'):
                layers.clear()
                svc._handle_helper_event(dict(type='ime', active=False))
                svc.dispatch_native(dict(kind='oskKey', key='1'))
                self.assertTrue(svc.visible)
                self.assertFalse(sent)
                field(osk_mod.PURPOSE_URL)
                self.assertEqual(svc.payload()['keyboardMode'], 'url')
                self.assertTrue(all(data['present'] for _, data in layers))
                svc.dispatch_native(dict(kind='oskChooseKeyboard', choice='full', focusGeneration=old_field))
                self.assertEqual(svc.payload()['keyboardMode'], 'url')

                choose('numbers')
                svc.dispatch_native(dict(kind='oskPinKeyboard', focusGeneration=svc.focus_generation))
                self.assertEqual(osk_mod.load_prefs(config)['pinned_layout'], 'numbers')
                field(osk_mod.PURPOSE_PIN)
                self.assertEqual(svc.payload()['keyboardMode'], 'digits')
                choose('full')
                self.assertEqual(svc.payload()['keyboardMode'], 'full')
                self.assertFalse(svc.payload()['predictionsEnabled'])
                svc.dispatch_native(dict(kind='oskPinKeyboard', focusGeneration=svc.focus_generation))
                self.assertEqual(osk_mod.load_prefs(config)['pinned_layout'], 'numbers')
                self.assertEqual(svc.payload()['keyboardPinned'], 0)
                svc.hide(manual=True)
                field(osk_mod.PURPOSE_PIN)
                self.assertFalse(svc.visible)
                field(0, activated=True)  # Also covers batched deactivate/activate events.
                self.assertTrue(svc.visible)
                self.assertEqual(svc.payload()['keyboardMode'], 'numbers')
                choose('automatic')
                self.assertEqual(osk_mod.load_prefs(config)['pinned_layout'], 'automatic')
                svc.set_preference('osk.adaptLayout', False)
                self.assertEqual(svc.payload()['keyboardMode'], 'standard')

    def test_auto_caps_in_prose_and_double_space_without_predictions(self):
        svc, sent, _layers, _dic, _clip, _rt = self._make_rig()
        svc.prefs['predictions'] = False

        def field(purpose, hint):
            svc._handle_helper_event(dict(type='ime', active=True, purpose=purpose,
                                          hint=hint, activated=True))

        for purpose, hint in ((0, 0), (0, 512), (0, 0x204 | 0x80), (5, 4), (6, 4), (13, 512)):
            field(purpose, hint)
            self.assertEqual(svc.payload()['shift'], 0)
            svc.handle_key('a')
            self.assertEqual(sent[-1]['text'], 'a')

        field(0, 516)
        self.assertEqual(svc.payload()['shift'], 1)
        svc.handle_modifier('shift')
        svc.handle_key('a')
        self.assertEqual(sent[-1]['text'], 'a')
        svc.handle_key('.')
        svc.handle_key('x')
        self.assertEqual(sent[-1]['text'], 'x')
        svc.handle_key('.')
        svc.handle_key('space')
        svc.handle_key('b')
        self.assertEqual(sent[-1]['text'], 'B')
        svc.handle_key('space')
        svc.handle_key('space')
        self.assertEqual(sent[-1]['text'], '. ')
        self.assertEqual(svc.payload()['shift'], 1)
        svc.handle_modifier('shift', double=True)
        svc.handle_key('Return')
        self.assertEqual(svc.payload()['shift'], 2)
        svc.handle_key('c')
        self.assertEqual(sent[-1]['text'], 'C')
        svc.set_preference('osk.autoCaps', False)
        field(0, 4)
        self.assertEqual(svc.payload()['shift'], 0)
        svc.set_preference('osk.doubleSpace', False)
        svc.handle_key('d')
        sent.clear()
        svc.handle_key('space')
        svc.handle_key('space')
        self.assertEqual(sent, [{'cmd': 'text', 'text': ' '}] * 2)
        svc.set_preference('osk.doubleSpace', True)
        svc.handle_key('e')
        svc.handle_key('space')
        svc.handle_key('space')
        self.assertEqual(sent[-1], {'cmd': 'replace', 'bs': 1, 'text': '. '})

    def test_tap_autocorrect_undo_swipe_and_super_double_tap(self):
        svc, sent, _layers, dic, clip, _rt = self._make_rig()
        svc.show(manual=True)
        svc._handle_helper_event({'type': 'ime', 'active': True, 'purpose': 0, 'hint': 0})
        svc.shift_state = 0

        # Typo "teh " auto-corrects to "the ", Backspace reverts to "teh ".
        for ch in 'teh':
            svc.handle_key(ch)
        sent.clear()
        svc.handle_key('space')
        self.assertEqual(
            sent,
            [
                {'cmd': 'key', 'key': 'BackSpace', 'mods': 0},
                {'cmd': 'key', 'key': 'BackSpace', 'mods': 0},
                {'cmd': 'key', 'key': 'BackSpace', 'mods': 0},
                {'cmd': 'text', 'text': 'the'},
                {'cmd': 'text', 'text': ' '},
            ],
        )
        sent.clear()
        svc.handle_key('BackSpace')
        self.assertEqual(
            sent,
            [
                {'cmd': 'key', 'key': 'BackSpace', 'mods': 0},
                {'cmd': 'key', 'key': 'BackSpace', 'mods': 0},
                {'cmd': 'key', 'key': 'BackSpace', 'mods': 0},
                {'cmd': 'key', 'key': 'BackSpace', 'mods': 0},
                {'cmd': 'text', 'text': 'teh '},
            ],
        )

        # Swipe commits top word.
        sent.clear()
        svc.handle_swipe(svc.engine.ideal_swipe_path('hello'))
        self.assertTrue(any(c.get('cmd') == 'swipe' and 'hello' in c.get('text', '').lower() for c in sent), sent)

        # Second tap on latched Super sends bare Super_L (All Apps).
        sent.clear()
        svc.handle_modifier('super')
        self.assertEqual(svc.super_state, 1)
        svc.handle_modifier('super')
        self.assertEqual(svc.super_state, 0)
        self.assertEqual(sent, [{'cmd': 'key', 'key': 'Super_L', 'mods': 0}])

        # Dictation and Clipboard actions call shell controllers cleanly.
        svc.dispatch_native({'kind': 'oskDictation'})
        dic.toggle.assert_called_once()
        svc.dispatch_native({'kind': 'oskClipboard'})
        clip.show.assert_called_once()

    def test_swipe_undo_is_one_unmodified_backspace_in_the_same_field(self):
        svc, sent, _layers, _dic, _clip, _rt = self._make_rig()
        svc.show(manual=True)
        svc._handle_helper_event({'type': 'ime', 'active': True, 'serial': 42})
        hello = svc.engine.ideal_swipe_path('hello')
        svc.handle_swipe(hello)
        svc.handle_key('BackSpace')
        svc.handle_key('BackSpace')
        self.assertEqual(sent[-2:], [
            {'cmd': 'undoSwipe', 'focus': 42},
            {'cmd': 'key', 'key': 'BackSpace', 'mods': 0},
        ])

        svc.handle_swipe(hello)
        svc.handle_swipe(hello)
        svc.handle_key('BackSpace')
        self.assertTrue(svc.last_word_auto_space)
        svc._handle_helper_event({'type': 'swipeFallback', 'focus': 42})
        self.assertFalse(svc.last_word_auto_space)
        self.assertFalse(svc.prev_word)

        for intervening in (
            lambda: svc.handle_key('x'),
            lambda: svc.dispatch_native({'kind': 'oskCursorMove', 'delta': -1}),
            lambda: (svc.hide(), svc.show()),
            lambda: svc._handle_helper_event(
                {'type': 'ime', 'active': True, 'activated': True, 'serial': 43}),
        ):
            svc.handle_swipe(hello)
            intervening()
            svc.handle_key('BackSpace')
            self.assertEqual(sent[-1], {'cmd': 'key', 'key': 'BackSpace', 'mods': 0})

        svc.handle_swipe(hello)
        svc.handle_key('BackSpace', mods=osk_mod.MOD_BITS['ctrl'])
        self.assertEqual(sent[-1], {'cmd': 'key', 'key': 'BackSpace', 'mods': 4})
        svc.handle_swipe(hello)
        old_focus = svc.focus_generation
        svc._handle_helper_event({'type': 'ime', 'active': True, 'purpose': 9, 'serial': 44})
        sent.clear()
        svc.dispatch_native({'kind': 'oskSwipe', 'points': hello, 'focusGeneration': old_focus})
        svc.handle_swipe(hello)
        svc.handle_key('BackSpace')
        self.assertEqual(sent, [{'cmd': 'key', 'key': 'BackSpace', 'mods': 0}])

    def test_glide_after_a_space_adds_no_second_one(self):
        svc, _sent, _layers, _dic, _clip, _rt = self._make_rig()
        del svc._send_vkbd
        written = []
        svc._proc = SimpleNamespace(stdin=SimpleNamespace(
            write=lambda data: written.append(json.loads(data)), flush=lambda: None))
        svc.show(manual=True)
        svc.shift_state = 0
        hello = svc.engine.ideal_swipe_path('hello')
        for ch in 'say':
            svc.handle_key(ch)
        svc.handle_key('space')
        written.clear()
        svc.handle_swipe(hello)
        svc.handle_swipe(hello)
        self.assertEqual([c['text'] for c in written], ['hello', ' hello'])
        svc._proc = None

    def test_glide_is_read_against_the_keys_on_screen(self):
        svc, sent, _layers, _dic, _clip, _rt = self._make_rig()
        svc.show(manual=True)
        svc.shift_state = 0
        # Keys drawn elsewhere than the built-in map has them, as in the wide layout.
        drawn = {ch: [x * .85 + .02, y] for ch, (x, y) in svc.engine.coords.items()}
        svc.dispatch_native({'kind': 'oskGeometry', 'layout': 'us', 'keys': drawn})
        for word in ('hello', 'people', 'world', 'keyboard'):
            path = [list(p) for p in svc.engine.ideal_swipe_path(word, 24)]
            sent.clear()
            svc.dispatch_native({'kind': 'oskSwipe', 'points': path})
            self.assertEqual(sent[-1]['text'].strip(), word)
        self.assertEqual(svc.engine.coords['p'], tuple(drawn['p']))

    def test_words_are_held_only_while_the_keyboard_is_in_use(self):
        with tempfile.TemporaryDirectory() as tmp:
            svc, _sent, _layers, _dic, _clip, _rt = self._make_rig(
                personal=True, config_path=Path(tmp) / 'osk.json', user_words_path=Path(tmp) / 'words.json')
            engine = svc.engine
            timers = {}
            fake = SimpleNamespace(
                timeout_add_seconds=lambda seconds, call: timers.update({len(timers) + 1: (seconds, call)}) or len(timers),
                source_remove=lambda timer: timers.pop(timer))
            with patch.object(osk_mod, 'GLib', fake):
                self.assertFalse(engine.words)
                engine.record_user_word('lumenwort')
                self.assertFalse(engine.words, 'learning a word read all of them')
                svc.show()
                self.assertIn('the', engine.words)
                self.assertIn('lumenwort', engine.predict_tap('lumenw')[0])
                svc.hide()
                [(seconds, release)] = timers.values()
                self.assertEqual(seconds, osk_mod.WORDS_KEPT_SECONDS)
                svc.show()
                self.assertFalse(timers, 'the words would go while the keyboard shows')
                svc.hide()
                self.assertFalse(release())
                self.assertFalse(engine.words or engine.by_prefix or engine.bigrams)
                svc.show()
                self.assertIn('lumenwort', engine.predict_tap('lumenw')[0])
                svc.shutdown()

    def test_a_late_word_list_is_dropped(self):
        engine = OSKEngine(aspell_path=None)
        engine.load()
        late = engine._loads
        engine.release()
        with patch('osk_engine._decode_aspell_cwl', return_value=['zyzzyva'] * 3):
            engine._merge_aspell(Path('/none'), late)
            self.assertFalse(engine.words)
            engine.load()
            engine._merge_aspell(Path('/none'), engine._loads)
        self.assertIn('zyzzyva', engine.words)


def _run_shell_integration():
    import gi
    import socket
    gi.require_version('Gio', '2.0')
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gtk
    import shell

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    shots = Path('/shots')
    session = Path(os.environ['LUMEN_RUN'])
    assert session != runtime
    ar_file = session / 'lumen-autorotate-test.json'
    ar_file.write_text(json.dumps({'available': True, 'orientation': 'normal', 'immediate': True}), encoding='utf-8')

    def pump(seconds: float = 0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while Gtk.events_pending():
                Gtk.main_iteration_do(False)
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.02)
        if cond is not None:
            raise AssertionError('Timed out waiting for condition')

    def capture(filename: str, delay: float = 0.35):
        if delay > 0:
            pump(delay)
        subprocess.run(['grim', str(shots / filename)], check=True)

    def tablet_cmd(payload: dict):
        sock_path = runtime / 'lumen-tablet.sock'
        if not sock_path.is_socket():
            return False
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(1.0)
            s.connect(str(sock_path))
            s.sendall((json.dumps(payload) + '\n').encode('utf-8'))
        return True

    desktop = shell.Desktop()
    pump(4.0, lambda: bool(desktop.layers and desktop.layers.sizes))
    out_name = next(iter(desktop.layers.sizes))
    pump(0.4)

    # 1. Convertible tablet-mode switch & docked OSK in Landscape Light.
    tablet_cmd({'cmd': 'set_tablet_mode', 'enabled': True, 'has_touch': True})
    pump(3, lambda: desktop.osk.tablet_mode)
    desktop.osk.show(manual=True)
    pump(0.6)
    assert desktop.osk.visible
    capture('osk-landscape-light.png')

    from testpointer import virtual_pointer as _virtual_pointer

    # 2. Mid-swipe glide trail across letter grid (pointer drag on OSK surface: h -> e -> l -> o).
    # The coordinates in this fixture are relative to a keyboard flush with
    # the bottom of the screen. In tablet mode it clears the navigation handle.
    import dock_place

    def vp_move(x, y):
        move(x, y - dock_place.CHEVRON)

    vp_sock, move, vp_button = _virtual_pointer(1440, 900)
    try:
        vp_move(755, 769)
        pump(0.1)
        vp_button(True)
        for px, py in ((755, 769), (392, 717), (1073, 769), (1028, 717)):
            vp_move(px, py)
            pump(0.05)
        capture('osk-swipe-trail-light.png', delay=0.02)
        vp_button(False)
        pump(0.4)

        # A long wandering glide is still one word, not more than one event can carry.
        events = []
        receive = desktop.osk.dispatch_native
        desktop.osk.dispatch_native = lambda message: (events.append(message), receive(message))
        generation = desktop.layers.generation
        vp_move(200, 761)
        pump(0.1)
        vp_button(True)
        for i in range(500):
            vp_move(200 + i * 37 % 900, 709 + i % 3 * 52)
            if i % 10 == 0:
                pump(0.01)
        vp_button(False)
        pump(1, lambda: any(e['kind'] == 'oskSwipe' for e in events) or desktop.layers.generation != generation)
        assert desktop.layers.generation == generation, 'The shell restarted'
        points = next(e['points'] for e in events if e['kind'] == 'oskSwipe')
        assert 2 <= len(points) <= 96, len(points)

        # Backspace is held while the keyboard goes away. The finger never comes up in that window.
        vp_move(1250, 709)
        pump(0.1)
        vp_button(True)
        pump(2, lambda: sum(e.get('key') == 'BackSpace' for e in events) > 4)
        desktop.osk.hide(manual=False)
        pump(0.3)
        held = len(events)
        pump(0.5)
        vp_button(False)
        assert len(events) == held, 'Backspace went on without a keyboard'
        desktop.osk.show(manual=True)
        pump(0.6)

        # Keys in each distinct layout produce the visible digit, operator or letter.
        for purpose, app, mode, x, y, wanted in (
            (9, '', 'digits', 545, 709, '1'),
            (3, '', 'numbers', 545, 709, '7'),
            (4, '', 'phone', 545, 709, '1'),
            (0, 'LumenCalculator', 'calculator', 798, 709, '/'),
            (6, '', 'email', 191, 709, 'q'),
            (5, '', 'url', 191, 709, 'q'),
            (13, '', 'full', 191, 657, '1'),
            (0, '', 'standard', 191, 709, 'q'),
        ):
            desktop.osk.active_app = app
            desktop.osk._handle_helper_event({'type': 'ime', 'active': False})
            desktop.osk._handle_helper_event({'type': 'ime', 'active': True, 'purpose': purpose, 'hint': 0})
            pump(0.5)
            assert desktop.osk.payload()['keyboardMode'] == mode
            capture(f'osk-{mode}-light.png')
            events.clear()
            vp_move(x, y)
            pump(0.1)
            vp_button(True)
            pump(0.05)
            vp_button(False)
            pump(0.3)
            keys = [str(e.get('key') or '') for e in events if e.get('key')]
            assert keys == [wanted], (mode, events)
        # Open and select a layout from the fixed toolbar button.
        def click(x, y, *, settle=0.2):
            vp_move(x, y)
            pump(0.08)
            vp_button(True)
            pump(0.05)
            vp_button(False)
            pump(settle)

        click(274, 664)
        capture('osk-layout-chooser-light.png')
        click(900, 761)
        assert desktop.osk.payload()['keyboardMode'] == 'phone'
        click(274, 664)
        click(900, 865)
        assert desktop.osk.payload()['keyboardPinned']
        click(274, 664)
        click(900, 865)
        assert not desktop.osk.payload()['keyboardPinned']
        click(274, 664)
        click(400, 709)
        assert desktop.osk.payload()['keyboardMode'] == 'standard'
        desktop.osk.dispatch_native = receive

        # 3. Emoji & Symbols picker.
        # Toolbar emoji button is 2nd icon from left inside centered 1180px grid (x0=130).
        vp_move(191, 664)
        pump(0.1)
        vp_button(True)
        pump(0.05)
        vp_button(False)
        pump(0.5)
        capture('osk-emoji-light.png')
        # Emoji height is ~300px (y0=600); toolbar mid y is ~622.
        vp_move(191, 622)
        pump(0.1)
        vp_button(True)
        pump(0.05)
        vp_button(False)  # back to alpha
        pump(0.4)
    finally:
        vp_sock.close()

    # Verify the compositor's real field metadata and that the key reaches its destination.
    tablet_cmd({'cmd': 'set_tablet_mode', 'enabled': False, 'has_touch': True})
    pump(3, lambda: not desktop.osk.as_tablet() and not desktop.osk.visible)
    fixture = Gtk.Window(title='Keyboard fields')
    contents = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
    fixture.add(contents)
    entries = []
    for purpose in (Gtk.InputPurpose.PIN, Gtk.InputPurpose.EMAIL, Gtk.InputPurpose.PHONE,
                    Gtk.InputPurpose.PASSWORD, Gtk.InputPurpose.FREE_FORM):
        entry = Gtk.Entry()
        entry.set_input_purpose(purpose)
        if purpose in (Gtk.InputPurpose.PIN, Gtk.InputPurpose.PASSWORD):
            entry.set_visibility(False)
        contents.pack_start(entry, True, True, 0)
        entries.append(entry)
    fixture.show_all()
    fixture.present()
    entries[0].grab_focus()
    pump(3, lambda: desktop.osk.ime_active and desktop.osk.ime_purpose == osk_mod.PURPOSE_PIN)
    assert not desktop.osk.visible
    tablet_cmd({'cmd': 'set_tablet_mode', 'enabled': True, 'has_touch': True})
    pump(3, lambda: desktop.osk.visible and not desktop.osk.manual_open)
    assert desktop.osk.payload()['keyboardMode'] == 'digits'
    vp_sock, move, vp_button = _virtual_pointer(1440, 900)
    layers_send = desktop.layers.send
    states = []

    def track_layers(kind, *args, **fields):
        if kind == 'oskState':
            states.append(fields['present'])
        return layers_send(kind, *args, **fields)

    desktop.layers.send = track_layers
    try:
        for entry, mode, x, y, text in (
            (entries[0], 'digits', 545, 709, '1'),
            (entries[1], 'email', 191, 709, 'q'),
            (entries[2], 'phone', 545, 709, '1'),
        ):
            entry.grab_focus()
            pump(3.0, lambda: desktop.osk.payload()['keyboardMode'] == mode)
            pump(0.25)
            click(x, y)
            pump(2.0, lambda: entry.get_text() == text)
            assert entry.has_focus(), mode
            if mode == 'digits':
                click(274, 664)
                click(900, 709)  # Standard, even on a PIN field
                pump(2.0, lambda: desktop.osk.payload()['keyboardMode'] == 'standard')
                assert desktop.osk.payload()['sensitive'] and not desktop.osk.payload()['predictionsEnabled']
                assert entry.has_focus()
        assert states and all(states), 'the on-screen keyboard disappeared during a field switch'

        # Settings applies to the current field, with no need to leave or reopen it.
        settings = desktop.settings
        settings.dispatch(settings.channel, ['osk.adaptLayout', 0])
        pump(3.0, lambda: desktop.osk.payload()['keyboardMode'] == 'standard')
        capture('osk-phone-adaptation-off-light.png')
        settings.dispatch(settings.channel, ['osk.adaptLayout', 1])
        pump(3.0, lambda: desktop.osk.payload()['keyboardMode'] == 'phone')
        settings.dispatch(settings.channel, ['osk.activation', 2])
        pump(3.0, lambda: not desktop.osk.visible)
        settings.dispatch(settings.channel, ['osk.activation', 0])
        pump(3.0, lambda: desktop.osk.visible)
        assert entries[2].has_focus()

        password = entries[3]
        password.grab_focus()
        pump(3, lambda: desktop.osk.payload()['passwordDigits'])
        capture('osk-password-light.png')
        click(185, 813)  # Shift
        assert desktop.osk.payload()['shift']
        click(192, 657)  # 1 stays a digit with Shift on
        click(1252, 657)  # 0
        click(191, 709)  # q, from the unchanged letter row
        pump(2, lambda: password.get_text() == '10q')
        assert password.has_focus()
        assert not desktop.osk.payload()['predictionsEnabled']
        with patch.object(desktop.osk, '_layouts', return_value=[('us', 'English (US)'), ('fr', 'French')]):
            desktop.osk.dispatch_native({'kind': 'oskCycleLayout'})
            pump(0.35)
            click(192, 657)
            click(191, 709)
            pump(2, lambda: password.get_text() == '10q1a')
            desktop.osk.dispatch_native({'kind': 'oskSetFloat', 'floating': True})
            capture('osk-password-compact-light.png')
            desktop.osk.dispatch_native({'kind': 'oskCycleLayout'})
        desktop.osk.dispatch_native({'kind': 'oskSetFloat', 'floating': False})
        pump(0.35)
        # Lock state belongs to the private session, even with the field still active.
        marker = session / 'locked'
        marker.touch()
        pump(3, lambda: desktop.osk.locked and not desktop.osk.visible)
        marker.unlink()
        pump(3, lambda: not desktop.osk.locked)
        desktop.osk.show(manual=True)

        entry = entries[4]
        entry.grab_focus()
        pump(3, lambda: desktop.osk.ime_purpose == 0 and desktop.osk.visible)

        def swipe_hello():
            vp_move(755, 769)
            pump(0.08)
            vp_button(True)
            for x, y in ((392, 717), (1073, 769), (1028, 717)):
                vp_move(x, y)
                pump(0.05)
            vp_button(False)

        desktop.osk.handle_text('Café ')
        pump(2, lambda: entry.get_text() == 'Café ')
        swipe_hello()
        pump(2, lambda: entry.get_text().lower() == 'café hello')
        click(1250, 709)
        pump(2, lambda: entry.get_text() == 'Café ')

        # Two consecutive swipes share one separator. The second owns it.
        swipe_hello()
        pump(2, lambda: entry.get_text().lower() == 'café hello')
        swipe_hello()
        pump(2, lambda: entry.get_text().lower() == 'café hello hello')
        capture('osk-swipe-undo-before.png')
        click(1250, 709)
        pump(2, lambda: entry.get_text().lower() == 'café hello')
        capture('osk-swipe-undo-after.png')

        # Only the two explicit Space taps count, and the next glide uses
        # the space after the period as its separator.
        swipe_hello()
        pump(2, lambda: entry.get_text().lower() == 'café hello hello')
        click(720, 865, settle=0.05)
        click(720, 865)
        capture('osk-glide-period.png')
        assert entry.get_text().lower() == 'café hello hello. ', repr(entry.get_text())

        # Move with actual keys in the focused application, then return to the suffix.
        swipe_hello()
        pump(2, lambda: entry.get_text().lower().endswith('hello. hello'))
        end = entry.get_position()
        for key, position in (('Left', end - 1), ('Right', end)):
            subprocess.run(['/opt/lumen/lumen-vkbd', '--type'],
                           input=json.dumps({'cmd': 'key', 'key': key}) + '\n', text=True, check=True)
            pump(2, lambda: entry.get_position() == position)
        before = entry.get_text()
        click(1250, 709)
        assert entry.get_text() == before[:-1], (before, entry.get_text(), entry.get_position())

        desktop.osk.handle_text(' ')
        pump(2, lambda: entry.get_text().endswith(' '))
        swipe_hello()
        pump(2, lambda: entry.get_text().lower().endswith(' hello'))
        before = entry.get_text()
        subprocess.run(['/opt/lumen/lumen-vkbd', '--type'],
                       input='{"cmd":"text","text":"x"}\n', text=True, check=True)
        pump(2, lambda: entry.get_text() == before + 'x')
        click(1250, 709)
        assert entry.get_text() == before

        # A swipe in this field cannot turn Backspace into a multi-character edit in a PIN.
        swipe_hello()
        pump(2, lambda: entry.get_text() != before)
        entries[0].grab_focus()
        pump(3, lambda: desktop.osk.payload()['keyboardMode'] == 'digits')
        assert entries[0].get_text() == '1'
        desktop.osk.handle_key('BackSpace')
        pump(2, lambda: entries[0].get_text() == '')

    finally:
        desktop.layers.send = layers_send
        vp_sock.close()
        fixture.destroy()
        pump(0.3)

    # 4. The row of extra keys in Dark appearance.
    desktop.osk.modifiers_override = True
    desktop.osk.ctrl_state = 1
    desktop.osk.push_state()
    desktop.toggle_scheme()
    pump(0.6)
    capture('osk-terminal-modifiers-dark.png')
    desktop.toggle_scheme()
    desktop.osk.modifiers_override = False
    desktop.osk.ctrl_state = 0
    desktop.osk.push_state()
    pump(0.5)

    # 5. Voice Dictation green Privacy Pill on toolbar.
    orig_snap = desktop.dictation.snapshot
    desktop.dictation.snapshot = lambda: dict(orig_snap(), enabled=1, state='listening')
    desktop.osk.on_dictation_changed()
    pump(0.5)
    capture('osk-dictation-pill-light.png')
    desktop.dictation.snapshot = orig_snap
    desktop.osk.on_dictation_changed()
    pump(0.4)

    # 6. Quick Settings Keyboard sub-area alongside OSK.
    qs = desktop.settings.quick_settings
    qs.toggle_native(desktop.layers, out_name, 1440 - 135)
    pump(2.0, lambda: qs.is_open())
    qs.open_subarea('keyboard')
    pump(0.6)
    capture('osk-quick-settings-light.png')
    qs.hide()
    pump(1.5, lambda: not qs.is_open())

    # 7. Floating mini-keyboard mode.
    desktop.osk.dispatch_native({'kind': 'oskSetFloat', 'floating': True, 'x': 486, 'y': 280})
    pump(0.6)
    capture('osk-floating-light.png')

    def move_handle(width, height, start, end):
        sock, move, button = _virtual_pointer(width, height)
        try:
            move(*start)
            pump(.1)
            button(True)
            pump(.1)
            for i in range(1, 5):
                move(*(a + (b - a) * i / 4 for a, b in zip(start, end)))
                pump(.1)
            button(False)
            pump(.4)
        finally:
            sock.close()
        return desktop.osk.prefs['float_x'], desktop.osk.prefs['float_y']

    # Pointer coordinates change with the layer. Move across the future
    # portrait edge so a missed resize would leave the handle unreachable.
    moved = move_handle(1440, 900, (720, 584), (1120, 624))
    assert moved == (886, 320), moved

    # 8. Auto-rotation: Landscape 1440x900 -> Portrait 900x1440 (90°).
    ar_file.write_text(json.dumps({'available': True, 'orientation': 'left-up', 'immediate': True}), encoding='utf-8')
    pump(5.0, lambda: desktop.layers.sizes.get(out_name) == (900, 1440))
    desktop.osk.push_state()
    pump(0.7)
    capture('osk-floating-portrait.png')
    # The 468-wide keyboard now sits eight points from the right edge.
    moved = move_handle(900, 1440, (658, 624), (578, 544))
    assert moved == (344, 240), moved
    desktop.osk.dispatch_native({'kind': 'oskSetFloat', 'floating': False})
    pump(0.5)
    capture('osk-portrait-light.png')

    # Restore landscape and verify Reduced Motion stillness.
    ar_file.write_text(json.dumps({'available': True, 'orientation': 'normal', 'immediate': True}), encoding='utf-8')
    pump(4.0, lambda: desktop.layers.sizes.get(out_name) == (1440, 900))
    os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
    try:
        desktop.osk.ctrl_state = 1
        desktop.osk.push_state()
        pump(0.25)
        capture('osk-rm-1.png')
        capture('osk-rm-2.png')
        # Compare the OSK region (exclude Editor's blinking text caret in the upper window).
        diff = subprocess.run(
            ['compare', '-metric', 'AE',
             f'{shots}/osk-rm-1.png[1440x300+0+600]',
             f'{shots}/osk-rm-2.png[1440x300+0+600]', 'null:'],
            capture_output=True, text=True,
        ).stderr.split()[0]
        assert float(diff) == 0, f'{diff} pixels moved under LUMEN_REDUCED_MOTION=YES'
        (shots / 'osk-rm-1.png').unlink(missing_ok=True)
        (shots / 'osk-rm-2.png').unlink(missing_ok=True)
    finally:
        os.environ.pop('LUMEN_REDUCED_MOTION', None)

    # What the compositor says of the keys: unfolded beside them, then a tablet that has none.
    tablet_cmd({'cmd': 'set_tablet_mode', 'enabled': False, 'has_touch': True})
    pump(3.0, lambda: desktop.osk.typing_keyboards == 1 and not desktop.osk.tablet_mode)
    assert not desktop.osk.as_tablet() and not desktop.osk.manual_open, 'unfolded, it still counts as a tablet'
    assert not desktop.osk.visible and desktop.osk.panel_button_visible()
    tablet_cmd({'cmd': 'set_tablet_mode', 'enabled': False, 'has_touch': True, 'keyboard': False})
    pump(3.0, lambda: desktop.osk.as_tablet())
    assert desktop.osk.typing_keyboards == 0 and desktop.osk.when_it_opens() == 'Opens at a text field'

    desktop.osk.hide(manual=True)
    pump(0.4)
    print('OSK headless Wayland checks passed:', out_name)


if __name__ == '__main__':
    if sys.argv[1:2] == ['shell']:
        _run_shell_integration()
    else:
        unittest.main(argv=[sys.argv[0], *sys.argv[1:]])
