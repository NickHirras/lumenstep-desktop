#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build Lumen Preview into build/preview/LumenPreview.app
# Respects max 2 parallel compile jobs (LUMEN_JOBS <= 2).
set -euo pipefail

cd "$(dirname "$0")/.."

app=build/preview/LumenPreview.app
objdir=build/preview/obj
mkdir -p "$app/Resources" "$objdir"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenPreview;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Lumen Preview";
    ApplicationDescription = "Native GNUstep LumenKit PDF and Image viewer, annotator, cropper, and adjuster";
    NSTypes = (
        {
            NSUnixExtensions = ( "pdf" );
            NSRole = Editor;
            NSHumanReadableName = "PDF Document";
        },
        {
            NSUnixExtensions = ( "png", "jpg", "jpeg", "tif", "tiff", "gif", "bmp", "ico", "webp" );
            NSRole = Editor;
            NSHumanReadableName = "Image Document";
        }
    );
}
PLIST

objc_flags="$(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Wno-deprecated-declarations -Ipreview"
pkg_cflags="$(pkg-config --cflags poppler-glib cairo)"
gui_libs="$(gnustep-config --gui-libs)"
pkg_libs="$(pkg-config --libs poppler-glib cairo) -lm"

# Compile translation units with at most 2 parallel jobs
jobs="${LUMEN_JOBS:-2}"
if [[ "$jobs" -gt 2 ]]; then
    jobs=2
fi

sources=(preview/LPModels.m preview/LPViews.m preview/main.m)
objs=()
pids=()
for src in "${sources[@]}"; do
    base="$(basename "$src" .m)"
    obj="$objdir/${base}.o"
    objs+=("$obj")
    gcc $objc_flags $pkg_cflags -c "$src" -o "$obj" &
    pids+=($!)
    if [[ "${#pids[@]}" -ge "$jobs" ]]; then
        wait "${pids[0]}"
        pids=("${pids[@]:1}")
    fi
done
for pid in "${pids[@]}"; do
    wait "$pid"
done

gcc $objc_flags -o "$app/LumenPreview" "${objs[@]}" $gui_libs $pkg_libs
rm -f "$app/LumenPreview.d" "$objdir"/*.d
chmod 755 "$app/LumenPreview"

if [[ "${LUMEN_PREVIEW_BUILD_TESTS:-0}" == "1" ]]; then
    gcc $objc_flags $pkg_cflags -c preview/LPTests.m -o "$objdir/LPTests.o"
    gcc $objc_flags -o build/preview/lp-tests "$objdir/LPModels.o" "$objdir/LPViews.o" "$objdir/LPTests.o" $gui_libs $pkg_libs
    rm -f build/preview/lp-tests.d "$objdir/LPTests.d"
    chmod 755 build/preview/lp-tests
    gcc $objc_flags $pkg_cflags -o build/preview/lp-workflows preview/LPWorkflowTests.m \
        "$objdir/LPModels.o" "$objdir/LPViews.o" $gui_libs $pkg_libs
    rm -f build/preview/lp-workflows.d
    echo "Built build/preview/lp-tests and lp-workflows"
fi

echo "Built $app/LumenPreview"
