# SPDX-License-Identifier: GPL-2.0-or-later
"""Flatpak support for the Store worker. Runs as the account using Store.

Catalog reads never refresh a remote. A review resolves the real transaction,
then refuses to cross libflatpak's ready boundary. Apply resolves it again
and only proceeds if that exact set of changes was approved.
"""
import base64
import fcntl
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile
import time
import unicodedata
from urllib.parse import urlsplit
import urllib.request
from xml.etree import ElementTree as XML

import gi
try:
    gi.require_version('Flatpak', '1.0')
except ValueError as error:
    raise ImportError('Flatpak support unavailable') from error
from gi.repository import Flatpak as F, Gio, GLib


ARCH = F.get_default_arch()
FLATHUB = 'https://dl.flathub.org/repo'
AS_ROOT = '/usr/lib/lumenstep/as-root'
FLATHUB_URLS = (FLATHUB, 'https://flathub.org/repo')
CHANGED = 'This software has changed. Check the details and review it again.'
LIMIT = 1024 * 1024
FEATURED = {'org.gimp.GIMP', 'org.kde.krita', 'org.inkscape.Inkscape',
            'org.videolan.VLC', 'org.libreoffice.LibreOffice', 'org.blender.Blender',
            'org.audacityteam.Audacity', 'org.mozilla.firefox'}


class Problem(Exception):
    """A short explanation suitable for the person using Store."""


def _text(value, limit=300):
    # A title from a source must not add a new line to a trusted review or
    # change the direction of the text that describes where an app comes from.
    value = ' '.join((value or '').split())
    return ''.join(c for c in value[:limit] if unicodedata.category(c) not in ('Cc', 'Cf'))


def _https(url):
    try:
        parts = urlsplit(url)
        return (parts.scheme == 'https' and parts.hostname and not parts.username
                and not parts.password and '@' not in parts.netloc
                and not (parts.query or parts.fragment) and '\\' not in url
                and _text(url, 2048) == url and ' ' not in url)
    except ValueError:
        return False


def _user_installation():
    # On first use libflatpak creates the repository in several steps.
    # Concurrent search, inventory and file review must not open it halfway
    # through. Release the lock before doing any catalog or network work.
    directory = Path(GLib.get_user_runtime_dir()) / 'lumenstep' / 'store'
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (directory / 'flatpak-init.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return F.Installation.new_user()


def _installations():
    yield _user_installation()
    try:
        yield from F.get_system_installations()
    except GLib.Error as error:
        if not error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.NOT_FOUND):
            raise


def _origin(remote):
    # A local alias or a repository-supplied title is not proof of provenance.
    url = remote.get_url() or ''
    if url.rstrip('/') in FLATHUB_URLS and remote.get_gpg_verify():
        return 'Flathub'
    label = _text(remote.get_name(), 128)
    if label.casefold() == 'flathub':
        return _text(urlsplit(url).hostname, 128) or 'Other source'
    return label


def _address(remote):
    # Configured URLs can contain credentials. Keep those out of the UI and
    # out of the review payload, while still binding approval to the full URL.
    raw = remote.get_url() or ''
    address = urlsplit(raw)
    if address.username or address.password or address.query or address.fragment:
        return address.hostname or 'Private source'
    return _text(raw, 2048)


def _fingerprint(remote):
    return hashlib.sha256((remote.get_url() or '').encode()).hexdigest()


def _source(db, remote):
    name = remote.get_name()
    return dict(id=f'{db.get_id()}:{name}', name=name, title=_origin(remote),
                scope='user' if db.get_is_user() else 'system', installation=db.get_id(),
                url=_address(remote), addressHash=_fingerprint(remote), enabled=not remote.get_disabled(),
                signed=remote.get_gpg_verify())


def _ref_id(db, name, ref):
    return f'{db.get_id()}:{name}:{ref}'


def _app(db, source, ref):
    _, app_id, _, branch = ref.split('/')
    return dict(id=_ref_id(db, source['name'], ref), name=app_id, ref=ref,
                installation=db.get_id(), scope=source['scope'], remote=source['name'],
                origin=source['title'], channel=branch)


def _category(component):
    groups = set(c.text for c in component.findall('categories/category'))
    for name in ('Graphics', 'AudioVideo', 'Audio', 'Video', 'Office', 'Development',
                 'Network', 'Game', 'Science', 'Education', 'System', 'Settings'):
        if name in groups:
            return name
    return 'Utility'


class _Reader(XML.TreeBuilder):
    """Stream the local XML catalog without expanding user-defined entities."""

    def __init__(self):
        super().__init__()
        self.batch = []

    def doctype(self, *args):
        raise ValueError('Unexpected catalog document type')

    def end(self, tag):
        element = super().end(tag)
        if tag == 'component':
            self.batch.append(element)
        return element


