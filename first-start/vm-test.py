#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""First start on an installed system, in a virtual machine.

    /usr/bin/python3 first-start/vm-test.py          a new owner, start to finish
    /usr/bin/python3 first-start/vm-test.py kill     turned off from the flow, then switched off during Finish, twice

Needs an installed system on a virtual drive, build/iso/test/installed.qcow2
with installed.fd beside it, which `./lumen iso-test install` leaves there,
and the packages built from this checkout in build/packages. Screens are kept
under build/iso/test/first-start*/shots.

The drive is used through a throwaway copy. The built packages are installed
into it, its account is removed and the marker is written, which is what the
installer does when someone chooses Set Up for Someone Else. From there on
everything is the real thing: systemd, greetd, the sign-in rules, the account
tools, the keyring and the desktop. The pages (first-start/app) are driven by
keyboard alone.

Only image files below build/ are attached to a machine. See iso/vm.py.
"""
import glob
import importlib.util
import json
import os
import shutil
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'iso'))
import vm  # noqa: E402

# iso/test.py, under a name that is not the standard library's.
spec = importlib.util.spec_from_file_location('iso_scenarios', os.path.join(ROOT, 'iso', 'test.py'))
scenarios = importlib.util.module_from_spec(spec)
spec.loader.exec_module(scenarios)

WHO = '_lumenstep-first-start'
HERE = '/usr/lib/lumenstep/first-start'
STATE = '/var/lib/lumenstep-first-start'
PASSWORD = scenarios.PASSWORD
ZONE = 'America/Chicago'
ASK = f'runuser -u {WHO} -- {HERE}/ask'
APP = 'first-start'             # Whose page scenarios.Scenario reads.
TOWN = 'Chicago'                # Typed into the time zone search, for ZONE.
NETWORK, NETWORK_PASSWORD = 'Lumen Studio', 'harbor light 7'
PEOPLE = "awk -F: '$3 >= 1000 && $3 < 65534 {print $1}' /etc/passwd | paste -sd,"


def prepare(run, keep_home):
    """An installed system as the installer leaves it for someone else."""
    base = os.path.join(scenarios.OUT, 'installed.qcow2')
    packages = sorted(glob.glob(os.path.join(vm.BUILD, 'packages', 'lumenstep-*.deb')))
    if not os.path.exists(base) or not any('lumenstep-first-start_' in deb for deb in packages):
        raise vm.Failure('needs build/iso/test/installed.qcow2 and the built packages: see the top of this file')
    disk = vm.overlay(base, os.path.join(run.dir, 'drive.qcow2'))
    shutil.copyfile(os.path.join(scenarios.OUT, 'installed.fd'), os.path.join(run.dir, 'firmware.fd'))
    machine = run.start(disks=[(disk, scenarios.DRIVE)], network='none')
    machine.wait_agent(240)
    run.wait_for('pgrep -x LumenGreeter >/dev/null', 180, 'the sign-in screen')

    # The packages built here, in place of the ones the drive was installed
    # with. The startup theme and the archive's own package stay as they are.
    debs = os.path.join(machine.share, 'debs')
    os.makedirs(debs, exist_ok=True)
    for deb in packages:
        shutil.copy(deb, debs)
    before = run.guest(f'id -nG {scenarios.LOGIN} | tr " " "\\n" | grep -vx {scenarios.LOGIN} | sort | paste -sd,; '
                       'hostname; readlink /etc/localtime')
    groups, computer, zone = before.splitlines()
    run.guest(r'''cd /run/lumentest/debs
        chosen=
        for deb in lumenstep-*.deb; do
            name=${deb%%_*}
            case $name in lumenstep-boot|lumenstep-archive|lumenstep-installer) continue ;; esac
            if [ "$name" = lumenstep-first-start ] ||
                    [ "$(dpkg-query -W -f='${Status}' "$name" 2>/dev/null)" = 'install ok installed' ]; then
                chosen="$chosen $deb"
            fi
        done
        # The drive is older than these packages and the machine is offline, so
        # one that has gained a dependency since stays unconfigured. That is
        # only a failure for the packages first start runs through.
        DEBIAN_FRONTEND=noninteractive dpkg -i $chosen >/run/first-start-install.log 2>&1 || true
        for name in first-start greeter session shell compositor runtime theme restore welcome; do
            [ "$(dpkg-query -W -f='${Status}' lumenstep-$name 2>/dev/null)" = 'install ok installed' ] ||
                { echo "lumenstep-$name was not installed"; tail -30 /run/first-start-install.log; exit 1; }
        done''', seconds=900)
    behind = run.guest("dpkg-query -W -f='${Package} ${Status}\\n' 'lumenstep-*' | "
                       "awk '$NF != \"installed\" {print $1}' | paste -sd,")
    if behind:
        run.note(f'left unconfigured on this older drive, offline, and not part of first start: {behind}')

    # With an account and no marker, the package changed nothing that shows.
    run.guest('systemctl restart greetd')
    run.wait_for('pgrep -x LumenGreeter >/dev/null', 90, 'the sign-in screen with the package installed')
    facts = run.guest(f'''{HERE}/helper armed && echo due || echo "not due"
        systemctl is-active lumenstep-first-start.socket || true
        systemctl show greetd.service -p ExecStart | grep -o 'path=[^ ]*'
        tr '\\0' ' ' </proc/$(pgrep -xo greetd)/cmdline; echo
        {ASK} status''', check=False)
    assert facts.splitlines()[:2] == ['not due', 'inactive'], facts
    assert f'path={HERE}/greetd' in facts and '-c /usr/lib/lumenstep/greeter/greetd.toml' in facts, facts
    assert '"code": "unavailable"' in facts, facts
    time.sleep(4)
    run.shot('installed-sign-in-screen')
    run.note(f'with an account and no marker: the sign-in screen, nothing listening ({computer}, {zone})')

    # Set up for someone else: no account, and the installer's marker.
    run.guest(f'''set -e
        loginctl terminate-user {scenarios.LOGIN} 2>/dev/null || true
        echo 'for the next owner' >/home/{scenarios.LOGIN}/kept.txt
        chown {scenarios.LOGIN}: /home/{scenarios.LOGIN}/kept.txt
        stat -c '%u:%g %a' /home/{scenarios.LOGIN} >/run/first-start-home
        userdel {'' if keep_home else '--remove'} {scenarios.LOGIN} 2>/dev/null
        rm -rf /var/lib/AccountsService/users/{scenarios.LOGIN} /var/lib/AccountsService/icons/{scenarios.LOGIN}
        test -z "$({PEOPLE})"
        ln -sfn /usr/share/zoneinfo/Etc/UTC /etc/localtime && echo Etc/UTC >/etc/timezone
        # Nothing saved so far may hold an account either. The copies of this
        # drive's earlier life go, one is saved before the marker is written,
        # and the installer's own after it.
        for number in $(ls /.snapshots | grep -E '^[1-9][0-9]*$'); do
            snapper --no-dbus -c root delete "$number"
        done
        snapper --no-dbus -c root create --description boot --cleanup-algorithm number
        printf 'lumenstep-first-start 1\\n' >{STATE}/pending && chmod 644 {STATE}/pending
        test "$(stat -c '%U:%G %a' {STATE})" = 'root:root 755'
        /usr/lib/lumenstep/restore/setup --first
        test "$(ls /.snapshots | grep -cE '^[1-9][0-9]*$')" = 2
        # snapper's service has seen none of this. It starts afresh when next asked.
        systemctl stop snapperd.service 2>/dev/null || true
        # The installer leaves a drive that was unmounted: all of this is on it.
        sync
        systemctl restart greetd''')
    return machine, groups, computer


def flow_is_up(run, shot):
    """The first-start session has taken the sign-in screen's place."""
    run.wait_for(f'pgrep -u {WHO} -x LumenFirstStart >/dev/null', 120, 'the first-start flow')
    run.wait_page('hello', 60, APP)
    time.sleep(3)
    run.shot(shot)
    facts = run.guest(f'''tr '\\0' ' ' </proc/$(pgrep -xo greetd)/cmdline; echo
        pgrep -x LumenGreeter >/dev/null && echo "sign-in screen" || echo "no sign-in screen"
        systemctl is-active lumenstep-first-start.socket
        stat -c '%U:%G %a' /run/lumenstep-first-start/helper.sock
        loginctl show-user {WHO} -p Sessions --value | xargs -n1 loginctl show-session -p Class --value
        {ASK} status''')
    assert f'-c {HERE}/greetd.toml' in facts and 'no sign-in screen' in facts, facts
    assert f'root:{WHO} 660' in facts and 'greeter' in facts.splitlines(), facts
    assert '{"event": "status", "armed": true}' in facts, facts


