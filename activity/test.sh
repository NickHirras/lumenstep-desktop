#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Use the installed development image without rebuilding or retagging it.
set -euo pipefail
trap 'echo "Activity test failed at line $LINENO" >&2' ERR
if [[ ${1:-} != session ]]; then
    cd "$(dirname "$0")/.."
    out=build/activity
    mkdir -p "$out"/{LumenMenus,LumenAccessibility}.bundle
    rm -f "$out/passed"
    test -f build/Lumen.theme/Lumen || { echo "Build Lumen.theme first" >&2; exit 1; }
    drm=$(mktemp -d)
    trap 'rm -rf "$drm"' EXIT
    mkdir -p "$drm"/{card0,card1,card0-DP-1,renderD128,replacement}/device/power
    nice -n 15 podman run --pull=never --rm --init --network=none --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
        -v "$drm:/sys/class/drm:ro" -v "$drm:/tmp/drm" \
        --security-opt mask=/usr/bin/Xwayland \
        -e HOME=/home/lumen -e LUMEN_NATIVE=1 -e LUMEN_DESKTOP=1 -e XDG_RUNTIME_DIR=/tmp/runtime \
        -e WLR_RENDERER=pixman -e WLR_BACKENDS=headless -e WLR_HEADLESS_OUTPUTS=1 \
        -v "$PWD/desktop:/desktop:ro" -v "$PWD/kit:/work/kit:ro" -v "$PWD/activity:/work/activity:ro" \
        -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" -v "$PWD/$out:/work/build/activity" \
        -v "$PWD/desktop:/work/desktop:ro" -v "$PWD/build/activity/LumenMenus.bundle:/opt/LumenMenus.bundle" \
        -v "$PWD/build/activity/LumenAccessibility.bundle:/opt/LumenAccessibility.bundle" \
        "${LUMEN_TEST_IMAGE:-localhost/lumen-desktop}" bash -ec '
        cd /work
        bash activity/build.sh
        bash desktop/build-menus
        bash desktop/build-accessibility
        gcc $(gnustep-config --objc-flags) -std=gnu11 -Wall -Werror=implicit-function-declaration \
            -Iactivity -Ikit -o /tmp/activity-tests activity/{tests,Figures,ProcSampler,SystemSensors}.m \
            $(gnustep-config --gui-libs) \
            $(pkg-config --cflags --libs gio-2.0)
        /tmp/activity-tests
        LUMEN_TEST_BUS=1 dbus-run-session -- python3 -B activity/systemd-stand-in.py /tmp/activity-tests services
        # What the bench counts with, and the window it covers with, for the checks of a monitor out of sight.
        gcc -O2 -Wall -fPIC -shared -o /tmp/bench-shim.so activity/bench-shim.c
        gcc $(gnustep-config --objc-flags) -std=gnu11 -Wall -Iactivity -o /tmp/bench-floor activity/bench-floor.m \
            $(gnustep-config --gui-libs)
        python3 -m json.tool /tmp/activity-snapshot-test.json >/dev/null

        source activity/fixtures.sh

        mkdir -m700 "$XDG_RUNTIME_DIR"
        mkdir -p "$HOME/GNUstep/Library"
        python3 /desktop/decorations.py
        cp -r /desktop/config /tmp/config
        sed -i "/<keyboard>/a <keybind key=\"F7\"><action name=\"ResizeTo\" width=\"760\" height=\"445\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        sed -i "/<keyboard>/a <keybind key=\"F8\"><action name=\"ResizeTo\" width=\"800\" height=\"880\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        sed -i "/<keyboard>/a <keybind key=\"F9\"><action name=\"ResizeTo\" width=\"1180\" height=\"740\"/><action name=\"MoveTo\" x=\"210\" y=\"154\"/></keybind>" /tmp/config/rc.xml
        sed -i "/<keyboard>/a <keybind key=\"F10\"><action name=\"ResizeTo\" width=\"320\" height=\"540\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        LD_LIBRARY_PATH=/opt/lumen LUMEN_SESSION=1 \
            LUMEN_ACTIVITY_SYS_ROOT=/tmp/sim-sys \
            LUMEN_ACTIVITY_PROC_ROOT=/tmp/sim-proc \
            LUMEN_ACTIVITY_SERVICES_FILE=/tmp/sim-services.tsv \
            LUMEN_ACTIVITY_EXPORT_DIR=/tmp/exports \
            timeout 240 dbus-run-session -- /opt/lumen/labwc-native \
            -C /tmp/config -S "bash /work/activity/test.sh session" 2>build/activity/labwc.log'
    if ! test -s "$out/passed"; then
        tail -n 30 "$out"/{labwc,activity}.log
        exit 1
    fi
    cat "$out/passed"
    exit
fi

