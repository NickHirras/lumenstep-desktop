#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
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
    click 93 $((147+48*(i%8)))
    import -window "$win" "build/$name.png"
    i=$((i+1))
done
click 175 671
sleep .7
import -window "$win" build/stock.png
click 175 671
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
click 990 63
for p in {0..7}; do grep -q "Page $p Lumen" build/gallery.log; done
grep -q 'Page 0 GNUstep' build/gallery.log
grep -q 'Pressed Primary' build/gallery.log
grep -q 'Copies 4' build/gallery.log
grep -q "Storage Cloud" build/gallery.log
grep -q "Edited name" build/gallery.log
grep -Eq 'Volume 2[0-9]' build/gallery.log
! grep -Ei 'exception|unrecognized selector' build/gallery.log
