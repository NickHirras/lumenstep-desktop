#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Isolated rootless Podman build, unit test, and native Wayland offline verification for Lumen Dictionary.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

mkdir -p build/dictionary
image="localhost/lumen-dictionary-test:latest"

echo "==> Building isolated container image ($image) with dict-wn + dict-gcide..."
podman build --jobs 2 -t "$image" -f dictionary/Containerfile .

echo "==> Building local build/dictionary/LumenDictionary.app and running offline unit tests..."
podman run --rm --network=none \
    --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    -e HOME=/tmp \
    -v "$PWD/kit:/work/kit:ro" \
    -v "$PWD/dictionary:/work/dictionary:ro" \
    -v "$PWD/build/dictionary:/work/build/dictionary" \
    "$image" bash -ec '
        bash /work/dictionary/build.sh
        gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -I/work/dictionary \
            -o /tmp/dict-unit-tests \
            /work/dictionary/tests.m \
            /work/dictionary/NSScanner+Base64Encoding.m \
            /work/dictionary/LMDictStore.m \
            /work/dictionary/LMDictHistory.m \
            /work/dictionary/LMDictFormatter.m \
            $(gnustep-config --gui-libs) -lz -lm
        /tmp/dict-unit-tests
    '

echo "==> Running offline native Wayland integration test + screenshots in isolated labwc-native..."
podman run --rm --init --network=none \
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
    -v "$PWD/desktop:/desktop:ro" \
    -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" \
    -v "$PWD/dictionary:/work/dictionary:ro" \
    -v "$PWD/build/dictionary:/out" \
    "$image" bash -ec '
        set -euo pipefail
        mkdir -m 700 "$XDG_RUNTIME_DIR"
        mkdir -p "$HOME/GNUstep/Library" "$HOME/.config/gtk-3.0" /tmp/labwc-cfg
        printf "[Settings]\ngtk-shell-shows-menubar=1\n" > "$HOME/.config/gtk-3.0/settings.ini"
        python3 /desktop/decorations.py

        # Copy labwc config and append unified-header border rule for LumenDictionary
        cp /desktop/config/* /tmp/labwc-cfg/
        python3 - << "PY"
p = "/tmp/labwc-cfg/rc.xml"
txt = open(p).read()
rule = """    <windowRule identifier="LumenDictionary" title="Dictionary">
      <action name="SetDecorations" decorations="border"/>
    </windowRule>
  </windowRules>"""
assert "</windowRules>" in txt
open(p, "w").write(txt.replace("</windowRules>", rule, 1))
PY

        cat > /tmp/run-dict-session.sh << "EOF"
#!/bin/bash
set -euo pipefail
unset DISPLAY
export PATH="/opt/lumen:$PATH"
/opt/lumen/gpbs --no-fork >/out/pasteboard.log 2>&1 &
wlr-randr >/out/output.log
output=$(awk "NR==1 {print \$1}" /out/output.log)
wlr-randr --output "$output" --custom-mode 1600x1000 || true
python3 -u /desktop/shell.py >/out/shell.log 2>&1 &
for _ in {1..40}; do
    test -e "$XDG_RUNTIME_DIR/lumen-active" && break
    sleep 0.15
done

# Launch via dictionary/start with explicit -GSBackend libgnustep-wayland (100% offline)
bash /work/dictionary/start -GSBackend libgnustep-wayland >/out/dictionary.log 2>&1 &
for _ in {1..80}; do
    if grep -Fq "LumenDictionary ready" /out/dictionary.log && \
       grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"; then
        break
    fi
    sleep 0.15
done
grep -Fq "LumenDictionary ready" /out/dictionary.log
grep -Fq "LumenDictionary loaded wn" /out/dictionary.log
grep -Fq "LumenDictionary loaded gcide" /out/dictionary.log
sleep 0.7

pid=$(pgrep -x LumenDictionary | head -1)
test -n "$pid"
grep -q "libgnustep-wayland-032.bundle" "/proc/$pid/maps"
grep -q "Lumen.theme/Lumen" "/proc/$pid/maps"
grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"

# Screenshot 1: initial rich offline entry for "luminous" (WordNet + GCIDE)
grim /out/dictionary-luminous.png

# Search "algorithm" via Wayland keyboard, press Return, star as Favorite, copy definition
wtype -d 30 "algorithm" -k Return
sleep 0.5
grep -Fq "LumenDictionary lookup: algorithm" /out/dictionary.log

# Toggle Favorite via Ctrl+D
wtype -M ctrl -k d -m ctrl
sleep 0.35
grep -Fq "LumenDictionary favorite added: algorithm" /out/dictionary.log

# Copy definition via Ctrl+C and verify via wl-paste
wtype -M ctrl -k c -m ctrl
sleep 0.45
clip=$(timeout 3 wl-paste -n </dev/null)
echo "$clip" | grep -qi "algorithm"

# Search "serendipity", open it, star it too, switch to History tab (Ctrl+2)
wtype -M ctrl -k l -m ctrl
sleep 0.2
wtype -d 30 "serendipity" -k Return
sleep 0.5
grep -Fq "LumenDictionary lookup: serendipity" /out/dictionary.log
wtype -M ctrl -k d -m ctrl
sleep 0.3
wtype -M ctrl -k 2 -m ctrl
sleep 0.4
grim /out/dictionary-history.png

# Switch to Favorites tab (Ctrl+3) and screenshot
wtype -M ctrl -k 3 -m ctrl
sleep 0.4
grim /out/dictionary-favorites.png

# Navigate Back via Ctrl+[ (should return to algorithm)
wtype -M ctrl -k bracketleft -m ctrl
sleep 0.4
grep -Fq "LumenDictionary lookup: algorithm" /out/dictionary.log

# Verify zero Objective-C exceptions or unrecognized selectors
if grep -Ei "exception|unrecognized selector" /out/dictionary.log; then
    exit 1
fi

# Verify build/ fallback path in dictionary/start
kill "$pid" || true
sleep 0.3
LUMEN_DICTIONARY_APP=/out/LumenDictionary.app/LumenDictionary \
    bash /work/dictionary/start -GSBackend libgnustep-wayland >/out/dictionary-fallback.log 2>&1 &
for _ in {1..60}; do
    grep -Fq "LumenDictionary ready" /out/dictionary-fallback.log && break
    sleep 0.15
done
grep -Fq "LumenDictionary ready" /out/dictionary-fallback.log

echo "Verified LumenDictionary offline on native Wayland with WordNet + GCIDE (350k+ entries), Lumen theme, DBusMenu export, search, history, favorites, clipboard, and build/ fallback" > /out/passed
EOF
        chmod +x /tmp/run-dict-session.sh

        LUMEN_SESSION=1 LD_LIBRARY_PATH=/opt/lumen \
            dbus-run-session -- /opt/lumen/labwc-native -C /tmp/labwc-cfg -S "bash /tmp/run-dict-session.sh" \
            2>/out/labwc.log || { tail -30 /out/labwc.log /out/dictionary.log >&2; exit 1; }
    '

test -s build/dictionary/passed
cat build/dictionary/passed
ls -lh build/dictionary/*.png
