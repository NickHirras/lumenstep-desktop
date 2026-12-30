#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# End-to-end isolated Podman build, unit/security/HTTP tests, and native Wayland verification.
# Writes all outputs and screenshots strictly to ignored build/reader/.
set -euo pipefail

cd "$(dirname "$0")/.."

base_image="${LUMEN_READER_TEST_IMAGE:-localhost/lumen-desktop:latest}"
out_dir="build/reader"

mkdir -p "$out_dir"
rm -f "$out_dir"/{unit-tests.log,wayland-test.log,reader.log,labwc.log,passed}

if [[ ! -d build/Lumen.theme ]]; then
    echo "Missing build/Lumen.theme — build the theme first." >&2
    exit 1
fi

echo "==> 1. Building Lumen Reader & test runner inside isolated Podman (-j2)"
isolated=(--rm --init --network=none --cpus=2 --userns=keep-id:uid=1000,gid=1000 --user 1000:1000)
nice -n 15 podman run "${isolated[@]}" \
    -v "$PWD/reader:/work/reader:ro" \
    -v "$PWD/mail:/work/mail:ro" \
    -v "$PWD/kit:/work/kit:ro" \
    -v "$PWD/build/reader:/work/build/reader" \
    "$base_image" bash reader/build.sh --tests


echo "==> 2. Running headless unit, security (XXE/HTML), OPML, persistence & async HTTP tests"
nice -n 15 podman run "${isolated[@]}" -e HOME=/tmp/home \
    -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" \
    -v "$PWD/reader:/work/reader:ro" \
    -v "$PWD/desktop:/work/desktop:ro" \
    -v "$PWD/build/reader:/work/build/reader" \
    "$base_image" bash -eo pipefail -c '
        python3 -u reader/server.py 18765 &
        srv_pid=$!
        trap "kill $srv_pid 2>/dev/null || true" EXIT
        sleep 0.4
        export LUMEN_RUN=/tmp/run LUMEN_LOCAL_SUMMARIZE_FIXTURE=/tmp/run/summary.json PYTHONDONTWRITEBYTECODE=1
        mkdir -p -m 700 "$HOME" "$LUMEN_RUN"
        LUMEN_READER_TEST_HTTP="http://127.0.0.1:18765" \
            timeout 45 xvfb-run -a -s "-screen 0 1440x960x24" \
            stdbuf -oL /work/build/reader/lumen-reader-tests /work/reader/fixtures -GSTheme /work/build/Lumen.theme | tee /work/build/reader/unit-tests.log
    '

echo "==> 3. Running native Wayland verification (labwc-native, LumenHeader, DBusMenu, screenshots)"
nice -n 15 podman run "${isolated[@]}" \
    --tz=local \
    --security-opt mask=/usr/bin/Xwayland \
    -e HOME=/home/lumen \
    -e LUMEN_READER_APP=/out/LumenReader.app/LumenReader \
    -e LUMEN_NATIVE=1 \
    -e LUMEN_DESKTOP=1 \
    -e WLR_RENDERER=pixman \
    -e WLR_BACKENDS=headless \
    -e WLR_HEADLESS_OUTPUTS=1 \
    -e XDG_RUNTIME_DIR=/tmp/runtime \
    -v "$PWD/desktop:/desktop:ro" \
    -v "$PWD/docs/hig/tokens.json:/opt/lumen/tokens.json:ro" \
    -v "$PWD/reader:/work/reader:ro" \
    -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" \
    -v "$PWD/build/reader:/out" \
    "$base_image" bash -eo pipefail -c '
        mkdir -m700 "$XDG_RUNTIME_DIR"
        python3 /desktop/decorations.py
        mkdir -p "$HOME/GNUstep/Library" /tmp/labwc-config
        cp -a /desktop/config/. /tmp/labwc-config/
        LUMEN_SESSION=1 LD_LIBRARY_PATH=/opt/lumen dbus-run-session -- \
            /opt/lumen/labwc-native -C /tmp/labwc-config -S "bash -x /work/reader/native-test" 2>/out/labwc.log || {
            tail -30 /out/labwc.log >&2
            exit 1
        }
    '

test -s "$out_dir/passed"
cat "$out_dir/passed"