def to_time_zone(run):
    """From the first page past the network: there is none to join, and the page says so."""
    run.go('internet.none', app=APP)
    run.go('place', app=APP)


def to_password(run, name, login=None):
    """The time zone by a town near it, then the name. The installer's zone was
    cleared in prepare, so the page arrives as a search and not with an answer."""
    machine = run.machine
    machine.type(TOWN)
    time.sleep(1.5)
    machine.key('ret')          # The best match is chosen...
    time.sleep(1)
    run.go('name', app=APP)     # ...and Continue takes it.
    machine.type(name)
    if login:
        # A sign-in name of one's own: the action after the field shows it, filled in and selected.
        machine.key('tab')
        machine.key('spc')
        time.sleep(1)
        machine.key('ctrl', 'a')
        machine.type(login)
    run.go('password', app=APP)


def passwords(machine, first=PASSWORD, second=PASSWORD):
    machine.key('ctrl', 'a')
    machine.type(first)
    machine.key('tab')
    machine.key('ctrl', 'a')
    machine.type(second)


def over(run, login, name, groups, computer):
    """First start is over: one administrator, and nothing left that could make another."""
    facts = run.guest(f'''set -e
        never() {{ if "$@" >/dev/null 2>&1; then echo "should not hold: $*"; exit 1; fi; }}
        test "$({PEOPLE})" = {login}
        test "$(getent passwd {login} | cut -d: -f5,7)" = '{name}:/bin/bash'
        test "$(id -nG {login} | tr ' ' '\\n' | grep -vx {login} | sort | paste -sd,)" = '{groups}'
        test "$(passwd -S root | cut -d' ' -f2)" = L
        test "$(passwd -S {login} | cut -d' ' -f2)" = P
        test "$(hostname)" = '{computer}'
        test "$(readlink /etc/localtime)" = /usr/share/zoneinfo/{ZONE} && test "$(cat /etc/timezone)" = {ZONE}
        test -z "$(ls -A {STATE})"
        never {HERE}/helper armed
        never systemctl is-active -q lumenstep-first-start.socket
        never test -e /run/lumenstep-first-start/helper.sock
        journalctl -b --no-pager -o cat >/run/first-start-journal
        never grep -F '{PASSWORD}' /run/first-start-journal
        never grep -rlF '{PASSWORD}' /var/log /run/lumenstep-first-start /var/lib/lumenstep-first-start /tmp /etc
        rm /run/first-start-journal
        test -z "$(systemctl --failed --no-legend)"
        {ASK} status || true
        echo "copies: $(snapper --no-dbus -c root list --columns number,description | tail -n +3 | paste -sd';')"''')
    assert '"code": "unavailable"' in facts, facts
    run.note(f'{login} is the one account, an administrator in the installer\'s groups ({groups}); root is locked; '
             f'the computer is still {computer}; the time zone is {ZONE}; the helper answers nobody')
    return facts


