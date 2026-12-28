#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""One unprivileged request per process. JSON lines on stdout, no shell."""
import base64
from concurrent.futures import ThreadPoolExecutor
import fcntl
import io
import ipaddress
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time
import unicodedata
from urllib.parse import urlsplit

# The installed app launches with -I. Import only siblings of this script.
sys.path.insert(0, str(Path(__file__).resolve().parent))
OFFLINE = os.environ.get('LUMEN_STORE_OFFLINE') == '1'
PREVIEW = 'LUMEN_STORE_PREVIEW' in os.environ


def samples(req):
    """No service calls, even to read state, inside Preview."""
    snap = req['provider'] == 'snap'
    if req['op'] == 'apply':
        return {'error': 'Nothing can be changed in Preview.'}
    if req['op'] == 'review':
        item = req.get('item', {})
        return {'plan': {'title': item.get('title', 'Review changes'),
                         'body': 'Preview only. Nothing will change.\n\n' +
                         ('For everyone on this computer.' if snap else 'For your account only.') +
                         '\n' + item.get('permissions', ''), 'confirm': 'Done'}}
    result = {'items': []}
    if not snap:
        result['remotes'] = [dict(name='flathub', id='user:flathub', title='Flathub',
                                  scope='user', url='https://dl.flathub.org/repo/')]
    for title, name, app_id, summary, category in (
        ('GIMP', 'gimp', 'org.gimp.GIMP', 'Retouch photos and create artwork', 'Graphics'),
        ('Krita', 'krita', 'org.kde.krita', 'Draw and paint with a digital brush', 'Graphics'),
        ('VLC', 'vlc', 'org.videolan.VLC', 'Play music and videos', 'AudioVideo'),
        ('Firefox', 'firefox', 'org.mozilla.firefox', 'Browse the web', 'Network'),
        ('Inkscape', 'inkscape', 'org.inkscape.Inkscape', 'Draw illustrations and logos', 'Graphics'),
    ):
        key = name if snap else app_id
        installed = name == ('firefox' if snap else 'vlc')
        item = dict(id=key, name=key, title=title, origin='Snap Store' if snap else 'Flathub',
                    installed=installed, installedVersion='1.0' if installed else '', summary=summary,
                    version='1.0', category=category, scope='system' if snap else 'user',
                    publisher='Sample publisher', channel='stable', channels=['stable', 'beta'] if snap else [],
                    permissions='Uses the network and files you choose.' if not snap else
                    'Runs with limited access to your computer.')
        if req['op'] == 'detail' and key != req['item']['id']:
            continue
        if req['op'] == 'search' and req.get('query', '').casefold() not in (title + summary + key).casefold():
            continue
        result['items'].append(item)
    return result


def image_bytes(url):
    # Never follow arbitrary redirects, local file URLs or DNS changes into
    # private networks. Only read exported icons from known installation roots.
    limit = 6 * 1024 * 1024
    if url.startswith('/'):
        path = Path(url).resolve(strict=True)
        roots = ('/var/lib/flatpak', '/var/lib/snapd/desktop/icons', '/snap',
                 '/var/lib/swcatalog/icons', Path(os.environ.get('XDG_DATA_HOME') or Path.home()/'.local/share')/'flatpak')
        if not any(path.is_relative_to(root) for root in roots) or not path.is_file():
            return
        with path.open('rb') as f:
            return f.read(limit)
    if OFFLINE or PREVIEW:
        return
    parsed = urlsplit(url)
    host = parsed.hostname
    if (parsed.scheme != 'https' or not host or parsed.netloc.lower() != host
            or not all(c.isascii() and (c.isalnum() or c in '.-') for c in host)):
        return
    for info in socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM):
        addr = ipaddress.ip_address(info[4][0])
        if not addr.is_global or addr.is_multicast:
            continue
        ip = f'[{addr}]' if addr.version == 6 else str(addr)
        return subprocess.run(['/usr/bin/curl', '-q', '--noproxy', '*', '--fail', '--silent',
                               '--proto', '=https', '--resolve', f'{host}:443:{ip}',
                               '--max-filesize', str(limit), '--max-time', '5', '--', url],
                              stdout=subprocess.PIPE, check=True, timeout=6).stdout


def artwork(url, icon=False):
    from PIL import Image
    try:
        data = image_bytes(url)
        if not data:
            return ''
        with Image.open(io.BytesIO(data), formats=['PNG', 'JPEG', 'WEBP']) as picture:
            if picture.width * picture.height > 16000000:
                return ''
            picture.thumbnail((128, 128) if icon else (1280, 960))
            out = io.BytesIO()
            picture.convert('RGBA' if icon else 'RGB').save(out, 'PNG' if icon else 'JPEG')
            return base64.b64encode(out.getvalue()).decode('ascii')
    except (ValueError, OSError, subprocess.SubprocessError, Image.DecompressionBombError):
        return ''


def state_file(provider):
    root = Path(os.environ.get('XDG_STATE_HOME', ''))
    if not root.is_absolute():
        root = Path.home()/'.local/state'
    return root/'lumenstep/store'/f'{provider}.pending'


