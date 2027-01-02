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
        xvfb-run -a /tmp/calc-tests
        mkdir -m700 "$XDG_RUNTIME_DIR"
        mkdir -p "$HOME/GNUstep/Library"
        python3 /desktop/decorations.py
        cp -r /desktop/config /tmp/config
        sed -i "/<keyboard>/a <keybind key=\"F7\"><action name=\"ResizeTo\" width=\"570\" height=\"740\"/><action name=\"MoveTo\" x=\"980\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        sed -i "/<keyboard>/a <keybind key=\"F8\"><action name=\"ResizeTo\" width=\"928\" height=\"608\"/><action name=\"MoveTo\" x=\"336\" y=\"220\"/></keybind>" /tmp/config/rc.xml
        sed -i "/<keyboard>/a <keybind key=\"F5\"><action name=\"ResizeTo\" width=\"680\" height=\"810\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        sed -i "/<keyboard>/a <keybind key=\"F9\"><action name=\"ResizeTo\" width=\"680\" height=\"540\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        sed -i "/<keyboard>/a <keybind key=\"F10\"><action name=\"ResizeTo\" width=\"320\" height=\"540\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        LD_LIBRARY_PATH=/opt/lumen LUMEN_SESSION=1 timeout 120 dbus-run-session -- /opt/lumen/labwc-native \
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
    bash /work/calculator/start "$@" >>calculator.log 2>&1 &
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
geometry() {
    python3 - "$XDG_RUNTIME_DIR/lumen-windows" "$1" "$2" <<'PYTHON'
import json, sys
with open(sys.argv[1]) as f:
    win = next(w for w in json.load(f) if w['app_id'] == 'LumenCalculator')
assert (win['width'], win['height']) == tuple(map(int,sys.argv[2:])), win
PYTHON
}
: >calculator.log
launch
# A first start shows the plain keypad.
grep -q 'ready (DEG, Standard)' calculator.log
grim -g '336,214 928x608' calculator-first.png
wtype -M ctrl -k 2 -m ctrl -s 400
wtype -d 20 '2^10' -k Return -s 100 'nCr(10,3)' -k Return -s 100 'sin(30)+sqrt(16)*3' -k Return -s 250
grim -g '336,214 928x608' calculator-scientific.png
# Resize, fold, reverse before release and cancel from the same press.
# A strip below the last row identifies the dock independently of text.
move_grip() {
    for step; do echo "$step" >&3; sleep .15; done
}
history_at() {
    local pixel
    pixel=$(grim -g "$1,$2 1x1" - | convert - -format '%[hex:p{0,0}]' info:)
    [[ $pixel == EEF2F7 ]]
}
move_grip '984 548' down '924 548' '1050 548'
history_at 1200 620
if history_at 1000 620; then exit 1; fi
move_grip '924 548'
history_at 948 620
wtype -k Escape -s 200
move_grip up '1500 900'
if history_at 948 620; then exit 1; fi
history_at 1200 620
move_grip '984 548' down '924 548' up '1500 900'
history_at 948 620
grim -g '336,220 928x608' calculator-wider.png
move_grip '924 548' down '1180 548' up '1500 900'
if history_at 1200 620; then exit 1; fi
grim -g '336,220 928x608' calculator-folded.png
click 1257 548 .5
history_at 948 620
# A portrait window wide enough to dock still uses a temporary page.
wtype -k F5 -s 400
if history_at 712 650; then exit 1; fi
wtype -M ctrl -k h -m ctrl -s 300
history_at 280 650
grim -g '100,100 680x810' calculator-portrait-history.png
wtype -k Escape -s 150 -k F8 -s 400
history_at 948 620
move_grip '924 548' down '984 548' up '1500 900'
expect_copy 12.5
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
click 1532 24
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
geometry 320 540
expect_copy 0.25
wtype -M ctrl -k a -m ctrl -s 120 -M shift -k F10 -m shift -s 180
grim -g '640,254 320x540' calculator-compact-menu.png
wtype -k Escape -s 150 -k End -s 100
expect_copy 0.25
wtype -k F8 -s 400
geometry 928 608
wtype -M ctrl -k 1 -k 2 -m ctrl -k Up -s 150
grim -g "336,214 928x608" calculator-scientific-dark.png
expect_copy 0.25
# Paste groups as one command. Verify both memory and a live output scale change.
wtype -k Escape -s 100 -M ctrl -k v -m ctrl -s 250 '+2' -k Return -s 200
expect_copy 2.25
click 480 468
wtype "7" -k Return -s 150 -k Escape -s 150
expect_copy 7
click 425 468
expect_copy 2.25
echo "light 4263EB 0" > "$XDG_RUNTIME_DIR/lumen-appearance"
sleep .6
# Precision across two Return presses, followed by a real selection edit.
wtype -M ctrl -k n -m ctrl '1/3' -k Return -s 80 '*3' -k Return -s 150
expect_copy 1
wtype '123+456' -s 300
# Drag over 2, then extend from the moving edge through 3. Where a digit is depends on the
# typeface that is installed, so the gaps beside it are read from the screen.
read -r from to < <(grim -t ppm -g '352,358 616x50' - | python3 -c '
import sys
data = sys.stdin.buffer.read()
kind, width, height, top, pixels = data.split(maxsplit=4)
width, height = int(width), int(height)
pixels = data[-width * height * 3:]
ink = [any(sum(pixels[(y * width + x) * 3:][:3]) < 300 for y in range(height)) for x in range(width)]
starts = [x for x in range(1, width) if ink[x] and not ink[x - 1]]
ends = [x for x in range(1, width) if ink[x - 1] and not ink[x]]
print(352 + (ends[0] + starts[1]) // 2, 352 + (ends[1] + starts[2]) // 2)')
for point in "$from 383" down "$to 383" up '1500 900'; do
    echo "$point" >&3
    sleep .1
done
wtype -M shift -k Right -m shift -s 250
grim -g '336,220 928x608' calculator-selection.png
expect_copy 23
wtype -M ctrl -k x -m ctrl -s 150
expect_copy 457
wtype -M ctrl -k z -m ctrl -s 150
expect_copy 23
wtype '9' -s 100
expect_copy 475
printf '12:34' | wl-copy
wtype -M ctrl -k v -m ctrl -s 150
expect_copy 475
sleep .8
wtype -M ctrl -k a -m ctrl 'sqrt(81)+3' -k Left -k Left -s 200
grim -g '336,220 928x608' calculator-parentheses.png
wtype -k Return -s 150
expect_copy 12
# Direct context action, then Delete and Undo on the same row.
echo '1100 360' >&3; sleep .12
echo rdown >&3; sleep .08
echo rup >&3; sleep .25
grim -g '336,220 928x608' calculator-history-menu.png
wtype -k Down -k Down -k Down -k Return -s 300
test "$(timeout 3 wl-paste -n </dev/null)" = 'sqrt(81)+3 = 12'
wtype -k Delete -s 150
expect_copy 1
wtype -M ctrl -k z -m ctrl -s 150
wtype -M shift -k F10 -m shift -s 150 -k Return -s 200
test "$(timeout 3 wl-paste -n </dev/null)" = 12
wtype -k Escape -s 100
# Prove a cross-process round trip with the native Editor, then drop a
# history value there. The disposable document stays inside the container.
: >/tmp/Numbers.txt
/opt/LumenEditor.app/LumenEditor -GSBackend libgnustep-wayland -GSTheme /work/build/Lumen.theme \
    -GSSuppressAppIcon YES -NSInterfaceStyleDefault NSWindows95InterfaceStyle /tmp/Numbers.txt >editor.log 2>&1 &
sleep 1
wlrctl toplevel list state:active | grep '^LumenEditor:'
wtype -k F7 -s 400 -M ctrl -k v -m ctrl -s 250 '+5' -M ctrl -k a -k c -m ctrl -s 300
test "$(timeout 3 wl-paste -n </dev/null)" = '12+5'
wlrctl toplevel focus app_id:LumenCalculator
sleep .3
wtype -M ctrl -k n -k v -m ctrl -k Return -s 250
expect_copy 17
for point in '1150 363' down '1165 363' '1185 363' '1400 400' '1405 400' up; do
    echo "$point" >&3
    sleep .18
done
sleep .4
grim calculator-drop.png
click 1410 430
wtype -M ctrl -k a -k c -m ctrl -s 300
timeout 3 wl-paste -n </dev/null | grep -Eq "^(12[+]517|1712[+]5)$"
wlrctl toplevel minimize app_id:LumenEditor
sleep .35
wlrctl toplevel focus app_id:LumenCalculator
sleep .25
wtype -M ctrl -k n -k 1 -k h -m ctrl '81+' -s 900 -k Home -k Right -s 1050
# Simulated crash in the disposable session. No close event can flush this edit.
kill -KILL "$pid"
wait "$pid" 2>/dev/null || true
sleep .5
launch
expect_copy '81+'
wtype '7' -s 140
expect_copy '871+'
wtype -M ctrl -k z -m ctrl -s 150 -k End -s 150
geometry 928 608
grep -q 'ready (DEG, Standard)' calculator.log
wlrctl toplevel maximize app_id:LumenCalculator
sleep .4
wtype -M ctrl -k q -m ctrl
wait "$pid"
sleep .35
launch
sleep .5
geometry 1600 1000
expect_copy '81+'
wtype '9' -k Return -s 200
expect_copy 90
grim calculator-resumed.png
click 1532 24 .4
geometry 928 608
wtype -M ctrl -k w -m ctrl
wait "$pid"
sleep .35
export LUMEN_CALC_STATE=/tmp/blocked/state.plist
touch /tmp/blocked
launch
wtype '89+8' -k Return -s 300 -M ctrl -k w -m ctrl -s 300
grim -g '336,220 928x608' calculator-save-failed.png
wtype -M ctrl -k n -m ctrl -k Escape -s 350
expect_copy 97
rm /tmp/blocked
wtype -M ctrl -k s -m ctrl -s 300
test -s "$LUMEN_CALC_STATE"
wtype -M ctrl -k w -m ctrl
wait "$pid"
sleep .35
launch -LumenTextScale 2 -LumenTouch YES -LumenHighContrast YES -LumenRightToLeft YES
expect_copy 97
wlrctl toplevel maximize app_id:LumenCalculator
sleep .5
wtype 'sin(30)+sqrt(16)*3' -k Return -s 250
expect_copy 12.5
# The mirrored divider grows to the right at double text size.
move_grip '560 524' down '680 524' up '1500 900'
history_at 632 620
grim calculator-large-rtl.png
move_grip '680 524' down '175 524' up '1500 900'
if history_at 300 620; then exit 1; fi
move_grip '6 524' down '110 524' up '1500 900'
history_at 632 620
expect_copy 12.5
wtype -M ctrl -k w -m ctrl
wait "$pid"
unset LUMEN_CALC_STATE
sleep .35
launch
wlr-randr --output HEADLESS-1 --scale 1.25
sleep .4
wtype -M ctrl -k n -m ctrl -s 100 '40+2' -k Return -s 200
expect_copy 42
wlrctl toplevel close app_id:LumenCalculator
wait "$pid"
if grep -Ei 'exception|unrecognized selector' calculator.log; then exit 1; fi
echo 'Verified Wayland, theme, DBusMenu, calculation, clipboard, undo/redo, error correction, reversible modes, maximize and restore, compact keys, history, selection, row commands, Editor round trip and drop, crash recovery, save retry, large RTL, reduced motion and clean last-window exit' >passed
