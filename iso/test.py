# SPDX-License-Identifier: GPL-2.0-or-later
"""The ISO, installer and restore tests. Run through `./lumen iso-test [scenario...]`.

Every scenario starts a QEMU machine with UEFI and Secure Boot enforcing, and
does what a person would do: it presses keys and looks at the screen. Each
screen is kept as a screenshot under build/iso/test/<scenario>/shots.

    live       The USB drive starts a working desktop and changes no drive.
    arm64-install  Offline engine install and disk-only cold start under Secure Boot.
    install    Whole-drive install with no network, restart, sign in, be
               met by Welcome and keep a secret in the Login keyring.
    virtual    The same in the machine a virtual machine app sets up when
               nobody changes anything: a 20 GiB virtio drive, the ISO as a
               disc and Secure Boot off. Then an update of everything fits.
    restore    Break the installed system twice and restore it: from the
               desktop, and from the startup menu when the desktop won't start.
    protection Five wrong passwords at the installed system's sign-in screen,
               and five more at its lock screen: each time the next try
               waits, the wait ends, and the right password still works.
    small      A drive too small to install on stops the flow, untouched.
    failure    The drive fails in the middle of an installation.
    someone-else
               Set Up for Someone Else, with a German keyboard: no account is
               made and no network is carried over. The computer is shut down,
               and at its first start its owner makes the account, is signed
               in and is met by Welcome. From then on, the ordinary sign-in.

The installer updating itself, against an archive that exists only inside the
machine (installer/app/test/disposable_archive.py), run by name or with `updates`:

    update           A newer installer is offered, installed and opened again,
                     and it installs the system.
    update-refused   Nothing newer, an unsigned archive, a stranger's signature
                     and no answer at all: no offer, and the flow goes on.
    update-offline   With no network nothing is asked and nothing waits.

Sharing a drive with the system already on it. These need the drives that
iso/media.py sets up on first use, and are run by name or with `beside`:

    beside-linux     Install beside Ubuntu. Both start from the startup menu.
    beside-windows   Install beside Windows 11. Both start from the startup menu.
    beside-stops     Every reason not to share a drive stops the flow with the
                     drive untouched: Windows not fully shut down, BitLocker,
                     too little room, and a system LumenStep cannot make room on.

Only virtual drives below build/ are attached. See iso/vm.py.
"""
import json
import os
import platform
import re
import shutil
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import media  # noqa: E402
import vm  # noqa: E402

ROOT = vm.ROOT
ARCH = 'arm64' if platform.machine() == 'aarch64' else 'amd64'
OUT = os.path.join(vm.BUILD, 'iso', 'test')
# What virt-manager and GNOME's virtual machine app make unless told otherwise.
SMALLEST = '20G'
NAME, LOGIN, PASSWORD = 'Maya Okafor', 'maya', 'tide pool 42'
DRIVE = 'Samsung SSD 870 EVO'
# A check that something is not so. Under "set -e" a line that begins with "!"
# never stops a script, whatever it finds.
NEVER = 'never() { if "$@" >/dev/null 2>&1; then echo "should not hold: $*" >&2; exit 1; fi; }'
# What every installed system must report, checked as root inside it.
INSTALLED = r'''
set -e
''' + NEVER + r'''
mokutil --sb-state | grep -qx 'SecureBoot enabled'
[ "$(findmnt -n -o FSTYPE,FSROOT /)" = 'btrfs /@rootfs' ]
[ "$(findmnt -n -o FSROOT /home)" = /@home ]
[ "$(findmnt -n -o FSROOT /.snapshots)" = /@snapshots ]
findmnt -n -o OPTIONS / | grep -q 'compress=zstd:1' && findmnt -n -o OPTIONS / | grep -q noatime
swapon --noheadings --show=NAME | grep -q '^/dev/zram'
swapon --noheadings --show=NAME | grep -vq '^/dev/zram'
systemctl is-active -q systemd-oomd.service
systemctl is-enabled --quiet lumenstep-firewall.service
systemctl is-active -q lumenstep-firewall.service
runuser -u nobody -- lumen firewall status --json | python3 -c 'import json, sys; s=json.load(sys.stdin); assert s["enabled"] and s["mode"] == "managed" and not s["pending"], s'
nft list chain inet lumenstep_firewall host_input | grep -q 'policy drop'
[ -z "$(dpkg -l lumenstep-installer calamares live-boot 2>/dev/null | grep '^ii')" ]
id -nG maya | tr ' ' '\n' | grep -qx sudo
[ "$(passwd -S root | cut -d' ' -f2)" = L ]
[ "$(hostname)" = maya-computer ]
# Every account reads the names a computer knows itself by. APT looks them up as another.
[ "$(stat -c '%a %U' /etc/hosts)" = '644 root' ]
runuser -u nobody -- getent hosts "$(hostname)" >/dev/null
# Nothing is waiting to make another account.
never test -e /var/lib/lumenstep-first-start/pending
openssl x509 -noout -subject -in /etc/ssl/certs/ssl-cert-snakeoil.pem | grep -q 'CN *= *maya-computer'
[ "$(stat -c '%a %U:%G' /etc/ssl/private/ssl-cert-snakeoil.key)" = '640 root:ssl-cert' ]
[ "$(readlink /etc/localtime)" = /usr/share/zoneinfo/America/Chicago ]
/usr/lib/lumenstep/restore/restore ready
apt-config dump | grep -qx 'APT::Periodic::Unattended-Upgrade "1";'
systemctl is-active -q apt-daily.timer apt-daily-upgrade.timer
grep -q 'pam_faillock.so preauth' /etc/pam.d/common-auth
grep -q "Restore LumenStep" /boot/grub/grub.cfg
grep -q "^menuentry 'LumenStep GNU/Linux' " /boot/grub/grub.cfg
never grep -q "^menuentry 'Ubuntu" /boot/grub/grub.cfg
never grep -q "^menuentry 'Debian" /boot/grub/grub.cfg
test -z "$(systemctl --failed --no-legend)"
'''


class Scenario:
    """One scenario's machine, screenshots and notes."""
    def __init__(self, name):
        self.name = name
        self.dir = os.path.join(OUT, name)
        shutil.rmtree(self.dir, ignore_errors=True)
        os.makedirs(os.path.join(self.dir, 'shots'))
        self.count = 0
        self.machine = None
        self.notes = []
        self.options = {}         # Kept for every start of this machine.
        self.checks = INSTALLED   # What the installed system must report.

    def note(self, text):
        self.notes.append(text)
        print(f'  {text}', flush=True)

    def start(self, **options):
        self.machine = vm.Machine(self.dir, **self.options, **options)
        self.machine.start()
        return self.machine

    def stop(self):
        if self.machine:
            self.machine.stop()
            self.machine = None

    def shot(self, name, settle=8):
        """Keep what the screen shows once it has stopped changing."""
        self.count += 1
        path = os.path.join(self.dir, 'shots', f'{self.count:02d}-{name}.png')
        try:
            self.machine.settle(path, seconds=settle)
        except vm.Failure:
            pass   # Something on screen keeps moving, such as a progress indicator.
        return path

    def guest(self, script, seconds=120, check=True):
        return self.machine.guest(script, seconds=seconds, check=check)[1].strip()

    def power(self, action):
        """Reboot or power off a second from now, so that the guest has answered
        before the system stops."""
        self.guest(f'systemd-run -q --on-active=1 --timer-property=AccuracySec=100ms systemctl {action}')

    def page(self, app='installer'):
        return self.guest(f'cat /run/user/*/lumenstep-{app}.page 2>/dev/null || true')

    def wait_page(self, page, seconds=30, app='installer'):
        deadline = time.monotonic() + seconds
        while True:
            now = self.page(app)
            if now == page:
                time.sleep(0.9)   # The page's transition.
                return
            if time.monotonic() > deadline:
                self.shot('unexpected')
                raise vm.Failure(f'expected page {page}, still on {now or "none"}')
            time.sleep(0.3)

    def go(self, page, *keys, seconds=30, app='installer'):
        for key in keys or ('ret',):
            self.machine.key(*key.split('+'))
            time.sleep(0.25)
        self.wait_page(page, seconds, app)

    def wait_for(self, script, seconds=120, what='the system'):
        """Wait until a check inside the guest succeeds."""
        deadline = time.monotonic() + seconds
        while self.machine.guest(script, check=False)[0] != 0:
            if time.monotonic() > deadline:
                self.shot('unexpected')
                raise vm.Failure(f'{what} was not ready within {seconds} seconds')
            time.sleep(1)

    def keep_logs(self):
        """What the guest recorded, for working out why a scenario failed."""
        logs = self.guest('''for log in /var/log/lumenstep-restore.log /run/lumenstep-installer/*.log; do
                [ -f "$log" ] && { echo "== $log"; tail -n 200 "$log"; }
            done
            echo "== journal"; journalctl -b --no-pager -o short-monotonic | tail -n 400''', check=False)
        with open(os.path.join(self.dir, 'guest.log'), 'w') as kept:
            kept.write(logs + '\n')

    def untouched(self, moment):
        writes = self.machine.writes()
        if any(writes):
            raise vm.Failure(f'a drive was written to {moment}: {writes}')
        self.note(f'no drive had been written to {moment}')


def iso():
    found = sorted(name for name in os.listdir(os.path.join(vm.BUILD, 'iso'))
                   if name.startswith('lumenstep-') and name.endswith(f'-{ARCH}.iso'))
    if not found:
        raise vm.Failure('no ISO in build/iso: run ./lumen iso first')
    return os.path.join(vm.BUILD, 'iso', found[-1])


def live_desktop(run, size='64G', network='isolated', disk=None, model=DRIVE, disc=False):
    """Start the USB drive, or the ISO as a disc, with one internal drive, empty
    unless one is given, and wait for the desktop."""
    disk = disk or vm.create_disk(os.path.join(run.dir, 'drive.qcow2'), size)
    machine = run.start(iso=None if disc else iso(), discs=[iso()] if disc else [],
                        disks=[(disk, model)], network=network)
    machine.wait_agent(240)
    run.wait_for('pgrep -u live -x LumenInstaller >/dev/null', 180, 'the live desktop')
    run.wait_for('test -s /run/user/1000/lumenstep-installer.page', 60, 'the installer')
    time.sleep(4)
    return machine