def _records(stream):
    reader = _Reader()
    parser = XML.XMLParser(target=reader)
    total = 0
    while chunk := stream.read(128 * 1024):
        total += len(chunk)
        if total > 512 * LIMIT:
            raise ValueError('Catalog is too large')
        parser.feed(chunk)
        yield from reader.batch
        reader.batch.clear()
    parser.close()


def _components(stream):
    languages = GLib.get_language_names()

    def field(component, key, limit=300):
        options = {child.get('{http://www.w3.org/XML/1998/namespace}lang', 'C'): child
                   for child in component.findall(key)}
        for lang in languages:
            if lang in options:
                return _text(' '.join(options[lang].itertext()), limit)
        return ''

    for component in _records(stream):
        try:
            if component.get('type') not in ('desktop-application', 'desktop'):
                continue
            ref = component.findtext("bundle[@type='flatpak']", '').strip()
            if not ref.startswith('app/'):
                continue
            parsed = F.Ref.parse(ref)
            if parsed.get_arch() != ARCH or parsed.format_ref() != ref:
                continue
            name = parsed.get_name()
            title = field(component, 'name', 120) or name
            release = component.find('releases/release')
            version = _text(release.get('version'), 80) if release is not None else ''
            publisher = field(component, 'developer/name') or field(component, 'developer_name')
            shots = []
            for shot in component.findall('screenshots/screenshot'):
                link = shot.findtext("image[@type='source']", '')
                if _https(link):
                    shots.append(link)
            icon = component.findtext("icon[@type='cached']", '')
            if not re.fullmatch(r'[\w.+-]+\.png', icon):
                icon = ''
            yield dict(ref=ref, title=title, summary=field(component, 'summary'),
                       description=field(component, 'description', 3000), version=version,
                       publisher=publisher, category=_category(component), icon=icon,
                       screenshots=shots[:6])
        except GLib.Error:
            continue
        finally:
            component.clear()


def _cache(name):
    return Path(GLib.get_user_cache_dir()) / 'lumenstep' / 'store' / name


def _save(path, data):
    tmp = None
    try:
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False, mode='w') as output:
            tmp = Path(output.name)
            json.dump(data, output, ensure_ascii=False)
        tmp.replace(path)
    except OSError:
        if tmp:
            tmp.unlink(missing_ok=True)


def _read(path, fallback):
    try:
        value = json.loads(path.read_bytes())
        return value if isinstance(value, dict) else fallback
    except (ValueError, OSError):
        return fallback


def _index(remote):
    folder = Path(remote.get_appstream_dir(ARCH).get_path())
    source = folder / 'appstream.xml'
    if not source.is_file():
        source = folder / 'appstream.xml.gz'
    info = source.stat()
    key = hashlib.sha256(os.fsencode(source)).hexdigest()
    cache = _cache('flatpak-' + key + '.json')
    stamp = [1, info.st_mtime_ns, info.st_ino, info.st_size, GLib.get_language_names()]
    saved = _read(cache, {})
    if saved.get('stamp') == stamp and isinstance(saved.get('apps'), list):
        return saved['apps']
    with (gzip.open if source.suffix == '.gz' else open)(source, 'rb') as stream:
        apps = list(_components(stream))
    for app in apps:
        if app['icon']:
            app['icon'] = str(folder / 'icons' / '64x64' / app['icon'])
    _save(cache, dict(stamp=stamp, apps=apps))
    return apps


def _installed(db, inst, available):
    root = Path(db.get_path().get_path()) / 'exports' / 'share'
    # A second branch may be installed but only one owns the exported launcher.
    entry = root / 'applications' / (inst.get_name() + '.desktop')
    desktop = entry.name if inst.get_is_current() and entry.is_file() else ''
    app_id = _ref_id(db, inst.get_origin(), inst.format_ref())
    commit = inst.get_commit() or ''
    return dict(installed=True, commit=commit, desktop=desktop,
                installedVersion=_text(inst.get_appdata_version(), 80) or commit[:10],
                upgradable=bool(commit and available.get(app_id) == commit))


def _search(items, query):
    terms = query.casefold().split()
    if not terms:
        featured = [i for i in items if i['name'] in FEATURED and i['channel'] == 'stable']
        return featured or sorted(items, key=lambda i: i['title'].casefold())[:12]

    def rank(item):
        title = item['title'].casefold()
        return (title != query.casefold(), not title.startswith(query.casefold()), title)

    hits = []
    for item in items:
        words = ' '.join(item.get(k, '') for k in ('title', 'name', 'summary', 'publisher'))
        words = words.casefold()
        if all(term in words for term in terms):
            hits.append(item)
    return sorted(hits, key=rank)[:100]


