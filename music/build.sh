#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

app=build/music/LumenListen.app
mkdir -p "$app/Resources"

install -m644 music/sources.py "$app/Resources/"
cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenListen;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Listen";
    ApplicationDescription = "Music, audiobooks, podcasts and internet radio";
    NSTypes = (
        {
            NSUnixExtensions = ( "flac", "ogg", "oga", "opus", "mp3", "m4b", "m4a", "wav", "aif", "aiff", "au" );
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

flags="-D_GNU_SOURCE $(gnustep-config --objc-flags) -std=gnu11 -Wall -Imusic $(pkg-config --cflags sndfile libpulse gio-2.0 taglib_c)"
libs="$(gnustep-config --gui-libs) $(pkg-config --libs sndfile libpulse gio-2.0 taglib_c) -lpthread -lm"

gcc $flags -o "$app/LumenListen" \
    music/main.m music/LMListening.m music/LMModels.m music/LMTranscript.m music/LMAudioEngine.m music/LMViews.m \
    $libs
rm -f "$app/LumenListen.d"
chmod 755 "$app/LumenListen"

if [[ "${1:-}" == "--with-tests" ]]; then
    tflags="-D_GNU_SOURCE $(gnustep-config --objc-flags) -std=gnu11 -Wall -Imusic $(pkg-config --cflags sndfile libpulse gio-2.0 taglib_c)"
    tlibs="$(gnustep-config --base-libs) $(pkg-config --libs sndfile libpulse gio-2.0 taglib_c) -lpthread -lm"
    gcc $tflags -o build/music/lumen-music-tests \
        music/tests_engine.m music/LMModels.m music/LMTranscript.m music/LMAudioEngine.m \
        $tlibs
    rm -f build/music/lumen-music-tests.d
    chmod 755 build/music/lumen-music-tests
    echo "Built $app/LumenListen and build/music/lumen-music-tests"
else
    echo "Built $app/LumenListen"
fi
