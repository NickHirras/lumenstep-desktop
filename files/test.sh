#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
# How many pixels differ between two pictures. ImageMagick 7.1.2 writes the
# count with its share after it, "347906 (0.404448)", and earlier ones the
# count alone, at times as 1.2e+06.
differing() {
    local said
    said=$(compare -metric AE "$1" "$2" null: 2>&1 || test "$?" = 1)
    printf '%.0f\n' "${said%% *}"
}
cd /out
export XDG_RUNTIME_DIR=$(mktemp -d)
bash /demo/start >run.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
win=$(timeout 18 xdotool search --sync --onlyvisible --name '^Files$' | head -1)
xdotool windowfocus "$win" sleep .5
grep -q 'Lumen.theme/Lumen' "/proc/$pid/maps"
grep -q 'LumenFiles.app/LumenFiles' "/proc/$pid/maps"
import -window "$win" main.png
# Startup stays within the sample workspace and presents one visible window.
grep -Fq 'Files: Studio, 8 items, query <>' run.log
test "$(xdotool search --onlyvisible --name '^Files$' | wc -l)" -eq 1
# A Quick Look window from before is destroyed as the next one opens. When that
# happens while xdotool walks the X tree, xdotool ends with BadWindow, so look again.
find_window() {
    local candidate
    for _ in {1..40}; do
        if candidate=$(xdotool search --onlyvisible --name "$1" 2>/dev/null | head -1) && [[ -n $candidate ]] &&
           xdotool getwindowname "$candidate" >/dev/null 2>&1; then
            echo "$candidate"
            return
        fi
        sleep .2
    done
    echo "No window named $1" >&2
    return 1
}

click() {
    xdotool mousemove --window "$win" "$1" "$2" sleep .12 mousedown 1 sleep .15 mouseup 1 sleep .35
}
# Exercise zoom independently of the longer Files walkthrough.
if [[ -n ${LUMEN_FILES_ZOOM_ONLY:-} ]]; then
    xdotool key ctrl+2 sleep .4
    click 250 150
    import -window "$win" grid-before.png
    xdotool key --delay 80 ctrl+equal sleep .3
    grep -Fq 'FilesZoom: grid 110%' run.log
    import -window "$win" grid-zoom.png
    test "$(differing grid-before.png grid-zoom.png)" -gt 2000
    xdotool mousemove --window "$win" 80 200 keydown ctrl click 4 keyup ctrl sleep .25
    test "$(grep -Fc 'FilesZoom: grid' run.log)" -eq 1
    xdotool mousemove --window "$win" 600 180 keydown ctrl click 4 keyup ctrl sleep .3
    grep -Fq 'FilesZoom: grid 121%' run.log
    xdotool key space
    look=$(find_window '^Archive$')
    xdotool windowfocus "$look" key Escape sleep .3
    xdotool windowfocus "$win" key ctrl+minus sleep .25 key ctrl+0 sleep .25
    grep -F 'FilesZoom: grid' run.log | tail -1 | grep -Fq '100%'

    xdotool key ctrl+1 sleep .3
    grid_changes=$(grep -Fc 'FilesZoom: grid' run.log)
    xdotool key ctrl+equal sleep .25
    test "$(grep -Fc 'FilesZoom: grid' run.log)" -eq "$grid_changes"
    xdotool key --delay 80 Home Down Down Down Down space
    look=$(find_window '^Afterglow.png$')
    xdotool windowfocus "$look" sleep .3
    import -window "$look" picture-fit.png
    xdotool key --delay 80 ctrl+equal sleep .3
    grep -Fq 'FilesZoom: picture' run.log
    import -window "$look" picture-zoom.png
    test "$(differing picture-fit.png picture-zoom.png)" -gt 2000
    xdotool key ctrl+0 sleep .3
    grep -F 'FilesZoom: picture' run.log | tail -1 | grep -Fq '100%'
    xdotool key ctrl+9 sleep .3
    import -window "$look" picture-refit.png
    convert picture-fit.png -gravity center -crop 100%x80%+0+0 +repage picture-fit-body.png
    convert picture-refit.png -gravity center -crop 100%x80%+0+0 +repage picture-refit-body.png
    test "$(differing picture-fit-body.png picture-refit-body.png)" -lt 150
    xdotool key Escape sleep .3

    xdotool windowfocus "$win" key --delay 80 End space
    look=$(find_window '^Project Brief.md$')
    xdotool windowfocus "$look" sleep .3
    import -window "$look" markdown-before.png
    xdotool key --delay 80 ctrl+equal sleep .3
    grep -Fq 'FilesZoom: text 110%' run.log
    import -window "$look" markdown-zoom.png
    test "$(differing markdown-before.png markdown-zoom.png)" -gt 2000
    xdotool key ctrl+0 sleep .3
    grep -F 'FilesZoom: text' run.log | tail -1 | grep -Fq '100%'
    xdotool key Escape
    echo 'Files zoom passed'
    exit 0
