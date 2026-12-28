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
    ApplicationDescription = "Video files, live IPTV channels, XMLTV program guide and DVR recordings";
    NSTypes = (
        {
            NSUnixExtensions = ( "m3u", "m3u8" );
            NSRole = Viewer;
            NSHumanReadableName = "IPTV Playlist";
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

# Each file is compiled once and shared by the app and its tests.
objects=$(mktemp -d)
trap 'rm -rf "$objects"' EXIT
sources="main LWModels LWEngine LWViews"
[[ "${1:-}" == "--with-tests" ]] && sources="$sources tests_tv tests_resilience"
printf '%s\n' $sources | xargs -P 3 -I{} gcc $flags -c -o "$objects/{}.o" "tv/{}.m"

link() {
    local out=$1 list=()
    shift
    for name; do list+=("$objects/$name.o"); done
    gcc -o "$out" "${list[@]}" $libs
}

link "$app/LumenWatch" main LWModels LWEngine LWViews
if [[ "${1:-}" == "--with-tests" ]]; then
    link build/tv/lumen-tv-tests tests_tv LWModels LWEngine LWViews
    link build/tv/lumen-tv-resilience-tests tests_resilience LWModels LWEngine
    echo "Built $app/LumenWatch, build/tv/lumen-tv-tests and build/tv/lumen-tv-resilience-tests"
else
    echo "Built $app/LumenWatch"
fi