def copy_holds(run, login):
    """The copy saved at Finish holds the account and neither the marker nor a
    journal. Every copy saved before the account is gone: from the drive, from
    Restore's list and from the startup menu."""
    _number, there = scenarios.owners_copies(run, login)
    run.note('the copy "When this computer was set up" holds the account and no marker, and is in the startup menu. '
             f'No copy from before the account is left on the drive, in Restore or in the startup menu ({len(there)} '
             'kept)')


def goes_back(run, login):
    """The copy saved at Finish is a place to go back to: the computer comes
    back with its owner and without first start."""
    number = run.guest(scenarios.SET_UP_COPY)
    report = run.guest(f'touch /etc/lumenstep-after-set-up; /usr/lib/lumenstep/restore/restore apply {number}', seconds=300)
    assert '"event": "done"' in report, report
    before = run.machine.boot()
    run.guest('systemctl reboot', check=False)
    run.machine.wait_restart(before, 300)
    scenarios.sign_in(run, 'gone-back-sign-in')
    facts = run.guest(f"""test ! -e /etc/lumenstep-after-set-up && echo 'went back'
        {PEOPLE}
        ls -A {STATE} | wc -l
        {HERE}/helper armed && echo due || echo 'not due'
        systemctl is-active lumenstep-first-start.socket || true
        tr '\\0' ' ' </proc/$(pgrep -xo greetd)/cmdline""", check=False).splitlines()
    assert facts[:5] == ['went back', login, '0', 'not due', 'inactive'], facts
    assert '-c /usr/lib/lumenstep/greeter/greetd.toml' in facts[5], facts
    run.note(f'going back to the copy "When this computer was set up" brings the computer back with {login}\'s '
             'account, the sign-in screen and no first start')