# Stands in for the service that estimates a time zone. No test asks the real one.
ZONE_SERVICE = 'http://127.0.0.1:8765/'
ZONE_STAND_IN = r'''set -e
cat >/run/lumentest-zone.py <<'END'
import http.server
class Answer(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = b'{"time_zone":"America/Chicago"}'
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        with open('/run/lumentest-zone.asked', 'a') as asked:
            asked.write(f'{self.path} {" ".join(sorted(self.headers.keys()))}\n')
http.server.HTTPServer(('127.0.0.1', 8765), Answer).serve_forever()
END
systemd-run --quiet --collect --unit=lumentest-zone python3 /run/lumentest-zone.py'''
# The installer as the live session started it, kept so that a test can start
# it again with a setting of its own.
KEEP_INSTALLER = '''set -e
pid=$(pgrep -u live -x LumenInstaller)
cat /proc/$pid/environ >/run/lumentest-installer.env
cat /proc/$pid/cmdline >/run/lumentest-installer.cmd
chmod 644 /run/lumentest-installer.env /run/lumentest-installer.cmd'''


def open_installer_with(run, **settings):
    """Start the installer again the way the live session did, with settings
    of the test's own in its environment. KEEP_INSTALLER ran while it was open."""
    run.guest(f'''pkill -u live -x LumenInstaller; sleep 1.5
        rm -f /run/user/1000/lumenstep-installer.page
        systemd-run --quiet --collect --uid=live --gid=live -p PAMName= python3 -c "
import os
parts = lambda name: open('/run/lumentest-installer.' + name).read().split(chr(0))[:-1]
env = dict(part.split('=', 1) for part in parts('env') if '=' in part)
env.update({settings!r})
os.chdir('/home/live')
os.execve(parts('cmd')[0], parts('cmd'), env)"''')
    run.wait_for('test -s /run/user/1000/lumenstep-installer.page', 60, 'the installer again')
    time.sleep(3)


def estimated_zone(run):
    """Online, the time zone is an estimate to confirm with one glance, and
    the time is shown only once the clock is known to be right."""
    machine = run.machine
    run.guest(ZONE_STAND_IN)
    run.wait_for(f'python3 -c "import urllib.request; urllib.request.urlopen(\'{ZONE_SERVICE}\', timeout=2)"',
                 30, 'the stand-in for the lookup')
    run.guest('rm -f /run/lumentest-zone.asked')
    open_installer_with(run, LUMEN_INSTALLER_ZONE_SERVICE=ZONE_SERVICE)
    answer(run, shots=False, offline=False, account_only=True)
    synced = run.guest('test -e /run/systemd/timesync/synchronized && echo yes || echo no')
    assert synced == 'no', 'a machine with no way out set its clock from the network'
    run.go('place.guess')
    run.shot('time-zone-estimate')
    asked = run.guest('cat /run/lumentest-zone.asked')
    run.note(f'the lookup was asked: {asked}')
    # One request, and nothing in it but what any request carries.
    assert len(asked.splitlines()) == 1, asked
    assert set(asked.split()[1:]) <= {'Accept', 'Accept-Encoding', 'Connection', 'Host', 'User-Agent'}, asked
    # Once the clock is known to be right, the question is the time itself.
    run.guest('mkdir -p /run/systemd/timesync && touch /run/systemd/timesync/synchronized')
    run.go('password', 'esc')
    run.go('place.guess')
    run.shot('time-zone-estimate-time')
    # The estimate can be wrong. A town settles it, and the estimate is still
    # there on the way back.
    run.go('place', 'shift+tab', 'spc')
    machine.type('pensa')
    time.sleep(0.6)
    machine.key('ret')
    time.sleep(0.6)
    run.shot('time-zone-town')
    run.go('drive')
    run.go('place', 'esc')
    run.go('place.guess', 'esc')
    run.guest('rm -f /run/systemd/timesync/synchronized; systemctl stop lumentest-zone')
    # Keep Exploring is offered again on the welcome, where the scenario goes on.
    run.go('password', 'esc')
    run.go('name', 'esc')
    run.go('keyboard', 'esc')
    run.go('welcome', 'esc')


def live(run):
    machine = live_desktop(run)
    run.shot('live-desktop')
    run.guest(KEEP_INSTALLER)
    state = run.guest(r'''
        mokutil --sb-state; grep -ow boot=live /proc/cmdline
        echo "disk swap in use: $(swapon --noheadings --show=NAME | awk '!/^\/dev\/zram/ {n++} END {print n+0}')"
        echo "failed units: $(systemctl --failed --no-legend | wc -l)"
        echo "updates on their own: $(systemctl is-active apt-daily.timer apt-daily-upgrade.timer | paste -sd' ')"
        pgrep -u live -x labwc-native >/dev/null && echo compositor running
        pgrep -u live -f desktop/shell.py >/dev/null && echo shell running
        image=/run/live/rootfs/filesystem.squashfs; [ -d $image/etc/ssl ] && echo 'image read'
        ls $image/etc/ssl/private/*.key 2>/dev/null | sed 's/^/made with the image: /'
        findmnt -n -o SOURCE,FSTYPE /run/live/medium''')
    for line in state.splitlines():
        run.note(line)
    assert 'SecureBoot enabled' in state and 'boot=live' in state, state
    assert 'disk swap in use: 0' in state and 'compositor running' in state and 'shell running' in state, state
    assert 'failed units: 0' in state, run.guest('systemctl --failed --no-legend')
    # Nothing fetches or installs updates while the computer runs from the USB drive.
    assert 'updates on their own: inactive inactive' in state, state
    # No private key that every copy of the ISO would share. The image itself
    # is read: Ubuntu makes a key of this session's own at each start.
    assert 'image read' in state and 'made with the image' not in state, state
    estimated_zone(run)
    # Keep Exploring closes the installer and leaves the desktop.
    assert run.page() == 'welcome'
    machine.key('shift', 'tab')
    time.sleep(0.4)
    run.shot('welcome-keep-exploring')
    machine.key('spc')
    run.wait_for('! pgrep -u live -x LumenInstaller >/dev/null', 20, 'the installer closing')
    run.shot('live-desktop-exploring')
    # A browser is there, and it opens.
    browser = run.guest('sudo -u live xdg-settings get default-web-browser 2>/dev/null || true')
    run.note(f'default browser: {browser}')
    assert browser, 'no default browser in the live session'
    run.untouched('while the live desktop ran')


def answer(run, shots=True, offline=True, confirm=True, account_only=False):
    """The installer's questions, by keyboard, from the welcome to the
    confirmation, or to the drive when what follows depends on what it holds,
    or only as far as the password."""
    machine = run.machine
    keep = run.shot if shots else (lambda name: None)
    assert run.page() == 'welcome', run.page()
    keep('welcome')
    machine.key('ret')
    # The drives may still be being looked at.
    deadline = time.monotonic() + 60
    while run.page() in ('welcome', 'checking'):
        if time.monotonic() > deadline:
            raise vm.Failure('the installer never finished looking at the drives')
        time.sleep(0.4)
    run.wait_page('keyboard')
    keep('keyboard')
    if offline:
        run.go('internet.none')
        keep('no-internet')
    run.go('name')
    machine.type(NAME)
    keep('name')
    run.go('password')
    machine.type(PASSWORD)
    machine.key('tab')
    machine.type(PASSWORD)
    keep('password')
    if account_only:
        return
    run.go('place')
    if offline:
        # Without a network there is no guess. Continuing without one asks for it.
        machine.key('ret')
        time.sleep(0.6)
        assert run.page() == 'place'
        keep('place-needed')
        machine.type('chic')
        machine.key('ret')
    keep('place')
    run.go('drive')
    keep('drive')
    if confirm:
        run.go('confirm')
        keep('confirm')


def wait_installed(run):
    """From the confirmed installation to the page that says it is done."""
    run.wait_page('installing', 20)
    time.sleep(6)
    run.shot('installing')
    started = time.monotonic()
    deadline = started + 1500
    half = False
    while run.page() == 'installing':
        if time.monotonic() > deadline:
            raise vm.Failure('the installation did not finish within 25 minutes')
        if not half and time.monotonic() - started > 45:
            run.shot('installing-later')
            half = True
        time.sleep(3)
    page = run.page()
    if page != 'done':
        time.sleep(1.5)
        run.shot('installation-stopped')
        raise vm.Failure(f'the installation stopped on {page}')
    time.sleep(1)
    run.note(f'installed in {int(time.monotonic() - started)} seconds')
    run.shot('done')


def install(run, size='64G', model=DRIVE, disc=False):
    machine = live_desktop(run, size, network='none', model=model, disc=disc)
    run.shot('live-desktop')
    answer(run)
    run.untouched('before the confirmation was answered')
    # Go Back holds the focus and Return. Erasing takes a deliberate reach,
    # and the button answers a second after the page appears.
    time.sleep(1.2)
    machine.key('tab')
    time.sleep(0.4)
    run.shot('confirm-erase-focused')
    machine.key('spc')
    wait_installed(run)
    assert sum(machine.writes()) > 1000, 'the drive was hardly written to'
    # Shut Down turns the computer off, which is when the USB drive comes out.
    machine.key('ret')
    machine.wait_off(120)
    run.stop()
    first_start(run, os.path.join(run.dir, 'drive.qcow2'), model)
    if disc:
        return
    # An update to GRUB puts Ubuntu's startup programs back where they are,
    # under Ubuntu's name, whatever the menu calls the system.
    folders = run.guest(f'DEBIAN_FRONTEND=noninteractive dpkg-reconfigure grub-efi-{ARCH} >/dev/null 2>&1; '
                        'ls /boot/efi/EFI | paste -sd" "', seconds=300)
    run.note(f'startup programs after a GRUB update: {folders}')
    assert sorted(folders.lower().split()) == ['boot', 'ubuntu'], folders
    run.guest(INSTALLED)
    # Kept for the scenarios that start from an installed system.
    run.power('poweroff')
    run.machine.wait_off(90)
    run.stop()
    for name, kept in (('drive.qcow2', 'installed.qcow2'), ('firmware.fd', 'installed.fd')):
        shutil.copyfile(os.path.join(run.dir, name), os.path.join(OUT, kept))
    run.note('kept the installed drive as build/iso/test/installed.qcow2')