trap '/opt/lumen/labwc-native --exit' EXIT
SECONDS=0
cd /work/build/activity
export PATH="/opt/lumen:$PATH"
export LUMEN_ACTIVITY_APP="$PWD/LumenActivity.app/LumenActivity"
gpbs --no-fork >pasteboard.log 2>&1 &
wlr-randr --output HEADLESS-1 --custom-mode 1600x1000
exec 3> >(python3 /desktop/pointer.py)

# Background telemetry ticker so disk, network and temp charts show realistic traces
python3 - <<'PYTICK' &
import time, math
r_sec, w_sec, io_ms = 20000, 10000, 200
rx_b, tx_b = 5242880, 1048576
for i in range(400):
    r_sec += 8000 + int(4000 * abs(math.sin(i * 0.4)))
    w_sec += 3000 + int(2000 * abs(math.cos(i * 0.3)))
    io_ms += 45
    rx_b += 650000 + int(400000 * abs(math.sin(i * 0.35)))
    tx_b += 180000 + int(120000 * abs(math.cos(i * 0.25)))
    temp = 64000 + int(6000 * abs(math.sin(i * 0.2)))
    with open("/tmp/sim-proc/diskstats", "w") as f:
        f.write(f"259 0 nvme0n1 {1000+i*10} 0 {r_sec} {100+i*5} {500+i*5} 0 {w_sec} {80+i*4} 0 {io_ms} {io_ms}\n")
    with open("/tmp/sim-proc/net/dev", "w") as f:
        f.write("Inter-| Receive | Transmit\n"
                " face |bytes packets errs drop fifo frame compressed multicast|bytes packets errs drop fifo colls carrier compressed\n"
                f" wlan0: {rx_b} {4000+i*20} 0 0 0 0 0 0 {tx_b} {1200+i*10} 0 0 0 0 0 0\n")
    with open("/tmp/sim-sys/class/hwmon/hwmon0/temp1_input", "w") as f:
        f.write(f"{temp}\n")
    time.sleep(0.25)
PYTICK
ticker=$!
trap 'kill "$ticker" 2>/dev/null || true; /opt/lumen/labwc-native --exit' EXIT

click() {
    echo "$1 $2" >&3
    sleep .1
    echo down >&3
    sleep .08
    echo up >&3
    sleep "${3:-.2}"
}
launch() {
    bash /work/activity/start -GSBackend libgnustep-wayland "$@" >>activity.log 2>&1 &
    pid=$!
    for _ in {1..60}; do
        if grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active" 2>/dev/null; then break; fi
        sleep .1
    done
    grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"
    grep -q libgnustep-wayland "/proc/$pid/maps"
    grep -q Lumen.theme/Lumen "/proc/$pid/maps"
    wtype -k Shift_L -s 200
}
probe() { python3 /work/activity/probe.py >"$1"; }
shot() { grim -g '210,154 1180x740' "$1.png"; }
# Share of clearly red pixels in one region of a capture.
red() {
    convert "$1.png" -crop "$2" +repage \( +clone -channel R -separate \) \( -clone 0 -channel B -separate \) \
        -delete 0 -compose minus_src -composite -threshold 25% -format '%[fx:mean]' info:
}
no_red() { awk -v share="$(red "$1" "$2")" 'BEGIN { exit !(share < 0.01) }'; }
shortcut() { wtype -M ctrl -k "$1" -m ctrl -s 300; }
find_pid() {
    shortcut f
    wtype -M ctrl -k a -m ctrl -s 100 "pid:$1" -s 250 -k Return -s 250
    probe tree-filter
    grep -q "^list item .* PID $1, .* SELECTED FOCUSED" tree-filter
}
confirm() { wtype -k Tab -s 150 -k space -s 500; }
: >activity.log
sleep 120 &
dummy=$!
sleep 120 &
stale=$!
python3 -c 'import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(120)' &
stubborn=$!
earlier=()
for i in {1..5}; do sleep 120 & earlier+=("$!"); done
for i in {1..23}; do sleep 120 & done
launch -Interval .25
sleep 2.5
shot overview
probe tree
grep -q 'panel Memory .* CPU, user ' tree
# Figures are read aloud afresh at every reading, with no hand on the window.
readings() { grep -o 'Last [0-9]* readings' "$1"; }
sleep .6
probe tree-later
[[ $(readings tree) != "$(readings tree-later)" ]]
grep -q 'list box Processes, apps first, by CPU' tree
# The keyboard starts in the list, and letters go on to the search.
grep -q '^list item .*SELECTED FOCUSED' tree
! grep -q '^entry .*FOCUSED' tree || exit 1
wtype "pid:$dummy" -s 250
probe tree-launch-filter
grep -q "^list item .* PID $dummy, " tree-launch-filter
test "$(grep -c '^list item ' tree-launch-filter)" -eq 1
wtype -k Escape -s 300
probe tree-after-escape
grep -q '^list item .*SELECTED FOCUSED' tree-after-escape
shortcut 3
shortcut 1
probe tree-processes-focus
grep -q '^list item .*SELECTED FOCUSED' tree-processes-focus
shot processes-focus
wtype "pid:$dummy" -s 250
probe tree-processes-filter
grep -q "^list item .* PID $dummy, " tree-processes-filter
test "$(grep -c '^list item ' tree-processes-filter)" -eq 1
wtype -k Escape -s 300
# Two programs take turns at being the busiest. Their rows trade places, but
# not while the pointer moves over the list towards one of them.
printf '%s\n' '#!/usr/bin/python3 -S' 'import sys, time' 'end = time.time() + 40' 'while time.time() < end:' \
    '    if int(time.time() / 1.2) % 2 != int(sys.argv[1]): time.sleep(.02)' >/tmp/seesaw
