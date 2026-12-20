#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Only run through run-verify in a disposable headless session.
set -euo pipefail
test -n "${LUMEN_SESSION_TEST:-}"
test -z "${LUMEN_PERSONAL:-}${LUMEN_INSTALLED:-}"
trap 'echo "Files workflow failed on line $LINENO" >&2; grim /out/failure.png' ERR
exec 3> >(python3 /desktop/pointer.py)
echo "608 945" >&3
sleep .25
echo down >&3; sleep .08; echo up >&3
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
for f in A C; do grep -qx "$f" "Destination/$f.txt"; test ! -e "Source/$f.txt"; done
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
go ''
key -k Home
key -M ctrl -M alt -k n -m alt -m ctrl
sleep 1.35
grim /out/beside.png
grep -Fq 'FilesBeside: window' /out/Files.log
if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo 'Verified native A/C/E, clipboard ownership, changed collision, retry, Undo, Trash and Open Beside' >/out/passed
