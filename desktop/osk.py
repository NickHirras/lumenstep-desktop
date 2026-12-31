# SPDX-License-Identifier: GPL-2.0-or-later
"""On-Screen Keyboard coordinator bridging lumen-vkbd, tablet state, predictions, and AppKit UI."""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time

try:
    from gi.repository import Gio, GLib
except (ImportError, ValueError):  # pragma: no cover - pure unit tests
    Gio = GLib = None

from osk_engine import OSKEngine, default_user_words_path
import resident

PREF_FILENAME = 'lumenstep-osk.json'
WORDS_KEPT_SECONDS = 300    # after the keyboard hides
TABLET_STATE_FILE = 'lumen-tablet-state.json'
TABLET_SOCK_FILE = 'lumen-tablet.sock'
ACTIVE_APP_FILE = 'lumen-active'
# auto: at a text field while there is no keyboard to type on. touch: also after a finger touched
# the field, with a keyboard there. manual: only when asked.
ACTIVATION_MODES = ('auto', 'touch', 'manual')
ACTIVATION_LABELS = ('Automatically', 'When I touch a text field', 'Only when I ask')
ACTIVATION_BEFORE = {'always': 'touch'}    # what an older file says
MODIFIER_ROW_MODES = ('auto', 'always', 'manual')
MODIFIER_ROW_LABELS = ('Automatic (Terminal and code)', 'Always shown', 'Hidden until toggled')
TERMINAL_APPS = frozenset({
    'LumenTerminal', 'lumen-terminal', 'foot', 'xterm', 'kitty', 'alacritty',
    'org.gnome.Terminal', 'ProjectCenter', 'lumen-projectcenter',
})
# content_purpose and content_hint of zwp_text_input_v3, as the protocol numbers them
PURPOSE_DIGITS = 2
PURPOSE_NUMBER = 3
PURPOSE_PHONE = 4
PURPOSE_URL = 5
PURPOSE_EMAIL = 6
PURPOSE_PASSWORD = 8
PURPOSE_PIN = 9
PURPOSE_TERMINAL = 13
HINT_AUTO_CAPITALIZATION = 4
FOCUS_SETTLE_MS = 80
KEYBOARD_MODES = ('automatic', 'standard', 'numbers', 'phone', 'calculator', 'full', 'symbols')
PURPOSE_LAYOUTS = {
    PURPOSE_DIGITS: 'digits', PURPOSE_PIN: 'digits', PURPOSE_NUMBER: 'numbers',
    PURPOSE_PHONE: 'phone', PURPOSE_EMAIL: 'email', PURPOSE_URL: 'url',
}
HINT_HIDDEN_TEXT = 0x40
HINT_SENSITIVE_DATA = 0x80

KEYSYM_MAP: dict[str, str] = {
    'Escape': 'Escape',
    'Tab': 'Tab',
    'Return': 'Return',
    'BackSpace': 'BackSpace',
    'Delete': 'Delete',
    'space': 'space',
    'Left': 'Left',
    'Right': 'Right',
    'Up': 'Up',
    'Down': 'Down',
    'Home': 'Home',
    'End': 'End',
    'Page_Up': 'Prior',
    'Page_Down': 'Next',
    'Super_L': 'Super_L',
    'F1': 'F1', 'F2': 'F2', 'F3': 'F3', 'F4': 'F4',
    'F5': 'F5', 'F6': 'F6', 'F7': 'F7', 'F8': 'F8',
    'F9': 'F9', 'F10': 'F10', 'F11': 'F11', 'F12': 'F12',
}
MOD_BITS = {'shift': 1, 'caps': 2, 'ctrl': 4, 'alt': 8, 'super': 64}
VKBD_CANDIDATES = (
    Path('/usr/lib/lumenstep/opt/lumen/lumen-vkbd'),
    Path('/opt/lumen/lumen-vkbd'),
    Path(__file__).with_name('lumen-vkbd'),
)


def default_config_path() -> Path:
    xdg = (os.environ.get('XDG_CONFIG_HOME') or '').strip()
    base = Path(xdg) if xdg.startswith('/') else Path.home() / '.config'
    return base / PREF_FILENAME


DEFAULT_PREFS: dict = {
    'activation': 'auto',
    'panel_button': False,
    'back_both': False,
    'swipe': True,
    'predictions': True,
    'auto_correct': True,
    'adapt_layout': True,
    'auto_caps': True,
    'double_space': True,
    'pinned_layout': 'automatic',
    'modifier_row': 'auto',
    'floating': False,
    'float_x': 40,
    'float_y': 40,
}


def load_prefs(path: Path | None) -> dict:
    prefs = dict(DEFAULT_PREFS)
    if path is None or not path.is_file():
        return prefs
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return prefs
    if not isinstance(raw, dict):
        return prefs
    activation = ACTIVATION_BEFORE.get(raw.get('activation'), raw.get('activation'))
    if activation in ACTIVATION_MODES:
        prefs['activation'] = activation
    if raw.get('modifier_row') in MODIFIER_ROW_MODES:
        prefs['modifier_row'] = raw['modifier_row']
    for k in ('back_both', 'panel_button', 'swipe', 'predictions', 'auto_correct',
              'adapt_layout', 'auto_caps', 'double_space', 'floating'):
        if isinstance(raw.get(k), bool):
            prefs[k] = raw[k]
    for key, old in (('auto_caps', 'auto_capitalize'), ('double_space', 'double_space_period')):
        if key not in raw and isinstance(raw.get(old), bool):
            prefs[key] = raw[old]
    if raw.get('pinned_layout') in KEYBOARD_MODES:
        prefs['pinned_layout'] = raw['pinned_layout']
    for k in ('float_x', 'float_y'):
        if isinstance(raw.get(k), (int, float)):
            prefs[k] = int(raw[k])
    return prefs


def save_prefs(prefs: dict, path: Path) -> bool:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        payload = json.dumps({k: prefs.get(k, DEFAULT_PREFS[k]) for k in DEFAULT_PREFS}, indent=2) + '\n'
        fd, tmp_name = tempfile.mkstemp(prefix='.osk-', suffix='.tmp', dir=str(path.parent))
        try:
            with os.fdopen(fd, 'w', encoding='utf-8') as handle:
                handle.write(payload)
            os.chmod(tmp_name, 0o600)
            os.replace(tmp_name, path)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
        return True
    except OSError:
        return False


