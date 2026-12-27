#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

app=build/store/LumenStore.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenStore;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Lumen Store";
    ApplicationDescription = "Native GNUstep App Store for LumenStep";
    NSTypes = (
        {
            NSUnixExtensions = ( "deb", "flatpak", "flatpakref", "flatpakrepo" );
            NSRole = Viewer;
            NSHumanReadableName = "Software Package";
        }
    );
}
PLIST

flags="$(gnustep-config --objc-flags) -std=gnu11 -Wall"
libs="$(gnustep-config --gui-libs)"

gcc $flags -o "$app/LumenStore" \
    store/main.m store/StoreModels.m store/StoreAPTBackend.m store/StoreAuthorization.m store/StoreKinds.m store/StoreViews.m \
    $libs

# Words in catalogs, and the lookup of apps for one kind of file with the
# table it shares with the opener.
rm -rf "$app/Resources/English.lproj"
cp -r store/English.lproj "$app/Resources/"
install -m644 store/app_kinds.py store/providers.py store/snap_provider.py store/flatpak_provider.py open/kinds.json "$app/Resources/"

gcc -std=gnu11 -O2 -Wall -Wextra -fstack-protector-strong -D_FORTIFY_SOURCE=2 \
    -o build/store/lumen-store-helper store/lumen-store-helper.c

chmod 755 "$app/LumenStore" build/store/lumen-store-helper
echo "Built $app/LumenStore and build/store/lumen-store-helper"
