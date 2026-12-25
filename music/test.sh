#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# In-container verification for Lumen Music:
#  1. Builds LumenListen.app and unit tests
#  2. Seeds realistic multi-format audio fixtures (FLAC, OGG, WAV + M3U/PLS)
#  3. Runs engine, metadata, playlist, seek, and volume scaling tests
#  4. Launches LumenListen on native headless Wayland (labwc-native + Lumen.theme
#     + LumenHeader.bundle + LumenMenus.bundle + libgnustep-wayland) and captures
#     screenshots in $LUMEN_MUSIC_OUT, or /out.
# music/run prepares its image. In localhost/lumen-desktop alone it also runs from
# the project root, without Orca and with the installed Now Playing.
set -euo pipefail

export HOME=/home/lumen
export XDG_RUNTIME_DIR=/tmp/runtime
if [[ ! -d /desktop ]]; then
    export LUMEN_MUSIC_DESKTOP=/work/desktop LUMEN_MUSIC_OUT="${LUMEN_MUSIC_OUT:-/work/build/music}"
    export LUMEN_MUSIC_APP="${LUMEN_MUSIC_APP:-$LUMEN_MUSIC_OUT/LumenListen.app/LumenListen}"
fi
export LUMEN_MUSIC_OUT="${LUMEN_MUSIC_OUT:-/out}"
OUT=$LUMEN_MUSIC_OUT DESKTOP=${LUMEN_MUSIC_DESKTOP:-/desktop}
mkdir -p -m 700 "$XDG_RUNTIME_DIR" "$HOME/GNUstep/Library" "$OUT" /tmp/lumen-music-library

# 1. Seed fixture library
python3 /work/music/seed_fixtures.py /tmp/lumen-music-library

# 2. Run headless audio engine + metadata + playlist unit tests
"$OUT/lumen-music-tests" /tmp/lumen-music-library | tee "$OUT/unit-tests.log"

python3 "$DESKTOP/decorations.py"
cfg=$DESKTOP/config
rm -f "$OUT/passed"
LUMEN_SESSION=1 WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER=pixman \
    LD_LIBRARY_PATH=/opt/lumen \
    timeout 285 dbus-run-session -- /opt/lumen/labwc-native -C "$cfg" -S "bash /work/music/session-test" \
    2>"$OUT/labwc.log" || true

test -s "$OUT/passed" || { tail -30 "$OUT/labwc.log"; exit 1; }
cat "$OUT/passed"
