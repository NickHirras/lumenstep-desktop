#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/virtual-machines/LumenVirtualMachines.app
mkdir -p "$app/Resources"
cat >"$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenVirtualMachines;
    NSPrincipalClass = VMApplication;
    ApplicationName = "Virtual Machines";
    ApplicationDescription = "Run an operating system from a private copy of an image";
}
PLIST
gcc $(gnustep-config --objc-flags) -std=gnu11 -Wall -O2 -o "$app/LumenVirtualMachines" \
    virtual-machines/{main,VMDisplay}.m $(gnustep-config --gui-libs) -lpulse
rm -f "$app/LumenVirtualMachines.d"
