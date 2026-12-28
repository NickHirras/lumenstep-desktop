#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Run with xvfb-run inside the disposable editor test image.
set -euo pipefail
tmp=$(mktemp -d)
cleanup() {
    local result=$?
    if [[ -n ${pid:-} ]]; then
        kill -KILL "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    fi
    if (( result )); then
        tail -20 "$tmp/log" >&2 || true
        cat "$state/Session.plist" >&2 || true
    fi
    find "$tmp" -depth -delete
}
trap cleanup EXIT
export HOME="$tmp" GNUSTEP_CONFIG_FILE="$tmp/GNUstep.conf"
export XDG_STATE_HOME="$tmp/state"
cp /etc/GNUstep/GNUstep.conf "$GNUSTEP_CONFIG_FILE"
printf 'GNUSTEP_USER_DIR_LIBRARY=%s/Library\nGNUSTEP_USER_DEFAULTS_DIR=%s/Defaults\n' \
    "$tmp" "$tmp" >>"$GNUSTEP_CONFIG_FILE"
state="$tmp/Library/ApplicationSupport/LumenEditor"
history="$XDG_STATE_HOME/lumenstep/recents/history.json"
app=(build/editor/LumenEditor.app/LumenEditor -GSSuppressAppIcon YES
     -NSInterfaceStyleDefault NSWindows95InterfaceStyle -NSMenuInterfaceStyle NSWindows95InterfaceStyle
     -GSFirstCommandKey Control_L -GSFirstControlKey Super_L)
if [[ -d "$PWD/build/Lumen.theme" ]]; then app+=(-GSTheme "$PWD/build/Lumen.theme"); fi
start_editor() {
    "${app[@]}" "$@" >>"$tmp/log" 2>&1 &
    pid=$!
    window=$(timeout 10 xdotool search --sync --onlyvisible --name '^Editor$' | head -1)
    xdotool windowfocus --sync "$window"
}
# tail --pid opens /dev/null for writing in some containers, which fails there.
wait_exit() {
    for ((i=0; i<100; i++)); do kill -0 "$pid" 2>/dev/null || return 0; sleep .1; done
    echo "Editor did not quit" >&2
    return 1
}
wait_for() {
    for ((i=0; i<100; i++)); do
        if "$@" 2>/dev/null; then return; fi
        sleep .08
    done
    echo "Timed out waiting for $*" >&2
    return 1
}
has_draft() {
    local file
    for file in "$state"/draft-*; do
        if grep -Fxq "$1" "$file" && grep -Fq "${file##*/}" "$state/Session.plist"; then
            return 0
        fi
    done
    return 1
}

touch "$tmp/notes.txt" "$tmp/second file.md" "$tmp/automation.txt"
start_editor -LumenNoRecent YES "$tmp/notes.txt"
xdotool type 'unsaved file'
xdotool key ctrl+n
xdotool type 'scratch'
xdotool key ctrl+equal
wait_for has_draft 'unsaved file'
wait_for has_draft 'scratch'
wait_for grep -q 'zoom.*110' "$state/Session.plist"
[[ ! -s "$tmp/notes.txt" && ! -e "$history" ]]
kill -KILL "$pid"
wait "$pid" 2>/dev/null || [[ $? == 137 ]]
pid=

# The active untitled tab and its caret survive a forced termination.
start_editor
xdotool type ' recovered'
wait_for has_draft 'scratch recovered'
wait_for grep -q 'zoom.*110' "$state/Session.plist"
xdotool key ctrl+bracketleft
xdotool key ctrl+s
wait_for grep -Fxq 'unsaved file' "$tmp/notes.txt"
wait_for grep -Fq 'notes.txt' "$history"

# A second invocation should deliver its arguments, then exit promptly.
timeout 10 "${app[@]}" -LumenNoRecent YES "$tmp/automation.txt" >>"$tmp/log" 2>&1
wait_for grep -Fq "$tmp/automation.txt" "$state/Session.plist"
! grep -Fq 'automation.txt' "$history"
xdotool windowfocus --sync "$window"
xdotool key ctrl+w
timeout 10 "${app[@]}" -- "$tmp/second file.md" >>"$tmp/log" 2>&1
wait_for grep -Fq "$tmp/second file.md" "$state/Session.plist"
wait_for grep -Fq 'second file.md' "$history"
xdotool windowfocus --sync "$window"
xdotool type 'forwarded'
xdotool key ctrl+s
wait_for grep -Fxq 'forwarded' "$tmp/second file.md"
xdotool key ctrl+w
xdotool key ctrl+q
wait_exit
wait "$pid"
pid=
has_draft 'scratch recovered'
if grep -Fq "$tmp/second file.md" "$state/Session.plist"; then
    echo 'Closed file remained in session' >&2
    exit 1
