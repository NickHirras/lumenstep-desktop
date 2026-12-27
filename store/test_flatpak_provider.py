# SPDX-License-Identifier: GPL-2.0-or-later
"""Run with bash store/flatpak-test. Never touch the host installation."""
import base64
from concurrent.futures import ThreadPoolExecutor
import gzip
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

try:
    from . import flatpak_provider as fp
except ImportError:
    try:
        import flatpak_provider as fp
    except ImportError:
        fp = None


def catalog():
    return f"""<components>
    <component type="desktop-application">
      <id>org.example.Brush</id><name>Brush</name>
      <summary>Draw a picture</summary><description><p>Paint a scene</p></description>
      <bundle type="flatpak">app/org.example.Brush/{fp.ARCH}/stable</bundle>
      <icon type="cached">org.example.Brush.png</icon>
      <categories><category>Graphics</category></categories>
      <releases><release version="1.0" date="2025-01-01"/></releases>
      <developer><name>Example</name></developer>
      <screenshots><screenshot><image type="source">https://example.invalid/art.jpg</image>
      </screenshot></screenshots>
    </component>
    </components>""".encode()


@unittest.skipIf(fp is None, 'Needs Flatpak introspection')
class Parse(unittest.TestCase):
    def test_desktop_app(self):
        row, = fp._components(io.BytesIO(catalog()))
        self.assertEqual(row['title'], 'Brush')
        self.assertEqual(row['category'], 'Graphics')
        self.assertEqual(row['publisher'], 'Example')
        self.assertEqual(row['version'], '1.0')
        self.assertEqual(row['screenshots'], ['https://example.invalid/art.jpg'])

    def test_untrusted_metadata(self):
        with self.assertRaises(ValueError):
            list(fp._components(io.BytesIO(b'<!DOCTYPE dummy>' + catalog())))
        data = catalog().replace(b'org.example.Brush.png', b'../../private.png')
        data = data.replace(b'https://', b'file://')
        row, = fp._components(io.BytesIO(data))
        self.assertEqual(row['screenshots'], [])
        self.assertEqual(row['icon'], '')
        self.assertEqual(fp._text('Safe\u202e\nApprove'), 'Safe Approve')
        self.assertFalse(fp._https('https://example.invalid@evil.invalid/'))
        self.assertFalse(fp._https('http://example.invalid/'))

    def test_other_architecture(self):
        data = catalog().replace(fp.ARCH.encode(), b'other')
        self.assertEqual(list(fp._components(io.BytesIO(data))), [])

    def test_reference_branches(self):
        db, remote = mock.Mock(), mock.Mock()
        db.list_remotes.return_value = [remote]
        remote.get_url.return_value = 'https://example.invalid/'
        remote.get_name.return_value = 'example'
        remote.get_disabled.return_value = False
        remote.get_gpg_verify.return_value = True
        db.get_id.return_value = 'user'
        base = b'[Flatpak Ref]\nName=org.example.Brush\nUrl=https://example.invalid/\n'
        for suffix, branch in ((b'', 'master'), (b'Branch=stable', 'stable'), (b'Branch=beta', 'beta')):
            with mock.patch.object(fp, '_installations', return_value=[db]), \
                    mock.patch.object(fp, '_transaction') as tx:
                fp._ref_file(base + suffix, None, print)
                self.assertEqual(tx.call_args.args[1]['ref'], f'app/org.example.Brush/{fp.ARCH}/{branch}')
        for suffix in (b'Version=2', b'IsRuntime=true', b'Filter=/example', b'Subset=example'):
            with self.assertRaises(fp.Problem):
                fp._ref_file(base + suffix, None, print)

    def test_reject_missing_approval(self):
        self.assertIn('error', fp.handle(dict(op='apply', action='add'), print))


def run(*args):
    return subprocess.check_output(args, timeout=30)