def find_vkbd_binary() -> str | None:
    for cand in VKBD_CANDIDATES:
        if cand.is_file() and os.access(cand, os.X_OK):
            return str(cand)
    return shutil.which('lumen-vkbd')


class OSKService:
    """Coordinates native On-Screen Keyboard state, input injection, and predictions."""

    def __init__(
        self,
        desktop,
        *,
        runtime: Path | None = None,
        personal: bool = False,
        config_path: Path | None = None,
        user_words_path: Path | None = None,
        spawn_helper: bool = True,
        engine: OSKEngine | None = None,
    ) -> None:
        self.desktop = desktop
        # labwc publishes tablet state, its socket and focus beside the Wayland
        # socket. The installed shell keeps its lock marker in a private subdirectory.
        self.runtime = Path(runtime) if runtime is not None else Path(os.environ['XDG_RUNTIME_DIR'])
        self.lock_path = getattr(desktop, 'lock_path', self.runtime / 'locked')
        self.personal = bool(personal)
        self.config_path = (
            Path(config_path) if config_path is not None else (default_config_path() if self.personal else None)
        )
        self.prefs = load_prefs(self.config_path)
        self.layout_index = 0
        self.engine = engine if engine is not None else OSKEngine(
            user_words_path=user_words_path or (default_user_words_path() if self.personal else None),
            personal=self.personal,
            layout=self._active_layout_code(),
            load_aspell_async=True,
        )

        # Compositor / tablet / IME state
        self.tablet_mode = False
        self.has_touch = False
        self.typing_keyboards: int | None = None    # None: the compositor does not say
        self.last_input = 'pointer'
        self._last_touch_seq = 0
        self._last_dismiss_seq = None
        self.ime_active = False
        self.ime_purpose = 0
        self.ime_hint = 0
        self.ime_focus_serial = None
        self._focus_timer = 0
        self.focus_generation = 0
        self.keyboard_override = None
        self.auto_shift = False
        self.sentence_end = False
        self.active_app = ''
        self.locked = self.lock_path.exists()

        # Live OSK UI state
        self.visible = False
        self.manual_open = False
        self.manual_hidden_for_focus = False
        self.output = ''
        self.shift_state = 0  # 0=off, 1=latched, 2=locked
        self.caps_lock = False
        self.ctrl_state = 0
        self.alt_state = 0
        self.super_state = 0
        self.fn_active = False
        self.modifiers_override: bool | None = None
        self.candidates: list[str] = ['', '', '']
        self.current_word = ''
        self.touch_points: list[tuple[float, float]] = []
        self.prev_word = ''
        self.last_space_at = 0.0
        self.after_space = False  # the last thing typed was a space
        self.last_word_committed = ''
        self._restored_swipe = False
        self.swipe_before: tuple[str, bool, bool] | None = None
        self.last_word_auto_space = False
        self.last_dictation_pill = ''

        # Subprocess & monitors
        self._proc: subprocess.Popen | None = None
        self._stdout_watch = 0
        self._words_timer = 0
        self._rx_buf = b''
        self._runtime_monitors = []
        self._last_note = ''
        self._spawn_enabled = bool(spawn_helper)
        self._stopped = False

        self._read_tablet_state()
        self._read_active_app()
        self._watch_runtime()
        self._sync_edges()
        if self._spawn_enabled:
            self._start_helper()
        self._sync_candidates()

    # ------------------------------------------------------------------
    # External environment queries
    # ------------------------------------------------------------------

    def _layouts(self) -> list[tuple[str, str]]:
        inputs = getattr(getattr(self.desktop, 'settings', None), 'inputs', None)
        if inputs is not None:
            try:
                snap = inputs.snapshot()
                names = snap.get('layoutNames') or []
                idx = int(snap.get('layout', 0))
                sec_names = snap.get('secondNames') or []
                sec_idx = int(snap.get('second', 0))
                out: list[tuple[str, str]] = []
                primary_name = names[idx] if 0 <= idx < len(names) else 'English (US)'
                pcode = 'us'
                if 'UK' in primary_name:
                    pcode = 'gb'
                elif 'German' in primary_name:
                    pcode = 'de'
                elif 'French' in primary_name:
                    pcode = 'fr'
                elif 'Spanish' in primary_name or 'Latin' in primary_name:
                    pcode = 'es'
                out.append((pcode, primary_name if primary_name != 'System default' else 'English (US)'))
                if sec_idx > 0 and sec_idx < len(sec_names):
                    sname = sec_names[sec_idx]
                    scode = 'us'
                    if 'German' in sname:
                        scode = 'de'
                    elif 'French' in sname:
                        scode = 'fr'
                    elif 'Spanish' in sname or 'Latin' in sname:
                        scode = 'es'
                    out.append((scode, sname))
                return out
            except Exception:
                pass
        return [('us', 'English (US)')]

    def _active_layout_code(self) -> str:
        layouts = self._layouts()
        return layouts[self.layout_index % len(layouts)][0]

    def _active_layout_label(self) -> str:
        layouts = self._layouts()
        return layouts[self.layout_index % len(layouts)][1]

    def _is_terminal_focus(self) -> bool:
        return self.ime_purpose == PURPOSE_TERMINAL or self.active_app in TERMINAL_APPS

    def hides_text(self) -> bool:
        """The focused field hides or must not keep what is typed. Qt and web pages only give the hint."""
        return (
            self.ime_purpose in (PURPOSE_PASSWORD, PURPOSE_PIN)
            or bool(self.ime_hint & (HINT_HIDDEN_TEXT | HINT_SENSITIVE_DATA))
        )

    def _is_sensitive_focus(self) -> bool:
        return self.hides_text() or self.locked

    def _keyboard_mode(self) -> str:
        if self._is_sensitive_focus():
            if self.keyboard_override and self.keyboard_override != 'automatic':
                return self.keyboard_override
            return 'digits' if self.ime_purpose in (PURPOSE_PIN, PURPOSE_DIGITS) else 'standard'
        choice = self.keyboard_override or self.prefs['pinned_layout']
        if choice != 'automatic':
            return choice
        if not self.prefs['adapt_layout']:
            return 'standard'
        if self._is_terminal_focus():
            return 'full'
        if self.active_app == 'LumenCalculator':
            return 'calculator'
        return PURPOSE_LAYOUTS.get(self.ime_purpose, 'standard')

    def _is_prose(self) -> bool:
        return (
            self.ime_active and self.ime_purpose in (0, 1)
            and bool(self.ime_hint & HINT_AUTO_CAPITALIZATION)
            and not self._is_sensitive_focus() and not self._is_terminal_focus()
            and self._keyboard_mode() == 'standard'
        )

    def _offer_auto_shift(self) -> None:
        self.auto_shift = bool(
            self.prefs['auto_caps'] and self._is_prose()
            and not self.shift_state and not self.caps_lock
        )

    def _new_focus(self) -> None:
        self.focus_generation += 1
        self.keyboard_override = None
        self.manual_hidden_for_focus = False
        self._clear_modifiers()
        self._reset_typing()
        self._offer_auto_shift()

    def _reset_typing(self) -> None:
        self._restored_swipe = False
        self._reset_word_buffer()
        self.prev_word = ''
        self.last_space_at = 0.0
        self.after_space = False
        self.last_word_auto_space = False
        self.last_word_committed = ''
        self.swipe_before = None
        self.auto_shift = False
        self.sentence_end = False

    def _show_modifiers(self) -> bool:
        if self.modifiers_override is not None:
            return self.modifiers_override
        mode = self.prefs.get('modifier_row', 'auto')
        if mode == 'always':
            return True
        if mode == 'manual':
            return False
        return self._keyboard_mode() == 'full'

    def _predictions_active(self) -> bool:
        return (
            bool(self.prefs.get('predictions', True))
            and not self._is_sensitive_focus()
            and not self._is_terminal_focus()
            and self._keyboard_mode() == 'standard'
        )

    def _dictation_status(self) -> tuple[bool, str]:
        dic = getattr(self.desktop, 'dictation', None)
        if dic is None:
            return False, ''
        try:
            snap = dic.snapshot()
            st = str(snap.get('state', 'idle'))
            if st == 'listening':
                return True, 'Listening… Tap mic to finish'
            if st == 'transcribing':
                return True, 'Transcribing…'
        except Exception:
            pass
        return False, ''

    def _resolve_output(self) -> str:
        layers = getattr(self.desktop, 'layers', None)
        if layers is None or not getattr(layers, 'sizes', None):
            return self.output
        if self.output and self.output in layers.sizes:
            return self.output
        # Prefer built-in panel name, else first active output.
        for name in layers.sizes:
            if name.lower().startswith(('edp-', 'dsi-', 'lvds-', 'dpi-')):
                return name
        return next(iter(layers.sizes))

    # ------------------------------------------------------------------
    # Watchers & helper IPC
    # ------------------------------------------------------------------

    def _watch_runtime(self) -> None:
        if Gio is None:
            return
        for directory in {self.runtime, self.lock_path.parent}:
            try:
                monitor = Gio.File.new_for_path(str(directory)).monitor_directory(
                    Gio.FileMonitorFlags.NONE, None
                )
            except GLib.Error:
                continue
            monitor.connect('changed', self._on_runtime_changed)
            self._runtime_monitors.append(monitor)

    def _on_runtime_changed(self, _monitor, file_obj, _other, _event) -> None:
        if file_obj is None:
            return
        path = Path(file_obj.get_path())
        if path == self.runtime / TABLET_STATE_FILE:
            self._read_tablet_state()
        elif path == self.runtime / ACTIVE_APP_FILE:
            self._read_active_app()
        elif path == self.lock_path:
            self._set_locked(self.lock_path.exists())

    def _read_active_app(self) -> None:
        path = self.runtime / ACTIVE_APP_FILE
        try:
            # appmenu.h writes surface ID, app ID and optional menu fields.
            fields = path.read_text(encoding='utf-8', errors='replace').split('\0', 2)
            app_id = fields[1] if len(fields) >= 2 and fields[0].startswith('wl-') else ''
        except OSError:
            app_id = ''
        if app_id != self.active_app:
            self.active_app = app_id
            self._new_focus()
            self._evaluate_visibility()
            if self.visible:
                self.push_state()

    def _sync_edges(self):
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as channel:
                channel.setblocking(False)
                channel.connect(str(self.runtime / TABLET_SOCK_FILE))
                channel.sendall((json.dumps(dict(back_both=self.prefs['back_both'])) + '\n').encode())
        except OSError:
            pass

    def _read_tablet_state(self) -> None:
        data = None
        path = self.runtime / TABLET_STATE_FILE
        try:
            data = json.loads(path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            sock_path = self.runtime / TABLET_SOCK_FILE
            if sock_path.is_socket():
                try:
                    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
                        s.settimeout(0.2)
                        s.connect(str(sock_path))
                        s.sendall(b'{"cmd":"status"}\n')
                        line = s.recv(1024).splitlines()[0]
                        data = json.loads(line.decode('utf-8'))
                except (OSError, ValueError, IndexError):
                    data = None
        if not isinstance(data, dict):
            return
        was_tablet = self.as_tablet()
        old_panel = self.panel_button_visible()
        self.tablet_mode = bool(data.get('tablet_mode'))
        self.has_touch = bool(data.get('has_touch'))
        keyboards = data.get('typing_keyboards')
        self.typing_keyboards = keyboards if type(keyboards) is int else None
        self.last_input = str(data.get('last_input') or 'pointer')
        touch_seq = int(data.get('touch_seq', 0))
        touched = touch_seq > self._last_touch_seq
        self._last_touch_seq = touch_seq

        dismiss = int(data.get('dismiss_seq', 0))
        if self._last_dismiss_seq is not None and dismiss > self._last_dismiss_seq and self.visible:
            self.hide()
        self._last_dismiss_seq = dismiss
        as_tablet = self.as_tablet()
        if as_tablet != was_tablet and (layers := getattr(self.desktop, 'layers', None)) is not None:
            layers.dock()
        if as_tablet != was_tablet:
            # What was asked for with the keyboard folded away is not asked for with it back.
            self.manual_open = False
            self.manual_hidden_for_focus = False

        if self.last_input == 'keyboard' and not as_tablet and not self.manual_open:
            self.hide(manual=False)
        elif as_tablet != was_tablet or touched:
            self._evaluate_visibility()

        if old_panel != self.panel_button_visible():
            self._notify_shell()

    def _set_locked(self, locked: bool) -> None:
        if locked == self.locked:
            return
        self.locked = locked
        if locked:
            self._reset_typing()
            self._clear_modifiers()
            self.keyboard_override = None
            self.manual_open = False
            self.hide(manual=False)
        self._notify_shell()

    def _start_helper(self) -> None:
        exe = find_vkbd_binary()
        if not exe:
            print('On-Screen Keyboard: lumen-vkbd is missing, so nothing it types can reach an app', file=sys.stderr)
            return
        try:
            proc = subprocess.Popen(
                [exe],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                bufsize=0,
            )
            self._proc = proc
            if proc.stdout is not None and GLib is not None:
                os.set_blocking(proc.stdout.fileno(), False)
                self._stdout_watch = GLib.io_add_watch(
                    proc.stdout.fileno(),
                    GLib.PRIORITY_DEFAULT,
                    GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
                    self._on_helper_data,
                )
            self._send_vkbd({'cmd': 'layout', 'layout': self._active_layout_code()})
        except OSError:
            self._proc = None

    def _on_helper_data(self, _fd, cond) -> bool:
        if self._proc is None or self._proc.stdout is None:
            self._stdout_watch = 0
            return False
        try:
            chunk = os.read(self._proc.stdout.fileno(), 8192)
        except BlockingIOError:
            return True
        except OSError:
            chunk = b''
        if not chunk or (cond & (GLib.IO_HUP | GLib.IO_ERR) and not chunk):
            self._stdout_watch = 0
            self._proc = None
            return False
        self._rx_buf += chunk
        while b'\n' in self._rx_buf:
            line, self._rx_buf = self._rx_buf.split(b'\n', 1)
            if not line.strip():
                continue
            try:
                msg = json.loads(line.decode('utf-8'))
            except (UnicodeDecodeError, ValueError):
                continue
            self._handle_helper_event(msg)
        return True

    def _handle_helper_event(self, msg: dict) -> None:
        if msg.get('type') == 'swipeFallback':
            # A cursor move or hardware edit can invalidate the helper’s
            # confirmation without a focus change. Drop only restored state.
            if msg.get('focus') == self.ime_focus_serial and self._restored_swipe:
                self._reset_typing()
                self._sync_candidates()
                self.push_state()
            return
        if msg.get('type') != 'ime':
            return
        self.ime_focus_serial = msg.get('serial')
        active = bool(msg.get('active'))
        if not active:
            self.swipe_before = None
            if self._focus_timer:
                return
            if self.visible and self.ime_active and GLib is not None:
                # The compositor can deactivate one field just before activating the next.
                self._focus_timer = GLib.timeout_add(FOCUS_SETTLE_MS, self._finish_focus_loss)
            else:
                self._finish_focus_loss()
            return
        purpose = int(msg.get('purpose', 0))
        hint = int(msg.get('hint', 0))
        changed_type = (purpose, hint) != (self.ime_purpose, self.ime_hint)
        new_field = bool(self._focus_timer) or not self.ime_active or msg.get('activated', changed_type)
        if self._focus_timer:
            GLib.source_remove(self._focus_timer)
            self._focus_timer = 0
        self.ime_active, self.ime_purpose, self.ime_hint = active, purpose, hint
        if new_field:
            self._new_focus()
        elif changed_type:
            self._reset_typing()
            self._offer_auto_shift()
        if self.hides_text():
            dictation = getattr(self.desktop, 'dictation', None)
            if dictation is not None:
                dictation.on_private_field()
        self._sync_candidates()
        self._evaluate_visibility()
        if self.visible:
            self.push_state()

    def _finish_focus_loss(self) -> bool:
        self._focus_timer = 0
        if self.ime_active:
            self.ime_active, self.ime_purpose, self.ime_hint = False, 0, 0
            self._new_focus()
            self._sync_candidates()
            self._evaluate_visibility()
            if self.visible:
                self.push_state()
        return False

    def _send_vkbd(self, payload: dict) -> bool:
        self._restored_swipe = False
        self.after_space = payload.get('text', '').endswith(' ')
        if self._proc is None or self._proc.stdin is None:
            return False
        try:
            data = (json.dumps(payload) + '\n').encode('utf-8')
            self._proc.stdin.write(data)
            self._proc.stdin.flush()
            return True
        except (BrokenPipeError, OSError):
            return False

    # ------------------------------------------------------------------
    # Visibility & state broadcasting
    # ------------------------------------------------------------------

    def _evaluate_visibility(self) -> None:
        if self.locked:
            if self.visible:
                self.hide(manual=False)
            return
        if self.manual_open:
            if not self.visible:
                self._show()
            return
        if self.manual_hidden_for_focus:
            if self.visible:
                self.hide(manual=False)
            return
        mode = self.prefs.get('activation', 'auto')
        if mode == 'manual':
            want = False
        else:
            by_touch = self.as_tablet() or (mode == 'touch' and self.last_input == 'touch')
            active_field = self.ime_active and (not self._focus_timer or self.visible)
            want = (active_field and by_touch) or (self._is_terminal_focus() and self.as_tablet())
        if want and not self.visible:
            self._show()
        elif not want and self.visible:
            self.hide(manual=False)

    def _show(self) -> None:
        if self.locked:
            return
        self.output = self._resolve_output()
        if not self.output:
            return
        self.visible = True
        self._keep_words()
        self._sync_candidates()
        self.push_state()
        self._notify_shell()

    def show(self, *, manual: bool = True) -> None:
        if self.locked:
            return
        if manual:
            self.manual_open = True
            self.manual_hidden_for_focus = False
        self._show()

    def hide(self, *, manual: bool = True) -> None:
        if manual:
            self.manual_open = False
            self.manual_hidden_for_focus = True
        if not self.visible:
            return
        self.visible = False
        self._keep_words()
        self._clear_modifiers()
        self._reset_typing()
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.send('oskState', present=0)
        self._notify_shell()

    def _keep_words(self) -> None:
        """Have the words while the keyboard shows and for a while after, not all day."""
        if self._words_timer:
            GLib.source_remove(self._words_timer)
            self._words_timer = 0
        if self.visible:
            self.engine.load()
        elif GLib is not None:
            self._words_timer = GLib.timeout_add_seconds(WORDS_KEPT_SECONDS, self._release_words)

    def _release_words(self) -> bool:
        self._words_timer = 0
        self.engine.release()
        resident.give_back()
        return False

    def toggle(self) -> None:
        if self.visible:
            self.hide(manual=True)
        else:
            self.show(manual=True)

    def as_tablet(self) -> bool:
        """Is there nothing to type on: a keyboard folded away, or a touchscreen and no keyboard?"""
        return bool(self.tablet_mode or (self.has_touch and self.typing_keyboards == 0))

    def when_it_opens(self) -> str:
        """What brings the keyboard up as things stand, for the switch that shows and hides it."""
        mode = self.prefs.get('activation', 'auto')
        if mode != 'manual' and self.as_tablet():
            return 'Opens at a text field'
        if mode == 'touch':
            return 'Opens when you touch a text field'
        return 'Opens only when you ask'

    def panel_button_visible(self) -> bool:
        return bool(self.has_touch or self.tablet_mode or self.visible or self.prefs.get('panel_button', False))

    def _notify_shell(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            try:
                layers.panel.redraw()
            except Exception:
                pass
        settings = getattr(self.desktop, 'settings', None)
        if settings is not None:
            qs = getattr(settings, 'quick_settings', None)
            if getattr(qs, '_is_quick_settings', False) is True:
                qs.on_external_change()
            if getattr(settings, 'channel', None):
                settings.publish()

    def sync_appearance(self) -> None:
        if self.visible:
            self.push_state()

    def on_outputs_changed(self) -> None:
        if self.visible:
            self.output = self._resolve_output()
            self.push_state()

    def on_native_reset(self) -> None:
        self.swipe_before = None
        if self.visible:
            self.push_state()

    def on_dictation_changed(self) -> None:
        active, pill = self._dictation_status()
        if self.visible and (active or pill != self.last_dictation_pill):
            self.last_dictation_pill = pill
            self.push_state()

    def _action_label(self) -> str:
        return {
            PURPOSE_URL: 'Go',
            PURPOSE_EMAIL: 'Next',
            PURPOSE_NUMBER: 'Done',
            PURPOSE_DIGITS: 'Done',
            PURPOSE_PHONE: 'Done',
            PURPOSE_PIN: 'Done',
            PURPOSE_TERMINAL: 'Enter',
        }.get(self.ime_purpose, 'Enter')

    def payload(self) -> dict:
        dict_active, dict_pill = self._dictation_status()
        self.last_dictation_pill = dict_pill
        layouts = self._layouts()
        return {
            'present': int(self.visible),
            'output': self.output or self._resolve_output(),
            'floating': int(bool(self.prefs.get('floating', False))),
            'floatX': int(self.prefs.get('float_x', 40)),
            'floatY': int(self.prefs.get('float_y', 40)),
            'layout': self._active_layout_code(),
            'layoutLabel': self._active_layout_label(),
            'layoutCount': len(layouts),
            'showModifiers': int(self._show_modifiers()),
            'predictionsEnabled': int(self._predictions_active()),
            'keyboardMode': self._keyboard_mode(),
            'passwordDigits': int(self.hides_text() and self.ime_purpose not in (
                PURPOSE_PIN, PURPOSE_DIGITS, PURPOSE_NUMBER, PURPOSE_PHONE)),
            'keyboardChoice': self.keyboard_override or (
                'automatic' if self._is_sensitive_focus() else self.prefs['pinned_layout']),
            'keyboardPinned': int(self.prefs['pinned_layout'] != 'automatic'
                                  and not self._is_sensitive_focus()),
            'focusGeneration': self.focus_generation,
            'sensitive': int(self._is_sensitive_focus()),
            'terminal': int(self._is_terminal_focus()),
            'swipeEnabled': int(bool(self.prefs.get('swipe', True)) and self._predictions_active()),
            'candidates': list(self.candidates) if self._predictions_active() else ['', '', ''],
            'shift': self.shift_state or int(self.auto_shift),
            'caps': int(self.caps_lock),
            'ctrl': self.ctrl_state,
            'alt': self.alt_state,
            'super': self.super_state,
            'fn': int(self.fn_active),
            'dictationActive': int(dict_active),
            'dictationLabel': dict_pill,
            'actionLabel': self._action_label(),
            'purpose': self.ime_purpose,
        }

    def push_state(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and self.visible:
            layers.send('oskState', **self.payload())

    # ------------------------------------------------------------------
    # Word buffer & modifiers
    # ------------------------------------------------------------------

    def _reset_word_buffer(self) -> None:
        self.current_word = ''
        self.touch_points.clear()
        self.engine.last_autocorrect = None

    def _clear_modifiers(self) -> None:
        self.ctrl_state = 0
        self.alt_state = 0
        self.super_state = 0
        self.fn_active = False
        self.shift_state = 0
        self.caps_lock = False

    def _mod_mask(self, *, held_mods: int = 0) -> int:
        mask = held_mods
        if self.shift_state > 0:
            mask |= MOD_BITS['shift']
        if self.caps_lock:
            mask |= MOD_BITS['caps']
        if self.ctrl_state > 0:
            mask |= MOD_BITS['ctrl']
        if self.alt_state > 0:
            mask |= MOD_BITS['alt']
        if self.super_state > 0:
            mask |= MOD_BITS['super']
        return mask

    def _consume_one_shot_mods(self) -> None:
        self.auto_shift = False
        self.sentence_end = False
        if self.shift_state == 1:
            self.shift_state = 0
        if self.ctrl_state == 1:
            self.ctrl_state = 0
        if self.alt_state == 1:
            self.alt_state = 0
        if self.super_state == 1:
            self.super_state = 0

    def _sync_candidates(self) -> None:
        if not self.visible or not self._predictions_active():
            self.candidates = ['', '', '']
            return
        cands, _ = self.engine.predict_tap(
            self.current_word,
            self.touch_points or None,
            prev_word=self.prev_word,
            shifted=bool(self.shift_state or self.auto_shift),
            caps=self.caps_lock,
            sensitive=self._is_sensitive_focus(),
            locked=self.locked,
        )
        while len(cands) < 3:
            cands.append('')
        self.candidates = cands[:3]

    # ------------------------------------------------------------------
    # Event handlers from NativeOSK.inc
    # ------------------------------------------------------------------

    def dispatch_native(self, message: dict) -> None:
        kind = message.get('kind')
        if message.get('focusGeneration', self.focus_generation) != self.focus_generation:
            return
        if self._focus_timer and kind != 'oskHide':
            return  # no destination during the focus transition
        if kind == 'oskHide':
            self.hide(manual=True)
        elif kind in ('oskKey', 'oskText', 'oskSwipe', 'oskWordDelete') and not self.visible:
            pass    # a finger that was still down when the keyboard went away
        elif kind == 'oskKey':
            self.handle_key(
                str(message.get('key', '')),
                mods=int(message.get('mods', 0)),
                nx=message.get('nx'),
                ny=message.get('ny'),
            )
        elif kind == 'oskText':
            self.handle_text(str(message.get('text', '')))
        elif kind == 'oskMod':
            self.handle_modifier(str(message.get('mod', '')), double=bool(message.get('double')))
        elif kind == 'oskGeometry':
            self.engine.set_geometry({ch: (float(x), float(y)) for ch, (x, y) in message['keys'].items()})
        elif kind == 'oskSwipe':
            self.handle_swipe(message.get('points') or [])
        elif kind == 'oskCandidate':
            self.handle_candidate(int(message.get('index', 1)))
        elif kind == 'oskCursorMove':
            delta = int(message.get('delta', 0))
            if delta:
                key = 'Right' if delta > 0 else 'Left'
                for _ in range(min(abs(delta), 30)):
                    self._send_vkbd({'cmd': 'key', 'key': key, 'mods': 0})
                self._reset_typing()
        elif kind == 'oskWordDelete':
            self._reset_typing()
            self._send_vkbd({'cmd': 'key', 'key': 'BackSpace', 'mods': MOD_BITS['ctrl']})
        elif kind == 'oskDictation':
            self.swipe_before = None
            dic = getattr(self.desktop, 'dictation', None)
            if dic is not None and not self._is_sensitive_focus():
                dic.toggle()
                self.on_dictation_changed()
        elif kind == 'oskClipboard':
            self.swipe_before = None
            clip = getattr(self.desktop, 'clipboard', None)
            if clip is not None and not self._is_sensitive_focus() and hasattr(clip, 'show'):
                clip.show()
        elif kind == 'oskToggleModifiers':
            self.modifiers_override = not self._show_modifiers()
            self.push_state()
        elif kind in ('oskChooseKeyboard', 'oskPinKeyboard'):
            if not self.visible or self.locked or message.get('focusGeneration') != self.focus_generation:
                return
            if kind == 'oskChooseKeyboard':
                choice = message.get('choice')
                if choice not in KEYBOARD_MODES:
                    return
                self.keyboard_override = choice
                if choice == 'automatic' and not self._is_sensitive_focus() and self.prefs['pinned_layout'] != choice:
                    self.prefs['pinned_layout'] = choice
                    self._persist()
            else:
                if self._is_sensitive_focus():
                    return
                choice = self.keyboard_override or self.prefs['pinned_layout']
                self.prefs['pinned_layout'] = 'automatic' if self.prefs['pinned_layout'] != 'automatic' else choice
                self.keyboard_override = choice
                self._persist()
            self._reset_typing()
            self._sync_candidates()
            self.push_state()
        elif kind == 'oskCycleLayout':
            self.swipe_before = None
            layouts = self._layouts()
            if len(layouts) > 1:
                self.layout_index = (self.layout_index + 1) % len(layouts)
                code = self._active_layout_code()
                self.engine.set_layout(code)
                self._send_vkbd({'cmd': 'layout', 'layout': code})
                self._sync_candidates()
                self.push_state()
        elif kind == 'oskSetFloat':
            self.prefs['floating'] = bool(message.get('floating'))
            if 'x' in message and 'y' in message:
                self.prefs['float_x'] = int(message['x'])
                self.prefs['float_y'] = int(message['y'])
            self._persist()
            self.push_state()
            self._notify_shell()

    def handle_modifier(self, mod: str, *, double: bool = False) -> None:
        self.swipe_before = None
        if mod == 'shift':
            if double:
                self.shift_state = 0 if self.shift_state == 2 else 2
            elif not self.auto_shift:
                self.shift_state = 1 if self.shift_state == 0 else 0
            self.auto_shift = False
        elif mod == 'caps':
            self.auto_shift = False
            self.caps_lock = not self.caps_lock
        elif mod == 'ctrl':
            if double:
                self.ctrl_state = 2
            else:
                self.ctrl_state = 1 if self.ctrl_state == 0 else 0
        elif mod == 'alt':
            if double:
                self.alt_state = 2
            else:
                self.alt_state = 1 if self.alt_state == 0 else 0
        elif mod == 'super':
            if self.super_state == 1 and not double:
                # Second tap on latched Super sends bare Super (toggles All Apps!).
                self.super_state = 0
                self._send_vkbd({'cmd': 'key', 'key': 'Super_L', 'mods': 0})
            elif double:
                self.super_state = 2
            else:
                self.super_state = 1 if self.super_state == 0 else 0
        elif mod == 'fn':
            self.fn_active = not self.fn_active
        self._sync_candidates()
        self.push_state()

    def _replace_suffix(self, old: str, new: str) -> None:
        for _ in range(len(old)):
            self._send_vkbd({'cmd': 'key', 'key': 'BackSpace', 'mods': 0})
        if new:
            self._send_vkbd({'cmd': 'text', 'text': new})

    def handle_key(self, key: str, *, mods: int = 0, nx=None, ny=None) -> None:
        if not key:
            return
        eff_mods = self._mod_mask(held_mods=mods)
        swipe_before = None
        if key == 'BackSpace' and not (eff_mods & ~MOD_BITS['caps']) and self._predictions_active():
            swipe_before = self.swipe_before
        self.swipe_before = None
        has_shortcut_mod = bool(eff_mods & (MOD_BITS['ctrl'] | MOD_BITS['alt'] | MOD_BITS['super']))

        if key == 'BackSpace' and not has_shortcut_mod:
            if swipe_before is not None:
                self._reset_typing()
                self._send_vkbd({'cmd': 'undoSwipe', 'focus': self.ime_focus_serial})
                self._restored_swipe = True
                self.prev_word, self.after_space, self.last_word_auto_space = swipe_before
                self._sync_candidates()
                self.push_state()
                return
            self.sentence_end = False
            self.auto_shift = False
            self.last_space_at = 0.0
            revert = self.engine.pop_autocorrect_revert()
            if revert is not None:
                literal, corrected = revert
                # Revert "corrected " back to "literal " (keep cursor at end of literal).
                self._replace_suffix(corrected + ' ', literal + ' ')
                self.current_word = literal
                self._sync_candidates()
                self.push_state()
                return
            if self.current_word:
                self.current_word = self.current_word[:-1]
                if self.touch_points:
                    self.touch_points.pop()
            self._send_vkbd({'cmd': 'key', 'key': 'BackSpace', 'mods': 0})
            self._sync_candidates()
            self.push_state()
            return

        if key == 'space' and not has_shortcut_mod:
            now = time.monotonic()
            if self.sentence_end:
                self.sentence_end = False
                self._offer_auto_shift()
            # Auto-correct on space if predictions & auto-correct active.
            if self.current_word and self._predictions_active() and self.prefs.get('auto_correct', True):
                cands, auto_commit = self.engine.predict_tap(
                    self.current_word,
                    self.touch_points or None,
                    prev_word=self.prev_word,
                    shifted=False,
                    caps=self.caps_lock,
                    sensitive=self._is_sensitive_focus(),
                    locked=self.locked,
                )
                primary = cands[1] if len(cands) > 1 and cands[1] else (cands[0] if cands else '')
                if auto_commit and primary and primary != self.current_word:
                    self._replace_suffix(self.current_word, primary)
                    self.engine.record_autocorrect(self.current_word, primary)
                    self.prev_word = primary
                else:
                    self.prev_word = self.current_word
                    if len(self.current_word) >= 2:
                        self.engine.record_user_word(
                            self.current_word, sensitive=self._is_sensitive_focus(), locked=self.locked
                        )
                self.current_word = ''
                self.touch_points.clear()
                self.last_word_committed = ''
                self.last_word_auto_space = False
                self._send_vkbd({'cmd': 'text', 'text': ' '})
                self.last_space_at = now
                self._sync_candidates()
                self.push_state()
                return

            # Double-space inserts ". " after a word (non-terminal, non-sensitive).
            if (
                self.prefs['double_space']
                and (self._predictions_active() or self._is_prose())
                and self.prev_word
                and (now - self.last_space_at) <= 0.45
            ):
                # Keep Backspace, period and Space on the same key queue.
                # An input-method commit can overtake the queued Backspace.
                self._send_vkbd({'cmd': 'replace', 'bs': 1, 'text': '. '})
                self._offer_auto_shift()
                self.last_space_at = 0.0
                self.prev_word = ''
                self._sync_candidates()
                self.push_state()
                return

            self.prev_word = self.current_word or self.prev_word
            self.current_word = ''
            self.touch_points.clear()
            self.last_word_committed = ''
            self.last_word_auto_space = False
            self._send_vkbd({'cmd': 'text', 'text': ' '})
            self.last_space_at = now
            self._sync_candidates()
            self.push_state()
            return

        if key in KEYSYM_MAP and key not in ('space', 'BackSpace'):
            xkb_key = KEYSYM_MAP.get(key, key)
            self._send_vkbd({'cmd': 'key', 'key': xkb_key, 'mods': eff_mods})
            self._reset_typing()
            self._consume_one_shot_mods()
            if key == 'Return' and not has_shortcut_mod:
                self._offer_auto_shift()
            self._sync_candidates()
            self.push_state()
            return

        if has_shortcut_mod:
            self._send_vkbd({'cmd': 'key', 'key': key, 'mods': eff_mods & ~MOD_BITS['caps']})
            self._reset_typing()
            self._consume_one_shot_mods()
            self.push_state()
            return

        # Ordinary single printable character.
        ch = key
        if len(ch) == 1 and ch.isalpha():
            if self.caps_lock ^ bool(self.shift_state or self.auto_shift or mods & MOD_BITS['shift']):
                ch = ch.upper()
            else:
                ch = ch.lower()
            if self._predictions_active() or self._is_prose():
                if self.last_word_auto_space:
                    self._send_vkbd({'cmd': 'text', 'text': ' '})
                    self.last_word_auto_space = False
                self.current_word += ch
                if nx is not None and ny is not None:
                    self.touch_points.append((float(nx), float(ny)))
            self._send_vkbd({'cmd': 'text', 'text': ch})
            self._consume_one_shot_mods()
            self.last_space_at = 0.0
            self._sync_candidates()
            self.push_state()
            return

        # Punctuation / digit / symbol: flush word buffer and apply smart auto-capitalize after sentence end.
        if ch in '.!?,:;':
            self.last_word_auto_space = False
            self.prev_word = ''
            self._reset_word_buffer()
            self._send_vkbd({'cmd': 'text', 'text': ch})
            self.last_space_at = 0.0
            self._consume_one_shot_mods()
            # Wait for a space so a dot inside a name or address stays literal.
            self.sentence_end = ch in '.!?' and self._is_prose()
            self._sync_candidates()
            self.push_state()
            return

        self._reset_typing()
        self._send_vkbd({'cmd': 'text', 'text': ch})
        self._consume_one_shot_mods()
        self._sync_candidates()
        self.push_state()

    def handle_text(self, text: str) -> None:
        if not text:
            return
        self._reset_typing()
        self._send_vkbd({'cmd': 'text', 'text': text})
        self._consume_one_shot_mods()
        self._sync_candidates()
        self.push_state()

    def handle_swipe(self, points: list) -> None:
        if not self.prefs.get('swipe', True) or not self._predictions_active():
            return
        norm_pts: list[tuple[float, float]] = []
        for pt in points:
            if isinstance(pt, (list, tuple)) and len(pt) >= 2:
                norm_pts.append((float(pt[0]), float(pt[1])))
        if not norm_pts:
            return
        words = self.engine.decode_swipe(
            norm_pts,
            prev_word=self.prev_word,
            shifted=bool(self.shift_state or self.auto_shift),
            caps=self.caps_lock,
            sensitive=self._is_sensitive_focus(),
            locked=self.locked,
            max_candidates=3,
        )
        if not words:
            return
        chosen = words[0]
        follows = self.prev_word or self.current_word or self.last_word_auto_space
        prefix = ' ' if follows and not self.after_space else ''
        self.swipe_before = (self.current_word or self.prev_word, self.after_space, self.last_word_auto_space)
        self._send_vkbd({'cmd': 'swipe', 'text': prefix + chosen, 'focus': self.ime_focus_serial})
        self.last_space_at = 0.0
        self.engine.record_user_word(chosen, sensitive=self._is_sensitive_focus(), locked=self.locked)
        self.prev_word = chosen
        self.last_word_committed = chosen
        self.last_word_auto_space = True
        self.current_word = ''
        self.touch_points.clear()
        self.engine.last_autocorrect = None
        self._consume_one_shot_mods()
        cands = [
            words[1] if len(words) > 1 else '',
            chosen,
            words[2] if len(words) > 2 else '',
        ]
        self.candidates = cands
        self.push_state()

    def handle_candidate(self, index: int) -> None:
        if not self._predictions_active() or not (0 <= index < len(self.candidates)):
            return
        self.swipe_before = None
        chosen = self.candidates[index]
        if not chosen:
            return
        if self.current_word:
            self._replace_suffix(self.current_word, chosen + ' ')
            self.current_word = ''
            self.touch_points.clear()
        elif self.last_word_committed and self.last_word_auto_space:
            self._replace_suffix(self.last_word_committed, chosen)
            self.last_word_committed = chosen
        else:
            prefix = ' ' if self.last_word_auto_space else ''
            self._send_vkbd({'cmd': 'text', 'text': prefix + chosen + ' '})
            self.last_word_auto_space = False
        self.prev_word = chosen
        self.engine.record_user_word(chosen, sensitive=self._is_sensitive_focus(), locked=self.locked)
        self._consume_one_shot_mods()
        self._sync_candidates()
        self.push_state()

    # ------------------------------------------------------------------
    # Settings integration
    # ------------------------------------------------------------------

    def _persist(self) -> None:
        if self.personal and self.config_path is not None:
            save_prefs(self.prefs, self.config_path)

    def snapshot(self) -> dict:
        act_idx = ACTIVATION_MODES.index(self.prefs['activation']) if self.prefs['activation'] in ACTIVATION_MODES else 0
        mod_idx = MODIFIER_ROW_MODES.index(self.prefs['modifier_row']) if self.prefs['modifier_row'] in MODIFIER_ROW_MODES else 0
        return {
            'visible': int(self.visible),
            'tabletMode': int(self.as_tablet()),
            'opens': self.when_it_opens(),
            'hasTouch': int(self.has_touch),
            'touch': int(self.as_tablet() or self.last_input == 'touch'),
            'floating': int(bool(self.prefs['floating'])),
            'activation': act_idx,
            'activationNames': list(ACTIVATION_LABELS),
            'panelButton': int(bool(self.prefs['panel_button'])),
            'backBoth': int(self.prefs['back_both']),
            'swipe': int(bool(self.prefs['swipe'])),
            'predictions': int(bool(self.prefs['predictions'])),
            'autoCorrect': int(bool(self.prefs['auto_correct'])),
            'adaptLayout': int(self.prefs['adapt_layout']),
            'autoCaps': int(self.prefs['auto_caps']),
            'autoCapitalize': int(self.prefs['auto_caps']),
            'doubleSpace': int(self.prefs['double_space']),
            'doubleSpacePeriod': int(self.prefs['double_space']),
            'modifierRow': mod_idx,
            'modifierRowNames': list(MODIFIER_ROW_LABELS),
            'learnedWords': int(self.engine.learned_word_count()),
            'layoutLabel': self._active_layout_label(),
        }

    def set_preference(self, key: str, value) -> str:
        if key == 'osk.activation':
            if isinstance(value, int) and 0 <= value < len(ACTIVATION_MODES):
                self.prefs['activation'] = ACTIVATION_MODES[value]
            elif value in ACTIVATION_MODES:
                self.prefs['activation'] = value
            else:
                raise ValueError()
            self.manual_open = False
            self.manual_hidden_for_focus = False
        elif key == 'osk.modifierRow':
            if isinstance(value, int) and 0 <= value < len(MODIFIER_ROW_MODES):
                self.prefs['modifier_row'] = MODIFIER_ROW_MODES[value]
                self.modifiers_override = None
            elif value in MODIFIER_ROW_MODES:
                self.prefs['modifier_row'] = value
                self.modifiers_override = None
            else:
                raise ValueError()
        elif key == 'osk.backBoth':
            self.prefs['back_both'] = bool(value)
            self._sync_edges()
        elif key == 'osk.panelButton':
            self.prefs['panel_button'] = bool(value)
        elif key == 'osk.swipe':
            self.swipe_before = None
            self.prefs['swipe'] = bool(value)
        elif key == 'osk.predictions':
            self.swipe_before = None
            self.prefs['predictions'] = bool(value)
        elif key == 'osk.autoCorrect':
            self.prefs['auto_correct'] = bool(value)
        elif key == 'osk.adaptLayout':
            self.prefs['adapt_layout'] = bool(value)
            self._reset_typing()
        elif key in ('osk.autoCaps', 'osk.autoCapitalize'):
            self.prefs['auto_caps'] = bool(value)
            if not value:
                self.auto_shift = False
        elif key in ('osk.doubleSpace', 'osk.doubleSpacePeriod'):
            self.prefs['double_space'] = bool(value)
        elif key == 'osk.floating':
            self.prefs['floating'] = bool(value)
        elif key == 'osk.toggle':
            self.toggle()
            return ''
        elif key == 'osk.clearWords':
            self.engine.clear_user_words()
            self._sync_candidates()
            if self.visible:
                self.push_state()
            return 'Learned words cleared.'
        else:
            raise ValueError()
        self._persist()
        self._sync_candidates()
        self._evaluate_visibility()
        if self.visible:
            self.push_state()
        self._notify_shell()
        return ''

    def shutdown(self) -> None:
        self._stopped = True
        if self._focus_timer:
            GLib.source_remove(self._focus_timer)
            self._focus_timer = 0
        if self._words_timer:
            GLib.source_remove(self._words_timer)
            self._words_timer = 0
        if self._stdout_watch and GLib is not None:
            GLib.source_remove(self._stdout_watch)
            self._stdout_watch = 0
        if self._proc is not None:
            self._send_vkbd({'cmd': 'quit'})
            try:
                self._proc.wait(timeout=0.3)
            except subprocess.TimeoutExpired:
                self._proc.kill()
            self._proc = None
        for monitor in self._runtime_monitors:
            monitor.cancel()
        self._runtime_monitors.clear()
