#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Only run through run-verify in a disposable headless session.
set -euo pipefail
test -n "${LUMEN_SESSION_TEST:-}"
test -z "${LUMEN_PERSONAL:-}${LUMEN_INSTALLED:-}"
trap 'echo "Files workflow failed on line $LINENO" >&2; grim /out/failure.png' ERR
exec 3> >(python3 /desktop/pointer.py)
# Events written while the pointer is still starting arrive in one burst,
# and a press and release in the same instant do not make a click.
for _ in {1..250}; do [[ -e $XDG_RUNTIME_DIR/pointer-ready ]] && break; sleep .02; done
test -e "$XDG_RUNTIME_DIR/pointer-ready"
# The headless seat gains its keyboard with the first virtual key. An app
# that is already running binds it only afterwards and can miss that key,
# so give the seat a keyboard before anything is launched.
wtype -k Shift_L
rm -f /out/Files.log
# On a busy computer the Dock can come after the first press.
for _ in 1 2 3; do
    echo "576 960" >&3; sleep .25
    echo down >&3; sleep .08; echo up >&3
    for _ in {1..40}; do [[ -e /out/Files.log ]] && break 2; sleep .1; done
done
for _ in {1..100}; do
    if grep -qs 'Files: Studio, 8 items' /out/Files.log; then break; fi
    sleep .1
done
sleep 1.35
echo "530 336" >&3; sleep .2; echo down >&3; sleep .06; echo up >&3; sleep .5
cd /tmp/Studio
mkdir -p Source Destination
for f in A B C D E; do printf '%s\n' "$f" >"Source/$f.txt"; done
key() { wtype "$@"; sleep .26; }
ctrl() { key -M ctrl -k "$1" -m ctrl; }
go() { ctrl l; wtype -d 15 "/tmp/Studio/$1"; key -k Return; }
select_three() {
    key -k Home
    key -M ctrl -k Down -k Down -k space -k Down -k Down -k space -m ctrl
}
sleep .15
go Source
grep -q "Files: Source," /out/Files.log
select_three
ctrl 2
grim /out/grid.png
# Right-click C while E has focus. Dismissing and reopening at the keyboard
# must keep the whole A/C/E selection as the target.
echo "754 353" >&3
sleep .2
echo rdown >&3; sleep .08; echo rup >&3; sleep .4
grep -Fq 'FilesContextMenu: open' /out/Files.log
grim /out/pointer-context.png
key -k Escape
key -M shift -k F10 -m shift
grim /out/context.png
key -k Return
grep -Fq 'FilesClipboard: cut 3' /out/Files.log
grim /out/cut.png
printf 'new clipboard' | wl-copy
sleep .3
go Destination
ctrl v
for f in A C E; do test -f "Source/$f.txt"; test ! -e "Destination/$f.txt"; done
ctrl bracketleft
grep -F "items, query" /out/Files.log | tail -1 | grep -Fq "Files: Source,"
ctrl x
go Destination
echo original > Destination/E.txt
ctrl v
sleep .6
grim /out/conflict.png
# The name in use is found before anything moves, and the question is in
# this window. File Activity stays closed until it is asked for.
grep -Fq 'FilesConflict: That name is already in use' /out/Files.log
for f in A C E; do grep -qx "$f" "Source/$f.txt"; test ! -e "Destination/$f.txt" || test "$f" = E; done
if wlrctl toplevel find title:'File Activity'; then exit 1; fi
echo changed >Destination/E.txt
key -k Return
sleep 1.35
grim /out/activity.png
grep -Fq '2 complete, 1 failed' /out/Files.log
grep -qx changed Destination/E.txt
test ! -e 'Destination/E copy.txt'
grep -qx E Source/E.txt
wlrctl toplevel focus app_id:LumenFiles title:Files
sleep .4
key -M ctrl -M shift -k r -m shift -m ctrl
sleep .5
grim /out/retry.png
key -k Return
sleep .5
grep -qx changed Destination/E.txt
grep -qx E 'Destination/E copy.txt'
test ! -e Source/E.txt
test "$(ls Destination | wc -l)" -eq 4
ctrl z
sleep .5
grep -qx E Source/E.txt
ctrl z
sleep .5
for f in A C; do grep -qx "$f" "Source/$f.txt"; done
sleep .15
go Source
grep -q "Files: Source," /out/Files.log
ctrl 1
select_three
key -k Delete
sleep .6
for f in A C E; do test ! -e "Source/$f.txt"; done
ctrl z
sleep .8
for f in A C E; do grep -qx "$f" "Source/$f.txt"; done
wlrctl toplevel close title:'File Activity'
sleep .4

# Several names in use: one question for all of them, before any work.
point() { echo "$1 $2" >&3; sleep .12; }
press() { point "$1" "$2"; echo down >&3; sleep .08; echo up >&3; sleep .4; }
mkdir -p Batch In
for f in 1 2 3 4 5 6 7 8 9; do printf '%s\n' "$f" >"Batch/$f.txt"; done
cp -p Batch/1.txt Batch/2.txt In/
echo different >In/3.txt
sleep .8    # Files hears about a new folder a moment later.
go Batch
ctrl a
ctrl c
go In
ctrl v
sleep .6
grim /out/batch.png
grep -Fq 'FilesConflict: 3 of 9 names are already in use' /out/Files.log
test ! -e In/4.txt
if wlrctl toplevel find title:'File Activity'; then exit 1; fi
# File Activity opens on request and lists what waits. Review brings the
# question to that window, where it can be answered.
key -M ctrl -M shift -k a -m shift -m ctrl
sleep .5
grim /out/activity-waiting.png
wlrctl toplevel find title:'File Activity' state:active
press 994 698   # Review…
grim /out/activity-review.png
test "$(grep -c 'FilesConflict: 3 of 9 names' /out/Files.log)" -eq 2
test ! -e In/4.txt
key -k Return   # Keep Both for all three
sleep .8
for f in 1 2 3; do test -f "In/$f copy.txt"; done
for f in 4 5 6 7 8 9; do test -f "In/$f.txt"; done
grep -qx different In/3.txt
grep -Fq 'Paste   ·   9 complete, 0 failed, 0 skipped' /out/Files.log
# Change appearance the way Settings does, so the compositor's title bar follows.
lumen theme dark
key -M ctrl -M shift -k a -m shift -m ctrl
sleep .6
grim /out/activity-dark.png
grep -Fq '<name>LumenStep-Dark</name>' "$XDG_RUNTIME_DIR/input-config/rc.xml"
lumen theme light
wlrctl toplevel close title:'File Activity'
sleep .5
wlrctl toplevel focus app_id:LumenFiles title:Files
sleep .4