def _catalog(op, query, progress):
    rows, remotes, failed = {}, [], []
    updates = _cache('flatpak-updates.json')
    available = _read(updates, {})
    checking = op == 'updates'
    for db in _installations():
        db.set_no_interaction(True)
        stores = db.list_remotes()
        sources = {r.get_name(): _source(db, r) for r in stores}
        installed = db.list_installed_refs_by_kind(F.RefKind.APP)
        if checking:
            try:
                progress('Checking for Flatpak updates…')
                pending = {ref.format_ref() for ref in db.list_installed_refs_for_update()}
                for inst in installed:
                    key = _ref_id(db, inst.get_origin(), inst.format_ref())
                    if inst.format_ref() in pending:
                        available[key] = inst.get_commit()
                    else:
                        available.pop(key, None)
            except GLib.Error:
                failed.append('Flatpak updates')
        for inst in installed:
            name = inst.get_origin() or ''
            source = sources.get(name, dict(name=name, title=name or 'Local file',
                                            scope='user' if db.get_is_user() else 'system'))
            app = _app(db, source, inst.format_ref())
            app.update(_installed(db, inst, available))
            app.update(version=app['installedVersion'], title=_text(inst.get_appdata_name(), 120)
                       or inst.get_name(), summary=_text(inst.get_appdata_summary()))
            rows[app['id']] = app
        for remote in stores:
            source = sources[remote.get_name()]
            if remote.get_noenumerate():
                continue  # private origin for an individual local bundle
            remotes.append(source)
            if not source['enabled'] or not source['signed']:
                continue
            if op != 'catalog':
                try:
                    stamp = Path(remote.get_appstream_timestamp(ARCH).get_path())
                    if checking or not stamp.exists() or time.time() - stamp.stat().st_mtime > 86400:
                        progress('Getting apps from ' + source['title'] + '…')
                        db.update_appstream_sync(source['name'], ARCH, None, None)
                except (GLib.Error, OSError):
                    failed.append(source['title'])
            try:
                apps = _index(remote)
            except (OSError, GLib.Error, ValueError, XML.ParseError, EOFError):
                failed.append(source['title'])
                continue
            for meta in apps:
                row = _app(db, source, meta['ref'])
                row.update(rows.get(row['id'], {}))
                row.update({k: v for k, v in meta.items() if v and k not in ('description', 'screenshots')})
                if row.get('installed') and not row['upgradable']:
                    row['version'] = row['installedVersion']
                rows[row['id']] = row
    if checking:
        _save(updates, available)
    items = list(rows.values())
    if op == 'search':
        items = _search(items, query)
    result = dict(items=items, remotes=remotes)
    if failed:
        result['message'] = 'Couldn’t check ' + ', '.join(dict.fromkeys(failed)) + '. Showing saved apps.'
    return result


def _keyfile(data):
    key = GLib.KeyFile.new()
    key.load_from_data(data.decode('utf-8'), len(data), GLib.KeyFileFlags.NONE)
    return key


def _permissions(metadata):
    """Summarize declared access. Never imply a sandbox makes an app safe."""
    if metadata is None:
        return 'Access details aren’t available.'
    access = []
    for key, names in (
        ('filesystems', {'home': 'home folder', 'host': 'files on this computer',
                         'xdg-documents': 'Documents', 'xdg-download': 'Downloads',
                         'xdg-pictures': 'Pictures', 'xdg-music': 'Music', 'xdg-videos': 'Videos'}),
        ('devices', {'all': 'all devices', 'dri': 'graphics processor', 'usb': 'USB devices'}),
        ('sockets', {'x11': 'other windows on X11', 'fallback-x11': 'other windows on X11',
                     'pulseaudio': 'sound and microphone', 'system-bus': 'system services',
                     'session-bus': 'other apps and services', 'ssh-auth': 'SSH agent'}),
        ('shared', {'network': 'network'})):
        try:
            values = metadata.get_string_list('Context', key)
        except GLib.Error:
            continue
        for value in values:
            if value.startswith('!'):
                continue
            name, _, mode = value.partition(':')
            if name in names:
                label = names[name]
            elif key == 'filesystems':
                label = _text(name, 100)
            elif key == 'devices' or (key == 'sockets' and name != 'wayland'):
                label = _text(name, 80)
            else:
                continue
            access.append(label + (' (read only)' if mode == 'ro' else ''))
    if metadata.has_group('System Bus Policy') or metadata.has_group('Session Bus Policy'):
        access.append('other apps and services')
    if not access:
        return 'The app can ask for access while you use it.'
    return 'Requested access includes ' + ', '.join(dict.fromkeys(access)) + '.'


