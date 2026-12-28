#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Runs inside the container that files/slow-test starts. See there.
set -euo pipefail
cd /work
rm -rf files kit open
cp -r /source/{files,kit,open} .
mkdir -p build/files
rm -rf /out/* 2>/dev/null || true
{
    gcc -O1 -Wall -o /usr/local/bin/slowfs files/slowfs.c $(pkg-config --cflags --libs fuse3) -lpthread
    if [[ -x /source/build/files/LumenFiles.app/LumenFiles && -z ${SLOW_REBUILD:-} ]]; then
        cp -r /source/build/files/LumenFiles.app build/files/
    else
        nice -n 15 bash files/compile
    fi
    nice -n 15 bash open/build.sh
} >/out/build.log 2>&1 || { tail -40 /out/build.log; exit 1; }
rm -rf /opt/LumenFiles.app /opt/LumenOpen.app
cp -r build/files/LumenFiles.app build/open/LumenOpen.app /opt/

export LUMEN_FILES_TEST=1 LUMEN_DESKTOP=1 LUMEN_INSTALLED=1 LUMEN_PERSONAL=1 HOME=/home/sam
# The app's own settings go to memory. Files still writes them from its main
# thread, and a busy disk under the container would be counted as a slow folder.
export LUMEN_RUN=$(mktemp -d) XDG_RUNTIME_DIR=$(mktemp -d) GNUSTEP_USER_ROOT=/dev/shm/gs
export XDG_DATA_HOME=$HOME/.local/share LUMEN_OPEN=/work/open/start
echo "$LUMEN_TEST_APPEARANCE 1766D8 0" > "$XDG_RUNTIME_DIR/lumen-appearance"
. files/slow-places.sh
mkdir -p "$XDG_DATA_HOME/applications"
slow_places
printf 'Shopping\n\nEggs, rice, tea.\n' > "$HOME/Documents/Shopping.txt"
mkdir -p "$HOME/Documents/Plenty"
for n in $(seq -w 1 6000); do : > "$HOME/Documents/Plenty/Item $n.txt"; done

# Apps that "open" a file read all of it and write down what they were given.
cat > /usr/local/bin/sample-viewer <<'APP'
#!/bin/bash
# Stays open for a while with the file, as a real app does.
for file; do cat "$file" >/dev/null && echo "viewer $file" >> /out/opened.log; done
sleep 12
APP
cat > /usr/local/bin/sample-editor <<'APP'
#!/bin/bash
for file; do cat "$file" >/dev/null && echo "editor $file" >> /out/opened.log; done
APP
chmod +x /usr/local/bin/sample-viewer /usr/local/bin/sample-editor
printf '[Desktop Entry]\nType=Application\nName=Sample Viewer\nExec=sample-viewer %%F\nMimeType=application/pdf;image/png;text/plain;\n' \
    > "$XDG_DATA_HOME/applications/org.example.viewer.desktop"
printf '[Desktop Entry]\nType=Application\nName=Sample Editor\nExec=sample-editor %%F\nMimeType=application/pdf;text/plain;text/markdown;\n' \
    > "$XDG_DATA_HOME/applications/org.example.editor.desktop"
printf '[Default Applications]\napplication/pdf=org.example.viewer.desktop\ntext/plain=org.example.viewer.desktop\nimage/png=org.example.viewer.desktop\n' \
    > "$XDG_DATA_HOME/applications/mimeapps.list"
# The index update-desktop-database would write.
printf '[MIME Cache]\napplication/pdf=org.example.viewer.desktop;org.example.editor.desktop;\ntext/plain=org.example.viewer.desktop;org.example.editor.desktop;\nimage/png=org.example.viewer.desktop;\ntext/markdown=org.example.editor.desktop;\n' \
    > "$XDG_DATA_HOME/applications/mimeinfo.cache"

log=/out/files.log
: > $log
launch() {
    bash /work/files/start "$@" >>$log 2>&1 &
    app=$!
    win=$(timeout 20 xdotool search --sync --onlyvisible --name '^Files' | head -1)
    test -n "$win"
    xdotool windowfocus "$win"
    sleep .6
}
go() { key ctrl+l; xdotool type --delay 12 "$1"; key Return; }
pick() { key Home; for ((n = 0; n < $1; n++)); do xdotool key Down; sleep .05; done; sleep .1; }
windows() { xdotool search --onlyvisible --name '^Files' 2>/dev/null | wc -l; }
shot() { timeout 10 import -window "$win" "/out/$1.png" 2>/dev/null || timeout 10 import -window root "/out/$1.png" || true; }
# Press a button of a waiting state with the pointer, where its last line in
# the log said it is, and check the name a screen reader is given for it. The
# button is held for a moment, as a hand holds it.
press() {
    local line at
    line=$(grep -F "FilesButton: [$1 " $log | tail -1) || true
    at=$(sed -E "s/.*\[$1 ([0-9]+) ([0-9]+)\].*/\1 \2/" <<< "$line")
    [[ -n $line ]] || { echo "no $1 button was offered" >> /out/missing.log; return 0; }
    [[ $line == *"named “$2”"* ]] || echo "the $1 button is not named “$2” for a screen reader" >> /out/missing.log
    xdotool mousemove --window "$win" $at
    sleep .2
    xdotool mousedown 1; sleep .1; xdotool mouseup 1
    sleep .3
}
# How many pixels of the window change in half a second.
moving() {
    timeout 10 import -window "$win" /out/moving-a.png; sleep .5; timeout 10 import -window "$win" /out/moving-b.png
    compare -metric AE /out/moving-a.png /out/moving-b.png null: 2>&1 | awk '{ if (int($1) > n) n = int($1) } END { print n + 0 }' || true
    rm -f /out/moving-a.png /out/moving-b.png
}
quit_files() {
    key ctrl+q
    for _ in {1..40}; do alive LumenFiles || break; sleep .1; done
    if alive LumenFiles; then echo 'Files did not quit' >> /out/missing.log; pkill -9 -x LumenFiles || true; fi
    sleep .5
}