def signed_in(run, login, first_start=True):
    """The person is at their desktop, on the seat, with the keyring their
    password opens. first_start says the sign-in was first start's own."""
    run.wait_for(f'pgrep -u {login} -f desktop/shell.py >/dev/null', 180, 'the desktop after signing in')
    time.sleep(8)
    kind = run.guest(f'loginctl show-user {login} -p Sessions --value | xargs -n1 loginctl show-session -p Class -p Seat -p Type')
    assert 'Class=user' in kind and 'Seat=seat0' in kind and 'Type=wayland' in kind, kind
    # What the sign-in owes the keyring: the password reached PAM's keyring
    # module, which opened the Login keyring with it and wrote it down.
    opened = run.guest(f"""journalctl -b --no-pager -o cat -t greetd | grep -c 'gkr-pam: unlocked login keyring' || true
        test -s /home/{login}/.local/share/keyrings/login.keyring && echo written""").split()
    assert int(opened[0]) >= 1 and opened[-1] == 'written', f'signing in did not open the Login keyring: {opened}'
    # And what the session owes its programs: they find that keyring open and
    # keep a secret in it, in an account's very first session as in any other.
    scenarios.keyring_open(run, login)
    how = 'signed in directly' if first_start else 'signed in at the sign-in screen'
    run.note(f'{login} is {how} on the seat; the password opened the Login keyring, and programs keep a secret in it')


