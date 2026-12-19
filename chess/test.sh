#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Isolated rootless Podman build, unit test, and native Wayland verification for Lumen Chess.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

image="${LUMEN_CHESS_IMAGE:-localhost/lumen-chess-isolated:v1}"
out="build/chess/test-out"
shots="build/chess/screenshots"
mkdir -p "$out" "$shots"
rm -f "$out"/{ready,passed,unit.log,chess.log,chess-promo.log,chess-fallback.log,labwc.log}

echo "==> [1/4] Building isolated Podman image ($image) from localhost/lumen-desktop:latest..."
if [[ -z ${LUMEN_CHESS_BASE:-} ]]; then
    podman build -q --jobs 2 -t "$image" -f chess/Containerfile .
else
    image=$LUMEN_CHESS_BASE
fi
if [[ ! -f build/Lumen.theme/Lumen ]]; then ./lumen shell make build/Lumen.theme/Lumen; fi

echo "==> [2/4] Building build/chess/LumenChess.app fallback and running unit + Stockfish UCI tests..."
podman run --rm \
    --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    --network=none \
    -v "$repo_root:/work:rw" \
    -w /work \
    "$image" bash -eo pipefail -c '
        bash chess/build.sh
        test -x /opt/LumenChess.app/LumenChess
        test -x /work/build/chess/LumenChess.app/LumenChess
        gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Ichess \
            -o build/chess/chess-unit-tests \
            chess/tests/test_engine.m chess/LCChessEngine.m chess/LCUCIEngine.m \
            $(gnustep-config --base-libs)
        gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Ichess -Ikit \
            -o build/chess/chess-window-tests chess/tests/test_window.m \
            chess/LC{BoardView,ChessEngine,PieceArt,UCIEngine,Window}.m $(gnustep-config --gui-libs) -lm
        rm -f build/chess/chess-{unit,window}-tests.d
        ./build/chess/chess-unit-tests | tee build/chess/test-out/unit.log
    '

echo "==> [3/4] Running headless native Wayland integration & screenshot suite..."
podman run --rm \
    --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    -e LUMEN_CHESS_APP="${LUMEN_CHESS_BASE:+/work/build/chess/LumenChess.app/LumenChess}" \
    -e HOME=/home/lumen \
    --init \
    --network=none \
    --tz=local \
    --security-opt mask=/usr/bin/Xwayland \
    -e LUMEN_NATIVE=1 \
    -e LUMEN_DESKTOP=1 \
    -e WLR_RENDERER=pixman \
    -e WLR_BACKENDS=headless \
    -e WLR_HEADLESS_OUTPUTS=1 \
    -e XDG_RUNTIME_DIR=/tmp/runtime \
    -v "$repo_root/desktop:/desktop:ro" \
    -v "$repo_root/docs/hig/tokens.json:/opt/lumen/tokens.json:ro" \
    -v "$repo_root/build/Lumen.theme:/work/build/Lumen.theme:ro" \
    -v "$repo_root/chess:/work/chess:ro" \
    -v "$repo_root/build/chess:/work/build/chess:rw" \
    -v "$repo_root/$out:/out:rw" \
    -v "$repo_root/$shots:/shots:rw" \
    -w /work \
    "$image" bash -eo pipefail -c '
        mkdir -m700 "$XDG_RUNTIME_DIR"
        mkdir -p "$HOME/GNUstep/Library" "$HOME/Documents" /tmp/chess-cfg
        cp /seed/FieldNotes.rtf /tmp/ 2>/dev/null || true
        python3 /desktop/decorations.py
        cp -a /desktop/config/* /tmp/chess-cfg/
        LUMEN_SESSION=1 LD_LIBRARY_PATH=/opt/lumen dbus-run-session -- \
            /opt/lumen/labwc-native -C /tmp/chess-cfg -S "bash /work/chess/tests/session" 2>/out/labwc.log || {
                echo "--- driver.log ---" >&2
                cat /out/driver.log >&2 || true
                echo "--- labwc.log ---" >&2
                tail -30 /out/labwc.log >&2
                exit 1
            }
    '

echo "==> [4/4] Checking verification summary..."
test -s "$out/passed" || { tail -n 20 "$out/driver.log"; exit 1; }
cat "$out/passed"
