#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Use the installed development image without rebuilding or retagging it.
set -euo pipefail
if [[ ${1:-} != session ]]; then
    cd "$(dirname "$0")/.."
    out=build/calculator
    mkdir -p "$out"
    rm -f "$out/passed"
    test -f build/Lumen.theme/Lumen || ./lumen build
    podman run --rm --init --network=none --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
        --security-opt mask=/usr/bin/Xwayland \
        -e HOME=/home/lumen -e LUMEN_NATIVE=1 -e LUMEN_DESKTOP=1 -e XDG_RUNTIME_DIR=/tmp/runtime \
        -e WLR_RENDERER=pixman -e WLR_BACKENDS=headless -e WLR_HEADLESS_OUTPUTS=1 \
        -v "$PWD/desktop:/desktop:ro" -v "$PWD/kit:/work/kit:ro" -v "$PWD/calculator:/work/calculator:ro" \
        -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" -v "$PWD/$out:/work/build/calculator" \
        "${LUMEN_TEST_IMAGE:-localhost/lumen-desktop}" bash -ec '
        cd /work
        bash calculator/build.sh
        gcc $(gnustep-config --objc-flags) -std=gnu11 -Icalculator -o /tmp/calc-tests \
            calculator/{tests,EMResponder,LMCalcEngine,LMCalcViews}.m $(gnustep-config --gui-libs) -lm
        /tmp/calc-tests
        mkdir -m700 "$XDG_RUNTIME_DIR"
        mkdir -p "$HOME/GNUstep/Library"
        python3 /desktop/decorations.py
        cp -r /desktop/config /tmp/config
        sed -i "/<keyboard>/a <keybind key=\"F9\"><action name=\"ResizeTo\" width=\"680\" height=\"540\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        sed -i "/<keyboard>/a <keybind key=\"F10\"><action name=\"ResizeTo\" width=\"320\" height=\"540\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        LD_LIBRARY_PATH=/opt/lumen LUMEN_SESSION=1 timeout 60 dbus-run-session -- /opt/lumen/labwc-native \
            -C /tmp/config -S "bash /work/calculator/test.sh session" 2>build/calculator/labwc.log'
    if ! test -s "$out/passed"; then
        tail -n 25 "$out"/{labwc,calculator}.log
        exit 1
    fi
    cat "$out/passed"
    exit
fi

trap '/opt/lumen/labwc-native --exit' EXIT
cd /work/build/calculator
export PATH="/opt/lumen:$PATH"
export LUMEN_CALCULATOR_APP="$PWD/LumenCalculator.app/LumenCalculator"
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
    bash /work/calculator/start >>calculator.log 2>&1 &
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
expect_copy() {
    wtype -M ctrl -k c -m ctrl -s 300
    local got
    got=$(timeout 3 wl-paste -n </dev/null)
    [[ $got == "$1" ]] || { echo "Expected '$1', got '$got'" >&2; exit 1; }
}
: >calculator.log
launch
wtype -d 20 '2^10' -k Return -s 100 'nCr(10,3)' -k Return -s 100 'sin(30)+sqrt(16)*3' -k Return -s 250
grim -g '336,214 928x608' calculator-scientific.png
bus=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '4p')
path=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '5p')
gdbus call --session --dest "$bus" --object-path "$path" --method com.canonical.dbusmenu.GetLayout \
    -- 0 -1 '[]' >menu.txt
