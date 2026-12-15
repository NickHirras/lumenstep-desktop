#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
cd /out
bash /demo/start >run.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
win=$(timeout 18 xdotool search --sync --onlyvisible --name '^GWorkspace$' | head -1)
xdotool windowfocus "$win" sleep .5
grep -q 'Lumen.theme/Lumen' "/proc/$pid/maps"
grep -q 'FilesDemo.bundle/FilesDemo' "/proc/$pid/maps"
import -window "$win" main.png
# Startup stays within the sample workspace and presents one visible window.
grep -Fq 'Files: Studio, 8 items, query <>' run.log
test "$(xdotool search --onlyvisible --name '^GWorkspace$' | wc -l)" -eq 1

click() {
    xdotool mousemove --window "$win" "$1" "$2" click 1 sleep .22
}
click 69 121
grep -Fq 'Files: Projects, 1 items, query <>' run.log
xdotool mousemove --window "$win" 292 143 click --repeat 2 --delay 70 1 sleep .22
grep -Fq 'Files: Fieldwork, 1 items, query <>' run.log
click 221 53
grep -F 'items, query <>' run.log | tail -1 | grep -Fq 'Files: Projects,'
click 252 53
grep -F 'items, query <>' run.log | tail -1 | grep -Fq 'Files: Fieldwork,'
click 284 53
grep -F 'items, query <>' run.log | tail -1 | grep -Fq 'Files: Projects,'
click 67 89
click 884 53
click 768 144
import -window "$win" grid.png
test "$(compare -metric AE main.png grid.png null: 2>&1 || test "$?" = 1)" -gt 10000

click 856 53
click 989 53
xdotool type --delay 55 'afterglow'
xdotool key Return sleep .4
grep -Fq 'Files: Studio, 1 items, query <afterglow>' run.log
import -window "$win" search.png
xdotool mousemove --window "$win" 288 143 click --repeat 2 --delay 70 1 sleep .3
preview=$(timeout 5 xdotool search --sync --onlyvisible --name '^Afterglow.png$' | head -1)
test "$preview" != "$win"
import -window "$preview" preview.png
