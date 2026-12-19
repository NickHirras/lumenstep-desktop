#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Use the installed development image without rebuilding or retagging it.
set -euo pipefail
trap 'echo "Activity test failed at line $LINENO" >&2' ERR
if [[ ${1:-} != session ]]; then
    cd "$(dirname "$0")/.."
    out=build/activity
    mkdir -p "$out"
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
        "${LUMEN_TEST_IMAGE:-localhost/lumen-desktop}" bash -ec '
        cd /work
        bash activity/build.sh
        gcc $(gnustep-config --objc-flags) -std=gnu11 -o /tmp/activity-tests activity/{tests,ProcSampler}.m $(gnustep-config --gui-libs)
        /tmp/activity-tests
        echo 61 >/tmp/drm/card0/device/gpu_busy_percent
        echo 42 >/tmp/drm/card1/device/gpu_busy_percent
        echo 1073741824 >/tmp/drm/card0/device/mem_info_vram_used
        echo 4294967296 >/tmp/drm/card0/device/mem_info_vram_total
        echo "AMD Radeon RX 6500M" >/tmp/drm/card0/device/product_name
        echo "AMD Radeon 680M" >/tmp/drm/card1/device/product_name
        echo 536870912 >/tmp/drm/card1/device/mem_info_vram_total
        echo 335544320 >/tmp/drm/card1/device/mem_info_vram_used
        mkdir -m700 "$XDG_RUNTIME_DIR"
        mkdir -p "$HOME/GNUstep/Library"
        python3 /desktop/decorations.py
        cp -r /desktop/config /tmp/config
        sed -i "/<keyboard>/a <keybind key=\"F7\"><action name=\"ResizeTo\" width=\"760\" height=\"445\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        sed -i "/<keyboard>/a <keybind key=\"F10\"><action name=\"ResizeTo\" width=\"320\" height=\"540\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        LD_LIBRARY_PATH=/opt/lumen LUMEN_SESSION=1 timeout 120 dbus-run-session -- /opt/lumen/labwc-native \
            -C /tmp/config -S "bash /work/activity/test.sh session" 2>build/activity/labwc.log'
    if ! test -s "$out/passed"; then
        tail -n 25 "$out"/{labwc,activity}.log
        exit 1
    fi
    cat "$out/passed"
    exit
fi

trap '/opt/lumen/labwc-native --exit' EXIT
cd /work/build/activity
export PATH="/opt/lumen:$PATH"
export LUMEN_ACTIVITY_APP="$PWD/LumenActivity.app/LumenActivity"
gpbs --no-fork >pasteboard.log 2>&1 &
wlr-randr --output HEADLESS-1 --custom-mode 1600x1000
exec 3> >(python3 /desktop/pointer.py)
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
grep -q 'list box Processes by CPU, descending' tree
grep -q '^entry Find processes .*FOCUSED' tree
wtype "pid:$dummy" -s 250
probe tree-launch-filter
grep -q "^list item .* PID $dummy, " tree-launch-filter
test "$(grep -c '^list item ' tree-launch-filter)" -eq 1
wtype -k Escape -s 300
probe tree-after-escape
grep -q '^list item .*SELECTED FOCUSED' tree-after-escape
shortcut 2
probe tree-processes-focus
grep -q '^entry Find processes .*FOCUSED' tree-processes-focus
shot processes-focus
wtype "pid:$dummy" -s 250
probe tree-processes-filter
grep -q "^list item .* PID $dummy, " tree-processes-filter
test "$(grep -c '^list item ' tree-processes-filter)" -eq 1
wtype -k Escape -s 300
# Keep a menu open through multiple live updates. No process row may
# paint over the choices. Exercise both keyboard selection and Clear.
click 790 274 .4
grim -g '733,345 200x40' menu-open.png
sleep .6
grim -g '733,345 200x40' menu-still.png
cmp menu-open.png menu-still.png
wtype -k Home -k Down -k Return -s 300
probe tree-scope
grep -q '^button My processes SELECTED' tree-scope
click 930 274 .5
shot sort-menu
wtype -k Home -k Down -k Return -s 300
probe tree-memory
grep -q 'list box Processes by Memory, descending' tree-memory
click 676 274
click 360 350
# A PID sort makes insertion and removal above the selection deterministic.
click 855 314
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
find_pid "$dummy"
shot filtered
click 1145 838
timeout 3 wl-paste -n </dev/null | grep -q "sleep (PID $dummy,"
sleep .65
shortcut k
shot review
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
wtype -k Escape -s 300
kill -0 "$stubborn"
click 1330 838 .4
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
grep -q 'Process changed or exited' tree-stale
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
click 500 226 .4
probe tree-resources
grep -q 'GPU 0 .*Utilization 61.0%, VRAM 1.00 GiB of 4.00 GiB.*GPU 1 .*Utilization 42.0%' tree-resources
shot resources
echo "dark 4263eb 1" > "$XDG_RUNTIME_DIR/lumen-appearance"
sleep .55
shot dark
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
grep -q 'GPU 0 .*Utilization 61.0%' tree-held
shortcut r
probe tree-manual
grep -q 'GPU 0 .*Utilization 0.0%' tree-manual
shortcut p
probe tree-resumed
python3 - <<'PYTEST'
import re
def samples(name):
    return int(re.search(r'Last (\d+) samples? ', open(name).read()).group(1))
assert samples('tree-resumed') < samples('tree-paused')
PYTEST
shortcut 2
shortcut i
shortcut p
wtype -k F7 -s 400
echo "240 431" >&3
sleep .2
grim -g '120,285 175x140' first.png
for i in {1..26}; do echo scroll-down >&3; sleep .03; done
sleep .3
grim -g '120,285 175x140' last.png
! cmp -s first.png last.png || exit 1
echo "950 900" >&3
wtype -k Home -k F10 -s 500
grim -g '100,100 320x540' compact.png
wtype -k Return -s 300
grim -g '100,100 320x540' compact-detail.png
wtype -k Escape -s 250
probe tree-back
grep -q "^list item .*SELECTED FOCUSED" tree-back
shortcut 3
wtype -k Home -k Page_Down -k Down -k Down -s 450
grim -g '100,100 320x540' compact-gpu.png
shortcut w
wait "$pid"
echo suspended >/tmp/drm/card0/device/power/runtime_status
LUMEN_REDUCED_MOTION=YES launch -LumenTextScale 2 -LumenTouch YES -View resources
sleep 1.25
wtype -k Page_Down -k Page_Down -s 400
shot scaled-gpu
probe tree-scaled
grep -q 'GPU 0 .*Suspended.*GPU 1 .*VRAM 320.0 MiB of 512.0 MiB.*FOCUSED' tree-scaled
# Losing access to all counters must leave the system sample usable.
mv /tmp/drm/card0 /tmp/drm/removed0
mv /tmp/drm/card1 /tmp/drm/removed1
shortcut r
probe tree-removed
grep -q 'panel Memory .*GPU metrics unavailable' tree-removed
mv /tmp/drm/removed0 /tmp/drm/card0
shortcut r
probe tree-returned
grep -q 'GPU 0 .*Suspended' tree-returned
shortcut 1
probe tree-overview-return
grep -q '^entry Find processes .*FOCUSED' tree-overview-return
shot scaled
shortcut w
wait "$pid"
! grep -iE 'exception|unrecognized selector' activity.log || exit 1
echo 'Verified native Wayland, accessibility, sampling, controls, review and clean exit' >passed
