#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Verifies LUMEN_PERSONAL persistence across GWorkspace launches under native Wayland:
# - Default launch always opens Documents while preserving view/sort, Inspector, and pinned favorites.
# - Opt-in View -> Restore Previous Tabs restores previous tabs and active folder on relaunch.
set -euo pipefail
trap 'echo "Files persistence verification failed on line $LINENO" >&2' ERR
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
    expect_active GWorkspace
    sleep .65
}

mkdir -p "$HOME/Documents/Projects/Fieldwork"
printf '# Fieldwork\n\nSaved personal note.\n' >"$HOME/Documents/Projects/Fieldwork/Note.md"

# Launch 1 (default restoreTabs=NO): pin Fieldwork, open 2nd tab in Assets, switch to Columns, hide Inspector, close
native_launch
for _ in {1..60}; do
    if grep -Fq 'Files: Documents,' /out/Files.log; then break; fi
    sleep .15
done
sleep .5
click 320 310   # Projects
sleep .25
click 530 288   # Select Fieldwork
sleep .25
wtype -M ctrl -k d -m ctrl  # Pin Fieldwork
sleep .3
grep -Fq 'FilesPin: pinned Fieldwork (count=1)' /out/Files.log
click 998 199   # New Tab (2/2)
sleep .3
click 320 347   # Assets in tab 2
sleep .3
click 1069 199  # Columns view in tab 2
sleep .3
click 1032 199  # Hide Inspector
sleep .3
grep -Fq 'FilesInspector: hidden' /out/Files.log
grep -Fq 'FilesView: columns' /out/Files.log
# Close GWorkspace
click 266 198
sleep .8
if wlrctl toplevel list | grep -q '^GWorkspace:'; then exit 1; fi

# Launch 2 (default restoreTabs=NO): must open at Documents (single tab), NOT Assets,
# while preserving Columns view, hidden Inspector, and pinned Fieldwork.
native_launch
for _ in {1..60}; do
    if grep -Fq 'Files: Documents,' /out/Files.log; then break; fi
    sleep .15
done
sleep .5
point 1599 999
grim /out/verify-persist-default.png

grep -Fq 'FilesState: tabs=1 active=1 view=columns inspector=hidden restoreTabs=off' /out/Files.log
if grep -Fq 'Files: Assets,' /out/Files.log; then
    echo "Unexpected Assets restore when restoreTabs is off" >&2
    exit 1
fi

# Verify defaults persisted in GNUstep Defaults (including global view/sort and LumenFilesTabs for vm-check)
grep -rq 'LumenFilesInspectorVisible' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesRestoreTabs' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesViewMode' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesSortKey' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesSortAscending' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesTabs' "$HOME/GNUstep/Defaults"
grep -rq 'Fieldwork' "$HOME/GNUstep/Defaults"

# Click pinned Fieldwork in sidebar (row 0 under Pinned -> y=541) to confirm it is live after restart
click 320 541
sleep .35
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'

# Enable opt-in View -> Restore Previous Tabs via the exported DBusMenu action
for _ in {1..40}; do
    if grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"; then break; fi
    sleep .15
done
bus=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '4p')
path=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '5p')
layout=$(gdbus call --session -d "$bus" -o "$path" -m com.canonical.dbusmenu.GetLayout -- 0 -1 '["label","type","enabled","toggle-type","toggle-state"]')
restore_id=$(python3 -c '
import re, sys
s = sys.argv[1]
m = re.search(r"\((\d+),\s*\{[^}]*'\''label'\'':\s*<'\''Restore Previous Tabs'\''>[^}]*'\''enabled'\'':\s*<true>[^}]*\}", s)
assert m, f"Restore Previous Tabs item not found or disabled in layout: {s}"
print(m.group(1))
' "$layout")
gdbus call --session -d "$bus" -o "$path" -m com.canonical.dbusmenu.Event -- "$restore_id" clicked '<int32 0>' 0 >/dev/null
sleep .35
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
click 320 310   # Projects in Tab 1
sleep .3
click 998 199   # New Tab (2/2)
sleep .3
click 320 347   # Assets in Tab 2
sleep .3
click 266 198   # Close GWorkspace
sleep .8
if wlrctl toplevel list | grep -q '^GWorkspace:'; then exit 1; fi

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
# Click Tab 1 (Projects) in restored tab bar to verify both tabs persisted
click 547 247
sleep .35
grep -Fq 'FilesTab: switched to tab 1/2 (Projects)' /out/Files.log
# Click pinned Fieldwork in sidebar to confirm pinned favorites remain live
click 320 541
sleep .35
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'

if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo 'Verified LUMEN_PERSONAL persistence (default Home launch with saved view/Inspector/pins + opt-in Restore Previous Tabs)' >/out/passed
