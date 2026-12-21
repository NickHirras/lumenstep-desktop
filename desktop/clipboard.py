# SPDX-License-Identifier: GPL-2.0-or-later
"""Shell controls and panel indicator only. Clipboard bytes never enter the shell or Settings."""
import json
import math
import os
from pathlib import Path
import shutil
import socket
import struct
import subprocess

import cairo
import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, GLib, Gtk

from actions_broker import ActionsBroker
from input_devices import write
from notification_ui import SPATIAL_FAST, Spring, reduced_motion


def _rounded_rect(ctx, x, y, w, h, r):
    r = max(0.0, min(r, w / 2.0, h / 2.0))
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2.0, 0.0)
    ctx.arc(x + w - r, y + h - r, r, 0.0, math.pi / 2.0)
    ctx.arc(x + r, y + h - r, r, math.pi / 2.0, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 3.0 * math.pi / 2.0)
    ctx.close_path()


def clipboard_icon(palette, has_items, clasp=0.0):
    """Draw a 20x20 monochrome clipboard symbol in panel_fg, with lines when populated."""
    side = 20
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 2 * side, 2 * side)
    surface.set_device_scale(2, 2)
    ctx = cairo.Context(surface)
    fg = tuple(v / 255.0 for v in palette['panel_fg'][:3])
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_width(1.75)
    ctx.set_source_rgb(*fg)
    _rounded_rect(ctx, 3.5, 3.5, 13.0, 15.0, 2.0)
    ctx.stroke()
    clip_drop = max(-0.4, min(1.3, float(clasp))) * 1.15
    ctx.save()
    ctx.set_operator(cairo.OPERATOR_CLEAR)
    _rounded_rect(ctx, 5.5, 0.5 + clip_drop * 0.5, 9.0, 5.2 + max(0.0, clip_drop * 0.5), 2.0)
    ctx.fill()
    ctx.restore()
    ctx.set_source_rgb(*fg)
    _rounded_rect(ctx, 6.5, 1.5 + clip_drop, 7.0, 3.6, 1.6)
    ctx.fill()
    if has_items:
        grow = max(0.35, 1.0 - 0.45 * max(0.0, float(clasp)))
        ctx.move_to(6.75, 9.75)
        ctx.line_to(6.75 + 6.5 * grow, 9.75)
        ctx.move_to(6.75, 13.75)
        ctx.line_to(6.75 + 4.5 * grow, 13.75)
        ctx.stroke()
    return surface


