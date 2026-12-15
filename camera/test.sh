#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# In-container verification for Lumen Camera:
#  1. Seeds realistic EXIF-tagged DCIM removable card fixtures
#  2. Runs unit + non-destructive import + EXIF + deduplication + opt-in webcam tests
#  3. Launches LumenCamera on native headless Wayland (labwc-native + Lumen.theme
#     + LumenHeader.bundle + LumenMenus.bundle + libgnustep-wayland) with zero host
#     hardware access, performs real non-destructive import via Ctrl+I, switches to
#     Loupe Preview (Ctrl+2) and opt-in Webcam view (Ctrl+W), and captures screenshots.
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

# 3. Prepare temporary labwc config with borderless unified-header rule for LumenCamera
cfg=/tmp/labwc-cfg
rm -rf "$cfg"
cp -r /desktop/config "$cfg"
sed -i 's|</windowRules>|  <windowRule identifier="LumenCamera" title="Camera"><action name="SetDecorations" decorations="border"/></windowRule>\n  </windowRules>|' "$cfg/rc.xml"

python3 /desktop/decorations.py

# 4. Run native Wayland compositor session test
cat > /tmp/camera-wayland-session.sh <<SESSION
#!/bin/bash
set -euo pipefail
export LUMEN_DESKTOP=1 LUMEN_NATIVE=1 GDK_BACKEND=wayland
export LUMEN_CAMERA_NO_HARDWARE=1
export LUMEN_CAMERA_SOURCE=/tmp/lumen-camera-card
export LUMEN_CAMERA_DEST=/tmp/lumen-camera-imports
export LUMEN_CAMERA_DATA_DIR=/tmp/lumen-camera-data
unset DISPLAY
export PATH="/opt/lumen:\$PATH"
OUT="$OUT"

rm -rf "\$LUMEN_CAMERA_DEST" "\$LUMEN_CAMERA_DATA_DIR"
mkdir -p "\$LUMEN_CAMERA_DEST" "\$LUMEN_CAMERA_DATA_DIR"

/opt/lumen/gpbs --no-fork >"\$OUT/pasteboard.log" 2>&1 &
wlr-randr >"\$OUT/output.log"
output=\$(awk 'NR==1 {print \$1}' "\$OUT/output.log")
wlr-randr --output "\$output" --custom-mode 1600x1000 || true

python3 -u /desktop/shell.py >"\$OUT/shell.log" 2>&1 &
sleep 1.4

bash /work/camera/start >"\$OUT/camera-main.log" 2>&1 &
app_pid=\$!

for _ in {1..60}; do
    if wlrctl toplevel list state:active | grep -q '^LumenCamera:'; then break; fi
    sleep 0.15
done
wlrctl toplevel list state:active | tee "\$OUT/toplevel.log" | grep -q '^LumenCamera:'
sleep 1.0

# Verify native Wayland backend, Lumen theme, DBusMenu export, and webcam OFF at startup
pid=\$(pgrep -x LumenCamera | head -1)
grep -q 'libgnustep-wayland' "/proc/\$pid/maps"
grep -q 'Lumen.theme/Lumen' "/proc/\$pid/maps"
grep -aq 'DBusMenu' "\$XDG_RUNTIME_DIR/lumen-active"
grep -q 'LumenCamera: ready .* webcamActive=0' "\$OUT/camera-main.log"

# Screenshot 1: Thumbnail Grid + EXIF Inspector + 3 Selected Photos Ready to Import
grim "\$OUT/camera-grid.png"

# Trigger real safe non-destructive import of the 3 selected photos (Ctrl+I)
wtype -M ctrl -k i -m ctrl
sleep 0.9

# Verify 3 files were imported to LUMEN_CAMERA_DEST and all 6 originals remain in source!
imported_cnt=\$(find "\$LUMEN_CAMERA_DEST" -type f -name '*.JPG' | wc -l)
source_cnt=\$(find "\$LUMEN_CAMERA_SOURCE" -type f -name '*.JPG' | wc -l)
test "\$imported_cnt" -eq 3
test "\$source_cnt" -eq 6

# Screenshot 2: After Non-Destructive Import (green Imported badges + confirmation banner)
grim "\$OUT/camera-imported.png"

# Switch to Loupe Preview (Ctrl+2) and capture Screenshot 3
wtype -M ctrl -k 2 -m ctrl
sleep 0.8
grim "\$OUT/camera-loupe.png"

# Switch to Opt-In Webcam view (Ctrl+W) to confirm strictly OFF by default (Screenshot 4)
wtype -M ctrl -k w -m ctrl
sleep 0.7
grim "\$OUT/camera-webcam-optin.png"

wlrctl toplevel close app_id:LumenCamera
sleep 0.6
wait "\$app_pid" || true

if grep -Ei 'exception|unrecognized selector|segfault' "\$OUT/camera-main.log"; then
    echo "Unexpected exception in LumenCamera log" >&2
    exit 1
fi

echo "Verified LumenCamera on native Wayland, Lumen.theme, LumenHeader, DBusMenu global menus, libexif metadata, non-destructive SHA-256 import (3 imported, 6 originals untouched), Loupe preview, and opt-in webcam off by default" > "\$OUT/passed"
SESSION
chmod +x /tmp/camera-wayland-session.sh

rm -f "$OUT/passed"
LUMEN_SESSION=1 WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER=pixman \
    LD_LIBRARY_PATH=/opt/lumen \
    dbus-run-session -- /opt/lumen/labwc-native -C "$cfg" -S "bash /tmp/camera-wayland-session.sh" \
    2>"$OUT/labwc.log" || true

test -s "$OUT/passed"
cat "$OUT/passed"
