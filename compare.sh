#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Runs inside the optional applications image on a private Xvfb display.
set -euo pipefail
out=/work/build/apps
mkdir -p "$out"
dpkg-query -W edenmath.app agenda.app textedit.app >"$out/versions.txt"
click() { xdotool mousemove --window "$win" "$1" "$2" sleep .1 mousedown 1 sleep .09 mouseup 1 sleep .28; }
capture() {
    sleep .35
    import -window "$win" "$out/$name-$1.png"
}
for app in EdenMath SimpleAgenda TextEdit; do
    for style in stock lumen; do
        export HOME=$(mktemp -d)
        theme=GNUstep
        if [[ $style == lumen ]]; then theme=/work/build/Lumen.theme; fi
        name=$app-$style
        "$app" -GSSuppressAppIcon YES -GSTheme "$theme" >"$out/$name.log" 2>&1 &
        pid=$!
        # GNUstep's detached menu can have the same title as the application.
        win=
        for attempt in {1..60}; do
            for w in $(xdotool search --onlyvisible --name "^($app|Untitled)" || true); do
                width=$(xdotool getwindowgeometry --shell "$w" | sed -n 's/^WIDTH=//p')
                if ((width>300)); then win=$w; break 2; fi
            done
            sleep .1
        done
        if [[ -z $win ]]; then tail "$out/$name.log"; exit 1; fi
        xdotool windowfocus "$win"
        sleep .5
        capture start
        case $app in
          EdenMath)
            # 7 x 6 = 42
            click 30 87; click 80 124; click 228 124; click 178 155; click 228 222 ;;
          SimpleAgenda)
            click 108 52 ;;
          TextEdit)
            xdotool type --delay 20 "A native GNUstep document."
            capture document
            xdotool key alt+o
            win=$(timeout 5 xdotool search --sync --onlyvisible --name '^Open$' | head -1) ;;
        esac
        capture result
        if compare -metric AE "$out/$name-start.png" "$out/$name-result.png" null: 2>/dev/null; then
            echo "No response from $name" >&2; exit 1
        fi
        # Discard temporary documents without an interactive save prompt.
        kill -KILL "$pid"
        wait "$pid" 2>/dev/null || true
    done
    montage "$out/$app-"{stock,lumen}"-result.png" -tile 2x1 -geometry +8+8 -background '#e4e9f1' "$out/$app.png"
    echo "Compared $app"
done
