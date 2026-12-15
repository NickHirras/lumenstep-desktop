#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Isolated rootless Podman build, unit test, and native Wayland verification for Lumen Calculator.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

mkdir -p build/calculator
image="localhost/lumen-calculator-test:latest"

echo "==> Building isolated container image ($image) from localhost/lumen-desktop..."
podman build --jobs 2 -t "$image" -f calculator/Containerfile .

echo "==> Building local build/calculator/LumenCalculator.app and running unit tests..."
podman run --rm --network=none \
    --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    -e HOME=/tmp \
    -v "$PWD/kit:/work/kit:ro" \
    -v "$PWD/calculator:/work/calculator:ro" \
    -v "$PWD/build/calculator:/work/build/calculator" \
    "$image" bash -ec '
        bash /work/calculator/build.sh
        gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -I/work/calculator \
            -o /tmp/calc-unit-tests \
            /work/calculator/tests.m /work/calculator/EMResponder.m /work/calculator/LMCalcEngine.m \
            $(gnustep-config --base-libs) -lm
        /tmp/calc-unit-tests
    '

echo "==> Running native Wayland integration test + screenshots in isolated labwc-native..."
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
    -v "$PWD/calculator:/work/calculator:ro" \
    -v "$PWD/build/calculator:/out" \
    "$image" bash -ec '
        set -euo pipefail
        mkdir -m 700 "$XDG_RUNTIME_DIR"
        mkdir -p "$HOME/GNUstep/Library" "$HOME/.config/gtk-3.0" /tmp/labwc-cfg
        printf "[Settings]\ngtk-shell-shows-menubar=1\n" > "$HOME/.config/gtk-3.0/settings.ini"
        python3 /desktop/decorations.py

        # Copy labwc config and append unified-header border rule for LumenCalculator
        cp /desktop/config/* /tmp/labwc-cfg/
        python3 - << "PY"
p = "/tmp/labwc-cfg/rc.xml"
txt = open(p).read()
rule = """    <windowRule identifier="LumenCalculator" title="Calculator">
      <action name="SetDecorations" decorations="border"/>
    </windowRule>
  </windowRules>"""
assert "</windowRules>" in txt
open(p, "w").write(txt.replace("</windowRules>", rule, 1))
PY

        cat > /tmp/run-calc-session.sh << "EOF"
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

# Launch via calculator/start with explicit -GSBackend libgnustep-wayland
bash /work/calculator/start -GSBackend libgnustep-wayland >/out/calculator.log 2>&1 &
for _ in {1..60}; do
    if grep -Fq "LumenCalculator ready" /out/calculator.log && \
       grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"; then
        break
    fi
    sleep 0.15
done
grep -Fq "LumenCalculator ready" /out/calculator.log
sleep 0.6

pid=$(pgrep -x LumenCalculator | head -1)
test -n "$pid"
grep -q "libgnustep-wayland-032.bundle" "/proc/$pid/maps"
grep -q "Lumen.theme/Lumen" "/proc/$pid/maps"
grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"

# Type real scientific calculations via Wayland keyboard
wtype -d 25 "2^10" -k Return
sleep 0.35
wtype -d 25 "nCr(10,3)" -k Return
sleep 0.35
wtype -d 25 "sin(30)+sqrt(16)*3" -k Return
sleep 0.4
grep -Fq "LumenCalculator eval: sin(30)+sqrt(16)×3 = 12.5" /out/calculator.log

# Test clipboard copy via Ctrl+C and verify with wl-paste
wtype -M ctrl -k c -m ctrl
sleep 0.4
clip=$(timeout 3 wl-paste -n </dev/null)
test "$clip" = "12.5"

# Type a live-preview expression and take scientific mode screenshot
wtype -d 25 "5!+cos(60)*10"
sleep 0.4
grim /out/calculator-scientific.png

# Evaluate it, then test safe error handling on 1/0
wtype -k Return
sleep 0.3
wtype -d 25 "1/0" -k Return
sleep 0.4
grep -Fq "Division by zero" /out/calculator.log
grim /out/calculator-error.png

# Clear, switch to Standard mode via Ctrl+1, compute 125*8, screenshot
wtype -k Escape
sleep 0.25
wtype -M ctrl -k 1 -m ctrl
sleep 0.35
wtype -d 25 "125*8" -k Return
sleep 0.35
grep -Fq "LumenCalculator eval: 125×8 = 1000" /out/calculator.log
grim /out/calculator-standard.png

# Verify zero Objective-C exceptions or unrecognized selectors
if grep -Ei "exception|unrecognized selector" /out/calculator.log; then
    exit 1
fi

# Verify build/ fallback path in calculator/start works when LUMEN_CALCULATOR_APP points to build/
kill "$pid" || true
sleep 0.3
LUMEN_CALCULATOR_APP=/out/LumenCalculator.app/LumenCalculator \
    bash /work/calculator/start -GSBackend libgnustep-wayland >/out/calculator-fallback.log 2>&1 &
for _ in {1..40}; do
    grep -Fq "LumenCalculator ready" /out/calculator-fallback.log && break
    sleep 0.15
done
grep -Fq "LumenCalculator ready" /out/calculator-fallback.log

echo "Verified LumenCalculator on native Wayland, Lumen theme, DBusMenu export, keyboard, scientific math, error safety, clipboard, and build/ fallback" > /out/passed
EOF
        chmod +x /tmp/run-calc-session.sh

        LUMEN_SESSION=1 LD_LIBRARY_PATH=/opt/lumen \
            dbus-run-session -- /opt/lumen/labwc-native -C /tmp/labwc-cfg -S "bash /tmp/run-calc-session.sh" \
            2>/out/labwc.log || { tail -30 /out/labwc.log /out/calculator.log >&2; exit 1; }
    '

test -s build/calculator/passed
cat build/calculator/passed
ls -lh build/calculator/*.png
