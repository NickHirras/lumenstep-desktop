# SPDX-License-Identifier: GPL-2.0-or-later
"""Foreground capture client and same-seat, same-user GLib service."""
import argparse
import errno
import hashlib
import json
import math
import os
from pathlib import Path
import socket
import stat
import struct
import sys

LIMIT = 16384


def endpoint():
    runtime = Path(os.getenv('XDG_RUNTIME_DIR', ''))
    display = os.getenv('WAYLAND_DISPLAY')
    if not runtime.is_absolute() or not display:
        raise ValueError('Run this command in a LumenStep Wayland session.')
    directory = runtime.lstat()
    if not stat.S_ISDIR(directory.st_mode) or directory.st_uid != os.getuid() or directory.st_mode & 0o077:
        raise ValueError('A private, user-owned XDG_RUNTIME_DIR is required.')
    seat = hashlib.sha256(os.fsencode(runtime / display)).hexdigest()[:16]
    return runtime / f'lumen-capture-{seat}.sock'


def same_user(peer):
    size = struct.calcsize('3i')
    _, uid, _ = struct.unpack('3i', peer.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, size))
    return uid == os.getuid()


def packet(peer):
    data = peer.recv(LIMIT+1)
    if not data:
        raise EOFError('Capture service disconnected.')
    if len(data) > LIMIT:
        raise ValueError('Capture message too long.')
    message = json.loads(data)
    if not isinstance(message, dict):
        raise ValueError('Expected a capture request.')
    return message


def target(request, outputs):
    """Resolve only fully supported targets. Never clamp or fall back to a larger one."""
    if not outputs:
        raise ValueError('No active display. Check lumen-capture outputs.')
    name, region = request.get('output'), request.get('region')
    recording = request['command'] == 'record'
    if region is not None:
        if (name is not None or not isinstance(region, list) or len(region) != 4
                or any(type(v) is not int or abs(v) > 2**30 for v in region)):
            raise ValueError('Specify one --region X Y WIDTH HEIGHT or --output NAME.')
        x, y, w, h = region
        if min(w, h) < 2:
            raise ValueError('Region dimensions must both be at least 2.')
        # A single-output recorder must never silently truncate a region.
        # A screenshot can span displays, provided all corners are covered.
        def inside(px, py, o):
            return o['x'] <= px < o['x']+o['width'] and o['y'] <= py < o['y']+o['height']

        corners = [(px, py) for px in (x, x+w-1) for py in (y, y+h-1)]
        if not all(any(inside(*p, o) for o in outputs) for p in corners):
            raise ValueError('Region outside the desktop. Check lumen-capture outputs.')
        if recording and not any(all(inside(*p, o) for p in corners) for o in outputs):
            raise ValueError('Record a region within one display.')
        return None, tuple(region)
    if name is not None and name not in [o['name'] for o in outputs]:
        raise ValueError('Display unavailable. Check lumen-capture outputs.')
    if recording and not name and len(outputs) > 1:
        raise ValueError('Choose a display with --output NAME or use --region.')
    return name or (outputs[0]['name'] if len(outputs) == 1 else None), None


