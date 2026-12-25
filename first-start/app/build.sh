#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# The first-start pages: build/first-start/LumenFirstStart.app.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"

app=build/first-start/LumenFirstStart.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenFirstStart;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Set Up This Computer";
    ApplicationDescription = "Makes the first account on a computer that was set up for someone else";
}
PLIST
# Every word the app shows. One folder per language.
for language in first-start/app/*.lproj; do
    rm -rf "$app/Resources/$(basename "$language")"
    cp -r "$language" "$app/Resources/"
done

flags="$(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Ifirst-start/app"
libs="$(gnustep-config --gui-libs) -lm"

gcc $flags -o "$app/LumenFirstStart" \
    first-start/app/main.m \
    first-start/app/LFModel.m \
    $libs

rm -f "$app/LumenFirstStart.d"
chmod 755 "$app/LumenFirstStart"
echo "Built $app/LumenFirstStart"
