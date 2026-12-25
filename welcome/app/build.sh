#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"

app=build/welcome/LumenWelcome.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenWelcome;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Welcome";
    ApplicationDescription = "A few optional things to make a new account yours";
}
PLIST
# Every word the app shows. One folder per language.
for language in welcome/app/*.lproj; do
    rm -rf "$app/Resources/$(basename "$language")"
    cp -r "$language" "$app/Resources/"
done
# The pictures to choose from. welcome/pictures/README.md says where they came from.
rm -rf "$app/Resources/Pictures"
mkdir "$app/Resources/Pictures"
cp welcome/pictures/*.png "$app/Resources/Pictures/"

# libv4l2 is the camera, for a photo as the account's picture.
gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Werror -Iwelcome/app -o "$app/LumenWelcome" \
    welcome/app/main.m welcome/app/LWModel.m $(gnustep-config --gui-libs) $(pkg-config --libs libv4l2) -lm

rm -f "$app/LumenWelcome.d"
chmod 755 "$app/LumenWelcome"
echo "Built $app/LumenWelcome"
