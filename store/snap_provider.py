#!/usr/bin/python3 -ISB
# SPDX-License-Identifier: GPL-2.0-or-later
"""Snap operations for the Store worker and its installed submit command.

The worker owns review, progress and verification. Only a confirmed change
may be submitted. snapd owns downloads, commits and changes after logout.
"""
import hashlib
import http.client
import json
import os
import re
import socket
import subprocess
import sys
import time
import unicodedata
from urllib.parse import urlencode

_SOCKET = '/run/snapd.socket'
_SUBMIT = '/usr/libexec/lumen-store-snap'
_SUDO = ('/usr/bin/sudo', '-k', '-n')
_APP_CHANGES = ('install', 'update', 'remove')
_LIMIT = 16 * 1024 * 1024
_NAME = re.compile(r'(?=[a-z0-9-]{1,40}$)(?=.*[a-z])[a-z0-9]+(?:-[a-z0-9]+)*')
_CHANNEL = re.compile(r'[a-zA-Z0-9_.+-]{1,64}/(stable|candidate|beta|edge)')
_RISKS = ('stable', 'candidate', 'beta', 'edge')
_CHANGED = 'The app has changed. Reload Store and review it again.'
_BUSY = 'This app is already being changed. Wait a moment, then reload Store.'
_UNCERTAIN = 'Unable to confirm the change. Reload Store to check the app before trying again.'
_UNAVAILABLE = 'The Snap Store isn’t answering on this computer. Restart the computer, then try again.'
_NETWORK = 'Couldn’t reach the Snap Store. Check your connection and try again.'
_INVALID = 'The Snap Store sent an incomplete reply. Please try again.'
# Only offer ordinary, well understood system interfaces. Never expose
# arbitrary privileged interfaces or connect two apps to each other.
_ACCESS = {
    'camera': 'Camera', 'audio-record': 'Microphone', 'home': 'Home folder',
    'removable-media': 'Removable drives', 'network': 'Network',
    'location-observe': 'Location', 'audio-playback': 'Sound playback',
}
_CATEGORY = {
    'art-and-design': 'Graphics', 'photo-and-video': 'AudioVideo',
    'music-and-audio': 'AudioVideo', 'entertainment': 'AudioVideo',
    'development': 'Development', 'social': 'Network', 'games': 'Game',
    'education': 'Education', 'science': 'Science', 'security': 'System',
    'utilities': 'Utility', 'finance': 'Office', 'productivity': 'Office',
}


class _Error(Exception):
    """A short explanation suitable for display in Store."""


class _Lost(_Error):
    """The state of a submitted operation may be unknown."""


def _call(path, data=None, *, interactive=True):
    writing = data is not None
    headers = {'Accept': 'application/json'}
    body = None
    if writing:
        headers['Content-Type'] = 'application/json'
        if interactive:
            headers['X-Allow-Interaction'] = 'true'
        body = json.dumps(data).encode()
    client = http.client.HTTPConnection('localhost')
    try:
        with socket.socket(socket.AF_UNIX) as connection:
            connection.settimeout(180 if writing else 15)
            connection.connect(_SOCKET)
            client.sock = connection
            client.request('POST' if writing else 'GET', '/v2/' + path, body, headers)
            response = client.getresponse()
            raw = response.read(_LIMIT + 1)
            if len(raw) > _LIMIT:
                raise _Lost(_INVALID)
            reply = json.loads(raw)
    except (FileNotFoundError, ConnectionRefusedError) as exc:
        raise _Lost(_UNAVAILABLE) from exc
    except (OSError, http.client.HTTPException, ValueError, RecursionError) as exc:
        raise _Lost(_NETWORK if path.startswith('find?') else _INVALID) from exc
    finally:
        client.close()
    if not isinstance(reply, dict):
        raise _Lost(_INVALID)
    result = reply.get('result')
    if reply.get('type') == 'error' or response.status >= 400:
        kind = result.get('kind') if isinstance(result, dict) else ''
        if kind == 'bad-query':
            raise _Error('Try searching the Snap Store using just the app name.')
        if response.status in (401, 403) or kind == 'auth-cancelled':
            raise _Error('Permission wasn’t granted. Nothing was changed.')
        if kind == 'snap-change-conflict':
            raise _Error(_BUSY)
        if kind == 'insufficient-disk-space':
            raise _Error('There isn’t enough space. Free up some space and try again.')
        if kind in ('snap-not-found', 'snap-not-installed', 'snap-already-installed',
                    'snap-revision-not-available', 'snap-no-update-available'):
            raise _Error(_CHANGED)
        if path.startswith('find?') or kind in ('dns-failure', 'network-timeout'):
            raise _Error(_NETWORK)
        raise _Error('Couldn’t complete the request. Reload Store and try again.')
    if writing:
        change = reply.get('change')
        if (response.status == 202 and reply.get('type') == 'async' and isinstance(change, str)
                and re.fullmatch('[0-9]{1,20}', change)):
            return change
    elif response.status == 200 and reply.get('type') == 'sync':
        return result
    raise _Lost(_INVALID)