ARM64_INSTALL = r'''set -euo pipefail
test "$(uname -m)" = aarch64
mokutil --sb-state | grep -qx 'SecureBoot enabled'
findmnt /run/live/medium
engine=/usr/lib/lumenstep/installer/engine
probe=/run/lumentest/probe.json
if ! "$engine" probe >"$probe"; then
    cat "$probe"
    # Under TCG the first read of Calamares and its dependencies can outlast
    # the probe watchdog. Probing is read-only, so retry once with warm caches.
    grep -q '"details": "exit status -9"' "$probe"
    "$engine" probe >"$probe" || { cat "$probe"; exit 1; }
fi
python3 - /run/lumentest/probe.json <<'PYGUEST' | "$engine" install
import json
import sys

with open(sys.argv[1]) as probe:
    drive, = (d for d in json.load(probe)['drives']
              if d['path'] == '/dev/vda' and d['size'] == 64 * 1024**3 and not d['volumes'])
print(json.dumps({
    'action': 'install', 'mode': 'erase', 'drive': drive,
    'timezone': 'Etc/UTC', 'language': 'en_US.UTF-8',
    'keyboard': {'layout': 'us', 'variant': ''},
    'user': {'name': 'Sample Tester', 'login': 'tester',
             'computer': 'arm-test', 'password': 'SampleOnly-842'},
}))
PYGUEST
'''

ARM64_INSTALLED = r'''set -ex
test "$(dpkg --print-architecture)" = arm64
mokutil --sb-state | grep -qx 'SecureBoot enabled'
test "$(findmnt -rn -o SOURCE,FSTYPE,FSROOT /)" = '/dev/vda2[/@rootfs] btrfs /@rootfs'
test "$(findmnt -rn -o SOURCE,FSTYPE /boot/efi)" = '/dev/vda1 vfat'
test -s /boot/efi/EFI/ubuntu/shimaa64.efi
test -s /boot/efi/EFI/BOOT/BOOTAA64.EFI
. /etc/os-release
test "$ID" = lumenstep
test "$(hostname)" = arm-test
id -nG tester | tr ' ' '\n' | grep -qx sudo
'''


def arm64_install(run):
    """Install offline through the ISO's engine, then start the disk alone."""
    if ARCH != 'arm64':
        raise vm.Failure('arm64-install needs an arm64 host and ISO')
    disk = vm.create_disk(os.path.join(run.dir, 'drive.qcow2'), '64G')
    run.options.update(disks=[(disk, None)], network='none', memory=3072)
    live_machine = run.start(iso=iso())
    live_machine.wait_agent(600)
    live_boot = live_machine.boot()
    run.note('running the ISO installer engine on the empty virtio drive')
    # Keep the engine output as it arrives, including on a host timeout.
    run.guest('{\n' + ARM64_INSTALL + '\n} >/run/lumentest/install.log 2>&1',
              seconds=90 * 60)
    run.keep_logs()
    run.power('poweroff')
    live_machine.wait_off(180)
    if live_machine.process.returncode != 0:
        raise vm.Failure('QEMU failed while powering off the live system')
    run.stop()
    for name in ('guest.log', 'serial.log', 'qemu.log'):
        os.replace(os.path.join(run.dir, name), os.path.join(run.dir, 'live-' + name))

    run.note('starting a new QEMU process with the installed disk and saved EFI variables')
    installed = run.start()
    installed.wait_restart(live_boot, seconds=480)
    run.guest(ARM64_INSTALLED)
    run.wait_for("loginctl list-sessions --no-legend | grep -w greeter", 180, 'the installed greeter')
    run.shot('installed-greeter')
    run.keep_logs()
    run.note('the installed ARM64 Btrfs root and EFI partition started under Secure Boot')


def virtual(run):
    run.options = {'secure_boot': False}
    run.checks = INSTALLED.replace("mokutil --sb-state | grep -qx 'SecureBoot enabled'\n", '')
    assert run.checks != INSTALLED
    install(run, SMALLEST, model=None, disc=True)
    # The heaviest an update gets: every file of the system replaced, with a
    # copy of the old ones kept.
    room = run.guest('''set -e
        free() { btrfs filesystem usage -b / | awk '/Free \\(estimated\\)/ {printf "%.1f GB", $3 / 1e9}'; }
        echo "free after installing: $(free)"
        snapper -c root create -d 'Before replacing everything' -c number
        cp -a --reflink=never /usr /usr.new && sync
        echo "free after an update of everything: $(free)"
        [ "$(btrfs filesystem usage -b / | awk '/Free \\(estimated\\)/ {print $3}')" -gt 6000000000 ]
        rm -rf /usr.new''', seconds=600)
    for line in room.splitlines():
        run.note(line)


# A program of the session keeps a secret in the keyring it is given, and is asked nothing.
KEYRING = r"""
import secretstorage
from contextlib import closing
with closing(secretstorage.dbus_init()) as bus:
    ring = secretstorage.Collection(bus)
    print(ring.get_label(), 'locked' if ring.is_locked() else 'open')
    item = ring.create_item('LumenStep test', {'application': 'org.lumenstep.test'}, b'sesame', replace=True)
    print(item.get_secret().decode())
    item.delete()
"""


def keyring(run, login):
    """What programs in the session of login find: 'Login open' and the secret
    they kept, when signing in with a password opened the Login keyring."""
    return run.guest(f"""uid=$(id -u {login})
        runuser -u {login} -- env XDG_RUNTIME_DIR=/run/user/$uid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus \\
            timeout 20 python3 -c "$(cat <<'CHECK'
{KEYRING}
CHECK
)" 2>&1 | tail -n 2""", check=False).splitlines()


def keyring_open(run, login):
    found = keyring(run, login)
    assert found == ['Login open', 'sesame'], f'programs cannot keep a secret in the Login keyring of {login}: {found}'


def sign_in(run, shot=None):
    """Wait for the sign-in screen, give the password, and wait for the desktop."""
    machine = run.machine
    machine.wait_agent(240)
    run.wait_for('pgrep -x LumenGreeter >/dev/null', 180, 'the sign-in screen')
    time.sleep(5)
    if shot:
        run.shot(shot)
    # The one account opens on its password.
    machine.type(PASSWORD)
    if shot:
        run.shot(shot + '-password')
    machine.key('ret')
    run.wait_for(f'pgrep -u {LOGIN} -f desktop/shell.py >/dev/null', 120, 'the desktop after signing in')
    time.sleep(8)


def welcomed(run, login=LOGIN):
    """Welcome meets an account at its first sign-in. Choose a picture and let Return skip the rest."""
    run.wait_page('welcome', 60, 'welcome')
    run.shot('welcome')
    run.go('picture', app='welcome')
    run.machine.key('right')
    time.sleep(0.5)
    run.shot('welcome-picture')
    # Offline there is nobody to sign in to. Return is Skip, then Not now, then Don't send.
    for _ in range(8):
        if run.page('welcome') == 'done':
            break
        run.machine.key('ret')
        time.sleep(2)
    run.wait_page('done', 10, 'welcome')
    run.shot('welcome-done')
    run.machine.key('ret')
    run.wait_for(f'! pgrep -u {login} -x LumenWelcome >/dev/null', 20, 'Welcome to close')
    kept = run.guest(f"""grep -o '"state": *"[a-z]*"' /home/{login}/.config/lumenstep-welcome.json
        busctl get-property org.freedesktop.Accounts /org/freedesktop/Accounts/User$(id -u {login}) \
            org.freedesktop.Accounts.User IconFile""")
    assert '"seen"' in kept, f'the welcome was not recorded: {kept}'
    assert f'/var/lib/AccountsService/icons/{login}' in kept, f'no picture was set: {kept}'
    run.note('Welcome met the first sign-in, set a picture and is recorded as seen')


def first_start(run, disk, model=DRIVE, started=False):
    """The installed drive on its own: it starts, and its owner signs in."""
    machine = run.machine if started else run.start(disks=[(disk, model)], network='none')
    sign_in(run, 'sign-in')
    if run.guest("dpkg-query -W -f='${Status}' lumenstep-welcome 2>/dev/null || true") == 'install ok installed':
        welcomed(run)
    else:
        run.note('this ISO was built before Welcome existed, so nothing met the first sign-in')
    run.shot('installed-desktop')
    # Run an isolated desktop entry under the installed kernel and AppArmor
    # policy. No real app, network destination or account preferences are used.
    run.guest(r"""
set -e
runuser -u maya -- python3 -IB - <<'PY'
import os, pathlib, socket, subprocess, tempfile, time
with tempfile.TemporaryDirectory(dir='/home/maya') as home, socket.socket(socket.AF_UNIX) as display:
    root = pathlib.Path(home)
    display.bind(home + '/wayland-test')
    env = dict(os.environ, HOME=home, XDG_RUNTIME_DIR=home, WAYLAND_DISPLAY='wayland-test',
               XDG_CONFIG_HOME=home, XDG_DATA_HOME=home, XDG_DATA_DIRS=home)
    (root / 'applications').mkdir()
    (root / 'applications/fixture.desktop').write_text(
        '[Desktop Entry]\nType=Application\nName=Offline fixture\nExec=/usr/bin/python3 -IB ' + home + '/probe.py\n')
    (root / 'probe.py').write_text(
        'import os, pathlib\npathlib.Path.home().joinpath("net").write_text(os.readlink("/proc/self/ns/net"))')
    def firewall(*args):
        subprocess.run(['/usr/bin/lumen', 'firewall', *args], check=True, env=env)
    key = 'native:fixture.desktop'
    firewall('app', key, 'block')
    firewall('run-offline', key)
    result = root / 'net'
    for _ in range(100):
        if result.exists() and result.read_text():
            break
        time.sleep(.1)
    assert result.read_text() != os.readlink('/proc/self/ns/net')
    firewall('app', key, 'allow')
PY
""")
    run.note('a native app ran in a private network namespace on the installed system')
    # The owner's very first session: their password has opened the Login
    # keyring, and programs can keep a secret in it without being asked.
    found = keyring(run, LOGIN)
    if found == ['Login open', 'sesame']:
        run.note('the Login keyring is open in this first session and keeps a secret')
    else:
        # Debian's keyring alone does not serve it until the next sign-in.
        assert not run.guest('ls /usr/lib/systemd/user/gnome-keyring-daemon.service.d/lumenstep-*.conf 2>/dev/null || true'), \
            f'programs cannot keep a secret in the Login keyring in this first session: {found}'
        run.note('this ISO was built before LumenStep had the keyring serve a first session, so nothing is kept until the next sign-in')
    checked(run, run.checks)
    facts = run.guest('''
        mokutil --sb-state
        echo "started by: $(efibootmgr | sed -n 's/^BootCurrent: //p') $(efibootmgr | grep -Ec 'shim(x64|aa64)') shim entries"
        lsblk -no NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT /dev/[sv]da | sed 's/[^[:print:]]//g'
        btrfs subvolume list / | awk '{print $NF}' | paste -sd' '
        snapper --no-dbus -c root list --columns number,type,description | tail -n +3 | paste -sd';'
        echo "dock: $(sudo -u maya cat /home/maya/.config/lumenstep-dock.json 2>/dev/null | head -c 300)"''')
    for line in facts.splitlines():
        run.note(line)
    assert 'installed' in facts, 'no copy of the system as installed'
    return machine


