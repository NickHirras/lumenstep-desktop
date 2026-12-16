#!/bin/sh
# SPDX-License-Identifier: LGPL-2.1-or-later
set -eu
cd "$1"
icon() {
    convert -size 72x72 xc:none -draw "$2" -resize 18x18 "PNG32:$1.png"
}
icon Check "fill white stroke '#adb6c8' stroke-width 5 roundrectangle 6,6 65,65 14,14"
icon Checked "fill '#4263eb' roundrectangle 4,4 67,67 15,15 fill none stroke white stroke-width 8 polyline 18,35 31,48 54,23"
icon Radio "fill white stroke '#adb6c8' stroke-width 5 circle 36,36 66,36"
icon Selected "fill '#4263eb' circle 36,36 69,36 fill white circle 36,36 51,36"
icon common_Nibble "fill none stroke '#52627e' stroke-width 6 polyline 20,29 36,13 52,29 polyline 20,43 36,59 52,43"
# The theme draws GSSearch at run time. This neutral copy covers loaders that skip it.
convert -size 64x64 xc:none -draw "fill none stroke '#7c879b' stroke-width 6 stroke-linecap round circle 26,26 26,9 line 38,38 54,54" -resize 16x16 PNG32:GSSearch.png
