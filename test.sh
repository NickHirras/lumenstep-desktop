#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
export XDG_RUNTIME_DIR=$(mktemp -d)
build/probe -GSTheme "$PWD/build/Lumen.theme" >build/probe.log 2>&1 || { cat build/probe.log; exit 1; }
LUMEN_TEST=1 build/Gallery.app/Gallery >build/gallery.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; cat build/gallery.log' EXIT
win=$(timeout 8 xdotool search --sync --onlyvisible --name 'Lumen .*Control Gallery' | head -1)
test -n "$win"
sleep .9
xdotool windowfocus "$win"
import -window "$win" build/overview.png
click() { xdotool mousemove --window "$win" "$1" "$2" sleep 0.06 mousedown 1 sleep 0.08 mouseup 1; sleep .22; }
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
for p in {0..7}; do grep -q "Page $p Lumen" build/gallery.log; done
grep -q 'Page 0 GNUstep' build/gallery.log
grep -q 'Pressed Primary' build/gallery.log
grep -q 'Copies 4' build/gallery.log
grep -q "Storage Cloud" build/gallery.log
grep -q "Edited name" build/gallery.log
grep -Eq 'Volume (19|20|21)' build/gallery.log

# Workflows use the live kit components. Exercise the same window across
# reflow, sheet cancellation, a palette change and compact navigation.
click 80 416
click 80 491
xdotool key Return
sleep .35
grep -q 'Reading time 5' build/gallery.log
click 295 128
click 400 128
grep -q 'Preview 320 scale 2' build/gallery.log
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
grep -q 'Review kept' build/gallery.log
click 80 636
click 1004 634
xdotool key Return
sleep .25
grep -q "Motion 260 ms ×5" build/gallery.log
import -window "$win" build/motion.png
click 666 146
sleep 1.2
grep -q "Motion 260 ms ×5 Sheet" build/gallery.log
click 772 146
sleep .54
grep -q "Motion 420 ms ×5 Mode" build/gallery.log
import -window "$win" build/motion-mode.png
grep -q "Page 13 Lumen" build/gallery.log
click 80 600
click 320 228
grep -q 'Copied Sidebar · #EEF2F7' build/gallery.log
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
grep -q 'Copied Sidebar · #1D212A' build/gallery.log
for p in {8..12}; do grep -q "Page $p Lumen" build/gallery.log; done
xdotool windowsize "$win" 320 620
sleep .4
click 75 20
click 80 490
import -window "$win" build/form-narrow.png
grep 'Page ' build/gallery.log | tail -1 | grep -q 'Page 9 Lumen'
xdotool key ctrl+w
for i in {1..40}; do kill -0 "$pid" 2>/dev/null || break; sleep .1; done
if kill -0 "$pid" 2>/dev/null; then echo 'Gallery failed to close'; exit 1; fi
wait "$pid"
if grep -Ei 'exception|unrecognized selector|assertion failed|timers scheduled' build/gallery.log; then exit 1; fi