def offered(menu):
    """The entries a startup menu shows first, in order. An entry inside a
    submenu is not among them; one inside a condition is."""
    names, depth = [], 0
    for line in menu.splitlines():
        text = line.strip()
        entry = re.match(r"(?:menuentry|submenu) '([^']*)'.*\{$", text)
        if entry:
            if not depth:
                names.append(entry.group(1))
            depth += 1
        elif text == '}' and depth:
            depth -= 1
    return names


def stop_at_menu(run, seconds):
    """Wait for the startup menu, with its countdown stopped. Reading the screen
    can take longer than the countdown on a busy computer, so a key is pressed
    before each look. Up does nothing on the first entry, where the menu opens."""
    path = os.path.join(run.dir, 'shots', 'menu-wait.png')
    run.machine.wait_text('Enter Start', path, seconds, press='up')
    os.unlink(path)


def restart_to_menu(run, restart=None):
    """Restart, and stop the startup menu's countdown before it chooses."""
    machine = run.machine
    before = machine.boot()
    machine.events.clear()
    if restart:
        restart()
    else:
        run.power('reboot')
    machine.wait_event('RESET', 120)
    stop_at_menu(run, 60)
    return before


def restore(run):
    base = os.path.join(OUT, 'installed.qcow2')
    if not os.path.exists(base):
        raise vm.Failure('no installed drive: run the install scenario first')
    disk = vm.overlay(base, os.path.join(run.dir, 'drive.qcow2'))
    shutil.copyfile(os.path.join(OUT, 'installed.fd'), os.path.join(run.dir, 'firmware.fd'))
    machine = run.start(disks=[(disk, DRIVE)], network='none')
    sign_in(run)

    # 1. An update goes wrong, and the desktop still runs. APT saves a copy
    # before and after its work with nobody asking. Restore from the desktop.
    run.guest('DEBIAN_FRONTEND=noninteractive apt-get remove -y lumenstep-calculator >/dev/null', seconds=300)
    run.guest('touch /etc/BROKEN-BY-UPDATE')
    saved = run.guest("snapper -c root list --columns type,description | grep -E '(pre|post) +. apt' | wc -l")
    assert saved == '2', f'the update saved {saved} copies, not one before and one after'
    run.note('the update saved a copy before and after, on its own')
    run.wait_for('! systemctl is-active -q lumenstep-restore-menu.service', 60, 'the startup entries')
    # Opened the way a person opens it, so the session vouches for who is asking.
    machine.key('meta_l')
    time.sleep(2.5)
    machine.type('Restore')
    time.sleep(1.5)
    run.shot('all-apps-restore')
    machine.key('ret')
    run.wait_page('choose', 40, 'restore')
    time.sleep(2)
    run.shot('restore-choose')
    # Newest first: after the update, then before it.
    machine.key('down')
    machine.key('down')
    time.sleep(0.4)
    run.shot('restore-chosen')
    run.go('ask', app='restore')
    run.shot('restore-ask')
    machine.key('ret')
    # The session asks for an administrator's password before anything changes.
    run.wait_for('pgrep -f polkit-agent-helper >/dev/null || pgrep -f "pkexec.*restore" >/dev/null', 20, 'the password prompt')
    time.sleep(2.5)
    run.shot('restore-password')
    machine.type(PASSWORD)
    machine.key('ret')
    run.wait_page('done', 120, 'restore')
    run.shot('restore-done')
    chosen = run.guest('grep "restoring copy" /var/log/lumenstep-restore.log | tail -1')
    assert 'Before an update' in chosen, chosen
    before = machine.boot()
    machine.key('ret')
    machine.wait_restart(before, 240)
    sign_in(run)
    run.shot('restored-desktop')
    state = run.guest('''
        ls /etc/BROKEN-BY-UPDATE 2>/dev/null || echo "the mark of the bad update is gone"
        ls /usr/share/applications/org.lumenstep.calculator.desktop
        dpkg-query -W -f '${Package} is ${db:Status-Status}\n' lumenstep-calculator
        findmnt -n -o FSROOT /
        btrfs subvolume list / | grep -c rootfs_backup
        snapper --no-dbus -c root list --columns number,type,description | tail -n +3 | paste -sd';'
        systemctl --failed --no-legend | wc -l''')
    for line in state.splitlines():
        run.note(line)
    assert 'is gone' in state and 'calculator.desktop' in state and '/@rootfs' in state, state
    assert 'lumenstep-calculator is installed' in state, state
    assert 'Before restoring' in state, 'no way back was saved'
    run.guest(INSTALLED)

    # 2. The desktop won't start at all. Restore from the startup menu.
    run.guest('''snapper -c root create -d "Before the bad change" -c number
        rm -rf /usr/lib/lumenstep/opt/lumen/labwc-native /usr/lib/lumenstep/greeter
        touch /etc/BROKEN-DESKTOP''')
    newest = 'snapper --no-dbus -c root list --columns number | tail -1'
    saved = int(run.guest(newest))
    # First show that it really does not start.
    before = restart_to_menu(run)
    run.shot('menu', settle=3)
    machine.key('ret')
    machine.wait_restart(before, 240)
    time.sleep(25)
    run.shot('desktop-does-not-start')
    assert machine.guest('pgrep -x LumenGreeter', check=False)[0] != 0, 'the sign-in screen still starts'
    # That start saved a copy as well, of a desktop that cannot draw.
    run.wait_for(f'[ "$({newest})" -gt {saved} ]', 90, 'the copy saved at this start')
    run.wait_for('! systemctl is-active -q lumenstep-restore-menu.service && '
                 'grep -c "^menuentry" /boot/grub/grub-btrfs.cfg >/dev/null', 60, 'the startup entries')
    time.sleep(3)
    top = offered(run.guest('cat /boot/grub/grub.cfg'))
    titles = offered(run.guest('cat /boot/grub/grub-btrfs.cfg'))
    run.note('startup menu: ' + ' | '.join(top))
    run.note('saved copies offered: ' + ' | '.join(titles))
    wanted = next(index for index, title in enumerate(titles) if 'Before the bad change' in title)
    broken = next(index for index, title in enumerate(titles) if 'When the computer started' in title)
    assert broken < wanted, titles

    def choose(copy, name):
        """From the startup menu, open Restore LumenStep and start a copy."""
        for _ in range(top.index('Restore LumenStep')):
            machine.key('down')
        time.sleep(0.5)
        run.shot('menu-restore', settle=3)
        machine.key('ret')
        machine.wait_text('Before', os.path.join(run.dir, 'shots', 'menu-wait.png'), 20)
        for _ in range(copy):
            machine.key('down')
        time.sleep(0.5)
        run.shot(name, settle=3)
        machine.key('ret')

    # Someone picks that newest copy by mistake. It cannot show the restore
    # screen, so it asks in plain text, and they leave without restoring.
    before = restart_to_menu(run)
    choose(broken, 'menu-copies-newest')
    machine.wait_restart(before, 240)
    machine.wait_text('Type R and press Enter', os.path.join(run.dir, 'shots', 'menu-wait.png'), 120)
    run.shot('screen-plain-text', settle=3)
    where = run.guest('findmnt -n -o FSROOT /')
    assert '/@snapshots/' in where, where

    def leave():
        machine.type('s')
        machine.key('ret')
        time.sleep(1.5)
        machine.key('ret')
    before = restart_to_menu(run, leave)
    # This time the copy from before the change.
    choose(wanted, 'menu-copies')
    machine.wait_restart(before, 240)
    run.wait_page('ask', 120, 'restore')
    time.sleep(2)
    run.shot('screen-ask')
    corners = machine.corners()
    assert len(corners) == 1, f'the restore screen does not reach every corner: {corners}'
    where = run.guest('findmnt -n -o FSROOT,OPTIONS / | cut -c1-60; systemctl is-active lumenstep-restore-screen.service')
    run.note(f'started from a copy: {where}')
    assert '/@snapshots/' in where, where
    machine.key('ret')
    run.wait_page('done', 120, 'restore')
    run.shot('screen-done')
    before = machine.boot()
    machine.key('ret')
    machine.wait_restart(before, 240)
    sign_in(run, 'sign-in-after-restore')
    run.shot('restored-desktop-again')
    state = run.guest('''ls /etc/BROKEN-DESKTOP 2>/dev/null || echo "the broken desktop is gone"
        findmnt -n -o FSROOT /; test -x /usr/lib/lumenstep/opt/lumen/labwc-native && echo "the desktop is back"''')
    for line in state.splitlines():
        run.note(line)
    assert 'is gone' in state and 'is back' in state and '/@rootfs' in state, state
    run.guest(INSTALLED)
    # What the restores set aside is thinned out at the next normal start.
    run.guest('systemctl start lumenstep-restore-menu.service')
    aside = run.guest('btrfs subvolume list / | grep -c rootfs_backup')
    run.note(f'systems set aside after tidying: {aside}')
    assert aside == '1', aside