chmod +x /tmp/seesaw
ln -sf seesaw /tmp/seesaw-left
ln -sf seesaw /tmp/seesaw-right
/tmp/seesaw-left 0 &
left=$!
/tmp/seesaw-right 1 &
right=$!
shortcut f
wtype seesaw -s 500
order() { probe tree-order; sed -n 's/^list item seesaw-\([a-z]*\),.*/\1/p' tree-order | paste -sd' '; }
for x in 400 404 408; do echo "$x 534" >&3; sleep .1; done
held=$(order)
[[ $held == 'left right' || $held == 'right left' ]]
for i in {1..14}; do
    echo "$((400 + i % 2 * 6)) 534" >&3
    sleep .2
    now=$(order)
    [[ $now == "$held" ]] || { echo "Rows moved under the pointer: $held, then $now" >&2; exit 1; }
done
echo "900 220" >&3
for i in {1..30}; do
    [[ $(order) == "$held" ]] || break
    sleep .15
done
[[ $(order) != "$held" || $i -lt 30 ]] || { echo 'The list no longer sorts itself' >&2; exit 1; }
kill "$left" "$right"
shortcut f
wtype -k Escape -s 300
# Keep a menu open through multiple live updates. No process row may
# paint over the choices. Exercise both keyboard selection and Clear.
click 986 226 .4
grim -g '930,300 120x30' menu-open.png
sleep .6
grim -g '930,300 120x30' menu-still.png
cmp menu-open.png menu-still.png
wtype -k Home -k Down -k Return -s 300
probe tree-scope
grep -q '^button My processes SELECTED' tree-scope
click 1130 226 .5
shot sort-menu
wtype -k Home -k Down -k Down -k Return -s 300
probe tree-memory
grep -q 'list box Processes by Memory, descending' tree-memory
click 1246 226
click 360 564
# Exercise Power column sort and live discharging ~W attribution.
echo 0 >/tmp/sim-sys/class/power_supply/AC/online
echo Discharging >/tmp/sim-sys/class/power_supply/BAT0/status
echo 14500000 >/tmp/sim-sys/class/power_supply/BAT0/power_now
click 1015 494 .5
probe tree-power
grep -q 'list box Processes by Power, descending' tree-power
grep -q 'estimated power ~\|estimated power <0.1 W' tree-power
wtype -k Home -s 150 -k Return -s 350
shot power-battery
wtype -k Escape -s 250
echo 1 >/tmp/sim-sys/class/power_supply/AC/online
echo Charging >/tmp/sim-sys/class/power_supply/BAT0/status
echo 31800000 >/tmp/sim-sys/class/power_supply/BAT0/power_now
# A PID sort of the flat list makes insertion and removal above the selection deterministic.
shortcut g
click 720 494
probe tree-sort
grep -q 'list box Processes by PID, ascending' tree-sort
wtype -k Home -s 100
for i in {1..23}; do wtype -k Down; done
sleep .35
python3 /work/activity/probe.py anchor-before >tree-before
kill "${earlier[@]}"
sleep .7
python3 /work/activity/probe.py anchor-after >tree-after
cmp anchor-before anchor-after
shortcut f
wtype 'pid:99999999' -s 200 -k Escape -s 400
python3 /work/activity/probe.py anchor-restored >tree-restored
cmp anchor-after anchor-restored
wtype -k Down -s 200 -k Return -s 400
shot processes

# Exercise Process Tree (Ctrl+T), Group by App (Ctrl+G), and Parent selection (Ctrl+U)
shortcut t
sleep .35
shot tree-mode
shortcut g
sleep .35
probe tree-grouped
grep -q 'processes, CPU .*collapsed' tree-grouped
shot grouped-mode
shortcut g
sleep .3

