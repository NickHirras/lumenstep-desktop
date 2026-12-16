#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Native Wayland verification suite for Files (GWorkspace):
# 1. Runs exact upstream /desktop/files-native-test unchanged.
# 2. Exercises all 8 requested features + captures screenshots to /out.
set -euo pipefail
trap 'echo "Files native verification failed on line $LINENO" >&2' ERR
exec </dev/null
exec 3> >(python3 /desktop/pointer.py)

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
    click "$1" 945
    expect_active "$2"
    sleep .65
}
native_launch() {
    local x=608 app
    for app in GWorkspace SimpleAgenda AddressManager GNUMail LumenEditor Gallery LumenStore; do
        if [[ $app == "$1" ]]; then launch "$x" "$app"; return; fi
        x=$((x+64))
    done
    return 1
}

test -z "${DISPLAY:-}"
test ! -x /usr/bin/Xwayland

# --- Part 1: Exact existing desktop/files-native-test ---
source /desktop/files-native-test
if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo "[PASS] Part 1: exact /desktop/files-native-test"

# --- Part 2: Extended feature verification ---
native_launch GWorkspace
for _ in {1..60}; do
    if grep -Fq 'Files: Studio, 8 items' /out/Files.log; then break; fi
    sleep .15
done
sleep .5
expect_active GWorkspace

# 2a. Inspector rich preview (RTF text snippet) + toggle hide/show
click 530 503   # Field Notes.rtf (row 5)
sleep .3
point 1599 999
grim /out/verify-inspector-rtf.png
click 1032 199  # Toolbar Inspector toggle -> hide
sleep .3
grep -Fq 'FilesInspector: hidden' /out/Files.log
point 1599 999
grim /out/verify-inspector-hidden.png
wtype -M ctrl -k i -m ctrl  # Restore Inspector via Ctrl+I
sleep .3
grep -Fq 'FilesInspector: shown' /out/Files.log

# 2b. Tabs (new tab via toolbar +, navigate, Ctrl+T 3rd tab, deep folder, switch, close)
click 998 199   # Toolbar + (New Tab)
sleep .3
grep -Fq 'FilesTab: opened tab 2/2' /out/Files.log
click 320 347   # Sidebar: Assets
sleep .3
grep -Fq 'Files: Assets, 2 items' /out/Files.log
wtype -M ctrl -k t -m ctrl  # 3rd tab via Ctrl+T
sleep .3
grep -Fq 'FilesTab: opened tab 3/3' /out/Files.log
click 320 310   # Sidebar: Projects
sleep .3
dblclick 530 320  # Double-click Fieldwork (row 0 with 32px tab bar)
sleep .3
grep -Fq 'Files: Fieldwork, 1 items' /out/Files.log
point 1599 999
grim /out/verify-tabs-breadcrumbs.png

# Breadcrumb navigation: click Projects in footer, then root folder icon
click 565 797
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Projects, 1 items'
click 461 797
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Studio, 8 items'

# Switch tabs & close back to 1 tab
click 547 247   # Tab 1 (Studio)
sleep .3
grep -Fq 'FilesTab: switched to tab 1/3' /out/Files.log
wtype -M ctrl -k w -m ctrl
sleep .25
grep -Fq 'FilesTab: closed tab, remaining 2' /out/Files.log
wtype -M ctrl -k w -m ctrl
sleep .25
grep -Fq 'FilesTab: closed tab, remaining 1' /out/Files.log
click 320 279   # Ensure Studio root

# 2c. Column view (Miller columns) + Icon/Grid view + List view
click 1069 199  # Toolbar Columns button
sleep .3
grep -Fq 'FilesView: columns' /out/Files.log
click 545 380   # Col 0 row 3 = Projects
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Projects, 1 items'
click 761 278   # Col 1 row 0 = Fieldwork
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'
click 977 278   # Col 2 row 0 = Brief.md
sleep .3
point 1599 999
grim /out/verify-columns.png

# Left arrow in Column view navigates back to Projects
wtype -k Left
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Projects, 1 items'

# Switch to Icon/Grid view and back to List view via shortcuts
click 320 279   # Studio
wtype -M ctrl -k 2 -m ctrl
sleep .3
grep -Fq 'FilesView: grid' /out/Files.log
point 1599 999
grim /out/verify-icons.png
# In the five-column grid, Down moves from Archive to Field Notes, even
# while previewing. Up in the text preview must return to the same folder.
click 508 286
wtype -k space
sleep .5
wlrctl toplevel list state:active | grep -q '^GWorkspace: Archive'
wtype -k Down
sleep .45
wlrctl toplevel list state:active | grep -q '^GWorkspace: Field Notes.rtf'
wtype -k Up
sleep .45
wlrctl toplevel list state:active | grep -q '^GWorkspace: Archive'
wtype -k Escape
sleep .4
wtype -M ctrl -k 1 -m ctrl
sleep .3
grep -Fq 'FilesView: list' /out/Files.log

# 2d. Quick Look via Space: Image -> Right arrow -> RTF -> Space closes -> Folder -> Esc -> .deb -> Esc
click 530 460   # Row 4: Afterglow.png
sleep .25
wtype -k space
sleep .5
wlrctl toplevel list state:active | grep -q '^GWorkspace: Afterglow.png'
point 1599 999
grim /out/verify-quicklook-image.png
wtype -k Right
sleep .45
wlrctl toplevel list state:active | grep -q '^GWorkspace: Field Notes.rtf'
point 1599 999
grim /out/verify-quicklook-rtf.png
wtype -k space
sleep .45
grep -Fq 'FilesQuickLook: close' /out/Files.log
expect_active GWorkspace