def wifi(run):
    """Join a network from its page before any account exists. Both radios are
    simulated by the guest's kernel, and the second is the network. Returns
    whether the page could be exercised. Without it the flow is on the page
    that says there is no connection, as on a computer with no Wi-Fi."""
    # The second radio is taken from NetworkManager and made an access point
    # by a wpa_supplicant of its own, so the first is the one radio there is
    # to join with. NetworkManager's own hotspot would count as a connection,
    # and the page is left out on a computer that is online.
    made = run.guest(rf'''no() {{ echo "$1"; modprobe -r mac80211_hwsim 2>/dev/null; exit 1; }}
        modprobe mac80211_hwsim radios=2 && udevadm settle && sleep 4
        radios=$(nmcli -t -f DEVICE,TYPE device | awk -F: '$2 == "wifi" {{print $1}}' | sort | xargs)
        set -- $radios
        [ $# = 2 ] || no "radios: $radios"
        command -v dnsmasq >/dev/null || no 'no dnsmasq to hand out addresses'
        nmcli device set "$2" managed no && sleep 2
        ip link set "$2" up && ip address add 192.168.88.1/24 dev "$2"
        umask 077
        printf '%s\n' 'network={{' ' ssid="{NETWORK}"' ' mode=2' ' frequency=2437' ' key_mgmt=WPA-PSK' \
            ' proto=RSN' ' pairwise=CCMP' ' psk="{NETWORK_PASSWORD}"' '}}' >/run/lumen-ap.conf
        wpa_supplicant -B -i "$2" -c /run/lumen-ap.conf -P /run/lumen-ap.pid >/dev/null 2>&1 ||
            no 'no access point could be made'
        dnsmasq --port=0 --interface="$2" --bind-interfaces --dhcp-range=192.168.88.10,192.168.88.50,1h \
            --pid-file=/run/lumen-ap-dnsmasq.pid || no 'no addresses could be handed out'
        sleep 4; echo "$1"''', seconds=120, check=False)
    radio = made.splitlines()[-1] if made else ''
    if not radio.startswith('wlan'):
        run.note(f'Wi-Fi was not exercised: the guest could not simulate a network ({made.strip()[:120]})')
        run.go('internet.none', app=APP)
        return False
    seen = ''
    for _ in range(6):
        seen = run.guest(f'{ASK} network scan', check=False)
        if NETWORK in seen:
            break
        time.sleep(3)
    assert NETWORK in seen, seen
    status = json.loads(run.guest(f'{ASK} network status'))
    assert status['wifi'] is True and status['online'] is False, status

    # Get Started looks again, finds Wi-Fi and lists what is in reach. The list
    # has the keyboard and nothing is chosen for anyone.
    machine = run.machine
    run.go('internet', seconds=60, app=APP)
    time.sleep(10)
    run.shot('first-start-wifi')
    machine.key('down')
    run.go('internet.password', app=APP)
    machine.type('not the one')
    machine.key('ret')
    # A wrong password is explained on the page, which stays, and nothing is
    # saved. NetworkManager takes about 25 seconds to give up on one.
    time.sleep(3)
    run.wait_for(f"! pgrep -u {WHO} -f 'first-start/ask network join' >/dev/null", 150,
                 'the wrong password to be refused')
    time.sleep(2)
    assert run.page(APP) == 'internet.password', run.page(APP)
    assert run.guest(f"nmcli -t -f GENERAL.CONNECTION device show {radio} | cut -d: -f2") != NETWORK
    run.shot('first-start-wifi-refused')
    machine.key('ctrl', 'a')
    machine.type(NETWORK_PASSWORD)
    run.go('place', seconds=120, app=APP)
    saved = run.guest(f'''nmcli -t -f GENERAL.CONNECTION device show {radio} | cut -d: -f2
        nmcli -t -f connection.permissions connection show '{NETWORK}'
        ls /etc/NetworkManager/system-connections/ | grep -c '{NETWORK}'
        ! journalctl -b --no-pager -o cat | grep -F '{NETWORK_PASSWORD}' && echo "not in the log"''')
    assert saved.splitlines() == [NETWORK, 'connection.permissions:', '1', 'not in the log'], saved
    run.note('before any account exists: the page listed a simulated network, explained a wrong password and '
             'joined with the right one, saved for every account, with the password in no log')
    return True