def protection(run):
    base = os.path.join(OUT, 'installed.qcow2')
    if not os.path.exists(base):
        raise vm.Failure('no installed drive: run the install scenario first')
    disk = vm.overlay(base, os.path.join(run.dir, 'drive.qcow2'))
    shutil.copyfile(os.path.join(OUT, 'installed.fd'), os.path.join(run.dir, 'firmware.fd'))
    machine = run.start(disks=[(disk, DRIVE)], network='none')
    machine.wait_agent(240)
    run.wait_for('pgrep -x LumenGreeter >/dev/null', 180, 'the sign-in screen')
    time.sleep(5)
    tries, wait = (int(run.guest(f"sed -n 's/^{name} = //p' /etc/security/lumenstep-sign-in.conf"))
                   for name in ('deny', 'unlock_time'))
    notice = run.guest('cat /usr/lib/lumenstep/protection/notice')
    run.note(f'{tries} wrong passwords, then: {notice}')

    def counted():
        return int(run.guest(f"faillock --user {LOGIN} | grep -c ' V$' || true"))

    def wrong_passwords():
        for attempt in range(1, tries + 1):
            machine.type('not it')
            machine.key('ret')
            run.wait_for(f"[ $(faillock --user {LOGIN} | grep -c ' V$') = {attempt} ]", 30,
                         f'wrong password {attempt} to be counted')
            # The system holds its answer to a wrong password for up to three
            # seconds after counting it. Then the question comes back.
            time.sleep(5)

    def told(name):
        run.count += 1
        path = os.path.join(run.dir, 'shots', f'{run.count:02d}-{name}.png')
        machine.wait_text(notice, path, 20, tinted=True)

    # 1. The sign-in screen. The fifth wrong password is answered with the
    # wait at once, and the password field is gone.
    wrong_passwords()
    told('sign-in-wait')
    # A password typed again out of habit lands in no field, and Continue is
    # turned away while the wait lasts. Neither is counted. Had the keys
    # reached the username, Continue would have asked about somebody else and
    # been given a password to ask for.
    machine.type('habit')
    machine.key('ret')
    time.sleep(3)
    told('sign-in-still-waiting')   # Still about maya: the keys reached no field.
    assert counted() == tries, 'a try during the wait was counted'
    assert not run.guest(f'pgrep -u {LOGIN} -f desktop/shell.py || true'), 'signed in during the wait'
    time.sleep(wait + 1)
    machine.key('ret')
    time.sleep(3)
    run.shot('sign-in-after-the-wait')
    machine.type(PASSWORD)
    machine.key('ret')
    run.wait_for(f'pgrep -u {LOGIN} -f desktop/shell.py >/dev/null', 120, 'the desktop after the wait')
    assert counted() == 0, 'the right password did not forget the count'
    run.note('sign-in screen: the wait was shown, ended, and the right password signed in')
    time.sleep(8)

    # 2. The lock screen, which checks the password as the person it locks.
    # The count is a file of theirs that opening the session made.
    owner = run.guest(f'stat -c %U /run/faillock/{LOGIN}')
    assert owner == LOGIN, f'the count for {LOGIN} belongs to {owner}'
    machine.key('meta_l', 'l')
    run.wait_for('pgrep -x swaylock-lumen >/dev/null', 30, 'the lock screen')
    time.sleep(3)
    run.shot('locked')
    wrong_passwords()
    # It says so on the next try, even with the right password.
    machine.type(PASSWORD)
    machine.key('ret')
    told('lock-wait')
    assert counted() == tries, 'a try during the wait was counted'
    assert run.guest('pgrep -x swaylock-lumen'), 'unlocked during the wait'
    time.sleep(wait + 1)
    machine.type(PASSWORD)
    machine.key('ret')
    run.wait_for('! pgrep -x swaylock-lumen >/dev/null', 30, 'the screen to unlock after the wait')
    assert counted() == 0, 'unlocking did not forget the count'
    run.shot('unlocked')
    run.note('lock screen: the wait was shown, ended, and the right password unlocked')


def small(run):
    machine = live_desktop(run, size='12G')
    assert run.page() == 'welcome'
    machine.key('ret')
    deadline = time.monotonic() + 60
    while run.page() in ('welcome', 'checking'):
        if time.monotonic() > deadline:
            raise vm.Failure('the installer never finished looking at the drives')
        time.sleep(0.4)
    run.wait_page('stop.small')
    run.shot('drive-too-small')
    # Save Details writes the report where the person chooses.
    machine.key('shift', 'tab')
    machine.key('spc')
    time.sleep(3)
    run.shot('save-details')
    machine.key('ret')
    time.sleep(2)
    run.shot('details-saved')
    saved = run.guest('ls /home/live/Documents/ /home/live/ | grep -i "details" || true')
    run.note(f'saved report: {saved or "not found"}')
    assert saved, 'the details were not saved'
    run.untouched('when the flow stopped for a drive that is too small')


def failure(run):
    machine = live_desktop(run, network='none')
    answer(run, shots=False)
    run.untouched('before the confirmation was answered')
    time.sleep(1.2)
    machine.key('tab')
    time.sleep(0.4)
    machine.key('spc')
    run.wait_page('installing', 20)
    # Wait until the system is being copied, then take the drive away, as a
    # failing drive or a loose cable would.
    # The engine's log is only readable once it has ended, so look for the
    # program that does the copying.
    run.wait_for('pgrep -x rsync >/dev/null', 240, 'the copy to begin')
    time.sleep(8)
    run.shot('installing')
    assert run.guest('pgrep -x rsync >/dev/null && echo yes', check=False) == 'yes', 'the copy ended too soon'
    run.guest('echo 1 >/sys/block/sda/device/delete')
    run.note('removed the drive while the system was being copied')
    deadline = time.monotonic() + 600
    while run.page() == 'installing':
        if time.monotonic() > deadline:
            raise vm.Failure('the installer never noticed the failed drive')
        time.sleep(2)
    time.sleep(1.5)
    page = run.page()
    run.note(f'the installer stopped on: {page}')
    run.shot('installation-failed')
    assert page == 'stop.failed', page
    machine.key('shift', 'tab')
    machine.key('spc')
    time.sleep(3)
    run.shot('save-details')
    machine.key('ret')
    time.sleep(2)
    run.shot('details-saved')
    saved = run.guest('grep -l "" /home/live/Documents/*etails* /home/live/*etails* 2>/dev/null | head -1')
    assert saved, 'the details were not saved'
    report = run.guest(f'cat "{saved}"')
    assert PASSWORD not in report, 'the saved details hold the password'
    run.note(f'saved report: {saved} ({len(report.splitlines())} lines, no password in it)')
    # The live desktop is still usable.
    assert run.guest('pgrep -u live -f desktop/shell.py >/dev/null && echo yes') == 'yes'


# Sharing a drive with the system already on it

def kept_drive(run, built):
    """A throwaway copy of a drive iso/media.py keeps, with its firmware settings."""
    base, state = built
    shutil.copyfile(state, os.path.join(run.dir, 'firmware.fd'))
    return vm.overlay(base, os.path.join(run.dir, 'drive.qcow2'))


def keep_other(run):
    """From the drive to whatever follows the answer that keeps what is there."""
    run.go('how')
    run.shot('how')
    run.machine.key('ret')
    deadline = time.monotonic() + 60
    while run.page() in ('how', 'checking'):
        if time.monotonic() > deadline:
            raise vm.Failure('the installer never answered the question of keeping the other system')
        time.sleep(0.4)
    time.sleep(1.2)
    return run.page()


def install_beside(run, disk, model, system):
    """Install LumenStep beside the system on the drive. Returns the names the
    startup menu offers afterwards."""
    machine = live_desktop(run, network='none', disk=disk, model=model)
    run.shot('live-desktop')
    answer(run, confirm=False)
    page = keep_other(run)
    if page == 'share':
        run.shot('share')
        run.go('confirm')
    assert run.page() == 'confirm', f'expected the confirmation, got {run.page()}'
    run.shot('confirm-beside')
    run.untouched('before the confirmation was answered')
    # The way back holds the focus and Return, as when erasing.
    time.sleep(1.2)
    machine.key('tab')
    time.sleep(0.4)
    run.shot('confirm-beside-focused')
    machine.key('spc')
    wait_installed(run)
    machine.key('ret')
    machine.wait_off(120)
    run.stop()
    # The USB drive is out. The startup menu waits, then starts LumenStep.
    machine = run.start(disks=[(disk, model)], network='none')
    stop_at_menu(run, 90)
    run.shot('menu')
    machine.key('ret')
    first_start(run, disk, model, started=True)
    names = offered(run.guest('cat /boot/grub/grub.cfg'))
    run.note('the startup menu offers: ' + ', '.join(names))
    assert system in names, f'{system} is not in the startup menu'
    layout = run.guest("lsblk -no NAME,SIZE,FSTYPE,PARTLABEL /dev/sda | sed 's/[^[:print:]]//g'")
    for line in layout.splitlines():
        run.note(line)
    started = run.guest('ls /boot/efi/EFI | paste -sd" "')
    run.note(f'startup programs on the shared volume: {started}')
    # Windows keeps the computer's clock in local time, so beside Windows
    # LumenStep reads it that way too. Beside anything else it stays UTC.
    clock = run.guest('grep -sx LOCAL /etc/adjtime || echo UTC')
    run.note(f"the computer's own clock is read as: {clock}")
    assert clock == ('LOCAL' if system == 'Windows' else 'UTC'), clock
    return names


def start_other(run, names, system, shot):
    """Restart, and choose the other system from the startup menu."""
    before = restart_to_menu(run)
    for _ in range(names.index(system)):
        run.machine.key('down')
    time.sleep(0.5)
    run.shot(shot)
    run.machine.key('ret')
    return before


def heard(machine, since, words, seconds):
    """Wait until the machine has said the words on its serial port. Returns
    everything it said from the position on."""
    deadline = time.monotonic() + seconds
    while True:
        said = machine.serial(since)
        if words in said:
            return said
        if time.monotonic() > deadline:
            raise vm.Failure(f'never heard “{words}” on the serial port')
        time.sleep(1)


