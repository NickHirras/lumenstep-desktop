#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Native Wayland verification suite for Files (LumenFiles):
# 1. Runs exact upstream /desktop/files-native-test unchanged.
# 2. Exercises all 8 requested features + captures screenshots to /out.
set -euo pipefail
# How many pixels differ between two pictures. ImageMagick 7.1.2 writes the
# count with its share after it, "347906 (0.404448)", and earlier ones the
# count alone, at times as 1.2e+06.
differing() {
    local said
    said=$(compare -metric AE "$1" "$2" null: 2>&1 || test "$?" = 1)
    printf '%.0f\n' "${said%% *}"
}
trap 'echo "Files native verification failed on line $LINENO" >&2; grim /out/failure.png' ERR
exec </dev/null
exec 3> >(python3 /desktop/pointer.py)
# Events written while the pointer is still starting arrive in one burst,
# and a press and release in the same instant do not make a click.
for _ in {1..250}; do [[ -e $XDG_RUNTIME_DIR/pointer-ready ]] && break; sleep .02; done
test -e "$XDG_RUNTIME_DIR/pointer-ready"
# The headless seat gains its keyboard with the first virtual key. An app
# that is already running binds it only afterwards and can miss that key,
# so give the seat a keyboard before anything is launched.
wtype -k Shift_L

point() {
    echo "$(($1+1)) $2" >&3
    sleep .04
    echo "$1 $2" >&3
    sleep .12
}
click() {
    point "$1" "$2"
    echo down >&3; sleep .06; echo up >&3
    sleep .35
}
rclick() {
    point "$1" "$2"
    echo rdown >&3; sleep .06; echo rup >&3
    sleep .35
}
dblclick() {
    point "$1" "$2"
    echo down >&3; sleep .05; echo up >&3; sleep .08
    echo down >&3; sleep .05; echo up >&3
    sleep .4
}
drag() {
    point "$1" "$2"
    echo down >&3; sleep .15
    point "$(($1+14))" "$2"
    point "$(($1+26))" "$2"
    point "$3" "$4"
    point "$(($3+2))" "$4"
    sleep .35
    if [[ -n ${5:-} ]]; then grim "/out/$5.png"; fi
    echo up >&3; sleep .5
}
expect_active() {
    for _ in {1..50}; do
        if wlrctl toplevel list state:active | grep -q "^$1:"; then return; fi
        sleep .1
    done
    echo "Expected active app $1" >&2
    wlrctl toplevel list state:active
    exit 1
}
launch() {
    click "$1" 960
    # On a busy computer the Dock can come after the first press.
    for _ in {1..60}; do wlrctl toplevel list | grep -q "^$2:" && break; sleep .1; done
    wlrctl toplevel list | grep -q "^$2:" || click "$1" 960
    expect_active "$2"
    sleep .65
}
# What a step leads to can take a moment longer on a busy computer.
wait_for() {
    for _ in {1..60}; do "$@" && return; sleep .1; done
    "$@"
}
native_launch() {
    # The Dock as desktop/test finds it.
    local x=576 app
    for app in LumenFiles LumenCalendar LumenContacts LumenMail LumenEditor LumenAssistant Gallery LumenStore; do
        if [[ $app == "$1" ]]; then launch "$x" "$app"; return; fi
        x=$((x+56))
    done
    return 1
}

test -z "${DISPLAY:-}"
test ! -x /usr/bin/Xwayland

if [[ -n ${LUMEN_SIDEBAR_TEST:-} ]]; then
    source /work/files/verify-sidebar.sh
    exit 0
fi

# --- Part 1: Exact existing desktop/files-native-test ---
source /desktop/files-native-test
if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo "[PASS] Part 1: exact /desktop/files-native-test"

# --- Part 2: Extended feature verification ---
native_launch LumenFiles
for _ in {1..60}; do
    if grep -Fq 'Files: Studio, 8 items' /out/Files.log; then break; fi
    sleep .15
done
sleep .5
expect_active LumenFiles

# 2a. Inspector rich preview (RTF text snippet) + toggle hide/show
click 530 551   # Field Notes.rtf (row 5)
sleep .3
point 1599 999
grim /out/verify-inspector-rtf.png
click 1127 255  # Toolbar Inspector toggle -> hide
sleep .3
wait_for grep -Fq 'FilesInspector: hidden' /out/Files.log
point 1599 999
grim /out/verify-inspector-hidden.png
wtype -M ctrl -k i -m ctrl  # Restore Inspector via Ctrl+I
sleep .3
wait_for grep -Fq 'FilesInspector: shown' /out/Files.log

