#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
export XDG_RUNTIME_DIR=$(mktemp -d)
build/probe -GSTheme "$PWD/build/Lumen.theme" >build/probe.log 2>&1 || { cat build/probe.log; exit 1; }
LUMEN_TEST=1 build/Gallery.app/Gallery -GSFirstCommandKey Super_L -GSFirstAlternateKey Alt_L >build/gallery.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; cat build/gallery.log' EXIT
win=$(timeout 8 xdotool search --sync --onlyvisible --name 'Lumen .*Control Gallery' | head -1)
test -n "$win"
sleep .9
xdotool windowfocus "$win"
import -window "$win" build/overview.png
click() { xdotool mousemove --window "$win" "$1" "$2" sleep 0.06 mousedown 1 sleep 0.08 mouseup 1; sleep .22; }
# A slow computer answers late, and under Xvfb a release can wait unread until
# the next event. Keep the pointer moving within the control while waiting.
seen() {
    local i
    for i in {1..50}; do
        grep -Eq "$1" build/gallery.log && return
        xdotool mousemove_relative -- "$((i%2 ? 1 : -1))" 0
        sleep .1
    done
    echo "Gallery never reported: $1"; return 1
}
click 560 40
i=1
for name in buttons text selection indicators data containers panels overview2; do
    click 93 $((128+36*(i%8)))
    import -window "$win" "build/$name.png"
    i=$((i+1))
done
click 175 685
sleep .7
import -window "$win" build/stock.png
click 175 685
sleep .7
import -window "$win" build/restored.png
montage build/{buttons,text,selection,indicators,data,containers,panels,stock,restored}.png -geometry 400x265+2+2 -tile 3x3 build/pages.png
click 340 198
click 758 498
click 1006 606
click 484 565
click 841 224
xdotool key End
xdotool type ' Demo'
sleep .25
import -window "$win" build/interaction.png
click 990 39
for p in {0..7}; do seen "Page $p Lumen"; done
seen 'Page 0 GNUstep'
seen 'Pressed Primary'
seen 'Copies 4'
seen "Storage Cloud"
seen "Edited name"
seen 'Volume (19|20|21)'

# Workflows use the live kit components. Exercise the same window across
# reflow, sheet cancellation, a palette change and compact navigation.
click 80 416
click 80 491
xdotool key Return
sleep .35
seen 'Reading time 5'
click 295 128
click 400 128
seen 'Preview 320 scale 2'
import -window "$win" build/form-compact.png
click 80 526
click 330 310
xdotool key Return
sleep .3
import -window "$win" build/reader.png
click 80 563
xdotool key Return
sleep .45
import -window "$win" build/review.png
xdotool key Escape
sleep .4
seen 'Review kept'
click 80 636
click 1004 634
xdotool key Return
sleep .25
seen "Motion 260 ms ×5"
import -window "$win" build/motion.png
click 666 146
seen "Motion 260 ms ×5 Sheet"
sleep 1.2
click 772 146
sleep .54
seen "Motion 420 ms ×5 Mode"
import -window "$win" build/motion-mode.png
seen "Page 13 Lumen"
click 80 600
click 320 228
seen 'Copied Sidebar · #EEF2F7'
import -window "$win" build/colors.png
echo 'dark 4263eb 0' >"$XDG_RUNTIME_DIR/lumen-appearance"
sleep .8
import -window "$win" build/colors-dark.png
# Both columns always show their own palettes. Check the surrounding
# canvas too, so a failed live appearance notification cannot pass.
for variant in colors colors-dark; do
    convert "build/$variant.png" -crop 12x12+225+2 -colorspace Gray -format '%[fx:mean]\n' info:
done | awk 'NR==1 {light=$1} NR==2 {dark=$1} END {exit !(NR==2 && light>.75 && dark<.35)}'
click 720 228
seen 'Copied Sidebar · #1D212A'
for p in {8..12}; do seen "Page $p Lumen"; done
xdotool windowsize "$win" 320 620
sleep .4
xdotool key alt+Left
seen 'Library from 12'
import -window "$win" build/gallery-library.png
xdotool key alt+Right
seen 'Resumed 12'
import -window "$win" build/gallery-restored.png
click 75 20
click 80 490
import -window "$win" build/form-narrow.png
for i in {1..50}; do
    grep 'Page ' build/gallery.log | tail -1 | grep -q 'Page 9 Lumen' && break
    sleep .1
done
grep 'Page ' build/gallery.log | tail -1 | grep -q 'Page 9 Lumen'
xdotool key ctrl+w
for i in {1..40}; do kill -0 "$pid" 2>/dev/null || break; sleep .1; done
if kill -0 "$pid" 2>/dev/null; then echo 'Gallery failed to close'; exit 1; fi
wait "$pid"
if grep -Ei 'exception|unrecognized selector|assertion failed|timers scheduled' build/gallery.log; then exit 1; fi