class CaptureServer:
    """One foreground owner until completion. No shell state is persisted by IPC."""

    def __init__(self, capture, glib):
        self.capture = capture
        self.glib = glib
        self.owner = self.previous = None
        self.duration = self.timer = 0
        self.color_reply = None
        self.clients = {}
        self.waiters = set()
        self.path = endpoint()
        self.listener = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        try:
            self._bind()
            self.inode = self.path.stat().st_ino
            self.path.chmod(0o600)
            self.listener.listen(8)
            self.listener.setblocking(False)
            self.source = self._watch(self.listener, self._accept)
        except Exception:
            self.listener.close()
            raise

    def _bind(self):
        try:
            self.listener.bind(str(self.path))
        except OSError as exc:
            if exc.errno != errno.EADDRINUSE or not stat.S_ISSOCK(self.path.lstat().st_mode):
                raise
            # A renderer may have crashed. Only reclaim a refused socket.
            with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as probe:
                probe.setblocking(False)
                try:
                    probe.connect(str(self.path))
                except ConnectionRefusedError:
                    self.path.unlink()
                    self.listener.bind(str(self.path))
                else:
                    raise exc

    def _watch(self, peer, callback):
        g = self.glib
        return g.io_add_watch(peer.fileno(), g.PRIORITY_DEFAULT,
                              g.IO_IN | g.IO_ERR | g.IO_HUP, callback, peer)

    def _accept(self, fd, condition, listener):
        try:
            peer, _ = listener.accept()
        except BlockingIOError:
            return True
        peer.setblocking(False)
        if len(self.clients) >= 16 or not same_user(peer):
            peer.close()
            return True
        self.clients[peer] = self._watch(peer, self._receive)
        self.glib.timeout_add_seconds(5, self._expire, peer)
        return True

    def _expire(self, peer):
        if peer in self.clients and peer not in self.waiters:
            self._close(peer)
        return False

    def _close(self, peer):
        source = self.clients.pop(peer, None)
        if source:
            self.glib.source_remove(source)
        self.waiters.discard(peer)
        peer.close()

    def _reply(self, peer, **message):
        try:
            peer.send(json.dumps(message).encode())
        except OSError:
            pass
        self._close(peer)

    def _receive(self, fd, condition, peer):
        try:
            message = packet(peer)
            if peer in self.waiters:
                # Ctrl+C addresses only the originating job, even if another
                # recording starts between signal delivery and receipt.
                if peer is self.owner and message == {'command': 'stop'}:
                    self._stop()
                else:
                    raise EOFError
            else:
                self._dispatch(peer, message)
        except (EOFError, OSError):
            self._close(peer)
            if peer is self.owner:
                self._stop()
        except (ValueError, RecursionError) as error:
            self._reply(peer, error=str(error) or 'Invalid capture request.')
            if peer is self.owner:
                self._stop()
        return peer in self.clients

    def _dispatch(self, peer, message):
        from capture import discover_outputs
        controller = self.capture
        command = message.get('command')
        if controller.locked():
            raise ValueError('Session locked. Unlock before using capture.')
        if command in ('status', 'outputs', 'stop', 'pick-color') and len(message) != 1:
            raise ValueError('Unexpected capture options.')
        if command == 'status':
            self._reply(peer, state='dialog' if controller.channel else controller.state)
            return
        if command == 'outputs':
            self._reply(peer, outputs=discover_outputs())
            return
        if command == 'stop':
            if controller.state != 'recording':
                raise ValueError('No active recording. Check lumen-capture status.')
            self.waiters.add(peer)
            self._stop()
            return
        if command not in ('screenshot', 'record', 'pick-color') or message.keys() - {
                'command', 'output', 'region', 'duration', 'pointer', 'copy'}:
            raise ValueError('Unsupported capture request.')
        if controller.state != 'idle' or controller.channel or controller.overlay or self.waiters:
            raise ValueError('Capture busy. Close the dialog or finish the current capture.')
        if any(type(message.get(k, False)) is not bool for k in ('pointer', 'copy')):
            raise ValueError('Invalid pointer or clipboard flag.')
        duration = message.get('duration')
        if duration is not None and (command != 'record' or type(duration) not in (int, float)
                                     or not 0 < duration <= 86400):
            raise ValueError('Recording duration must be positive and at most 86400 seconds.')
        outputs = discover_outputs()
        if command == 'pick-color':
            if not outputs:
                raise ValueError('No active display.')
            self.owner = peer
            self.waiters.add(peer)
            self.color_reply = {'cancelled': True}
            controller.pick_color(outputs)
            return
        output, region = target(message, outputs)
        self.previous = (controller.prefs, controller.selected_region, controller.selected_window,
                         controller.selected_output, controller.outputs, controller.inputs)
        self.owner = peer
        self.waiters.add(peer)
        self.duration = duration
        controller.prefs = dict(controller.prefs, kind='recording' if command == 'record' else 'screenshot',
                                mode='selection' if region else 'screen', pointer=message.get('pointer', False),
                                clipboard=message.get('copy', False), delay=0, sound=False,
                                deviceAudio=False, micAudio=False, webcam=False)
        controller.inputs = {}
        controller.selected_region, controller.selected_window = region, None
        controller.selected_output, controller.outputs = output, outputs
        controller.error = False
        controller.status_note = ''
        controller._set_state('pending')
        controller._execute_capture()

    def _stop(self):
        if self.capture.state == 'recording':
            self.capture.stop_recording()
        elif self.capture.preparing or self.color_reply is not None:
            self.capture.on_trigger()

    def _deadline(self):
        self.timer = 0
        self._stop()
        return False

    def changed(self, state):
        if self.color_reply is not None:
            if state == 'idle':
                if self.owner in self.clients:
                    reply = {'cancelled': True} if self.capture.locked() else self.color_reply
                    self._reply(self.owner, **reply)
                self.owner = self.color_reply = None
            return
        if not self.previous and not self.waiters:
            return
        if state == 'recording' and self.duration:
            self.timer = self.glib.timeout_add(math.ceil(self.duration * 1000), self._deadline)
        if state != 'idle':
            return
        if self.timer:
            self.glib.source_remove(self.timer)
            self.timer = 0
        c = self.capture
        copy_error = getattr(c, 'copy_error', '')
        if self.previous:
            (c.prefs, c.selected_region, c.selected_window,
             c.selected_output, c.outputs, c.inputs) = self.previous
        self.previous = self.owner = self.duration = None
        for peer in list(self.waiters):
            if c.error:
                self._reply(peer, error=c.status_note)
            elif not c.status_note or not c.last_saved:
                self._reply(peer, error='Capture canceled.')
            elif copy_error:
                self._reply(peer, path=c.last_saved, error=copy_error)
            else:
                self._reply(peer, path=c.last_saved)

    def shutdown(self):
        self.glib.source_remove(self.source)
        if self.timer:
            self.glib.source_remove(self.timer)
        for peer in list(self.clients):
            self._close(peer)
        self.listener.close()
        try:
            if self.path.lstat().st_ino == self.inode:
                self.path.unlink()
        except FileNotFoundError:
            pass


