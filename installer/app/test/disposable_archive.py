#!/usr/bin/python3 -IB
# SPDX-License-Identifier: GPL-2.0-or-later
"""A LumenStep archive that exists for one test: signing keys made on the spot,
a certificate for localhost, a small APT archive and an HTTPS server on the
loopback address. Nothing here is ever published, and nothing here uses the
real archive key.

installer/app/test/update-test.py imports it in a container. iso/test.py runs
it as a command inside a virtual machine started from the USB drive, where it
stands in for lumenstep.org:

    disposable_archive.py prepare [NEWER.deb]   keys, certificate, server, and the archive source pointed here
    disposable_archive.py offer KIND            what the archive holds now:
                                                newer | same | unsigned | stranger
    disposable_archive.py stop                  nobody answers any more

"newer" is the package given, or else the installer already there with a later
version number and a file that marks it. "unsigned" and "stranger" hold the
same newer installer without a signature, or with one from a key the system
does not trust.

As a command it replaces the archive source and key of the system it runs on,
so it refuses to run anywhere but a test machine started from the USB drive.
"""
import gzip
import hashlib
import http.server
import os
import shutil
import socket
import ssl
import subprocess
import sys
import threading
import time

SOURCE = '/etc/apt/sources.list.d/lumenstep.sources'
KEYRING = '/usr/share/keyrings/lumenstep-archive.gpg'
TRUSTED = '/usr/local/share/ca-certificates/lumenstep-disposable.crt'
PACKAGE = 'lumenstep-installer'
# In the virtual machine.
HOME = '/run/lumenstep-disposable-archive'
PORT = 8443
MARK = '/usr/lib/lumenstep/installer/updated-by-test'


def run(*command, **options):
    return subprocess.run(command, check=True, capture_output=True, text=True, **options)


def key(work, name):
    """A signing key that exists only here: (environment for gpg, fingerprint)."""
    home = f'{work}/gpg-{name}'
    os.makedirs(home, mode=0o700)
    environment = dict(os.environ, GNUPGHOME=home)
    run('gpg', '--batch', '--pinentry-mode', 'loopback', '--passphrase', '', '--quick-generate-key',
        f'LumenStep disposable {name}', 'ed25519', 'sign', 'never', env=environment)
    listing = run('gpg', '--batch', '--with-colons', '--list-keys', env=environment).stdout
    return environment, next(line.split(':')[9] for line in listing.splitlines() if line.startswith('fpr:'))


def trust_key(signer):
    """Make a key the archive key of this system."""
    public = subprocess.run(['gpg', '--batch', '--export', signer[1]], check=True, capture_output=True,
                            env=signer[0]).stdout
    with open(KEYRING, 'wb') as file:
        file.write(public)


def certificate(work):
    """A certificate for localhost that this system trusts. The key stays in work."""
    run('openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1', '-nodes',
        '-keyout', f'{work}/tls.key', '-out', TRUSTED, '-days', '2', '-subj', '/CN=localhost',
        '-addext', 'subjectAltName=DNS:localhost,IP:127.0.0.1',
        '-addext', 'basicConstraints=critical,CA:TRUE', '-addext', 'keyUsage=digitalSignature,keyCertSign')
    run('update-ca-certificates')


def archive(repo, debs, signer=None, tamper=False, expired=False):
    """A flat archive of the packages, laid out and signed like LumenStep's
    (login/archive). Without a signer it has no signature at all."""
    fresh = repo + '.new'
    shutil.rmtree(fresh, ignore_errors=True)
    os.makedirs(fresh)
    index = ''
    for deb in debs:
        name = os.path.basename(deb)
        shutil.copy(deb, fresh)
        with open(deb, 'rb') as file:
            data = file.read()
        index += (run('dpkg-deb', '-f', deb).stdout.strip() + f'\nFilename: ./{name}\nSize: {len(data)}\n'
                  f'SHA256: {hashlib.sha256(data).hexdigest()}\n\n')
        if tamper:
            # The index was signed for other bytes than the ones served.
            with open(f'{fresh}/{name}', 'ab') as file:
                file.write(b'\0')
    files = {'Packages': index.encode(), 'Packages.gz': gzip.compress(index.encode(), mtime=0)}
    now = time.time()
    day = 24 * 60 * 60
    stamp = '%a, %d %b %Y %H:%M:%S +0000'
    date = time.strftime(stamp, time.gmtime(now - 2 * day))
    until = time.strftime(stamp, time.gmtime(now + (-day if expired else 88 * day)))
    release = ('Origin: LumenStep test\nLabel: LumenStep test\nArchitectures: amd64 arm64 all\n'
               f'Date: {date}\nValid-Until: {until}\nSHA256:\n')
    for name, data in files.items():
        with open(f'{fresh}/{name}', 'wb') as file:
            file.write(data)
        release += f' {hashlib.sha256(data).hexdigest()} {len(data)} {name}\n'
    with open(f'{fresh}/Release', 'w') as file:
        file.write(release)
    if signer:
        environment, fingerprint = signer
        sign = ('gpg', '--batch', '--pinentry-mode', 'loopback', '--passphrase', '', '--local-user', fingerprint)
        run(*sign, '--digest-algo', 'SHA256', '--clearsign', '-o', f'{fresh}/InRelease', f'{fresh}/Release',
            env=environment)
        run(*sign, '--armor', '--detach-sign', '-o', f'{fresh}/Release.gpg', f'{fresh}/Release', env=environment)
    # Swapped in whole, so a reader never sees half an archive.
    shutil.rmtree(repo + '.old', ignore_errors=True)
    if os.path.exists(repo):
        os.rename(repo, repo + '.old')
    os.rename(fresh, repo)
    shutil.rmtree(repo + '.old', ignore_errors=True)


