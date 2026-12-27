#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Runs inside the container that theme/panel-slow-test starts. See there.
set -euo pipefail
cd /work
rm -rf files kit editor preview
cp -r /source/{files,kit,editor,preview} .
rm -rf /out/*.png /out/*.log /out/*.tsv /out/table.txt 2>/dev/null || true
install -m 755 /out/slowfs /usr/local/bin/slowfs
if [[ -z ${PANEL_KEEP_APPS:-} ]]; then
    {
        mkdir -p build/editor build/preview
        [[ " $PANEL_APPS " != *" editor "* ]] || nice -n 15 bash editor/build.sh
        [[ " $PANEL_APPS " != *" preview "* ]] || nice -n 15 bash preview/build.sh
    } >/out/build.log 2>&1 || { tail -40 /out/build.log; exit 1; }
    [[ " $PANEL_APPS " != *" editor "* ]] || { rm -rf /opt/LumenEditor.app; cp -r build/editor/LumenEditor.app /opt/; }
    [[ " $PANEL_APPS " != *" preview "* ]] || { rm -rf /opt/LumenPreview.app; cp -r build/preview/LumenPreview.app /opt/; }
fi

export LUMEN_PANEL_TEST=1 LUMEN_LOAD_TEST=1 LUMEN_DESKTOP=1 LUMEN_NO_FORWARD=1 HOME=/home/sam
# The apps' own settings go to memory, so a busy disk under the container is
# not counted as a slow folder.
export LUMEN_RUN=$(mktemp -d) XDG_RUNTIME_DIR=$(mktemp -d) GNUSTEP_USER_ROOT=/dev/shm/gs
echo "$LUMEN_TEST_APPEARANCE 1766D8 0" > "$XDG_RUNTIME_DIR/lumen-appearance"
. files/slow-places.sh
slow_places
printf 'Shopping\n\nEggs, rice, tea.\n' > "$HOME/Documents/Shopping.txt"
convert -size 320x240 gradient:'#2f6f4f-#d8e8c0' "$HOME/Documents/Garden.png"
mkdir -p "$HOME/Documents/Plenty"
for n in $(seq -w 1 6000); do : > "$HOME/Documents/Plenty/Item $n.txt"; done

app= program= first= panel= win= doc= other= third=
# Editor or Preview with one of the made-up local files. `doc` is a file on
# the slow places that the app opens, `other` and `third` two more: an app
# that has a file open only brings it forward when asked for it again.
launch() {
    app=$1
    log=/out/$app.log
    : >> "$log"
    case $app in
    editor) program=LumenEditor first=Shopping doc='Meeting notes.txt' other='Plan.md' third='Recipes/Bread.txt'
        bash /work/editor/start "$HOME/Documents/Shopping.txt" >>"$log" 2>&1 & ;;
    preview) program=LumenPreview first=Garden doc='Sunset.png' other='Budget.pdf' third='Holiday 2026/Beach 01.png'
        # Without a file Preview reopens the documents of last time.
        if [[ ${2:-} == bare ]]; then bash /work/preview/start >>"$log" 2>&1 &
        else bash /work/preview/start "$HOME/Documents/Garden.png" >>"$log" 2>&1 & fi ;;
    esac
    win=
    for _ in {1..200}; do
        # By the document in its title, or else by the program's name.
        win=$(xdotool search --onlyvisible --name "$first" 2>/dev/null | head -1) || true
        [[ -n $win ]] || win=$(xdotool search --onlyvisible --classname "$program" 2>/dev/null | head -1) || true
        [[ -z $win ]] || break
        sleep .1
    done
    [[ -n $win ]] || { echo "$app: its window never came" >> /out/missing.log; tail -5 "$log"; slow_verdict; exit 1; }
    xdotool windowfocus "$win"
    sleep 1
}
# The panel's window, once it is on screen.
panel_window() {
    panel=
    for _ in {1..60}; do
        panel=$(xdotool search --onlyvisible --name "^($1)" 2>/dev/null | head -1) || true
        [[ -z $panel ]] || break
        sleep .1
    done
    [[ -n $panel ]] || { echo "$app: no $1 panel came" >> /out/missing.log; return 0; }
    # With no window manager a panel takes the keys once it has been pressed:
    # on its background, between the buttons along its foot.
    local WIDTH=860 HEIGHT=480
    eval "$(xdotool getwindowgeometry --shell "$panel" | grep -E '^(WIDTH|HEIGHT)=')"
    xdotool windowfocus "$panel" 2>/dev/null || true
    xdotool mousemove --window "$panel" $((WIDTH / 2)) $((HEIGHT - 21)) click 1
    sleep .4
}
panel_gone() {
    for _ in {1..40}; do
        xdotool search --onlyvisible --name "^($1)" >/dev/null 2>&1 || { panel=; return 0; }
        sleep .1
    done
    echo "$app: the $1 panel stayed: $2" >> /out/missing.log
    key Escape
    panel=
}
open_panel() { xdotool windowfocus "$win"; sleep .2; key ctrl+o; panel_window 'Open'; }
save_panel() { xdotool windowfocus "$win"; sleep .2; key ctrl+shift+s; panel_window 'Save'; }
type_in() { xdotool type --delay 15 "$1"; sleep .2; }
# Replace what the name field holds.
name_field() { key ctrl+a; type_in "$1"; }
shot() { timeout 10 import -window "${panel:-$win}" "/out/$app-$1.png" 2>/dev/null || timeout 10 import -window root "/out/$app-$1.png" || true; }
# Press a button with the pointer, at the place its last line in the log gave:
# of the waiting pane in the panel, or of the notice in the app's window.
press() {
    local at where=${2:-$panel}
    at=$(grep -F "[$1 " "$log" | tail -1 | sed -E "s/.*\[$1 ([0-9]+) ([0-9]+)\].*/\1 \2/")
    [[ -n $at && -n $where ]] || { echo "$app: no $1 button was offered" >> /out/missing.log; return 0; }
    xdotool mousemove --window "$where" $at
    sleep .2
    xdotool click 1
    sleep .3
}
# An alert of the app: press its default button, at the right of its foot, with
# the pointer. With no window manager it takes no keys before that.
alert_ok() {
    local w WIDTH HEIGHT
    for _ in {1..30}; do
        for w in $(xdotool search --onlyvisible --classname "$program" 2>/dev/null); do
            [[ $w == "$win" || $w == "$panel" ]] && continue
            WIDTH=0 HEIGHT=0
            eval "$(xdotool getwindowgeometry --shell "$w" | grep -E '^(WIDTH|HEIGHT)=')"
            (( WIDTH > 300 && HEIGHT > 80 && HEIGHT < 400 )) || continue
            xdotool mousemove --window "$w" $((WIDTH - 45)) $((HEIGHT - 25)) click 1
            sleep .4
            return 0
        done
        sleep .1
    done
    echo "$app: no alert came: $1" >> /out/missing.log
}
# How many pixels of the panel's waiting pane change in half a second. The
# rest of the panel has a caret that blinks.
moving() {
    local pane
    pane=$(grep -F 'LMPanel: ' "$log" | grep -oE '\{[0-9]+x[0-9]+\+[0-9]+\+[0-9]+\}' | tail -1 | tr -d '{}')
    [[ -n $pane ]] || { echo 0; return 0; }
    timeout 10 import -window "$panel" -crop "$pane" +repage /out/moving-a.png; sleep .5
    timeout 10 import -window "$panel" -crop "$pane" +repage /out/moving-b.png
    compare -metric AE /out/moving-a.png /out/moving-b.png null: 2>&1 | awk '{ if (int($1) > n) n = int($1) } END { print n + 0 }' || true
    rm -f /out/moving-a.png /out/moving-b.png
}
# A window of the app whose title has these words.
titled() {
    for _ in $(seq 1 $(( ${2:-30} * 10 ))); do
        xdotool search --onlyvisible --name "$1" >/dev/null 2>&1 && return 0
        sleep .1
    done
    echo "$app: no window came to be named $1" >> /out/missing.log
}
# The document is in the app's window: Editor names its window after it, Preview says so in its log.
opened() {
    case $app in
    editor) titled "${1%.*}" 40 ;;
    preview) await "Opened document: $1" 40 ;;
    esac
}
quit_app() {
    xdotool windowfocus "$win" 2>/dev/null || true
    key ctrl+q
    for _ in {1..40}; do alive "$program" || break; sleep .1; done
    if alive "$program"; then echo "$app did not quit${1:+ $1}" >> /out/missing.log; pkill -9 -x "$program" || true; fi
    sleep .5
}
# Choose a file in the Open panel as a person does by keyboard: type the folder
# it is in, and its name once the folder is listed. Open then takes it.
choose() {
    begin
    name_field "${1%/*}"
    await "LMPanel: listed ${1%/*}, " 30
    name_field "${1##*/}"
    await "LMPanel: preview of ${1##*/}" 30
    sleep .3
}