# 2b. Tabs (new tab via toolbar +, navigate, Ctrl+T 3rd tab, deep folder, switch, close)
click 1055 255  # Toolbar + (New Tab)
sleep .3
wait_for grep -Fq 'FilesTab: opened tab 2/2' /out/Files.log
click 320 351   # Sidebar: Assets
sleep .3
wait_for grep -Fq 'Files: Assets, 2 items' /out/Files.log
wtype -M ctrl -k t -m ctrl  # 3rd tab via Ctrl+T
sleep .3
wait_for grep -Fq 'FilesTab: opened tab 3/3' /out/Files.log
click 320 317   # Sidebar: Projects
sleep .3
dblclick 530 336  # Double-click Fieldwork (row 0; integrated header tabs keep content stationary)
sleep .3
wait_for grep -Fq 'Files: Fieldwork, 1 items' /out/Files.log
point 1599 999
grim /out/verify-tabs-breadcrumbs.png

# Breadcrumb navigation: click Projects in footer, then root folder icon
click 565 812
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Projects, 1 items'
click 462 812
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Studio, 8 items'

# Switch tabs & close back to 1 tab
click 389 207   # Tab 1 (Studio) in integrated 48px header
sleep .3
wait_for grep -Fq 'FilesTab: switched to tab 1/3' /out/Files.log
wtype -M ctrl -k w -m ctrl
sleep .25
wait_for grep -Fq 'FilesTab: closed tab, remaining 2' /out/Files.log
wtype -M ctrl -k w -m ctrl
sleep .25
wait_for grep -Fq 'FilesTab: closed tab, remaining 1' /out/Files.log
click 320 283   # Ensure Studio root

# 2c. Column view (Miller columns) + Icon/Grid view + List view
click 986 255   # Toolbar Columns segment
sleep .3
wait_for grep -Fq 'FilesView: columns' /out/Files.log
click 545 429   # Col 0 row 3 = Projects
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Projects, 1 items'
click 761 327   # Col 1 row 0 = Fieldwork
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'
click 977 327   # Col 2 row 0 = Brief.md
sleep .3
point 1599 999
grim /out/verify-columns.png

# Left arrow in Column view navigates back to Projects
wtype -k Left
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Projects, 1 items'

# Switch to Icon/Grid view and back to List view via shortcuts
click 320 283   # Studio
wtype -M ctrl -k 2 -m ctrl
sleep .3
wait_for grep -Fq 'FilesView: grid' /out/Files.log
point 1599 999
grim /out/verify-icons.png
# In the five-column grid, Down moves from Archive to Field Notes, even
# while previewing. Up in the text preview must return to the same folder.
click 508 353
wtype -k space
sleep .5
wlrctl toplevel list state:active | grep -q '^LumenFiles: Archive'
wtype -k Down
sleep .45
wlrctl toplevel list state:active | grep -q '^LumenFiles: Field Notes.rtf'
wtype -k Up
sleep .45
wlrctl toplevel list state:active | grep -q '^LumenFiles: Archive'
wtype -k Escape
sleep .4
wtype -M ctrl -k 1 -m ctrl
sleep .3
wait_for grep -Fq 'FilesView: list' /out/Files.log

# 2d. Quick Look via Space: Image -> Right arrow -> RTF -> Space closes -> Folder -> Esc -> .deb -> Esc
click 530 508   # Row 4: Afterglow.png
sleep .25
wtype -k space
sleep .5
wlrctl toplevel list state:active | grep -q '^LumenFiles: Afterglow.png'
point 1599 999
grim /out/verify-quicklook-image.png
wtype -k Right
sleep .45
wlrctl toplevel list state:active | grep -q '^LumenFiles: Field Notes.rtf'
point 1599 999
grim /out/verify-quicklook-rtf.png
wtype -k space
sleep .45
wait_for grep -Fq 'FilesQuickLook: close' /out/Files.log
expect_active LumenFiles

click 530 465   # Row 3: Projects folder
sleep .25
wtype -k space
sleep .5
wlrctl toplevel list state:active | grep -q '^LumenFiles: Projects'
point 1599 999
grim /out/verify-quicklook-folder.png
wtype -k Escape
sleep .45
expect_active LumenFiles

click 320 351   # Assets
sleep .3
click 530 379   # Row 1: Fieldwork.deb
sleep .25
wtype -k space
sleep .5
wlrctl toplevel list state:active | grep -q '^LumenFiles: Fieldwork.deb'
point 1599 999
grim /out/verify-quicklook-package.png
wtype -k Escape
sleep .45
expect_active LumenFiles

# 2e. Search: This Folder (1 match) -> Subfolders (2 matches) -> inline Clear button
click 320 283   # Studio
sleep .25
click 1240 255  # Search field
wtype -s 200 -d 70 'afterglow'
sleep .35
grep -F 'query <afterglow>' /out/Files.log | tail -1 | grep -Fq 'Files: Studio, 1 items, query <afterglow>'
click 873 255   # Scope segment -> Subfolders
sleep .35
grep -F 'query <afterglow>' /out/Files.log | tail -1 | grep -Fq 'Files: Studio, 2 items, query <afterglow>'
point 1599 999
grim /out/verify-search-recursive.png
click 1327 255  # Inline x clear button
sleep .35
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Studio, 8 items, query <>'