fi
# Check the actual file names and icons at their expected working edge.
# This also catches leaving a blank column behind after a fold.
read -r width height < <(xdotool getwindowgeometry --shell "$win" |
    awk -F= '/^WIDTH=/{w=$2} /^HEIGHT=/{print w, $2}')
convert main.png -crop 100x170+208+110 +repage /tmp/files-edge.png
check_edge() {
    xdotool mousemove --window "$win" 500 38 sleep .35
    import -window "$win" "$1.png"
    convert "$1.png" -crop "100x170+$((16 + $2))+110" +repage /tmp/files-next.png
    test "$(differing /tmp/files-edge.png /tmp/files-next.png)" -lt 150
}
drag_sidebar() {
    xdotool mousemove --window "$win" "$1" "$((height/2))" sleep .1 mousedown 1 sleep .1 \
        mousemove --window "$win" "$2" "$((height/2))" sleep .1 mouseup 1
}
xdotool key ctrl+b
check_edge sidebar-folded 0
click 140 46
check_edge sidebar-open 192
drag_sidebar 192 252
check_edge sidebar-wide 252
xdotool windowsize "$win" 750 800
check_edge sidebar-portrait 0
xdotool windowsize "$win" "$width" "$height"
check_edge sidebar-restored 252
drag_sidebar 252 75
check_edge sidebar-drag-folded 0
drag_sidebar 5 75
check_edge sidebar-unfolded 252
drag_sidebar 252 192
check_edge sidebar-original 192
click 69 108
grep -Fq 'Files: Projects, 1 items, query <>' run.log
xdotool mousemove --window "$win" 292 128 click --repeat 2 --delay 70 1 sleep .22
grep -Fq 'Files: Fieldwork, 1 items, query <>' run.log
click 220 46
grep -F 'items, query <>' run.log | tail -1 | grep -Fq 'Files: Projects,'
click 256 46
grep -F 'items, query <>' run.log | tail -1 | grep -Fq 'Files: Fieldwork,'
click 292 46
grep -F 'items, query <>' run.log | tail -1 | grep -Fq 'Files: Projects,'

# A chosen file that another program removes leaves nothing selected, so Delete
# cannot reach the file that moved up. A person's own Delete goes on to the next one.
within() { for _ in {1..40}; do if "$@"; then return; fi; sleep .1; done; echo "Never true: $*" >&2; return 1; }
shows() { [[ $(grep -F 'items, query <>' run.log | tail -1) == *"Files: Projects, $1 items"* ]]; }
gone() { [[ ! -e $1 ]]; }
projects=/tmp/Studio/Projects
touch "$projects"/{a,b,c,d}.txt
within shows 5
click 292 171
rm "$projects/a.txt"
within shows 4
sleep .3
import -window "$win" removed-elsewhere.png
xdotool windowfocus "$win" key Delete sleep .6
test -e "$projects/b.txt"
xdotool key Down sleep .2 key Delete
within gone "$projects/c.txt"
within shows 3
sleep .3
import -window "$win" removed-here.png
xdotool key Delete
within gone "$projects/d.txt"
within shows 2
test -e "$projects/b.txt"
rm "$projects/b.txt"
within shows 1
# Letters go to an item by its name, and add up. A space goes on with the name and does not open Quick Look,
# Backspace takes a letter back and does not leave the folder. After a pause both are commands again.
touch "$projects"/{"Grape list.txt","Green tea.txt","Green vase.txt"}
within shows 4
xdotool type --delay 55 'green v'
sleep .2
import -window "$win" typed-name.png
xdotool sleep .9 key Delete
within gone "$projects/Green vase.txt"
xdotool sleep .9 type --delay 55 'grx'
xdotool key --delay 55 BackSpace e e sleep .9 key Delete
within gone "$projects/Green tea.txt"
test -e "$projects/Grape list.txt"
within shows 2
test -z "$(xdotool search --onlyvisible --name '^(Green|Grape)')"
rm "$projects/Grape list.txt"
within shows 1
xdotool sleep .9 key BackSpace sleep .3
grep -F 'items, query <>' run.log | tail -1 | grep -Fq 'Files: Studio,'
click 67 74
click 561 46
click 768 144
import -window "$win" grid.png
test "$(differing main.png grid.png)" -gt 10000

