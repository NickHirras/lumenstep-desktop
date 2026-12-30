#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

app=build/tv/LumenWatch.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenWatch;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Watch";
    ApplicationDescription = "Play your videos, watch live TV and record programs";
    NSTypes = (
        {
            NSUnixExtensions = ( "m3u", "m3u8" );
            NSRole = Viewer;
            NSHumanReadableName = "TV Channel List";
        },
        {
            NSUnixExtensions = ( "mp4", "mkv", "webm", "mov", "qt", "m4v", "avi", "ogv",
                                 "mpeg", "mpg", "mpe", "ts", "m2ts", "mts", "wmv", "flv", "3gp", "3g2" );
            NSRole = Viewer;
            NSHumanReadableName = "Video";
        }
    );
}
PLIST

flags="-D_GNU_SOURCE $(gnustep-config --objc-flags) -std=gnu11 -Wall -Itv $(pkg-config --cflags gstreamer-1.0 gstreamer-app-1.0 gstreamer-video-1.0 gio-2.0)"
libs="$(gnustep-config --gui-libs) $(pkg-config --libs gstreamer-1.0 gstreamer-app-1.0 gstreamer-video-1.0 gio-2.0) -lpthread -lm"
# Ubuntu has no headers for one of these libraries, so hls/gst has them.
hls_flags="-std=gnu11 -O2 -g -DGST_USE_UNSTABLE_API -DHAVE_NETTLE -Itv/hls $(pkg-config --cflags gstreamer-1.0 gstreamer-base-1.0 gstreamer-tag-1.0)"
libs="$libs $(pkg-config --libs gstreamer-base-1.0 gstreamer-tag-1.0) -lnettle -l:libgstadaptivedemux-1.0.so.0 -l:libgsturidownloader-1.0.so.0"

# Each file is compiled once and shared by the app and its tests.
objects=$(mktemp -d)
trap 'rm -rf "$objects"' EXIT
sources="main LWModels LWEngine LWViews"
[[ "${1:-}" == "--with-tests" ]] && sources="$sources tests_tv tests_resilience"
printf '%s\n' $sources | xargs -P 3 -I{} gcc $flags -c -o "$objects/{}.o" "tv/{}.m"
hls="register gsthlsdemux gsthlsdemux-util m3u8"
printf '%s\n' $hls | xargs -P 3 -I{} gcc $hls_flags -c -o "$objects/{}.o" "tv/hls/{}.c"

link() {
    local out=$1 list=()
    shift
    for name; do list+=("$objects/$name.o"); done
    gcc -o "$out" "${list[@]}" $libs
}

link "$app/LumenWatch" main LWModels LWEngine LWViews $hls
if [[ "${1:-}" == "--with-tests" ]]; then
    link build/tv/lumen-tv-tests tests_tv LWModels LWEngine LWViews $hls
    link build/tv/lumen-tv-resilience-tests tests_resilience LWModels LWEngine $hls
    gcc $hls_flags -o build/tv/lumen-tv-hls-test tv/hls/test.c $(printf "$objects/%s.o " $hls) $libs
    echo "Built $app/LumenWatch, build/tv/lumen-tv-tests and build/tv/lumen-tv-resilience-tests"
else
    echo "Built $app/LumenWatch"
fi
