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
diff=$(differing canvas.png stroke.png)
echo "Changed canvas pixels: $diff"
test "$diff" -gt 100
compare -metric AE canvas.png undo.png null: 2>undo-difference.txt
echo "Verified the Lumen bundle, drawing and exact undo."

# Arrange the actual floating palettes on the private test display after Undo.
preview=$(xdotool search --onlyvisible --name 'Preview$' | head -1)
tools=$(xdotool search --onlyvisible --name '^$' getwindowgeometry %@ |
    awk '/^Window / {id=$2} /Geometry: 122x195/ {print id}')
test -n "$tools"
xdotool windowmove "$tools" 86 79 windowmove "$win" 233 79 \
    windowmove "$preview" 1077 79 windowmove "$layers" 1038 273 mousemove 0 0 sleep .4
convert -size 1440x960 gradient:'#394364-#1d2339' /tmp/desktop.png
# ImageMagick display returns 1 after setting the X root pixmap on Debian.
display -window root /tmp/desktop.png || test "$?" = 1
import -window root -crop 1284x882+46+39 +repage workspace.png