def beside_linux(run):
    disk = kept_drive(run, media.ubuntu())
    names = install_beside(run, disk, media.UBUNTU_DRIVE, 'Ubuntu')
    # Ubuntu's own volume passes its own check after giving up room.
    check = run.guest('e2fsck -fn "$(blkid -t LABEL=cloudimg-rootfs -o device)" 2>&1 | tail -n 1; '
                      'echo "result ${PIPESTATUS[0]}"')
    run.note(f'Ubuntu volume check: {" ".join(check.split())}')
    assert check.endswith('result 0'), check
    machine = run.machine
    # Ubuntu also speaks on its serial port, where its words arrive exactly.
    since = machine.serial_end()
    before = start_other(run, names, 'Ubuntu', 'menu-ubuntu')
    heard(machine, since, f'{media.UBUNTU_NAME} login:', 300)
    time.sleep(3)
    run.shot('ubuntu-started')
    machine.type(media.UBUNTU_ACCOUNT)
    machine.key('ret')
    time.sleep(2)
    machine.type(media.UBUNTU_PASSWORD)
    machine.key('ret')
    time.sleep(6)
    since = machine.serial_end()
    machine.type(f"clear; sudo sh -c '(cat {media.UBUNTU_FILE[0]}; mokutil --sb-state; df -h / | tail -1; "
                 "echo LUMENTEST SAID) 2>&1 | tee /dev/ttyS0'")
    machine.key('ret')
    seen = heard(machine, since, 'LUMENTEST SAID', 60)
    run.shot('ubuntu-signed-in')
    assert media.UBUNTU_FILE[1] in seen and 'SecureBoot enabled' in seen, seen
    for line in seen.splitlines()[:3]:
        run.note(f'Ubuntu says: {" ".join(line.split())}')
    run.note('Ubuntu started from the menu with Secure Boot on, and its files are there')
    # And back: LumenStep is still the first answer.
    machine.type('sudo reboot')
    machine.events.clear()
    machine.key('ret')
    machine.wait_event('RESET', 120)
    machine.wait_restart(before, 300)
    sign_in(run)
    run.shot('lumenstep-again')
    run.guest(INSTALLED)


def beside_windows(run):
    disk = kept_drive(run, media.windows())
    names = install_beside(run, disk, media.WINDOWS_DRIVE, 'Windows')
    machine = run.machine
    start_other(run, names, 'Windows', 'menu-windows')
    # Windows may check its drive the first time, as the last page said.
    path = os.path.join(run.dir, 'shots', 'menu-wait.png')
    machine.wait_text('LUMENTEST WINDOWS STARTED', path, 900, pale=True)
    # Its next line says whether Secure Boot is on. It can take a while to
    # appear, so wait for the line itself and not for a number of seconds.
    machine.wait_text('SECURE BOOT True', path, 120, pale=True)
    os.unlink(path)
    run.shot('windows-started')
    run.note('Windows started from the menu with Secure Boot on')


def windows_does(run, disk, script, shot, minutes=15):
    """Start the Windows on the drive, have it run the commands, and wait
    until it has switched itself off. The commands end by asking for that,
    with time to spare for their last words to be seen."""
    disc = media.commands(os.path.join(run.dir, 'commands.iso'), script)
    machine = run.start(disks=[(disk, media.WINDOWS_DRIVE)], discs=[disc], memory=6144, network='none')
    deadline = time.monotonic() + minutes * 60
    kept = os.path.join(run.dir, 'shots', f'{shot}.png')
    ran = False
    while machine.process.poll() is None:
        if time.monotonic() > deadline:
            run.shot('unexpected')
            raise vm.Failure(f'Windows was still running after {minutes} minutes')
        try:
            if media.COMMANDS_RAN in ' '.join(machine.pale_text().split()):
                machine.screenshot(kept)
                ran = True
        except vm.Failure:
            break   # It switched off while being looked at.
        time.sleep(2)
    run.stop()
    if not ran:
        raise vm.Failure('Windows switched off without showing that it ran the commands')
    run.count += 1


def stops_here(run, disk, model, page, shot):
    """Start the USB drive, ask to keep what is on the drive, and expect the
    flow to stop on the page, with the drive untouched."""
    live_desktop(run, network='none', disk=disk, model=model)
    answer(run, shots=False, confirm=False)
    found = keep_other(run)
    run.shot(shot)
    assert found == page, f'expected {page}, got {found}'
    run.untouched(f'when the flow stopped on {page}')
    run.stop()


def beside_stops(run):
    def fresh(name):
        os.makedirs(os.path.join(run.dir, name), exist_ok=True)
        base, state = media.windows()
        shutil.copyfile(state, os.path.join(run.dir, 'firmware.fd'))
        return vm.overlay(base, os.path.join(run.dir, name, 'drive.qcow2'))

    # Fast Startup: what the Start menu's Shut down does on most PCs.
    disk = fresh('asleep')
    windows_does(run, disk, 'powercfg /h on\npowercfg /a\nshutdown /s /hybrid /t 20', 'windows-fast-startup')
    stops_here(run, disk, media.WINDOWS_DRIVE, 'stop.asleepWindows', 'stop-fast-startup')

    # Switched off in the middle of running, as when the power is cut. Windows
    # may be busy or idle at that moment. Busy, it has marked the volume for
    # checking. Idle, the only sign is a journal it never closed.
    disk = fresh('unclean')
    machine = run.start(disks=[(disk, media.WINDOWS_DRIVE)], memory=6144, network='none')
    path = os.path.join(run.dir, 'shots', 'menu-wait.png')
    machine.wait_text('LUMENTEST WINDOWS STARTED', path, 600, pale=True)
    os.unlink(path)
    time.sleep(5)
    run.stop()
    stops_here(run, disk, media.WINDOWS_DRIVE, 'stop.uncleanWindows', 'stop-unclean')

    # BitLocker, with a password because this machine has no security chip.
    disk = fresh('locked')
    windows_does(run, disk, r'''
reg add HKLM\SOFTWARE\Policies\Microsoft\FVE /v UseAdvancedStartup /t REG_DWORD /d 1 /f
reg add HKLM\SOFTWARE\Policies\Microsoft\FVE /v EnableBDEWithNoTPM /t REG_DWORD /d 1 /f
reg add HKLM\SOFTWARE\Policies\Microsoft\FVE /v UseTPM /t REG_DWORD /d 2 /f
powershell -NoProfile -Command "Enable-BitLocker -MountPoint 'C:' -PasswordProtector -Password (ConvertTo-SecureString 'lumentest drive lock' -AsPlainText -Force) -UsedSpaceOnly -SkipHardwareTest"
manage-bde -status C:
shutdown /s /t 20
''', 'windows-bitlocker')
    stops_here(run, disk, media.WINDOWS_DRIVE, 'stop.locked', 'stop-bitlocker')

    # Nearly full.
    disk = fresh('full')
    windows_does(run, disk, r'''
powershell -NoProfile -Command "fsutil file createnew C:\lumentest\fill.bin ((Get-PSDrive C).Free - 9GB)"
dir C:\lumentest
shutdown /s /t 20
''', 'windows-full')
    stops_here(run, disk, media.WINDOWS_DRIVE, 'stop.room', 'stop-room')

    # LumenStep itself is on the drive, on a kind of volume that is not resized.
    base = os.path.join(OUT, 'installed.qcow2')
    if not os.path.exists(base):
        raise vm.Failure('no installed drive: run the install scenario first')
    os.makedirs(os.path.join(run.dir, 'own'), exist_ok=True)
    shutil.copyfile(os.path.join(OUT, 'installed.fd'), os.path.join(run.dir, 'firmware.fd'))
    disk = vm.overlay(base, os.path.join(run.dir, 'own', 'drive.qcow2'))
    stops_here(run, disk, DRIVE, 'stop.layout', 'stop-layout')


# The installer updating itself. LumenStep's archive is stood in for by one
# that is made inside the machine and thrown away with it.
ARCHIVE = 'python3 -IB /run/lumentest/disposable_archive.py'
UPDATE = '/usr/lib/lumenstep/installer/update'
INSTALLER = "dpkg-query -W -f '${Version} ${db:Status-Abbrev}' lumenstep-installer"


def disposable_archive(run):
    """Put an archive of the test's own in the place of lumenstep.org: its
    address and its key replace the ones the USB drive carries, in the running
    system only. Returns the installer's version and the newer one on offer.

    The newer installer is the one this checkout built, when that is newer
    than the USB drive's. That is the check a release needs: an older USB
    drive, updated to the installer about to be published, still installs.
    Otherwise it is the USB drive's own installer under a later version."""
    share = run.machine.share
    shutil.copy(os.path.join(ROOT, 'installer/app/test/disposable_archive.py'), share)
    built = sorted(name for name in os.listdir(os.path.join(vm.BUILD, 'packages'))
                   if name.startswith('lumenstep-installer_')) if os.path.isdir(os.path.join(vm.BUILD, 'packages')) else []
    given = ''
    if built:
        shutil.copy(os.path.join(vm.BUILD, 'packages', built[-1]), os.path.join(share, 'built.deb'))
        if run.machine.guest('dpkg --compare-versions "$(dpkg-deb -f /run/lumentest/built.deb Version)" gt '
                             '"$(dpkg-query -W -f \'${Version}\' lumenstep-installer)"', check=False)[0] == 0:
            given = '/run/lumentest/built.deb'
    made = dict(item.split('=') for item in run.guest(f'{ARCHIVE} prepare {given}', seconds=300).splitlines()[-1].split())
    run.note(f'installer on the USB drive: {made["installed"]}; on offer: {made["newer"]}'
             + (' (built by this checkout)' if given else ' (the same installer, renumbered)'))
    return made['installed'], made['newer']


def reopen_installer(run):
    """Close Install LumenStep and open it again as a person does. The app
    asks the archive once, when it finds a connection, so each case starts
    with a fresh one."""
    machine = run.machine
    machine.key('ctrl', 'w')
    run.wait_for('! pgrep -u live -x LumenInstaller >/dev/null', 30, 'the installer closing')
    run.guest('rm -f /run/user/1000/lumenstep-installer.page')
    machine.key('meta_l')
    time.sleep(2.5)
    machine.type('Install')
    time.sleep(1.5)
    machine.key('ret')
    run.wait_page('welcome', 60)
    time.sleep(2)


def to_keyboard(run):
    """From the welcome to the keyboard, past the look at the drives."""
    assert run.page() == 'welcome', run.page()
    run.machine.key('ret')
    deadline = time.monotonic() + 60
    while run.page() in ('welcome', 'checking'):
        if time.monotonic() > deadline:
            raise vm.Failure('the installer never finished looking at the drives')
        time.sleep(0.4)
    run.wait_page('keyboard')


def name_to_confirmation(run, shots=True):
    """The questions from the name to the confirmation."""
    machine = run.machine
    keep = run.shot if shots else (lambda name: None)
    machine.type(NAME)
    run.go('password')
    machine.type(PASSWORD)
    machine.key('tab')
    machine.type(PASSWORD)
    run.go('place')
    machine.type('chic')
    machine.key('ret')
    run.go('drive')
    keep('drive')
    run.go('confirm')
    keep('confirm')


