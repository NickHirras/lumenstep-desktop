#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Isolated Podman build, Objective-C unit tests, and headless native Wayland
# verification (unified header, DBusMenu, org.lumenstep.MCP, click-to-scrub,
# light/dark/compact screenshots, and Purposeful Lifetime background recording).
set -euo pipefail

if [[ ${1:-} != session ]]; then
    cd "$(dirname "$0")/.."
    out=build/recorder
    mkdir -p "$out/LumenHeader.bundle/Resources"
    rm -f "$out"/{passed,labwc.log,recorder.log}
    test -f build/Lumen.theme/Lumen || ./lumen build

    # Compile updated LumenHeader.bundle so desktop/app-icons.h Recorder glyph is verified too
    podman run --rm --network=none --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
        -v "$PWD/desktop:/work/desktop:ro" -v "$PWD/kit:/work/kit:ro" -v "$PWD/$out:/out" \
        "${LUMEN_TEST_IMAGE:-localhost/lumen-desktop}" bash -ec '
        echo "{ NSExecutable = LumenHeader; NSPrincipalClass = LumenHeader; }" >/out/LumenHeader.bundle/Resources/Info-gnustep.plist
        nice -n 15 gcc $(gnustep-config --objc-flags) -std=gnu11 -Wall -shared \
            -o /out/LumenHeader.bundle/LumenHeader /work/desktop/LumenHeader.m \
            $(gnustep-config --gui-libs)'

    podman run --rm --init --network=none --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
        --security-opt mask=/usr/bin/Xwayland \
        -e HOME=/home/lumen -e LUMEN_NATIVE=1 -e LUMEN_DESKTOP=1 -e XDG_RUNTIME_DIR=/tmp/runtime \
        -e LUMEN_RECORDER_TEST=1 -e LUMEN_RECORDER_DEMO=1 \
        -e LUMEN_RECORDER_NOTE_TEST=/tmp/recorder-notes \
        -e WLR_RENDERER=pixman -e WLR_BACKENDS=headless -e WLR_HEADLESS_OUTPUTS=1 \
        -v "$PWD/desktop:/desktop:ro" -v "$PWD/kit:/work/kit:ro" -v "$PWD/recorder:/work/recorder:ro" \
        -v "$PWD/notes:/work/notes:ro" -v "$PWD/recorder/notes-fixture:/usr/bin/lumen-notes:ro" \
        -v "$PWD/$out/LumenHeader.bundle:/opt/LumenHeader.bundle:ro" \
        -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" -v "$PWD/$out:/work/build/recorder" \
        "${LUMEN_TEST_IMAGE:-localhost/lumen-desktop}" bash -ec '
        cd /work
        bash recorder/build.sh
        nice -n 15 gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Irecorder \
            -o /tmp/recorder-tests \
            recorder/tests.m recorder/LRModels.m recorder/LRViews.m notes/LN{Recording,Library,Diagram,Capture}.m \
            -Wl,--wrap=ftruncate $(gnustep-config --gui-libs) $(pkg-config --cflags --libs cairo) -lm
        mkdir -m700 "$LUMEN_RECORDER_NOTE_TEST"
        /tmp/recorder-tests

        mkdir -m700 "$XDG_RUNTIME_DIR"
        mkdir -p "$HOME/GNUstep/Library"
        python3 /desktop/decorations.py
        cp -r /desktop/config /tmp/config
        sed -i "/<keyboard>/a <keybind key=\"F8\"><action name=\"ResizeTo\" width=\"960\" height=\"620\"/><action name=\"MoveTo\" x=\"320\" y=\"190\"/></keybind>" /tmp/config/rc.xml
        sed -i "/<keyboard>/a <keybind key=\"F10\"><action name=\"ResizeTo\" width=\"320\" height=\"560\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind>" /tmp/config/rc.xml
        LD_LIBRARY_PATH=/opt/lumen LC_ALL=C.UTF-8 LUMEN_SESSION=1 timeout 120 dbus-run-session -- /opt/lumen/labwc-native \
            -C /tmp/config -S "bash /work/recorder/test.sh session" 2>build/recorder/labwc.log'

    if ! test -s "$out/passed"; then
        tail -n 40 "$out"/{session,labwc,recorder}.log 2>/dev/null || true
        exit 1
    fi
    cat "$out/passed"
    exit 0