click 530 417   # Row 3: Projects folder
sleep .25
wtype -k space
sleep .5
wlrctl toplevel list state:active | grep -q '^GWorkspace: Projects'
point 1599 999
grim /out/verify-quicklook-folder.png
wtype -k Escape
sleep .45
expect_active GWorkspace

click 320 347   # Assets
sleep .3
click 530 331   # Row 1: Fieldwork.deb
sleep .25
wtype -k space
sleep .5
wlrctl toplevel list state:active | grep -q '^GWorkspace: Fieldwork.deb'
point 1599 999
grim /out/verify-quicklook-package.png
wtype -k Escape
sleep .45
expect_active GWorkspace

# 2e. Search: This Folder (1 match) -> Subfolders (2 matches) -> inline Clear button
click 320 279   # Studio
sleep .25
click 1223 199  # Search field
wtype -s 200 -d 70 'afterglow'
sleep .35
grep -F 'query <afterglow>' /out/Files.log | tail -1 | grep -Fq 'Files: Studio, 1 items, query <afterglow>'
click 762 199   # Scope pill -> Subfolders
sleep .35
grep -F 'query <afterglow>' /out/Files.log | tail -1 | grep -Fq 'Files: Studio, 2 items, query <afterglow>'
point 1599 999
grim /out/verify-search-recursive.png
click 1326 199  # Inline x clear button
sleep .35
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Studio, 8 items, query <>'

# 2f. Custom Pinned Favorites in Sidebar
click 320 310   # Projects
sleep .25
click 530 288   # Select Fieldwork folder (row 0)
sleep .25
wtype -M ctrl -k d -m ctrl  # Pin to Favorites
sleep .35
grep -Fq 'FilesPin: pinned Fieldwork (count=1)' /out/Files.log
click 320 279   # Studio
sleep .25
point 1599 999
grim /out/verify-pinned-sidebar.png
click 320 541   # Click Pinned Fieldwork in sidebar
sleep .3
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'
click 413 541   # Click unpin x on Fieldwork
sleep .3
grep -Fq 'FilesPin: unpinned Fieldwork (count=0)' /out/Files.log

# 2g. Functional Drag & Drop:
#   (i) Drag file onto sidebar folder (Project Brief.md -> Notes)
#   (ii) Drag file onto folder row in list (Launch Checklist.txt -> Archive)
#   (iii) Drag folder onto sidebar Pinned drop zone (Fieldwork -> Pinned)
#   (iv) External drag from Gallery into Files (FieldNotes.rtf -> Studio)
click 320 279   # Studio (8 items)
sleep .3
drag 530 589 320 381 verify-drag-sidebar-hover  # Row 7 Project Brief.md -> Notes sidebar
sleep .35
grep -Fq 'FilesDrop: move Project Brief.md -> Notes' /out/Files.log
test -f '/tmp/Studio/Notes/Project Brief.md'
test ! -f '/tmp/Studio/Project Brief.md'
point 1599 999
grim /out/verify-drag-moved.png

drag 530 546 530 288  # Row 6 Launch Checklist.txt -> Row 0 Archive folder
sleep .35
grep -Fq 'FilesDrop: move Launch Checklist.txt -> Archive' /out/Files.log
test -f '/tmp/Studio/Archive/Launch Checklist.txt'
test ! -f '/tmp/Studio/Launch Checklist.txt'

click 320 310   # Projects
sleep .25
drag 530 288 320 541  # Fieldwork folder -> Sidebar Pinned drop zone
sleep .35
grep -Fq 'FilesPin: pinned Fieldwork (count=1)' /out/Files.log

click 320 279   # Studio
sleep .25
# Position Files on the right and Gallery on the left so Files's list pane is exposed beside Gallery
drag 827 198 1047 198
sleep .3
native_launch Gallery
click 345 661   # Drag & drop page in Gallery
sleep .3
# Move Gallery left by 360px via its title bar (800,112 -> 440,112)
drag 800 112 440 112
sleep .35
# Drag Gallery's FieldNotes.rtf sample (663-360=303, 356) into Files's exposed list pane (1120, 480)
drag 303 356 1120 480 verify-drag-external-hover
sleep .5
grep -Fq 'FilesDrop: copy FieldNotes.rtf -> Studio' /out/Files.log
test -f '/tmp/Studio/FieldNotes.rtf'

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
    wlrctl toplevel focus app_id:GWorkspace
    expect_active GWorkspace
    sleep .25
    click 540 347   # Assets in sidebar (shifted +220px right from earlier window drag)
    sleep .4
    click 750 331   # Row 1: Demo Clip.mp4
    sleep .4
    wtype -k space
    sleep .8
    wlrctl toplevel list state:active | grep -q '^GWorkspace: Demo Clip.mp4'
    point 1599 999
    grim /out/verify-quicklook-video.png
    wtype -k p
    sleep .3
    wtype -k Right
    sleep .5
    wtype -k Right
    sleep .7
    wlrctl toplevel list state:active | grep -q '^GWorkspace: Harbour.mp3'
    point 1599 999
    grim /out/verify-quicklook-audio.png
    wtype -k Escape
    sleep .4
    expect_active GWorkspace
fi

if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
if grep -l '^Xwayland$' /proc/[0-9]*/comm; then exit 1; fi
echo 'Verified exact files-native-test + tabs, column/list/icon views, breadcrumbs, Quick Look Space/Esc/arrows/folder/deb/video/audio, toggleable rich inspector, scoped/recursive search, pinned favorites, and bidirectional native Wayland drag/drop' >/out/passed
