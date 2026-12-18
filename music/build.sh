#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

app=build/music/LumenMusic.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenMusic;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Music";
    ApplicationDescription = "Modern native GNUstep Music player for LumenStep (modernizing Cynthiune)";
    NSTypes = (
        {
            NSUnixExtensions = ( "flac", "ogg", "oga", "opus", "mp3", "wav", "aif", "aiff" );
            NSRole = Viewer;
            NSHumanReadableName = "Audio File";
        },
        {
            NSUnixExtensions = ( "m3u", "m3u8", "pls" );
            NSRole = Editor;
            NSHumanReadableName = "Audio Playlist";
        }
    );
}
PLIST

flags="$(gnustep-config --objc-flags) -std=gnu11 -Wall -Imusic $(pkg-config --cflags sndfile libpulse gio-2.0 taglib_c)"
libs="$(gnustep-config --gui-libs) $(pkg-config --libs sndfile libpulse gio-2.0 taglib_c) -lpthread -lm"

gcc $flags -o "$app/LumenMusic" \
    music/main.m music/LMModels.m music/LMAudioEngine.m music/LMViews.m \
    $libs
rm -f "$app/LumenMusic.d"
chmod 755 "$app/LumenMusic"

if [[ "${1:-}" == "--with-tests" ]]; then
    tflags="$(gnustep-config --objc-flags) -std=gnu11 -Wall -Imusic $(pkg-config --cflags sndfile libpulse gio-2.0 taglib_c)"
    tlibs="$(gnustep-config --base-libs) $(pkg-config --libs sndfile libpulse gio-2.0 taglib_c) -lpthread -lm"
    gcc $tflags -o build/music/lumen-music-tests \
        music/tests_engine.m music/LMModels.m music/LMAudioEngine.m \
        $tlibs
    rm -f build/music/lumen-music-tests.d
    chmod 755 build/music/lumen-music-tests
    echo "Built $app/LumenMusic and build/music/lumen-music-tests"
else
    echo "Built $app/LumenMusic"
fi