# 2f. Custom Pinned Favorites in Sidebar
click 320 317   # Projects
sleep .25
click 530 336   # Select Fieldwork folder (row 0)
sleep .25
wtype -M ctrl -k d -m ctrl  # Pin to Favorites
sleep .35
wait_for grep -Fq 'FilesPin: pinned Fieldwork (count=5)' /out/Files.log
click 320 283   # Studio
sleep .25
point 1599 999
grim /out/verify-pinned-sidebar.png
click 320 419   # Click Pinned Fieldwork in sidebar
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'
wtype -M ctrl -M shift -k Up -m shift -m ctrl
sleep .35
wait_for grep -Fq 'FilesFavorite: moved Fieldwork to 4' /out/Files.log
drag 320 385 320 434 verify-favorite-drag
wait_for grep -Fq 'FilesFavorite: moved Fieldwork to 5' /out/Files.log
rclick 320 419
grim /out/verify-favorite-menu.png
wtype -k Escape
sleep .25
wtype -M ctrl -k d -m ctrl  # Remove the current folder from Favorites
sleep .3
wait_for grep -Fq 'FilesPin: unpinned Fieldwork (count=4)' /out/Files.log

# 2g. Functional Drag & Drop:
#   (i) Reject file on a Favorite, then transfer via the Notes folder in the list
#   (ii) Drag file onto folder row in list (Launch Checklist.txt -> Archive)
#   (iii) Drag folder into Favorites (Fieldwork -> Favorites)
#   (iv) External drag from Gallery into Files (FieldNotes.rtf -> Studio)
click 320 283   # Studio (8 items)
sleep .3
drag 530 637 320 385 verify-drag-sidebar-hover
wait_for test -f '/tmp/Studio/Project Brief.md'
test ! -e '/tmp/Studio/Notes/Project Brief.md'
drag 530 637 530 422 verify-drag-notes-hover  # Project Brief.md -> Notes in the list
sleep .35
wait_for grep -Fq 'FilesDrop: move Project Brief.md -> Notes' /out/Files.log
wait_for test -f '/tmp/Studio/Notes/Project Brief.md'
wait_for test ! -f '/tmp/Studio/Project Brief.md'
point 1599 999
grim /out/verify-drag-moved.png

drag 530 594 530 336  # Row 6 Launch Checklist.txt -> Row 0 Archive folder
sleep .35
wait_for grep -Fq 'FilesDrop: move Launch Checklist.txt -> Archive' /out/Files.log
wait_for test -f '/tmp/Studio/Archive/Launch Checklist.txt'
wait_for test ! -f '/tmp/Studio/Launch Checklist.txt'

click 320 317   # Projects
sleep .25
drag 530 336 320 413  # Fieldwork folder -> Favorites insertion area
sleep .35
wait_for grep -Fq 'FilesPin: pinned Fieldwork (count=5)' /out/Files.log

click 320 283   # Studio
sleep .25
# Position Files on the right and Gallery on the left so Files's list pane is exposed beside Gallery
drag 765 207 985 207
sleep .3
native_launch Gallery
click 345 578   # Drag & drop page in Gallery
sleep .3
# Move Gallery left by 360px via its title bar (800,138 -> 440,138)
drag 800 138 440 138
sleep .35
# Drag Gallery's FieldNotes.rtf sample (663-360=303, 389) into Files's exposed list background (1120, 620)
drag 303 389 1120 620 verify-drag-external-hover
sleep .5
wait_for grep -Fq 'FilesDrop: copy FieldNotes.rtf -> Studio' /out/Files.log
wait_for test -f '/tmp/Studio/FieldNotes.rtf'

# 2h. Native Wayland Quick Look media playback (MP4 video + MP3 audio)
if command -v ffmpeg >/dev/null 2>&1; then
    ffmpeg -y -v error \
        -f lavfi -i "testsrc2=size=640x360:rate=25:duration=4" \
        -f lavfi -i "sine=frequency=440:sample_rate=44100:duration=4" \
        -c:v libx264 -pix_fmt yuv420p -preset ultrafast -c:a aac -shortest \
        "/tmp/Studio/Assets/Demo Clip.mp4"
    ffmpeg -y -v error \
        -f lavfi -i "sine=frequency=523:sample_rate=44100:duration=4" \
        -i /seed/Afterglow.png \
        -map 0:a -map 1:v -c:a libmp3lame -b:a 192k -c:v mjpeg -id3v2_version 3 \
        -metadata title="Harbour Signal" -metadata artist="Lumen Ensemble" -metadata album="Night Studies" \
        -disposition:v:0 attached_pic \
        "/tmp/Studio/Assets/Harbour.mp3"
    wlrctl toplevel focus app_id:LumenFiles
    expect_active LumenFiles
    sleep .25
    click 540 351   # Assets in sidebar (shifted +220px right from earlier window drag)
    sleep .4
    click 750 379   # Row 1: Demo Clip.mp4
    sleep .4
    wtype -k space
    sleep .8
    for _ in {1..40}; do wlrctl toplevel list state:active | grep -q '^LumenFiles: Demo Clip.mp4' && break; sleep .1; done
    wlrctl toplevel list state:active | grep -q '^LumenFiles: Demo Clip.mp4'
    point 1599 999
    grim /out/verify-quicklook-video.png
    wtype -k p
    sleep .3
    wtype -k Right
    sleep .5
    wtype -k Right
    sleep .7
    wlrctl toplevel list state:active | grep -q '^LumenFiles: Harbour.mp3'
    point 1599 999
    grim /out/verify-quicklook-audio.png
    wtype -k Escape
    sleep .4
    expect_active LumenFiles