click 651 46
click 995 46
# Keep the editor visible through resize and clear the live query with Escape.
xdotool windowsize "$win" 890 575 sleep .4
xdotool type --delay 55 'nofileshere'
xdotool sleep .3
import -window "$win" minimum-search.png
grep -Fq 'Files: Studio, 0 items, query <nofileshere>' run.log
xdotool key Escape sleep .3
grep -F 'items, query' run.log | tail -1 | grep -Fq '8 items, query <>'
xdotool windowsize "$win" "$width" "$height" sleep .4
click 995 46
xdotool type --delay 55 'afterglow'
xdotool key Return sleep .4
grep -Fq 'Files: Studio, 1 items, query <afterglow>' run.log
import -window "$win" search.png
xdotool mousemove --window "$win" 288 128 click --repeat 2 --delay 70 1 sleep .3
preview=$(find_window '^Afterglow.png$')
test "$preview" != "$win"
import -window "$preview" preview.png

# Media Quick Look verification (MP4 video + MP3/WAV audio)
if command -v ffmpeg >/dev/null 2>&1; then
    xdotool windowfocus "$preview" key Escape sleep .35
    xdotool windowfocus "$win" key Escape sleep .25
    mkdir -p /tmp/Studio/Assets
    # Generate deterministic H.264/AAC MP4 (moving testsrc2 pattern), tagged MP3 with cover art, and PCM WAV
    ffmpeg -y -v error \
        -f lavfi -i "testsrc2=size=640x360:rate=25:duration=4" \
        -f lavfi -i "sine=frequency=440:sample_rate=44100:duration=4" \
        -c:v libx264 -pix_fmt yuv420p -preset ultrafast -c:a aac -shortest \
        "/tmp/Studio/Assets/Sample Clip.mp4"
    ffmpeg -y -v error \
        -f lavfi -i "sine=frequency=523:sample_rate=44100:duration=4" \
        -i /seed/Afterglow.png \
        -map 0:a -map 1:v -c:a libmp3lame -b:a 192k -c:v mjpeg -id3v2_version 3 \
        -metadata title="Midnight Harbour" -metadata artist="Lumen Ensemble" -metadata album="Night Studies" \
        -disposition:v:0 attached_pic \
        "/tmp/Studio/Assets/Soundtrack.mp3"
    ffmpeg -y -v error \
        -f lavfi -i "sine=frequency=330:sample_rate=44100:duration=3" \
        -c:a pcm_s16le "/tmp/Studio/Assets/Chime.wav"

    # Navigate to Assets in sidebar (3rd item -> click 69 142)
    click 69 142
    grep -Fq 'Files: Assets, 4 items, query <>' run.log

    # Assets sorted alphabetically: Afterglow.png (row 0), Chime.wav (row 1), Sample Clip.mp4 (row 2), Soundtrack.mp3 (row 3)
    # Select Sample Clip.mp4 (row 2 -> y = 128 + 2*43 = 214) and let Inspector probe poster frame + duration
    click 292 214
    sleep 1.0
    import -window "$win" inspector-video.png

    # Open Quick Look on Sample Clip.mp4 via Space and verify live advancing frames
    xdotool windowfocus "$win" key space
    vwin=$(find_window '^Sample Clip[.]mp4$')
    test "$vwin" != "$win"
    sleep 0.7
    import -window "$vwin" video-frame1.png
    sleep 1.0
    import -window "$vwin" video-frame2.png
    test "$(differing video-frame1.png video-frame2.png)" -gt 2000
    grep -Fq 'FilesMedia: open Sample Clip.mp4 (video)' run.log

    # Pause (p), mute (m), and scrub via keyboard
    xdotool windowfocus "$vwin" key p sleep .35
    grep -Fq 'FilesMedia: pause Sample Clip.mp4' run.log
    import -window "$vwin" video-paused.png
    xdotool windowfocus "$vwin" key m sleep .2
    grep -Fq 'FilesMedia: mute 1' run.log
    xdotool windowfocus "$vwin" key m sleep .2
    grep -Fq 'FilesMedia: mute 0' run.log
    xdotool windowfocus "$vwin" key l sleep .35
    grep -Fq 'FilesMedia: seek ' run.log

    # Browse right (->) to Soundtrack.mp3 (tagged MP3 with embedded cover art)
    xdotool windowfocus "$vwin" key Right
    awin=$(find_window '^Soundtrack.mp3$')
    sleep 0.8
    grep -Fq 'FilesMedia: open Soundtrack.mp3 (audio)' run.log
    import -window "$awin" audio-mp3.png

    # Pause and resume audio
    xdotool windowfocus "$awin" key p sleep .25
    grep -Fq 'FilesMedia: pause Soundtrack.mp3' run.log
    xdotool windowfocus "$awin" key p sleep .25
    grep -Fq 'FilesMedia: play Soundtrack.mp3' run.log

    # Browse left twice (<- <-) to Chime.wav (uncompressed audio without cover art)
    xdotool windowfocus "$awin" key Left sleep .3
    xdotool windowfocus "$awin" key Left
    wwin=$(find_window '^Chime.wav$')
    sleep 0.7
    grep -Fq 'FilesMedia: open Chime.wav (audio)' run.log
    import -window "$wwin" audio-wav.png

    # Close Quick Look cleanly with Space and verify zero errors/exceptions
    xdotool windowfocus "$wwin" key space sleep .4
    grep -Fq 'FilesQuickLook: close' run.log
    if grep -Fq 'FilesMedia: error' run.log; then
        echo "Unexpected FilesMedia error in run.log" >&2
        cat run.log >&2
        exit 1
    fi