class Requests(http.server.SimpleHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'   # APT keeps one connection for the index and the package.
    seen = []

    def log_message(self, *arguments):
        Requests.seen.append(self.path)


def server(repo, work, port=0, secure=True):
    listener = http.server.ThreadingHTTPServer(
        ('127.0.0.1', port), lambda *arguments: Requests(*arguments, directory=repo))
    if secure:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(TRUSTED, f'{work}/tls.key')
        listener.socket = context.wrap_socket(listener.socket, server_side=True)
    return listener


def serve(repo, work, secure=True):
    """Serve the archive from this process. Returns the port."""
    listener = server(repo, work, secure=secure)
    threading.Thread(target=listener.serve_forever, daemon=True).start()
    return listener.server_address[1]


def silent():
    """A server that takes the call and never says a word. Returns the port."""
    listener = socket.socket()
    listener.bind(('127.0.0.1', 0))
    listener.listen(8)
    kept = []
    threading.Thread(target=lambda: [kept.append(listener.accept()) for _ in range(8)], daemon=True).start()
    return listener.getsockname()[1]


def follow(address, extra=''):
    """Point this system's LumenStep archive source at an address."""
    with open(SOURCE, 'w') as file:
        file.write(f'Types: deb\nURIs: {address}\nSuites: ./\n{extra}Signed-By: {KEYRING}\n')


# In the virtual machine

def repack(version, mark):
    """The installer that is installed here, as a package again, under another
    version number. Returns the package's path."""
    root = f'{HOME}/repack-{version}'
    os.makedirs(f'{root}/DEBIAN')
    for path in run('dpkg-query', '-L', PACKAGE).stdout.splitlines():
        if os.path.isdir(path) and not os.path.islink(path):
            os.makedirs(root + path, exist_ok=True)
        elif os.path.lexists(path):
            run('cp', '-a', '--parents', path, root)
    control = [line for line in run('dpkg-query', '-s', PACKAGE).stdout.splitlines() if not line.startswith('Status:')]
    with open(f'{root}/DEBIAN/control', 'w') as file:
        file.write('\n'.join(f'Version: {version}' if line.startswith('Version:') else line for line in control) + '\n')
    for script in ('preinst', 'postinst', 'prerm', 'postrm'):
        if os.path.exists(f'/var/lib/dpkg/info/{PACKAGE}.{script}'):
            shutil.copy(f'/var/lib/dpkg/info/{PACKAGE}.{script}', f'{root}/DEBIAN/{script}')
    if mark:
        with open(root + MARK, 'w') as file:
            file.write(version + '\n')
    arch = next((line.split(':', 1)[1].strip() for line in control if line.startswith('Architecture:')), 'all')
    deb = f'{HOME}/{PACKAGE}_{version}_{arch}.deb'
    run('dpkg-deb', '--root-owner-group', '--build', root, deb)
    return deb


def signers():
    return [({**os.environ, 'GNUPGHOME': f'{HOME}/gpg-{name}'}, open(f'{HOME}/{name}.fingerprint').read().strip())
            for name in ('archive', 'stranger')]


def prepare(given=None):
    shutil.rmtree(HOME, ignore_errors=True)
    os.makedirs(HOME, mode=0o700)
    for name in ('archive', 'stranger'):
        with open(f'{HOME}/{name}.fingerprint', 'w') as file:
            file.write(key(HOME, name)[1] + '\n')
    trust_key(signers()[0])
    certificate(HOME)
    installed = run('dpkg-query', '-W', '-f', '${Version}', PACKAGE).stdout
    same = repack(installed, mark=False)
    if given:
        newer = f'{HOME}/newer.deb'
        shutil.copy(given, newer)
    else:
        newer = repack(installed + '+newer', mark=True)
    os.symlink(same, f'{HOME}/same')
    os.symlink(newer, f'{HOME}/newer')
    offer('same')
    run('systemd-run', '--quiet', '--collect', '--unit', 'lumenstep-disposable-archive',
        sys.executable, '-IB', os.path.abspath(__file__), 'serve')
    follow(f'https://localhost:{PORT}/')
    print(f'installed={installed} newer={run("dpkg-deb", "-f", newer, "Version").stdout.strip()}')


def offer(kind):
    ours, stranger = signers()
    debs = [os.path.realpath(f'{HOME}/{"same" if kind == "same" else "newer"}')]
    archive(f'{HOME}/repo', debs, {'newer': ours, 'same': ours, 'unsigned': None, 'stranger': stranger}[kind])


def main(arguments):
    with open('/proc/cmdline') as file:
        live = 'boot=live' in file.read().split()
    if os.geteuid() != 0 or not live or not os.path.ismount('/run/lumentest'):
        sys.exit('Only for a test machine started from the LumenStep USB drive.')
    if arguments[:1] == ['prepare'] and len(arguments) <= 2:
        prepare(*arguments[1:])
    elif len(arguments) == 2 and arguments[0] == 'offer' and arguments[1] in ('newer', 'same', 'unsigned', 'stranger'):
        offer(arguments[1])
    elif arguments == ['serve']:
        server(f'{HOME}/repo', HOME, PORT).serve_forever()
    elif arguments == ['stop']:
        run('systemctl', 'stop', 'lumenstep-disposable-archive')
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main(sys.argv[1:])