def first_start(run):
    machine, groups, computer = prepare(run, keep_home=False)
    flow_is_up(run, 'first-start')
    machine.key('esc')              # Escape leads nowhere from the first page.
    time.sleep(1)
    assert run.page(APP) == 'hello', run.page(APP)
    if not wifi(run):
        run.go('place', app=APP)
    run.shot('first-start-time-zone')
    to_password(run, 'Sam Example')

    # Bad answers are caught on the page. Nothing is asked of the system, and the flow stays.
    passwords(machine, 'short', 'short')
    machine.key('ret')
    time.sleep(2)
    passwords(machine, PASSWORD, 'tide pool 24')
    machine.key('ret')
    time.sleep(2)
    assert run.page(APP) == 'password', run.page(APP)
    assert run.guest(PEOPLE) == '' and run.guest(f'{HERE}/helper armed; echo $?') == '0'
    run.shot('first-start-refused')
    run.note('a password that is too short, and two that differ, were explained on the page, and nothing was made')
    # The field that differs has the keyboard.
    machine.key('ctrl', 'a')
    machine.type(PASSWORD)
    run.shot('first-start-answers')
    machine.key('ret')

    # Signed in directly, never by way of the sign-in screen.
    signed_in(run, 'sam')
    assert run.guest('journalctl -b --no-pager -o cat -u greetd | grep -c "greeter exited without" || true') == '0'
    over(run, 'sam', 'Sam Example', groups, computer)
    copy_holds(run, 'sam')
    # Welcome's own pages are its tests' to walk (welcome/session-test).
    run.wait_page('welcome', 60, 'welcome')
    run.shot('first-start-desktop')
    run.note('Welcome met the new owner at this first sign-in')

    # Signing out leads to the ordinary sign-in screen, in this same start.
    run.guest('loginctl terminate-user sam')
    run.wait_for('pgrep -x LumenGreeter >/dev/null', 90, 'the sign-in screen after signing out')
    shown = run.guest("tr '\\0' ' ' </proc/$(pgrep -xo greetd)/cmdline")
    assert '-c /usr/lib/lumenstep/greeter/greetd.toml' in shown, shown
    time.sleep(4)
    run.shot('signed-out')
    run.note('after signing out: the ordinary sign-in screen')

    # After a restart: the sign-in screen, and nothing that could make an account.
    before = machine.boot()
    run.guest('systemctl reboot', check=False)
    machine.wait_restart(before, 300)
    scenarios.LOGIN = 'sam'
    scenarios.sign_in(run, 'restarted-sign-in')
    signed_in(run, 'sam', first_start=False)
    facts = run.guest(f'''tr '\\0' ' ' </proc/$(pgrep -xo greetd)/cmdline; echo
        echo "socket $(systemctl show lumenstep-first-start.socket -p ActiveState --value)," \\
            "condition $(systemctl show lumenstep-first-start.socket -p ConditionResult --value)"
        test -e /run/lumenstep-first-start/helper.sock && echo listening || echo "nothing listening"
        printf '%s' '{{"name": "Eve", "login": "eve", "password": "{PASSWORD}", "timezone": "{ZONE}"}}' | {ASK} finish
        {PEOPLE}''', check=False)
    assert '-c /usr/lib/lumenstep/greeter/greetd.toml' in facts, facts
    assert 'socket inactive, condition no' in facts and 'nothing listening' in facts, facts
    assert '"code": "unavailable"' in facts and facts.splitlines()[-1] == 'sam', facts
    run.note('after a restart: the ordinary sign-in screen, the owner signs in with their password, and a request '
             'to make another account reaches nobody')
    goes_back(run, 'sam')


def switch_off_during(run, machine, step, name, login, flushed=False):
    """Finish stops after a step, and the machine is switched off at that moment.
    Whether what the account tools had just written reached the drive is then
    a matter of luck, as in a power cut, and either way is recovered from.
    flushed takes the luck out, for the case that must find the account whole."""
    # Once the helper has stopped, nothing more may reach it before the power
    # goes. The pages ask what became of a Finish that ended and, told nothing,
    # leave. The session then starts again, and its chooser would have the
    # helper tidy up at once, which is the other test's case
    # (first-start/test/checks.py). So neither starts while a journal stands.
    run.guest(f'''waits="ExecCondition=/bin/sh -c '! test -e {STATE}/journal'"
        mkdir -p /run/systemd/system/lumenstep-first-start@.service.d /run/systemd/system/greetd.service.d
        printf '%s\\n' '[Service]' 'Environment=LUMEN_FIRST_START_STOP_AFTER={step}' "$waits" \
            >/run/systemd/system/lumenstep-first-start@.service.d/test.conf
        printf '%s\\n' '[Service]' "$waits" >/run/systemd/system/greetd.service.d/zzz-test.conf
        systemctl daemon-reload''')
    to_time_zone(run)
    to_password(run, name, login)
    passwords(machine)
    machine.key('ret')
    run.wait_for(f'''grep -q '"step": "{step}"' {STATE}/journal''', 60, f'Finish to reach "{step}"')
    assert run.guest(f'test -e {STATE}/pending && echo stands') == 'stands'
    if flushed:
        run.guest('sync')
    run.stop()
    run.note(f'switched off during Finish, after "{step}"')
    machine = run.start(disks=run.disks, network='none')
    machine.wait_agent(300)
    return machine


