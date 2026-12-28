#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# In-container verification for Lumen Camera:
#  1. Seeds realistic EXIF-tagged DCIM removable card fixtures
#  2. Runs unit + non-destructive import + EXIF + deduplication + opt-in webcam tests
#  3. Launches LumenCamera on native headless Wayland (labwc-native + Lumen.theme
#     + LumenHeader.bundle + LumenMenus.bundle + libgnustep-wayland) with zero host
#     hardware access, performs real non-destructive import via Ctrl+I, switches to
#     Loupe Preview (Ctrl+2) and opt-in Webcam view (Ctrl+4), and captures screenshots.
set -euo pipefail

export HOME=/home/lumen
export XDG_RUNTIME_DIR=/tmp/runtime
export LUMEN_CAMERA_NO_HARDWARE=1
OUT="${LUMEN_CAMERA_OUT:-/out}"
mkdir -p -m 700 "$XDG_RUNTIME_DIR" "$HOME/GNUstep/Library" "$OUT" /tmp/lumen-camera-card /tmp/lumen-camera-imports

# 1. Seed realistic DCIM removable card fixtures
python3 /work/camera/seed_fixtures.py /tmp/lumen-camera-card

# 2. Run unit & non-destructive import safety tests
"$OUT/lumen-camera-tests" /tmp/lumen-camera-card | tee "$OUT/unit-tests.log"

# 3. Use the shipped labwc rules and a test-only compact resize binding
cfg=/tmp/labwc-cfg
rm -rf "$cfg"
cp -r /desktop/config "$cfg"

sed -i 's|<keyboard>|<keyboard><keybind key="F10"><action name="ResizeTo" width="320" height="560"/><action name="MoveTo" x="100" y="100"/></keybind>|' "$cfg/rc.xml"
sed -i '/<keyboard>/a <keybind key="F7"><action name="MoveTo" x="180" y="126"/></keybind>' "$cfg/rc.xml"
python3 /desktop/decorations.py

# 4. Run native Wayland compositor session test
cat > /tmp/camera-wayland-session.sh <<'SESSION'
#!/bin/bash
set -euo pipefail
export LUMEN_DESKTOP=1 LUMEN_NATIVE=1 GDK_BACKEND=wayland
export LUMEN_CAMERA_NO_HARDWARE=1
export LUMEN_CAMERA_SOURCE=/tmp/lumen-camera-card
export LUMEN_CAMERA_DEST=/tmp/lumen-camera-imports
export LUMEN_CAMERA_DATA_DIR=/tmp/lumen-camera-data
unset DISPLAY
export PATH="/opt/lumen:$PATH"
OUT="$LUMEN_CAMERA_OUT"

rm -rf "$LUMEN_CAMERA_DEST" "$LUMEN_CAMERA_DATA_DIR"
mkdir -p "$LUMEN_CAMERA_DEST" "$LUMEN_CAMERA_DATA_DIR"

/opt/lumen/gpbs --no-fork >"$OUT/pasteboard.log" 2>&1 &
wlr-randr >"$OUT/output.log"
output=$(awk 'NR==1 {print $1}' "$OUT/output.log")
wlr-randr --output "$output" --custom-mode 1600x1000 || true

rm -f "$OUT/ready"
LUMEN_SHELL_RESTART=1 python3 -u /desktop/shell.py >"$OUT/shell.log" 2>&1 &
for _ in {1..120}; do [[ -f "$OUT/ready" ]] && break; sleep .1; done
test -f "$OUT/ready"

exec 3> >(python3 /desktop/pointer.py)
Xvfb :72 -screen 0 800x600x24 -nolisten tcp >"$OUT/xvfb.log" 2>&1 &
sleep .3
reader=
if command -v orca >/dev/null; then
    DISPLAY=:72 orca --debug-file=/tmp/orca-debug --disable=speech,braille --no-setup >"$OUT/orca.log" 2>&1 &
    reader=$!
else
    echo "Orca is not installed. Skipping screen reader focus checks." | tee "$OUT/orca.log"
