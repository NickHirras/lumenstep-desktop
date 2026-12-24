#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"

app=build/installer/LumenInstaller.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenInstaller;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Install LumenStep";
    ApplicationDescription = "Sets up LumenStep on this computer from the live USB drive";
}
PLIST
# Every word the app shows. One folder per language.
for language in installer/app/*.lproj; do
    rm -rf "$app/Resources/$(basename "$language")"
    cp -r "$language" "$app/Resources/"
done

flags="$(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Iinstaller/app"
libs="$(gnustep-config --gui-libs) -lm"

gcc $flags -o "$app/LumenInstaller" \
    installer/app/main.m \
    installer/app/LIModel.m \
    installer/app/LIUpdate.m \
    $libs

rm -f "$app/LumenInstaller.d"
chmod 755 "$app/LumenInstaller"
echo "Built $app/LumenInstaller"