def _rows(path):
    rows = _call(path)
    if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
        raise _Lost(_INVALID)
    return rows


def _line(value, limit=128):
    # Keep bidi overrides and line breaks out of trusted review text.
    if not isinstance(value, str):
        return ''
    return ''.join(c for c in ' '.join(value.split())
                   if not unicodedata.category(c).startswith('C'))[:limit]


def _channel(value):
    return 'latest/' + value if value in _RISKS else value


def _tracking(snap):
    return _channel(snap.get('tracking-channel') or snap.get('channel') or 'stable')


def _channels(snap):
    available = {_channel(k): v for k, v in snap.get('channels', {}).items()
                 if _CHANNEL.fullmatch(_channel(k)) and isinstance(v, dict)
                 and v.get('confinement') in ('strict', 'classic')}
    if not available and not snap.get('channels') and _CHANNEL.fullmatch(_tracking(snap)):
        available[_tracking(snap)] = snap
    return available


def _publisher(snap):
    account = snap.get('publisher') or {}
    username = _line(account.get('username') or snap.get('developer'))
    name = _line(account.get('display-name')) or username
    if username and username != name:
        name += ' (@' + username + ')'
    return name, account.get('validation') == 'verified'


def _app(snap):
    return (snap.get('type') == 'app' and _NAME.fullmatch(snap.get('name', ''))
            and snap.get('id') and snap.get('status') != 'priced'
            and snap.get('confinement') in ('strict', 'classic')
            and not any(snap.get(k) for k in ('devmode', 'jailmode', 'trymode')))


def _installed(name=''):
    # No "q" parameter here. snapd redirects legacy searches to the network.
    return {snap['name']: snap for snap in _rows('snaps' + ('?snaps=' + name if name else ''))}


def _find(name):
    matches = _rows('find?name=' + name)
    if len(matches) != 1 or matches[0].get('name') != name or not _app(matches[0]):
        raise _Error(_CHANGED)
    return matches[0]


def _access(snap):
    if snap.get('confinement') != 'strict':
        return []
    result = _call('connections?select=all&snap=' + snap['name'])
    choices = []
    for plug in result['plugs']:
        interface, key = plug.get('interface'), plug.get('plug', '')
        if plug.get('snap') != snap['name'] or interface not in _ACCESS or not _NAME.fullmatch(key):
            continue
        links = plug.get('connections') or []
        if links and (len(links) != 1 or links[0].get('snap') not in ('core', 'snapd')
                      or links[0].get('slot') != interface):
            continue
        choices.append(dict(id=key, label=_ACCESS[interface], connected=bool(links),
                            interface=interface, system=links[0]['snap'] if links else ''))
    return sorted(choices, key=lambda row: row['label'])


def _permission_text(confinement):
    if confinement == 'classic':
        return 'Full access. This app can read and change your files and settings.'
    return 'This app runs with restrictions. Some permissions are granted automatically.'


def _desktop(local):
    for app in local.get('apps', []):
        match = re.fullmatch(r'/var/lib/snapd/desktop/applications/([A-Za-z0-9._+-]+\.desktop)',
                             app.get('desktop-file', ''))
        if match:
            return match[1]
    return ''


def _media(snap, kind):
    return [entry['url'] for entry in snap.get('media', []) if entry.get('type') == kind
            and entry.get('url', '').startswith('https://')][:10]


