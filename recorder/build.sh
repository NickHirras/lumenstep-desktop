#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

app=build/recorder/LumenRecorder.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenRecorder;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Recorder";
    ApplicationDescription = "Native voice memos and dual-channel local meeting transcripts for LumenStep";
    CFBundleIdentifier = "org.lumenstep.recorder";
}
PLIST

flags="$(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Irecorder"
libs="$(gnustep-config --gui-libs) -lm"

nice -n 15 gcc $flags -o "$app/LumenRecorder" \
    recorder/main.m \
    recorder/LRModels.m \
    recorder/LRViews.m \
    $libs

rm -f "$app/LumenRecorder.d"
chmod 755 "$app/LumenRecorder"
echo "Built $app/LumenRecorder"
