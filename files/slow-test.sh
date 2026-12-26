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
export LUMEN_STALL_LOG=/out/stalls.log LUMEN_STALL_MS=100
echo "$LUMEN_TEST_APPEARANCE 1766D8 0" > "$XDG_RUNTIME_DIR/lumen-appearance"

# Made-up files, the same in every slow place.
cloud=/srv/cloud stick=/srv/stick
drive=$HOME/.cache/lumenstep/drive/sam plugged=/media/sam/Recorder
mkdir -p "$HOME"/{Documents,Downloads,Pictures} "$drive" "$plugged" $cloud $stick "$XDG_DATA_HOME/applications"
sample() {
    local root=$1
    mkdir -p "$root"/{Big,'Holiday 2026',Recipes,Taxes/2025}
    convert -size 640x480 gradient:'#f6a04d-#3b2a6b' "$root/Sunset.png"
    for n in $(seq -w 1 24); do cp "$root/Sunset.png" "$root/Holiday 2026/Beach $n.png"; done
    printf '%%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%%%EOF\n' > "$root/Budget.pdf"
    head -c 3000000 /dev/urandom >> "$root/Budget.pdf"
    printf 'Monday\n\nAsk Dana about the lease.\nBook the van for Saturday.\n' > "$root/Meeting notes.txt"
    printf '# Plan\n\n- Paint the hallway\n- Fix the gate\n' > "$root/Plan.md"
    head -c 400000 /dev/urandom > "$root/Voice memo.wav"
    for dish in Bread Chili Dumplings Flatbread Granola Hummus; do printf '%s\n\nFlour, water, salt.\n' "$dish" > "$root/Recipes/$dish.txt"; done
    printf 'Receipts for 2025\n' > "$root/Taxes/2025/Receipts.txt"
    for n in $(seq -w 1 300); do printf 'Page %s\n' "$n" > "$root/Big/Page $n.txt"; done
}
sample $cloud
sample $stick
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

# The two slow places. A test turns the delays by writing the control file.
set_drive() { echo "$*" > /tmp/drive.new; mv /tmp/drive.new /tmp/drive.ctl; }
set_stick() { echo "$*" > /tmp/stick.new; mv /tmp/stick.new /tmp/stick.ctl; }
quick='stat=0'
cloudy='list=3000 stat=2000 open=2000 read=250 write=1500 warm=60'   # a cloud drive with a directory cache
harsh='list=3000 stat=2000 open=2000 read=250 write=1500'            # every single call is late
seeking='list=1500 stat=400 open=800 read=120 write=400'             # a disc or a worn stick
set_drive $quick; set_stick $quick
slowfs $cloud "$drive" /tmp/drive.ctl /out/drive-calls.log >/out/slowfs-drive.log 2>&1 &
drive_pid=$!
slowfs $stick "$plugged" /tmp/stick.ctl /out/stick-calls.log >/out/slowfs-stick.log 2>&1 &
stick_pid=$!
for _ in {1..50}; do mountpoint -q "$drive" && mountpoint -q "$plugged" && break; sleep .1; done
mountpoint -q "$drive" && mountpoint -q "$plugged"
label='Google Drive · sam@example.com'
printf '{"%s":{"path":"%s","provider":"rclone","uri":"file://%s"}}' "$label" "$drive" "$drive" > "$LUMEN_RUN/drives.json"
printf '{"Field Recorder":{"path":"%s","action":"stop","device":"/dev/sdv"}}' "$plugged" > "$LUMEN_RUN/volumes.json"

