#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Isolated build & test harness for live light/dark/accent/tint support.
# Builds strictly under build/appearance-objc/ inside localhost/lumen-desktop.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT_REL="build/appearance-objc"
OUT_DIR="$REPO_ROOT/$OUT_REL"
mkdir -p "$OUT_DIR"

echo "==> Running isolated build, unit tests, app-compat compile checks, and live visual showcase in localhost/lumen-desktop..."

podman run --rm --init --network=none \
    -v "$REPO_ROOT:/work:rw" \
    -w /work \
    localhost/lumen-desktop:latest \
    bash -euo pipefail -c '
OUT=/work/build/appearance-objc
mkdir -p "$OUT/Lumen.theme/Resources/ThemeImages" "$OUT/LumenHeader.bundle/Resources" "$OUT/compat" "$OUT/shots"

FLAGS="$(gnustep-config --objc-flags) -std=gnu11"
LIBS="$(gnustep-config --gui-libs)"

echo "[1/5] Building isolated Lumen.theme & LumenHeader.bundle..."
cp /work/theme/Info-gnustep.plist "$OUT/Lumen.theme/Resources/"
sh /work/theme/images.sh "$OUT/Lumen.theme/Resources/ThemeImages"
gcc $FLAGS -shared -o "$OUT/Lumen.theme/Lumen" /work/theme/Lumen.m $LIBS

echo "{ NSExecutable = LumenHeader; NSPrincipalClass = LumenHeader; }" > "$OUT/LumenHeader.bundle/Resources/Info-gnustep.plist"
gcc $FLAGS -shared -o "$OUT/LumenHeader.bundle/LumenHeader" /work/desktop/LumenHeader.m $LIBS

echo "[2/5] Verifying API/compilation compatibility with existing LumenKit consumers..."
# Compile-check real apps against updated kit/LumenKit.h (keeping .d files out of repo root)
(
    cd "$OUT/compat"
    gcc $FLAGS $(pkg-config --cflags gio-2.0) -MF /dev/null -I /work/calendar -I /work/kit -fsyntax-only /work/calendar/AgendaDemo.m
    gcc $FLAGS -MF /dev/null -I /work/contacts -I /work/kit -fsyntax-only /work/contacts/ContactsDemo.m
    gcc $FLAGS $(pkg-config --cflags gio-2.0 gstreamer-1.0 gstreamer-app-1.0 gstreamer-video-1.0 md4c poppler-glib cairo gdk-pixbuf-2.0 libjpeg libpng) -MF /dev/null -I /work/files -I /work/kit -fsyntax-only /work/files/FilesDemo.m
    gcc $FLAGS $(pkg-config --cflags poppler-glib cairo) -MF /dev/null -I /work/mail -I /work/kit -fsyntax-only /work/mail/LumenMail.m
    gcc $FLAGS -MF /dev/null -fsyntax-only /work/store/StoreViews.m
)
echo "    All LumenKit consumers compiled cleanly!"

echo "[3/5] Building and running unit + live watcher integration tests..."
gcc $FLAGS -o "$OUT/appearance_unit" /work/theme/tests/appearance_unit.m $LIBS
xvfb-run -a -s "-screen 0 1280x900x24" "$OUT/appearance_unit" "$OUT/Lumen.theme"

echo "[4/5] Building visual showcase and capturing live appearance transitions..."
gcc $FLAGS -o "$OUT/appearance_showcase" /work/theme/tests/appearance_showcase.m $LIBS

xvfb-run -a -s "-screen 0 1280x900x24" bash -euo pipefail -c "
OUT=/work/build/appearance-objc
RT=\$(mktemp -d /tmp/lumen-rt-XXXXXX)
export XDG_RUNTIME_DIR=\"\$RT\"
trap \"kill \\\${pid:-} 2>/dev/null || true; rm -rf \$RT\" EXIT

# Start showcase with NO appearance file (default untinted light)
\"\$OUT/appearance_showcase\" --watch-badge \"\$OUT/Lumen.theme\" \"\$OUT/LumenHeader.bundle\" >\"\$OUT/showcase.log\" 2>&1 &
pid=\$!

