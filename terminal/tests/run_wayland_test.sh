#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Drive Terminal's assistant bridge in a headless Wayland session on a private
# bus. Runs twice at once: answered by Terminal itself, as in the nested desktop,
# and by LumenMenus.bundle, as in an installed session.
# Needs build/terminal/LumenTerminal.app and build/Lumen.theme.
set -euo pipefail
cd "$(dirname "$0")/../.."
image=${LUMEN_TEST_IMAGE:-localhost/lumen-desktop}
root_out=$PWD/build/terminal-bridge-test
rm -rf "$root_out"

run() {
    local out=$root_out/$1
    mkdir -p "$out"
    podman run --rm --init --network=none --cpus=1 --security-opt mask=/usr/bin/Xwayland \
        --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
        -e HOME=/tmp/home -e XDG_RUNTIME_DIR=/tmp/runtime -e TMUX_TMPDIR=/tmp/runtime \
        -e WLR_RENDERER=pixman -e WLR_BACKENDS=headless -e WLR_HEADLESS_OUTPUTS=1 \
        -v "$PWD/desktop:/work/desktop:ro" \
        -v "$PWD/terminal:/work/terminal:ro" \
        -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" \
        -v "$PWD/build/terminal/LumenTerminal.app:/opt/LumenTerminal.app:ro" \
        -v "$out:/out" \
        "$image" nice -n 15 bash -ec '
            mkdir -p -m 700 "$XDG_RUNTIME_DIR" "$HOME/GNUstep/Library" "$HOME/.config"
            export LUMEN_DESKTOP=1 LUMEN_NATIVE=1 LUMEN_RUN="$XDG_RUNTIME_DIR" LUMEN_OUT=/out
            python3 -B /work/desktop/decorations.py
            cp -r /work/desktop/config /tmp/config
            LD_LIBRARY_PATH=/opt/lumen timeout 80 dbus-run-session -- /opt/lumen/labwc-native -C /tmp/config \
                -S "bash -c \"python3 -Bu /work/desktop/test_terminal_mcp.py wayland '"$1"' >/out/test.log 2>&1\"" \
                2>/out/labwc.log
        ' || true
    if [[ ! -f $out/passed-$1 ]]; then
        tail -n 25 "$out/test.log" "$out/labwc.log" >&2 || true
        return 1
    fi
    echo "Assistant bridge answered by $1: passed"
}
run app & app=$!
run menus & menus=$!
result=0
wait "$app" || result=1
wait "$menus" || result=1
exit "$result"