launch "$HOME/Documents"
await 'Files: Documents, 2 items' 15

# ---- A cloud drive: listings and first looks are late, a listed folder answers. ----
if wanted cloud; then
kind='cloud drive'
set_drive $cloudy
begin; go "$drive"; await "Files: $label, 9 items"; row 'Open the folder' "$kind"
shot cloud-open
begin; pick 1; key Return; await 'Files: Holiday 2026, 24 items'; row 'Go into a subfolder' "$kind"
begin; key ctrl+bracketleft; await "Files: $label, 9 items"; row 'Go back' "$kind"
begin; pick 0; key Return; await 'Files: Big, 300 items'; row 'Open a folder of 300 files' "$kind"
begin; for _ in 1 2 3 4 5 6; do xdotool key Next; sleep .15; done; for _ in 1 2 3; do xdotool key Prior; sleep .15; done; row 'Scroll' "$kind"
begin; key ctrl+bracketleft; await "Files: $label, 9 items"; row 'Go back again' "$kind"
begin; pick 4; sleep 1; row 'Select a file' "$kind"
begin; key ctrl+i; sleep 2.5; row 'Show its details' "$kind"
shot cloud-details
begin; pick 7; sleep 3; row 'Select a picture, details showing' "$kind"
begin; key space; await 'FilesQuickLook: open Sunset.png' 20; sleep 1; key Escape; sleep .5; row 'Quick Look a picture' "$kind"
key ctrl+i
begin; pick 4; key Return; await 'FilesOpen: result=' 30; sleep 1; row 'Open a file' "$kind"
for _ in {1..300}; do grep -Fq "viewer $drive/Budget.pdf" /out/opened.log 2>/dev/null && break; sleep .1; done
grep -Fq "viewer $drive/Budget.pdf" /out/opened.log 2>/dev/null || echo 'Budget.pdf never reached its app' >> /out/missing.log
begin; pick 5; key shift+F10; sleep 4; key Escape; sleep .5; row 'Open the context menu (Open With)' "$kind"
begin; pick 5; key ctrl+c; go "$HOME/Downloads"; await 'Files: Downloads,' 15; key ctrl+v; await '1 complete, 0 failed' 60; row 'Copy a file out of it' "$kind"
test -s "$HOME/Downloads/Meeting notes.txt" || echo 'copy out did not arrive' >> /out/missing.log
begin; go "$HOME/Documents"; await 'Files: Documents,' 15; pick 1; key ctrl+c; go "$drive"; await "Files: $label," 30; key ctrl+v; await '1 complete, 0 failed' 60; row 'Copy a file into it' "$kind"
test -s "$cloud/Shopping.txt" || echo 'copy in did not arrive' >> /out/missing.log
begin; sleep 1; pick 6; key F2; sleep .6; xdotool type --delay 20 'Project plan'; key Return; await 'Renamed to Project plan.md' 30; sleep 2; row 'Rename a file' "$kind"
test -e "$cloud/Project plan.md" || echo 'rename did not happen' >> /out/missing.log
begin; key ctrl+f; xdotool type --delay 60 'bud'; await 'query <bud>' 20; sleep 1; key Escape; await 'query <>' 20; row 'Filter the folder' "$kind"
begin; key ctrl+2; sleep 1.5; key ctrl+3; sleep 2.5; key ctrl+1; sleep 1.5; row 'Switch icons, columns, list' "$kind"
begin; key ctrl+t; sleep 2.5; key ctrl+w; sleep 1; row 'Open and close a tab' "$kind"
begin; key ctrl+alt+n; sleep 4; row 'Open a second window' "$kind"
for other in $(xdotool search --onlyvisible --name '^Files' 2>/dev/null); do
    [[ $other == "$win" ]] || { xdotool windowfocus "$other"; key ctrl+w; }
