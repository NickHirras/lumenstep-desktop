#!/bin/bash
set -euo pipefail
cd /piko
/opt/PikoPixel.app/PikoPixel "$@" -GSFilePath /piko/Afterglow.png >run.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
win=$(timeout 10 xdotool search --onlyvisible --sync --name 'Afterglow.png' | head -1)
sleep .65
grep -q '/Lumen.theme/Lumen$' "/proc/$pid/maps"
xdotool windowfocus "$win" mousemove 300 270 sleep .25
capture() {
    import -window "$win" "$1.png"
}
capture canvas
layers=$(xdotool search --onlyvisible --name '^Layers$' | head -1)
import -window "$layers" layers.png
xdotool mousemove --window "$win" 230 110 mousedown 1 sleep .1 \
    mousemove --window "$win" 530 195 sleep .2 mouseup 1 mousemove 300 270 sleep .35
capture stroke
xdotool key ctrl+z sleep .45
capture undo
diff=$(compare -metric AE canvas.png stroke.png null: 2>&1 || test "$?" = 1)
echo "Changed canvas pixels: $diff"
test "$diff" -gt 100
compare -metric AE canvas.png undo.png null: 2>undo-difference.txt
echo "Verified the Lumen bundle, drawing and exact undo."