fi
bash /work/camera/start >"$OUT/camera-main.log" 2>&1 &
app_pid=$!

for _ in {1..60}; do
    if wlrctl toplevel list state:active | grep -q '^LumenCamera:'; then break; fi
    sleep 0.15
done
wlrctl toplevel list state:active | tee "$OUT/toplevel.log" | grep -q '^LumenCamera:'
sleep 1.0

# Verify native Wayland backend, Lumen theme, DBusMenu export, and webcam OFF at startup
pid=$(pgrep -x LumenCamera | head -1)
grep -q 'libgnustep-wayland' "/proc/$pid/maps"
grep -q 'Lumen.theme/Lumen' "/proc/$pid/maps"
grep -aq 'DBusMenu' "$XDG_RUNTIME_DIR/lumen-active"
grep -q 'LumenCamera: ready .* webcamActive=0' "$OUT/camera-main.log"

# Navigate to the empty library and back with the Sources list.
# Put the pointer targets in the same place even if the Dock started late.
wtype -k F7 -s 150 -M ctrl -k l -m ctrl
sleep .35
python3 /work/camera/accessibility.py "No photos here" >"$OUT/sources.log"
echo "271 240" >&3
sleep .15
echo down >&3
sleep .08
echo up >&3
sleep .3
# Click the first photo, then extend to the third with Shift+Right.
echo "510 310" >&3
sleep .15
echo down >&3
sleep .08
echo up >&3
sleep .25
wtype -M shift -k Right -s 150 -k Right -m shift
sleep .4
# Screenshot 1: Thumbnail Grid + EXIF Inspector + 3 Selected Photos Ready to Import
grim "$OUT/camera-grid.png"

# Focus the next row without changing the selected batch.
wtype -M ctrl -k Home -k Down -m ctrl
sleep .5
python3 /work/camera/accessibility.py >"$OUT/atspi.log"
# The inspector stays docked while Sources folds. The photo that has focus
# and the three selected photos must survive both changes in grid width.
wtype -M ctrl -k b -m ctrl -s 350
grim "$OUT/camera-folded.png"
python3 /work/camera/accessibility.py 'Extract Text & Codes' >>"$OUT/atspi.log"
python3 /work/camera/accessibility.py >>"$OUT/atspi.log"
wtype -M ctrl -k b -m ctrl -s 350
python3 /work/camera/accessibility.py 'Open Folder' >>"$OUT/atspi.log"
python3 /work/camera/accessibility.py >>"$OUT/atspi.log"
# Trigger real safe non-destructive import of the 3 selected photos (Ctrl+I)
wtype -M ctrl -k i -m ctrl
sleep 0.9

# Verify 3 files were imported to LUMEN_CAMERA_DEST and all 6 originals remain in source!
imported_cnt=$(find "$LUMEN_CAMERA_DEST" -type f -name '*.JPG' | wc -l)
source_cnt=$(find "$LUMEN_CAMERA_SOURCE" -type f -name '*.JPG' | wc -l)
test "$imported_cnt" -eq 3
test "$source_cnt" -eq 6

# Screenshot 2: After import, with the outcome in the reserved status line
grim "$OUT/camera-imported.png"
python3 /work/camera/accessibility.py "3 copied" >>"$OUT/atspi.log"

# Enter Loupe Preview and capture Screenshot 3
wtype -k Return
sleep 0.8
grim "$OUT/camera-loupe.png"

echo 'dark 4263eb 0' >"$XDG_RUNTIME_DIR/lumen-appearance"
wtype -M ctrl -k 0 -k equal -m ctrl
sleep .7
grim "$OUT/camera-zoom-dark.png"
python3 /work/camera/accessibility.py "Filmstrip" >>"$OUT/atspi.log"
# Move the pointer over the image, exercise pointer zoom and drag to pan.
echo "655 380" >&3
sleep .15
wtype -M ctrl -s 600 -m ctrl &
modifier=$!
sleep .2
echo scroll-up >&3
wait "$modifier"
echo down >&3
sleep .1
echo "755 435" >&3
sleep .1
echo up >&3
sleep .3
grim "$OUT/camera-pan.png"
wtype -k End -s 200 -k Escape
sleep .5
grim "$OUT/camera-dark.png"
# Switch to Opt-In Webcam view (Ctrl+4) to confirm strictly OFF by default (Screenshot 4)
wtype -M ctrl -k 4 -m ctrl
sleep 0.7
grim "$OUT/camera-webcam-optin.png"