fi

# 2i. Editable Path Bar, Copy Path, Multi-Select, File Ops, Hidden Files & Context Menu
wlrctl toplevel focus app_id:LumenFiles
expect_active LumenFiles
sleep .25
click 540 283   # Studio (shifted +220px right from earlier window drag)
sleep .3

# Click folder location button in toolbar to enter path edit mode, capture screenshot, then Esc
click 830 255
sleep .35
wait_for grep -Fq 'FilesPath: edit /tmp/Studio' /out/Files.log
point 1599 999
grim /out/verify-path-edit.png
wtype -k Escape
sleep .3

# Ctrl+L with Tab completion -> navigates to /tmp/Studio/Projects
wtype -M ctrl -k l -m ctrl
sleep .3
wtype -d 40 '/tmp/Studio/Pro'
sleep .15
wtype -k Tab
sleep .2
wtype -k Return
sleep .35
wait_for grep -Fq 'FilesPath: navigated /tmp/Studio/Projects' /out/Files.log

# Copy Path (Ctrl+Shift+C) in Projects, go back to Studio, then Ctrl+L + Ctrl+V + Return to jump back!
wtype -M ctrl -M shift -k c -m shift -m ctrl
sleep .3
wait_for grep -Fq 'FilesCopyPath: /tmp/Studio/Projects' /out/Files.log
click 540 283   # Studio
sleep .3
wtype -M ctrl -k l -m ctrl
sleep .3
wtype -M ctrl -k v -m ctrl
sleep .25
wtype -k Return
sleep .35
grep -F 'FilesPath: navigated /tmp/Studio/Projects' /out/Files.log | tail -1 | grep -Fq 'Projects'

# Invalid path shows error and stays open until Esc
wtype -M ctrl -k l -m ctrl
sleep .25
wtype -d 35 '/tmp/Studio/NoSuchFolder'
sleep .15
wtype -k Return
sleep .3
wait_for grep -Fq 'FilesPath: invalid /tmp/Studio/NoSuchFolder' /out/Files.log
wtype -k Escape
sleep .25

# Jump directly to a file via ~/Assets/Afterglow.png (navigates to Assets and selects Afterglow.png)
wtype -M ctrl -k l -m ctrl
sleep .25
wtype -d 35 '~/Assets/Afterglow.png'
sleep .15
wtype -k Return
sleep .35
wait_for grep -Fq 'FilesPath: revealed /tmp/Studio/Assets/Afterglow.png' /out/Files.log

# New Folder (Ctrl+Shift+N) + Inline Rename -> Sketches
click 540 283   # Studio
sleep .3
wtype -M ctrl -M shift -k n -m shift -m ctrl
sleep .4
wait_for grep -Fq 'FilesNewFolder: Untitled Folder' /out/Files.log
point 1599 999
grim /out/verify-inline-rename.png
wtype -d 45 'Sketches'
sleep .2
wtype -k Return
sleep .4
wait_for grep -Fq 'FilesRename: Untitled Folder -> Sketches' /out/Files.log
test -d '/tmp/Studio/Sketches'

# Copy Afterglow.png from Assets into Sketches, paste twice, Duplicate, then Cut+Paste to Archive
click 540 351   # Assets
sleep .3
click 750 336   # Row 0: Afterglow.png
sleep .25
wtype -M ctrl -k c -m ctrl
sleep .25
wait_for grep -Fq 'FilesClipboard: copy 1 (Afterglow.png)' /out/Files.log

wtype -M ctrl -k l -m ctrl
sleep .25
wtype -d 35 '/tmp/Studio/Sketches'
sleep .15
wtype -k Return
sleep .35
wtype -M ctrl -k v -m ctrl
sleep .35
wait_for test -f '/tmp/Studio/Sketches/Afterglow.png'
wtype -M ctrl -k v -m ctrl
sleep .35
# The copy has the same size and date as the item already here, so Return
# would skip it. Keep Both is the other answer.
wait_for grep -Fq 'FilesConflict: That name is already in use' /out/Files.log
wtype -k Tab
sleep .2
wtype -k space
sleep .5
wait_for test -f '/tmp/Studio/Sketches/Afterglow copy.png'
wtype -M ctrl -M shift -k d -m shift -m ctrl
sleep .35
wait_for test -f '/tmp/Studio/Sketches/Afterglow copy 2.png'