# A process that ends leaves nothing selected: Suspend or Quit must never
# move on to the one beside it.
shortcut f
wtype sleep -s 300 -k Return -s 250
wtype -k Home -k Down -k Down -k Down -k Down -k Down -s 250
probe tree-chosen
chosen=$(sed -n 's/^list item .* PID \([0-9]*\), .* SELECTED FOCUSED$/\1/p' tree-chosen)
test -n "$chosen" && test "$chosen" != "$dummy" && test "$chosen" != "$stale"
kill "$chosen"
sleep .8
probe tree-ended
grep -q '^list item .*sleep' tree-ended
! grep -q '^list item .*SELECTED' tree-ended || exit 1
shortcut f
wtype -k Escape -s 300
shortcut g

find_pid "$dummy"
shortcut u
sleep .35
probe tree-parent
grep -q "Selected parent process" tree-parent || grep -q "SELECTED FOCUSED" tree-parent
find_pid "$dummy"
shot filtered
# Keep the same process through a fold and an inward drag from the edge.
for point in '1095 580' down '1310 580' up '1500 900'; do echo "$point" >&3; sleep .14; done
sleep .25
probe tree-folded
grep -q 'Show Process Details' tree-folded
! grep -q '^button Copy Info' tree-folded || exit 1
grep -q "^list item .* PID $dummy, .* SELECTED FOCUSED" tree-folded
shot details-folded
for point in '1384 646' down '1300 580' up '1500 900'; do echo "$point" >&3; sleep .14; done
sleep .25
probe tree-unfolded
grep -q 'Resize Process Details' tree-unfolded
grep -q '^button Copy Info' tree-unfolded
wtype -k F8 -s 400
probe tree-portrait
! grep -q '^button Copy Info' tree-portrait || exit 1
shortcut i
probe tree-portrait-inspector
grep -q '^button Copy Info' tree-portrait-inspector
! grep -q '^list box Processes' tree-portrait-inspector || exit 1
grim -g '100,100 800x880' details-portrait.png
wtype -M alt -k Left -m alt -s 250
probe tree-portrait-back
grep -q "^list item .* PID $dummy, .* SELECTED FOCUSED" tree-portrait-back
! grep -q '^button Copy Info' tree-portrait-back || exit 1
wtype -M alt -k Right -m alt -s 250
probe tree-portrait-forward
grep -q '^button Copy Info' tree-portrait-forward
! grep -q '^list box Processes' tree-portrait-forward || exit 1
wtype -M alt -k Left -m alt -s 250
sleep 30 &
inspected=$!
find_pid "$inspected"
shortcut i
kill "$inspected"
wait "$inspected" || test $? = 143
sleep .65
wtype -M alt -k Left -m alt -s 250
probe tree-portrait-exited
grep -q '^list box Processes' tree-portrait-exited
wtype -M alt -k Right -m alt -s 250
probe tree-portrait-exited-forward
grep -q '^list box Processes' tree-portrait-exited-forward
find_pid "$dummy"
wtype -k F9 -s 400
probe tree-wide
grep -q 'Resize Process Details' tree-wide
grep -q "^list item .* PID $dummy, .* SELECTED FOCUSED" tree-wide
click 1240 790
timeout 3 wl-paste -n </dev/null | grep -q "sleep (PID $dummy,"
sleep .65
shortcut k
shot review
# Quit… and Force Quit… only open a review, and asking a process to quit is not a loss: nothing is red.
no_red review 60x26+968+671
no_red review 96x26+1062+671
no_red review 70x24+713+197
probe tree-review
grep -q '^dialog Quit sleep?' tree-review
grep -q '^button Cancel .*FOCUSED' tree-review
wtype -k Return -s 400
kill -0 "$dummy"
shortcut k
shortcut w
kill -0 "$dummy"
kill -0 "$pid"
shortcut k
confirm
! kill -0 "$dummy" 2>/dev/null || exit 1
wait "$dummy" || test $? = 143

# A confirmed Quit must never escalate when the target ignores it.
find_pid "$stubborn"
shortcut k
confirm
kill -0 "$stubborn"
wtype -M ctrl -M shift -k k -m shift -m ctrl -s 400
probe tree-force
grep -q '^dialog Force Quit python3?' tree-force
shot force
# Force Quit confirms a loss. It is the one red fill, at the trailing edge beside Cancel.
awk -v share="$(red force 110x24+671+197)" 'BEGIN { exit !(share > 0.6) }'
no_red force 96x26+1062+671
wtype -k Escape -s 300
kill -0 "$stubborn"
click 1320 838 .4
probe tree-force-pointer
grep -q '^dialog Force Quit python3?' tree-force-pointer
confirm
! kill -0 "$stubborn" 2>/dev/null || exit 1
wait "$stubborn" || test $? = 137

