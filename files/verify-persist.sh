#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Verifies LUMEN_PERSONAL persistence across LumenFiles launches under native Wayland:
# - Default launch always opens Documents while preserving view/sort, Inspector, and pinned favorites.
# - Opt-in View -> Restore Previous Tabs restores previous tabs and active folder on relaunch.
set -euo pipefail
trap 'echo "Files persistence verification failed on line $LINENO" >&2' ERR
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
expect_active() {
    for _ in {1..50}; do
        if wlrctl toplevel list state:active | grep -q "^$1:"; then return; fi
        sleep .1
    done
    echo "Expected active app $1" >&2
    exit 1
}
native_launch() {
    click 608 945
    expect_active LumenFiles
    sleep .65
}

invoke_menu_label() {
    local label=$1 layout item_id
    for _ in {1..40}; do
        if grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"; then break; fi
        sleep .15
    done
    bus=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '4p')
    path=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '5p')
    layout=$(gdbus call --session -d "$bus" -o "$path" -m com.canonical.dbusmenu.GetLayout -- 0 -1 '["label","type","enabled","toggle-type","toggle-state"]')
    item_id=$(python3 -c '
import re, sys
s, want = sys.argv[1], sys.argv[2]
m = re.search(r"\((\d+),\s*\{[^}]*'\''label'\'':\s*<'\''" + re.escape(want) + r"'\''>[^}]*'\''enabled'\'':\s*<true>[^}]*\}", s)
assert m, f"{want} item not found or disabled in layout: {s}"
print(m.group(1))
' "$layout" "$label")
    gdbus call --session -d "$bus" -o "$path" -m com.canonical.dbusmenu.Event -- "$item_id" clicked '<int32 0>' 0 >/dev/null
    sleep .35
}

if [[ -n ${LUMEN_RECENTS_TEST:-} ]]; then
    source /work/files/verify-recents.sh
    exit 0
fi

# A fresh profile keeps these global list preferences independent of the
# ordinary tab and Favorites migration tests.
if [[ -n ${LUMEN_COLUMNS_TEST:-} ]]; then
    test "$LUMEN_SESSION_TEST" = 1
    test "$LUMEN_PERSONAL" = 1
    folder="$HOME/Documents"
    printf 'work' >"$folder/Notes.md"
    printf 'a longer file' >"$folder/Minutes.txt"
    chmod 0750 "$folder/Notes.md"
    prefs() { defaults read LumenFiles LumenFilesListColumns; }
    native_launch
    sleep 1
    point 819 295
    echo rdown >&3; sleep .07; echo rup >&3; sleep .4
    grim /out/header.png
    click 893 506 # Include Time
    prefs | grep -Fq 'time = 1'
    for n in 3 4 5 6; do
        wtype -M ctrl -M shift -k l -m shift -m ctrl
        sleep .25
        wtype -k Home
        for ((i=1;i<n;i++)); do wtype -k Down; done
        wtype -k Return
        sleep .32
    done
    for field in size permissions owner group; do prefs | grep -q "$field"; done
    point 1599 999
    grim /out/overflow.png
    wtype -M ctrl -k i -m ctrl
    sleep .08
    grim /out/inspector-motion.png
    sleep .4
    grim /out/details.png
    click 1050 295 # Permissions
    defaults read LumenFiles LumenFilesFolderViews | grep -q 'sortKey = 4'
    # Resize Kind by dragging its trailing edge.
    point 755 295
    echo down >&3; sleep .1
    point 767 295
    echo up >&3; sleep .35
    prefs | grep -q 'kind = 124'
    click 1331 207
    sleep 1
    native_launch
    sleep .8
    prefs | grep -q 'kind = 124'
    defaults read LumenFiles LumenFilesFolderViews | grep -q 'sortKey = 4'
    grim /out/restarted.png
    wtype -M ctrl -M shift -k l -m shift -m ctrl
    sleep .3
    wtype -k End -k Return
    sleep .4
    prefs | grep -Fq 'time = 0'
    if prefs | grep -q permissions; then exit 1; fi
    echo 'Verified list metadata, time, width, sort, persistence and reset' >/out/passed
    exit 0
fi