def _item(snap, local=None, upgrade=False):
    if local and snap['id'] != local.get('id'):
        raise _Error(_CHANGED)
    publisher, verified = _publisher(snap)
    name = snap['name']
    installed = local or {}
    channel = _tracking(installed or snap)
    choices = _channels(snap)
    # Prefer the current track. Do not silently switch to a preview release.
    tracks = sorted(choices, key=lambda c: (c.split('/')[0] != channel.split('/')[0],
                                            c.split('/')[0], _RISKS.index(c.split('/')[-1])))
    if not local:
        channel = next((c for c in tracks if c.endswith('/stable')), channel)
    release = snap if upgrade else choices.get(channel, local or snap)
    ids = snap.get('common-ids') or []
    icon = snap.get('icon', '')
    if not icon.startswith('https://'):
        icon = next(iter(_media(snap, 'icon')), '')
    if not icon and local:
        icon = f'/snap/{name}/current/meta/gui/icon.png'
    categories = (c.get('name') for c in snap.get('categories', []))
    releases = {key: dict(version=_line(value['version']),
                          permissions=_permission_text(value['confinement']))
                for key, value in choices.items()} if snap.get('channels') else {}
    return dict(provider='snap', id=name, name=name, snapId=snap['id'],
                commonId=_line(ids[0]) if len(ids) == 1 else '',
                title=_line(snap.get('title')) or name, summary=_line(snap.get('summary'), 512),
                description=(snap.get('description') or '')[:8192],
                version=_line(release.get('version')), installed=bool(local),
                installedVersion=_line(installed.get('version')),
                installedRevision=str(installed.get('revision', '')),
                upgradable=bool(local and upgrade and not _held(local)),
                origin='Snap Store', scope='system', publisher=publisher, verified=verified,
                channel=channel, channels=tracks, releases=releases, desktop=_desktop(installed),
                permissions=_permission_text((local or release)['confinement']),
                icon=icon, screenshots=_media(snap, 'screenshot'),
                category=next((_CATEGORY[c] for c in categories if c in _CATEGORY), ''))


def _catalog(request):
    op = request['op']
    installed = _installed()
    if op in ('catalog', 'updates'):
        updates = {}
        if op == 'updates':
            updates = {snap['name']: snap for snap in _rows('find?select=refresh') if _app(snap)}
        items = []
        for local in installed.values():
            if not _app(local) or not local.get('apps'):
                continue
            candidate = updates.get(local['name'])
            if candidate and candidate['id'] == local['id'] and not _held(local):
                items.append(_item(candidate, local, True))
            else:
                items.append(_item(local, local))
        return {'items': items}
    query = request.get('query', '').strip()
    path = 'find?' + (urlencode({'q': query[:256]}) if query else 'category=featured')
    items = []
    for snap in _rows(path):
        if not _app(snap):
            continue
        local = installed.get(snap['name'])
        if local and (local.get('id') != snap['id'] or not _app(local)):
            continue
        items.append(_item(snap, local))
    return {'items': items}


def _target(request):
    item = request['item']
    name = item['name']
    if not _NAME.fullmatch(name) or item['id'] != name or item.get('provider') != 'snap':
        raise _Error(_CHANGED)
    local = _installed(name).get(name)
    if local and (not _app(local) or local['id'] != item['snapId']):
        raise _Error(_CHANGED)
    return name, local


def _detail(request):
    name, local = _target(request)
    reply = {}
    try:
        snap = _find(name)
    except _Error as exc:
        if not local:
            raise
        snap = local
        reply['message'] = str(exc)
    if snap['id'] != request['item']['snapId']:
        raise _Error(_CHANGED)
    item = _item(snap, local)
    if (local and request['item'].get('upgradable') and not _held(local)
            and request['item'].get('installedRevision') == str(local['revision'])):
        item.update(upgradable=True, version=request['item']['version'])
    if local:
        item['access'] = _access(local)
    reply['items'] = [item]
    return reply


def _held(local):
    return any(local.get(k) for k in ('hold', 'gating-hold', 'cohort-key'))