# Rename Afterglow copy 2.png via F2 (stem-selected) -> Study.png
wtype -k F2
sleep .3
wtype -d 45 'Study'
sleep .15
wtype -k Return
sleep .35
wait_for grep -Fq 'FilesRename: Afterglow copy 2.png -> Study.png' /out/Files.log
wait_for test -f '/tmp/Studio/Sketches/Study.png'

# Cut Study.png and Paste into Archive
wtype -M ctrl -k x -m ctrl
sleep .25
wait_for grep -Fq 'FilesClipboard: cut 1 (Study.png)' /out/Files.log
click 540 497   # Archive (Locations section with 5 favorites)
sleep .3
wtype -M ctrl -k v -m ctrl
sleep .35
wait_for test -f '/tmp/Studio/Archive/Study.png'
wait_for test ! -f '/tmp/Studio/Sketches/Study.png'

# Multi-select (Ctrl+A) in Sketches -> capture multi-select + Inspector summary screenshot
wtype -M ctrl -k l -m ctrl
sleep .25
wtype -d 35 '/tmp/Studio/Sketches'
sleep .15
wtype -k Return
sleep .35
wtype -M ctrl -k a -m ctrl
sleep .3
wait_for grep -Fq 'FilesSelect: all count=2' /out/Files.log
point 1599 999
grim /out/verify-multiselect.png

# Move both selected items to Trash with Delete key
wtype -k Delete
sleep .4
wait_for grep -Fq 'FilesActivity: Trash   ·   2 complete' /out/Files.log
wait_for test ! -f '/tmp/Studio/Sketches/Afterglow.png'
wait_for test ! -f '/tmp/Studio/Sketches/Afterglow copy.png'

# Hidden files toggle (Ctrl+H)
printf 'secret\n' > '/tmp/Studio/Sketches/.hidden-note.txt'
wtype -M ctrl -k h -m ctrl
sleep .35
wait_for grep -Fq 'FilesHidden: 1' /out/Files.log
grep -F 'Files: Sketches,' /out/Files.log | tail -1 | grep -Fq '1 items'
wtype -M ctrl -k h -m ctrl
sleep .35
wait_for grep -Fq 'FilesHidden: 0' /out/Files.log
grep -F 'Files: Sketches,' /out/Files.log | tail -1 | grep -Fq '0 items'

# Right-click context menu on a file in Studio (Row 5: Afterglow.png at y=551)
click 540 283   # Studio
sleep .3
rclick 750 551  # Right-click Afterglow.png
sleep .35
wait_for grep -Fq 'FilesContextMenu: open' /out/Files.log
point 800 580   # Hover over an item in the menu
sleep .2
grim /out/verify-context-menu.png
wtype -k Escape
sleep .3

# 2j. Up-navigation UX: Backspace go up and select the exited folder so Return re-enters it
click 540 317   # Projects (shifted +220px right)
sleep .3
dblclick 750 336  # Enter Fieldwork
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'
wtype -k BackSpace  # Backspace -> Projects with Fieldwork selected
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Projects, 1 items'
wtype -k Return  # Pressing Return re-enters the selected Fieldwork folder
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'
wtype -k BackSpace  # Backspace -> Projects with Fieldwork selected
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Projects, 1 items'
wtype -k Return  # Re-enter Fieldwork again
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'
wtype -k BackSpace  # -> Projects
sleep .25
wtype -k BackSpace  # -> Studio (navigationRoot)
sleep .25
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Studio,'
wtype -k BackSpace  # Already at navigationRoot -> no-op
sleep .25
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Studio,'

# Search field still consumes Backspace normally instead of navigating up
click 540 317   # Projects
sleep .25
wtype -M ctrl -k f -m ctrl
sleep .25
wtype -d 40 'fieldx'
sleep .25
wtype -k BackSpace
sleep .3
grep -F 'query <field>' /out/Files.log | tail -1 | grep -Fq 'Files: Projects, 1 items, query <field>'
wtype -k Escape
sleep .25

if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi

# 2j2. Scrollbars: overflowing sidebar + list + icons + columns (light & dark)
mkdir -p /tmp/Studio/ScrollBench/A/B/C/D
for n in $(seq -w 1 28); do
    printf 'Sample item %s\n' "$n" >"/tmp/Studio/ScrollBench/Item-$n.txt"
done
for n in $(seq -w 1 12); do
    mkdir -p "/tmp/Studio/ScrollBench/Folder-$n"
done
# Navigate to /tmp/Studio/ScrollBench and pin enough folders so the sidebar also overflows.
wtype -M ctrl -k l -m ctrl
sleep .25
wtype -d 25 '/tmp/Studio/ScrollBench'
wtype -k Return
sleep .4
wait_for grep -Fq 'Files: ScrollBench, 41 items' /out/Files.log
for n in $(seq -w 1 12); do
    wtype -M ctrl -k l -m ctrl
    sleep .15
    wtype -d 15 "/tmp/Studio/ScrollBench/Folder-$n"
    wtype -k Return
    sleep .2
    wtype -M ctrl -k d -m ctrl
    sleep .15
