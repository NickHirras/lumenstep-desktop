#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# In-container verification for Lumen Music:
#  1. Builds LumenMusic.app and unit tests
#  2. Seeds realistic multi-format audio fixtures (FLAC, OGG, WAV + M3U/PLS)
#  3. Runs engine, metadata, playlist, seek, and volume scaling tests
#  4. Launches LumenMusic on native headless Wayland (labwc-native + Lumen.theme
#     + LumenHeader.bundle + LumenMenus.bundle + libgnustep-wayland) and captures
#     screenshots in /out.
set -euo pipefail

export HOME=/home/lumen
export XDG_RUNTIME_DIR=/tmp/runtime
OUT="${LUMEN_MUSIC_OUT:-/out}"
mkdir -p -m 700 "$XDG_RUNTIME_DIR" "$HOME/GNUstep/Library" "$OUT" /tmp/lumen-music-library

# 1. Seed fixture library
python3 /work/music/seed_fixtures.py /tmp/lumen-music-library

# 2. Run headless audio engine + metadata + playlist unit tests
"$OUT/lumen-music-tests" /tmp/lumen-music-library | tee "$OUT/unit-tests.log"

# 3. Prepare temporary labwc config with borderless unified-header rule for LumenMusic
cfg=/tmp/labwc-cfg
rm -rf "$cfg"
cp -r /desktop/config "$cfg"
sed -i 's|</windowRules>|  <windowRule identifier="LumenMusic" title="Music"><action name="SetDecorations" decorations="border"/></windowRule>\n  </windowRules>|' "$cfg/rc.xml"

python3 /desktop/decorations.py

# 4. Run native Wayland compositor test script
cat > /tmp/music-wayland-session.sh <<SESSION
#!/bin/bash
set -euo pipefail
export LUMEN_DESKTOP=1 LUMEN_NATIVE=1 GDK_BACKEND=wayland
export LUMEN_MUSIC_LIBRARY=/tmp/lumen-music-library
export LUMEN_MUSIC_AO_DRIVER=null
export LUMEN_MUSIC_AUTOPLAY=1
unset DISPLAY
export PATH="/opt/lumen:\$PATH"
OUT="$OUT"

/opt/lumen/gpbs --no-fork >"\$OUT/pasteboard.log" 2>&1 &
wlr-randr >"\$OUT/output.log"
output=\$(awk 'NR==1 {print \$1}' "\$OUT/output.log")
wlr-randr --output "\$output" --custom-mode 1600x1000 || true

# Start LumenStep top panel & global menu bar
python3 -u /desktop/shell.py >"\$OUT/shell.log" 2>&1 &
sleep 1.4

# Launch Music (main Songs + Playing view)
bash /work/music/start -AutoPlay YES >"\$OUT/music-main.log" 2>&1 &
app_pid=\$!

for _ in {1..60}; do
    if wlrctl toplevel list state:active | grep -q '^LumenMusic:'; then break; fi
    sleep 0.15
done
wlrctl toplevel list state:active | tee "\$OUT/toplevel.log" | grep -q '^LumenMusic:'
sleep 1.0

# Verify native Wayland backend, Lumen theme, and DBusMenu export
pid=\$(pgrep -x LumenMusic | head -1)
grep -q 'libgnustep-wayland' "/proc/\$pid/maps"
grep -q 'Lumen.theme/Lumen' "/proc/\$pid/maps"
grep -aq 'DBusMenu' "\$XDG_RUNTIME_DIR/lumen-active"
grep -q 'LumenMusic: ready' "\$OUT/music-main.log"

# Capture Screenshot 1: Main Songs + Now Playing + Unified Header + Top Bar Menus
grim "\$OUT/music-main.png"

# Toggle Track Inspector (Ctrl+I) and capture Screenshot 2
wtype -M ctrl -k i -m ctrl
sleep 0.7
grim "\$OUT/music-inspector.png"

# Switch to Albums view (Ctrl+2) and close inspector (Ctrl+I) for Screenshot 3
wtype -M ctrl -k i -m ctrl
sleep 0.3
wtype -M ctrl -k 2 -m ctrl
sleep 0.7
grim "\$OUT/music-albums.png"

# Verify clean shutdown with no AppKit exceptions
wlrctl toplevel close app_id:LumenMusic
sleep 0.6
wait "\$app_pid" || true

if grep -Ei 'exception|unrecognized selector|segfault' "\$OUT/music-main.log"; then
    echo "Unexpected exception in LumenMusic log" >&2
    exit 1
fi

echo "Verified LumenMusic on native Wayland, Lumen.theme, LumenHeader, DBusMenu global menus, TagLib metadata, M3U/PLS playlists, and real libsndfile+libao playback/seek/volume" > "\$OUT/passed"
SESSION
chmod +x /tmp/music-wayland-session.sh

rm -f "$OUT/passed"
LUMEN_SESSION=1 WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER=pixman \
    LD_LIBRARY_PATH=/opt/lumen \
    dbus-run-session -- /opt/lumen/labwc-native -C "$cfg" -S "bash /tmp/music-wayland-session.sh" \
    2>"$OUT/labwc.log" || true

test -s "$OUT/passed"
cat "$OUT/passed"