def _find(db, ref):
    parsed = F.Ref.parse(ref)
    try:
        return db.get_installed_ref(parsed.get_kind(), parsed.get_name(),
                                    parsed.get_arch(), parsed.get_branch())
    except GLib.Error as error:
        if error.matches(F.error_quark(), F.Error.NOT_INSTALLED):
            return None
        raise


def _target(db, item):
    ref, name = item['ref'], item['remote']
    parsed = F.Ref.parse(ref)
    if (item['id'] != _ref_id(db, name, ref) or parsed.format_ref() != ref
            or parsed.get_kind() != F.RefKind.APP or item['name'] != parsed.get_name()):
        raise Problem(CHANGED)
    return ref, name, _find(db, ref)


def _detail(db, item):
    ref, remote, installed = _target(db, item)
    # The window may have stayed open across a commit. Never echo its stale
    # installed flag, version, permissions or launch target back to it.
    row = dict(item)
    for key in ('installed', 'installedVersion', 'commit', 'upgradable', 'desktop', 'permissions'):
        row.pop(key, None)
    if installed and installed.get_origin() == remote:
        row.update(_installed(db, installed, _read(_cache('flatpak-updates.json'), {})))
        if not row['upgradable']:
            row['version'] = row['installedVersion']
        row['permissions'] = _permissions(_keyfile(installed.load_metadata().get_data()))
    try:
        for meta in _index(db.get_remote_by_name(remote)):
            if meta['ref'] == ref:
                row.update(description=meta['description'], screenshots=meta['screenshots'])
                break
    except (OSError, GLib.Error, ValueError, XML.ParseError, EOFError):
        pass
    # Details still open offline. Only the fresh transaction is authoritative.
    if 'permissions' not in row:
        parsed = F.Ref.parse(ref)
        try:
            candidate = db.fetch_remote_ref_sync(remote, F.RefKind.APP, parsed.get_name(),
                                                  parsed.get_arch(), parsed.get_branch())
            data = candidate.get_metadata()
            if data:
                row['permissions'] = _permissions(_keyfile(data.get_data()))
        except GLib.Error:
            pass
    return dict(items=[row])


def _scope(db):
    if db.get_is_user():
        return 'Only for your account. No administrator password is needed.'
    return 'For everyone on this computer. You may need an administrator’s password.'


def _plan(title, body, confirm, target):
    return dict(title=title, body=body, confirm=confirm, target=target)


def _progress(tx, progress):
    def started(tx, op, status):
        component = op.get_ref().startswith('runtime/')
        label = {'install': 'Installing', 'update': 'Updating', 'uninstall': 'Removing',
                 'install-bundle': 'Installing'}[op.get_operation_type().value_nick]
        label += ' a required component…' if component else ' app files…'
        progress(label)
        status.set_update_frequency(200)
        status.connect('changed', lambda p: progress(label, p.get_progress() / 100))
    tx.connect('new-operation', started)


def _operation(db, op):
    name = op.get_remote() or ''
    action = op.get_operation_type().value_nick
    if action != 'uninstall':
        remote = db.get_remote_by_name(name)
        if not remote.get_gpg_verify() or remote.get_disabled() or not op.get_commit():
            raise Problem('This source can’t verify the download. Choose another source.')
        url = _address(remote)
    else:
        url = ''
    ref = op.get_ref()
    old = _find(db, ref)
    return dict(action=action, ref=ref, remote=name, url=url, commit=op.get_commit() or '',
                previous=old.get_commit() if old else '', size=op.get_download_size(),
                addressHash=_fingerprint(remote) if url else '')


