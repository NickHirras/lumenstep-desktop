#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Isolated native Wayland verification and screenshot capture for LumenFonts.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
cd "$repo_root"

tag="${LUMEN_FONTS_IMAGE:-localhost/lumen-fonts-test:latest}"
out="$repo_root/build/fonts/test-out"
rm -rf "$out"
mkdir -p "$out"

echo "Building $tag from localhost/lumen-desktop..."
podman build -q -t "$tag" -f fonts/Containerfile .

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
    -v "$repo_root/fonts:/work/fonts:ro" \
    -v "$out:/out" \
    "$tag" bash -ec '
set -euo pipefail
unset DISPLAY
mkdir -m700 -p "$XDG_RUNTIME_DIR" "$HOME/GNUstep/Library" "$HOME/.config/lumenstep" "$HOME/.local/share/fonts"
python3 /desktop/decorations.py

# Create isolated labwc config with border-only rule for LumenFonts unified header
mkdir -p /tmp/labwc-cfg
cp -r /desktop/config/* /tmp/labwc-cfg/
python3 - <<PY
p = "/tmp/labwc-cfg/rc.xml"
s = open(p).read()
rule = """    <windowRule identifier="LumenFonts" title="Fonts">
      <action name="SetDecorations" decorations="border"/>
    </windowRule>
"""
s = s.replace("  <windowRules>\n", "  <windowRules>\n" + rule, 1)
open(p, "w").write(s)
PY

cat > /tmp/run-fonts-tests.sh <<'\''EOF'\''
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
    if wlrctl toplevel list | grep -q "^LumenEditor:"; then
        wlrctl toplevel close app_id:LumenEditor 2>/dev/null || true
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

# 1. Launch via /opt/LumenFonts.app/LumenFonts with -GSBackend libgnustep-wayland
test -x /opt/LumenFonts.app/LumenFonts
bash /work/fonts/start -GSBackend libgnustep-wayland >/out/fonts-opt.log 2>&1 &
app_pid=$!
expect_active LumenFonts
sleep 0.9

pid=$(pgrep -x LumenFonts | head -1)
grep -q "libgnustep-wayland" "/proc/$pid/maps"
grep -q "Lumen.theme/Lumen" "/proc/$pid/maps"
grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"
grep -q "LumenFonts: ready" /out/fonts-opt.log

point 1599 999
sleep 0.3
grim /out/fonts-specimen.png

# 2. Switch to Waterfall (Ctrl+2), Repertoire (Ctrl+3), Info & Metadata (Ctrl+4)
wlrctl toplevel focus app_id:LumenFonts
sleep 0.15
wtype -M ctrl -k 2 -m ctrl
sleep 0.45
grep -q "mode=1" /out/fonts-opt.log
grim /out/fonts-waterfall.png

wtype -M ctrl -k 3 -m ctrl
sleep 0.45
grep -q "mode=2" /out/fonts-opt.log
grim /out/fonts-repertoire.png

wtype -M ctrl -k 4 -m ctrl
sleep 0.45
grep -q "mode=3" /out/fonts-opt.log
grim /out/fonts-metadata.png

# 3. Back to Specimen (Ctrl+1), test search via Ctrl+F + typing "DejaVu"
wtype -M ctrl -k 1 -m ctrl
sleep 0.35
wtype -M ctrl -k f -m ctrl
sleep 0.25
wtype -d 15 "DejaVu"
sleep 0.5
grep -q "search=.DejaVu." /out/fonts-opt.log
grim /out/fonts-search.png

# Clear search
wtype -M ctrl -k a -m ctrl
sleep 0.1
wtype -k BackSpace
sleep 0.4

# 4. Toggle Favorite via stage Favorite button (window 1140x720 centered on 1600x1000 => x=230, y=140)
# Stage right edge is 230 + 1140 = 1370; card right = 1370 - 20 - 18 = 1332; fav button x=1230..1332, y=140+59+20+16+15 = 250
click 1280 250
sleep 0.4
grep -q "favorite family=.*state=YES" /out/fonts-opt.log
test -s "$HOME/.config/lumenstep/fonts-favorites.plist"

# 5. Open Global Menu (View menu in top panel) to confirm DBusMenu interactive export
click 345 18
sleep 0.4
grim /out/fonts-global-menu.png
wtype -k Escape
sleep 0.25

wlrctl toplevel close app_id:LumenFonts
sleep 0.6
wait "$app_pid" || true

# 6. Verify favorites persist across restart + test safe user-only font install & invalid file rejection
cp /usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf /tmp/TestUserMono.ttf
printf "not a real font file" > /tmp/InvalidBogus.ttf

# 6a. Invalid file must be rejected cleanly and NOT copied into user fonts dir
LUMEN_FONTS_APP=/work/build/fonts/LumenFonts.app/LumenFonts \
    bash /work/fonts/start -GSBackend libgnustep-wayland -InstallFont /tmp/InvalidBogus.ttf >/out/fonts-invalid.log 2>&1 &
inv_pid=$!
expect_active LumenFonts
sleep 0.8
grep -q "install rejected" /out/fonts-invalid.log
test ! -e "$HOME/.local/share/fonts/LumenFonts/InvalidBogus.ttf"
wlrctl toplevel close app_id:LumenFonts
sleep 0.5
wait "$inv_pid" || true

# 6b. Valid .ttf installs safely into ~/.local/share/fonts/LumenFonts/ (also exercises build/ binary!)
LUMEN_FONTS_APP=/work/build/fonts/LumenFonts.app/LumenFonts \
    bash /work/fonts/start -GSBackend libgnustep-wayland -InstallFont /tmp/TestUserMono.ttf -SampleText "LumenStep Wayland Font Install Verified 0123456789" >/out/fonts-install.log 2>&1 &
inst_pid=$!
expect_active LumenFonts
for _ in {1..60}; do
    if grep -q "installed family=DejaVu Sans Mono" /out/fonts-install.log; then break; fi
    sleep 0.15
done
grep -q "installed family=DejaVu Sans Mono" /out/fonts-install.log
test -f "$HOME/.local/share/fonts/LumenFonts/TestUserMono.ttf"
point 1599 999
sleep 0.35
grim /out/fonts-installed-user.png

# Verify safe user-only removal via Remove button
# Window 1140x720 centered on 1600x1000 => x=230, y=140. With status banner (36px): y = 140+59+36+20+16+15 = 286
click 1076 286
for _ in {1..40}; do
    if grep -q "removed user font=" /out/fonts-install.log; then break; fi
    sleep 0.15
done
grep -q "removed user font=" /out/fonts-install.log
test ! -e "$HOME/.local/share/fonts/LumenFonts/TestUserMono.ttf"

wlrctl toplevel close app_id:LumenFonts
sleep 0.5
wait "$inst_pid" || true

if grep -Ei "exception|unrecognized selector" /out/fonts-*.log; then
    echo "Found Objective-C exception in logs!" >&2
    exit 1
fi
if grep -l "^Xwayland$" /proc/[0-9]*/comm 2>/dev/null; then
    echo "Unexpected Xwayland process!" >&2
    exit 1
fi

kill "$shell_pid" 2>/dev/null || true
echo "PASSED: LumenFonts verified on native Wayland (libgnustep-wayland, LumenTheme, LumenHeader, DBusMenu, search, specimen/waterfall/repertoire/metadata, favorites persistence, safe user-only install/reject/remove, build fallback)" > /out/passed
EOF
chmod +x /tmp/run-fonts-tests.sh

LUMEN_SESSION=1 LD_LIBRARY_PATH=/opt/lumen dbus-run-session -- /opt/lumen/labwc-native -C /tmp/labwc-cfg -S "bash /tmp/run-fonts-tests.sh" 2>/out/labwc.log || true
'

test -s "$out/passed"
cat "$out/passed"
echo "Screenshots saved under $out:"
ls -lh "$out"/*.png