fi

trap '/opt/lumen/labwc-native --exit' EXIT
cd /work/build/recorder
export PATH="/opt/lumen:$PATH"
export LUMEN_RECORDER_APP="$PWD/LumenRecorder.app/LumenRecorder"
export LUMEN_RECORDER_DATA_DIR="/tmp/recorder-session-store"

gpbs --no-fork >pasteboard.log 2>&1 &
wlr-randr --output HEADLESS-1 --custom-mode 1600x1000

: >recorder.log
bash /work/recorder/start >>recorder.log 2>&1 &
pid=$!

for _ in {1..60}; do
    if grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active" 2>/dev/null; then break; fi
    sleep 0.1
done
grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"
grep -q libgnustep-wayland "/proc/$pid/maps"
grep -q Lumen.theme/Lumen "/proc/$pid/maps"

# Verify the global menu, including the shared sidebar commands.
bus=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '4p')
path=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '5p')
gdbus call --session --dest "$bus" --object-path "$path" \
    --method com.canonical.dbusmenu.GetLayout -- 0 -1 '[]' >menu.txt
for menu_title in "Quit Recorder" "Save Transcript" "Copy Transcript" "Add to Notes" "Add to Notes with Transcript" "Meeting" "Skip Back 15 Seconds" "Toggle Sidebar" "Reset Sidebar"; do
    grep -q "$menu_title" menu.txt
done

# Wait for org.lumenstep.recorder MCP export on session D-Bus
for _ in {1..50}; do
    if gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
        --method org.lumenstep.MCP.GetContext >/tmp/mcp-ctx.txt 2>/dev/null; then
        break
    fi
    sleep 0.1
done
grep -Eq 'recording_count[^0-9]*2' /tmp/mcp-ctx.txt

