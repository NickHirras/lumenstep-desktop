#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Drive Terminal's assistant bridge, Show in Terminal, containers and the title bar in headless Wayland
# sessions on private buses. Each runs twice at once: answered by Terminal itself, as in the nested desktop,
# and by LumenMenus.bundle, as in an installed session.
# LUMEN_TEST_PARTS="containers show_tty remote titlebar folio" runs only those.
# Needs build/terminal/LumenTerminal.app and build/Lumen.theme.
set -euo pipefail
cd "$(dirname "$0")/../.."
image=${LUMEN_TEST_IMAGE:-localhost/lumen-desktop}
root_out=$PWD/build/terminal-bridge-test
rm -rf "$root_out"

# run NAME WHO COMMAND: the command leaves /out/passed-WHO.
run() {
    local out=$root_out/$1
    mkdir -p "$out"
    podman run --rm --init --network=none --cpus=1 --security-opt mask=/usr/bin/Xwayland \
        --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
        -e HOME=/tmp/home -e XDG_RUNTIME_DIR=/tmp/runtime -e TMUX_TMPDIR=/tmp/runtime \
        -e WLR_RENDERER=pixman -e WLR_BACKENDS=headless -e WLR_HEADLESS_OUTPUTS=1 \
        -e NO_AT_BRIDGE=0 -e TERMINAL_LOG=/out/terminal.log \
        -v "$PWD/desktop:/work/desktop:ro" \
        -v "$PWD/terminal:/work/terminal:ro" \
        -v "$PWD/kit:/work/kit:ro" \
        -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" \
        -v "$PWD/build/terminal/LumenTerminal.app:/opt/LumenTerminal.app:ro" \
        -v "$out:/out" \
        "$image" nice -n 15 bash -ec '
            mkdir -p -m 700 "$XDG_RUNTIME_DIR" "$HOME/GNUstep/Library" "$HOME/.config"
            export LUMEN_DESKTOP=1 LUMEN_NATIVE=1 LUMEN_RUN="$XDG_RUNTIME_DIR" LUMEN_OUT=/out
            python3 -B /work/desktop/decorations.py
            cp -r /work/desktop/config /tmp/config
            LD_LIBRARY_PATH=/opt/lumen timeout 200 dbus-run-session -- /opt/lumen/labwc-native -C /tmp/config \
                -S "bash -c \"( '"$3"' ) >/out/test.log 2>&1\"" 2>/out/labwc.log
        ' || true
    if [[ ! -f $out/passed-$2 ]]; then
        tail -n 25 "$out/test.log" "$out/labwc.log" >&2 || true
        return 1
    fi
    echo "$1 answered by $2: passed"
}
app="/opt/LumenTerminal.app/LumenTerminal"
options="-GSBackend libgnustep-wayland -GSTheme /work/build/Lumen.theme -GSSuppressAppIcon YES"
options+=" -NSInterfaceStyleDefault NSWindows95InterfaceStyle -NSMenuInterfaceStyle NSWindows95InterfaceStyle"
parts=" ${LUMEN_TEST_PARTS:-bridge show_tty containers remote titlebar folio} "
jobs=()
if [[ $parts == *" folio "* ]]; then
    run folio-app app \
        "/opt/lumen/gpbs --no-fork >/out/pasteboard.log 2>&1 & python3 -Bu /work/terminal/tests/test_folio.py $app app $options && touch /out/passed-app" & jobs+=($!)
fi
for who in app menus; do
    [[ $parts != *" bridge "* ]] || run "bridge-$who" "$who" "python3 -Bu /work/desktop/test_terminal_mcp.py wayland $who" & jobs+=($!)
    for name in show_tty containers remote titlebar; do
        [[ $parts == *" $name "* ]] || continue
        run "$name-$who" "$who" \
            "python3 -Bu /work/terminal/tests/test_$name.py $app $who $options && touch /out/passed-$who" & jobs+=($!)
    done
done
result=0
for job in "${jobs[@]}"; do wait "$job" || result=1; done
exit "$result"