fi
# Closing the window (Ctrl+Shift+W) with dirty file and scratch tabs exits without a modal and restores everything.
start_editor
xdotool key ctrl+bracketleft
xdotool type ' plus unsaved edit'
[[ $(cat "$tmp/notes.txt") == 'unsaved file' ]]
xdotool key ctrl+shift+w
wait_exit
wait "$pid"
pid=
[[ $(cat "$tmp/notes.txt") == 'unsaved file' ]]
has_draft 'scratch recovered'
has_draft 'unsaved file plus unsaved edit'
start_editor
xdotool type '!'
xdotool key ctrl+shift+w
wait_exit
wait "$pid"
pid=
has_draft 'scratch recovered'
has_draft 'unsaved file plus unsaved edit!'
# The system asks Editor to end: at once after typing, and while a question is open.
start_editor
xdotool type '?'
kill -TERM "$pid"
wait_exit
wait "$pid"
pid=
has_draft 'unsaved file plus unsaved edit!?'
start_editor
xdotool type ' kept'
xdotool key ctrl+w
sleep .5
kill -TERM "$pid"
wait_exit
wait "$pid"
pid=
[[ $(cat "$tmp/notes.txt") == 'unsaved file' ]]
has_draft 'scratch recovered'
has_draft 'unsaved file plus unsaved edit!? kept'
echo 'Editor crash recovery, ending when the system asks, silent window-close persistence, shortcuts, save and file forwarding passed'

# GNUstep's argument domain overrides the saved preference for this launch.
for policy in 'After Delay' 'On Focus Change' 'On Window Blur / Close'; do
    file="$tmp/${policy//\//-}.txt"
    touch "$file"
    start_editor '-Auto Save' "$policy" -Delay 1 "$file"
    xdotool type 'autosaved'
    if [[ $policy == 'On Focus Change' ]]; then
        [[ ! -s "$file" ]]
        xdotool key ctrl+n
    fi
    if [[ $policy == 'On Window Blur / Close' ]]; then
        # Letters still on their way when the window loses the keyboard are not in what it saves.
        wait_for has_draft 'autosaved'
        [[ ! -s "$file" ]]
        xdotool windowfocus 0
    fi
    wait_for grep -Fxq 'autosaved' "$file"
    expected=autosaved
    if [[ $policy == 'On Window Blur / Close' ]]; then
        xdotool windowfocus --sync "$window"
        xdotool mousemove --window "$window" 150 150 click 1
        xdotool key ctrl+a
        xdotool type 'on close'
        expected='on close'
    fi
    xdotool key ctrl+q
    wait_exit
    wait "$pid"
    pid=
    grep -Fxq "$expected" "$file"
    echo "Editor auto-save passed ($policy)"
done

# Exercise real AppKit input on both sides of a layout page boundary.
file="$tmp/large.txt"
awk 'BEGIN {for (i=1; i<=24000; ++i) print "record",i}' >"$file"
start_editor "$file"
xdotool key ctrl+g
xdotool type '20000'
xdotool key Return
xdotool type 'updated '
xdotool key ctrl+s
wait_for grep -Fxq 'updated record 20000' "$file"
test "$(wc -l <"$file")" -eq 24000
xdotool key ctrl+f
xdotool type 'record 23001'
xdotool key Return
wait_for grep -q 'length=12}' "$state/Session.plist"
xdotool key Escape
xdotool type 'found'
xdotool key ctrl+s
wait_for grep -Fxq 'found' "$file"
test "$(sed -n '23001p' "$file")" = found
xdotool key ctrl+a
xdotool type 'all replaced'
xdotool key ctrl+s
wait_for grep -Fxq 'all replaced' "$file"
test "$(cat "$file")" = 'all replaced'
xdotool key ctrl+q
wait_exit
wait "$pid"
pid=
echo 'Editor cross-page navigation, find, selection and replacement passed'

# Exercise Ctrl+P Print sheet: Escape cancels without spooling; Return queues vector PDF.
spool="$tmp/spool"
mkdir -p "$spool"
cat >"$tmp/fixture.json" <<EOF
{
  "spoolDir": "$spool",
  "default": "Office_Laser",
  "printers": [
    {"id": "Office_Laser", "name": "Office LaserJet", "status": "Ready", "detail": "2nd Floor", "default": true, "duplex": true, "color": true}
  ]
}
EOF
cat >"$tmp/printable.md" <<'EOF'
# Quarterly Field Report

Printing from **Editor** captures an immutable revision on crisp paper.
EOF
export LUMEN_PRINT_FIXTURE="$tmp/fixture.json" LUMEN_REDUCED_MOTION=YES
start_editor "$tmp/printable.md"
sleep .3
xdotool key ctrl+p
sleep .25
xdotool key Escape
sleep .2
[[ ! -e "$spool/job-41.pdf" ]]
xdotool key ctrl+p
sleep .25
xdotool key Return
wait_for test -s "$spool/job-41.json"
[[ -s "$spool/job-41.pdf" && $(head -c 5 "$spool/job-41.pdf") == '%PDF-' ]]
grep -Fq 'Office_Laser' "$spool/job-41.json"
unset LUMEN_PRINT_FIXTURE LUMEN_REDUCED_MOTION
sleep .15
xdotool key ctrl+q
wait_exit
wait "$pid"
pid=
echo 'Editor Ctrl+P Print sheet cancel and vector PDF spooling passed'
