# SPDX-License-Identifier: GPL-2.0-or-later
"""Session-side controller for the independent native Now Playing window."""
import base64
import io
import json
import os
from pathlib import Path
import select
import socket
import subprocess
import threading
from urllib.parse import unquote, urlsplit

try:
    from gi.repository import GLib
except ImportError:
    GLib = None


def artwork(url):
    """Never fetch remote art or expose arbitrary files supplied by a player."""
    if not isinstance(url, str) or len(url) > 200000:
        return ''
    try:
        from PIL import Image, ImageOps
    except ImportError:
        return ''
    try:
        if url.startswith('data:image/png;base64,'):
            data = base64.b64decode(url.split(',', 1)[1], validate=True)
        else:
            p = urlsplit(url)
            if p.scheme != 'file' or p.netloc:
                return ''
            path = Path(unquote(p.path)).resolve()
            cache = Path(os.environ.get('XDG_CACHE_HOME', Path.home()/'.cache')).resolve()
            if not path.is_relative_to(cache) or not path.is_file() or path.stat().st_uid != os.getuid():
                return ''
            with path.open('rb') as stream:
                data = stream.read(4194305)
        if len(data) > 4194304:
            return ''
        with Image.open(io.BytesIO(data), formats=['PNG','JPEG','WEBP']) as image:
            if image.width * image.height > 16000000:
                return ''
            image.thumbnail((192, 192))
            output = io.BytesIO()
            ImageOps.exif_transpose(image).convert('RGB').save(output, format='JPEG', quality=88)
            return base64.b64encode(output.getvalue()).decode('ascii')
    except (OSError, ValueError, ImportError, Image.DecompressionBombError):
        return ''


def model(player):
    props = player['capabilities']
    meta = props.get('Metadata') or {}
    playing = player['status'] == 'Playing'
    track = meta.get('mpris:trackid', '')
    length = meta.get('mpris:length', 0)
    position = props.get('Position', 0)
    seek = (props.get('CanSeek') and isinstance(track, str) and GLib.Variant.is_object_path(track)
            and len(track) <= 1024 and track != '/org/mpris/MediaPlayer2/TrackList/NoTrack' and isinstance(length, int)
            and isinstance(position, int) and 0 < length < 10**15)
    return dict(owner=player['owner'], name=player['identity'][:80], title=player['title'][:200],
                artist=player['artist'][:200], status=player['status'][:32], track=track if seek else '',
                duration=length/1e6 if seek else 0, position=min(length,max(0,position))/1e6 if seek else 0,
                previous=bool(props.get('CanGoPrevious')), next=bool(props.get('CanGoNext')),
                toggle=bool(props.get('CanPause' if playing else 'CanPlay')))


def perform(client, players, event):
    # Re-resolve the unique bus owner and track on every command. A player
    # disappearing must never send a pending click to its successor.
    row = next((p for p in players if p['owner'] == event.get('owner')), None)
    if not row:
        return False
    info = model(row)
    action = event['action']
    if action == 'select':
        client.pinned = row['owner']
        return True
    params = None
    if action == 'seek':
        value = float(event['value'])
        if not info['track'] or event.get('track') != info['track'] or not 0 <= value <= info['duration']:
            return False
        method = 'SetPosition'
        params = GLib.Variant('(ox)', (info['track'], int(value*1e6)))
    elif action in ('toggle','previous','next') and info[action]:
        method = {'previous':'Previous','next':'Next','toggle':'PlayPause'}[action]
    else:
        return False
    client._call(client._bus(), row['owner'], client.OBJ_PATH, client.PLAYER_IFACE, method, params)
    return True


class NowPlaying:
    def __init__(self, keys):
        self.keys = keys
        self.channel = None
        self.preference = Path(os.getenv('XDG_CONFIG_HOME', Path.home()/'.config'))/'lumenstep/disable-locked-playback'
        self.last_art = None
        self.cover = ''

    def show(self):
        if (self.keys.runtime/'locked').exists():
            return
        if self.channel:
            try:
                self.channel.send(b'{"raise":true}', socket.MSG_DONTWAIT)
                return
            except OSError:
                self.close()
        settings = self.keys.settings
        binary = os.getenv('LUMEN_NOW_PLAYING_BIN') or settings.root/'opt/LumenNowPlaying.app/LumenNowPlaying'
        parent, child = socket.socketpair(type=socket.SOCK_SEQPACKET)
        try:
            with child:
                env = os.environ.copy()
                if os.getenv('LUMEN_INSTALLED'):
                    env['GNUSTEP_CONFIG_FILE'] = str(settings.root/'runtime.conf')
                process = subprocess.Popen([str(binary), '-GSBackend', 'libgnustep-wayland',
                    '-GSTheme', settings.theme, '-GSSuppressAppIcon', 'YES',
                    '-NSInterfaceStyleDefault','NSWindows95InterfaceStyle'], stdin=child, env=env)
        except OSError:
            parent.close()
            settings.show(1)
            return
        self.channel = parent
        threading.Thread(target=self.run, args=(parent,process), daemon=True).start()

    def close(self):
        if self.channel:
            try:
                self.channel.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            self.channel.close()
            self.channel = None
        self.keys.mpris.pinned = None
        self.last_art, self.cover = None, ''

    def finished(self, channel):
        if self.channel is channel:
            self.close()
        return False

    def run(self, channel, process):
        client = self.keys.mpris
        event = {}
        try:
            while self.channel is channel:
                if (self.keys.runtime/'locked').exists():
                    break
                action = event.get('action')
                message = ''
                try:
                    if action == 'output':
                        GLib.idle_add(lambda: (self.keys.settings.show(1), False)[1])
                    elif action == 'privacy':
                        if event['value']:
                            self.preference.unlink(missing_ok=True)
                        else:
                            self.preference.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                            self.preference.touch(mode=0o600)
                    players = [p for p in client.discover_players() if p['can_control']]
                    if action == 'auto':
                        client.pinned = None
                    elif action in ('select','toggle','previous','next','seek'):
                        if not perform(client,players,event):
                            message = 'Player changed · Try again'
                        elif action != 'select':
                            players = [p for p in client.discover_players() if p['can_control']]
                    current = client.choose(players)
                    data = model(current) if current else {}
                    url = (current['capabilities'].get('Metadata') or {}).get('mpris:artUrl') if current else None
                    if self.last_art != url:
                        self.last_art, self.cover = url, artwork(url)
                    data.update(art=self.cover, automatic=not client.pinned,
                                players=[dict(owner=p['owner'],name=p['identity'][:80]) for p in players[:32]])
                except Exception:
                    data, message = dict(players=[]), 'Player unavailable · Retrying'
                if (self.keys.runtime/'locked').exists():
                    break
                data.update(message=message, allowLocked=not self.preference.exists())
                channel.send(json.dumps(data, ensure_ascii=False).encode())
                event = {}
                if select.select([channel], [], [], 1)[0]:
                    raw = channel.recv(8192)
                    if not raw:
                        break
                    event = json.loads(raw)
        except (OSError, ValueError):
            pass
        finally:
            channel.close()
            GLib.idle_add(self.finished,channel)
            process.wait()
