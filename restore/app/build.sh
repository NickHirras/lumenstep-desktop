#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"

app=build/restore/LumenRestore.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenRestore;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Restore LumenStep";
    ApplicationDescription = "Puts LumenStep back the way it was at an earlier saved copy";
}
PLIST
# Every word the app shows. One folder per language.
for language in restore/app/*.lproj; do
    rm -rf "$app/Resources/$(basename "$language")"
    cp -r "$language" "$app/Resources/"
done

gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -o "$app/LumenRestore" \
    restore/app/main.m $(gnustep-config --gui-libs) -lm

rm -f "$app/LumenRestore.d"
chmod 755 "$app/LumenRestore"
echo "Built $app/LumenRestore"