# Revalidate the target even on a frozen snapshot.
find_pid "$stale"
shortcut p
shortcut k
kill "$stale"
wait "$stale" || true
confirm
probe tree-stale
grep -q 'already quit' tree-stale
shot stale
shortcut r
shortcut p
find_pid "$pid"
shortcut k
probe tree-self
grep -q 'Use Ctrl+Q' tree-self
shortcut f
wtype -M ctrl -k a -m ctrl -s 100 'pid:99999999' -s 400
shortcut k
probe tree-empty
grep -q 'Select a process first' tree-empty
! grep -q '^list item' tree-empty || exit 1
wtype -k Escape -s 350
shortcut r

# The shell's end of the socket, with a synthetic model and no inference or model downloads.
python3 -B /work/activity/shell-fixture.py 2>shell.log &
model_service=$!
touch /tmp/model-busy
# Switch to System via tab click and verify GPU, Thermals, Fans, Disk, Network, Power, PSI
click 390 226 .6
probe tree-resources
grep -q 'GPU 0 .*Utilization, 61.0%.*VRAM, .*1.00 GiB of 4.00 GiB.*GPU 1 .*Utilization, 42.0%' tree-resources
grep -q 'CPU (Tctl)' tree-resources
grep -q '3,320 RPM\|3320 RPM' tree-resources
grep -q 'Disk I/O' tree-resources
grep -q 'Network' tree-resources
grep -q '^panel Power. Battery 74%' tree-resources
grep -q 'System pressure, Normal' tree-resources
grep -q 'Qwen 3 .*4B .*In use' tree-resources
grep -q 'On-device AI .*Vulkan' tree-resources
grep -q 'RAM 1536.5 MiB.*VRAM 768.0 MiB' tree-resources
grep -q 'Speed 12.5 tokens/s' tree-resources
grep -q '3 completed requests.*Last used 42 s ago' tree-resources
grep -q 'Fallback: GPU 1 unavailable' tree-resources
sleep .6
probe tree-resources-later
[[ $(readings tree-resources) != "$(readings tree-resources-later)" ]]
click 1316 285 .4
test ! -e /tmp/model-released
rm /tmp/model-busy
sleep .6
probe tree-model
grep -q 'Qwen 3 .*4B .*Idle .*3:32' tree-model
grep -q 'button Unload Model' tree-model
shot model
# Missing readings must not look like zero, and do not retain the previous values.
touch /tmp/model-missing
sleep .6
probe tree-model-missing
grep -q 'RAM Unavailable.*VRAM Unavailable' tree-model-missing
grep -q 'Speed Unavailable' tree-model-missing
grep -q 'Usage unavailable.*Last used Unavailable' tree-model-missing
! grep -q 'Fallback: GPU 1 unavailable' tree-model-missing || exit 1
rm /tmp/model-missing
sleep .6
# Paused samples and exports never include the live model's details.
shortcut p
probe tree-model-paused
! grep -q 'Qwen 3' tree-model-paused || exit 1
shortcut e
sleep .35
! grep -q 'Qwen 3\|GPU 1 unavailable' /tmp/exports/activity-snapshot-*.json || exit 1
rm /tmp/exports/activity-snapshot-*.json
shortcut p
sleep .6
click 1316 285 .6
test -e /tmp/model-released
probe tree-unloaded
! grep -q 'button Unload Model' tree-unloaded || exit 1
shot resources
wtype -k Page_Down -s 350
shot resources-thermals
wtype -k Page_Down -s 350
shot resources-bottom
wtype -k Home -s 250

# Exercise Flight Recorder stepping backward & forward, plus Export Snapshot & Copy Report
shortcut p
sleep .35
wtype -M ctrl -k bracketleft -m ctrl -s 300
wtype -M ctrl -k bracketleft -m ctrl -s 300
shot flight-recorder
probe tree-recorder
grep -q 'label Paused' tree-recorder
shortcut e
sleep .35
ls /tmp/exports/activity-snapshot-*.json >/dev/null
python3 -m json.tool /tmp/exports/activity-snapshot-*.json >/dev/null
wtype -M ctrl -M shift -k c -m shift -m ctrl -s 350
timeout 3 wl-paste -n </dev/null | grep -q 'Activity Monitor'
shortcut 0
sleep .5

# Exercise Services tab (Ctrl+3)
shortcut 3
sleep .6
probe tree-services
grep -q 'pipewire.service' tree-services
grep -q 'backup-sync.service' tree-services
        # A list that is not live says when it was read.
        grep -q 'Read [0-9]*[0-9]:[0-9][0-9]:[0-9][0-9]' tree-services
shot services
wtype "pipewire" -s 300
probe tree-services-filter
grep -q 'pipewire.service' tree-services-filter
! grep -q 'NetworkManager.service' tree-services-filter || exit 1
wtype -k Escape -s 250

