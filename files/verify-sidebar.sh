# SPDX-License-Identifier: GPL-2.0-or-later
# Sourced by verify-native.sh in a fresh, disposable native session.
test "${LUMEN_SESSION_TEST:-}" = 1
test -z "${LUMEN_PERSONAL:-}${LUMEN_INSTALLED:-}"
trap 'echo "Files sidebar failed on line $LINENO" >&2; grim /out/failure.png' ERR
native_launch GWorkspace
for _ in {1..80}; do
    if grep -qs 'Files: Studio, 8 items' /out/Files.log; then break; fi
    sleep .1
done
sleep 1
cd /tmp/Studio
mkdir -p Android/Sdk Documents
echo sample > Android/Sdk/example
click 320 330
click 320 296
grep -Fq 'Files: Studio, 10 items' /out/Files.log
click 530 432
wtype -M ctrl -k d -m ctrl
sleep .4
grep -Fq 'FilesPin: pinned Documents (count=5)' /out/Files.log

# Count high-contrast pixels inside the two names, away from the icons,
# focus ring and pointer. This catches a clipped line as well as pale text.
check_names() {
    local image=$1 mode=$2 box
    # The filled folder pocket must remain visible even with a black
    # accent in dark mode or a white accent in light mode.
    convert "$image" -crop 12x4+468+306 -colorspace gray -format '%[fx:mean]' info: |
        awk -v mode="$mode" '{exit !(mode == "dark" ? $1 > .30 : $1 < .70)}'
    for box in 52x18+291+286 65x18+497+294; do
        convert "$image" -crop "$box" -colorspace gray -threshold 50% -format '%[fx:mean]' info: |
            awk -v mode="$mode" '{exit !(mode == "dark" ? $1 > .05 && $1 < .5 : $1 < .95 && $1 > .5)}'
    done
}
for mode in light dark; do
    if [[ $mode == light ]]; then accent=FFFFFF; else accent=000000; fi
    echo "$mode $accent 1" >"$XDG_RUNTIME_DIR/lumen-appearance"
    sleep .5
    click 530 302
    point 384 296
    grim "/out/$mode.png"
    check_names "/out/$mode.png" "$mode"
    click 1230 214
    grim "/out/$mode-search.png"
    check_names "/out/$mode-search.png" "$mode"
    wtype -k Escape
    sleep .3
done
echo 'light 1766D8 1' >"$XDG_RUNTIME_DIR/lumen-appearance"
sleep .5

# A mixed selection cannot transfer the file or bookmark just the folder.
click 530 302
wtype -M ctrl -k End -k space -m ctrl
sleep .35
drag 530 302 320 431 mixed
if grep -q 'FilesPin: pinned Android' /out/Files.log; then exit 1; fi

# Drag onto Documents itself, then re-drop the same folder at the end.
# Both drops are shortcut-only, with exactly one Android.
click 530 302
drag 530 302 320 431 add
grep -Fq 'FilesPin: pinned Android (count=6)' /out/Files.log
grim /out/added.png
click 320 431
grep -Fq 'Files: Android, 1 items' /out/Files.log
click 320 296
drag 530 302 320 489 reorder
click 320 467
grep 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Android, 1 items'
# Keyboard and pointer reorder operate on the same identity. Esc cancels.
wtype -M ctrl -M shift -k Up -m shift -m ctrl
sleep .35
grep -Fq 'FilesFavorite: moved Android to 5' /out/Files.log
point 320 431
echo down >&3
point 320 296
wtype -k Escape
sleep .25
echo up >&3
sleep .4
drag 320 431 320 489 shortcut
grep -Fq 'FilesFavorite: moved Android to 6' /out/Files.log
click 320 296
drag 530 689 320 431 rejected
test -f 'Project Brief.md'
test ! -e 'Documents/Project Brief.md'
test ! -e Documents/Android
grep -qx sample Android/Sdk/example
if grep -Eq 'Files(Activity|Drop):|exception|unrecognized selector' /out/Files.log; then exit 1; fi

# A content row still accepts the same folder. Its file URI ends in "/".
drag 530 302 530 432 move
grep -Fq 'FilesDrop: move Android -> Documents' /out/Files.log
grep -qx sample Documents/Android/Sdk/example
test ! -e Android
grim /out/moved.png
wtype -M ctrl -k z -m ctrl
sleep .8
grep -qx sample Android/Sdk/example
test ! -e Documents/Android
# A multi-folder offer adds both in order while retaining an existing pin.
click 530 302
wtype -M shift -k Down -m shift
sleep .3
drag 530 302 320 263 group
click 320 296
grep 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Android, 1 items'
click 320 330
grep 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Archive, 1 items'
grep -qx sample Android/Sdk/example
click 320 364   # Studio is now third

# Hold the pointer still over a content row. Ctrl must change the visible
# action immediately in both directions, even without a motion event.
point 530 302
echo down >&3
sleep .15
point 549 302
point 570 302
point 530 432
sleep .4
grim /out/stationary-move.png
wtype -M ctrl -s 1350 -m ctrl &
ctrl=$!
sleep .5
grim /out/stationary-copy.png
wait "$ctrl"
sleep .4
grim /out/stationary-released.png
footer() { convert "$1" -crop 220x24+1120+800 +repage -format '%#' info:; }
test "$(footer /out/stationary-move.png)" != "$(footer /out/stationary-copy.png)"
test "$(footer /out/stationary-move.png)" = "$(footer /out/stationary-released.png)"
# The operation committed with Ctrl held must keep the original.
wtype -M ctrl -s 1350 -m ctrl &
ctrl=$!
sleep .5
echo up >&3
wait "$ctrl"
grep -Fq 'FilesDrop: copy Android -> Documents' /out/Files.log
grep -qx sample Documents/Android/Sdk/example
grep -qx sample Android/Sdk/example
if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo 'Verified active names, Favorites insertion, reorder, rejection, move, Undo and stationary Ctrl copy' >/out/passed