# A separate disposable profile exercises migration independently of the tab
# restoration preferences below.
if [[ -n ${LUMEN_FAVORITES_TEST:-} ]]; then
    test "$LUMEN_SESSION_TEST" = 1
    test "$LUMEN_PERSONAL" = 1
    domain=LumenFiles
    docs="$HOME/Documents"
    mkdir -p "$docs"/{Projects/Fieldwork,Archive/Fieldwork}
    touch "$docs/Projects/Fieldwork/Project.txt"
    touch "$docs/Archive/Fieldwork/Archive.txt" "$docs/Archive/Fieldwork/Plan.md"
    defaults write "$domain" LumenFilesPinnedFavorites "(\"$docs/Projects/Fieldwork\",\"$docs/Archive/Fieldwork\",\"$docs/Projects/Fieldwork\",\"$docs/Assets\",\"$docs/Offline\")"
    check_favorites() {
        defaults read "$domain" LumenFilesFavorites | python3 -c '
import re, sys
paths = re.findall(r"\"([^\"]+)\"", sys.stdin.read())
expected = ["lumen://Recents"] + [sys.argv[1] + suffix for suffix in sys.argv[2:]]
assert paths == expected, (paths, expected)' "$docs" "$@"
    }
    restore_defaults() {
        point 317 250
        echo rdown >&3; sleep .07; echo rup >&3
        sleep .4
        grim /out/restore.png
        wtype -k Down -k Return
        sleep .45
    }
    native_launch
    sleep 1
    click 320 453
    grep -Fq 'Files: Fieldwork, 1 items' /out/Files.log
    click 320 487
    grep -Fq 'Files: Fieldwork, 2 items' /out/Files.log
    point 1599 999
    grim /out/migrated.png
    custom=(/Projects/Fieldwork /Archive/Fieldwork /Offline)
    check_favorites '' /Projects /Assets /Notes "${custom[@]}"
    click 320 521
    sleep 3.4
    grim /out/unavailable.png
    grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 2 items'
    check_favorites '' /Projects /Assets /Notes "${custom[@]}"
    click 320 351
    sleep .25
    wtype -s 40 -M ctrl -k d -m ctrl
    sleep .4
    check_favorites '' /Assets /Notes "${custom[@]}"
    grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Projects,'
    test -f "$docs/Projects/Fieldwork/Project.txt"
    restore_defaults
    restore_defaults
    check_favorites '' /Assets /Notes "${custom[@]}" /Projects
    click 1331 207
    sleep 1
    defaults write "$domain" LumenFilesFavorites '()'
    native_launch
    sleep .8
    point 1599 999
    grim /out/empty.png
    restore_defaults
    check_favorites '' /Projects /Assets /Notes
    echo 'Verified migration, duplicates, offline and empty Favorites, removal and idempotent restore' >/out/passed
    exit 0
fi

mkdir -p "$HOME/Documents/Projects/Fieldwork"
printf '# Fieldwork\n\nSaved personal note.\n' >"$HOME/Documents/Projects/Fieldwork/Note.md"

# Launch 1 (default restoreTabs=NO): pin Fieldwork, open 2nd tab in Assets, switch to Columns, hide Inspector, close
native_launch
for _ in {1..60}; do
    if grep -Fq 'Files: Documents,' /out/Files.log; then break; fi
    sleep .15
done
sleep .5
click 320 351   # Projects
sleep .25
click 530 336   # Select Fieldwork
sleep .25
wtype -M ctrl -k d -m ctrl  # Pin Fieldwork
sleep .3
grep -Fq 'FilesPin: pinned Fieldwork (count=6)' /out/Files.log
click 1055 255  # New Tab (2/2)
sleep .3
click 320 385   # Assets in tab 2
sleep .3
click 986 255   # Columns view in tab 2
sleep .3
click 1127 255  # Hide Inspector
sleep .3
grep -Fq 'FilesInspector: hidden' /out/Files.log
grep -Fq 'FilesView: columns' /out/Files.log
# Close LumenFiles
click 1331 207
sleep .8
if wlrctl toplevel list | grep -q '^LumenFiles:'; then exit 1; fi

# Launch 2 (default restoreTabs=NO): must open at Documents (single tab), NOT Assets,
# keeping uncustomized Documents on the default List view while remembering Assets's Columns override,
# hidden Inspector, and pinned Fieldwork.
native_launch
for _ in {1..60}; do
    if grep -Fq 'Files: Documents,' /out/Files.log; then break; fi
    sleep .15