log=/out/files.log
: > /out/table.tsv
: > $log
mark=0 t0=0
launch() {
    bash /work/files/start "$@" >>$log 2>&1 &
    app=$!
    win=$(timeout 20 xdotool search --sync --onlyvisible --name '^Files' | head -1)
    test -n "$win"
    xdotool windowfocus "$win"
    sleep .6
}
key() { for k; do xdotool key "$k"; sleep .12; done; }
shot() { timeout 10 import -window "$win" "/out/$1.png" 2>/dev/null || timeout 10 import -window root "/out/$1.png" || true; }
# Each action starts with `begin`, and `row` writes down the longest stall since.
begin() { sleep .25; mark=$(wc -l < $log); t0=$(date +%s%3N); }
since() { tail -n +$((mark + 1)) $log; }
# Wait for a line in the log written since `begin`. Says so and goes on when it never comes.
await() {
    local limit=${2:-40}
    for ((i = 0; i < limit * 10; i++)); do
        since | grep -Fq -- "$1" && return 0
        sleep .1
    done
    echo "never logged: $1" >> /out/missing.log
    return 0
}
row() {
    sleep .35
    local worst
    worst=$(awk -v t="$t0" '($1 == "stall" || $1 == "stuck") && $2 + $3 >= t && $3 > m { m = $3 } END { print m + 0 }' /out/stalls.log 2>/dev/null || echo 0)
    printf '%s\t%s\t%s\n' "$1" "$2" "$worst" >> /out/table.tsv
    printf '%-46s %-22s %6s ms\n' "$1" "$2" "$worst"
}
go() { key ctrl+l; xdotool type --delay 12 "$1"; key Return; }
pick() { key Home; for ((n = 0; n < $1; n++)); do xdotool key Down; sleep .05; done; sleep .1; }
# Still running: its main thread has not left. Reads that a place never
# answers may keep the rest of the process in the kernel for a while after.
alive() {
    local pid state
    for pid in $(pgrep -x LumenFiles); do
        state=$(awk '{ print $3 }' "/proc/$pid/stat" 2>/dev/null) || continue
        [[ $state == Z || $state == X ]] || return 0
    done
    return 1
}
windows() { xdotool search --onlyvisible --name '^Files' 2>/dev/null | wc -l; }

wanted() { [[ -z $SLOW_ONLY || " $SLOW_ONLY " == *" $1 "* ]]; }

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
begin; go "$drive"; sleep 9; row 'Open the folder' "$kind"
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
set_stick $quick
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
begin; go "$drive"; sleep 3; key ctrl+q; for _ in {1..40}; do alive || break; sleep .1; done; row 'Quit while it is silent' "$kind"
if alive; then echo 'Files did not quit within 4 s of a silent folder' >> /out/missing.log; pkill -9 -x LumenFiles || true; fi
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

# ---- An ordinary folder: nothing late, and no loading state for it. ----
if wanted local; then
kind='local disk'
begin; go "$HOME/Documents/Plenty"; await 'Files: Plenty, 6000 items' 30; row 'Open a folder of 6000 files' "$kind"
took=$(( $(date +%s%3N) - t0 ))
echo "local-6000-ms $took" >> /out/timing.log
begin; key ctrl+2; sleep 1; key ctrl+1; sleep 1; key End; sleep .5; key Home; sleep .5; row 'Icons, list, End, Home' "$kind"
begin; key ctrl+bracketleft; await 'Files: Documents,' 10; row 'Go back' "$kind"
if grep -Eq 'FilesLoading: shown (Plenty|Documents|Downloads|Home)' $log; then echo 'a loading state flickered for a local folder' >> /out/missing.log; fi
fi

begin; key ctrl+q; for _ in {1..40}; do alive || break; sleep .1; done; row 'Quit' 'local disk'
if alive; then echo 'Files did not quit' >> /out/missing.log; pkill -9 -x LumenFiles || true; fi
kill "$drive_pid" "$stick_pid" 2>/dev/null || true

echo
column -t -s $'\t' /out/table.tsv > /out/table.txt
worst=$(awk -F'\t' '$3 > m { m = $3 } END { print m + 0 }' /out/table.tsv)
echo "Longest the main loop went without turning: $worst ms (limit 250)"
[[ ! -s /out/missing.log ]] || { echo 'Missing:'; sort -u /out/missing.log; }
[[ -n $SLOW_REPORT ]] && exit 0
[[ $worst -le 250 && ! -s /out/missing.log ]]