class Clipboard:
    def __init__(self, desktop, root, out, theme, personal):
        self.desktop = desktop
        self.trigger = out / 'show-clipboard'
        self.qi_trigger = out / 'show-quick-insert'
        self.actions_trigger = out / 'show-actions'
        self.actions = ActionsBroker(desktop, root, out, theme, personal)
        runtime = Path(os.getenv('LUMEN_RUN') or os.environ['XDG_RUNTIME_DIR'])
        self.qi_runtime = runtime
        self.qi_lock_path = runtime / 'locked'
        self.qi_command = [str(root / 'opt/LumenQuickInsert.app/LumenQuickInsert'),
                           '-GSBackend', 'libgnustep-wayland', '-GSTheme', theme,
                           '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle']
        self.qi_process = None
        self.qi_channel = None
        self.qi_watch = 0
        self.qi_target = None
        self.qi_recents = []
        self.socket_path = runtime / 'lumenstep-clipboard.sock'
        self.profile = Path(os.getenv('XDG_CONFIG_HOME', Path.home()/'.config')) / 'lumenstep-clipboard'
        self.personal = personal
        self.enabled = self.available = False
        self.images = True
        self.panel = True
        self.clear_on_lock = False
        self.count = 0
        self.error = ''
        self.channel = None
        self.process = None
        self.daemon_pid = 0
        self.watch = 0
        self.buttons = []
        self.image = None
        self._icon_key = None
        self._clasp = Spring(0.0, SPATIAL_FAST, quantum=0.01)
        self._clasp_timer = 0
        self.command = [str(root/'opt/LumenClipboard.app'/name)
                        for name in ('clipboard-seat', 'LumenClipboard')]
        self.command += ['-GSBackend', 'libgnustep-wayland', '-GSTheme', theme,
                         '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle']
        self.env = os.environ.copy()
        if os.getenv('LUMEN_INSTALLED'):
            self.env['GNUSTEP_CONFIG_FILE'] = str(root/'runtime.conf')
        if personal:
            self._load_profile()
        try:
            self.monitor = Gio.File.new_for_path(str(out)).monitor_directory(0, None)
            self.monitor.connect('changed', self.request)
        except GLib.Error:
            self.monitor = None  # Keep menu and Settings access.
        try:
            self.qi_lock_monitor = Gio.File.new_for_path(str(runtime)).monitor_directory(0, None)
            self.qi_lock_monitor.connect('changed', self._qi_lock_changed)
        except GLib.Error:
            self.qi_lock_monitor = None
        self.start()

    def _load_profile(self):
        try:
            raw = self.profile.read_bytes()
        except OSError:
            return
        lines = [line.strip() for line in raw.splitlines() if line.strip()]
        if lines and lines[0] in (b'on', b'off', b'on-text', b'off-text'):
            self.enabled = lines[0] in (b'on', b'on-text')
            self.images = lines[0] in (b'on', b'off')
            flags = set(lines[1:])
            self.panel = b'no-panel' not in flags
            self.clear_on_lock = b'lock-clear' in flags

    def _persist(self):
        self.error = ''
        if not self.personal:
            return True
        head = (b'on' if self.enabled else b'off') + (b'' if self.images else b'-text')
        lines = [head]
        if not self.panel:
            lines.append(b'no-panel')
        if self.clear_on_lock:
            lines.append(b'lock-clear')
        try:
            write(self.profile, b'\n'.join(lines) + b'\n')
            return True
        except OSError:
            self.error = 'Couldn’t save this setting. Check your home folder permissions.'
            return False

    def _attach_channel(self, sock, send_mode=True):
        self.channel = sock
        self.watch = GLib.io_add_watch(
            sock.fileno(), GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR, self.receive
        )
        if send_mode:
            self.send(self.mode())

    def _connect_existing(self):
        if not self.socket_path.is_socket():
            return False
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        try:
            sock.connect(str(self.socket_path))
            creds = sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize('3i'))
            pid, uid, _ = struct.unpack('3i', creds)
            if uid != os.getuid():
                sock.close()
                return False
        except OSError:
            sock.close()
            try:
                self.socket_path.unlink()
            except OSError:
                pass
            return False
        self.process = None
        self.daemon_pid = pid
        self._attach_channel(sock, send_mode=self.personal)
        return True

    def start(self):
        if self._connect_existing():
            return
        parent, child = socket.socketpair(type=socket.SOCK_SEQPACKET)
        try:
            with child:
                self.process = subprocess.Popen(self.command, stdin=child, env=self.env,
                                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError:
            parent.close()
            return
        self.daemon_pid = self.process.pid
        self._attach_channel(parent, send_mode=True)

    def disconnect_for_restart(self):
        """Drop the shell control channel without terminating clipboard-seat."""
        if self.watch:
            GLib.source_remove(self.watch)
            self.watch = 0
        if self.channel:
            self.channel.close()
            self.channel = None
        self.available = False

    def shutdown(self):
        self.actions.shutdown()
        self.dismiss_quick_insert()
        self.qi_recents.clear()
        if self._clasp_timer:
            GLib.source_remove(self._clasp_timer)
            self._clasp_timer = 0
        if self.watch:
            GLib.source_remove(self.watch)
            self.watch = 0
        if self.channel:
            try:
                self.channel.send(b'Q', socket.MSG_DONTWAIT)
            except OSError:
                pass
            self.channel.close()
            self.channel = None
        self.available = False
        self.count = 0
        if self.process is not None and self.process.poll() is None:
            try:
                self.process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self.process.terminate()

    def send(self, command):
        try:
            if self.channel:
                self.channel.send(command, socket.MSG_DONTWAIT)
        except OSError:
            if self.watch:
                GLib.source_remove(self.watch)
                self.watch = 0
            self.channel.close()
            if self.process is not None:
                self.process.terminate()
            self.channel = None
            self.available = False
            self.count = 0
            self.refresh_indicator()

    def receive(self, *_):
        if not self.channel:
            return False
        try:
            event = self.channel.recv(32)
        except OSError:
            event = b''
        if not event:
            self.available = False
            self.count = 0
            self.watch = 0
            self.channel.close()
            self.channel = None
            if self.process is not None:
                self.process.poll()
            self.refresh_indicator()
        elif event == b'paste':
            self.restore(self.channel, self.target)
        elif event == b'ready':
            self.available = True
            self.refresh_indicator()
        elif event in (b'1', b'0'):
            self.set_enabled(event == b'1')
        elif event.startswith(b'state ') and not self.personal:
            code = event[6:8]
            if len(code) == 2:
                self.enabled = code[:1] in (b'1', b'2')
                self.images = code[:1] in (b'0', b'2')
                self.clear_on_lock = code[1:2] == b'L'
                self.refresh_indicator()
        elif event.startswith(b'count '):
            prev_count = self.count
            try:
                self.count = max(0, int(event[6:]))
            except ValueError:
                pass
            self.refresh_indicator()
            if self.count > prev_count:
                self.pulse_clasp()
        settings = getattr(self.desktop, 'settings', None)
        if settings is not None:
            settings.publish()
        return bool(event)

    def mode(self):
        lock = b'L' if self.clear_on_lock else b'K'
        if self.enabled:
            return (b'2' if self.images else b'1') + lock
        return (b'0' if self.images else b'T') + lock

    def indicator_visible(self):
        return bool(self.enabled and self.available and self.panel)

    def indicator_label(self):
        if not self.count:
            return 'Clipboard History, empty'
        return 'Clipboard History, 1 item' if self.count == 1 else f'Clipboard History, {self.count} items'

    def indicator_tooltip(self):
        return f'{self.indicator_label()} (Super+V · right-click for Settings)'

    def attach(self, bar):
        button = Gtk.Button()
        button.set_name('clipboard-indicator')
        button.set_no_show_all(True)
        button.get_style_context().add_class('indicator')
        image = Gtk.Image()
        image.show()
        button.add(image)
        button.image = image
        button.connect('clicked', lambda *_: (self.pulse_clasp(), self.show()))

        def on_press(_widget, event):
            if event.button == 3:
                self.desktop.settings.show('clipboard')
                return True
            return False

        button.connect('button-press-event', on_press)
        bar.pack_end(button, False, False, 0)
        self.buttons.append(button)
        button.connect('destroy', lambda b: self.buttons.remove(b) if b in self.buttons else None)
        self.refresh_indicator()

    def pulse_clasp(self):
        if getattr(self.desktop, 'layers', None) or not self.buttons or reduced_motion():
            return
        self._clasp.value = 1.0
        self._clasp.velocity = 0.0
        self._clasp.target(0.0, spec=SPATIAL_FAST, reduced=False)
        if not self._clasp_timer:
            self._clasp_timer = GLib.timeout_add(16, self._tick_clasp)

    def _tick_clasp(self):
        settings = getattr(self.desktop, 'settings', None)
        appearance = getattr(settings, 'appearance', None)
        if appearance is None or not self.buttons or reduced_motion():
            self._clasp.target(0.0, reduced=True)
            self._clasp_timer = 0
            self._icon_key = None
            self.refresh_indicator()
            return False
        moving = self._clasp.advance()
        palette = appearance.effective_palette()
        surf = clipboard_icon(palette, bool(self.count), self._clasp.value if moving else 0.0)
        for button in self.buttons:
            button.image.set_from_surface(surf)
        if not moving:
            self._clasp_timer = 0
            self.image = surf
            return False
        return True

    def sync_appearance(self):
        settings = getattr(self.desktop, 'settings', None)
        appearance = getattr(settings, 'appearance', None)
        if appearance is None:
            return
        palette = appearance.effective_palette()
        key = (tuple(palette['panel_fg'][:3]), bool(self.count))
        if key != self._icon_key:
            self.refresh_indicator()

    def refresh_indicator(self):
        settings = getattr(self.desktop, 'settings', None)
        appearance = getattr(settings, 'appearance', None)
        if appearance is not None:
            palette = appearance.effective_palette()
            key = (tuple(palette['panel_fg'][:3]), bool(self.count))
            if key != self._icon_key or self.image is None:
                self._icon_key = key
                self.image = clipboard_icon(palette, bool(self.count))
        visible = self.indicator_visible()
        label = self.indicator_label()
        tooltip = self.indicator_tooltip()
        for button in self.buttons:
            if self.image is not None:
                button.image.set_from_surface(self.image)
            button.set_tooltip_text(tooltip)
            acc = button.get_accessible()
            acc.set_name(label)
            acc.set_description('Open Clipboard History (Super+V)')
            button.set_visible(visible)
        layers = getattr(self.desktop, 'layers', None)
        if layers and getattr(layers, 'panel', None):
            layers.panel.redraw()

    def set_images(self, value):
        if value not in (0, 1):
            raise ValueError()
        previous = self.images
        self.images = bool(value)
        if not self._persist():
            self.images = previous
        self.send((b'!' if self.error else self.mode()[:1]) + (b'L' if self.clear_on_lock else b'K'))
        self.refresh_indicator()

    def set_panel(self, value):
        if value not in (0, 1):
            raise ValueError()
        previous = self.panel
        self.panel = bool(value)
        if not self._persist():
            self.panel = previous
        self.refresh_indicator()

    def set_clear_on_lock(self, value):
        if value not in (0, 1):
            raise ValueError()
        previous = self.clear_on_lock
        self.clear_on_lock = bool(value)
        if not self._persist():
            self.clear_on_lock = previous
        self.send((b'!' if self.error else self.mode()[:1]) + (b'L' if self.clear_on_lock else b'K'))

    def set_enabled(self, value):
        if value not in (0, 1) or (value and not self.available):
            raise ValueError()
        previous = self.enabled
        self.enabled = bool(value)
        if not self._persist():
            self.enabled = False
        elif not self.enabled and previous:
            self.count = 0
        self.send((b'!' if self.error else self.mode()[:1]) + (b'L' if self.clear_on_lock else b'K'))
        self.refresh_indicator()

    def request(self, monitor, file, other, event):
        name = file.get_basename()
        if name == self.trigger.name:
            try:
                self.trigger.unlink()
            except OSError:
                return
            self.show()
        elif name == self.qi_trigger.name:
            try:
                self.qi_trigger.unlink()
            except OSError:
                return
            self.show_quick_insert()
        elif name == self.actions_trigger.name:
            try:
                self.actions_trigger.unlink()
            except OSError:
                return
            self.actions.show()

    def _qi_lock_changed(self, monitor, file, other, event):
        if file.get_basename() == 'locked' and self.qi_lock_path.exists():
            self.qi_recents.clear()
            self.dismiss_quick_insert()
            self.actions.on_lock()

    def dismiss_quick_insert(self):
        if self.qi_watch:
            GLib.source_remove(self.qi_watch)
            self.qi_watch = 0
        if self.qi_channel is not None:
            try:
                self.qi_channel.close()
            except OSError:
                pass
            self.qi_channel = None
        proc = self.qi_process
        self.qi_process = None
        self.qi_target = None
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=0.5)
            except subprocess.TimeoutExpired:
                try:
                    proc.kill()
                    proc.wait(timeout=0.5)
                except OSError:
                    pass
            except OSError:
                pass

    def _qi_pictures_dir(self):
        cap = getattr(self.desktop, 'capture', None)
        prefs = getattr(cap, 'prefs', None) if cap is not None else None
        if isinstance(prefs, dict):
            pic = prefs.get('picturesDir')
            if isinstance(pic, str) and pic.startswith('/'):
                return pic
        explicit = os.getenv('LUMEN_PICTURES')
        if explicit and explicit.startswith('/'):
            return explicit
        if shutil.which('xdg-user-dir'):
            try:
                out = subprocess.check_output(
                    ['xdg-user-dir', 'PICTURES'], text=True, timeout=2, stderr=subprocess.DEVNULL
                ).strip()
                if out.startswith('/') and out != str(Path.home()):
                    return out
            except (OSError, subprocess.SubprocessError):
                pass
        return str(Path.home() / 'Pictures')

    def _restore_quick_insert(self, channel, target):
        switcher = self.desktop.switcher
        done = [False]
        timeout_id = [0]
        delay_id = [0]

        def finish(ok):
            if done[0]:
                return False
            done[0] = True
            if timeout_id[0]:
                GLib.source_remove(timeout_id[0])
                timeout_id[0] = 0
            if delay_id[0]:
                GLib.source_remove(delay_id[0])
                delay_id[0] = 0
            if channel is self.qi_channel:
                try:
                    channel.send(b'Y' if (ok and not self.qi_lock_path.exists()) else b'N', socket.MSG_DONTWAIT)
                except OSError:
                    pass
            return False

        def validate(windows):
            if done[0]:
                return
            if self.qi_lock_path.exists() or not target or self.focused(windows) != target:
                finish(False)
                return
            delay_id[0] = GLib.timeout_add(25, lambda: finish(True))

        def changed(windows):
            if not any(w.get('app_id') == 'LumenQuickInsert' for w in windows):
                switcher.remove_windows_listener(changed)
                switcher.snapshot_session(validate)

        def expired():
            switcher.remove_windows_listener(changed)
            timeout_id[0] = 0
            finish(False)
            return False

        timeout_id[0] = GLib.timeout_add(750, expired)
        switcher.add_windows_listener(changed)

    def _qi_receive(self, *_):
        channel = self.qi_channel
        if channel is None:
            return False
        try:
            data = channel.recv(4096)
        except OSError:
            data = b''
        if not data:
            self.qi_watch = 0
            try:
                channel.close()
            except OSError:
                pass
            if self.qi_channel is channel:
                self.qi_channel = None
            if self.qi_process is not None:
                self.qi_process.poll()
                if self.qi_process.returncode is not None:
                    self.qi_process = None
            self.qi_target = None
            return False
        try:
            msg = json.loads(data.decode('utf-8'))
        except (ValueError, UnicodeDecodeError):
            return True
        if not isinstance(msg, dict):
            return True
        op = msg.get('op')
        if op == 'recent':
            glyph = msg.get('glyph')
            if not self.qi_lock_path.exists() and isinstance(glyph, str) and 0 < len(glyph) <= 32:
                self.qi_recents = [g for g in self.qi_recents if g != glyph]
                self.qi_recents.insert(0, glyph)
                del self.qi_recents[12:]
        elif op == 'commit':
            self._restore_quick_insert(channel, self.qi_target)
        elif op == 'ai_draft':
            prompt = str(msg.get('prompt') or '').strip()
            req_id = int(msg.get('req_id') or 0)
            ai = getattr(self.desktop, 'ai', None)
            if not prompt or ai is None or not ai.is_feature_ready('quick_insert'):
                try:
                    channel.send(json.dumps({
                        'op': 'ai_draft_reply',
                        'req_id': req_id,
                        'ok': False,
                        'error': 'On-Device AI is unavailable.',
                    }).encode('utf-8'), socket.MSG_DONTWAIT)
                except OSError:
                    pass
                return True

            def _reply(ok: bool, text_or_err: str):
                if channel is not self.qi_channel or self.qi_lock_path.exists():
                    return
                payload = {
                    'op': 'ai_draft_reply',
                    'req_id': req_id,
                    'ok': bool(ok),
                    'text': str(text_or_err or '') if ok else '',
                    'error': '' if ok else str(text_or_err or 'Draft failed.'),
                }
                try:
                    channel.send(json.dumps(payload).encode('utf-8'), socket.MSG_DONTWAIT)
                except OSError:
                    pass

            ai.submit_task('draft_text', prompt, _reply, timeout=18.0)
        return True

    def show_quick_insert(self):
        if self.qi_lock_path.exists():
            self.qi_recents.clear()
            self.dismiss_quick_insert()
            return
        if self.qi_process is not None and self.qi_process.poll() is None:
            self.dismiss_quick_insert()
            return
        self.dismiss_quick_insert()

        def opened(windows):
            if self.qi_lock_path.exists():
                self.qi_recents.clear()
                return
            focused_win = next((w for w in windows or () if w.get('focused')), None)
            self.qi_target = (focused_win['id'], focused_win.get('pid', 0)) if focused_win else None
            pid = focused_win.get('pid', 0) if focused_win else 0
            app_id = focused_win.get('app_id', '') if focused_win else ''
            title = focused_win.get('title', '') if focused_win else ''
            output = focused_win.get('output') if focused_win else None
            monitor, width = self.desktop.switcher._resolve_monitor(output)
            height = monitor.get_geometry().height if monitor else 0
            ai = getattr(self.desktop, 'ai', None)
            ai_write_ready = bool(ai is not None and hasattr(ai, 'is_feature_ready') and ai.is_feature_ready('quick_insert'))
            payload = {
                'pid': int(pid or 0),
                'width': int(width or 0),
                'height': int(height or 0),
                'app_id': str(app_id or ''),
                'title': str(title or ''),
                'pictures_dir': self._qi_pictures_dir(),
                'recents': list(self.qi_recents[:12]),
                'ai_write_ready': ai_write_ready,
            }
            parent, child = socket.socketpair(type=socket.SOCK_SEQPACKET)
            try:
                with child:
                    self.qi_process = subprocess.Popen(
                        self.qi_command, stdin=child, env=self.env,
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                    )
                parent.send(json.dumps(payload).encode('utf-8'))
            except OSError:
                parent.close()
                self.qi_process = None
                self.qi_target = None
                return
            self.qi_channel = parent
            self.qi_watch = GLib.io_add_watch(
                parent.fileno(), GLib.PRIORITY_DEFAULT,
                GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR, self._qi_receive,
            )

        self.desktop.switcher.snapshot_session(opened)

    @staticmethod
    def focused(windows):
        return next(((w['id'], w.get('pid', 0)) for w in windows or () if w.get('focused')), None)

    def restore(self, channel, target):
        switcher = self.desktop.switcher

        def validate(windows):
            if channel is self.channel:
                self.send(b'Y' if target and self.focused(windows) == target else b'N')

        def changed(windows):
            if not any(w.get('app_id') == 'LumenClipboard' for w in windows):
                switcher.remove_windows_listener(changed)
                GLib.source_remove(timeout)
                switcher.snapshot_session(validate)

        def expired():
            switcher.remove_windows_listener(changed)
            validate(None)
            return False

        timeout = GLib.timeout_add(750, expired)
        switcher.add_windows_listener(changed)

    def show(self):
        if not self.channel:
            self.start()
        if not self.channel:
            self.desktop.settings.show('clipboard')
            return

        def opened(windows):
            self.target = self.focused(windows)
            pid = self.target[1] if self.target else 0
            output = next((w.get('output') for w in windows or () if w.get('focused')), None)
            monitor, width = self.desktop.switcher._resolve_monitor(output)
            height = monitor.get_geometry().height if monitor else 0
            self.send(f'O{pid} {width} {height}'.encode())

        self.desktop.switcher.snapshot_session(opened)