# Back to System for Dark mode + Pause/Resume history assertions
shortcut 2
sleep .5
echo "dark 4263eb 1" > "$XDG_RUNTIME_DIR/lumen-appearance"
sleep .55
shot dark
wtype -k Page_Down -s 350
shot dark-thermals
wtype -k Home -s 250
probe tree-dark
grep -q "label Last .*samples" tree-dark
# Paused history must stay frozen, then start afresh without a line spanning
# the pause. Check the status exposed by the running application.
shortcut p
probe tree-paused
echo 0 >/tmp/drm/card0/device/gpu_busy_percent
sleep .6
probe tree-held
grep '^label Paused .*Last .*samples' tree-paused > paused-label
grep -Fx -f paused-label tree-held
grep -q 'GPU 0 .*Utilization, 61.0%' tree-held
shortcut r
probe tree-manual
grep -q 'GPU 0 .*Utilization, 0.0%' tree-manual
shortcut p
probe tree-resumed
python3 - <<'PYTEST'
import re
def samples(name):
    return int(re.search(r'Last (\d+) samples? ', open(name).read()).group(1))
assert samples('tree-resumed') < samples('tree-paused')
PYTEST
shortcut 1
shortcut i
shortcut p
wtype -k F7 -s 400
echo "240 431" >&3
sleep .2
grim -g '140,315 175x130' first.png
for i in {1..26}; do echo scroll-down >&3; sleep .03; done
sleep .3
grim -g '140,315 175x130' last.png
! cmp -s first.png last.png || exit 1
echo "950 900" >&3
wtype -k Home -k F10 -s 500
grim -g '100,100 320x540' compact.png
wtype -k Return -s 300
grim -g '100,100 320x540' compact-detail.png
wtype -M alt -s 80 -k Left -s 80 -m alt -s 250
probe tree-navigation-back
grep -q '^list item .*SELECTED FOCUSED' tree-navigation-back
! grep -q '^button Copy Info' tree-navigation-back || exit 1
wtype -M alt -s 80 -k Right -s 80 -m alt -s 250
probe tree-navigation-forward
grep -q '^button Copy Info' tree-navigation-forward
! grep -q '^list box Processes' tree-navigation-forward || exit 1
wtype -k Escape -s 250
probe tree-back
grep -q "^list item .*SELECTED FOCUSED" tree-back
rm /tmp/model-released
shortcut 2
probe tree-paused-model
! grep -q "button Unload Model" tree-paused-model || exit 1
shortcut p
sleep .5
grim -g '100,100 320x540' compact-model.png
wtype -M ctrl -M shift -k m -m shift -m ctrl -s 600
test -e /tmp/model-released
wtype -k Home -k Page_Down -k Down -k Down -s 450
grim -g '100,100 320x540' compact-gpu.png
shortcut w
wait "$pid"

# Out of sight, nothing is read. On return a reading comes at once and the
# charts start a new series. The interval is long, so what arrives within a
# second of a return did not come from the timer.
reads() {
    python3 -B -c 'import sys; sys.path.insert(0, "/work/activity"); from bench import counts
print(sum(n for kind, n in counts("/tmp/counts-sight").items() if kind.startswith(("proc_", "sys_"))))'
}
nothing_read() {
    sleep 1
    local before
    before=$(reads)
    sleep 6
    [[ $(reads) == "$before" ]] || { echo "Read while $1: $before, then $(reads)" >&2; exit 1; }
}
# By title: the app's own Minimize also shows a small window of the toolkit's under the same app.
window() { wlrctl toplevel "$1" "${2:-title:Activity Monitor}"; }
series() { probe tree-sight; grep -q "^label .*Last $1 samples\? " tree-sight; }
# A return: something is read at once, and the series starts over.
returns() {
    local before
    before=$(reads)
    "$@"
    sleep 1.5
    (( $(reads) > before )) || { echo "Nothing read after: $*" >&2; exit 1; }
}
two_samples() { for _ in 1 2; do shortcut r; sleep .5; done; }
LD_PRELOAD=/tmp/bench-shim.so LA_BENCH_COUNTS=/tmp/counts-sight WAYLAND_DEBUG=client launch -Interval 5 -View resources
sleep 1.5
# With the search focused, its caret must not go on blinking where nobody can see it.
drawn() { grep -c -- '-> wl_surface.*\.commit' activity.log; }
shortcut 1
shortcut f
window minimize
sleep 1
pictures=$(drawn)
sleep 2
[[ $(drawn) == "$pictures" ]] || { echo 'Drew while minimized' >&2; exit 1; }
window focus
sleep .5
shortcut 2
sleep .5
two_samples
series 2
window minimize
nothing_read 'minimized by the compositor'
returns window focus
series 0
# The timer runs again.
sleep 5
series 1

