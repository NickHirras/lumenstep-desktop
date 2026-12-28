#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/fonts/test-out"
image=${LUMEN_FONTS_TEST_IMAGE:-localhost/lumen-desktop:latest}
mkdir -p "$out"
rm -f "$out"/{passed,*.log,*.png}
test -s build/Lumen.theme/Lumen || ./lumen build
podman run --rm --network=none -v "$PWD/fonts:/work/fonts:ro" -v "$PWD/kit:/work/kit:ro" \
    -v "$PWD/desktop:/work/desktop:ro" -v "$PWD/build/fonts:/work/build/fonts" "$image" bash -ec '
    bash fonts/build.sh --tests
    gcc -Wall -Wextra -o build/fonts/lumen-open-dispatch desktop/lumen-open-dispatch.c \
        $(pkg-config --cflags --libs gio-2.0)
    OUT=/work/build/fonts bash desktop/build-accessibility'
podman run --rm --network=none --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    -e HOME=/home/lumen -e LUMEN_DISPOSABLE_TEST=1 -v "$PWD/build/fonts:/test:ro" "$image" bash -ec '
    mkdir -p "$HOME/.local/share/fonts"
    printf OTTO >/tmp/broken.ttf
    truncate -s 256 /tmp/broken.ttf
    /test/catalog-test'
podman run --rm --init --network=none --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    --security-opt mask=/usr/bin/Xwayland -e HOME=/home/lumen -e XDG_RUNTIME_DIR=/tmp/runtime \
    -e LUMEN_NATIVE=1 -e LUMEN_DESKTOP=1 -e WLR_RENDERER=pixman -e WLR_BACKENDS=headless \
    -e WLR_HEADLESS_OUTPUTS=1 -v "$PWD/desktop:/desktop:ro" \
    -v "$PWD/docs/hig/tokens.json:/opt/lumen/tokens.json:ro" \
    -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" \
    -v "$PWD/build/fonts/LumenAccessibility.bundle:/opt/LumenAccessibility.bundle:ro" \
    -v "$PWD/build/fonts/LumenFonts.app:/opt/LumenFonts.app:ro" \
    -v "$PWD/build/fonts/lumen-open-dispatch:/opt/lumen/lumen-open-dispatch:ro" \
    -v "$PWD/build/fonts:/work/build/fonts:ro" -v "$PWD/fonts:/work/fonts:ro" \
    -v "$out:/out" "$image" bash -ec '
    unset DISPLAY
    mkdir -m700 -p "$XDG_RUNTIME_DIR" "$HOME/GNUstep/Library" "$HOME/.local/share/fonts"
    python3 /desktop/decorations.py
    cp -r /desktop/config /tmp/config
    sed -i "/<keyboard>/a <keybind key=\"F7\"><action name=\"MoveTo\" x=\"230\" y=\"136\"/></keybind>" /tmp/config/rc.xml
    sed -i "/<keyboard>/a <keybind key=\"F8\"><action name=\"ResizeTo\" width=\"760\" height=\"840\"/><action name=\"MoveTo\" x=\"230\" y=\"50\"/></keybind>" /tmp/config/rc.xml
    sed -i "/<keyboard>/a <keybind key=\"F9\"><action name=\"ResizeTo\" width=\"1140\" height=\"740\"/><action name=\"MoveTo\" x=\"230\" y=\"136\"/></keybind>" /tmp/config/rc.xml
    LUMEN_SESSION=1 LD_LIBRARY_PATH=/opt/lumen timeout 140 dbus-run-session -- \
        /opt/lumen/labwc-native -C /tmp/config -S "bash -x /work/fonts/native-test" 2>/out/labwc.log'
test -s "$out/passed"
cat "$out/passed"
