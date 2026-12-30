#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Comprehensive isolated test suite for Lumen Preview.
# Runs strictly inside the disposable Podman image (localhost/lumen-preview-test).
set -euo pipefail

OUT="${LUMEN_PREVIEW_OUT:-/work/build/preview}"
mkdir -p "$OUT"
rm -f "$OUT"/*.log "$OUT"/native-*.png "$OUT"/expressive-*.png "$OUT"/saved-*.pdf "$OUT"/img-export.* "$OUT"/pdf-page0.png "$OUT"/passed "$OUT"/wayland-passed "$OUT"/ready

echo "=== [1/4] Generating realistic multi-page PDF and PNG fixtures ==="
FIX="$HOME/preview-fixtures"
rm -rf "$FIX"
mkdir -p "$FIX"

python3 - "$FIX/LumenFieldManual.pdf" "$FIX/CoastalStudio.png" <<'PY'
import sys, math, cairo

pdf_path, png_path = sys.argv[1], sys.argv[2]

# --- Multi-page vector PDF with real text, tables, diagrams, and metadata ---
surf = cairo.PDFSurface(pdf_path, 612, 792)
surf.set_metadata(cairo.PDF_METADATA_TITLE, "LumenStep Field Manual")
surf.set_metadata(cairo.PDF_METADATA_AUTHOR, "LumenStep Engineering")
surf.set_metadata(cairo.PDF_METADATA_SUBJECT, "Wayland Desktop & Document Preview Architecture")
surf.set_metadata(cairo.PDF_METADATA_CREATOR, "Lumen Preview Test Suite")
cr = cairo.Context(surf)
for i, title in enumerate(["Overview", "Navigation", "Calibration"],1):
    surf.add_outline(cairo.PDF_OUTLINE_ROOT,title,f"page={i}",cairo.PDF_OUTLINE_FLAG_OPEN)

def draw_header(page_num, section):
    cr.set_source_rgb(0.145, 0.388, 0.922)
    cr.rectangle(0, 0, 612, 54)
    cr.fill()
    cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    cr.set_font_size(14)
    cr.set_source_rgb(1, 1, 1)
    cr.move_to(48, 33)
    cr.show_text("LumenStep Field Manual  —  " + section)
    cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
    cr.set_font_size(10)
    cr.move_to(520, 33)
    cr.show_text(f"Page {page_num} of 3")

# Page 1: Overview + Architecture Diagram
draw_header(1, "Overview")
cr.set_source_rgb(0.118, 0.161, 0.231)
cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
cr.set_font_size(24)
cr.move_to(48, 108)
cr.show_text("LumenStep Native Document Preview")
cr.tag_begin(cairo.TAG_LINK, "page=3 rect=[48 120 150 24]")
cr.tag_end(cairo.TAG_LINK)

cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
cr.set_font_size(12)
cr.set_source_rgb(0.28, 0.34, 0.43)
lines = [
    "Lumen Preview unifies GNUstep image viewing, Poppler PDF rendering, and",
    "PRICE-inspired non-destructive image adjustments into one native Wayland",
    "Objective-C AppKit application powered by LumenKit and Cairo.",
    "",
    "Key Capabilities Verified in This Manual:",
    "  • Real Poppler GLib PDF rendering with continuous scroll & thumbnails",
    "  • Interactive crop, 90-degree rotation, and multi-tool markup annotations",
    "  • Live full-text search across pages with coordinate-accurate highlights",
    "  • Safe atomic Save As / Export to PDF, PNG, JPEG, and TIFF"
]
y = 142
for ln in lines:
    cr.move_to(48, y)
    cr.show_text(ln)
    y += 20

# Vector architecture boxes
boxes = [
    (48, 355, 154, 72, (0.91, 0.94, 1.0), (0.145, 0.388, 0.922), "Poppler GLib", "PDF Render & Search"),
    (228, 355, 154, 72, (0.92, 0.99, 0.96), (0.02, 0.47, 0.34), "Cairo 1.18", "Vector Compositor"),
    (408, 355, 156, 72, (1.0, 0.97, 0.92), (0.85, 0.47, 0.02), "LumenKit UI", "Native Wayland")
]
for bx, by, bw, bh, bg, fg, title, sub in boxes:
    cr.set_source_rgb(*bg)
    cr.rectangle(bx, by, bw, bh)
    cr.fill()
    cr.set_source_rgb(*fg)
    cr.set_line_width(1.6)
    cr.rectangle(bx, by, bw, bh)
    cr.stroke()
    cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    cr.set_font_size(13)
    cr.move_to(bx + 14, by + 30)
    cr.show_text(title)
    cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
    cr.set_font_size(10.5)
    cr.set_source_rgb(0.25, 0.31, 0.40)
    cr.move_to(bx + 14, by + 50)
    cr.show_text(sub)

# Sample data chart on page 1
cr.set_source_rgb(0.96, 0.97, 0.99)
cr.rectangle(48, 465, 516, 230)
cr.fill()
cr.set_source_rgb(0.84, 0.88, 0.93)
cr.set_line_width(1.0)
cr.rectangle(48, 465, 516, 230)
cr.stroke()
cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
cr.set_font_size(13)
cr.set_source_rgb(0.12, 0.16, 0.23)
cr.move_to(68, 495)
cr.show_text("Render Pipeline Frame Budget (ms)")

bars = [("Thumb", 18, (0.23, 0.51, 0.96)), ("100%", 42, (0.15, 0.39, 0.92)),
        ("200%", 76, (0.05, 0.65, 0.91)), ("Adjust", 31, (0.09, 0.64, 0.29)), ("Export", 58, (0.49, 0.23, 0.93))]
for idx, (lbl, val, col) in enumerate(bars):
    bx = 86 + idx * 92
    bh = val * 1.6
    by = 655 - bh
    cr.set_source_rgb(*col)
    cr.rectangle(bx, by, 48, bh)
    cr.fill()
    cr.set_source_rgb(0.25, 0.31, 0.40)
    cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
    cr.set_font_size(10.5)
    cr.move_to(bx + 6, 675)
    cr.show_text(lbl)

cr.show_page()

# Page 2: Typography & Table
draw_header(2, "Specifications")
cr.set_source_rgb(0.12, 0.16, 0.23)
cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
cr.set_font_size(20)
cr.move_to(48, 108)
cr.show_text("Supported Formats & Atomic Export")
cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
cr.set_font_size(12)
cr.move_to(48, 138)
cr.show_text("Every export in LumenStep writes to a sibling temporary file, fsyncs, and renames atomically.")

rows = [
    ("PDF", "Read / Annotate / Crop / Export", "Poppler GLib + Cairo PDF"),
    ("PNG", "Read / Adjust / Crop / Export", "AppKit + Cairo PNG"),
    ("JPEG", "Read / Adjust / Crop / Export", "NSBitmapImageRep (Quality)"),
    ("TIFF", "Read / Adjust / Crop / Export", "Lossless NSBitmapImageRep")
]
ty = 180
for r_idx, (fmt, caps, eng) in enumerate(rows):
    cr.set_source_rgb(0.95, 0.97, 1.0) if r_idx % 2 == 0 else cr.set_source_rgb(1, 1, 1)
    cr.rectangle(48, ty, 516, 36)
    cr.fill()
    cr.set_source_rgb(0.84, 0.88, 0.93)
    cr.rectangle(48, ty, 516, 36)
    cr.stroke()
    cr.set_source_rgb(0.12, 0.16, 0.23)
    cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    cr.move_to(62, ty + 23)
    cr.show_text(fmt)
    cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
    cr.move_to(140, ty + 23)
    cr.show_text(caps)
    cr.move_to(380, ty + 23)
    cr.show_text(eng)
    ty += 36
cr.show_page()

# Page 3: Geometric Verification Target
draw_header(3, "Calibration")
cr.set_source_rgb(0.12, 0.16, 0.23)
cr.select_font_face("Inter", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
cr.set_font_size(20)
cr.move_to(48, 108)
cr.show_text("Page 3 — Geometric Calibration Target")
cr.set_source_rgb(0.15, 0.39, 0.92)
cr.set_line_width(2.0)
for rad in (40, 80, 120, 160):
    cr.arc(306, 400, rad, 0, 2 * math.pi)
    cr.stroke()
cr.show_page()
surf.finish()

# --- Rich colorful PNG photo-like studio fixture (640x420) ---
img = cairo.ImageSurface(cairo.FORMAT_ARGB32, 640, 420)
icr = cairo.Context(img)
sky = cairo.LinearGradient(0, 0, 0, 280)
sky.add_color_stop_rgb(0.0, 0.11, 0.30, 0.65)
sky.add_color_stop_rgb(0.65, 0.33, 0.62, 0.90)
sky.add_color_stop_rgb(1.0, 0.98, 0.78, 0.56)
icr.set_source(sky)
icr.rectangle(0, 0, 640, 280)
icr.fill()

# Warm sun
icr.set_source_rgb(1.0, 0.92, 0.62)
icr.arc(470, 130, 44, 0, 2 * math.pi)
icr.fill()

# Layered coastal mountains
icr.set_source_rgb(0.16, 0.26, 0.44)
icr.move_to(0, 280); icr.line_to(110, 170); icr.line_to(240, 235); icr.line_to(380, 148)
icr.line_to(520, 228); icr.line_to(640, 175); icr.line_to(640, 280); icr.close_path(); icr.fill()

icr.set_source_rgb(0.11, 0.38, 0.34)
icr.move_to(0, 295); icr.line_to(150, 215); icr.line_to(310, 270); icr.line_to(480, 200)
icr.line_to(640, 265); icr.line_to(640, 295); icr.close_path(); icr.fill()

# Water reflection
sea = cairo.LinearGradient(0, 280, 0, 420)
sea.add_color_stop_rgb(0.0, 0.14, 0.36, 0.56)
sea.add_color_stop_rgb(1.0, 0.07, 0.18, 0.32)
icr.set_source(sea)
icr.rectangle(0, 280, 640, 140)
icr.fill()

# Color calibration swatches along bottom-left
palette = [(0.94, 0.27, 0.27), (0.96, 0.62, 0.04), (0.09, 0.64, 0.29), (0.15, 0.39, 0.92), (0.49, 0.23, 0.93)]
for i, col in enumerate(palette):
    icr.set_source_rgb(*col)
    icr.rectangle(24 + i * 38, 368, 30, 28)
    icr.fill()
    icr.set_source_rgb(1, 1, 1)
    icr.set_line_width(1.5)
    icr.rectangle(24 + i * 38, 368, 30, 28)
    icr.stroke()

img.write_to_png(png_path)
large = cairo.ImageSurface(cairo.FORMAT_RGB24,6000,4000)
ctx = cairo.Context(large)
ctx.scale(6000/640,4000/420)
ctx.set_source_surface(img,0,0)
ctx.paint()
large.write_to_png(png_path.replace("CoastalStudio","Large"))
PY

# The scanned, blank and password-locked PDFs come from the recognizer's own tests.
if [[ -f /work/desktop/test_preview_ocr.py ]]; then
    export LUMEN_PREVIEW_OCR_HELPER=/work/desktop/preview_ocr.py
    python3 -B /work/desktop/test_preview_ocr.py --fixtures "$FIX/scans"
else
    export LUMEN_PREVIEW_OCR_HELPER=/desktop/preview_ocr.py
    python3 -B /desktop/test_preview_ocr.py --fixtures "$FIX/scans"
fi

echo "=== [2/4] Building Lumen Preview + Unit Tests (max 2 compile jobs) ==="
LUMEN_JOBS=2 LUMEN_PREVIEW_BUILD_TESTS=1 bash /work/preview/build.sh

echo "=== [3/4] Running Engine Unit/Integration Tests + Export Verification ==="
/work/build/preview/lp-tests "$FIX/LumenFieldManual.pdf" "$FIX/CoastalStudio.png" "$OUT" "$FIX/scans"

# Independently verify exported files with poppler-utils (or libpoppler-glib via ctypes) and ImageMagick identify
if command -v pdfinfo >/dev/null && command -v pdftotext >/dev/null; then
    pdfinfo "$OUT/saved-native.pdf" | grep -q 'Pages:.*3'
    pdftotext "$OUT/saved-native.pdf" - | grep -q 'LumenStep Native Document Preview'
    pdfinfo "$OUT/saved-cropped-rotated.pdf" | grep -q 'Pages:.*3'
    pdftotext "$OUT/saved-cropped-rotated.pdf" - | grep -q 'LumenStep'
    pdfinfo "$OUT/img-export.pdf" | grep -q 'Pages:.*1'
else
    python3 - "$OUT" <<'VERIFYPDF'
import ctypes, pathlib, sys
out = pathlib.Path(sys.argv[1])
lib = ctypes.CDLL("libpoppler-glib.so.8")
lib.poppler_document_new_from_file.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p]
lib.poppler_document_new_from_file.restype = ctypes.c_void_p
lib.poppler_document_get_n_pages.argtypes = [ctypes.c_void_p]
lib.poppler_document_get_n_pages.restype = ctypes.c_int
lib.poppler_document_get_page.argtypes = [ctypes.c_void_p, ctypes.c_int]
lib.poppler_document_get_page.restype = ctypes.c_void_p
lib.poppler_page_get_text.argtypes = [ctypes.c_void_p]
lib.poppler_page_get_text.restype = ctypes.c_char_p

def check_pdf(name, expected_pages, needle=None):
    uri = (out / name).resolve().as_uri().encode("utf-8")
    doc = lib.poppler_document_new_from_file(uri, None, None)
    assert doc, f"Failed to open {name}"
    pages = lib.poppler_document_get_n_pages(doc)
    assert pages == expected_pages, f"{name}: expected {expected_pages} pages, got {pages}"
    if needle:
        page = lib.poppler_document_get_page(doc, 0)
        txt = (lib.poppler_page_get_text(page) or b"").decode("utf-8", "replace")
        assert needle in txt, f"{name}: missing {needle!r} in page 0 text"

check_pdf("saved-native.pdf", 3, "LumenStep Native Document Preview")
check_pdf("saved-cropped-rotated.pdf", 3, "LumenStep")
check_pdf("img-export.pdf", 1)
VERIFYPDF
fi
identify "$OUT/img-export.png" | grep -q 'PNG 320x480'
identify "$OUT/img-export.jpg" | grep -q 'JPEG 320x480'
identify "$OUT/img-export.tiff" | grep -q 'TIFF 320x480'
identify "$OUT/pdf-page0.png" | grep -q 'PNG 800x600'
echo "Verified exported PDF/PNG/JPEG/TIFF via Poppler and identify."

echo "=== [4/4] Running Native Wayland GUI Verification & Screenshots ==="
# Run headless native Wayland labwc session with ZERO XWayland (DISPLAY unset)
export HOME="${HOME:-/home/lumen}"
export XDG_RUNTIME_DIR="/tmp/xdg-preview-$$"
mkdir -p "$XDG_RUNTIME_DIR" "$HOME/GNUstep/Library" "$HOME/.config/gtk-3.0"
chmod 700 "$XDG_RUNTIME_DIR"
printf "[Settings]\ngtk-shell-shows-menubar=1\n" > "$HOME/.config/gtk-3.0/settings.ini"

if [[ -f /desktop/decorations.py ]]; then
    python3 /desktop/decorations.py
fi

export LUMEN_DESKTOP=1
export LUMEN_NATIVE=1
export LUMEN_SESSION=1
export XDG_STATE_HOME="$XDG_RUNTIME_DIR/state"
export WLR_BACKENDS=headless
export WLR_HEADLESS_OUTPUTS=1
export WLR_LIBINPUT_NO_DEVICES=1
export WLR_RENDERER=pixman
export LD_LIBRARY_PATH="/opt/lumen:${LD_LIBRARY_PATH:-}"
unset DISPLAY || true

# Prepare an isolated labwc config copy adding LumenPreview's unified-header rule
# (mirrors LumenStore in desktop/config/rc.xml without editing shared files)
LABWC_CFG="/tmp/preview-labwc-config-$$"
rm -rf "$LABWC_CFG"
cp -r /desktop/config "$LABWC_CFG"
python3 - "$LABWC_CFG/rc.xml" <<'PATCHRC'
import sys
p = sys.argv[1]
txt = open(p).read()
rule = '''    <windowRule identifier="LumenPreview" title="Lumen Preview">
      <action name="SetDecorations" decorations="border"/>
    </windowRule>\n'''
txt = txt.replace("<keyboard>", '<keyboard><keybind key="F10"><action name="ResizeTo" width="320" height="560"/><action name="MoveTo" x="100" y="100"/></keybind>',1)
if 'identifier="LumenPreview"' not in txt:
    txt = txt.replace('  <windowRules>\n', '  <windowRules>\n' + rule, 1)
open(p, 'w').write(txt)
PATCHRC

cat > /tmp/preview-wayland-inner.sh <<'INNER'
#!/bin/bash
set -euo pipefail
OUT="$1"
trap '/opt/lumen/labwc-native --exit' EXIT
export LUMEN_PREVIEW_APP=/work/build/preview/LumenPreview.app/LumenPreview
FIX="$2"
export LUMEN_DESKTOP=1
export LUMEN_NATIVE=1
export GDK_BACKEND=wayland
export PATH="/opt/lumen:$PATH"
unset DISPLAY || true

# Start Wayland pasteboard & set headless output to 1600x1000
/opt/lumen/gpbs --no-fork >"$OUT/pasteboard.log" 2>&1 &
GPBS_PID=$!
sleep 0.3

wlr-randr >"$OUT/output.log"
output=$(awk 'NR==1 {print $1}' "$OUT/output.log")
wlr-randr --output "$output" --custom-mode 1600x1000 || true

if [[ -n ${LUMEN_PREVIEW_SELECTION_ONLY:-} ]]; then
    "$OUT/lp-workflows" -GSBackend libgnustep-wayland -GSTheme /work/build/Lumen.theme 2>&1 | tee "$OUT/workflows-selection.log"
    echo "OK" > "$OUT/wayland-passed"
    exit 0
fi

# Start persistent virtual pointer BEFORE launching apps (matches desktop/test)
if [[ -f /desktop/pointer.py ]]; then
    exec 3> >(python3 /desktop/pointer.py)
fi
# tail --pid would do, but the one of Ubuntu 26.04 may not watch /dev/null here.
ended() {
    for _ in {1..100}; do kill -0 "$1" 2>/dev/null || return 0; sleep .1; done
    echo "FAIL: Preview is still running" >&2
    return 1
}
point() {
    echo "$(($1+1)) $2" >&3; sleep 0.04
    echo "$1 $2" >&3; sleep 0.12
}
click() {
    point "$1" "$2"
    echo down >&3; sleep 0.06; echo up >&3
    sleep 0.35
}
drag() {
    point "$1" "$2"
    echo down >&3; sleep 0.08
    point "$3" "$4"
    echo up >&3; sleep 0.35
}

# Start Lumen desktop shell (provides global top bar DBusMenu receiver & wallpaper)
SHELL_PID=""
if [[ -f /desktop/shell.py ]]; then
    python3 -u /desktop/shell.py >"$OUT/shell.log" 2>&1 &
    SHELL_PID=$!
    sleep 1.4
    kill -0 "$SHELL_PID" || { head -c 1500 "$OUT/shell.log" >&2; exit 1; }
    # The shell opens Editor at startup. Let it take focus before Preview does.
    for _ in {1..40}; do
        if wlrctl toplevel list state:active | grep -q '^LumenEditor'; then break; fi
        sleep .1
    done
    sleep .5
fi

# Helper to verify native Wayland, Lumen.theme, and DBusMenu publication
verify_wayland_app() {
    local log="$1"
    for _ in {1..60}; do
        if grep -q 'Preview ready:' "$log" && wlrctl toplevel list state:active | grep -q '^LumenPreview:'; then
            break
        fi
        sleep 0.15
    done
    sleep 0.6
    wlrctl toplevel list state:active | grep -q '^LumenPreview:'
    local pid
    pid=$(pgrep -x LumenPreview | head -1)
    test -n "$pid"
    test "$(readlink "/proc/$pid/exe")" = "$LUMEN_PREVIEW_APP"
    grep -q 'libgnustep-wayland' "/proc/$pid/maps"
    grep -q 'Lumen.theme/Lumen' "/proc/$pid/maps"
    if [[ -n "$SHELL_PID" ]]; then
        for _ in {1..40}; do
            if grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active" 2>/dev/null; then break; fi
            sleep 0.15
        done
        grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"
    fi
    echo "Verified PID $pid: libgnustep-wayland + Lumen.theme + DBusMenu active"
}

if command -v orca >/dev/null; then
    Xvfb :72 -screen 0 800x600x24 -nolisten tcp >"$OUT/xvfb.log" 2>&1 &
    sleep .3
    DISPLAY=:72 orca --debug-file=/tmp/orca-debug --disable=speech,braille --no-setup >"$OUT/orca.log" 2>&1 &
    reader=$!
fi

# Test A: Multi-page PDF with unified header, Markup toolbar, Inspector, Search highlights
bash /work/preview/start -GSBackend libgnustep-wayland \
    "$FIX/LumenFieldManual.pdf" -Inspector YES -Markup YES -Search LumenStep \
    >"$OUT/wayland-pdf.log" 2>&1 &
APP_PID=$!
verify_wayland_app "$OUT/wayland-pdf.log"
point 1590 990
sleep 0.4
grim "$OUT/native-pdf-markup-inspector.png"

wtype -M ctrl -k f -m ctrl
sleep .2
wtype -M ctrl -k a -m ctrl -s 100 LumenStep -k Return
sleep .2
wtype -M ctrl -k g -m ctrl
sleep .2
wtype -k Escape
sleep .2
click 319 253
wtype -k Down
sleep .35
grim "$OUT/native-outline.png"
wtype -k Return -M ctrl -k c -m ctrl
sleep .4
timeout 4 wl-paste -n </dev/null >"$OUT/page.txt"
grep -q 'Page 2 of 3' "$OUT/page.txt"
wtype -k Home
click 220 253
sleep .25

# Interactive Wayland test: click "Rect" tool in Markup bar, draw rectangle on PDF,
# then advance to Page 2 and rotate 90 degrees
click 407 206
drag 610 380 830 460
sleep 0.3
wtype -k Next
sleep 0.5
wtype -M ctrl -k r -m ctrl
sleep 0.5
point 1590 990
grim "$OUT/native-pdf-page2-rotated.png"
echo 'dark 3467cc 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
sleep .8
grim "$OUT/native-dark.png"
wtype -M ctrl -k 0 -m ctrl
point 755 443
wtype -M ctrl -s 600 -m ctrl &
wheel=$!
sleep .2
echo wheel-up >&3
wait "$wheel"
sleep .3
grim "$OUT/native-zoom.png"
echo 'light 2563eb 0' > "$XDG_RUNTIME_DIR/lumen-appearance"

# Close cleanly via Wayland toplevel close
wtype -M ctrl -k z -k z -k z -m ctrl
sleep .3
wlrctl toplevel close app_id:LumenPreview
wait "$APP_PID"
sleep 0.4

# Test B: Image mode with Inspector, PRICE Adjustments, and Interactive Crop
LUMEN_PREVIEW_APP=/work/build/preview/LumenPreview.app/LumenPreview \
    bash /work/preview/start -GSBackend libgnustep-wayland \
    "$FIX/CoastalStudio.png" -Inspector YES \
    >"$OUT/wayland-image.log" 2>&1 &
APP_PID=$!
verify_wayland_app "$OUT/wayland-image.log"
point 1590 990
sleep 0.4
grim "$OUT/native-image-inspector.png"

click 1350 204
click 1230 422
point 1590 990
sleep 0.4
grim "$OUT/native-image-adjust.png"

# Reset Grayscale and test interactive Crop overlay!
click 1230 422
sleep 0.2
# Click Crop button in header (or Ctrl+K) -> drag crop marquee on image canvas
wtype -M ctrl -k k -m ctrl
sleep 0.4
drag 460 280 960 610
point 1590 990
sleep 0.4
grim "$OUT/native-image-crop.png"
wtype -k Return
sleep .4
grim "$OUT/native-applied.png"
# Copy the rendered crop without marking the document saved.
sha256sum "$FIX/CoastalStudio.png" >/tmp/original.sha
wtype -M ctrl -k c -m ctrl
for _ in {1..30}; do
    if wl-paste --list-types </dev/null | grep -qx image/png; then break; fi
    sleep .1
done
wl-paste -n -t image/png </dev/null >"$OUT/edited-copy.png"
test "$(identify -format '%w' "$OUT/edited-copy.png")" -lt "$(identify -format '%w' "$FIX/CoastalStudio.png")"
sha256sum -c /tmp/original.sha
sleep .2
wtype -M ctrl -k w -m ctrl
sleep .55
grim "$OUT/native-review.png"
wtype -k Escape
sleep .4
kill -0 "$APP_PID"
wtype -k F10
sleep .6
wtype -M ctrl -k i -m ctrl
sleep .4
grim -g '100,100 320x560' "$OUT/native-compact.png"
wtype -M ctrl -k e -m ctrl
sleep .5
grim "$OUT/native-export.png"
wtype -k Escape
sleep .4

# Close the dirty image window directly (no undo!) -> must close immediately with zero prompt
# and restore the cropped image when Preview is reopened without file arguments.
wlrctl toplevel close app_id:LumenPreview
ended "$APP_PID"
wait "$APP_PID"
sleep 0.4

printf 'stale' | wl-copy -t text/plain
bash /work/preview/start -GSBackend libgnustep-wayland \
    >"$OUT/wayland-session-restore.log" 2>&1 &
APP_PID=$!
verify_wayland_app "$OUT/wayland-session-restore.log"
grep -q 'Preview ready: CoastalStudio.png' "$OUT/wayland-session-restore.log"
wtype -M ctrl -k c -m ctrl
for _ in {1..30}; do
    if wl-paste --list-types </dev/null | grep -qx image/png; then break; fi
    sleep .1
done
wl-paste -n -t image/png </dev/null >"$OUT/restored-copy.png"
test "$(identify -format '%w' "$OUT/restored-copy.png")" -lt "$(identify -format '%w' "$FIX/CoastalStudio.png")"
wlrctl toplevel close app_id:LumenPreview
ended "$APP_PID"
wait "$APP_PID"
rm -rf "$XDG_STATE_HOME/lumenstep/preview"

# Reopen a draft after a forced exit, then check scale and document tabs.
bash /work/preview/start -GSBackend libgnustep-wayland "$FIX/CoastalStudio.png" >"$OUT/recovery.log" 2>&1 &
APP_PID=$!
verify_wayland_app "$OUT/recovery.log"
wtype -M ctrl -k r -m ctrl
sleep .9
kill -KILL "$APP_PID"
wait "$APP_PID" || true
sleep .4
bash /work/preview/start -GSBackend libgnustep-wayland "$FIX/LumenFieldManual.pdf" "$FIX/CoastalStudio.png" >"$OUT/reopened.log" 2>&1 &
APP_PID=$!
verify_wayland_app "$OUT/reopened.log"
grim "$OUT/native-recovered.png"
wtype -M ctrl -k Tab -m ctrl
sleep .4
wtype -M ctrl -k c -m ctrl
sleep .4
timeout 4 wl-paste -n </dev/null > "$OUT/tab.txt"
grep -q 'Page 1 of 3' "$OUT/tab.txt"
wlr-randr --output "$output" --scale 1.25
sleep .7
grim "$OUT/native-scaled.png"
for scale in 1.5 2 1; do
    wlr-randr --output "$output" --scale "$scale"
    sleep .6
    grim "$OUT/native-scale-$scale.png"
done
kill -KILL "$APP_PID"
wait "$APP_PID" || true
sleep 0.4

# Test C: Expressive Multi-Tab PDF + Markup Bar + Thumbnails/Outline Sidebar (Light & Dark captures)
echo 'light 4263eb 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
XDG_STATE_HOME="$XDG_RUNTIME_DIR/state-clean" \
    bash /work/preview/start -GSBackend libgnustep-wayland \
    "$FIX/LumenFieldManual.pdf" "$FIX/CoastalStudio.png" -Markup YES \
    >"$OUT/wayland-expressive.log" 2>&1 &
APP_PID=$!
verify_wayland_app "$OUT/wayland-expressive.log"
# Activate tab 1 (LumenFieldManual.pdf) so multi-tab header, Markup bar, and Thumbnails sidebar are all visible
wtype -M ctrl -k Tab -m ctrl
sleep 0.5
# Select Highlight tool in Markup bar to showcase expressive selection pill
click 310 206
point 1590 990
sleep 0.45
grim "$OUT/expressive-light-multitab-markup.png"

# Switch sidebar to Outline via LMSegments and switch live to Dark mode
click 319 253
sleep 0.35
echo 'dark 4263eb 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
point 1590 990
sleep 0.75
grim "$OUT/expressive-dark-multitab-outline.png"
echo 'light 4263eb 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
# Rotate the active PDF tab so it is dirty, then close the window directly without a prompt
wtype -M ctrl -k r -m ctrl
sleep 0.35
wlrctl toplevel close app_id:LumenPreview
ended "$APP_PID"
wait "$APP_PID"
sleep 0.4

# Reopen without file arguments in the same state dir: restores both tabs and dirty PDF edits
XDG_STATE_HOME="$XDG_RUNTIME_DIR/state-clean" \
    bash /work/preview/start -GSBackend libgnustep-wayland \
    >"$OUT/wayland-pdf-restore.log" 2>&1 &
APP_PID=$!
verify_wayland_app "$OUT/wayland-pdf-restore.log"
grep -q 'Opened document: LumenFieldManual.pdf' "$OUT/wayland-pdf-restore.log"
grep -q 'Opened document: CoastalStudio.png' "$OUT/wayland-pdf-restore.log"
grep -q 'Preview ready: LumenFieldManual.pdf' "$OUT/wayland-pdf-restore.log"
# Restored PDF tab is still dirty, so explicit Ctrl+W opens the review sheet instead of closing
wtype -M ctrl -k w -m ctrl
sleep 0.45
kill -0 "$APP_PID"
wtype -k Escape
sleep 0.35
# Switch to the second restored tab (CoastalStudio.png), then close window silently
wtype -M ctrl -k Tab -m ctrl
sleep 0.4
wlrctl toplevel close app_id:LumenPreview
ended "$APP_PID"
wait "$APP_PID"

# Test D: Scanned pages, from the notice to recognized text, in light, dark and compact windows
sha256sum "$FIX/scans/Scanned.pdf" >/tmp/scan.sha
XDG_STATE_HOME="$XDG_RUNTIME_DIR/state-scan" \
    bash /work/preview/start -GSBackend libgnustep-wayland "$FIX/scans/Scanned.pdf" >"$OUT/wayland-scan.log" 2>&1 &
APP_PID=$!
verify_wayland_app "$OUT/wayland-scan.log"
point 1590 990
sleep 0.5
grim "$OUT/native-scan-notice.png"
wtype -k Down -k Down -k Down
sleep .4
grim "$OUT/native-scan-scrolled.png"
wtype -k Home
sleep .4
wtype -M ctrl -M shift -k t -m shift -m ctrl
sleep .45
grim "$OUT/native-scan-working.png"
wait_for_text() {
    for _ in {1..60}; do
        wtype -M ctrl -k c -m ctrl
        sleep .15
        if timeout 4 wl-paste -n </dev/null 2>/dev/null | grep -q "$1"; then return 0; fi
    done
    return 1
}
wait_for_text 'Report 4821'
sleep .5
point 1590 990
grim "$OUT/native-scan-text.png"
echo 'dark 4263eb 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
sleep .8
grim "$OUT/native-scan-text-dark.png"
wtype -k End
sleep .6
grim "$OUT/native-scan-notice-dark.png"
echo 'light 4263eb 0' > "$XDG_RUNTIME_DIR/lumen-appearance"
wtype -k F10
sleep .8
grim -g '100,100 320x560' "$OUT/native-scan-compact-inspector.png"
wtype -k Escape
sleep .2
wtype -k Escape
sleep .6
grim -g '100,100 320x560' "$OUT/native-scan-compact-notice.png"
wtype -M ctrl -M shift -k t -m shift -m ctrl
sleep 2.5
grim -g '100,100 320x560' "$OUT/native-scan-compact-text.png"
sha256sum -c /tmp/scan.sha
wlrctl toplevel close app_id:LumenPreview
ended "$APP_PID"
wait "$APP_PID"
test -z "$(ls -d "$XDG_RUNTIME_DIR"/lumen-preview-ocr-* 2>/dev/null)"

if [[ -n ${reader:-} ]]; then
    kill -0 "$reader"
    grep -iE "Changing locus of focus|list item: " /tmp/orca-debug > "$OUT/focus.log"
    grep -q "Changing locus of focus .*to .list item: 'Navigation, Page 2'" "$OUT/focus.log"
fi
XDG_STATE_HOME="$XDG_RUNTIME_DIR/probe-motion" \
    "$OUT/lp-workflows" -GSBackend libgnustep-wayland -GSTheme /work/build/Lumen.theme >"$OUT/workflows-motion.log" 2>&1
LUMEN_REDUCED_MOTION=1 XDG_STATE_HOME="$XDG_RUNTIME_DIR/probe" \
    "$OUT/lp-workflows" -GSBackend libgnustep-wayland -GSTheme /work/build/Lumen.theme >"$OUT/workflows.log" 2>&1
LUMEN_PREVIEW_ENDLESS=1 XDG_STATE_HOME="$XDG_RUNTIME_DIR/probe-endless" \
    "$OUT/lp-workflows" -GSBackend libgnustep-wayland -GSTheme /work/build/Lumen.theme >"$OUT/workflows-endless.log" 2>&1
exec 3>&- || true
kill $SHELL_PID "$GPBS_PID" 2>/dev/null || true

# Verify zero Objective-C exceptions or unrecognized selectors
if grep -Ei 'exception|unrecognized selector|segmentation fault|aborted' "$OUT/wayland-pdf.log" "$OUT/wayland-image.log" "$OUT/wayland-session-restore.log" "$OUT/wayland-expressive.log" "$OUT/wayland-pdf-restore.log" "$OUT/wayland-scan.log" "$OUT/workflows-motion.log" "$OUT/workflows.log" "$OUT/workflows-endless.log"; then
    echo "FAIL: Runtime exception detected in Wayland logs" >&2
    exit 1
fi
echo "OK" > "$OUT/wayland-passed"
INNER
chmod +x /tmp/preview-wayland-inner.sh

dbus-run-session -- /opt/lumen/labwc-native -C "$LABWC_CFG" -S "/tmp/preview-wayland-inner.sh '$OUT' '$FIX'" 2>"$OUT/labwc.log"

rm -rf "$XDG_RUNTIME_DIR" "$LABWC_CFG" /tmp/preview-wayland-inner.sh "$FIX"

if [[ ! -s "$OUT/wayland-passed" ]]; then
    echo "FAIL: Native Wayland verification script did not reach completion!" >&2
    cat "$OUT/labwc.log" >&2 || true
    if [[ -n ${LUMEN_PREVIEW_SELECTION_ONLY:-} ]]; then
        cat "$OUT/workflows-selection.log" >&2 || true
        exit 1
    fi
    cat "$OUT/wayland-pdf.log" >&2 || true
    cat "$OUT/wayland-image.log" "$OUT/workflows.log" >&2 || true
    exit 1
fi

if [[ -n ${LUMEN_PREVIEW_SELECTION_ONLY:-} ]]; then
    echo "Verified Preview PDF selection and highlighting in the native Wayland fixture."
    exit 0
fi

echo "Verified Lumen Preview: Poppler PDF + Image engine, PRICE adjustments, annotations, crop, atomic export, native Wayland, Lumen.theme, global DBusMenu, and screenshots" > "$OUT/passed"
cat "$OUT/passed"