fi
# Markdown opens formatted in Quick Look. Plain text opened next keeps no styling.
xdotool windowfocus "$win" key Escape sleep .25
cp /demo/markdown-sample.md "/tmp/Studio/Notes/A Sample.md"
cp /demo/markdown-sample.md "/tmp/Studio/Notes/B Source.txt"
click 69 176
grep -Fq 'Files: Notes, 4 items, query <>' run.log
click 292 128
xdotool windowfocus "$win" key space
mwin=$(find_window '^A Sample.md$')
sleep .5
grep -Fq 'FilesQuickLook: markdown A Sample.md' run.log
import -window "$mwin" markdown.png
xdotool windowsize "$mwin" 640 600 sleep .6
import -window "$mwin" markdown-tall.png
xdotool mousemove --window "$mwin" 300 400 click --repeat 90 --delay 12 5 sleep .6
import -window "$mwin" markdown-end.png
test "$(differing markdown-tall.png markdown-end.png)" -gt 10000
# A live appearance change restyles the document without losing the place.
echo 'dark 3465D8 0' >"$XDG_RUNTIME_DIR/next"
mv "$XDG_RUNTIME_DIR/next" "$XDG_RUNTIME_DIR/lumen-appearance"
sleep 1
import -window "$mwin" markdown-dark.png
rm "$XDG_RUNTIME_DIR/lumen-appearance"
sleep 1
xdotool windowfocus "$mwin" key Right
twin=$(find_window '^B Source.txt$')
sleep .4
import -window "$twin" markdown-source.png
test "$(differing markdown-tall.png markdown-source.png)" -gt 10000
xdotool windowfocus "$twin" key space sleep .3