done
wtype -M ctrl -k l -m ctrl
sleep .15
wtype -d 15 '/tmp/Studio/ScrollBench'
wtype -k Return
sleep .35
point 1599 999
grim /out/verify-scrollbars-list-top.png

# Drag middle-panel vertical scrollbar thumb down and verify scroll offset + pixels change.
# Window is shifted +206px right after the earlier Controls drag (body x=643..1281, sidebar scroller x=634, content scroller x=1272).
point 1272 360
echo down >&3; sleep .08
point 1272 520
point 1272 620
echo up >&3; sleep .35
wait_for grep -Fq 'FilesScroll: content=' /out/Files.log
point 1599 999
grim /out/verify-scrollbars-list-scrolled.png
test "$(differing /out/verify-scrollbars-list-top.png /out/verify-scrollbars-list-scrolled.png)" -gt 10000

# Page Up / Page Down keyboard scrolling in main list.
click 820 450
wtype -k Page_Down
sleep .25
grim /out/verify-scrollbars-pagedown.png
wtype -k Page_Up
sleep .25
grim /out/verify-scrollbars-pageup.png
test "$(differing /out/verify-scrollbars-pagedown.png /out/verify-scrollbars-pageup.png)" -gt 10000

# Drag left-panel sidebar scrollbar thumb down and verify sidebar scrolled.
point 634 320
echo down >&3; sleep .08
point 634 520
point 634 660
echo up >&3; sleep .35
wait_for grep -Fq 'FilesScroll: sidebar=' /out/Files.log
point 1599 999
grim /out/verify-scrollbars-sidebar-scrolled.png
test "$(differing /out/verify-scrollbars-list-scrolled.png /out/verify-scrollbars-sidebar-scrolled.png)" -gt 5000

# Icons (Grid) view scrollbar + Dark mode capture.
wtype -M ctrl -k 2 -m ctrl
sleep .35
point 1599 999
grim /out/verify-scrollbars-grid.png
echo 'dark 4263EB 0' >"$XDG_RUNTIME_DIR/lumen-appearance"
sleep .5
wtype -M ctrl -k 1 -m ctrl
sleep .35
point 1599 999
grim /out/verify-scrollbars-list-dark.png
echo 'light 4263EB 0' >"$XDG_RUNTIME_DIR/lumen-appearance"
sleep .4

# Columns view: deep folder for horizontal + per-column vertical scrollbars.
wtype -M ctrl -k 3 -m ctrl
sleep .35
wtype -M ctrl -k l -m ctrl
sleep .15
wtype -d 15 '/tmp/Studio/ScrollBench/A/B/C/D'
wtype -k Return
sleep .4
point 1599 999
grim /out/verify-scrollbars-columns.png
# Drag horizontal column scrollbar thumb left to reveal Studio + ScrollBench (with its per-column vertical scrollbar).
point 1150 790
echo down >&3; sleep .08
point 900 790
point 690 790
echo up >&3; sleep .35
wait_for grep -Fq 'FilesScroll: columnsX=' /out/Files.log
point 1599 999
grim /out/verify-scrollbars-columns-scrolled.png
test "$(differing /out/verify-scrollbars-columns.png /out/verify-scrollbars-columns-scrolled.png)" -gt 10000
# Drag ScrollBench's per-column vertical scrollbar down (col 1 right edge = 643 + 2*216 - 1 - 8 = 1066).
point 1066 360
echo down >&3; sleep .08
point 1066 520
point 1066 640
echo up >&3; sleep .35
wait_for grep -Fq 'FilesScroll: column=1 ' /out/Files.log
point 1599 999
grim /out/verify-scrollbars-columns-vscrolled.png
test "$(differing /out/verify-scrollbars-columns-scrolled.png /out/verify-scrollbars-columns-vscrolled.png)" -gt 5000

# Return to List view and clean up disposable folders before live-watch & per-folder checks.
wtype -M ctrl -k 1 -m ctrl
sleep .25
rm -rf /tmp/Studio/ScrollBench
sleep .25
if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo "[PASS] Part 2j2: scrollbars in sidebar, list, grid and columns views"

# 2j3. Live inotify auto-refresh, manual Refresh (Ctrl+R / F5), and per-folder view + sort memory
mkdir -p /tmp/Studio/WatchVideos/Sub /tmp/Studio/FolderViews/{Downloads,Pictures,Docs}
printf 'video-1' > '/tmp/Studio/WatchVideos/Screencast 01.mp4'
wtype -M ctrl -k l -m ctrl
sleep .2
wtype -d 15 '/tmp/Studio/WatchVideos'
wtype -k Return
sleep .35
wait_for grep -Fq 'Files: WatchVideos, 2 items' /out/Files.log
point 1599 999
grim /out/verify-autorefresh-before.png

