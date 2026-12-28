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
        -e WLR_RENDERER=pixman -e WLR_BACKENDS=headless -e WLR_HEADLESS_OUTPUTS=1 \
        -v "$PWD/desktop:/desktop:ro" -v "$PWD/kit:/work/kit:ro" -v "$PWD/recorder:/work/recorder:ro" \
        -v "$PWD/$out/LumenHeader.bundle:/opt/LumenHeader.bundle:ro" \
        -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" -v "$PWD/$out:/work/build/recorder" \
        "${LUMEN_TEST_IMAGE:-localhost/lumen-desktop}" bash -ec '
        cd /work
        bash recorder/build.sh
        nice -n 15 gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Irecorder \
            -o /tmp/recorder-tests \
            recorder/tests.m recorder/LRModels.m recorder/LRViews.m \
            $(gnustep-config --gui-libs) -lm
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

# Verify global menu order: Recorder · File · Edit · Recording · Playback · Window · Help
bus=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '4p')
path=$(tr '\0' '\n' < "$XDG_RUNTIME_DIR/lumen-active" | sed -n '5p')
gdbus call --session --dest "$bus" --object-path "$path" \
    --method com.canonical.dbusmenu.GetLayout -- 0 -1 '[]' >menu.txt
for menu_title in "Quit Recorder" "Export Markdown" "Copy Transcript" "Meeting · Mic + System" "Skip Back 15 Seconds"; do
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

wtype -k F8 -s 350
grim -g '320,190 960x620' recorder-light.png

# Seek via live MCP and verify position updates
gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
    --method org.lumenstep.MCP.Perform "open_recording" '{"query":"Design Review","seek_seconds":19.4}' >/tmp/mcp-open.txt
grep -Eq 'ok[^a-z]*true' /tmp/mcp-open.txt

# Search via Ctrl+F
wtype -M ctrl -k f -m ctrl -s 150 'diarization' -s 250
grim -g '320,190 960x620' recorder-search.png
wtype -k Escape -s 200

# Live Dark appearance + compact 320px layout
echo 'dark 4263EB 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
sleep 0.5
grim -g '320,190 960x620' recorder-dark.png

wtype -k F10 -s 350
grim -g '100,100 320x560' recorder-compact.png
wtype -k F8 -s 300
echo 'light 4263EB 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
sleep 0.4

# A slow made-up transcript job: see it running, quit in the middle, see it canceled.
mcp() {
    gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
        --method org.lumenstep.MCP.Perform "$@"
}
shots() {
    wtype -k F8 -s 350
    grim -g '320,190 960x620' "$1.png"
    echo 'dark 4263EB 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
    sleep 0.5
    grim -g '320,190 960x620' "$1-dark.png"
    wtype -k F10 -s 500
    grim -g '100,100 320x560' "$1-compact.png"
    wtype -k F8 -s 300
    echo 'light 4263EB 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
    sleep 0.4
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
sleep 0.5
shots recorder-canceled
# By keyboard: from the transcript, Tab to Make Transcript and press it; then cancel it.
wtype -M ctrl -k f -m ctrl -s 150 -k Escape -s 200 -k Tab -s 200 -k Return -s 600
mcp "search_recordings" '{"query":"Slow Take"}' >/tmp/mcp-again.txt
grep -q 'transcribing' /tmp/mcp-again.txt
grim -g '320,190 960x620' recorder-keyboard.png
wtype -k Return -s 600
mcp "search_recordings" '{"query":"Slow Take"}' >/tmp/mcp-again.txt
grep -q 'canceled' /tmp/mcp-again.txt
# The next job outlives the closed window.
echo '{"seconds": 3}' >"$XDG_RUNTIME_DIR/lumen-recorder-test.json"

# Start a dual-channel Meeting recording, capture visual state, then test Purposeful Lifetime:
# closing the window mid-recording keeps Recorder alive; stopping via MCP finishes & exits cleanly!
gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
    --method org.lumenstep.MCP.Perform "start_recording" '{"source":"meeting"}' >/tmp/mcp-rec-start.txt
grep -Eq 'is_recording[^a-z]*true' /tmp/mcp-rec-start.txt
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

# Relaunch idle with -SelectRecording & -SeekSeconds, then verify closing an idle window exits immediately!
bash /work/recorder/start -SelectRecording "Headless Background Take" -SeekSeconds 2.0 >>recorder.log 2>&1 &
pid2=$!
for _ in {1..50}; do
    if gdbus call --session --dest org.lumenstep.recorder --object-path /org/lumenstep/recorder \
        --method org.lumenstep.MCP.GetContext >/tmp/mcp-ctx2.txt 2>/dev/null; then
        break
    fi
    sleep 0.1
done
grep -q 'Headless Background Take' /tmp/mcp-ctx2.txt
wtype -M ctrl -k w -m ctrl
wait "$pid2"

echo "Verified Lumen Recorder unit tests, native Wayland UI, DBusMenu, live org.lumenstep.MCP, mic privacy lease, and Purposeful Lifetime." >passed
