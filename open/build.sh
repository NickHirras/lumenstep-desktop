#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

app=build/open/LumenOpen.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenOpen;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Open";
    ApplicationDescription = "Opens a file in its app, or finds an app that can";
}
PLIST
# Every word it shows, one folder per language, and the kinds it knows by name.
for language in open/*.lproj; do
    rm -rf "$app/Resources/$(basename "$language")"
    cp -r "$language" "$app/Resources/"
done
cp open/kinds.json "$app/Resources/kinds.json"

gcc $(gnustep-config --objc-flags) $(pkg-config --cflags gio-unix-2.0) -std=gnu11 -O2 -Wall \
    -o "$app/LumenOpen" open/LumenOpen.m $(gnustep-config --gui-libs) $(pkg-config --libs gio-unix-2.0) -lm

rm -f "$app/LumenOpen.d"
chmod 755 "$app/LumenOpen"
echo "Built $app/LumenOpen"
