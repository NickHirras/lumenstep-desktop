# SPDX-License-Identifier: GPL-2.0-or-later
"""The ISO, installer and restore tests. Run through `./lumen iso-test [scenario...]`.

Every scenario starts a QEMU machine with UEFI and Secure Boot enforcing, and
does what a person would do: it presses keys and looks at the screen. Each
screen is kept as a screenshot under build/iso/test/<scenario>/shots.

    live       The USB drive starts a working desktop and changes no drive.
    install    Whole-drive install with no network, restart, sign in.
    restore    Break the installed system twice and restore it: from the
               desktop, and from the startup menu when the desktop won't start.
    small      A drive too small to install on stops the flow, untouched.
    failure    The drive fails in the middle of an installation.

Only virtual drives below build/ are attached. See iso/vm.py.
"""
import os
import re
import shutil
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import vm  # noqa: E402

ROOT = vm.ROOT
OUT = os.path.join(vm.BUILD, 'iso', 'test')
NAME, LOGIN, PASSWORD = 'Maya Okafor', 'maya', 'tide pool 42'
DRIVE = 'Samsung SSD 870 EVO'
# What every installed system must report, checked as root inside it.
INSTALLED = r'''
set -e
mokutil --sb-state | grep -qx 'SecureBoot enabled'
[ "$(findmnt -n -o FSTYPE,FSROOT /)" = 'btrfs /@rootfs' ]
[ "$(findmnt -n -o FSROOT /home)" = /@home ]
[ "$(findmnt -n -o FSROOT /.snapshots)" = /@snapshots ]
findmnt -n -o OPTIONS / | grep -q 'compress=zstd:1' && findmnt -n -o OPTIONS / | grep -q noatime
swapon --noheadings | grep -q .
! dpkg -l lumenstep-installer calamares live-boot 2>/dev/null | grep -q '^ii'
id -nG maya | tr ' ' '\n' | grep -qx sudo
[ "$(passwd -S root | cut -d' ' -f2)" = L ]
[ "$(hostname)" = maya-computer ]
[ "$(readlink /etc/localtime)" = /usr/share/zoneinfo/America/Chicago ]
/usr/lib/lumenstep/restore/restore ready
grep -q "Restore LumenStep" /boot/grub/grub.cfg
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

    def note(self, text):
        self.notes.append(text)
        print(f'  {text}', flush=True)

    def start(self, **options):
        self.machine = vm.Machine(self.dir, **options)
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
                   if name.startswith('lumenstep-') and name.endswith('-amd64.iso'))
    if not found:
        raise vm.Failure('no ISO in build/iso: run ./lumen iso first')
    return os.path.join(vm.BUILD, 'iso', found[-1])


def live_desktop(run, size='64G', network='isolated'):
    """Start the USB drive with one empty internal drive, and wait for the desktop."""
    disk = vm.create_disk(os.path.join(run.dir, 'drive.qcow2'), size)
    machine = run.start(iso=iso(), disks=[(disk, DRIVE)], network=network)
    machine.wait_agent(240)
    run.wait_for('pgrep -u live -x LumenInstaller >/dev/null', 180, 'the live desktop')
    run.wait_for('test -s /run/user/1000/lumenstep-installer.page', 60, 'the installer')
    time.sleep(4)
    return machine


def live(run):
    machine = live_desktop(run)
    run.shot('live-desktop')
    state = run.guest('''
        mokutil --sb-state; grep -ow boot=live /proc/cmdline
        echo "swap in use: $(swapon --noheadings | wc -l)"
        echo "failed units: $(systemctl --failed --no-legend | wc -l)"
        pgrep -u live -x labwc-native >/dev/null && echo compositor running
        pgrep -u live -f desktop/shell.py >/dev/null && echo shell running
        findmnt -n -o SOURCE,FSTYPE /run/live/medium''')
    for line in state.splitlines():
        run.note(line)
    assert 'SecureBoot enabled' in state and 'boot=live' in state, state
    assert 'swap in use: 0' in state and 'compositor running' in state and 'shell running' in state, state
    assert 'failed units: 0' in state, run.guest('systemctl --failed --no-legend')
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


def answer(run, shots=True, offline=True):
    """The installer's questions, by keyboard, from the welcome to the confirmation."""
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
    run.go('confirm')
    keep('confirm')


def install(run):
    machine = live_desktop(run, network='none')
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
    run.wait_page('done', 5)
    run.note(f'installed in {int(time.monotonic() - started)} seconds')
    run.shot('done')
    assert sum(machine.writes()) > 1000, 'the drive was hardly written to'
    # Restart Now. The USB drive is taken out while the computer is off.
    machine.events.clear()
    machine.key('ret')
    machine.wait_event('RESET', 120)
    run.stop()
    first_start(run, os.path.join(run.dir, 'drive.qcow2'))
    # Kept for the scenarios that start from an installed system.
    run.guest('systemctl poweroff', check=False)
    deadline = time.monotonic() + 90
    while run.machine.process.poll() is None and time.monotonic() < deadline:
        time.sleep(0.5)
    run.stop()
    for name, kept in (('drive.qcow2', 'installed.qcow2'), ('firmware.fd', 'installed.fd')):
        shutil.copyfile(os.path.join(run.dir, name), os.path.join(OUT, kept))
    run.note('kept the installed drive as build/iso/test/installed.qcow2')


def sign_in(run, shot=None):
    """Wait for the sign-in screen, give the password, and wait for the desktop."""
    machine = run.machine
    machine.wait_agent(240)
    run.wait_for('pgrep -x LumenGreeter >/dev/null', 180, 'the sign-in screen')
    time.sleep(5)
    if shot:
        run.shot(shot)
    # The one account is already chosen: Return, then the password.
    machine.key('ret')
    time.sleep(3)
    machine.type(PASSWORD)
    if shot:
        run.shot(shot + '-password')
    machine.key('ret')
    run.wait_for(f'pgrep -u {LOGIN} -f desktop/shell.py >/dev/null', 120, 'the desktop after signing in')
    time.sleep(8)


def first_start(run, disk):
    """The installed drive on its own: it starts, and its owner signs in."""
    machine = run.start(disks=[(disk, DRIVE)], network='none')
    sign_in(run, 'sign-in')
    run.shot('installed-desktop')
    try:
        run.guest(INSTALLED)
    except vm.Failure:
        run.note(run.guest('set -x;' + INSTALLED.replace('set -e', ''), check=False))
        raise
    facts = run.guest('''
        mokutil --sb-state
        echo "started by: $(efibootmgr | sed -n 's/^BootCurrent: //p') $(efibootmgr | grep -c shimx64) shim entries"
        lsblk -no NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT /dev/sda | sed 's/[^[:print:]]//g'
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


def restart_to_menu(run, restart=None):
    """Restart, and stop the startup menu's countdown before it chooses."""
    machine = run.machine
    before = machine.boot()
    machine.events.clear()
    if restart:
        restart()
    else:
        run.guest('systemctl reboot', check=False)
    machine.wait_event('RESET', 120)
    path = os.path.join(run.dir, 'shots', 'menu-wait.png')
    machine.wait_text('Starting in', path, 60)
    os.unlink(path)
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


SCENARIOS = {'live': live, 'install': install, 'restore': restore, 'small': small, 'failure': failure}


def main(names):
    unknown = [name for name in names if name not in SCENARIOS]
    if unknown:
        raise SystemExit(__doc__)
    failed = []
    for name in names or SCENARIOS:
        print(f'{name}:', flush=True)
        run = Scenario(name)
        try:
            SCENARIOS[name](run)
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
