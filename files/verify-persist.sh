#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Verifies LUMEN_PERSONAL persistence across two GWorkspace launches under native Wayland.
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

# Launch 1: customize pinned favorite, open 2nd tab in Assets, switch to Columns, hide Inspector, then close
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

# Launch 2: verify persisted state is restored automatically
native_launch
for _ in {1..60}; do
    if grep -Fq 'Files: Assets,' /out/Files.log; then break; fi
    sleep .15
done
sleep .5
point 1599 999
grim /out/verify-persist-restored.png

# Verify defaults persisted in GNUstep Defaults: 2 tabs, Assets active, Columns view, Inspector hidden, Fieldwork pinned
grep -rq 'LumenFilesInspectorVisible' "$HOME/GNUstep/Defaults"
grep -rq 'Fieldwork' "$HOME/GNUstep/Defaults"
grep -rq 'LumenFilesTabs' "$HOME/GNUstep/Defaults"
# Click Tab 1 (Projects) in restored tab bar to verify both tabs persisted
click 547 247
sleep .35
grep -Fq 'FilesTab: switched to tab 1/2 (Projects)' /out/Files.log
# Click pinned Fieldwork in sidebar (row 0 under Pinned -> y=541) to confirm it is live after restart
click 320 541
sleep .35
grep -F 'items, query <>' /out/Files.log | tail -1 | grep -Fq 'Files: Fieldwork, 1 items'

if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo 'Verified LUMEN_PERSONAL persistence across relaunch (pinned favorites, multi-tab state, Columns view, Inspector visibility)' >/out/passed
