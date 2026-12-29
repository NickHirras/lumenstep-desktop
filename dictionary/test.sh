#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Isolated rootless Podman build, unit test, and native Wayland offline verification for Lumen Dictionary.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

mkdir -p build/dictionary
rm -f build/dictionary/{passed,sample-passed}
[[ -s build/Lumen.theme/Lumen ]] || ./lumen build
image="${LUMEN_DICT_TEST_IMAGE:-localhost/lumen-dictionary-test:latest}"

echo "==> Building isolated container image ($image) with dict-wn + dict-gcide..."
[[ -n ${LUMEN_DICT_TEST_IMAGE:-} ]] || podman build --jobs 2 -t "$image" -f dictionary/Containerfile .

echo "==> Building local build/dictionary/LumenDictionary.app and running offline unit tests..."
podman run --rm --network=none \
    --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    -e HOME=/tmp \
    -v "$PWD/kit:/work/kit:ro" \
    -v "$PWD/dictionary:/work/dictionary:ro" \
    -v "$PWD/build/dictionary:/work/build/dictionary" \
    -v "$PWD/desktop:/work/desktop:ro" \
    "$image" bash -ec '
        bash /work/dictionary/build.sh
        gcc -Wall -Wextra -o /work/build/dictionary/lumen-open-dispatch /work/desktop/lumen-open-dispatch.c \
            $(pkg-config --cflags --libs gio-2.0)
        gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -I/work/dictionary \
            -o /tmp/dict-unit-tests \
            /work/dictionary/tests.m \
            /work/dictionary/NSScanner+Base64Encoding.m \
            /work/dictionary/LMDictStore.m \
            /work/dictionary/LMDictHistory.m \
            /work/dictionary/LMDictFormatter.m \
            $(gnustep-config --gui-libs) -lz -lm
        /tmp/dict-unit-tests
        gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -I/work/dictionary \
            -o /tmp/dict-zoom-tests /work/dictionary/zoom-test.m \
            /work/dictionary/NSScanner+Base64Encoding.m /work/dictionary/LMDictStore.m \
            /work/dictionary/LMDictHistory.m /work/dictionary/LMDictFormatter.m \
            /work/dictionary/LMDictViews.m $(gnustep-config --gui-libs) -lz -lm
        xvfb-run -a /tmp/dict-zoom-tests
    '

echo "==> Running offline native Wayland integration test + screenshots in isolated labwc-native..."
session() {
    podman run --rm --init --network=none "$@" \
        --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
        --security-opt mask=/usr/bin/Xwayland \
        -e HOME=/home/lumen \
        -e LUMEN_NATIVE=1 \
        -e LUMEN_DESKTOP=1 \
        -e GDK_BACKEND=wayland \
        -e WLR_RENDERER=pixman \
        -e WLR_BACKENDS=headless \
        -e WLR_HEADLESS_OUTPUTS=1 \
        -e XDG_RUNTIME_DIR=/tmp/runtime \
        -e LUMEN_DICTIONARY_APP=/out/LumenDictionary.app/LumenDictionary \
        -v "$PWD/docs/hig:/docs/hig:ro" \
        -v "$PWD/desktop:/desktop:ro" \
        -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" \
        -v "$PWD/dictionary:/work/dictionary:ro" \
        -v "$PWD/build/dictionary/lumen-open-dispatch:/opt/lumen/lumen-open-dispatch:ro" \
        -v "$PWD/build/dictionary:/out" \
        "$image" timeout 90 bash -ec '
            set -euo pipefail
            mkdir -m 700 "$XDG_RUNTIME_DIR"
            mkdir -p "$HOME/GNUstep/Library" "$HOME/.config/gtk-3.0" /tmp/labwc-cfg
            printf "[Settings]\ngtk-shell-shows-menubar=1\n" > "$HOME/.config/gtk-3.0/settings.ini"
            python3 /desktop/decorations.py
            cp /desktop/config/* /tmp/labwc-cfg/
            sed -i "/<keyboard>/a <keybind key=\"F9\"><action name=\"ResizeTo\" width=\"760\" height=\"840\"/><action name=\"MoveTo\" x=\"300\" y=\"50\"/></keybind><keybind key=\"F10\"><action name=\"ResizeTo\" width=\"1000\" height=\"680\"/><action name=\"MoveTo\" x=\"300\" y=\"166\"/></keybind>" /tmp/labwc-cfg/rc.xml
            sed -i "/<keyboard>/a <keybind key=\"F8\"><action name=\"ResizeTo\" width=\"320\" height=\"560\"/><action name=\"MoveTo\" x=\"100\" y=\"100\"/></keybind><keybind key=\"F7\"><action name=\"MoveTo\" x=\"300\" y=\"166\"/></keybind>" /tmp/labwc-cfg/rc.xml

            LUMEN_SESSION=1 LD_LIBRARY_PATH=/opt/lumen \
                dbus-run-session -- /opt/lumen/labwc-native -C /tmp/labwc-cfg -S "bash /work/dictionary/session-test" \
                2>/out/labwc.log || true
        '
}
mkdir -p build/dictionary/empty-dictd
session -e SAMPLE=yes -v "$PWD/build/dictionary/empty-dictd:/usr/share/dictd:ro"
test -s build/dictionary/sample-passed || { tail -n 25 build/dictionary/{labwc,dictionary}.log; exit 1; }
session
test -s build/dictionary/passed || { tail -n 25 build/dictionary/{labwc,dictionary}.log; exit 1; }
cat build/dictionary/passed