done
sleep .5
point 1599 999
grim /out/verify-persist-default.png

grep -Fq 'FilesState: tabs=1 active=1 view=list inspector=hidden restoreTabs=off' /out/Files.log
if grep -Fq 'Files: Assets,' /out/Files.log; then
    echo "Unexpected Assets restore when restoreTabs is off" >&2
    exit 1
fi

# Verify defaults persisted in GNUstep Defaults (including global view/sort, per-folder overrides, and LumenFilesTabs for vm-check)
grep -rq 'LumenFilesInspectorVisible' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesRestoreTabs' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesViewMode' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesSortKey' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesSortAscending' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesFolderViews' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesTabs' "$HOME/GNUstep/Defaults"
grep -rq 'Fieldwork' "$HOME/GNUstep/Defaults"
defaults read LumenFiles LumenFilesFolderViews | grep -Fq "$HOME/Documents/Assets"

# Click Fieldwork at the end of Favorites to confirm it is live after restart (and uncustomized -> List)
click 320 453
sleep .35
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'

# Click Assets in sidebar: must restore its saved per-folder Columns view!
click 320 385
sleep .35
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Assets,'

# Promote Assets's Columns view to the global default via View -> Use as Default View,
# verify Projects inherits Columns, override Projects to Grid and reset it via View -> Reset Folder View.
invoke_menu_label 'Use as Default View'
grep -Fq 'FilesDefaultView: view=columns sort=0 asc=1' /out/Files.log
defaults read LumenFiles LumenFilesViewMode | grep -q ' 2'

click 320 351   # Uncustomized Projects now inherits the new Columns default
sleep .3
wtype -M ctrl -k 2 -m ctrl  # Override Projects to Grid
sleep .3
defaults read LumenFiles LumenFilesFolderViews | grep -Fq "$HOME/Documents/Projects"
invoke_menu_label 'Reset Folder View'
grep -Fq 'FilesFolderViewReset: Projects' /out/Files.log

# Enable opt-in View -> Restore Previous Tabs via the exported DBusMenu action
invoke_menu_label 'Restore Previous Tabs'
grep -Fq 'FilesRestoreTabs: on' /out/Files.log
# Verify View -> Restore Previous Tabs now shows checked state
layout_after=$(gdbus call --session -d "$bus" -o "$path" -m com.canonical.dbusmenu.GetLayout -- 0 -1 '["label","enabled","toggle-type","toggle-state"]')
python3 -c '
import re, sys
s = sys.argv[1]
m = re.search(r"\(\d+,\s*\{[^}]*'\''label'\'':\s*<'\''Restore Previous Tabs'\''>[^}]*'\''toggle-state'\'':\s*<1>[^}]*\}", s)
assert m, f"Restore Previous Tabs not checked after toggle: {s}"
' "$layout_after"

# Prepare 2 tabs (Tab 1: Projects, Tab 2: Assets) and close
click 320 351   # Projects in Tab 1
sleep .3
click 1055 255  # New Tab (2/2)
sleep .3
click 320 385   # Assets in Tab 2
sleep .3
click 1331 207  # Close LumenFiles
sleep .8
if wlrctl toplevel list | grep -q '^LumenFiles:'; then exit 1; fi

# Launch 3 (opt-in restoreTabs=YES): verify Assets and both tabs ARE restored
native_launch
for _ in {1..60}; do
    if grep -Fq 'Files: Assets,' /out/Files.log; then break; fi
    sleep .15
done
sleep .5
point 1599 999
grim /out/verify-persist-restored.png

grep -Fq 'FilesState: tabs=2 active=2 view=columns inspector=hidden restoreTabs=on' /out/Files.log
# Click Tab 1 (Projects) in restored integrated header tab bar to verify both tabs persisted
click 389 207
sleep .35
grep -Fq 'FilesTab: switched to tab 1/2 (Projects)' /out/Files.log
# Click pinned Fieldwork in sidebar to confirm pinned favorites remain live
click 320 453
sleep .35
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'

if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo 'Verified LUMEN_PERSONAL persistence (default Home launch with saved view/Inspector/pins + opt-in Restore Previous Tabs)' >/out/passed