# Waits up to $1 tenths of a second for the rest of the line to succeed, or says what did not happen.
until_true() {
    local tenths=$1 what=$2 i
    shift 2
    for ((i = 0; i < tenths; i++)); do
        "$@" && return 0
        sleep 0.1
    done
    echo "Recorder session test: $what" >&2
    # What Recorder's threads and the compositor's were doing then: state, where each sleeps and in which call,
    # and its time on a processor and waiting for one, in nanoseconds. Keys, resizing and a new drawing all
    # pass through the compositor.
    local task
    for task in /proc/"$pid"/task/* /proc/"$(pgrep -o labwc-native)"/task/*; do
        echo "  $(cat "$task/comm") $(cut -d' ' -f3 "$task/stat") $(cat "$task/wchan") syscall $(cut -d' ' -f1 "$task/syscall" 2>/dev/null) ran/waited $(cut -d' ' -f1,2 "$task/schedstat" 2>/dev/null)" >&2
    done
    wlrctl toplevel list >&2 || true
    return 1
}
active() { wlrctl toplevel list state:active | grep -q '^LumenRecorder:'; }
# Whether the window is drawn in $1 (dark or light), by its mean brightness out of 255.
drawn() {
    local mean
    mean=$(grim -t ppm -g '320,190 960x620' - | python3 -c 'import sys; d = sys.stdin.buffer.read()[-960 * 620 * 3:]; print(sum(d) // len(d))')
    [[ $mean ]] || return 1
    if [[ $1 == dark ]]; then ((mean < 128)); else ((mean >= 128)); fi
}
says() { mcp "search_recordings" '{"query":"Slow Take"}' >/tmp/mcp-again.txt && grep -q "$1" /tmp/mcp-again.txt; }
wtype -k F8 -s 350
grim -g '320,190 960x620' recorder-light.png

# The first keystroke can browse recordings without playing or recording.
for key in End Home; do
    wtype -k "$key" -s 250
    gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
        --method org.lumenstep.MCP.GetContext >"/tmp/initial-$key"
done
python3 - <<'CHECK'
import ast, json
from pathlib import Path
def selected(key):
    context = json.loads(ast.literal_eval(Path('/tmp/initial-' + key).read_text())[0])
    assert not context['is_playing'] and not context['active_recording_id']
    return context['selected_recording']['recording_id']
assert selected('End') != selected('Home')
CHECK

# Seek via live MCP and verify position updates
gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
    --method org.lumenstep.MCP.Perform "open_recording" '{"query":"Design Review","seek_seconds":19.4}' >/tmp/mcp-open.txt
grep -Eq 'ok[^a-z]*true' /tmp/mcp-open.txt

# Fold and return through the recording list without starting playback or
# seeking away from the chosen word.
wtype -M ctrl -k b -m ctrl -s 300
grim -g '320,190 960x620' recorder-folded.png
wtype -M alt -k Left -m alt -s 300 -k Return -s 300
gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
    --method org.lumenstep.MCP.GetContext >/tmp/mcp-folded.txt
python3 - <<'PY'
import ast, json, math
def reply(name):
    with open(f'/tmp/mcp-{name}.txt') as file:
        return json.loads(ast.literal_eval(file.read())[0])
opened, folded = reply('open'), reply('folded')
assert opened['recording_id'] == folded['selected_recording']['recording_id']
assert not folded['is_playing'] and math.isclose(folded['position_seconds'], 19.4)
PY
wtype -M ctrl -k b -m ctrl -s 300

# Search via Ctrl+F
wtype -M ctrl -k f -m ctrl -s 150 'diarization' -s 250
grim -g '320,190 960x620' recorder-search.png
# A reference from Notes must escape an unrelated search in an already
# running Recorder. Exercise the real launcher and session bus forwarder.
selected() {
    gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
        --method org.lumenstep.MCP.GetContext >/tmp/selection &&
        grep -q "$1" /tmp/selection
}
LUMEN_APP_ID=org.lumenstep.notes /tmp/recorder-tests --open lumen-recording:demo-memo-release-notes
until_true 50 "Notes could not open the memo" selected demo-memo-release-notes
test ! -e "$XDG_RUNTIME_DIR/lumen-recorder-mic.json"
wtype -k Escape -s 200
rm -f "$LUMEN_RECORDER_NOTE_TEST/request"
wtype -M ctrl -M shift -k n -m shift -m ctrl
until_true 50 "Add to Notes did not send the memo" grep -qs demo-memo-release-notes "$LUMEN_RECORDER_NOTE_TEST/request"
sleep 0.25
grim -g '320,190 960x620' recorder-notes.png

# Live Dark appearance + compact 320px layout
echo 'dark 4263EB 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
until_true 50 "the window did not turn dark within 5 seconds" drawn dark
grim -g '320,190 960x620' recorder-dark.png

wtype -k F10 -s 350
grim -g '100,100 320x560' recorder-compact.png
rm -f "$LUMEN_RECORDER_NOTE_TEST/request"
wlrctl pointer move -4000 -4000
wlrctl pointer move 392 176
wlrctl pointer click
sleep 0.35
grim -g '100,100 320x560' recorder-notes-options.png
wlrctl pointer move -110 68
sleep 0.2
grim -g '100,100 320x560' recorder-notes-transcript.png
wlrctl pointer click
until_true 50 "Add Link and Transcript did not send the words" grep -qs '00:06' "$LUMEN_RECORDER_NOTE_TEST/request"
wtype -k F8 -s 300
echo 'light 4263EB 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
until_true 50 "the window did not turn light again within 5 seconds" drawn light

# A slow made-up transcript job: see it running, quit in the middle, see it canceled.
mcp() {
    gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
        --method org.lumenstep.MCP.Perform "$@"
}
shots() {
    until_true 100 "the window was not active within 10 seconds" active
    wtype -k F8 -s 350
    grim -g '320,190 960x620' "$1.png"
    echo 'dark 4263EB 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
    until_true 50 "the window did not turn dark within 5 seconds" drawn dark
    grim -g '320,190 960x620' "$1-dark.png"
    wtype -k F10 -s 500
    grim -g '100,100 320x560' "$1-compact.png"
    wtype -k F8 -s 300
    echo 'light 4263EB 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
    until_true 50 "the window did not turn light again within 5 seconds" drawn light
}
echo '{"seconds": 60}' >"$XDG_RUNTIME_DIR/lumen-recorder-test.json"
mcp "start_recording" '{"source":"microphone"}' >/dev/null
sleep 0.5
mcp "stop_recording" '{"title":"Slow Take"}' >/tmp/mcp-slow.txt
grep -q 'transcribing' /tmp/mcp-slow.txt
sleep 1
shots recorder-transcribing
wtype -M ctrl -k q -m ctrl
# Quitting does not wait for the transcript.
for _ in {1..100}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$pid" 2>/dev/null
bash /work/recorder/start -SelectRecording "Slow Take" >>recorder.log 2>&1 &
pid=$!
for _ in {1..50}; do
    if mcp "search_recordings" '{"query":"Slow Take"}' >/tmp/mcp-canceled.txt 2>/dev/null; then break; fi
    sleep 0.1
done
grep -q 'canceled' /tmp/mcp-canceled.txt
shots recorder-canceled
# By keyboard: from the transcript, Tab to Make Transcript and press it; then cancel it.
wtype -M ctrl -k f -m ctrl -s 150 -k Escape -s 200 -k Tab -s 200 -k Return
until_true 50 "Tab and Return from the transcript did not start Make Transcript within 5 seconds" says transcribing
grim -g '320,190 960x620' recorder-keyboard.png
wtype -k Return
until_true 50 "Return on Cancel did not cancel the transcript within 5 seconds" says canceled
# The next job outlives the closed window.
echo '{"seconds": 3}' >"$XDG_RUNTIME_DIR/lumen-recorder-test.json"

# Start a dual-channel Meeting recording, capture visual state, then test Purposeful Lifetime:
# closing the window mid-recording keeps Recorder alive; stopping via MCP finishes & exits cleanly!
gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
    --method org.lumenstep.MCP.Perform "start_recording" '{"source":"meeting"}' >/tmp/mcp-rec-start.txt
grep -Eq 'is_recording[^a-z]*true' /tmp/mcp-rec-start.txt
test -f "$XDG_RUNTIME_DIR/lumen-recorder-mic.json"
rm -f "$LUMEN_RECORDER_NOTE_TEST/request"
wtype -M ctrl -M shift -k n -m shift -m ctrl
until_true 50 "The live take did not reach Notes" test -s "$LUMEN_RECORDER_NOTE_TEST/request"
python3 - "$LUMEN_RECORDER_NOTE_TEST/request" <<'PY'
import ast, json, sys
with open('/tmp/mcp-rec-start.txt') as f:
    rid = json.loads(ast.literal_eval(f.read())[0])['recording_id']
with open(sys.argv[1]) as f:
    note = json.load(f)
assert note['uri'] == 'lumen-recording:' + rid and note['title'].startswith('Meeting')
assert set(note) == {'action', 'title', 'source', 'kind', 'uri'}
PY
test -f "$XDG_RUNTIME_DIR/lumen-recorder-mic.json"
sleep 0.25
grim -g '320,190 960x620' recorder-recording.png

# Close window mid-recording -> process MUST stay alive in background!
wtype -M ctrl -k w -m ctrl -s 350
kill -0 "$pid"

# Stop recording via D-Bus MCP -> unlinks mic lease, transcribes with the window closed, then exits by itself.
gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
    --method org.lumenstep.MCP.Perform "stop_recording" '{"title":"Headless Background Take"}' >/tmp/mcp-rec-stop.txt
grep -Eq 'ok[^a-z]*true' /tmp/mcp-rec-stop.txt
test ! -e "$XDG_RUNTIME_DIR/lumen-recorder-mic.json"
sleep 1
kill -0 "$pid" # still making the words

wait "$pid"
rm "$XDG_RUNTIME_DIR/lumen-recorder-test.json"

# The live link now opens the saved, renamed take, even with another recording selected.
link=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["uri"])' "$LUMEN_RECORDER_NOTE_TEST/request")
bash /work/recorder/start -SelectRecording "Design Review" -SeekSeconds 2.0 >>recorder.log 2>&1 &
pid2=$!
until_true 50 "Could not select the demo meeting on launch" selected demo-meeting-wayland-sync
/tmp/recorder-tests --open "$link"
until_true 50 "The link from the live take did not survive a restart" selected "Headless Background Take"
test ! -e "$XDG_RUNTIME_DIR/lumen-recorder-mic.json"
wtype -M ctrl -k w -m ctrl
wait "$pid2"

echo "Verified Lumen Recorder unit tests, native Wayland UI, DBusMenu, live org.lumenstep.MCP, mic privacy lease, and Purposeful Lifetime." >passed