two_samples
shortcut m
nothing_read 'minimized by its own Window menu'
returns window focus
series 0

cover() {
    /tmp/bench-floor -GSTheme /work/build/Lumen.theme -GSBackend libgnustep-wayland -GSSuppressAppIcon YES \
        -NSInterfaceStyleDefault NSWindows95InterfaceStyle -NSMenuInterfaceStyle NSWindows95InterfaceStyle \
        >>cover.log 2>&1 &
    covering=$!
    for _ in {1..50}; do
        if window find app_id:bench-floor; then break; fi
        sleep .1
    done
    window maximize app_id:bench-floor
    window focus app_id:bench-floor
}
uncover() { kill "$covering"; wait "$covering" || true; }
two_samples
cover
nothing_read 'covered whole'
returns uncover
series 0

# Paused stays paused over a round trip, with the same held reading, and costs no reading.
two_samples
shortcut p
nothing_read 'paused'
probe tree-sight
grep '^label Paused .*Last .*samples' tree-sight >sight-paused
grep '^panel .*GPU 0 ' tree-sight >sight-gpu
window minimize
nothing_read 'paused and minimized'
window focus
nothing_read 'paused, back in sight'
probe tree-sight
grep -Fx -f sight-paused tree-sight
grep -Fx -f sight-gpu tree-sight
returns shortcut p
series 0

# A selection, its details and a review are as they were.
sleep 300 &
chosen=$!
shortcut 1
shortcut r
find_pid "$chosen"
wtype -k Return -s 600
probe tree-sight
grep -q '^button Copy Info' tree-sight
shortcut k
probe tree-sight
grep -q '^dialog Quit sleep?' tree-sight
window minimize
nothing_read 'minimized with a review open'
window focus
sleep .5
probe tree-sight
grep -q '^dialog Quit sleep?' tree-sight
grep -q '^button Cancel .*FOCUSED' tree-sight
wtype -k Escape -s 500
probe tree-sight
grep -q "^list item .* PID $chosen, .* SELECTED" tree-sight
grep -q '^button Copy Info' tree-sight
grep -q "^entry Find processes" tree-sight
kill -0 "$chosen"
kill "$chosen"
shortcut w
wait "$pid"

# The first reading after a return cannot tell who is active. A selected process
# that was listed as active stays listed and selected until the next one can.
python3 -c 'import time
while True:
    until = time.time() + .005
    while time.time() < until: pass
    time.sleep(.095)' &
ticking=$!
launch -Interval 5 -View processes
sleep .5
click 986 226 .4
wtype -k Home -k Down -k Down -k Return -s 300
shortcut r
find_pid "$ticking"
window minimize
sleep 1
window focus
sleep 1
probe tree-sight
grep -q '^button Active SELECTED' tree-sight
grep -q "^list item .* PID $ticking, .* SELECTED" tree-sight
kill "$ticking"
shortcut w
wait "$pid"

