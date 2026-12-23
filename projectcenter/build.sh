#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Compile ProjectCenterLumen.bundle against the installed ProjectCenter headers.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
bundle=${OUT:-build/projectcenter}/ProjectCenterLumen.bundle
framework=
for dir in /usr/local/lib /out/root/usr/local/lib /usr/lib; do
    [[ -d $dir ]] || continue
    framework=$(find "$dir" -type d -path '*ProjectCenter.framework/Versions/0.7.0' -print -quit)
    [[ -n $framework ]] && break
done
[[ -n $framework ]] || { echo "Install or stage ProjectCenter 0.7.0 first." >&2; exit 1; }
# Both paths are needed: upstream headers import <ProjectCenter/…> and <Protocols/…>.
headers=$(mktemp -d)
trap 'rm -rf "$headers"' EXIT
source=$framework
[[ -d $framework/Headers ]] && source=$framework/Headers
ln -s "$source" "$headers/ProjectCenter"
rm -rf "$bundle"
mkdir -p "$bundle/Resources"
echo '{ NSExecutable = ProjectCenterLumen; NSPrincipalClass = ProjectCenterLumen; }' >"$bundle/Resources/Info-gnustep.plist"
# shellcheck disable=SC2046
gcc $(gnustep-config --objc-flags) $(pkg-config --cflags gio-2.0) -std=gnu11 -O2 -Wall -Wno-deprecated-declarations -shared \
    -I "$headers" -I "$source" ${KIT_INCLUDE:+-I "$KIT_INCLUDE"} \
    -o "$bundle/ProjectCenterLumen" "$here"/src/*.m $(gnustep-config --gui-libs) $(pkg-config --libs gio-2.0)
rm -f "$bundle/ProjectCenterLumen.d"
mkdir -p "$bundle/Resources/Samples" "$bundle/Resources/Templates"
cp -r "$here/sample/Tidewatch" "$bundle/Resources/Samples/"
cp -r "$here/template/Application" "$here/template/Visual" "$here/template/Reader" \
    "$here/template/Widget" "$bundle/Resources/Templates/"
# Gorm's archive version and encoding preferences are identical for both projects.
install -m644 "$here/../gorm/sample/Fieldnotes/Resources/MainMenu.gorm/data.info" \
    "$bundle/Resources/Templates/Visual/Resources/MainMenu.gorm/data.info"