# Full-size Dark Mode switch with active Search field editor (verifies LMSyncTextFieldEditor live sync)
click 67 74
click 995 46
echo 'dark 3465D8 0' >"$XDG_RUNTIME_DIR/next"
mv "$XDG_RUNTIME_DIR/next" "$XDG_RUNTIME_DIR/lumen-appearance"
sleep 1
import -window "$win" dark.png
xdotool key Escape sleep .25
rm "$XDG_RUNTIME_DIR/lumen-appearance"
sleep 1

# --- Archive workflows: Compress, Create Archive… sheet, Quick Look card,
#     in-place virtual browsing (List/Columns/Dark), inner Quick Look,
#     Copy/Paste out of archive, Extract All + Keep Both, Undo & corrupt safety ---
# 1. Multi-select in Notes and run 1-click Compress via Inspector button
click 69 176
xdotool windowfocus "$win" key ctrl+a sleep .3
import -window "$win" archive-multiselect-inspector.png
click 970 521
for _ in {1..40}; do test -f "/tmp/Studio/Notes/Archive.zip" && break; sleep .1; done
test -f "/tmp/Studio/Notes/Archive.zip"
grep -Fq 'FilesArchive: compress count=4 format=zip target=/tmp/Studio/Notes/Archive.zip' run.log

# Undo Compress moves Archive.zip to Trash; Redo restores it
xdotool windowfocus "$win" key ctrl+z sleep .45
test ! -f "/tmp/Studio/Notes/Archive.zip"
xdotool windowfocus "$win" key ctrl+Z sleep .45
test -f "/tmp/Studio/Notes/Archive.zip"

# 2. Quick Look on Archive.zip shows Archive Contents Card; Return enters virtual archive
for _ in {1..20}; do grep -Fq 'Files: Notes, 5 items' run.log && break; sleep .1; done
# Archive.zip is row 1 in Notes (A Sample.md, Archive.zip, B Source.txt, Checklist.txt, Field Notes.rtf)
click 292 171
sleep .3
import -window "$win" archive-selected-inspector.png
xdotool windowfocus "$win" key space
arcql=$(find_window '^Archive[.]zip$')
sleep .35
import -window "$arcql" archive-quicklook-card.png
xdotool windowfocus "$arcql" key Return sleep .45
grep -Fq 'FilesArchive: browse Archive.zip (/)' run.log
import -window "$win" archive-browse-list.png

# Preview A Sample.md directly inside Archive.zip via Space without extracting to disk
click 292 128
xdotool windowfocus "$win" key space
innerql=$(find_window '^A Sample[.]md$')
sleep .35
import -window "$innerql" archive-inner-quicklook.png
xdotool windowfocus "$innerql" key space sleep .3

# Copy A Sample.md out of the browsed archive, exit via Backspace, and Paste into Archive folder
xdotool windowfocus "$win" key ctrl+c sleep .25
xdotool windowfocus "$win" key BackSpace sleep .35
grep -F 'items, query <>' run.log | tail -1 | grep -Fq 'Files: Notes, 5 items'
click 69 254
for _ in {1..20}; do grep -Fq 'Files: Archive, 1 items' run.log && break; sleep .1; done
xdotool windowfocus "$win" key ctrl+v
for _ in {1..40}; do test -f "/tmp/Studio/Archive/A Sample.md" && break; sleep .1; done
test -f "/tmp/Studio/Archive/A Sample.md"
# The path bar says what happened to what, as a person would.
for _ in {1..20}; do grep -Fq 'FilesStatus: “A Sample.md” extracted to “Archive”' run.log && break; sleep .1; done
grep -Fq 'FilesStatus: 4 items compressed into “Archive.zip”' run.log
grep -Fq 'FilesStatus: Undone: “Archive.zip” moved to Trash' run.log
grep -Fq 'FilesStatus: “A Sample.md” extracted to “Archive”' run.log