done
sleep .5; xdotool windowfocus "$win"; sleep .3
fi

# ---- Every call late, nothing cached: the worst a network share or phone does. ----
if wanted harsh; then
kind='every call late'
set_drive $quick; go "$HOME/Documents"; await 'Files: Documents,' 10
set_drive $harsh
# What the folder listed before stays on screen while it is read again, under the bar along its top.
begin; go "$drive"; await 'FilesLoading: shown' 10; sleep .3; moved=$(moving); sleep 8; row 'Open the folder' "$kind"
[[ ${moved:-0} -gt 0 ]] || echo 'the progress indicator of a folder being opened stood still' >> /out/missing.log
shot harsh-loading
begin; go "$drive/Recipes"; sleep 8; row 'Go into a subfolder' "$kind"
begin; key ctrl+bracketleft; sleep 6; row 'Go back' "$kind"
begin; key ctrl+2; sleep 2; key ctrl+1; sleep 2; row 'Switch icons and list' "$kind"
begin; pick 5; key ctrl+c; sleep 3; row 'Copy a file' "$kind"
begin; go "$HOME/Documents"; await 'Files: Documents,' 10; row 'Leave for a local folder' "$kind"
fi

# ---- A disc that spins up, then seeks slowly for every file. ----
if wanted disc; then
kind='disc spinning up'
set_stick hang=1 limit=8
( sleep 6; set_stick $seeking ) &
begin; go "$plugged"; sleep 12; row 'Open it while it spins up' "$kind"
kind='slow seeks'
begin; pick 1; key Return; sleep 8; row 'A folder of 24 pictures' "$kind"
shot disc-folder
begin; key ctrl+i; pick 3; sleep 3; pick 9; sleep 3; key ctrl+i; row 'Details of two pictures' "$kind"
begin; key ctrl+e; sleep 4; row 'Eject while its folder is open' "$kind"
fi

# ---- A drive that answers the listing and hangs on one file, then fails. ----
if wanted failing; then
kind='failing drive'
set_stick $quick; go "$plugged"; await 'Files: ' 10; sleep 1
set_stick hang=2 limit=6
begin; pick 4; sleep 1; key ctrl+i; sleep 2; key space; sleep 7; key Escape; key ctrl+i; row 'Details and Quick Look of a bad file' "$kind"
# Its app is found by its name, which only asks what the file is. Now that hangs too.
set_stick $quick; sleep .5
begin; pick 4; set_stick hang=1 limit=6; key Return; await 'FilesOpening: shown' 10; sleep .6; shot failing-opening; sleep 8; row 'Open a file that fails after 6 s' "$kind"
shot failing-open
key Escape; sleep .5     # The sheet that says the file could not be opened.
set_stick $quick; sleep 1
# The same with the pointer: Stop while the file is opening, and Try Again
# on a folder the drive refused.
begin; pick 5; set_stick hang=1 limit=8; key Return; await 'FilesOpening: shown' 10; sleep .4
press 'Stop' 'Stop Opening'; await 'FilesOpening: stopped' 5; row 'Stop opening a file with the pointer' "$kind"
since | grep -Fq 'FilesOpening: stopped' || echo 'Stop did not stop opening the file' >> /out/missing.log
# A folder Files has not read yet: what it listed a moment ago it shows again without asking.
set_stick hang=1 limit=4
begin; go "$plugged/Taxes/2025"; await 'could not be read' 20; sleep .4; shot failing-folder
set_stick $quick
press 'Try Again' 'Try opening this folder again'; await 'Files: 2025, 1 items' 15; row 'Try Again with the pointer' "$kind"
since | grep -Fq 'Files: 2025, 1 items' || echo 'Try Again did not open the folder' >> /out/missing.log
go "$HOME/Documents"; await 'Files: Documents,' 10
fi

