#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# In-container verification for Lumen Watch:
#  1. Seeds realistic IPTV fixtures (channels.m3u, guide.xml, guide.xml.gz, HLS + multi-track streams)
#  2. Starts a loopback-only HTTP fixture server on 127.0.0.1:18923
#  3. Runs M3U/XMLTV/SourceFetcher/Library/StreamEngine/Recorder unit & integration tests
#  4. Launches LumenWatch on native headless Wayland (labwc-native + Lumen.theme
#     + LumenHeader.bundle + LumenMenus.bundle + libgnustep-wayland) and captures
#     screenshots in /out.
set -euo pipefail

export HOME=/home/lumen
export XDG_RUNTIME_DIR=/tmp/runtime
OUT="${LUMEN_TV_OUT:-/out}"
mkdir -p -m 700 "$XDG_RUNTIME_DIR" "$HOME/GNUstep/Library" "$OUT" /tmp/lumen-tv-demo

# 1. Seed fixture library
python3 /work/tv/seed_fixtures.py /tmp/lumen-tv-demo

# 2. Start local loopback HTTP fixture & chaos stream server (M3U, .xml.gz, valid/mid-stall/hang/404 HLS)
python3 /work/tv/fixture_server.py /tmp/lumen-tv-demo 18923 127.0.0.1 \
    >"$OUT/http-server.log" 2>&1 &
http_pid=$!
trap 'kill "$http_pid" 2>/dev/null || true' EXIT

for _ in $(seq 1 50); do
    if python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:18923/channels.m3u', timeout=1).read(1)" 2>/dev/null; then
        break
    fi
    sleep 0.1
done

# 3. Run headless parser, fetcher, library, GStreamer stream engine, and DVR recorder tests
LUMEN_TV_ALLOW_LOCALHOST=1 \
LUMEN_TV_AUDIO_SINK=null \
LUMEN_TV_FAST_RECORD=1 \
    "$OUT/lumen-tv-tests" /tmp/lumen-tv-demo http://127.0.0.1:18923 | tee "$OUT/unit-tests.log"

# Channels that drop, freeze, vanish or send rubbish, and recordings that end early
LUMEN_TV_ALLOW_LOCALHOST=1 LUMEN_TV_AUDIO_SINK=null LUMEN_TV_FAST_RECORD=1 \
    "$OUT/lumen-tv-resilience-tests" /tmp/lumen-tv-demo http://127.0.0.1:18923 | tee "$OUT/resilience-tests.log"

# 4. Run native headless Wayland UI walkthrough
python3 /desktop/decorations.py
cfg=/desktop/config
rm -f "$OUT/passed"
LUMEN_SESSION=1 WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER=pixman \
    LD_LIBRARY_PATH=/opt/lumen \
    timeout 240 dbus-run-session -- /opt/lumen/labwc-native -C "$cfg" -S "bash /work/tv/session-test" \
    2>"$OUT/labwc.log" || true

test -s "$OUT/passed" || { tail -40 "$OUT/labwc.log"; exit 1; }
cat "$OUT/passed"
