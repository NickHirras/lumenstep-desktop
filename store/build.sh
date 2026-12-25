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
    ApplicationDescription = "Native GNUstep Debian APT App Store for LumenStep";
    NSTypes = (
        {
            NSUnixExtensions = ( "deb" );
            NSRole = Viewer;
            NSHumanReadableName = "Debian Package";
        }
    );
}
PLIST

flags="$(gnustep-config --objc-flags) -std=gnu11 -Wall"
libs="$(gnustep-config --gui-libs)"

gcc $flags -o "$app/LumenStore" \
    store/main.m store/StoreModels.m store/StoreAPTBackend.m store/StoreAuthorization.m store/StoreViews.m \
    $libs

gcc -std=gnu11 -O2 -Wall -Wextra -fstack-protector-strong -D_FORTIFY_SOURCE=2 \
    -o build/store/lumen-store-helper store/lumen-store-helper.c

chmod 755 "$app/LumenStore" build/store/lumen-store-helper
echo "Built $app/LumenStore and build/store/lumen-store-helper"