wtype -k Return
sleep .4
grim "$OUT/camera-denied.png"
python3 /work/camera/accessibility.py "Webcam unavailable" >>"$OUT/atspi.log"
wtype -k Escape -s 250 -M ctrl -k r -m ctrl -s 300 -k F10
sleep .6
grim "$OUT/camera-compact.png"
wtype -M ctrl -k 3 -m ctrl
sleep .4
grim "$OUT/camera-info.png"
wtype -k Escape
for scale in 1.25 1.5 2 1; do
    wlr-randr --output "$output" --scale "$scale"
    sleep .5
    grim "$OUT/camera-scale-$scale.png"
done
if [[ -n $reader ]]; then
    kill -0 "$reader"
    grep -i 'Changing locus of focus' /tmp/orca-debug >"$OUT/focus.log"
    grep -q "to .icon: .IMG_0415.JPG" "$OUT/focus.log"
    grep -q "to .list item: .IMG_0417.JPG" "$OUT/focus.log"
    grep -q "to .button: .Enable Webcam" "$OUT/focus.log"
fi
# Simulate a source file going offline after selection, restore it and retry.
wtype -k End -s 200 -M shift -k Up -m shift
sleep .3
original=$(find "$LUMEN_CAMERA_SOURCE" -name IMG_0417.JPG)
mv "$original" /tmp/disconnected.JPG
wtype -M ctrl -k i -m ctrl
sleep .8
grim "$OUT/camera-partial.png"
python3 /work/camera/accessibility.py "Retry Failed" >>"$OUT/atspi.log"
test "$(find "$LUMEN_CAMERA_DEST" -name "*.JPG" | wc -l)" -eq 4
mv /tmp/disconnected.JPG "$original"
wtype -k Return
sleep .8
grim "$OUT/camera-retried.png"
test "$(find "$LUMEN_CAMERA_DEST" -name "*.JPG" | wc -l)" -eq 5
for copy in "$LUMEN_CAMERA_DEST"/*/*.JPG; do
    cmp "$copy" "$LUMEN_CAMERA_SOURCE/DCIM/100LUMEN/$(basename "$copy")"
done
wtype -M ctrl -k w -m ctrl
sleep .5
wtype -M ctrl -k w -m ctrl
wait "$app_pid"
LUMEN_REDUCED_MOTION=YES timeout 12 "$OUT/camera-workflows" -GSBackend libgnustep-wayland \
    -GSTheme /work/build/Lumen.theme -GSSuppressAppIcon YES >"$OUT/workflow.log" 2>&1
grep -q "Assistant requests passed" "$OUT/workflow.log"
grep -q "idle exit passed" "$OUT/workflow.log"

if grep -Ei 'exception|unrecognized selector|segfault' "$OUT/camera-main.log"; then
    echo "Unexpected exception in LumenCamera log" >&2
    exit 1
fi

echo "Verified LumenCamera on native Wayland, Lumen.theme, LumenHeader, DBusMenu global menus, libexif metadata, non-destructive SHA-256 import (3 initial copies, 1 partial batch, 1 retry, 6 originals untouched), Loupe preview, and opt-in webcam off by default" > "$OUT/passed"
SESSION
chmod +x /tmp/camera-wayland-session.sh

rm -f "$OUT/passed"
LUMEN_SESSION=1 WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER=pixman \
    LD_LIBRARY_PATH=/opt/lumen \
    dbus-run-session -- /opt/lumen/labwc-native -C "$cfg" -S "bash /tmp/camera-wayland-session.sh" \
    2>"$OUT/labwc.log" || true

test -s "$OUT/passed"
cat "$OUT/passed"
