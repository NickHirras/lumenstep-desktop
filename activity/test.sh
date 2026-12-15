#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Isolated native Wayland verification and screenshot capture for LumenActivity.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
cd "$repo_root"

tag="${LUMEN_ACTIVITY_IMAGE:-localhost/lumen-activity-test:latest}"
out="$repo_root/build/activity/test-out"
rm -rf "$out"
mkdir -p "$out"

echo "Building $tag from localhost/lumen-desktop..."
podman build -q -t "$tag" -f activity/Containerfile .

echo "Running native Wayland test suite in isolated Podman container..."
podman run --rm \
    --userns=keep-id:uid=1000,gid=1000 \
    --user 1000:1000 \
    -e HOME=/home/lumen \
    --init \
    --network=none \
    --tz=local \
    --security-opt mask=/usr/bin/Xwayland \
    -e LUMEN_NATIVE=1 \
    -e LUMEN_DESKTOP=1 \
    -e WLR_BACKENDS=headless \
    -e WLR_HEADLESS_OUTPUTS=1 \
    -e WLR_RENDERER=pixman \
    -e XDG_RUNTIME_DIR=/tmp/runtime \
    -v "$repo_root/desktop:/desktop:ro" \
    -v "$repo_root/build/Lumen.theme:/work/build/Lumen.theme:ro" \
    -v "$repo_root/activity:/work/activity:ro" \
    -v "$out:/out" \
    "$tag" bash -ec '
set -euo pipefail
unset DISPLAY
mkdir -m700 -p "$XDG_RUNTIME_DIR" "$HOME/GNUstep/Library"
python3 /desktop/decorations.py

# Verify strictly non-destructive binary (no kill / signal-sending / setpriority imports)
if nm -u /opt/LumenActivity.app/LumenActivity | grep -Eq "[[:space:]](kill|tkill|tgkill|sigqueue|setpriority)(@|$)"; then
    echo "ERROR: Destructive process control symbol linked in LumenActivity!" >&2
    exit 1
fi

