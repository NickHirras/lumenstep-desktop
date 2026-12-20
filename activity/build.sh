#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
cd "$repo_root"

app=build/activity/LumenActivity.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenActivity;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Activity Monitor";
    ApplicationDescription = "Modern TimeMon-inspired native GNUstep System & Process Monitor for LumenStep";
}
PLIST

flags="$(gnustep-config --objc-flags) -std=gnu11 -Wall -Iactivity"
libs="$(gnustep-config --gui-libs)"

gcc $flags -o "$app/LumenActivity" \
    activity/main.m activity/SystemSensors.m activity/ProcSampler.m activity/ActivityViews.m activity/ActivityStats.m \
    $libs

rm -f "$app/LumenActivity.d"
chmod 755 "$app/LumenActivity"
echo "Built $app/LumenActivity"