grep -q "Undo Calculation" menu.txt
expect_copy 12.5
wtype -M ctrl -M shift -k c -m shift -m ctrl -s 250
test "$(timeout 3 wl-paste -n </dev/null)" = "sin(30)+sqrt(16)×3"
wtype -M ctrl -k z -m ctrl -s 250
grim -g '336,214 928x608' calculator-undo.png
wtype -M ctrl -M shift -k z -m shift -m ctrl -s 250
# Successful Redo means a digit starts a fresh expression.
wtype '1/0' -k Return -s 250
grim -g '336,214 928x608' calculator-error.png
wtype -k BackSpace '4' -k Return -s 250
expect_copy 0.25
# Drawer reverses during travel. The original calculation stays active.
wtype -M ctrl -k h -s 80 -k h -m ctrl -s 300
expect_copy 0.25
# Interrupt a mode change with the keyboard. Entry and the result stay live.
wtype -M ctrl -k 1 -s 95 -k 2 -m ctrl -s 300
expect_copy 0.25
click 403 300 .05
wtype -d 30 '125*8' -k Return -s 250
grim -g '336,214 928x608' calculator-standard.png
expect_copy 1000
# The original numeric keys follow the new frames. Exercise the revealed bank too.
click 420 590
expect_copy 7
click 500 300
wtype -s 100
click 386 590
wtype -k Return -s 200
expect_copy 49
wtype -M ctrl -k z -m ctrl -s 150 -k Escape -s 150
# Grow the work area and History together, then restore the original geometry.
wlrctl toplevel maximize app_id:LumenCalculator
sleep .5
grim calculator-maximized.png
test "$(convert calculator-maximized.png -format "%[hex:p{1500,720}]" info:)" = EEF2F7
click 56 24
sleep .35
# With room for History and one bank, changing mode must keep the sidebar.
echo "1500 850" >&3
wtype -k F9 -s 400
grim -g '504,156 272x460' history-scientific.png
wtype -M ctrl -k 1 -m ctrl -s 300
grim -g '504,156 272x460' history-standard.png
cmp history-scientific.png history-standard.png
# Interrupt another transition with a resize, then return to Scientific.
wtype -M ctrl -k 2 -m ctrl -s 60 -k F10 -s 400
echo "1500 850" >&3
wtype '72+9' -s 250
grim -g '100,100 320x540' calculator-compact.png
# Functions / Numbers share a single keypad at 320. Test the pointer,
# then reach the numeric grid from the end of the compact Tab loop.
click 355 225
echo "1500 850" >&3
sleep .15
grim -g '100,100 320x540' calculator-functions.png
click 355 225
echo "1500 850" >&3
wtype -k Escape -s 150 -M shift -k Tab -m shift -s 200 -k Right -s 150 -k space -s 250
grim -g '100,100 320x540' calculator-focus.png
expect_copy 8
wtype -k Escape -s 200 -M ctrl -k h -m ctrl -s 250
grim -g '100,100 320x540' calculator-history.png
click 370 185
echo "1500 850" >&3
sleep .15
grim -g '100,100 320x540' calculator-cleared.png
click 260 452
echo "1500 850" >&3
wtype -M ctrl -k h -m ctrl -s 150 -M ctrl -k h -m ctrl -s 250 -k Down -s 150 -k space -s 200
expect_copy 0.25
echo 'dark 4263EB 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
wtype -k Return -s 800
grim -g '100,100 320x540' calculator-dark.png
wtype -M ctrl -k w -m ctrl
wait "$pid"
sleep .3
export LUMEN_REDUCED_MOTION=YES
launch
wtype -M ctrl -k 1 -k 2 -m ctrl -k Up -s 150
grim -g "336,214 928x608" calculator-scientific-dark.png
expect_copy 0.25
# Paste groups as one command. Verify both memory and a live output scale change.
wtype -k Escape -s 100 -M ctrl -k v -m ctrl -s 250 '+2' -k Return -s 200
expect_copy 2.25
click 480 468
wtype -k Escape -s 100
click 425 468
expect_copy 2.25
wlr-randr --output HEADLESS-1 --scale 1.25
sleep .4
wtype -k Escape -s 100 '40+2' -k Return -s 200
expect_copy 42
wlrctl toplevel close app_id:LumenCalculator
wait "$pid"
if grep -Ei 'exception|unrecognized selector' calculator.log; then exit 1; fi
echo 'Verified Wayland, theme, DBusMenu, calculation, clipboard, undo/redo, error correction, reversible modes, maximize and restore, compact keys, history, reduced motion, relaunch and clean last-window exit' >passed