def kill(run):
    machine, groups, computer = prepare(run, keep_home=True)
    login, name = scenarios.LOGIN, scenarios.NAME
    run.disks = machine.disks
    home = run.guest('cat /run/first-start-home')
    flow_is_up(run, 'first-start')

    # 0. Someone who is not ready turns the computer off from the flow: the
    # one other thing it offers. Nothing was made, and the flow is back at the next start.
    machine.key('tab')
    machine.key('spc')
    time.sleep(1)
    run.shot('first-start-shut-down-asked', settle=4)   # The second press counts for 12 seconds.
    assert machine.running(), 'one press of Shut Down turned the computer off'
    machine.key('spc')
    machine.wait_off(90)
    run.stop()
    run.note('Shut Down, pressed twice by keyboard, turned the computer off')
    machine = run.start(disks=run.disks, network='none')
    machine.wait_agent(300)
    flow_is_up(run, 'first-start-after-shut-down')

    # 1. Before the password is set. The account cannot be completed, so the
    # next start removes it and first start begins again.
    machine = switch_off_during(run, machine, 'account', name, login)
    flow_is_up(run, 'first-start-again')
    facts = run.guest(f'''echo "people: $({PEOPLE})"
        ls -A {STATE} | paste -sd,
        stat -c '%u:%g %a' /home/{login}; cat /home/{login}/kept.txt
        journalctl -b --no-pager -o cat | grep -c 'undoing an interrupted first start' || true''')
    assert facts.splitlines()[:4] == ['people: ', 'pending', home, 'for the next owner'], facts
    run.note(f'the next start left no account and no journal ({facts.splitlines()[-1]} undone at this start), '
             'the marker stands and first start began again')

    # 2. After the password is set. The account is whole, so the next start
    # completes it without the password, and the sign-in screen comes up.
    machine = switch_off_during(run, machine, 'password', name, login, flushed=True)
    scenarios.sign_in(run, 'completed-sign-in')
    signed_in(run, login, first_start=False)
    facts = over(run, login, name, groups, computer)
    assert 'set up' in facts, facts
    kept = run.guest(f'''stat -c '%u:%g %a' /home/{login}; cat /home/{login}/kept.txt; id -u {login}
        journalctl -b --no-pager -o cat | grep -c 'completing an interrupted first start' ''')
    assert kept.splitlines() == [home, 'for the next owner', home.split(':')[0], '1'], kept
    copy_holds(run, login)
    run.shot('completed-desktop')
    run.note('the next start completed the account from the journal: the time zone, the marker and the copy. '
             'The home folder that was already there was adopted with its files, under the number that owns it')


def main(names):
    known = {'first-start': first_start, 'first-start-kill': kill}
    names = ['first-start-kill' if name == 'kill' else name for name in names] or ['first-start']
    if any(name not in known for name in names):
        raise SystemExit(__doc__)
    failed = []
    for name in names:
        print(f'{name}:', flush=True)
        run = scenarios.Scenario(name)
        try:
            known[name](run)
            print(f'{name}: passed ({run.count} screenshots in build/iso/test/{name}/shots)', flush=True)
        except (vm.Failure, AssertionError) as problem:
            failed.append(name)
            try:
                if run.machine:
                    run.shot('failed')
                    run.keep_logs()
                    # The general log's last lines are mostly other things. These are first start's.
                    told = run.guest("journalctl -b --no-pager -o short-monotonic | grep -v rtkit-daemon | "
                                     "grep -i 'first-start\\|greetd\\|gkr-pam\\|snapper\\|restore\\|useradd\\|userdel' | "
                                     "tail -n 200", check=False)
                    with open(os.path.join(run.dir, 'first-start.log'), 'w') as kept:
                        kept.write(told + '\n')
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
