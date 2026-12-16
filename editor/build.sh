#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
app=build/editor/LumenEditor.app
mkdir -p "$app/Resources"
cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenEditor;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Editor";
    ApplicationDescription = "Tabbed plain text and Markdown editor for LumenStep";
}
PLIST
objects=()
for source in editor/*.m; do
    object="build/editor/$(basename "$source" .m).o"
    gcc $(gnustep-config --objc-flags) -std=gnu11 -Ieditor -Ikit -c "$source" -o "$object"
    objects+=("$object")
done
gcc -o "$app/LumenEditor" "${objects[@]}" $(gnustep-config --gui-libs) -laspell
