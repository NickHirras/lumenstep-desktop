#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
cd "$repo_root"

app=build/fonts/LumenFonts.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenFonts;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Fonts";
    ApplicationDescription = "Modern native GNUstep Font Manager for LumenStep";
    NSTypes = (
        {
            NSUnixExtensions = ( "ttf", "otf", "ttc" );
            NSRole = Viewer;
            NSHumanReadableName = "Font File";
        }
    );
}
PLIST

flags="$(gnustep-config --objc-flags) -std=gnu11 -Wall -Ifonts $(pkg-config --cflags fontconfig gio-2.0)"
libs="$(gnustep-config --gui-libs) $(pkg-config --libs fontconfig gio-2.0)"

gcc $flags -o "$app/LumenFonts" \
    fonts/main.m fonts/FontCatalog.m fonts/FontViews.m \
    $libs

rm -f "$app/LumenFonts.d"
chmod 755 "$app/LumenFonts"
echo "Built $app/LumenFonts"
if [[ ${1:-} == --tests ]]; then
    gcc $flags -o build/fonts/catalog-test fonts/catalog-test.m fonts/FontCatalog.m $libs
    gcc $flags -o build/fonts/reopen-test fonts/reopen-test.m fonts/FontCatalog.m fonts/FontViews.m $libs
fi
