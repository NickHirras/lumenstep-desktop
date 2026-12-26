#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Store's password prompts on an installed system, in a virtual machine.

    /usr/bin/python3 -B store/vm-test.py

Starts a copy of the drive that `./lumen iso-test install` left in
build/iso/test/installed.qcow2, signs its owner in and uses Store the way a
person would: keys go in through the emulated keyboard and each screen is kept
under build/iso/test/store/shots. This is the one place where the session is
really "at the computer" and the session's own password dialog answers, so it
checks what store/auth-test can only imitate:

    - with no package lists, Store downloads the catalog and asks nobody;
    - the first install asks for the administrator's password once, and the
      next one in the same Store does not;
    - a new Store asks again, and closing the dialog installs nothing;
    - an account that sudo lets act as root without a password is not asked;
    - an account that is not an administrator is asked for one who is;
    - Update All asks once for every update there is, and not at all within
      the five minutes or for passwordless sudo; when one update cannot be
      installed, the others are; and a restart that is wanted afterwards is
      offered by the desktop's own notice.

The packages come from archives made and signed inside the machine
(store/sample-updates makes the one with updates in it). Nothing leaves it: it
has no network.

To try a Store built from this checkout on a drive installed from an earlier
ISO, set LUMEN_STORE_BUILD to the directory `store/run build` filled
(build/store). Its program, helper and policy then replace the installed ones
inside the machine before anyone signs in.
"""
import importlib.util
import os
import shutil
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'iso'))
import vm  # noqa: E402

spec = importlib.util.spec_from_file_location('iso_test', os.path.join(ROOT, 'iso', 'test.py'))
iso = importlib.util.module_from_spec(spec)
spec.loader.exec_module(iso)

ADMIN, ADMIN_PASSWORD = 'ada', 'harbor light 7'
# store/sample-updates: apps and what works behind them. An update of studio
# would remove plugin, and the updates of darkroom bring codec.
UPDATES = '/srv/store-updates'
SAMPLE = 'atlas engine darkroom ledger fonts data fragile core plugin studio'.split()
UPDATED = 'atlas engine darkroom ledger fonts data fragile core codec'.split()
HELPER = '/usr/libexec/lumen-store-helper'
POLICY = '/usr/share/polkit-1/actions/org.lumenstep.store.policy'

# An archive from nothing but what the installed system has: dpkg-deb,
# sha256sum and gpg. It replaces the system's sources in this machine only.
ARCHIVE = r'''
set -e
work=/srv/store-test
rm -rf $work
mkdir -p $work/repo/pool $work/repo/dists/trixie/main/binary-amd64 $work/gnupg /etc/apt/keyrings
chmod 700 $work/gnupg
cd $work
for name in one two three four five; do
    mkdir -p pkg/DEBIAN pkg/usr/share/doc/lumen-sample-$name
    printf 'Package: lumen-sample-%s\nVersion: 1.0\nSection: utils\nPriority: optional\nArchitecture: all\nMaintainer: Store QA <qa@lumenstep.invalid>\nDescription: Sample notebook %s\n A documentation-only package for testing Store.\n' \
        $name $name >pkg/DEBIAN/control
    echo sample >pkg/usr/share/doc/lumen-sample-$name/README
    deb=pool/lumen-sample-${name}_1.0_all.deb
    dpkg-deb --build --root-owner-group pkg repo/$deb >/dev/null
    rm -rf pkg
    { dpkg-deb -f repo/$deb; echo "Filename: $deb"; echo "Size: $(stat -c %s repo/$deb)"
      echo "SHA256: $(sha256sum repo/$deb | cut -d' ' -f1)"; echo; } >>repo/dists/trixie/main/binary-amd64/Packages
done
cd repo/dists/trixie
{ echo 'Origin: StoreTest'; echo 'Suite: trixie'; echo 'Codename: trixie'; echo 'Architectures: amd64 all'
  echo 'Components: main'; echo "Date: $(date -Ru)"; echo 'SHA256:'
  printf ' %s %s main/binary-amd64/Packages\n' "$(sha256sum main/binary-amd64/Packages | cut -d' ' -f1)" \
      "$(stat -c %s main/binary-amd64/Packages)"; } >Release
export GNUPGHOME=$work/gnupg
gpg --batch --passphrase '' --quick-generate-key 'Store Test <qa@lumenstep.invalid>' default default never 2>/dev/null
gpg --batch --yes --digest-algo SHA256 --clearsign -o InRelease Release
gpg --batch --export 'Store Test' >/etc/apt/keyrings/store-test.gpg
chmod 644 /etc/apt/keyrings/store-test.gpg
chmod -R a+rX $work/repo
mkdir -p /root/sources-aside
mv /etc/apt/sources.list /etc/apt/sources.list.d/* /root/sources-aside/ 2>/dev/null || true
printf 'Types: deb\nURIs: file:/srv/store-test/repo\nSuites: trixie\nComponents: main\nSigned-By: /etc/apt/keyrings/store-test.gpg\n' \
    >/etc/apt/sources.list.d/store-test.sources
# Debian's daily job would otherwise race Store for the lists on a first start.
systemctl stop apt-daily.timer apt-daily-upgrade.timer apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
'''


def sideload(run):
    built = os.environ.get('LUMEN_STORE_BUILD')
    if not built:
        run.note('Store as installed: ' + run.guest("dpkg-query -W -f='${Version}' lumenstep-store"))
        return
    share = os.path.join(run.machine.share, 'store')
    os.makedirs(share, exist_ok=True)
    shutil.copy(os.path.join(built, 'LumenStore.app', 'LumenStore'), share)
    shutil.copy(os.path.join(built, 'lumen-store-helper'), share)
    shutil.copy(os.path.join(ROOT, 'store', 'org.lumenstep.store.policy'), share)
    run.guest(f'''set -e
        app=$(dpkg -L lumenstep-store | grep '/LumenStore.app/LumenStore$')
        install -m 755 /run/lumentest/store/LumenStore "$app"
        install -m 755 /run/lumentest/store/lumen-store-helper {HELPER}
        install -m 644 /run/lumentest/store/org.lumenstep.store.policy {POLICY}
        ldd "$app" | grep -q 'not found' && exit 1
        {HELPER} check-policy''')
    run.note('Store, its helper and its policy replaced by this checkout\'s build, over lumenstep-store '
             + run.guest("dpkg-query -W -f='${Version}' lumenstep-store"))


def sample_updates(run):
    """A second archive, with nothing installed from it yet."""
    shutil.copy(os.path.join(ROOT, 'store', 'sample-updates'), run.machine.share)
    run.guest(f'''set -e
        LUMEN_SAMPLE_UPDATES_ANYWHERE=1 bash /run/lumentest/sample-updates build {UPDATES}
        install -m 644 {UPDATES}/key.gpg /etc/apt/keyrings/store-updates.gpg
        printf 'Types: deb\\nURIs: file:{UPDATES}/repo\\nSuites: trixie\\nComponents: main\\nSigned-By: /etc/apt/keyrings/store-updates.gpg\\n' \\
            >/etc/apt/sources.list.d/store-updates.sources''', seconds=180)


def store(run):
    machine = run.machine
    login = iso.LOGIN
    uid = run.guest(f'id -u {login}')
    ended = [0]

    def publish(version, *extra):
        """Updates appear in the archive, and the lists are read as the daily check would."""
        run.guest(f'LUMEN_SAMPLE_UPDATES_ANYWHERE=1 bash /run/lumentest/sample-updates publish {UPDATES} {version} '
                  f'{" ".join(extra)} && apt-get -qq update', seconds=180)

    def at(version, names):
        packages = ' '.join(f'lumen-sample-{name}' for name in names)
        found = run.guest(f"dpkg-query -W -f='${{db:Status-Abbrev}}${{Version}}\\n' {packages} | sort -u", check=False)
        return found.strip() == f'ii {version}'

    def update_all(shot):
        machine.key('ctrl', 'shift', 'u')
        time.sleep(7)
        run.shot(shot)

    def wait_update_all(status, route, seconds=240):
        """The run has ended, and Store has looked at the computer again."""
        ended[0] += 1
        said = "journalctl -b -t lumen-store-helper --no-pager | grep 'packages upgrade-all ended with status'"
        run.wait_for(f'test "$({said} | wc -l)" -ge {ended[0]}', seconds, 'Update All to end')
        last = run.guest(f'{said} | tail -1')
        assert last.endswith(f'uid {uid} through {route}: packages upgrade-all ended with status {status}'), last
        time.sleep(8)

    def prompts():
        """How many times anybody has typed a password for polkit since start."""
        return int(run.guest("journalctl -b -t polkitd --no-pager | grep -c 'successfully authenticated' || true"))

    def installed(name):
        return run.machine.guest(f"dpkg-query -W -f='${{Status}}' lumen-sample-{name} 2>/dev/null | "
                                 "grep -q 'install ok installed'", check=False)[0] == 0

    def open_store(shot=None):
        run.guest(f'pkill -u {login} -x LumenStore; true')
        run.wait_for(f'! pgrep -u {login} -x LumenStore >/dev/null', 20, 'Store to close')
        # Opened the way a person opens it, so the session vouches for who is asking.
        machine.key('meta_l')
        time.sleep(2.5)
        machine.type('Store')
        time.sleep(1.5)
        machine.key('ret')
        run.wait_for(f'pgrep -u {login} -x LumenStore >/dev/null', 40, 'Store to open')
        time.sleep(6)
        if shot:
            run.shot(shot)

    def review(name, shot):
        machine.key('ctrl', 'f')
        time.sleep(0.6)
        machine.type(f'lumen-sample-{name}')
        time.sleep(2)
        machine.key('ret')
        time.sleep(2.5)
        machine.key('tab')
        machine.key('spc')
        time.sleep(4)
        run.shot(shot)

    def confirm():
        machine.key('tab')
        machine.key('spc')

    def wait_prompt(shot):
        run.wait_for('pgrep -f polkit-agent-helper >/dev/null', 30, 'the password prompt')
        time.sleep(2.5)
        run.shot(shot)

    def wait_installed(name, seconds=90):
        deadline = time.monotonic() + seconds
        while not installed(name):
            if time.monotonic() > deadline:
                run.shot('unexpected')
                raise vm.Failure(f'lumen-sample-{name} was not installed within {seconds} seconds')
            time.sleep(1)
        time.sleep(4)   # Store rereads the catalog.

    # 1. A first start. No lists, and nobody is asked for them.
    lists = run.guest("ls /var/lib/apt/lists | grep -c _Packages || true")
    run.note(f'package lists on the installed drive before Store opened: {lists}')
    run.guest('rm -rf /var/lib/apt/lists/*; rm -rf /var/lib/apt/periodic')
    open_store()
    pid = run.guest(f'pgrep -u {login} -x LumenStore | head -1')
    run.guest(f'pkcheck --action-id org.lumenstep.store.refresh-catalog --process {pid}')
    assert machine.guest(f'pkcheck --action-id org.lumenstep.store.manage-packages --process {pid}',
                         check=False)[0] != 0, 'package changes were allowed unasked'
    run.wait_for("ls /var/lib/apt/lists | grep -q _Packages", 90, 'Store to download the lists')
    run.wait_for(f"journalctl -b -t lumen-store-helper --no-pager | "
                 f"grep -q 'uid {uid} through polkit: catalog refresh ended with status 0'", 30, 'the refresh to end')
    assert prompts() == 0, 'the catalog asked for a password'
    time.sleep(5)
    run.shot('catalog-on-day-one')
    run.note('with no lists, Store downloaded the catalog by itself and asked nobody')

    # 2. An administrator with a password: asked once for two installs in a row.
    review('one', 'review-password')
    confirm()
    wait_prompt('prompt-administrator')
    machine.type(iso.PASSWORD)
    machine.key('ret')
    wait_installed('one')
    assert prompts() == 1
    run.shot('installed-one')
    review('two', 'review-second')
    confirm()
    wait_installed('two')
    assert prompts() == 1, 'the second install in a row asked again'
    run.shot('installed-two-unasked')
    run.note('administrator: one password for two installs in a row')

    # 3. A new Store asks again. Closing the dialog installs nothing.
    open_store()
    review('three', 'review-new-store')
    confirm()
    wait_prompt('prompt-new-store')
    machine.key('esc')
    time.sleep(4)
    run.shot('prompt-dismissed')
    assert not installed('three'), 'a dismissed prompt installed something'
    assert prompts() == 1
    open_store()
    review('three', 'review-after-dismissal')
    confirm()
    wait_prompt('prompt-again')
    machine.type(iso.PASSWORD)
    machine.key('ret')
    wait_installed('three')
    assert prompts() == 2
    run.note('a new Store asked again; a dismissed prompt installed nothing')

    # 4. Update All: every update there is under one review and one password.
    # One of them wants a restart afterwards, which the desktop offers itself.
    run.guest('apt-get -qq -y install ' + ' '.join(f'lumen-sample-{name}' for name in SAMPLE)
              + ' >/dev/null && apt-mark auto lumen-sample-engine >/dev/null && touch /etc/lumen-sample-restart',
              seconds=180)
    publish('2.0', 'kernel')
    notice = machine.guest('dpkg -L lumenstep-shell | grep -q /update_notice.py', check=False)[0] == 0
    open_store()
    machine.key('ctrl', '0')
    time.sleep(3)
    run.shot('updates-with-update-all')
    update_all('update-all-review')
    confirm()
    wait_prompt('prompt-update-all')
    machine.type(iso.PASSWORD)
    machine.key('ret')
    wait_update_all(0, 'polkit')
    assert prompts() == 3, 'Update All did not ask exactly once'
    assert at('2.0', UPDATED), 'not every update was installed'
    assert at('1.0', ['studio', 'plugin']), 'Update All touched an update that removes software'
    run.guest('test -e /run/reboot-required && apt-mark showauto | grep -qx lumen-sample-engine')
    run.shot('update-all-done')
    if notice:
        run.wait_for(f'grep -q . /home/{login}/.local/state/lumenstep/update-notice.json', 20,
                     'the desktop to say a restart is wanted')
        run.note('Update All left a restart wanted, and the desktop said so with its own notice')
    else:
        run.note('NOT TESTED: this drive is from before the restart notice (93f8fc2), so only '
                 '/run/reboot-required was checked after Update All')
    # An update that cannot be installed: the others are, Store says which was
    # not, and the same Store is not asked again within the five minutes.
    run.guest('rm -f /etc/lumen-sample-restart; touch /etc/lumen-sample-fail')
    publish('3.0')
    machine.key('ctrl', 'r')
    time.sleep(8)
    update_all('update-all-review-second')
    confirm()
    wait_update_all(100, 'polkit')
    assert prompts() == 3, 'a second Update All within five minutes asked again'
    assert at('3.0', [name for name in UPDATED if name != 'fragile']), 'the updates that could be installed were not'
    assert not installed('fragile'), 'the update that failed counts as installed'
    run.shot('update-all-partly-failed')
    run.note('administrator: one password for Update All, none for the next one; '
             'a failed update was named and the rest were installed')
    run.guest('rm -f /etc/lumen-sample-fail; dpkg --configure -a >/dev/null', seconds=180)

    # 5. sudo already lets this account act as root without a password.
    run.guest(f'''set -e
        echo '{login} ALL=(ALL) NOPASSWD: ALL' >/etc/sudoers.d/store-test
        chmod 440 /etc/sudoers.d/store-test
        visudo -cf /etc/sudoers.d/store-test >/dev/null''')
    publish('4.0')
    open_store()
    review('four', 'review-no-password')
    confirm()
    wait_installed('four')
    assert prompts() == 3, 'an account with passwordless sudo was asked'
    run.guest(f"journalctl -b -t lumen-store-helper --no-pager | "
              f"grep -q 'uid {uid} through sudo: packages install-pkg lumen-sample-four ended with status 0'")
    run.shot('installed-four-no-password')
    update_all('update-all-review-no-password')
    confirm()
    wait_update_all(0, 'sudo')
    assert prompts() == 3, 'Update All asked an account with passwordless sudo'
    assert at('4.0', UPDATED)
    run.shot('update-all-done-no-password')
    run.note('passwordless sudo: reviewed, installed, never asked, for one package and for Update All')

    # 6. Not an administrator any more. The dialog asks for one who is.
    # The session keeps the group it signed in with, so Store still puts its
    # question to sudo here. store/auth-test covers an account that never had it.
    run.guest(f'''set -e
        rm -f /etc/sudoers.d/store-test
        useradd -m -G sudo -c 'Ada Example' {ADMIN}
        echo '{ADMIN}:{ADMIN_PASSWORD}' | chpasswd
        gpasswd -d {login} sudo >/dev/null''')
    open_store()
    review('five', 'review-standard-account')
    confirm()
    wait_prompt('prompt-standard-account')
    machine.type(ADMIN_PASSWORD)
    machine.key('ret')
    wait_installed('five')
    assert prompts() == 4
    run.guest(f"journalctl -b -t polkitd --no-pager | grep 'successfully authenticated' | tail -1 | "
              f"grep -q 'unix-user:{ADMIN}'")
    run.shot('installed-five-by-an-administrator')
    run.note('standard account: the dialog asked for the administrator, whose password installed it')
    # A new Store, so nothing is kept: Update All asks for the administrator, once.
    publish('5.0')
    open_store()
    update_all('update-all-review-standard-account')
    confirm()
    wait_prompt('prompt-update-all-standard-account')
    machine.type(ADMIN_PASSWORD)
    machine.key('ret')
    wait_update_all(0, 'polkit')
    assert prompts() == 5, 'Update All did not ask a standard account exactly once'
    assert at('5.0', UPDATED)
    run.guest(f"journalctl -b -t polkitd --no-pager | grep 'successfully authenticated' | tail -1 | "
              f"grep -q 'unix-user:{ADMIN}'")
    run.shot('update-all-done-by-an-administrator')
    run.note('standard account: Update All asked for the administrator once')

    record = run.guest("journalctl -b -t lumen-store-helper -t polkitd -t sudo --no-pager -o short-monotonic | "
                       "grep -E 'lumen-store-helper|successfully authenticated|COMMAND=' | cut -c1-260", check=False)
    with open(os.path.join(run.dir, 'authorization.log'), 'w') as kept:
        kept.write(record + '\n')


def main():
    base = os.path.join(iso.OUT, 'installed.qcow2')
    if not os.path.exists(base):
        raise SystemExit('No installed drive. Run `./lumen iso-test install` first, or copy one into build/iso/test.')
    print('store:', flush=True)
    run = iso.Scenario('store')
    try:
        disk = vm.overlay(base, os.path.join(run.dir, 'drive.qcow2'))
        shutil.copyfile(os.path.join(iso.OUT, 'installed.fd'), os.path.join(run.dir, 'firmware.fd'))
        run.start(disks=[(disk, iso.DRIVE)], network='none')
        run.machine.wait_agent(240)
        sideload(run)
        run.guest(ARCHIVE, seconds=180)
        sample_updates(run)
        run.guest("pkaction --verbose --action-id org.lumenstep.store.manage-packages | "
                  "grep -Eq 'implicit active: +auth_admin_keep'")
        iso.sign_in(run)
        store(run)
        print(f'store: passed ({run.count} screenshots in build/iso/test/store/shots)', flush=True)
    except (vm.Failure, AssertionError) as problem:
        try:
            if run.machine:
                run.shot('failed')
                run.keep_logs()
        except vm.Failure:
            pass
        print(f'store: FAILED: {problem}', flush=True)
        raise SystemExit(1)
    finally:
        run.stop()
        with open(os.path.join(run.dir, 'notes.txt'), 'w') as notes:
            notes.write('\n'.join(run.notes) + '\n')


if __name__ == '__main__':
    main()