sleep .4
win=\$(timeout 10 xdotool search --sync --onlyvisible --name \"Lumen Appearance Showcase\" | head -1)
test -n \"\$win\"
sleep 0.7
xdotool windowfocus \"\$win\"
sleep 0.3

capture() {
    local name=\"\$1\"
    import -window \"\$win\" \"\$OUT/shots/\$name.png\"
    echo \"    Captured \$name.png\"
}

write_app() {
    printf \"%s\n\" \"\$1\" > \"\$RT/lumen-appearance.tmp\"
    mv \"\$RT/lumen-appearance.tmp\" \"\$RT/lumen-appearance\"
    sleep 0.7
}

capture 01-light-default

write_app \"dark 3465D8 1\"
capture 02-dark-cobalt-tinted

write_app \"dark 26A269 0\"
capture 03-dark-emerald-untinted

write_app \"light E01B24 1\"
capture 04-light-rose-tinted

write_app \"dark F6D32D 1\"
capture 05-dark-yellow-tinted

rm -f \"\$RT/lumen-appearance\"
sleep 0.7
capture 06-restored-default

# Real pointer entry, a held press, cancellation outside, and field focus.
xdotool mousemove --window \"\$win\" 400 137 sleep .2
capture 07-hover
xdotool mousedown 1 sleep .2
capture 08-pressed
xdotool mousemove --window \"\$win\" 530 137 sleep .1 mouseup 1 sleep .6
capture 09-disabled
xdotool mousemove --window \"\$win\" 705 137 sleep .1 click 1 sleep .2
capture 10-focus

montage \
    \"\$OUT/shots/01-light-default.png\" \
    \"\$OUT/shots/02-dark-cobalt-tinted.png\" \
    \"\$OUT/shots/03-dark-emerald-untinted.png\" \
    \"\$OUT/shots/04-light-rose-tinted.png\" \
    \"\$OUT/shots/05-dark-yellow-tinted.png\" \
    \"\$OUT/shots/06-restored-default.png\" \
    -font /usr/share/fonts/truetype/dejavu/DejaVuSans.ttf \
    -geometry 650x400+6+6 -tile 2x3 \"\$OUT/shots/montage.png\"

# Verify screenshots actually changed between light and dark, and restored matches default
python3 - << \"PY\"
import subprocess
def mean_luma(path):
    out = subprocess.check_output([\"convert\", path, \"-colorspace\", \"Gray\", \"-format\", \"%[fx:mean]\", \"info:\"], text=True).strip()
    return float(out)
l_def = mean_luma(\"$OUT/shots/01-light-default.png\")
l_dk1 = mean_luma(\"$OUT/shots/02-dark-cobalt-tinted.png\")
l_dk2 = mean_luma(\"$OUT/shots/03-dark-emerald-untinted.png\")
l_lt2 = mean_luma(\"$OUT/shots/04-light-rose-tinted.png\")
l_dk3 = mean_luma(\"$OUT/shots/05-dark-yellow-tinted.png\")
l_rst = mean_luma(\"$OUT/shots/06-restored-default.png\")
print(f\"    Mean luminance: default={l_def:.3f} dark-cobalt={l_dk1:.3f} dark-emerald={l_dk2:.3f} light-rose={l_lt2:.3f} dark-yellow={l_dk3:.3f} restored={l_rst:.3f}\")
assert l_def > 0.70, f\"Expected bright default light, got {l_def}\"
assert l_dk1 < 0.35, f\"Expected dark cobalt, got {l_dk1}\"
assert l_dk2 < 0.35, f\"Expected dark emerald, got {l_dk2}\"
assert l_lt2 > 0.65, f\"Expected bright light rose, got {l_lt2}\"
assert l_dk3 < 0.35, f\"Expected dark yellow, got {l_dk3}\"
assert abs(l_def - l_rst) < 0.03, f\"Expected restored ({l_rst}) to match default ({l_def})\"
print(\"    Luminance assertions PASSED!\")
# Sample interiors away from titles, corners, the caret and focus strokes.
# The disabled button must not react, even with the pointer directly over it.
def pixel(name, x, y):
    return tuple(subprocess.check_output([\"convert\", f\"$OUT/shots/{name}.png\",
        \"-crop\", f\"1x1+{x}+{y}\", \"-depth\", \"8\", \"rgb:-\"]))

normal = \"06-restored-default\"
idle = pixel(normal, 385, 147)
hover = pixel(\"07-hover\", 385, 147)
pressed = pixel(\"08-pressed\", 385, 147)
assert all(a > b > c for a, b, c in zip(idle, hover, pressed)), (idle, hover, pressed)
assert pixel(\"09-disabled\", 385, 147) == idle, \"press dragged outside left a stale wash\"
assert pixel(\"09-disabled\", 499, 146) == pixel(normal, 499, 146), \"disabled hover\"
focus = pixel(\"10-focus\", 706, 122)
assert focus[2] - focus[0] > 100 and focus == pixel(\"10-focus\", 706, 123), \"field focus ring\"
assert focus != pixel(normal, 706, 122), \"field never gained focus\"
print(\"    Hover, press, drag cancellation, disabled and focus checks passed\")

PY
"

echo "[5/5] Checking isolated Gallery build & smoke test with new Lumen.theme..."
mkdir -p "$OUT/Gallery.app/Resources"
cp /work/files/FieldNotes.rtf "$OUT/Gallery.app/Resources/"
echo "{ NSExecutable = Gallery; NSPrincipalClass = NSApplication; }" > "$OUT/Gallery.app/Resources/Info-gnustep.plist"
gcc $FLAGS -o "$OUT/Gallery.app/Gallery" /work/gallery/main.m $LIBS
gcc $FLAGS -o "$OUT/probe" /work/gallery/probe.m $LIBS
xvfb-run -a -s "-screen 0 1280x900x24" "$OUT/probe" -GSTheme "$OUT/Lumen.theme" > "$OUT/probe.log" 2>&1
cat "$OUT/probe.log"
echo "==> ALL ISOLATED CHECKS SUCCEEDED!"
'