# A view reads what it shows and no more. The interval is long, so what arrives within a second or two of a
# change of view did not come from the timer.
opened() {
    python3 -B -c 'import sys; sys.path.insert(0, "/work/activity"); from bench import counts
found = counts("/tmp/counts-sight")
print(*(found["proc_" + kind if kind in ("status", "io", "fd", "cmdline") else "sys_" + kind] for kind in sys.argv[1:]))' "$@"
}
never() { [[ -z $(opened "$@" | tr -d ' 0') ]] || { echo "Read without need: $* $(opened "$@")" >&2; exit 1; }; }
has() { for kind; do (( $(opened "$kind") > 0 )) || { echo "Not read: $kind" >&2; exit 1; }; done; }
exported() {
    rm -f /tmp/exports/activity-snapshot-*.json
    shortcut e
    sleep "$1"
    python3 -B - "${@:2}" <<'PYEXPORT'
import glob, json, sys
report, = [json.load(open(path)) for path in glob.glob('/tmp/exports/activity-snapshot-*.json')]
if sys.argv[1:]:
    missing = report['notRead']
    assert set(sys.argv[1:]) <= set(missing), missing
    for part in {'gpus', 'temperatures', 'power', 'disk', 'network', 'pressure'} & set(missing):
        assert report[part] is None, (part, report[part])
else:
    assert 'notRead' not in report, report['notRead']
    assert report['gpus'] and report['temperatures'] and report['power']['hasBattery'] and report['pressure'], report
    assert report['disk'] and report['network'] and 'null' not in json.dumps([report['disk'], report['network']]), report
    assert any(p['user'] and p['commandLine'] for p in report['processes'])
PYEXPORT
}
context() {
    python3 -B - "$1" <<'PYBUS'
import sys
sys.path.insert(0, '/desktop')
from types import SimpleNamespace
from lumen_mcp import MCPController
found = MCPController._dbus_app_mcp_get_context(SimpleNamespace(), 'org.lumenstep.activity')
assert found and found['ok'], found
assert found.get('not_read', []) == sys.argv[1].split(), found
assert found['top_processes'] and found['process_count'] > 0, found
PYBUS
}
export LD_PRELOAD=/tmp/bench-shim.so LA_BENCH_COUNTS=/tmp/counts-sight LUMEN_APP_ID=org.lumenstep.activity
rm -f /tmp/counts-sight
launch -Interval 5 -View services
sleep 1
shortcut r
sleep .5
never status io fd drm hwmon thermal power
context processActivity
# Another view is read for at once, and told its rates by a second reading soon after.
shortcut 2
sleep 1.2
has drm hwmon thermal power
never status io fd
probe tree-needs
grep -q 'GPU 0 .*Utilization, [0-9]' tree-needs
grep -q '^panel Disk.*R [0-9].*W [0-9]' tree-needs
grep -q '^panel Network.*↓ [0-9]' tree-needs
grep -q 'System pressure, Normal' tree-needs
! grep -q 'not read in this snapshot' tree-needs || exit 1
context 'processActivity commands'
shortcut 1
sleep 1.2
has status io fd
context ''
probe tree-needs
grep -q '^list item .*lumen.*estimated power' tree-needs
# The summary takes the sensors and the graphics cards' among them. Folded, it takes none of that.
click 280 266 .5
drm=$(opened drm)
shortcut r
sleep .5
[[ $(opened drm) == "$drm" ]] || { echo 'The folded summary read the graphics cards' >&2; exit 1; }
click 280 266 .8
(( $(opened drm) > drm )) || { echo 'The summary opened and read nothing' >&2; exit 1; }
# A report is about the whole computer, whichever view is in front.
shortcut 3
sleep .8
exported 1.6
# One held in the Flight Recorder says what it left out, here and in the report.
shortcut r
sleep .5
shortcut r
sleep .5
shortcut p
wtype -M ctrl -k bracketleft -m ctrl -s 300
exported .4 processActivity gpus temperatures power disk network pressure
shortcut 2
probe tree-needs
grep -q '^label Paused .*Not read in this snapshot: temperatures and fans' tree-needs
grep -q 'not read in this snapshot' tree-needs
# Back at the latest, the view is read for even while paused.
wtype -M ctrl -k bracketright -m ctrl -s 1300
probe tree-needs
grep -q '^label Paused ' tree-needs
! grep -qi 'not read in this snapshot' tree-needs || exit 1
grep -q 'GPU 0 .*Utilization, [0-9]' tree-needs
grep -q '^panel Disk.*R [0-9].*W [0-9]' tree-needs
shortcut w
wait "$pid"
rm -f /tmp/counts-sight
launch -Interval 5 -View resources
sleep 1
never status io fd
# Its own, which it reads as it starts.
(( $(opened cmdline) <= 1 )) || { echo 'System read command lines' >&2; exit 1; }
shortcut w
wait "$pid"
unset LD_PRELOAD LA_BENCH_COUNTS LUMEN_APP_ID

# Test 200% text scale, Reduced Motion, suspended dGPU, and Fahrenheit units
echo suspended >/tmp/drm/card0/device/power/runtime_status
LUMEN_REDUCED_MOTION=YES launch -LumenTextScale 2 -LumenTouch YES -View resources -TemperatureUnit F
sleep 1.25
wtype -k Page_Down -k Page_Down -s 400
shot scaled-gpu
probe tree-scaled
grep -q 'GPU 0 .*Suspended.*GPU 1 .*VRAM, .*320.0 MiB of 512.0 MiB' tree-scaled
grep -q '^button Processor .*FOCUSED' tree-scaled
grep -q '°F' tree-scaled
# Losing access to all counters must leave the system sample usable.
mv /tmp/drm/card0 /tmp/drm/removed0
mv /tmp/drm/card1 /tmp/drm/removed1
shortcut r
probe tree-removed
grep -q '^panel Graphics.*GPU metrics unavailable' tree-removed
mv /tmp/drm/removed0 /tmp/drm/card0
shortcut r
probe tree-returned
grep -q 'GPU 0 .*Suspended' tree-returned
shortcut 1
probe tree-overview-return
grep -q '^list item .*SELECTED FOCUSED' tree-overview-return
shot scaled
shortcut w
wait "$pid"
kill "$model_service"
! grep -iE 'exception|unrecognized selector' activity.log || exit 1
echo "Verified native Wayland, telemetry, Flight Recorder, Tree, Grouping, Services, exports, accessibility, review and clean exit" "($SECONDS s)" >passed