def _release(name, local, channel):
    if not _CHANNEL.fullmatch(channel):
        raise _Error('Choose an available release and try again.')
    if local and channel == _tracking(local):
        # The actual candidate respects validation sets and rollout policy.
        # The newest release on a public channel may be different.
        for snap in _rows('find?select=refresh'):
            if snap.get('name') == name and _app(snap):
                return snap, snap
        raise _Error('There is no update for this app. Reload Store to check again.')
    snap = _find(name)
    release = _channels(snap).get(channel)
    if not release:
        raise _Error('This release is no longer available. Choose another one.')
    return snap, release


def _review(request, *, passwordless=False):
    name, local = _target(request)
    action = request['action']
    item = request['item']
    if action not in ('install', 'update', 'remove', 'connect', 'disconnect'):
        raise _Error('This change isn’t supported.')
    if bool(local) != (action != 'install') or bool(local) != item['installed']:
        raise _Error(_CHANGED)
    if local and str(local['revision']) != item['installedRevision']:
        raise _Error(_CHANGED)
    if _rows('changes?select=in-progress&for=' + name):
        raise _Error(_BUSY)

    endpoint = 'snaps/' + name
    payload = dict(action=action)
    confirm = action.capitalize()
    snap = local
    if action in ('install', 'update'):
        if local and _held(local):
            raise _Error('Updates for this app are on hold or managed separately.')
        channel = request.get('channel') or item['channel']
        snap, release = _release(name, local, channel)
        revision = str(release['revision'])
        if (snap['id'] != item['snapId'] or not re.fullmatch('[1-9][0-9]*', revision)
                or release['confinement'] not in ('strict', 'classic')):
            raise _Error(_CHANGED)
        payload = dict(action='refresh' if local else 'install', revision=revision, channel=channel)
        if release['confinement'] == 'classic':
            payload['classic'] = True
        version = _line(release['version'])
        release_label = channel
        if local:
            version = _line(local['version']) + ' → ' + version
            if _tracking(local) != channel:
                confirm = 'Change Release'
                release_label = _tracking(local) + ' → ' + channel
        size = int(release.get('size') or release.get('download-size') or 0)
        notes = [] if release_label == 'latest/stable' else [f'{version} · {release_label}']
        if not channel.endswith('/stable'):
            notes.append('This is a test release. Some features may not work.')
        notes.append(_permission_text(release['confinement']))
        if size > 0:
            notes.append(f'Download about {max(1, round(size / 1000000))} MB for the app.')
        notes.append('Updates are automatic.')
    elif action == 'remove':
        notes = [f"Version {_line(local['version'])}. This removes the app and its settings for everyone. "
                 "Save anything you need first."]
    else:
        permission = next((p for p in _access(local) if p['id'] == request['permission']), None)
        if not permission or permission['connected'] == (action == 'connect'):
            raise _Error(_CHANGED)
        endpoint = 'interfaces'
        # Empty snap selects the system slot in snapd. Never accept an
        # endpoint, slot or plug from the caller without rediscovering it.
        payload.update(plugs=[dict(snap=name, plug=permission['id'])],
                       slots=[dict(snap=permission['system'], slot=permission['interface'])])
        confirm = 'Allow Access' if action == 'connect' else 'Turn Off Access'
        notes = ['Permission · ' + permission['label'], 'Reopen the app for the change to take effect.']

    title = _line(snap.get('title'), 64) or name
    question = f'{confirm} {title}?'
    if action in ('connect', 'disconnect'):
        verb = 'Allow' if action == 'connect' else 'Turn off'
        question = f"{verb} {permission['label'].lower()} access for {title}?"
    elif confirm == 'Change Release':
        question = f'Change the release for {title}?'
    publisher, verified = _publisher(snap)
    source = 'Snap Store'
    if publisher:
        source += ' · ' + ('Verified publisher ' if verified else 'Publisher ') + publisher
    notes.insert(0, source)
    permission = ('Your account can make this change without a password.' if passwordless else
                  'You may need an administrator’s password.')
    notes.insert(0, 'For everyone on this computer. ' + permission + '\n')
    details = 'Snap Store · ' + name
    if action in ('install', 'update'):
        details += f'\n{version} · {release_label} · Revision {revision}\nExtra components may be installed.'
    return dict(title=question, passwordless=passwordless, body='\n'.join(notes), details=details, confirm=confirm,
                name=name, snapId=snap['id'], publisherId=(snap.get('publisher') or {}).get('id', ''),
                previous=str(local['revision']) if local else '', endpoint=endpoint, payload=payload,
                previousChannel=_tracking(local) if local else '')