def run(request):
    with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as peer:
        peer.settimeout(3)
        peer.connect(str(endpoint()))
        if not same_user(peer):
            raise ValueError('Capture service belongs to another user.')
        peer.send(json.dumps(request).encode())
        peer.settimeout(None if request['command'] == 'record' else 40)
        try:
            return packet(peer)
        except KeyboardInterrupt:
            if request['command'] != 'record':
                raise
            peer.send(b'{"command":"stop"}')
            peer.settimeout(20)
            return packet(peer)


class Parser(argparse.ArgumentParser):
    def error(self, message):
        if '--json' in sys.argv:
            print(json.dumps({'error': message}))
            self.exit(2)
        super().error(message)


def main():
    parser = Parser(prog='lumen-capture', description='Capture the current LumenStep session.')
    parser.add_argument('--json', action='store_true', help='write one JSON result, including errors')
    commands = parser.add_subparsers(required=True, dest='command')
    for name, help_text in [('screenshot', 'save a PNG'), ('record', 'record an MP4 until Ctrl+C or Stop'),
                            ('stop', 'finish the active recording'), ('status', 'show the current state'),
                            ('pick-color', 'select a screen color as #RRGGBB'),
                            ('outputs', 'list active displays in logical coordinates')]:
        sub = commands.add_parser(name, help=help_text)
        sub.add_argument('--json', action='store_true', default=argparse.SUPPRESS)
        if name in ('record', 'screenshot'):
            destination = sub.add_mutually_exclusive_group()
            destination.add_argument('--output', metavar='NAME', help='capture this display')
            destination.add_argument('--region', nargs=4, type=int, metavar=('X', 'Y', 'WIDTH', 'HEIGHT'),
                                     help='capture a rectangle in logical coordinates')
            sub.add_argument('--pointer', action='store_true', help='include the pointer')
            sub.add_argument('--copy', action='store_true', help='also copy the image or recording file')
        if name == 'record':
            sub.add_argument('--duration', type=float, metavar='SECONDS', help='stop automatically after this interval')
    request = vars(parser.parse_args())
    as_json = request.pop('json')
    try:
        result = run(request)
    except KeyboardInterrupt:
        return 130
    except (OSError, EOFError, ValueError) as exc:
        result = {'error': f'Cannot use capture in this session. {exc}'}
    if as_json:
        print(json.dumps(result))
    elif 'error' in result:
        if 'path' in result:
            print(result['path'])
        print('lumen-capture:', result['error'], file=sys.stderr)
    elif 'color' in result:
        print(result['color'])
    elif 'outputs' in result:
        for o in result['outputs']:
            print(o['name'], o['x'], o['y'], o['width'], o['height'])
    elif not result.get('cancelled'):
        print(result.get('path') or result['state'])
    return 130 if result.get('cancelled') else int('error' in result)