def update(run):
    machine = live_desktop(run)
    installed, newer = disposable_archive(run)
    run.guest(f'{ARCHIVE} offer newer')
    reopen_installer(run)
    to_keyboard(run)
    # Online, and the archive holds a newer installer: offered before the name.
    run.go('update')
    run.shot('update-offered')
    run.untouched('when the newer installer was offered')
    assert run.guest(INSTALLER) == f'{installed} ii'
    before = run.guest('pgrep -u live -x LumenInstaller')
    # Update Installer is the default. The app closes, and opens again past the
    # question it had reached.
    started = time.monotonic()
    machine.key('ret')
    run.wait_for(f'[ "$({INSTALLER})" = "{newer} ii " ]', 120, 'the newer installer')
    # From an archive on the same machine this takes a couple of seconds. The
    # pages shown meanwhile are in installer/app/ui-test.
    run.wait_page('name', 90)
    run.note(f'updated and open again in {time.monotonic() - started:.0f} seconds')
    run.shot('name-after-update')
    state = run.guest(f'''pid=$(pgrep -u live -x LumenInstaller); echo "pid $pid"
        readlink /proc/$pid/exe
        {INSTALLER}; echo
        cat /usr/lib/lumenstep/installer/updated-by-test 2>/dev/null | sed 's/^/marked /'
        echo "fetched as root: $(grep -c unsandboxed /run/lumenstep-installer/update.log)"''')
    for line in state.splitlines():
        run.note(line)
    # The same app, now running the files that were just installed.
    assert f'pid {before}' in state and '(deleted)' not in state and f'{newer} ii' in state, state
    assert 'fetched as root: 0' in state, state
    if newer.endswith('+newer'):
        assert f'marked {newer}' in state, state
    # Only the installer changed. Every other package is the USB drive's.
    others = run.guest("dpkg-query -W -f '${Package} ${Version}\\n' 'lumenstep-*' | grep -v '^lumenstep-installer ' "
                       "| awk '{print $2}' | sort -u")
    run.note(f'every other LumenStep package is still {others}')
    assert len(others.split()) == 1 and others != newer, others
    run.untouched('while the installer updated itself')
    name_to_confirmation(run)
    run.untouched('before the confirmation was answered')
    time.sleep(1.2)
    machine.key('tab')
    time.sleep(0.4)
    machine.key('spc')
    wait_installed(run)
    assert sum(machine.writes()) > 1000, 'the drive was hardly written to'
    machine.key('ret')
    machine.wait_off(120)
    run.stop()
    # The system on the drive is the USB drive's, installed by the newer installer.
    first_start(run, os.path.join(run.dir, 'drive.qcow2'))


def update_refused(run):
    machine = live_desktop(run)
    installed, newer = disposable_archive(run)
    cases = (('same', 'current', 'an archive with nothing newer'),
             ('unsigned', '"code": "unsigned"', 'an archive that is not signed'),
             ('stranger', '"code": "unsigned"', "an archive signed with a stranger's key"),
             (None, '"code": "unreachable"', 'an archive that is not there'))
    for kind, answer, what in cases:
        run.guest(f'{ARCHIVE} offer {kind}' if kind else f'{ARCHIVE} stop')
        # What the installer's own helper makes of it, asked as the app asks.
        said = run.guest(f'sudo -u live {UPDATE} check || true')
        run.note(f'{what}: {said}')
        assert answer in said and 'available' not in said, said
        if kind in ('unsigned', 'stranger'):
            # Told to install it all the same, it installs nothing.
            forced = run.guest(f"echo '{{\"version\": \"{newer}\"}}' | {UPDATE} apply || true")
            assert '"code": "unsigned"' in forced and '"installer": "intact"' in forced, forced
        reopen_installer(run)
        to_keyboard(run)
        started = time.monotonic()
        run.go('name')
        waited = time.monotonic() - started
        run.note(f'{what}: no offer, and the name was asked after {waited:.1f} seconds')
        assert waited < 12, f'{what} held the flow for {waited:.1f} seconds'
        run.shot(f'no-offer-{kind or "nobody"}')
        assert run.guest(INSTALLER) == f'{installed} ii', run.guest(INSTALLER)
    assert run.guest('ls /usr/lib/lumenstep/installer/updated-by-test 2>/dev/null || echo unmarked') == 'unmarked'
    # The installer that was there carries on, and still has written nothing.
    name_to_confirmation(run, shots=False)
    run.shot('confirm-with-the-installer-that-was-there')
    run.untouched('with every archive refused, up to the confirmation')


def update_offline(run):
    live_desktop(run, network='none')
    # Every time the installer asks the archive is written down, by a script
    # the test puts in front of the helper. Then the app is opened afresh.
    run.guest(f'''set -e
        cp {UPDATE} /run/update-helper
        printf '%s\\n' '#!/bin/sh' 'echo "$@" >>/run/update-asked' 'exec /run/update-helper "$@"' >/run/update-noted
        chmod 755 /run/update-noted
        mount --bind /run/update-noted {UPDATE}''')
    reopen_installer(run)
    to_keyboard(run)
    started = time.monotonic()
    run.go('internet.none')
    run.go('name')
    waited = time.monotonic() - started
    run.shot('name-offline')
    run.note(f'offline: no offer, and two pages took {waited:.1f} seconds')
    # Each page takes about a second to arrive and be seen by the test.
    assert waited < 8, f'the flow took {waited:.1f} seconds with no network'
    asked = run.guest('cat /run/update-asked 2>/dev/null || true')
    assert not asked, f'the archive was asked without a network: {asked}'
    run.untouched('offline, up to the name')


# A Wi-Fi network as joining one during setup leaves it: saved for every
# account, password and all. The network does not exist.
WIFI, WIFI_PASSWORD = 'Harbor Cafe', 'harbor light 7'
JOINED = f"""set -e
install -m600 /dev/stdin '/etc/NetworkManager/system-connections/{WIFI}.nmconnection' <<'END'
[connection]
id={WIFI}
uuid=6d1f0c1e-5a4b-4b7e-9d53-0e2a8f1c7a11
type=wifi

[wifi]
mode=infrastructure
ssid={WIFI}

[wifi-security]
key-mgmt=wpa-psk
psk={WIFI_PASSWORD}

[ipv4]
method=auto

[ipv6]
method=auto
END
nmcli connection reload
nmcli -t -f NAME connection show | grep -qx '{WIFI}'"""
FIRST_START = '/usr/lib/lumenstep/first-start'
FIRST_START_STATE = '/var/lib/lumenstep-first-start'
FIRST_START_ACCOUNT = '_lumenstep-first-start'
PEOPLE = "awk -F: '$3 >= 1000 && $3 < 65534 {print $1}' /etc/passwd | paste -sd,"
# What a computer set up for someone else must report before its owner has
# answered anything, checked as root inside it at its first start.
HANDED_OVER = rf'''
set -e
{NEVER}
# Nobody has an account, nobody can sign in as root, and no home was made.
test -z "$({PEOPLE})"
[ "$(passwd -S root | cut -d' ' -f2)" = L ]
test -z "$(ls -A /home)"
# The installer's marker, exactly as first start reads it, and first start is due.
[ "$(cat {FIRST_START_STATE}/pending)" = 'lumenstep-first-start 1' ]
[ "$(wc -l <{FIRST_START_STATE}/pending)" = 1 ]
[ "$(stat -c '%a %U:%G' {FIRST_START_STATE}/pending)" = '644 root:root' ]
[ "$(stat -c '%a %U:%G' {FIRST_START_STATE})" = '755 root:root' ]
{FIRST_START}/helper armed
# Named for the kind of computer it is, and for nobody.
[ "$(hostname)" = lumenstep-computer ] && [ "$(cat /etc/hostname)" = lumenstep-computer ]
[ "$(stat -c '%a %U' /etc/hosts)" = '644 root' ]
grep -qx '127.0.1.1  lumenstep-computer' /etc/hosts
runuser -u nobody -- getent hosts lumenstep-computer localhost >/dev/null
# Administrators are the members of sudo, by Debian's own rule.
grep -q '^%sudo[[:space:]]*ALL=(ALL:ALL) ALL$' /etc/sudoers && visudo -c >/dev/null
# The installing person's network stayed with them.
test -z "$(ls -A /etc/NetworkManager/system-connections 2>/dev/null)"
never grep -rqF -e '{WIFI_PASSWORD}' -e '{WIFI}' /etc /var/lib/NetworkManager
# The keyboard and the time zone are the installer's answers.
grep -qx 'XKBLAYOUT="de"' /etc/default/keyboard
[ "$(readlink /etc/localtime)" = /usr/share/zoneinfo/Europe/Berlin ]
[ -z "$(dpkg -l lumenstep-installer calamares live-boot 2>/dev/null | grep '^ii')" ]
mokutil --sb-state | grep -qx 'SecureBoot enabled'
test -z "$(systemctl --failed --no-legend)"
'''


def german(text):
    """The keys that type a text on a German keyboard: Y and Z change places."""
    return text.translate(str.maketrans('yzYZ', 'zyZY'))


def copies(run, moment):
    """Note the saved copies as snapper has them and as the startup menu
    offers them, and return both."""
    run.wait_for('! systemctl is-active -q lumenstep-restore-menu.service && test -s /boot/grub/grub-btrfs.cfg',
                 120, 'the startup entries')
    saved = run.guest("snapper --no-dbus -c root list --columns number,type,description | tail -n +3 | "
                      "sed 's/ *| */, /g; s/^ *//; s/ *$//' | paste -sd';'")
    titles = offered(run.guest('cat /boot/grub/grub-btrfs.cfg'))
    run.note(f'{moment}, saved copies (number, type, description): {saved}')
    run.note(f'{moment}, the startup menu offers: ' + ' | '.join(titles))
    return saved, titles


# The number of the copy first start saves once the owner has an account.
SET_UP_COPY = "snapper --no-dbus -c root list --columns number,description | " \
              "sed -n 's/^ *\\([0-9]\\+\\)[^|]*| set up *$/\\1/p' | tail -1"