# 3. Create Archive… form sheet on Projects/Fieldwork (.tar.gz) + Column view + Dark Mode + Keep Both
click 69 108
click 292 128
# Open Create Archive… sheet via Ctrl+Shift+M, verify Escape cancels cleanly, then re-open and select TAR.GZ
xdotool windowfocus "$win" key ctrl+M sleep .4
grep -Fq 'FilesArchive: sheet=create sources=1 default=Fieldwork.zip' run.log
xdotool windowfocus "$win" key Escape sleep .35
xdotool windowfocus "$win" key ctrl+M sleep .4
# Tab from Archive name field to Format LMChoice, open dropdown, choose TAR.GZ (.tar.gz) and confirm dropdown
xdotool windowfocus "$win" key Tab sleep .2 key space sleep .25 key Down sleep .2 key Return sleep .3
import -window "$win" archive-create-sheet.png
xdotool windowfocus "$win" key Return
for _ in {1..40}; do test -f "/tmp/Studio/Projects/Fieldwork.tar.gz" && break; sleep .1; done
test -f "/tmp/Studio/Projects/Fieldwork.tar.gz"
grep -Fq 'FilesArchive: create count=1 format=tar.gz target=/tmp/Studio/Projects/Fieldwork.tar.gz' run.log

# Switch to Column view (Ctrl+3), select Fieldwork.tar.gz (row 1) to preview contents in Miller columns
xdotool windowfocus "$win" key ctrl+3 sleep .35
click 510 160
sleep .35
import -window "$win" archive-columns-preview.png
# Double-click Fieldwork.tar.gz to browse inside, then switch to Dark Mode with Extract All split button
xdotool windowfocus "$win" key ctrl+1 sleep .3
xdotool mousemove --window "$win" 292 171 click --repeat 2 --delay 70 1 sleep .4
grep -Fq 'FilesArchive: browse Fieldwork.tar.gz (/)' run.log
echo 'dark 3465D8 0' >"$XDG_RUNTIME_DIR/next"
mv "$XDG_RUNTIME_DIR/next" "$XDG_RUNTIME_DIR/lumen-appearance"
sleep .9
import -window "$win" archive-browse-dark.png
rm "$XDG_RUNTIME_DIR/lumen-appearance"
sleep .8

# Click primary "Extract All" segment on toolbar LMSplitButton (x=695, y=46):
# Fieldwork already exists in /tmp/Studio/Projects -> collision review offers Keep Both!
click 695 46
sleep .5
import -window "$win" archive-collision-keep-both.png
xdotool windowfocus "$win" key Return
for _ in {1..40}; do test -f "/tmp/Studio/Projects/Fieldwork copy/Brief.md" && break; sleep .1; done
test -f "/tmp/Studio/Projects/Fieldwork copy/Brief.md"

# 4. Corrupt archive fails cleanly without entering broken state
printf 'PK\003\004corrupt-archive' >"/tmp/Studio/Projects/Broken.zip"
xdotool windowfocus "$win" key ctrl+r sleep .35
# Folders sort before files: Fieldwork (row 0), Fieldwork copy (row 1), Broken.zip (row 2)
xdotool mousemove --window "$win" 292 214 click --repeat 2 --delay 70 1 sleep .35
# Refused where it is, or, when the disk took its time, by the folder it opened.
said='FilesArchive: error Broken.zip|FilesLoading: “Broken.zip” could not be read'
for _ in {1..30}; do grep -Eq "$said" run.log && break; sleep .1; done
grep -Eq "$said" run.log
rm -f "/tmp/Studio/Projects/Broken.zip"

# Return to Studio root before final compact 320x480 check
click 67 74
sleep .3

# Reflow an existing selection and change appearance at minimum width.
xdotool windowfocus "$win" windowsize "$win" 320 480 key ctrl+2 sleep .45
import -window "$win" compact-grid.png
echo 'dark 3465D8 0' >"$XDG_RUNTIME_DIR/next"
mv "$XDG_RUNTIME_DIR/next" "$XDG_RUNTIME_DIR/lumen-appearance"
xdotool key ctrl+1 sleep 1
import -window "$win" compact-dark.png
# The compact toolbar uses separate AppKit children. Verify they received
# the live dark palette as well as the custom-painted collection.
for region in 80x26+11+33 80x26+228+33; do
    convert compact-dark.png -crop "$region" -colorspace Gray -format '%[fx:maxima]' info: |
        awk '{exit !($1 > 0.65)}'
done
if grep -Ei 'exception|unrecognized selector' run.log; then
    echo "Objective-C exception in run.log" >&2
    exit 1
fi