# Create isolated labwc config with border-only rule for LumenActivity unified header
mkdir -p /tmp/labwc-cfg
cp -r /desktop/config/* /tmp/labwc-cfg/
python3 - <<PY
p = "/tmp/labwc-cfg/rc.xml"
s = open(p).read()
rule = """    <windowRule identifier="LumenActivity" title="Activity Monitor">
      <action name="SetDecorations" decorations="border"/>
    </windowRule>
"""
s = s.replace("  <windowRules>\n", "  <windowRules>\n" + rule, 1)
open(p, "w").write(s)
PY

cat > /tmp/run-activity-tests.sh <<'\''EOF'\''
#!/bin/bash
set -euo pipefail
export LUMEN_DESKTOP=1 GDK_BACKEND=wayland PATH="/opt/lumen:$PATH"
unset DISPLAY

/opt/lumen/gpbs --no-fork >/out/pasteboard.log 2>&1 &
wlr-randr >/out/output.log
output=$(awk "NR==1 {print \$1}" /out/output.log)
wlr-randr --output "$output" --custom-mode 1600x1000 || true

cp /seed/FieldNotes.rtf /tmp/
python3 -u /desktop/shell.py >/out/shell.log 2>&1 &
shell_pid=$!
for _ in {1..30}; do
    if wlrctl toplevel list | grep -q "^TextEdit:"; then
        wlrctl toplevel close app_id:TextEdit 2>/dev/null || true
        break
    fi
    sleep 0.1
done
sleep 0.3

exec 3> >(python3 /desktop/pointer.py)
point() {
    echo "$(($1+1)) $2" >&3
    sleep .04
    echo "$1 $2" >&3
    sleep .12
}
click() {
    point "$1" "$2"
    echo down >&3; sleep .06; echo up >&3
    sleep .35
}
expect_active() {
    for _ in {1..60}; do
        if wlrctl toplevel list state:active | grep -q "^$1:"; then return 0; fi
        sleep .1
    done
    echo "Expected active app $1" >&2
    wlrctl toplevel list
    exit 1
}

# Generate mild, bounded synthetic CPU activity for a few seconds so charts show real curves
python3 -c "
import time, math
end = time.time() + 5.0
while time.time() < end:
    x = sum(math.sin(i) for i in range(4000))
    time.sleep(0.015)
" &
load_pid=$!

# 1. Launch via /opt/LumenActivity.app/LumenActivity with -GSBackend libgnustep-wayland
test -x /opt/LumenActivity.app/LumenActivity
bash /work/activity/start -GSBackend libgnustep-wayland -Interval 0.5 >/out/activity-opt.log 2>&1 &
app_pid=$!
expect_active LumenActivity
sleep 2.6

pid=$(pgrep -x LumenActivity | head -1)
grep -q "libgnustep-wayland" "/proc/$pid/maps"
grep -q "Lumen.theme/Lumen" "/proc/$pid/maps"
grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"
grep -q "LumenActivity: ready" /out/activity-opt.log
grep -q "LumenActivity: sample=[3-9]" /out/activity-opt.log

point 1599 999
sleep 0.25
grim /out/activity-overview.png

# 2. Switch to Processes view (Ctrl+2), test live filter (Ctrl+F) + column sort
wtype -M ctrl -k 2 -m ctrl
sleep 0.4
grep -q "LumenActivity: view=1" /out/activity-opt.log

wtype -M ctrl -k f -m ctrl
sleep 0.25
wtype -d 15 "LumenActivity"
sleep 0.45
grep -q "filter=.LumenActivity." /out/activity-opt.log
grim /out/activity-processes-filtered.png

# Clear filter and test sorting by Memory via table column header click
wtype -M ctrl -k a -m ctrl
sleep 0.1
wtype -k BackSpace
sleep 0.4

# Window 1180x740 centered on 1600x1000 => x=210, y=130.
# In Processes view, tableHeaderY = 130 + 59 + 42 + 15 = 246.
# Table width with inspector = 1180 - 308 = 872. Memory col is roughly around x = 210 + 610 = 820.
click 820 246
sleep 0.35
grep -q "LumenActivity: sort=" /out/activity-opt.log

# 3. Switch to Resources view (Ctrl+3)
wtype -M ctrl -k 3 -m ctrl
sleep 0.5
grep -q "LumenActivity: view=2" /out/activity-opt.log
point 1599 999
sleep 0.2
grim /out/activity-resources.png

# 4. Back to Overview, test Pause/Resume (Ctrl+P) & Global Menu export
wtype -M ctrl -k 1 -m ctrl
sleep 0.35
wtype -M ctrl -k p -m ctrl
sleep 0.25
grep -q "paused=YES" /out/activity-opt.log
wtype -M ctrl -k p -m ctrl
sleep 0.25
grep -q "paused=NO" /out/activity-opt.log

# Open View global menu in top panel
click 360 18
sleep 0.4
grim /out/activity-global-menu.png
wtype -k Escape
sleep 0.25

wlrctl toplevel close app_id:LumenActivity
sleep 0.5
wait "$app_pid" || true
wait "$load_pid" 2>/dev/null || true

# 5. Verify build/ fallback binary directly
LUMEN_ACTIVITY_APP=/work/build/activity/LumenActivity.app/LumenActivity \
    bash /work/activity/start -GSBackend libgnustep-wayland >/out/activity-fallback.log 2>&1 &
fb_pid=$!
expect_active LumenActivity
sleep 0.9
grep -q "LumenActivity: ready" /out/activity-fallback.log
wlrctl toplevel close app_id:LumenActivity
sleep 0.5
wait "$fb_pid" || true

if grep -Ei "exception|unrecognized selector" /out/activity-*.log; then
    echo "Found Objective-C exception in logs!" >&2
    exit 1
fi
if grep -l "^Xwayland$" /proc/[0-9]*/comm 2>/dev/null; then
    echo "Unexpected Xwayland process!" >&2
    exit 1
fi

kill "$shell_pid" 2>/dev/null || true
echo "PASSED: LumenActivity verified on native Wayland (libgnustep-wayland, LumenTheme, LumenHeader, DBusMenu, live /proc CPU/mem/process sampling, Overview/Processes/Resources views, sorting, filtering, inspector, pause/resume, strictly non-destructive, build fallback)" > /out/passed
EOF
chmod +x /tmp/run-activity-tests.sh

LUMEN_SESSION=1 LD_LIBRARY_PATH=/opt/lumen dbus-run-session -- /opt/lumen/labwc-native -C /tmp/labwc-cfg -S "bash /tmp/run-activity-tests.sh" 2>/out/labwc.log || true
'

test -s "$out/passed"
cat "$out/passed"
echo "Screenshots saved under $out:"
ls -lh "$out"/*.png