# Review Each asks in turn, Back returns to the last answer, and nothing
# changes until the last question is answered. An item of the same size and
# date defaults to Skip.
ctrl v
sleep .6
grep -Fq 'FilesConflict: 9 names are already in use' /out/Files.log
grim /out/batch-same.png
# Closing File Activity while it holds the question returns it to this window.
key -M ctrl -M shift -k a -m shift -m ctrl
sleep .5
press 994 698   # Review…
test "$(grep -c 'FilesConflict: 9 names' /out/Files.log)" -eq 2
wlrctl toplevel close title:'File Activity'
sleep .5
test "$(grep -c 'FilesConflict: 9 names' /out/Files.log)" -eq 3
test ! -e 'In/3 copy 2.txt'
wlrctl toplevel focus app_id:LumenFiles title:Files
sleep .4
key -k Tab
key -k Tab
key -k space    # Review Each
grim /out/review-each.png
key -k Return   # 1 is the same: Skip
key -k Return   # 2 is the same: Skip
key -k Return   # 3 differs: Keep Both
key -k Tab
key -k Tab
key -k space    # Back from 4 to 3
grim /out/review-back.png
key -k Return   # 3 again: Keep Both
for _ in 4 5 6 7 8; do key -k Return; done   # the same: Skip
test ! -e 'In/3 copy 2.txt'
key -k Return   # 9 is the same: Skip
sleep .8
test -f 'In/3 copy 2.txt'
for f in 1 2 4 5 6 7 8 9; do test ! -e "In/$f copy 2.txt"; done
test ! -e 'In/4 copy.txt'
grep -Fq 'Paste   ·   1 complete, 0 failed, 8 skipped' /out/Files.log

# A conflict the worker meets offers to settle the later ones the same way.
mkdir -p Zips/X Zips/Y
python3 - <<'PY'
import zipfile
for name in 'XY':
    with zipfile.ZipFile(f'/tmp/Studio/Zips/{name}.zip', 'w') as z:
        z.writestr(f'{name}/note.txt', name)
PY
sleep .8
go Zips
key -k Home
key -k Down -k Down
key -M shift -k Down -m shift
before=$(grep -c 'FilesConflict:' /out/Files.log)
ctrl u
sleep .8
grim /out/running-conflict.png
key -k Tab
key -k Tab
key -k space    # Do the same for other name conflicts
grim /out/running-option.png
key -k Return   # Keep Both
sleep 1
test "$(grep -c 'FilesConflict:' /out/Files.log)" -eq $((before + 1))
test -f 'Zips/X copy/note.txt'
test -f 'Zips/Y copy/note.txt'

# A sidebar entry takes Paste and Copy without being opened first.
point 320 383   # Notes
echo rdown >&3; sleep .08; echo rup >&3; sleep .5
grim /out/sidebar-menu.png
press 401 540   # Paste Into Folder
sleep .6
for f in 1 5 9; do test -f "Notes/$f.txt"; done
grep -F "items, query" /out/Files.log | tail -1 | grep -Fq "Files: Zips,"
point 320 383
echo rdown >&3; sleep .08; echo rup >&3; sleep .5
press 363 508   # Copy
grep -Fq 'FilesClipboard: copy 1 (Notes)' /out/Files.log

# A drag that rests on a sidebar entry opens it, and the drop lands inside.
# Resting on a folder in the list does the same.
hold_drag() {
    point "$1" "$2"
    echo down >&3; sleep .15
    point "$(($1+15))" "$2"
    point "$(($1+28))" "$2"
    point "$3" "$4"
    point "$(($3+3))" "$4"
    sleep 1.2
    if [[ -n ${5:-} ]]; then grim "/out/$5.png"; fi
    point 700 600
    point 703 600
    sleep .3
    echo up >&3; sleep .8
}
hold_drag 750 508 320 315 spring-sidebar   # X.zip onto Projects
grep -Fq 'FilesSpring: /tmp/Studio/Projects' /out/Files.log
test -f Projects/X.zip
test ! -e Zips/X.zip
hold_drag 750 379 750 336 spring-folder    # X.zip onto Fieldwork
grep -Fq 'FilesSpring: /tmp/Studio/Projects/Fieldwork' /out/Files.log
test -f Projects/Fieldwork/X.zip
test ! -e Projects/X.zip

go ''
key -k Home
key -M ctrl -M alt -k n -m alt -m ctrl
sleep 1.35
grim /out/beside.png
grep -Fq 'FilesBeside: window' /out/Files.log
if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo 'Verified native A/C/E, clipboard ownership, name conflicts, File Activity, retry, Undo, Trash, sidebar Paste, spring-loaded drags and Open Beside' >/out/passed