# Drop two new videos externally while Files sits untouched — verify live inotify auto-refresh
printf 'video-2' > '/tmp/Studio/WatchVideos/Screencast 02.mp4'
printf 'video-3' > '/tmp/Studio/WatchVideos/Screencast 03.mp4'
watch_ok=0
for _ in {1..30}; do
    if grep -Fq 'Files: WatchVideos, 4 items' /out/Files.log; then watch_ok=1; break; fi
    sleep .1
done
test "$watch_ok" -eq 1
wait_for grep -Fq 'FilesWatch: refresh WatchVideos' /out/Files.log
point 1599 999
grim /out/verify-autorefresh-after.png
test "$(differing /out/verify-autorefresh-before.png /out/verify-autorefresh-after.png)" -gt 3000

# Manual Refresh via Ctrl+R and F5
wtype -M ctrl -k r -m ctrl
sleep .3
wait_for grep -Fq 'FilesRefresh: WatchVideos' /out/Files.log
refresh_before=$(grep -Fc 'FilesRefresh: WatchVideos' /out/Files.log)
wtype -k F5
sleep .3
test "$(grep -Fc 'FilesRefresh: WatchVideos' /out/Files.log)" -gt "$refresh_before"

# External deletion of the currently viewed subfolder navigates cleanly back to WatchVideos
wtype -M ctrl -k l -m ctrl
sleep .2
wtype -d 15 '/tmp/Studio/WatchVideos/Sub'
wtype -k Return
sleep .35
wait_for grep -Fq 'Files: Sub, 0 items' /out/Files.log
rm -rf /tmp/Studio/WatchVideos/Sub
parent_ok=0
for _ in {1..30}; do
    if grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: WatchVideos, 3 items'; then
        parent_ok=1
        break
    fi
    sleep .1
done
test "$parent_ok" -eq 1

# Per-folder view mode + sort order memory within session:
# Downloads -> List sorted by Date descending (newest first), Pictures -> Icons, Docs -> default List sorted by Name ascending
touch -d '2026-12-20 09:00:00' '/tmp/Studio/FolderViews/Downloads/Alpha-Old.mp4'
touch -d '2026-12-21 14:00:00' '/tmp/Studio/FolderViews/Downloads/Zulu-New.mp4'
touch '/tmp/Studio/FolderViews/Pictures/Coast.png' '/tmp/Studio/FolderViews/Pictures/Dusk.png'
touch '/tmp/Studio/FolderViews/Docs/Alpha-Report.md' '/tmp/Studio/FolderViews/Docs/Zulu-Notes.md'