def owners_copies(run, login):
    """After first start, no saved copy is from before the owner had an
    account: not on the drive, not in Restore's list and not in the startup
    menu. The copy saved when the computer was set up is there, with the
    account in it and nothing of first start. Returns its number and the
    numbers of all the copies kept."""
    run.wait_for('! systemctl is-active -q lumenstep-restore-menu.service && '
                 'grep -q "When this computer was set up" /boot/grub/grub-btrfs.cfg', 180, 'the copy in the startup menu')
    time.sleep(3)
    held = run.guest(rf"""set -e
        {NEVER}
        number=$({SET_UP_COPY})
        test -n "$number"
        copy=/.snapshots/$number/snapshot
        grep -q '^{login}:' $copy/etc/passwd
        test -d $copy{FIRST_START_STATE} && test -z "$(ls -A $copy{FIRST_START_STATE})"
        # By what each copy on the drive holds: somebody's account, and no marker.
        for kept in /.snapshots/[0-9]*/snapshot; do
            never test -e $kept{FIRST_START_STATE}/pending
            test -n "$(awk -F: '$3 >= 1000 && $3 < 65534' $kept/etc/passwd)"
        done
        # The startup menu offers only copies that are there, and not the installer's.
        for offered in $(grep -o 'subvol="@snapshots/[0-9]*/snapshot"' /boot/grub/grub-btrfs.cfg | grep -o '[0-9]\+' | sort -u); do
            test -d /.snapshots/$offered/snapshot
        done
        never grep -q 'When LumenStep was installed' /boot/grub/grub-btrfs.cfg
        echo "$number"
        ls /.snapshots | grep -E '^[1-9][0-9]*$' | sort -n | paste -sd,
        /usr/lib/lumenstep/restore/restore list
        runuser -u {login} -- /usr/lib/lumenstep/restore/restore list""")
    number, there, as_root, as_owner = held.splitlines()
    there = [int(kept) for kept in there.split(',')]
    for asked in (as_root, as_owner):
        listed = json.loads(asked).get('copies')
        assert listed is not None, f'Restore could not list its copies: {held}'
        assert all(copy['number'] in there for copy in listed), f'Restore lists a copy that is gone: {held}'
        assert not any(copy['label'] == 'When LumenStep was installed' for copy in listed), held
    assert 'When this computer was set up' in [copy['label'] for copy in json.loads(as_root)['copies']], held
    return int(number), there


def checked(run, checks):
    """Hold the system to a list of checks, and say which one failed."""
    try:
        run.guest(checks)
    except vm.Failure:
        run.note(run.guest('set -x;' + checks.replace('set -e', ''), check=False))
        raise


def someone_else(run):
    """Set Up for Someone Else, from the USB drive to the owner's desktop."""
    machine = live_desktop(run, network='none')
    # The installing person had joined a network. It must not travel.
    run.guest(JOINED)
    assert run.page() == 'welcome', run.page()
    machine.key('ret')
    deadline = time.monotonic() + 60
    while run.page() in ('welcome', 'checking'):
        if time.monotonic() > deadline:
            raise vm.Failure('the installer never finished looking at the drives')
        time.sleep(0.4)
    run.wait_page('keyboard')
    # A German keyboard, tried in the field under the list: the Z key types a Y.
    machine.type('germ')
    time.sleep(0.6)
    machine.key('ret')
    time.sleep(0.6)
    machine.key('tab')
    machine.key('tab')
    machine.type('zy')
    run.shot('keyboard-german')
    run.go('internet.none')
    run.go('name')
    run.shot('name')
    # The other answer to the question: past the sign-in name's button and Back.
    machine.key('tab')
    machine.key('tab')
    machine.key('tab')
    time.sleep(0.4)
    run.shot('name-for-someone-else')
    # No password is asked. Germany keeps one time, so the zone is chosen already.
    run.go('place', 'spc')
    run.shot('place')
    run.go('drive')
    run.go('confirm')
    run.shot('confirm')
    run.untouched('before the confirmation was answered')
    time.sleep(1.2)
    machine.key('tab')
    time.sleep(0.4)
    machine.key('spc')
    wait_installed(run)
    machine.key('ret')
    machine.wait_off(120)
    run.stop()

    # The computer is handed over, and its owner turns it on.
    machine = run.start(disks=[(os.path.join(run.dir, 'drive.qcow2'), DRIVE)], network='none')
    machine.wait_agent(240)
    run.wait_for(f'pgrep -u {FIRST_START_ACCOUNT} -x LumenFirstStart >/dev/null', 180, 'the first start')
    run.wait_page('hello', 60, 'first-start')
    time.sleep(3)
    run.shot('first-start')
    checked(run, HANDED_OVER)
    shown = run.guest(f"""pgrep -x LumenGreeter >/dev/null && echo 'sign-in screen' || echo 'no sign-in screen'
        tr '\\0' '\\n' </proc/$(pgrep -u {FIRST_START_ACCOUNT} -x LumenFirstStart)/environ | grep '^XKB_DEFAULT_LAYOUT='""")
    assert shown.splitlines() == ['no sign-in screen', 'XKB_DEFAULT_LAYOUT=de'], shown
    run.note('before its owner answers anything: no account and no home, root locked, the marker as first start '
             'reads it, first start due, the computer named lumenstep-computer, /etc/hosts 644 root, no saved '
             'network, a German keyboard and the time zone of Berlin')
    # Every copy that exists now was saved before anyone had an account.
    saved, titles = copies(run, 'before first start finishes')
    assert 'installed' in saved and any('When LumenStep was installed' in title for title in titles), (saved, titles)

    owner_answers(run)

    # Signed in directly, never by way of the sign-in screen, and met by Welcome.
    run.wait_for(f'pgrep -u {LOGIN} -f desktop/shell.py >/dev/null', 180, 'the desktop after first start')
    time.sleep(8)
    assert run.guest('pgrep -x LumenGreeter >/dev/null && echo shown || echo never') == 'never'
    # The keyboard came along: the name was typed on it, and the owner's desktop has it.
    owned = rf"""set -e
        test "$({PEOPLE})" = {LOGIN}
        test "$(getent passwd {LOGIN} | cut -d: -f5)" = '{NAME}'
        tr '\0' '\n' </proc/$(pgrep -u {LOGIN} -f desktop/shell.py | head -1)/environ | grep -qx XKB_DEFAULT_LAYOUT=de
        test -z "$(ls -A {FIRST_START_STATE})"
        if {FIRST_START}/helper armed 2>/dev/null; then echo 'first start is still due'; exit 1; fi"""
    checked(run, owned)
    # Their password opened the Login keyring, though no sign-in screen took it.
    keyring_open(run, LOGIN)
    run.note(f'{NAME} made the account {LOGIN} on a German keyboard and is signed in with it, the Login keyring '
             'open, and first start is over')
    welcomed(run)
    run.shot('owner-desktop')
    # None of those copies is left, and the one saved as set up is the earliest there is.
    set_up, kept = owners_copies(run, LOGIN)
    saved, titles = copies(run, 'after first start')
    assert set_up == min(kept) and 'installed' not in saved, (set_up, kept, saved)
    assert any('When this computer was set up' in title for title in titles), titles
    assert not any('When LumenStep was installed' in title for title in titles), titles
    run.note('every copy saved before the owner had an account is gone from the drive, from Restore and from the '
             'startup menu, and "When this computer was set up" is the earliest copy')

    # Signing out, then a restart: the ordinary sign-in screen, and the owner's password.
    run.guest(f'loginctl terminate-user {LOGIN}')
    run.wait_for('pgrep -x LumenGreeter >/dev/null', 90, 'the sign-in screen after signing out')
    time.sleep(4)
    run.shot('signed-out')
    before = machine.boot()
    run.power('reboot')
    machine.wait_restart(before, 300)
    sign_in(run, 'restarted-sign-in')
    checked(run, owned)
    checked(run, INSTALLED.replace('maya-computer', 'lumenstep-computer').replace('America/Chicago', 'Europe/Berlin'))
    run.shot('owner-signed-in-again')
    run.note('after a restart: the ordinary sign-in screen, the owner signs in with their password on the same '
             'keyboard, and the system is as any installed one')


def owner_answers(run):
    """The first-start pages, by keyboard, as the owner: no network, the time
    zone the computer was set up with, a name and a password."""
    machine = run.machine
    app = 'first-start'
    run.go('internet.none', app=app)
    run.shot('first-start-no-internet')
    # The installer's time zone is offered, and Return keeps it.
    run.go('place.guess', app=app)
    run.shot('first-start-time-zone')
    run.go('name', app=app)
    machine.type(german(NAME))
    run.shot('first-start-name')
    run.go('password', app=app)
    machine.type(PASSWORD)
    machine.key('tab')
    machine.type(PASSWORD)
    run.shot('first-start-password')
    machine.key('ret')


SCENARIOS = {'live': live, 'install': install, 'virtual': virtual, 'restore': restore, 'protection': protection,
             'small': small, 'failure': failure, 'someone-else': someone_else}
BESIDE = {'beside-linux': beside_linux, 'beside-windows': beside_windows, 'beside-stops': beside_stops}
UPDATES = {'update': update, 'update-refused': update_refused, 'update-offline': update_offline}


def main(names):
    known = {**SCENARIOS, **BESIDE, **UPDATES, 'arm64-install': arm64_install}
    groups = {'beside': BESIDE, 'updates': UPDATES}
    names = [each for name in names for each in groups.get(name, [name])]
    unknown = [name for name in names if name not in known]
    if unknown:
        raise SystemExit(__doc__)
    failed = []
    for name in names or SCENARIOS:
        print(f'{name}:', flush=True)
        run = Scenario(name)
        try:
            known[name](run)
            print(f'{name}: passed ({run.count} screenshots in build/iso/test/{name}/shots)', flush=True)
        except (vm.Failure, AssertionError) as problem:
            failed.append(name)
            try:
                if run.machine:
                    run.shot('failed')
                    run.keep_logs()
            except vm.Failure:
                pass
            print(f'{name}: FAILED: {problem}', flush=True)
        finally:
            run.stop()
            with open(os.path.join(run.dir, 'notes.txt'), 'w') as notes:
                notes.write('\n'.join(run.notes) + '\n')
    if failed:
        raise SystemExit('Failed: ' + ', '.join(failed))


if __name__ == '__main__':
    main(sys.argv[1:])
