#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Plays an encrypted channel under Valgrind while its quality goes up and down.
# The bug is a race, so three players run side by side.
set -euo pipefail
which=${1:-ours}
out=${LUMEN_TV_OUT:-/out}/hls-$which
media=$(mktemp -d)
rm -rf "$out"; mkdir -p "$out"
python3 -B /work/tv/hls/serve.py "$media" >"$out/server.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; rm -rf "$media"' EXIT
for _ in {1..300}; do
    [[ -e $media/ready ]] && break
    kill -0 "$server" || { cat "$out/server.log"; exit 1; }
    sleep .1
done
players=()
for i in 1 2 3; do
    timeout 150 valgrind --num-callers=30 --log-file="$out/valgrind-$i.log" \
        /out/lumen-tv-hls-test http://127.0.0.1:18924/master.m3u8 40 "$which" >"$out/player-$i.log" 2>&1 &
    players+=("$!")
done
result=0
for i in 1 2 3; do
    wait "${players[i-1]}" || result=1
    tail -1 "$out/player-$i.log"
    # Decoders may use what they never set. A freed block is what this looks for.
    if grep -q 'Invalid \(read\|write\|free\)' "$out/valgrind-$i.log"; then
        echo "FAIL: player $i used memory it had freed, see build/tv/hls-$which/valgrind-$i.log"
        result=1
    fi
done
(( result )) || echo "Encrypted channels change quality without using freed memory"
exit "$result"