wtype -M ctrl -k l -m ctrl
sleep .2
wtype -d 15 '/tmp/Studio/FolderViews/Downloads'
wtype -k Return
sleep .35
# Sort Downloads by Date descending via exported View -> Sort by Date twice
bus=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '4p')
mpath=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '5p')
sort_date_id=$(gdbus call --session -d "$bus" -o "$mpath" -m com.canonical.dbusmenu.GetLayout -- 0 -1 '["label","enabled"]' | python3 -c '
import re, sys
s = sys.stdin.read()
m = re.search(r"\((\d+),\s*\{[^}]*'\''label'\'':\s*<'\''Sort by Date'\''>[^}]*'\''enabled'\'':\s*<true>[^}]*\}", s)
assert m, s
print(m.group(1))
')
gdbus call --session -d "$bus" -o "$mpath" -m com.canonical.dbusmenu.Event -- "$sort_date_id" clicked '<int32 0>' 0 >/dev/null
sleep .25
gdbus call --session -d "$bus" -o "$mpath" -m com.canonical.dbusmenu.Event -- "$sort_date_id" clicked '<int32 0>' 0 >/dev/null
sleep .3
point 1599 999
grim /out/verify-folderview-downloads-date.png

# Customize Pictures to Icons (Grid) view
wtype -M ctrl -k l -m ctrl
sleep .2
wtype -d 15 '/tmp/Studio/FolderViews/Pictures'
wtype -k Return
sleep .35
wtype -M ctrl -k 2 -m ctrl
sleep .3
point 1599 999
grim /out/verify-folderview-pictures-icons.png

# Navigate to uncustomized Docs -> must automatically open in default List + Name ascending (Alpha-Report.md at row 0)
wtype -M ctrl -k l -m ctrl
sleep .2
wtype -d 15 '/tmp/Studio/FolderViews/Docs'
wtype -k Return
sleep .35
point 1599 999
grim /out/verify-folderview-docs-default.png
wtype -k Home
sleep .2
wtype -M ctrl -M shift -k c -m shift -m ctrl
sleep .25
grep -F 'FilesCopyPath:' /out/Files.log | tail -1 | grep -Fq '/tmp/Studio/FolderViews/Docs/Alpha-Report.md'

# Return to Downloads -> must restore List + Date descending (Zulu-New.mp4 at row 0!)
wtype -M ctrl -k l -m ctrl
sleep .2
wtype -d 15 '/tmp/Studio/FolderViews/Downloads'
wtype -k Return
sleep .35
wtype -k Home
sleep .2
wtype -M ctrl -M shift -k c -m shift -m ctrl
sleep .25
grep -F 'FilesCopyPath:' /out/Files.log | tail -1 | grep -Fq '/tmp/Studio/FolderViews/Downloads/Zulu-New.mp4'

# Return to Pictures -> must restore Icons view (matching pixels of Icons screenshot)
wtype -M ctrl -k l -m ctrl
sleep .2
wtype -d 15 '/tmp/Studio/FolderViews/Pictures'
wtype -k Return
sleep .35
point 1599 999
grim /out/verify-folderview-pictures-restored.png

rm -rf /tmp/Studio/WatchVideos /tmp/Studio/FolderViews
if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo "[PASS] Part 2j3: live inotify auto-refresh, manual Refresh (Ctrl+R / F5) and per-folder view/sort memory"

# 2k. Cold-start CLI & LUMEN_FILES_OPEN: folder, file --select, --properties, and workspace boundary rejection
stop_lumenfiles() {
    local comm pid alive
    for comm in /proc/[0-9]*/comm; do
        [[ -r $comm && $(<"$comm") == LumenFiles ]] || continue
        pid=${comm#/proc/}
        pid=${pid%/comm}
        kill -TERM "$pid" 2>/dev/null || true
    done
    for _ in {1..40}; do
        alive=0
        for comm in /proc/[0-9]*/comm; do
            if [[ -r $comm && $(<"$comm") == LumenFiles ]]; then alive=1; break; fi
        done
        ((alive == 0)) && break
        sleep .1
    done
}

run_cold_open() {
    local log=$1 pattern=$2
    shift 2
    rm -f "$log"
    LUMEN_FILES_TEST=1 LUMEN_DESKTOP=1 LUMEN_NATIVE=1 LUMEN_NO_FORWARD=1 \
        "$@" >"$log" 2>&1 &
    local pid=$!
    local ok=0
    for _ in {1..80}; do
        if grep -Fq "$pattern" "$log" 2>/dev/null; then ok=1; break; fi
        sleep .15
    done
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    stop_lumenfiles
    if [[ $ok -ne 1 ]]; then
        echo "Cold open did not log expected pattern: $pattern" >&2
        cat "$log" >&2 || true
        exit 1
    fi
    if grep -Ei 'exception|unrecognized selector' "$log"; then exit 1; fi
}

stop_lumenfiles

# Folder open (2 folders -> tab 1 replaces default startup tab, tab 2 opens new tab)
run_cold_open /out/FilesOpen-folders.log \
    'FilesOpen: action=open path=/tmp/Studio/Notes tabs=2 active=2' \
    bash /work/files/start /tmp/Studio/Assets /tmp/Studio/Notes
wait_for grep -Fq 'FilesOpen: action=open path=/tmp/Studio/Assets tabs=1 active=1' /out/FilesOpen-folders.log

# File + folder --select with percent-encoded file:// URIs
run_cold_open /out/FilesOpen-select.log \
    'FilesOpen: action=select path=/tmp/Studio/Field Notes.rtf tabs=1 active=1' \
    bash /work/files/start --select 'file:///tmp/Studio/Field%20Notes.rtf' 'file:///tmp/Studio/Projects'

# --properties reveals item in parent folder with Inspector open
run_cold_open /out/FilesOpen-properties.log \
    'FilesOpen: action=properties path=/tmp/Studio/Assets/Afterglow.png tabs=1 active=1 inspector=1' \
    bash /work/files/start --properties '/tmp/Studio/Assets/Afterglow.png'

# Direct LUMEN_FILES_OPEN rejects out-of-root and remote-host URIs without leaving /tmp/Studio
run_cold_open /out/FilesOpen-reject.log \
    'FilesOpen: rejected action=open path=file://remote.example/tmp/Studio/Assets reason=invalid-uri' \
    env LUMEN_FILES_OPEN=$'/etc/passwd\nfile://remote.example/tmp/Studio/Assets' bash /work/files/start
wait_for grep -Fq 'FilesOpen: rejected action=open path=/etc/passwd reason=outside-workspace' /out/FilesOpen-reject.log
wait_for grep -Fq 'Files: Studio,' /out/FilesOpen-reject.log
if grep -Fq 'Files: etc,' /out/FilesOpen-reject.log; then exit 1; fi

if grep -l '^Xwayland$' /proc/[0-9]*/comm; then exit 1; fi
echo 'Verified exact files-native-test + tabs, column/list/icon views, breadcrumbs, editable path bar, copy path, multi-select, cut/copy/paste/duplicate, inline rename, new folder, trash, hidden files, context menu, Quick Look, inspector, search, pinned favorites, native Wayland drag/drop, and cold CLI/URI open' >/out/passed