# ---- Jobs on a drive whose every answer is late: what Files reads before one starts. ----
if wanted jobs; then
kind='every call late'
late='list=1200 stat=900 open=900 read=120 write=300'
set_stick $quick; go "$HOME/Documents"; await 'Files: Documents,' 10
mkdir -p /tmp/letters/Letters
printf 'Dear Dana\n' > /tmp/letters/Letters/Dana.txt; printf 'Dear Sam\n' > /tmp/letters/Letters/Sam.txt
( cd /tmp/letters && python3 -m zipfile -c $stick/Letters.zip Letters )
printf 'Shopping\n\nAn older list.\n' > $stick/Shopping.txt      # The name the paste finds in use.
pick 1; key ctrl+c
go "$plugged"; await 'Files: ' 15; sleep 1
set_stick $late
begin; key ctrl+v; await 'FilesConflict: That name is already in use' 60; sleep .5; shot jobs-name-in-use
key Return; await '1 complete, 0 failed' 90; row 'Paste onto a name in use, Keep Both' "$kind"
test -s "$stick/Shopping copy.txt" || echo 'Keep Both did not write beside the name in use' >> /out/missing.log
sleep 3
# A duplicate is made at once and listed late. The next key acts on it, not on what it was made of.
set_stick 'list=2500'
begin; key ctrl+shift+d; await 'Duplicate   ·   1 complete' 30; sleep 4
key F2; await 'FilesRename: begin Shopping copy 2.txt' 3; key Escape; sleep .3; row 'Duplicate a file, then Rename' 'late listing'
set_stick $late
# A folder made elsewhere since this one was listed is found by its path, and a slip is still said.
mkdir "$stick/Made since"
begin; go "$plugged/Made since"; await 'FilesPath: navigated' 15; row 'Go to a folder made since' "$kind"
since | grep -Fq 'FilesPath: invalid' && echo 'a folder made since was said to be missing' >> /out/missing.log
key ctrl+bracketleft; await 'Files: Recorder,' 15; sleep 4
begin; go "$plugged/Mode since"; sleep 6; row 'Go to a folder that is not there' "$kind"
since | grep -Eq 'FilesPath: invalid|is no longer here' || echo 'a folder that is not there was not said to be missing' >> /out/missing.log
key Escape; go "$plugged"
rmdir "$stick/Made since"; rm "$stick/Shopping copy 2.txt"; key ctrl+r; sleep 5
begin; pick 5; key shift+Delete; await 'FilesReview: Delete' 60; sleep .5; shot jobs-delete-review
key Escape; sleep .6; row 'Review before Delete Permanently, Cancel' "$kind"
test -e "$stick/Letters.zip" || echo 'Cancel in the review deleted the file' >> /out/missing.log
kind='slow seeks'
set_stick $seeking
begin; pick 2; key ctrl+m; await 'FilesArchive: compress count=1' 60; await '1 complete, 0 failed' 180; row 'Compress a folder' "$kind"
test -s "$stick/Recipes.zip" || echo 'the archive was not written' >> /out/missing.log
sleep 3
begin; pick 5; key ctrl+u; await 'FilesArchive: extract count=1' 60; await '1 complete, 0 failed' 180; row 'Extract an archive' "$kind"
test -s "$stick/Letters/Dana.txt" || echo 'the archive was not extracted' >> /out/missing.log
# A drive that stops answering and then refuses. File Activity comes forward
# with the failure, so the keyboard is handed back to the window afterwards.
kind='failing drive'
set_stick $quick; sleep 3; key F5; sleep 1.5
begin; pick 7; set_stick hang=1 limit=5; key Delete; await 'FilesActivity: Trash' 40; sleep 1; row 'Move to Trash' "$kind"
since | grep -Fq '0 complete, 1 failed' || echo 'Trash on a failing drive did not say it failed' >> /out/missing.log
timeout 10 import -window root /out/jobs-trash-failed.png || true
set_stick $quick
# As a person would: a click in the window, on the empty part of the list.
xdotool windowraise "$win"; xdotool mousemove --window "$win" 450 560 click 1; sleep .5
begin; go "$HOME/Documents"; await 'Files: Documents,' 10; row 'Carry on by keyboard afterwards' "$kind"
since | grep -Fq 'Files: Documents,' || echo 'the keyboard was lost after Trash failed' >> /out/missing.log
rm -rf $stick/Letters $stick/Letters.zip $stick/Recipes.zip $stick/Shopping.txt "$stick/Shopping copy.txt" /tmp/letters
fi