def _resolved(db, tx, item, action):
    changes = [op for op in tx.get_operations() if not op.get_is_skipped()]
    ops = [_operation(db, op) for op in changes]
    target = next((op for op in ops if op['ref'] == item['ref']), None)
    if not target or target['action'] != ('uninstall' if action == 'remove' else action):
        raise Problem(CHANGED)
    if action != 'remove' and (target['remote'] != item['remote'] or not target['commit']):
        raise Problem(CHANGED)
    if any(o['action'] == 'uninstall' and o != target for o in ops):
        raise Problem('This change would remove other software. Review those apps separately.')
    verb = action.capitalize()
    title = _text(item.get('title'), 120) or item['name']
    source = _text(item.get('origin') or item['remote'])
    branch = item['ref'].split('/')[-1]
    details = [f"{item['name']} · {branch}", _text(target['url'])]
    # Keep unfamiliar origins and non-stable releases visible before consent.
    if target['url'] and target['url'].rstrip('/') not in FLATHUB_URLS:
        source += ' · ' + _text(target['url'])
    lines = ['From ' + source, _scope(db)]
    if action == 'remove':
        details.append('Version ' + (_text(item.get('installedVersion')) or target['previous'][:10]))
        lines += ['', 'The app’s saved files and settings will stay on this computer.']
    else:
        if branch != 'stable':
            lines += ['', 'Release branch: ' + _text(branch)]
        if action == 'update':
            details.append('From ' + (_text(item.get('installedVersion')) or target['previous'][:10]))
        revision = target['commit'][:10]
        version = _text(item.get('version'))
        details.append(('Version ' + version + ' · ' if version and version != revision else '') +
                       'Revision ' + revision)
        metadata = next(op.get_metadata() for op in changes if op.get_ref() == item['ref'])
        lines += ['', _permissions(metadata)]
        extra = [o['action'].capitalize() + ' ' + o['ref'].split('/')[1] +
                 ' (' + _text(o['remote']) + ')' for o in ops if o != target]
        if extra:
            details += ['', 'Also needed for this app', *extra]
        other = sorted({_text(o['remote']) for o in ops if o['remote'] != target['remote']})
        if other:
            lines += ['', 'Also uses software from ' + ', '.join(other) + '.']
        lines += ['', 'Download up to ' + GLib.format_size(sum(o['size'] for o in ops)) + '.']
    plan = _plan(f'{verb} {title}?', '\n'.join(lines), verb,
                 dict(installation=db.get_id(), id=item['id'], changes=ops))
    plan['details'] = '\n'.join(details)
    return plan


def _run(tx, progress, resolve, approved):
    # Never accept a newly suggested remote in an ordinary install. libflatpak
    # can add one *before* emitting ready when given a .flatpakref or bundle.
    tx.set_no_interaction(approved is None)
    tx.connect('add-new-remote', lambda *_: False)
    tx.connect('choose-remote-for-ref', lambda *_: 0)
    _progress(tx, progress)
    plan = error = None

    def check(transaction):
        nonlocal plan, error
        try:
            plan = resolve(transaction)
            if approved is not None and plan != approved:
                raise Problem(CHANGED)
            return approved is not None
        except Exception as failure:
            # PyGObject does not propagate exceptions out of a signal handler.
            error = failure
            return False
    tx.connect('ready-pre-auth', check)
    tx.connect('ready', check)
    try:
        tx.run()
    except GLib.Error as failure:
        if error:
            raise error
        if approved is None and plan and failure.matches(F.error_quark(), F.Error.ABORTED):
            return plan
        if approved is not None and plan:
            db = tx.get_installation()
            db.drop_caches()
            completed = []
            for op in tx.get_operations():
                if op.get_is_skipped() or op.get_operation_type() == F.TransactionOperationType.UNINSTALL:
                    continue
                found = _find(db, op.get_ref())
                if found and found.get_commit() == op.get_commit():
                    completed.append(found.get_name())
            if completed:
                raise Problem('Installed ' + ', '.join(completed) +
                              '. Reload to check what still needs attention.') from failure
        raise
    if approved is None or not plan:
        raise Problem(CHANGED)
    return plan


def _transaction(db, item, action, approved, progress):
    ref, name, installed = _target(db, item)
    if action == 'install':
        if installed is not None:
            raise Problem('This app is already installed. Open its installed edition to manage it.')
    elif (not installed or installed.get_origin() != name
          or installed.get_commit() != item.get('commit')):
        raise Problem(CHANGED)
    tx = F.Transaction.new_for_installation(db)
    if action == 'install':
        remote = db.get_remote_by_name(name)
        if not remote.get_gpg_verify() or remote.get_disabled():
            raise Problem('Choose an enabled source that can verify this app.')
        tx.add_install(name, ref)
    elif action == 'update':
        tx.add_update(ref)
    elif action == 'remove':
        tx.add_uninstall(ref)
    else:
        raise Problem('This change is unavailable.')
    if db.get_is_user() and action != 'remove':
        tx.add_default_dependency_sources()
    plan = _run(tx, progress, lambda t: _resolved(db, t, item, action), approved)
    if approved is None:
        return dict(plan=plan)
    db.drop_caches()
    after = _find(db, ref)
    target = next(c for c in plan['target']['changes'] if c['ref'] == ref)
    if action == 'remove':
        confirmed = after is None
    else:
        confirmed = after and after.get_origin() == name and after.get_commit() == target['commit']
    if not confirmed:
        raise Problem('Couldn’t confirm the change. Reload to check what’s installed.')
    return dict(message={'install': 'App installed.', 'update': 'App updated.',
                         'remove': 'App removed.'}[action])


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        raise Problem('Couldn’t confirm the address for Flathub. Try again later.')


def _flathub():
    try:
        with urllib.request.build_opener(_NoRedirect()).open(
                FLATHUB + '/flathub.flatpakrepo', timeout=15) as response:
            return response.read(LIMIT + 1)
    except OSError as failure:
        raise Problem('Couldn’t reach Flathub. Check your connection and try again.') from failure


