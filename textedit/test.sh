#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
out=/work/build/editor
stop() {
    if [[ -n ${pid:-} ]]; then
        kill -KILL "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        pid=
    fi
}
trap stop EXIT
start() {
    local title=$1 log=$2
    shift 2
    "$out/TextEdit.app/TextEdit" -GSTheme /work/build/Lumen.theme \
      -NSInterfaceStyleDefault NSWindows95InterfaceStyle -GSSuppressAppIcon YES "$@" >"$out/$log.log" 2>&1 &
    pid=$!
    win=$(timeout 8 xdotool search --sync --onlyvisible --name "$title" | head -1)
    sleep .5
    xdotool windowfocus "$win" mousemove --window "$win" 22 96 click 1 sleep .25
}
snap() { sleep .35; import -window "$win" "$out/$1.png"; }
click() { xdotool mousemove --window "$win" "$1" "$2" sleep .12 mousedown 1 sleep .1 mouseup 1 sleep .22; }
start Untitled run
xdotool type --delay 22 "The quick brown fox"
snap typed
xdotool key alt+a
snap selected
click 480 51
snap bold
# Verify the document glyphs changed, independent of the toolbar and caret.
for f in selected bold; do
    convert "$out/$f.png" -crop 220x27+166+148 +repage "$out/$f-crop.png"
done
diff=$(compare -metric AE "$out/selected-crop.png" "$out/bold-crop.png" null: 2>&1 || test "$?" = 1)
test "$diff" -gt 100
click 940 51
snap focus
click 940 51
xdotool key alt+comma
prefs=$(timeout 4 xdotool search --sync --onlyvisible --name '^TextEdit Preferences$' | head -1)
sleep .35
import -window "$prefs" "$out/preferences.png"
stop
cp textedit/FieldNotes.rtf /tmp/FieldNotes.rtf
start FieldNotes save -GSFilePath /tmp/FieldNotes.rtf
snap sample
xdotool type --delay 22 "Roundtrip"
click 109 51
sleep .8
cp /tmp/FieldNotes.rtf "$out/roundtrip.rtf"
grep -q Roundtrip /tmp/FieldNotes.rtf
grep -Fq "\\ri0" /tmp/FieldNotes.rtf
grep -q 'The light before sunrise' /tmp/FieldNotes.rtf
stop
start FieldNotes reopen -GSFilePath /tmp/FieldNotes.rtf
snap reopened
xdotool windowsize "$win" 912 695; sleep .3; snap resized
if grep -iE 'exception|unrecognized selector|Failed to load Nib' "$out"/{run,save,reopen}.log; then exit 1; fi
echo "TextEdit passed typing, bold, preferences and RTF save/reopen checks."