# ---- A folder that never answers. ----
if wanted silent; then
kind='never answers'
go "$HOME/Documents"; await 'Files: Documents,' 10
set_drive hang=1 limit=600
begin; go "$drive"; sleep 13; row 'Open it' "$kind"
shot silent
begin; xdotool windowsize "$win" 560 560; sleep 1; shot silent-compact; xdotool windowsize "$win" 1110 645; sleep 1; row 'Resize the window meanwhile' "$kind"
begin; key ctrl+bracketleft; await 'Files: Documents,' 8; row 'Leave it with Back' "$kind"
since | grep -Fq 'Files: Documents,' || echo 'could not leave the silent folder' >> /out/missing.log
# A folder Files has not read yet: one it has listed stays on screen, and Back in the toolbar leaves it.
begin; go "$drive/Taxes/2025"; await 'is not answering' 20; sleep .4
press 'Go Back' 'Go back to the previous folder'; await 'Files: Documents,' 8; row 'Go Back with the pointer' "$kind"
since | grep -Fq 'Files: Documents,' || echo 'Go Back did not leave the silent folder' >> /out/missing.log
begin; go "$drive"; sleep 3; key ctrl+q; for _ in {1..40}; do alive LumenFiles || break; sleep .1; done; row 'Quit while it is silent' "$kind"
if alive LumenFiles; then echo 'Files did not quit within 4 s of a silent folder' >> /out/missing.log; pkill -9 -x LumenFiles || true; fi
sleep .5
[[ $(windows) == 0 ]] || echo 'a window stayed on screen after quitting with a silent folder' >> /out/missing.log
set_drive $quick
launch "$HOME/Documents"
fi

# ---- A folder already on screen whose place stops answering. ----
if wanted silent; then
kind='stops answering'
go "$drive"; await "Files: $label," 15
set_drive hang=1 limit=600
begin; key F5; await "is not answering" 20; row 'Refresh a folder that was showing' "$kind"
[[ $(since | grep -c 'Files: .* 0 items') == 0 ]] || echo 'a silent refresh emptied the folder' >> /out/missing.log
shot silent-refresh
begin; pick 2; key Return; sleep 12; row 'Go into a subfolder of it' "$kind"
begin; go "$HOME/Documents"; await 'Files: Documents,' 10; row 'Leave for a local folder' "$kind"
set_drive $quick
fi

# ---- Unplugged in the middle of a listing. ----
if wanted unplugged; then
kind='unplugged'
set_stick list=4000 stat=300
begin; go "$plugged/Big"; sleep 1.5; kill "$stick_pid"; sleep 6; row 'Pulled out while listing' "$kind"
shot unplugged
begin; go "$HOME/Documents"; await 'Files: Documents,' 10; row 'Go somewhere else afterwards' "$kind"
fi