def _descriptor(data, group):
    if len(data) > LIMIT or b'\0' in data:
        raise Problem('Choose a valid Flatpak source or app file.')
    key = _keyfile(data)
    fields = key.get_keys(group)[0]
    if 'Version' in fields and key.get_string(group, 'Version') != '1':
        raise Problem('This file needs a newer version of Store.')
    if 'Subset' in fields or 'Filter' in fields:
        raise Problem('Store can’t apply this source’s restrictions. Choose another source.')
    return key


def _add_source(db, data, approved, progress, *, official=False, app=''):
    group = 'Flatpak Ref' if app else 'Flatpak Repo'
    keyfile = _descriptor(data, group)
    url = keyfile.get_string(group, 'Url')
    if not _https(url) or (official and url.rstrip('/') not in FLATHUB_URLS):
        raise Problem('Choose a software source with a secure web address.')
    if not official and url.rstrip('/') in FLATHUB_URLS:
        result = _add_source(db, _flathub(), approved, progress, official=True)
        if app and 'message' in result:
            result['message'] += ' Reopen the file to review the app.'
        return result
    try:
        key = base64.b64decode(''.join(keyfile.get_string(group, 'GPGKey').split()), validate=True)
    except (GLib.Error, ValueError) as failure:
        raise Problem('Ask the publisher for a source file that includes its signing key.') from failure
    # Validate before adding. On a failed key import some libflatpak versions
    # would leave a configured remote behind. Never use the user's keyring.
    with tempfile.TemporaryDirectory(prefix='lumen-key-') as home:
        check = subprocess.run(['/usr/bin/gpg', '--homedir', home, '--no-options', '--batch',
                                '--no-autostart', '--with-colons', '--show-keys'],
                               input=key, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               timeout=10)
    fingerprints = []
    primary = False
    for line in check.stdout.splitlines():
        if line.startswith(b'fpr:') and primary:
            fingerprints.append(line.split(b':')[9].decode('ascii'))
            primary = False
        elif line.startswith((b'pub:', b'sub:')):
            primary = line.startswith(b'pub:')
    if check.returncode or not fingerprints:
        raise Problem('This signing key is invalid. Ask the publisher for a new source file.')
    host = urlsplit(url).hostname
    name = 'flathub' if official else re.sub('[^a-z0-9.-]', '-', host)[:60]
    if not re.fullmatch(r'[a-z0-9][a-z0-9.-]*', name):
        raise Problem('This source address is not supported.')
    if any(name == r.get_name() or url.rstrip('/') == (r.get_url() or '').rstrip('/')
           for r in db.list_remotes()):
        raise Problem('A source with this name or address already exists. Check App Sources.')
    # Only accept the destination and signing key, never filesystem filters,
    # suggested dependency remotes or instructions from a downloaded file.
    remote = F.Remote.new(name)
    remote.set_url(url)
    remote.set_gpg_key(GLib.Bytes.new(key))
    remote.set_gpg_verify(True)
    if 'DefaultBranch' in keyfile.get_keys(group)[0]:
        branch = keyfile.get_string(group, 'DefaultBranch')
        F.Ref.parse(f'app/org.example.App/{ARCH}/{branch}')
        remote.set_default_branch(branch)
    label = 'Flathub' if official else name
    body = [_scope(db), '', url, '',
            'This source can provide apps and updates. Add it only if you trust the publisher.']
    if not official:
        body += ['', 'Check the signing key with the publisher.', *fingerprints]
    if app:
        body += ['', 'Reopen the file after adding this source to review the app.']
    plan = _plan(f'Add {label}?', '\n'.join(body), 'Add Source',
                 dict(url=url, sha256=hashlib.sha256(data).hexdigest(), name=name))
    if approved is None:
        return dict(plan=plan)
    if plan != approved:
        raise Problem(CHANGED)
    db.add_remote(remote, False)
    db.drop_caches()
    added = db.get_remote_by_name(name)
    if added.get_url() != url or not added.get_gpg_verify():
        raise Problem('Check App Sources to confirm the source was added.')
    progress('Getting apps from ' + label + '…')
    try:
        db.update_appstream_sync(name, ARCH, None, None)
    except GLib.Error:
        return dict(message='Source added. Choose Check for Updates to get its apps.')
    return dict(message='Source added.' + (' Reopen the file to review the app.' if app else ''))


def _remove_unasked(db, name):
    """Remove everyone's source as root, if this account needs no password for that."""
    scope = '--system' if db.get_id() == 'default' else '--installation=' + db.get_id()
    try:
        return subprocess.run([AS_ROOT, '--unasked', '/usr/bin/flatpak', 'remote-delete', scope, name],
                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL).returncode == 0
    except OSError:
        return False


