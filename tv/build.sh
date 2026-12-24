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

gcc $flags -o "$app/LumenWatch" \
    tv/main.m tv/LWModels.m tv/LWEngine.m tv/LWViews.m \
    $libs
rm -f "$app/LumenWatch.d"
chmod 755 "$app/LumenWatch"

if [[ "${1:-}" == "--with-tests" ]]; then
    gcc $flags -o build/tv/lumen-tv-tests \
        tv/tests_tv.m tv/LWModels.m tv/LWEngine.m tv/LWViews.m \
        $libs
    rm -f build/tv/lumen-tv-tests.d
    chmod 755 build/tv/lumen-tv-tests
    echo "Built $app/LumenWatch and build/tv/lumen-tv-tests"
else
    echo "Built $app/LumenWatch"
fi