# ---- Starting on a place that is late: the window is on screen first. ----
if wanted start; then
# Start Files on a folder. Says how long it took until its window was shown.
start_ms() {
    local from n
    from=$(now_ms)
    bash /work/files/start "$1" >>$log 2>&1 &
    for ((n = 0; n < 1000; n++)); do since | grep -Fq 'FilesStart: window shown' && break; sleep .02; done
    started=$(( $(now_ms) - from ))
    win=$(timeout 20 xdotool search --sync --onlyvisible --name '^Files' | head -1)
    xdotool windowfocus "$win"
    sleep .6
}
quit_files
set_drive $quick
# Files builds its first window in one turn of the loop, wherever it starts.
# What a slow place may add to that is what the rows say.
begin; start_ms "$HOME/Documents"; usual=$started; sleep .4; build=$(worst_since)
quit_files
set_drive $harsh
begin; start_ms "$drive"; late=$started; sleep 4; row 'Start Files there, beyond a local start' 'every call late' "$build"
since | grep -Fq "FilesOpen: action=open path=$drive " || echo 'started on a late folder, Files did not go to it' >> /out/missing.log
shot start-late
quit_files
set_drive hang=1 limit=600
begin; start_ms "$drive/Recipes"; silent=$started; sleep 2; row 'Start Files there, beyond a local start' 'never answers' "$build"
since | grep -Fq "FilesOpen: action=open path=$drive/Recipes " || echo 'started on a silent folder, Files did not go to it' >> /out/missing.log
since | grep -Fq 'FilesLoading: shown Recipes' || echo 'started on a silent folder, Files did not say it was opening it' >> /out/missing.log
shot start-silent
echo "start-ms local $usual late $late silent $silent; building the window alone blocks $build" >> /out/timing.log
(( late <= usual + 300 )) || echo "the window came $((late - usual)) ms later on a late folder" >> /out/missing.log
(( silent <= usual + 300 )) || echo "the window came $((silent - usual)) ms later on a silent folder" >> /out/missing.log
begin; go "$HOME/Documents"; await 'Files: Documents,' 10; row 'Go to a local folder from there' 'never answers'
set_drive $quick
fi

# ---- Reduced motion: every state still appears and nothing moves. ----
if wanted motion; then
kind='reduced motion'
quit_files
set_drive $harsh
export LUMEN_REDUCED_MOTION=YES
launch "$HOME/Documents"; await 'Files: Documents,' 15
begin; go "$drive/Taxes"; await 'FilesLoading: Opening' 10; sleep .3; moved=$(moving); shot motion-opening
await 'Files: Taxes, 1 items' 30; row 'Open a folder' "$kind"
[[ ${moved:-1} -eq 0 ]] || echo "with reduced motion $moved pixels moved while a folder was opening" >> /out/missing.log
since | grep -Fq 'FilesLoading: Opening' || echo 'with reduced motion the opening state did not appear' >> /out/missing.log
set_drive hang=1 limit=600
begin; go "$drive/Recipes"; await 'is not answering' 20; sleep .3; moved=$(moving); key ctrl+bracketleft; await 'Files: Taxes' 8; row 'A folder that never answers' "$kind"
[[ ${moved:-1} -eq 0 ]] || echo "with reduced motion $moved pixels moved in a silent folder" >> /out/missing.log
unset LUMEN_REDUCED_MOTION
set_drive $quick
quit_files
launch "$HOME/Documents"; await 'Files: Documents,' 15
fi

# ---- An ordinary folder: nothing late, and no loading state for it. ----
if wanted local; then
kind='local disk'
begin; go "$HOME/Documents/Plenty"; await 'Files: Plenty, 6000 items' 30; row 'Open a folder of 6000 files' "$kind"
took=$(( $(now_ms) - t0 ))
echo "local-6000-ms $took" >> /out/timing.log
begin; key ctrl+2; sleep 1; key ctrl+1; sleep 1; key End; sleep .5; key Home; sleep .5; row 'Icons, list, End, Home' "$kind"
begin; key ctrl+bracketleft; await 'Files: Documents,' 10; row 'Go back' "$kind"
if grep -Eq 'FilesLoading: shown (Plenty|Documents|Downloads|Home)' $log; then echo 'a loading state flickered for a local folder' >> /out/missing.log; fi
fi

begin; key ctrl+q; for _ in {1..40}; do alive LumenFiles || break; sleep .1; done; row 'Quit' 'local disk'
if alive LumenFiles; then echo 'Files did not quit' >> /out/missing.log; pkill -9 -x LumenFiles || true; fi
slow_verdict