def _delete_source(db, item, approved):
    name = item['name']
    remote = db.get_remote_by_name(name)
    source = _source(db, remote)
    if (source['id'] != item['id'] or source['url'] != item['url'] or remote.get_noenumerate()):
        raise Problem(CHANGED)
    if any(r.get_origin() == name for r in db.list_installed_refs()):
        raise Problem('Apps or components still use this source. Keep it for their updates.')
    body = f"{_scope(db)}\n\n{_text(source['url'])}\n\nApps from this source will leave the catalog."
    plan = _plan(f"Remove {source['title']}?", body, 'Remove Source', source)
    if approved is None:
        return dict(plan=plan)
    if plan != approved:
        raise Problem(CHANGED)
    if db.get_is_user() or not _remove_unasked(db, name):
        db.remove_remote(name)
    db.drop_caches()
    if any(r.get_name() == name for r in db.list_remotes()):
        raise Problem('Couldn’t confirm the removal. Check App Sources.')
    return dict(message='Source removed.')


def _ref_file(data, approved, progress):
    group = 'Flatpak Ref'
    key = _descriptor(data, group)
    name = key.get_string(group, 'Name')
    url = key.get_string(group, 'Url')
    if not _https(url):
        raise Problem('Choose a file that uses a secure software source.')
    if 'IsRuntime' in key.get_keys(group)[0] and key.get_boolean(group, 'IsRuntime'):
        raise Problem('This file contains a component. Open the app’s own file instead.')
    # The .flatpakref specification defaults to master, even when a source
    # has a different default branch for interactive browsing.
    branch = key.get_string(group, 'Branch') if 'Branch' in key.get_keys(group)[0] else 'master'
    ref = F.Ref.parse(f'app/{name}/{ARCH}/{branch}').format_ref()
    # add_install_flatpakref can change remotes before ready. Resolve a
    # configured source explicitly, or review adding just that source first.
    for db in _installations():
        for remote in db.list_remotes():
            if ((remote.get_url() or '').rstrip('/') == url.rstrip('/')
                    and remote.get_gpg_verify() and not remote.get_disabled()):
                app = _app(db, _source(db, remote), ref)
                app['title'] = name
                return _transaction(db, app, 'install', approved, progress)
    return _add_source(_user_installation(), data, approved, progress, app=name)


def _bundle(db, stream, approved, progress):
    # A bundle may create its own update origin before ready. Inspect a private
    # copy with BundleRef, and only pass it to a transaction after confirmation.
    # A canceled review can be terminated while copying a large file. An
    # anonymous file is reclaimed by the kernel even when the worker dies.
    with tempfile.TemporaryFile() as output:
        digest = hashlib.sha256()
        remaining = os.fstat(stream.fileno()).st_size
        space = os.fstatvfs(output.fileno())
        if remaining >= space.f_bavail * space.f_frsize:
            raise Problem('There isn’t enough space to open this file. Free up space and try again.')
        while remaining:
            block = stream.read(min(remaining, LIMIT))
            if not block:
                raise Problem(CHANGED)
            output.write(block)
            digest.update(block)
            remaining -= len(block)
        if stream.read(1):
            raise Problem(CHANGED)
        output.flush()
        file = Gio.File.new_for_path(f'/proc/self/fd/{output.fileno()}')
        bundle = F.BundleRef.new(file)
        if bundle.get_kind() != F.RefKind.APP or bundle.get_arch() != ARCH:
            raise Problem('Choose an app built for this computer.')
        if _find(db, bundle.format_ref()):
            raise Problem('This app is already installed. Open it in Store to check for updates.')
        origin = bundle.get_origin() or ''
        if origin and not _https(origin):
            raise Problem('This app lists an insecure address for updates. Choose another copy.')
        metadata = _keyfile(bundle.get_metadata().get_data())
        runtime = F.Ref.parse('runtime/' + metadata.get_string('Application', 'runtime'))
        body = [_scope(db), '', 'Only install this file if you trust the person who supplied it.',
                _permissions(metadata), 'Space needed ' + GLib.format_size(bundle.get_installed_size())]
        if origin:
            body += ['This file sets up updates from ' + origin]
        target = dict(ref=bundle.format_ref(), commit=bundle.get_commit(), sha256=digest.hexdigest())
        if not any(_find(where, runtime.format_ref()) for where in _installations()):
            for remote in db.list_remotes():
                if remote.get_disabled() or not remote.get_gpg_verify() or remote.get_noenumerate():
                    continue
                try:
                    found = db.fetch_remote_ref_sync(remote.get_name(), F.RefKind.RUNTIME,
                                                     runtime.get_name(), runtime.get_arch(), runtime.get_branch())
                except GLib.Error:
                    continue
                target.update(remote=remote.get_name(), runtime=found.format_ref(),
                              addressHash=_fingerprint(remote), revision=found.get_commit())
                body += ['', 'Also installs ' + runtime.get_name() + ' from ' + _origin(remote) +
                         ' (' + GLib.format_size(found.get_download_size()) + ').']
                break
            else:
                raise Problem('A component is missing. Add the app’s source in App Sources and try again.')
        plan = _plan(f'Install {bundle.get_name()}?', '\n'.join(body), 'Install', target)
        if approved is None:
            return dict(plan=plan)
        if approved != plan:
            raise Problem(CHANGED)
        tx = F.Transaction.new_for_installation(db)
        # Never download a suggested runtime-repository URL from a bundle.
        tx.set_disable_dependencies(True)
        tx.set_disable_related(True)
        if 'runtime' in target:
            tx.add_install(target['remote'], target['runtime'])
        tx.add_install_bundle(file, None)

        def verify(transaction):
            expected = {(target['ref'], target['commit'], 'install-bundle')}
            if 'runtime' in target:
                expected.add((target['runtime'], target['revision'], 'install'))
            actual = {(op.get_ref(), op.get_commit(), op.get_operation_type().value_nick)
                      for op in transaction.get_operations() if not op.get_is_skipped()}
            if actual != expected:
                raise Problem(CHANGED)
            return plan
        _run(tx, progress, verify, approved)
        db.drop_caches()
        installed = _find(db, target['ref'])
        if not installed or installed.get_commit() != target['commit']:
            raise Problem('Couldn’t confirm installation. Reload to check what’s installed.')
        return dict(message='App installed.')