def launchers(folder='/usr/share/applications', owners=None):
    """{package: [names]} of installed packages with an entry in the launcher.

    An app from a source without a catalog, such as a browser from its own
    publisher, is known by this alone.
    """
    from app_kinds import languages
    if owners is None:
        try:
            owners = subprocess.run(['/usr/bin/dpkg-query', '-S', f'{folder}/*.desktop'], stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL, timeout=10, env={'LC_ALL': 'C.UTF-8'}).stdout.decode()
        except (OSError, subprocess.SubprocessError, UnicodeDecodeError):
            return {}
    found = {}
    for line in owners.splitlines():
        packages, _, path = line.partition(': ')
        if not path.startswith(folder + '/') or packages.startswith('diversion '):
            continue
        try:
            with open(path, encoding='utf-8') as source:
                text = source.read(256 * 1024)
        except (OSError, ValueError):
            continue
        entry = {}
        for row in text.partition('[Desktop Entry]')[2].partition('\n[')[0].splitlines():
            key, equals, value = row.partition('=')
            if equals:
                entry.setdefault(key.strip(), value.strip())
        if entry.get('Type') != 'Application' or 'true' in (entry.get('NoDisplay'), entry.get('Hidden')):
            continue
        name = next((entry[f'Name[{tag}]'] for tag in languages() if f'Name[{tag}]' in entry), entry.get('Name', ''))
        for package in packages.split(', '):
            found.setdefault(package.partition(':')[0], []).append(name)
    return found


def app_names(apps, installed):
    """{package: name}. Empty where a package holds several apps and no one name is right."""
    names = {}
    for app in apps:
        names.setdefault(app['package'], set()).add(app['name'])
    for package, own in installed.items():
        names.setdefault(package, set(own))
    clean = {}
    for package, own in names.items():
        name = own.pop() if len(own) == 1 else ''
        # A name is one line of text. Nothing in it may move or hide the rest.
        clean[package] = ''.join(c for c in ' '.join(name.split())
                                 if not unicodedata.category(c).startswith('C'))[:80]
    return clean


def dispatch(req, progress):
    provider, op = req['provider'], req['op']
    if provider == 'apt':
        from app_kinds import load_catalog, find_icons
        apps, _ = load_catalog(all_apps=True, cache=Path.home()/'.cache/lumenstep/store/editions')
        return {'ids': {a['id'].removesuffix('.desktop'): a['package'] for a in apps},
                'names': app_names(apps, launchers()), 'paths': find_icons(apps)}
    if provider not in ('snap', 'flatpak'):
        raise ValueError('Unknown source')
    if op == 'icons':
        entries = list(req['icons'].items())[:24]
        with ThreadPoolExecutor(max_workers=4) as pool:
            data = pool.map(lambda pair: artwork(pair[1], True), entries)
            return {'icons': {key: icon for (key, _), icon in zip(entries, data) if icon}}
    if PREVIEW:
        return samples(req)
    if OFFLINE and op not in ('catalog', 'icons'):
        return {'error': 'You’re offline. Connect and try again.'}
    if op == 'media':
        item = req['item']
        return {'icon': artwork(item.get('icon', ''), True),
                'images': [image for url in item.get('screenshots', [])[:4] if (image := artwork(url))]}
    if provider == 'snap':
        from snap_provider import handle
    else:
        if not Path('/usr/bin/flatpak').exists():
            raise ImportError('Flatpak is not installed')
        from flatpak_provider import handle
    marker = state_file(provider)
    if op != 'apply':
        answer = handle(req, progress)
        if op == 'catalog' and marker.exists():
            # A live process may still own this change (e.g. a second
            # window has just started). Only report abandoned work once.
            with marker.with_suffix('.lock').open('a') as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    return answer
                if marker.exists() and 'items' in answer:
                    answer['interrupted'] = True
                    marker.unlink(missing_ok=True)
        return answer
    # Keep only the fact that an operation was interrupted. Never replay it,
    # persist a plan, a local filename or authentication material.
    marker.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (marker.with_suffix('.lock')).open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return {'error': 'Another change is in progress. Wait for it to finish.'}
        marker.touch(mode=0o600)
        answer = handle(req, progress)
        marker.unlink(missing_ok=True)
        return answer


def main():
    last, stage = 0, None

    def progress(message, fraction=-1):
        nonlocal last, stage
        # Coalesce progress ticks, never the start of a new stage. A long
        # download can begin immediately after the authorization check.
        now = time.monotonic()
        if message != stage or now - last > .1:
            last, stage = now, message
            print(json.dumps(dict(progress=message, fraction=fraction)), flush=True)

    req = json.load(sys.stdin)
    if req['op'] != 'apply':
        signal.alarm(90 if req['op'] in ('review', 'updates', 'icons') else 30)
    try:
        result = dispatch(req, progress)
    except ImportError:
        result = {'error': 'Support for this source isn’t installed. Open App Sources to set it up.',
                  'missing': True}
    except Exception as exc:
        print(f"Store {req['provider']} {req['op']}: {type(exc).__name__}", file=sys.stderr)
        result = {'error': 'Couldn’t finish. Reload to check what’s installed, then try again.'}
        if req['op'] == 'apply':
            result['uncertain'] = True
    print(json.dumps(result, ensure_ascii=False, allow_nan=False, separators=(',', ':')))


if __name__ == '__main__':
    main()