def call(op, **kwargs):
    request = dict(provider='flatpak', op=op, **kwargs)
    worker = Path(__file__).resolve().with_name('providers.py')
    data = subprocess.check_output(['/usr/bin/python3', '-IB', worker],
                                   input=json.dumps(request).encode(), timeout=30)
    return json.loads(data.splitlines()[-1])


@unittest.skipUnless(Path('/run/.containerenv').exists() and Path('/store/providers.py').is_file()
                     and os.environ.get('DBUS_SYSTEM_BUS_ADDRESS') and Path.home() == Path('/home/lumen'),
                     'Isolated container only. Run bash store/flatpak-test.')
class Installation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not Path('/run/.containerenv').exists():
            raise RuntimeError('Only prepare a catalog in a disposable Podman container.')
        os.environ['GNUPGHOME'] = tempfile.mkdtemp(prefix='test-key-')
        run('gpg', '--batch', '--passphrase', '', '--quick-gen-key',
            'Store Test <test@example.invalid>', 'ed25519', 'sign', '1d')
        fingerprint = run('gpg', '--with-colons', '--list-keys').split(b'fpr:')[1].split(b'\n')[0]
        cls.sign = '--gpg-sign=' + fingerprint.strip(b':').decode()
        Path('key').write_bytes(run('gpg', '--export'))
        for name in ('runtime/usr/lib', 'runtime/files', 'app/files/bin',
                     'app/export/share/applications', 'app/files/share/app-info/xmls'):
            Path(name).mkdir(parents=True, exist_ok=True)
        base = f'org.example.Platform/{fp.ARCH}/stable'
        Path('runtime/metadata').write_text(
            f'[Runtime]\nname=org.example.Platform\nruntime={base}\nsdk={base}\n')
        Path('app/metadata').write_text(
            f'[Application]\nname=org.example.Brush\nruntime={base}\nsdk={base}\ncommand=paint\n'
            '[Context]\nshared=network;ipc;\nsockets=wayland;\nfilesystems=xdg-documents;\n')
        Path('app/export/share/applications/org.example.Brush.desktop').write_text(
            '[Desktop Entry]\nName=Brush\nExec=paint\nType=Application\n')
        # A small, local sample icon also exercises the worker’s image boundary.
        from PIL import Image, ImageDraw
        icon = Image.new('RGBA', (256, 256))
        draw = ImageDraw.Draw(icon)
        draw.rounded_rectangle((4, 4, 252, 252), radius=60, fill='#344ba1')
        for offset, color in ((0, '#6ad6da'), (51, '#ffdf66'), (102, '#fa8b87')):
            x = 72 + offset
            draw.line((x + 19, 65, x - 16, 176), fill=color, width=38)
            for cx, cy in ((x + 19, 65), (x - 16, 176)):
                draw.ellipse((cx - 19, cy - 19, cx + 19, cy + 19), fill=color)
        for size in (64, 128):
            dest = Path(f'app/files/share/app-info/icons/flatpak/{size}x{size}')
            dest.mkdir(parents=True, exist_ok=True)
            icon.resize((size, size)).save(dest / 'org.example.Brush.png')
        Path('app/files/share/app-info/xmls/org.example.Brush.xml.gz').write_bytes(gzip.compress(catalog()))
        run('flatpak', 'build-export', cls.sign, '--runtime', 'repo', 'runtime', 'stable')
        cls.publish('first')
        run('flatpak', 'build-bundle', 'repo', 'brush.flatpak', 'org.example.Brush', 'stable')
        run('flatpak', '--user', 'remote-add', '--gpg-import=key', 'example', Path('repo').absolute().as_uri())

    @classmethod
    def publish(cls, version):
        program = Path('app/files/bin/paint')
        program.write_text(f'#!/bin/sh\necho {version}\n')
        program.chmod(0o755)
        run('flatpak', 'build-export', cls.sign, 'repo', 'app', 'stable')
        run('flatpak', 'build-update-repo', cls.sign, 'repo')

    def installed(self):
        return [row for row in call('catalog')['items'] if row.get('installed')]

    def apply(self, action, **args):
        request = dict(action=action, **args)
        review = call('review', **request)
        self.assertIn('plan', review, review)
        result = call('apply', **request, **review)
        self.assertIn('message', result, result)

    def test_concurrent_first_use(self):
        key = base64.b64encode(Path('key').read_bytes()).decode()
        with tempfile.TemporaryDirectory() as home:
            ref = Path(home) / 'Brush.flatpakref'
            ref.write_text(f'[Flatpak Ref]\nName=org.example.Brush\nUrl=https://source.example.invalid/\nGPGKey={key}\n')
            with mock.patch.dict(os.environ, HOME=home, XDG_DATA_HOME=home + '/data'):
                with ThreadPoolExecutor(max_workers=3) as pool:
                    inventory = pool.submit(call, 'catalog')
                    search = pool.submit(call, 'search', query='Brush')
                    review = pool.submit(call, 'review', action='file', path=str(ref))
                    self.assertEqual(inventory.result()['remotes'], [])
                    self.assertEqual(search.result()['items'], [])
                    self.assertEqual(review.result()['plan']['confirm'], 'Add Source')
                self.assertEqual(call('catalog')['remotes'], [])

    def test_app_cycle(self):
        remote, = call('catalog')['remotes']
        self.assertEqual(remote['scope'], 'user')
        result = call('updates')
        self.assertTrue(result.get('items'), result)
        app, = call('search', query='draw')['items']
        self.assertEqual(app['name'], 'org.example.Brush')
        artwork = call('icons', icons={app['id']: app['icon']})['icons']
        self.assertTrue(base64.b64decode(artwork[app['id']]).startswith(b'\x89PNG'))
        self.assertEqual(call('detail', item=app)['items'][0]['description'], 'Paint a scene')
        request = dict(action='install', item=app)
        review = call('review', **request)
        self.assertIn('plan', review, review)
        self.assertIn('org.example.Platform', review['plan']['details'])
        self.assertNotIn('org.example.Platform', review['plan']['body'])
        self.assertNotIn('Revision ', review['plan']['body'])
        self.assertIn('Documents', review['plan']['body'])
        self.assertEqual(self.installed(), [])
        self.publish('replacement')
        self.assertIn('error', call('apply', **request, **review))
        self.assertEqual(self.installed(), [])
        self.apply(**request)
        installed, = self.installed()
        self.assertEqual(installed['id'], app['id'])
        self.assertEqual(installed['desktop'], 'org.example.Brush.desktop')
        refreshed = call('detail', item=app)['items'][0]
        self.assertTrue(refreshed['installed'])
        self.assertEqual(refreshed['commit'], installed['commit'])
        self.assertIn('error', call('review', action='delete', item=remote))
        self.publish('upgrade')
        pending, = call('updates')['items']
        self.assertTrue(pending.get('upgradable'), pending)
        self.apply('update', item=pending)
        after, = self.installed()
        self.assertNotEqual(after['commit'], installed['commit'])
        self.assertFalse(after['upgradable'])
        refreshed = call('detail', item=pending)['items'][0]
        self.assertEqual(refreshed['commit'], after['commit'])
        self.assertFalse(refreshed['upgradable'])
        self.assertIn('error', call('review', action='remove', item=pending))
        self.apply('remove', item=after)
        self.assertEqual(self.installed(), [])

    def test_unsigned_app_in_signed_catalog(self):
        # A signed index alone must not grant permission to deploy an
        # unsigned commit. The worker leaves verification to libflatpak.
        Path('app/files/bin/paint').write_text('#!/bin/sh\necho unsigned\n')
        run('flatpak', 'build-export', 'repo', 'app', 'stable')
        run('flatpak', 'build-update-repo', self.sign, 'repo')
        app, = call('updates')['items']
        review = call('review', action='install', item=app)
        if 'plan' in review:
            result = call('apply', action='install', item=app, **review)
            self.assertIn('error', result, result)
        else:
            self.assertIn('error', review)
        self.assertEqual(self.installed(), [])

    def test_bundle(self):
        path = str(Path('brush.flatpak').absolute())
        before = run('flatpak', '--user', 'remotes', '--show-details')
        review = call('review', action='file', path=path)
        self.assertIn('plan', review, review)
        self.assertEqual(before, run('flatpak', '--user', 'remotes', '--show-details'))
        payload = Path(path).read_bytes()
        Path(path).write_bytes(b'invalid')
        self.assertIn('error', call('apply', action='file', path=path, **review))
        self.assertEqual(self.installed(), [])
        Path(path).write_bytes(payload)
        self.apply('file', path=path)
        installed, = self.installed()
        self.apply('remove', item=installed)

    def test_flathub_requires_review_and_revalidates_the_source(self):
        key = base64.b64encode(Path('key').read_bytes()).decode()
        content = f'[Flatpak Repo]\nUrl={fp.FLATHUB}/\nGPGKey={key}\n'.encode()
        with mock.patch.object(fp, '_flathub', return_value=content):
            review = fp.handle(dict(op='review', action='add'), print)
        self.assertEqual(review['plan']['title'], 'Add Flathub?')
        self.assertIn('Only for your account', review['plan']['body'])
        with mock.patch.object(fp, '_flathub', return_value=content + b'Comment=changed\n'):
            self.assertIn('error', fp.handle(dict(op='apply', action='add', **review), print))
        self.assertEqual(len(call('catalog')['remotes']), 1)

    def test_repository_and_reference(self):
        key = base64.b64encode(Path('key').read_bytes()).decode()
        url = 'https://source.example.invalid/repo/'
        repo = Path('test.flatpakrepo')
        repo.write_text(f'[Flatpak Repo]\nUrl={url}\nGPGKey={key}\n')
        ref = Path('test.flatpakref')
        ref.write_text(f'[Flatpak Ref]\nName=org.example.Brush\nUrl={url}\nGPGKey={key}\n')
        first = call('review', action='file', path=str(ref))
        self.assertEqual(first['plan']['confirm'], 'Add Source')
        self.assertEqual(len(call('catalog')['remotes']), 1)
        self.apply('file', path=str(repo))
        remote, = [r for r in call('catalog')['remotes'] if r['url'] == url]
        self.assertTrue(remote['signed'])
        config = (Path.home() / '.local/share/flatpak/repo/config').read_text()
        source = config.split('[remote "source.example.invalid"]')[1].split('[')[0]
        self.assertIn('gpg-verify=true', source)
        self.assertIn('gpg-verify-summary=true', source)
        self.assertIn('error', call('review', action='file', path=str(repo)))
        self.apply('delete', item=remote)
        self.assertEqual(len(call('catalog')['remotes']), 1)
        repo.write_text(f'[Flatpak Repo]\nUrl={url}\nGPGKey=YWJj\n')
        self.assertIn('error', call('review', action='file', path=str(repo)))
        self.assertEqual(len(call('catalog')['remotes']), 1)
        repo.write_text('[Flatpak Repo]\nUrl=https://source.example.invalid\n')
        self.assertIn('error', call('review', action='file', path=str(repo)))


if __name__ == '__main__':
    if sys.argv[1:] == ['--prepare']:
        if not Path('/run/.containerenv').exists():
            sys.exit('Use only in a disposable Podman container with a temporary home.')
        os.chdir(tempfile.mkdtemp(dir=Path.home(), prefix='store-flatpak-'))
        Installation.setUpClass()
        result = call('updates')
        if not result.get('items'):
            sys.exit(str(result))
        print('Brush is available from the example source in', Path.cwd())
    else:
        unittest.main()