def _local(path, approved, progress):
    extension = Path(path).suffix.lower()
    if extension not in ('.flatpak', '.flatpakrepo', '.flatpakref'):
        raise Problem('Choose a Flatpak app or source file.')
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            raise Problem('Choose a regular file.')
        if extension == '.flatpak':
            return _bundle(_user_installation(), stream, approved, progress)
        data = stream.read(LIMIT + 1)
        if len(data) > LIMIT:
            raise Problem('This source file is too large.')
        if extension == '.flatpakref':
            return _ref_file(data, approved, progress)
        return _add_source(_user_installation(), data, approved, progress)


def _request(request, progress):
    op = request['op']
    if op in ('catalog', 'search', 'updates'):
        return _catalog(op, request.get('query', ''), progress)
    if op not in ('review', 'apply', 'detail'):
        raise Problem('This action is unavailable.')
    approved = request.get('plan') if op == 'apply' else None
    if op == 'apply' and (not isinstance(approved, dict) or not approved):
        raise Problem(CHANGED)
    action = request['action'] if op != 'detail' else ''
    if action == 'file':
        return _local(request['path'], approved, progress)
    if action == 'add':
        return _add_source(_user_installation(), _flathub(), approved, progress, official=True)
    item = request['item']
    db = next((db for db in _installations() if db.get_id() == item['installation']), None)
    if db is None:
        raise Problem(CHANGED)
    if op == 'detail':
        db.set_no_interaction(True)
        return _detail(db, item)
    if action == 'delete':
        return _delete_source(db, item, approved)
    return _transaction(db, item, action, approved, progress)


def handle(request, progress):
    try:
        return _request(request, progress)
    except Problem as failure:
        return dict(error=str(failure))
    except GLib.Error as failure:
        for code, message in (
            (F.Error.OUT_OF_SPACE, 'There isn’t enough space. Free up some space and try again.'),
            (F.Error.NOT_AUTHORIZED, 'Permission wasn’t granted. Ask an administrator for help.'),
            (F.Error.PERMISSION_DENIED, 'Permission wasn’t granted. Ask an administrator for help.'),
            (F.Error.UNTRUSTED, 'Couldn’t verify this download. Choose another source.'),
            (F.Error.RUNTIME_NOT_FOUND, 'A component is missing. Check the app’s software source.'),
            (F.Error.REMOTE_USED, 'Some apps still need this source for updates.'),
            (F.Error.REF_NOT_FOUND, CHANGED), (F.Error.NOT_INSTALLED, CHANGED),
            (F.Error.ALREADY_INSTALLED, CHANGED)):
            if failure.matches(F.error_quark(), code):
                return dict(error=message)
        if request.get('op') == 'apply':
            return dict(error='Couldn’t finish. Reload to check what’s installed before trying again.', uncertain=True)
        return dict(error='Couldn’t read the software details. Check the source and try again.')
    except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired):
        return dict(error='Couldn’t open this app or source. Check the file and try again.')