def _wait(change, progress):
    deadline = time.monotonic() + 45 * 60
    failures = 0
    last = None
    while time.monotonic() < deadline:
        try:
            result = _call('changes/' + change)
            failures = 0
        except _Lost:
            # A snapd restart can interrupt a successful operation. Repeat
            # the read only, always for this exact change.
            failures += 1
            if failures > 4:
                raise
            time.sleep(failures)
            continue
        if not isinstance(result, dict) or result.get('id') != change:
            raise _Lost(_UNCERTAIN)
        if result.get('ready'):
            if result.get('status') != 'Done' or result.get('err'):
                raise _Error('The change didn’t finish. Reload Store to check the app and try again.')
            return
        tasks = result.get('tasks') or []
        completed = sum(t.get('status') == 'Done' for t in tasks)
        active = next((t for t in tasks if t.get('status') == 'Doing'), {})
        text = {'download-snap': 'Downloading…', 'validate-snap': 'Checking the download…',
                'link-snap': 'Setting up the app…', 'remove-snap-data': 'Removing app data…',
                'auto-connect': 'Setting up access…'}.get(active.get('kind'), 'Applying changes…')
        counters = active.get('progress') or {}
        total = counters.get('total', 0)
        partial = min(1, max(0, counters.get('done', 0) / total)) if total else 0
        fraction = min(.99, round((completed + partial) / len(tasks), 2)) if tasks else -1
        if (text, fraction) != last:
            progress(text, fraction)
            last = text, fraction
        time.sleep(.6)
    raise _Lost(_UNCERTAIN)


def _verify(plan):
    name = plan['name']
    local = _installed(name).get(name)
    payload = plan['payload']
    action = payload['action']
    if action == 'remove':
        if local:
            raise _Lost(_UNCERTAIN)
        return 'The app was removed.'
    if not local or local.get('id') != plan['snapId']:
        raise _Lost(_UNCERTAIN)
    if action in ('connect', 'disconnect'):
        if (str(local['revision']) != plan['previous']
                or not any(p['id'] == payload['plugs'][0]['plug']
                           and p['interface'] == payload['slots'][0]['slot']
                           and p['connected'] == (action == 'connect') for p in _access(local))):
            raise _Lost(_UNCERTAIN)
        return 'Access was changed. Reopen the app for it to take effect.'
    if (str(local['revision']) != payload['revision'] or _tracking(local) != payload['channel']
            or local.get('status') != 'active'):
        raise _Lost(_UNCERTAIN)
    return 'The app was installed.' if action == 'install' else 'The app was updated.'


def _passwordless():
    # Never probe sudo during a read or in Preview. Test sockets and the
    # disposable root launcher must stay on their own connection as well.
    if os.getuid() == 0 or _SOCKET != '/run/snapd.socket' or not os.access(_SUBMIT, os.X_OK):
        return False
    try:
        listing = subprocess.run([*_SUDO, '-l', '--', _SUBMIT], stdin=subprocess.DEVNULL,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3)
        if listing.returncode:
            return False
        # Listing alone can succeed with an unrelated NOPASSWD rule. Use
        # the same command as submit, with a read-only request on stdin.
        check = subprocess.run([*_SUDO, '--', _SUBMIT], input=b'check-policy\n',
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=3)
        return check.returncode == 0 and check.stdout == f'OK {os.getuid()}\n'.encode()
    except (OSError, subprocess.TimeoutExpired):
        return False