rounds() {
launch "$1"
local kind

# ---- A cloud drive: listings and first looks are late, a listed folder answers. ----
if wanted cloud; then
kind='cloud drive'
set_drive $cloudy
begin; open_panel; name_field "$drive"; await "LMPanel: listed $drive, " 30; row "$app: Open, go to the folder" "$kind"
shot cloud-open
begin; name_field 'Holiday 2026'; key Return; await "LMPanel: listed $drive/Holiday 2026, " 30; row "$app: Open, into a subfolder by its name" "$kind"
shot cloud-subfolder
choose "$drive/$doc"; shot cloud-chosen; key Return; panel_gone Open 'a file was chosen on a cloud drive'
opened "$doc"; row "$app: Open, type a name and choose the file" "$kind"
since | grep -Fq "LMLoad: Opening “$doc”" || echo "$app never said it was opening $doc from the cloud drive" >> /out/missing.log
shot cloud-opened
begin; open_panel; sleep 1; key Escape; panel_gone Open 'Escape on a cloud drive'; row "$app: Open, Cancel" "$kind"
set_drive $quick
fi

# ---- Every call late, nothing cached: the worst a network share or phone does. ----
if wanted harsh; then
kind='every call late'
set_drive $harsh
begin; open_panel; name_field "$drive/Recipes"; await 'LMPanel: Opening' 10; sleep .3; moved=$(moving); shot harsh-loading
await "LMPanel: listed $drive/Recipes, " 30; row "$app: Open, go to a folder" "$kind"
[[ ${moved:-0} -gt 0 ]] || echo "$app: the indicator of a folder being opened in the panel stood still" >> /out/missing.log
shot harsh-listed
begin; key Escape; panel_gone Open 'Escape while every call is late'; row "$app: Open, Cancel while it loads" "$kind"
set_drive $quick
fi

# ---- A disc that spins up, then seeks slowly for every file. ----
if wanted disc; then
kind='disc spinning up'
set_stick hang=1 limit=8
( sleep 6; set_stick $seeking ) &
begin; open_panel; name_field "$plugged"; sleep 12; row "$app: Open, go to it while it spins up" "$kind"
shot disc-open
kind='slow seeks'
begin; name_field "$plugged/Holiday 2026"; await "LMPanel: listed $plugged/Holiday 2026, " 40; row "$app: Open, a folder of 24 pictures" "$kind"
begin; name_field "$plugged/$doc"; await "LMPanel: preview of $doc shown" 40; row "$app: Open, the preview of a file" "$kind"
shot disc-preview
key Escape; panel_gone Open 'Escape on a disc'
set_stick $quick
fi

# ---- A drive that answers the listing, then stops and refuses. ----
if wanted failing; then
kind='failing drive'
set_stick $quick
open_panel; name_field "$plugged"; await "LMPanel: listed $plugged, " 20
set_stick hang=1 limit=5
begin; name_field "$plugged/Recipes"; await 'could not be read' 30; row "$app: Open, a folder that fails after 5 s" "$kind"
shot failing
set_stick $quick
begin; press 'Try Again'; await "LMPanel: listed $plugged/Recipes, " 20; row "$app: Open, Try Again with the pointer" "$kind"
since | grep -Fq "LMPanel: listed $plugged/Recipes, " || echo "$app: Try Again did not list the folder" >> /out/missing.log
set_stick hang=1 limit=5
begin; name_field "$plugged/Taxes"; await 'could not be read' 30; press 'Go Back'; await 'LMPanel: ready' 10; row "$app: Open, Go Back with the pointer" "$kind"
set_stick $quick
key Escape; panel_gone Open 'Escape on a failing drive'
# A file that stops and fails while the app opens it.
open_panel; choose "$plugged/$other"
begin; set_stick hang=1 limit=5; key Return; panel_gone Open 'a file was chosen on a failing drive'
await "LMLoad: Opening “$other”" 10; await 'LMLoad: notice gone' 20; sleep 1; row "$app: Open a file that fails after 5 s" "$kind"
timeout 10 import -window root "/out/$app-failing-file.png" || true
set_stick $quick
# Editor says it in an alert, Preview in its window.
[[ $app != editor ]] || alert_ok 'the file could not be read'
sleep .5; xdotool windowfocus "$win"; sleep .3
fi

# ---- A place that never answers. ----
if wanted silent; then
kind='never answers'
set_drive hang=1 limit=600
begin; open_panel; name_field "$drive/Taxes"; await 'is not answering' 25; row "$app: Open, go to a folder" "$kind"
shot silent
begin; [[ -z $panel ]] || xdotool windowsize "$panel" 520 420; sleep 1; shot silent-compact; row "$app: Open, resize the panel meanwhile" "$kind"
begin; key Escape; panel_gone Open 'Cancel while the folder is silent'; row "$app: Open, Cancel while it is silent" "$kind"
set_drive $quick
# The file is chosen, and then its place stops answering.
open_panel; choose "$drive/$third"
begin; set_drive hang=1 limit=600; key Return; panel_gone Open 'a file was chosen and its place went silent'
await "LMLoad: Opening “${third##*/}”" 10; shot silent-file-opening; await 'is not answering' 25; row "$app: Open a file that never answers" "$kind"
shot silent-file
begin; press 'Stop' "$win"; await "LMLoad: stopped ${third##*/}" 5; await 'LMLoad: notice gone' 5; row "$app: Stop with the pointer" "$kind"
since | grep -Fq "LMLoad: stopped ${third##*/}" || echo "$app: Stop did not stop opening $third" >> /out/missing.log
set_drive $quick
open_panel; choose "$drive/$other"
begin; set_drive hang=1 limit=600; key Return; panel_gone Open 'a second file was chosen and its place went silent'
await "LMLoad: Opening “$other”" 10; xdotool windowfocus "$win"; sleep .3; key Escape; await "LMLoad: stopped $other" 5; row "$app: Stop with Escape" "$kind"
since | grep -Fq "LMLoad: stopped $other" || echo "$app: Escape did not stop opening $other" >> /out/missing.log
# The app is closed while the panel waits, and while a file is still opening.
# A panel keeps the keys from the app's own window, so the app is asked to end as the session asks it.
begin; open_panel; name_field "$drive/Big"; sleep 2; pkill -TERM -x "$program" || true
for _ in {1..40}; do alive "$program" || break; sleep .1; done
# An app that ends through its own run loop (LMLifetime) hears of it when the
# panel is out of the way, on any folder. The silent one must not keep it then.
if alive "$program"; then
    echo "$app: ends once its panel is canceled"
    key Escape
    for _ in {1..40}; do alive "$program" || break; sleep .1; done
fi
row "$app: Asked to quit while the panel waits" "$kind"
if alive "$program"; then
    echo "$app did not quit while its panel waited for a silent folder" >> /out/missing.log
    pkill -9 -x "$program" || true
fi
set_drive $quick
sleep .5
launch "$app"
open_panel; choose "$drive/$third"
begin; set_drive hang=1 limit=600; key Return; panel_gone Open 'a file was chosen before quitting'
await "LMLoad: Opening “${third##*/}”" 10; xdotool windowfocus "$win"; key ctrl+q
for _ in {1..40}; do alive "$program" || break; sleep .1; done
row "$app: Quit while a file is opening" "$kind"
if alive "$program"; then
    echo "$app did not quit while a file was opening from a silent place" >> /out/missing.log
    pkill -9 -x "$program" || true
fi
set_drive $quick
sleep .5
if wanted cloud; then
    # The app reopens the documents of last time. One is left on the drive, which is silent the next time.
    # Building the first window keeps the main thread on any start, as in Files:
    # the row says what a silent drive adds to that.
    begin; launch "$app"; build=$(worst_since)
    begin; open_panel; choose "$drive/$doc"; key Return; panel_gone Open 'a file was chosen to leave open'; opened "$doc"
    quit_app 'with a document from the drive open'
    begin; set_drive hang=1 limit=600; launch "$app" bare; row "$app: Start with last time's document there, beyond a usual start" "$kind" "$build"
    echo "$app start: building the window alone blocks $build ms" >> /out/timing.log
    await "LMLoad: Opening “$doc”" 10
    shot silent-start
else
    launch "$app"
fi
# A panel starts in the folder a file was last chosen from, which is silent now.
begin; set_drive hang=1 limit=600; open_panel; await 'is not answering' 25; row "$app: Open, starting where a file was last chosen" "$kind"
begin; key Escape; panel_gone Open 'Cancel where the panel started'; row "$app: Open, Cancel there" "$kind"
set_drive $quick
fi

# ---- Save: the name is checked, and then the place stops answering. ----
if wanted save && [[ $app == editor ]]; then
kind='stops answering'
set_drive $quick
begin; save_panel; name_field "$drive"; await "LMPanel: listed $drive, " 20; name_field 'Shopping list.txt'; sleep .5
begin; set_drive hang=1 limit=600; key Return; await 'LMPanel: Checking' 10; shot save-checking
await 'is not answering' 25; row "$app: Save onto a place that stops answering" "$kind"
shot save-silent
begin; press 'Stop'; await 'LMPanel: ready' 5; row "$app: Save, Stop with the pointer" "$kind"
since | grep -Fq 'LMPanel: ready' || echo "$app: Stop did not give the Save panel back" >> /out/missing.log
begin; key Return; await 'is not answering' 25; key Escape; panel_gone Save 'Cancel while the check is silent'; row "$app: Save, Cancel while it is silent" "$kind"
set_drive $quick
[[ ! -e "$cloud/Shopping list.txt" ]] || echo "$app saved onto the place that had stopped answering" >> /out/missing.log
kind='local disk'
begin; save_panel; name_field "$HOME/Documents"; sleep .5; name_field 'Shopping list.txt'; sleep .3; key Return; panel_gone Save 'a local name was given'
for _ in {1..40}; do [[ -s "$HOME/Documents/Shopping list.txt" ]] && break; sleep .1; done
row "$app: Save As in a local folder" "$kind"
[[ -s "$HOME/Documents/Shopping list.txt" ]] || echo "$app: Save As in a local folder wrote nothing" >> /out/missing.log
since | grep -Eq 'LMPanel: (Checking|Opening)' && echo "$app: a waiting state flickered for a local Save" >> /out/missing.log
fi

# ---- Unplugged in the middle of a listing. ----
if wanted unplugged; then
kind='unplugged'
set_stick list=4000 stat=300
# Killed, as when the program behind a mount dies: the mount stays and refuses. Unmounted cleanly it is an empty folder.
begin; open_panel; name_field "$plugged/Big"; sleep 1.5; kill -9 "$stick_pid"; await 'was disconnected' 20; row "$app: Open, pulled out while listing" "$kind"
shot unplugged
begin; key Escape; panel_gone Open 'Escape after the drive was pulled out'; row "$app: Open, Cancel afterwards" "$kind"
plug_stick
fi

# ---- Reduced motion: every state still appears and nothing moves. ----
if wanted motion; then
kind='reduced motion'
quit_app
set_drive $harsh
export LUMEN_REDUCED_MOTION=YES
launch "$app"
begin; open_panel; name_field "$drive/Taxes"; await 'LMPanel: Opening' 10; sleep .3; moved=$(moving); shot motion-opening
await "LMPanel: listed $drive/Taxes, " 30; row "$app: Open, go to a folder" "$kind"
[[ ${moved:-1} -eq 0 ]] || echo "$app: with reduced motion $moved pixels moved in the panel while a folder was opening" >> /out/missing.log
since | grep -Fq 'LMPanel: Opening' || echo "$app: with reduced motion the opening state did not appear in the panel" >> /out/missing.log
key Escape; panel_gone Open 'Escape with reduced motion'
unset LUMEN_REDUCED_MOTION
set_drive $quick
quit_app
launch "$app"
fi

# ---- An ordinary folder: nothing late, and no waiting state for it. ----
if wanted local; then
kind='local disk'
begin; open_panel; name_field "$HOME/Documents/Plenty"; await "LMPanel: listed $HOME/Documents/Plenty, " 30; row "$app: Open, a folder of 6000 files" "$kind"
shot local
begin; key Escape; panel_gone Open 'Escape in a local folder'; row "$app: Open, Cancel" "$kind"
if grep -Eq "LMPanel: (Opening|Checking) “(Plenty|Documents|sam|home)”" "$log"; then echo "$app: a waiting state flickered for a local folder" >> /out/missing.log; fi
if grep -Eq 'LMLoad: Opening “(Shopping.txt|Garden.png)”' "$log"; then echo "$app: a notice flickered for a local file" >> /out/missing.log; fi
fi

begin; quit_app; row "$app: Quit" 'local disk'
}

for one in $PANEL_APPS; do rounds "$one"; done
slow_verdict
