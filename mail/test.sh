#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
# How many pixels differ between two pictures. ImageMagick 7.1.2 writes the
# count with its share after it, "347906 (0.404448)", and earlier ones the
# count alone, at times as 1.2e+06.
differing() {
    local said
    said=$(compare -metric AE "$1" "$2" null: 2>&1 || test "$?" = 1)
    printf '%.0f\n' "${said%% *}"
}
cd /out
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/lumen-mail-demo-run}"
rm -rf "$XDG_RUNTIME_DIR"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
LUMEN_MAIL_TRACE=1 bash /demo/start >run.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; rm -rf "$XDG_RUNTIME_DIR"' EXIT
win=$(timeout 10 xdotool search --sync --onlyvisible --name '^Local - Inbox$' | head -1)
for attempt in {1..60}; do
    if grep -q 'Demo: 10 rows, 0 selected' run.log; then break; fi
    sleep .15
done
grep -q 'Demo: 10 rows, 0 selected' run.log
grep -q 'Lumen.theme/Lumen' "/proc/$pid/maps"
xdotool windowfocus "$win" sleep .35
# The X backend may put the menu above the 820-unit content view.
eval "$(xdotool getwindowgeometry --shell "$win")"
menu=$((HEIGHT-820))
import -window "$win" inbox.png
import -window "$win" -crop 540x300+580+200 +repage first-body.png
xdotool mousemove --window "$win" 384 258 sleep .1 mousedown 1 sleep .1 mouseup 1 sleep .5
import -window "$win" -crop 540x300+580+200 +repage second-body.png
diff=$(differing first-body.png second-body.png)
test "$diff" -gt 1000
xdotool key ctrl+equal ctrl+plus sleep .35
grep -q 'Mail reading zoom: 121%' run.log
import -window "$win" -crop 540x300+580+200 +repage zoomed-body.png
test "$(differing second-body.png zoomed-body.png)" -gt 1000
xdotool key ctrl+minus ctrl+0 sleep .35
grep -q 'Mail reading zoom: 110%' run.log
grep -q 'Mail reading zoom: 100%' run.log
import -window "$win" -crop 540x300+580+200 +repage reset-body.png
test "$(differing second-body.png reset-body.png)" -eq 0
xdotool mousemove --window "$win" 840 "$((260 + menu))" keydown ctrl click 4 keyup ctrl sleep .35
grep 'Mail reading zoom:' run.log | tail -1 | grep -q '110%'
import -window "$win" -crop 540x300+580+200 +repage wheel-zoom-body.png
xdotool mousemove --window "$win" 384 215 click 1 sleep .4 mousemove --window "$win" 384 258 click 1 sleep .4
import -window "$win" -crop 540x300+580+200 +repage returned-zoom-body.png
test "$(differing wheel-zoom-body.png returned-zoom-body.png)" -eq 0
xdotool mousemove --window "$win" 822 "$((24 + menu))" click 1 sleep .35
grep 'Mail reading zoom:' run.log | tail -1 | grep -q '100%'
click() {
    xdotool mousemove --window "$win" "$1" "$(($2 + menu))" sleep .1 mousedown 1 sleep .1 mouseup 1 sleep .45
}
# The middle of the scrollbar used to activate the divider's chevron.
# Drag the thumb there and back. The list must scroll and the reader stay put.
rows() { import -window "$win" -crop "280x420+240+$((menu+180))" +repage "$1.png"; }
headers() { import -window "$win" -crop "540x46+0+$((menu+50))" +repage "$1.png"; }
headers before
rows top
xdotool mousemove --window "$win" 532 "$((menu+418))" mousedown 1 sleep .1 \
    mousemove --window "$win" 532 "$((menu+488))" sleep .2 mouseup 1 sleep .25
rows scrolled
test "$(differing top.png scrolled.png)" -gt 1000
xdotool mousemove --window "$win" 532 "$((menu+488))" mousedown 1 sleep .1 \
    mousemove --window "$win" 532 "$((menu+350))" sleep .2 mouseup 1 sleep .25
click 224 300
headers still
test "$(differing before.png still.png)" -eq 0
# Crossing the old threshold by one unit must no longer fold a pane.
xdotool mousemove --window "$win" 224 300 mousedown 1 sleep .1 \
    mousemove --window "$win" 148 300 sleep .15 mousemove --window "$win" 147 300 sleep .15
if grep -q 'Mail layout: medium' run.log; then exit 1; fi
xdotool mousemove --window "$win" 80 300 sleep .2 mouseup 1 sleep .5
grep 'Mail layout:' run.log | tail -1 | grep -q 'medium'
click 126 24
headers open
test "$(differing before.png open.png)" -eq 0
# The second divider takes both panes with it, and its header button restores them.
xdotool mousemove --window "$win" 544 300 click --repeat 2 --delay 80 1 sleep .5
grep 'Mail layout:' run.log | tail -1 | grep -q 'compact'
click 172 24
grep 'Mail layout:' run.log | tail -1 | grep -q 'wide'
xdotool mousemove --window "$win" 224 300 mousedown 1 sleep .1 \
    mousemove --window "$win" 80 300 sleep .25 mousemove --window "$win" 288 300 sleep .25 mouseup 1 sleep .3
headers wider
test "$(differing before.png wider.png)" -gt 500
# GNUstep's X command modifier is Alt. Keep the explicit fold through
# portrait and back, then recover the chosen width and the same message.
xdotool key alt+b sleep .3 windowsize "$win" 880 940 sleep .35 windowsize "$win" "$WIDTH" "$HEIGHT" sleep .35
grep 'Mail layout:' run.log | tail -1 | grep -q 'compact'
xdotool key alt+b sleep .35
headers restored
test "$(differing wider.png restored.png)" -eq 0
xdotool mousemove --window "$win" 288 300 mousedown 1 sleep .1 \
    mousemove --window "$win" 224 300 sleep .2 mouseup 1 sleep .3
click 1249 73
import -window "$win" flagged.png
click 1249 73
click 383 124
xdotool type --delay 70 'palette'
xdotool key Return sleep .4
grep -q 'Flagged: 1' run.log
grep -q 'Flagged: 0' run.log
grep -q 'Mail view: Inbox, 1 visible' run.log
import -window "$win" search.png
click 112 286
test "$(xdotool getwindowname "$win")" = "Local - Projects"
import -window "$win" projects.png
click 112 106
test "$(xdotool getwindowname "$win")" = "Local - Inbox"
sleep .35
grep -q 'Mail view: Inbox, 10 visible' run.log
import -window "$win" returned.png
click 908 24
grep -q 'Reading settings: open' run.log
sleep .35
import -window "$win" preferences.png
click 908 24
click 1060 24
compose=$(timeout 5 xdotool search --sync --onlyvisible --name '^New message' | head -1)
sleep .35
import -window "$compose" compose.png
printf 'dark 4263eb 0\n' >"$XDG_RUNTIME_DIR/lumen-appearance.tmp"
mv "$XDG_RUNTIME_DIR/lumen-appearance.tmp" "$XDG_RUNTIME_DIR/lumen-appearance"
sleep .8
import -window "$compose" compose-dark.png
xdotool windowfocus "$win" windowraise "$win" sleep .3
import -window "$win" inbox-dark.png
if grep -Ei 'exception|unrecognized selector' run.log; then exit 1; fi
echo 'Verified Lumen, 10 messages, reading pane updates, flagging, search, folders, Reading Settings and Compose.'
