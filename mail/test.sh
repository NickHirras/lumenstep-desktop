#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
cd /out
bash /demo/start >run.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
win=$(timeout 10 xdotool search --sync --onlyvisible --name '^Local - Inbox$' | head -1)
for attempt in {1..60}; do
    if grep -q 'Demo: 10 rows, 0 selected' run.log; then break; fi
    sleep .15
done
grep -q 'Demo: 10 rows, 0 selected' run.log
grep -q 'Lumen.theme/Lumen' "/proc/$pid/maps"
xdotool windowfocus "$win" sleep .35
import -window "$win" inbox.png
import -window "$win" -crop 540x300+580+200 +repage first-body.png
xdotool mousemove --window "$win" 380 221 sleep .1 mousedown 1 sleep .1 mouseup 1 sleep .5
import -window "$win" -crop 540x300+580+200 +repage second-body.png
diff=$(compare -metric AE first-body.png second-body.png null: 2>&1 || test "$?" = 1)
test "$diff" -gt 1000
click() {
    xdotool mousemove --window "$win" "$1" "$2" sleep .1 mousedown 1 sleep .1 mouseup 1 sleep .45
}
click 727 51
import -window "$win" flagged.png
click 727 51
click 1180 51
xdotool type --delay 70 'palette'
xdotool key Return sleep .4
grep -q 'Flagged: 1' run.log
grep -q 'Flagged: 0' run.log
grep -q 'Mail view: Inbox, 1 visible' run.log
import -window "$win" search.png
click 85 364
test "$(xdotool getwindowname "$win")" = "Local - Projects"
import -window "$win" projects.png
click 75 138
test "$(xdotool getwindowname "$win")" = "Local - Inbox"
sleep .35
grep -q 'Mail view: Inbox, 10 visible' run.log
import -window "$win" returned.png
click 30 50
prefs=$(timeout 5 xdotool search --sync --onlyvisible --name '^Preferences Panel$' | head -1)
sleep .35
import -window "$prefs" preferences.png
xdotool windowfocus "$win" windowraise "$win" sleep .2
click 503 50
compose=$(timeout 5 xdotool search --sync --onlyvisible --name '^New message' | head -1)
sleep .35
import -window "$compose" compose.png
if grep -Ei 'exception|unrecognized selector' run.log; then exit 1; fi
echo 'Verified Lumen, 10 messages, reading pane updates, flagging, search, folders, Preferences and Compose.'