def _digest(plan):
    return hashlib.sha256(json.dumps(plan, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def _submit(request, plan):
    # An automatic refresh may have finished while the online lookup ran.
    # Do not reinstall an older build over the newly installed one.
    if request['action'] == 'update':
        _, current = _target(request)
        if (not current or _held(current) or str(current['revision']) != plan['previous']
                or _tracking(current) != plan['previousChannel']):
            raise _Error(_CHANGED)
    return _call(plan['endpoint'], plan['payload'], interactive=not plan['passwordless'])


def _submit_with_sudo(request, plan):
    if not _passwordless():
        raise _Error('Permission has changed. Review the app again. Nothing was changed.')
    item = request['item']
    fields = [request['action'], item['name'], item['snapId'], item.get('installedRevision', ''),
              request.get('channel') or item.get('channel', ''), _digest(plan)]
    # Losing the reply after sending is ambiguous. Never send the POST again
    # through the ordinary interactive route.
    try:
        result = subprocess.run([*_SUDO, '--', _SUBMIT], input=json.dumps(fields).encode() + b'\n',
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=270)
        if result.returncode == 0:
            reply = json.loads(result.stdout)
            if isinstance(reply, dict):
                if isinstance(reply.get('error'), str):
                    raise _Error(reply['error'])
                change = reply.get('change')
                if isinstance(change, str) and re.fullmatch('[0-9]{1,20}', change):
                    return change
    except (OSError, ValueError, subprocess.TimeoutExpired):
        pass
    raise _Lost(_UNCERTAIN)


def _apply(request, progress):
    progress('Checking the app…', -1)
    passwordless = (request['action'] in _APP_CHANGES and
                    request.get('plan', {}).get('passwordless') is True)
    plan = _review(request, passwordless=passwordless)
    if plan != request.get('plan'):
        raise _Error(_CHANGED)
    if not passwordless:
        progress('Waiting for permission…', -1)
    try:
        change = _submit_with_sudo(request, plan) if passwordless else _submit(request, plan)
        _wait(change, progress)
        message = _verify(plan)
    except _Lost:
        # snapd may still own the change. Don't dispatch another queued job.
        return {'error': _UNCERTAIN, 'uncertain': True}
    progress(message, 1)
    return {'message': message}


def handle(request, progress):
    try:
        op = request['op']
        if op in ('catalog', 'search', 'updates'):
            return _catalog(request)
        if op == 'detail':
            return _detail(request)
        if op == 'review':
            allowed = request['action'] in _APP_CHANGES and _passwordless()
            return {'plan': _review(request, passwordless=allowed)}
        if op == 'apply':
            return _apply(request, progress)
        return {'error': 'This request isn’t supported.'}
    except _Error as exc:
        if str(exc) == _UNAVAILABLE:
            return {'error': str(exc), 'missing': True}
        return {'error': str(exc)}
    except (KeyError, TypeError, ValueError, IndexError, AttributeError, OverflowError):
        return {'error': _INVALID}


# Installed separately as a root-owned, non-setuid command. Python's isolated
# mode excludes user modules. Accept only identity, release and a digest.
# Reconstruct every operation from snapd, including classic confinement.
def _run_submit():
    if (not sys.flags.isolated or not sys.flags.no_site or os.getuid() or os.geteuid()
            or len(sys.argv) != 1 or not os.environ.get('SUDO_UID', '').isdigit()):
        return 1
    os.chdir('/')
    line = sys.stdin.buffer.readline(4097)
    if line == b'check-policy\n':
        print('OK', os.environ['SUDO_UID'])
        return 0
    if len(line) > 4096 or not line.endswith(b'\n'):
        return 1
    try:
        fields = json.loads(line)
        if not isinstance(fields, list) or not all(isinstance(v, str) for v in fields):
            return 1
        action, name, identity, previous, channel, digest = fields
        if action not in _APP_CHANGES or not re.fullmatch('[0-9a-f]{64}', digest):
            return 1
        item = dict(provider='snap', id=name, name=name, snapId=identity, channel=channel,
                    installed=action != 'install', installedRevision=previous)
        request = dict(action=action, item=item)
        plan = _review(request, passwordless=True)
        if _digest(plan) != digest:
            raise _Error(_CHANGED)
        print(json.dumps(dict(change=_submit(request, plan))))
    except _Lost:
        return 1
    except _Error as exc:
        print(json.dumps(dict(error=str(exc))))
    except (KeyError, TypeError, ValueError, IndexError, AttributeError, OverflowError):
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(_run_submit())
