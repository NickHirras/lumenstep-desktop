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

flags="$(gnustep-config --objc-flags) -std=gnu11 -Wall -Iactivity -Ikit"
# The Services view asks systemd over D-Bus.
flags="$flags $(pkg-config --cflags gio-2.0)"
libs="$(gnustep-config --gui-libs) $(pkg-config --libs gio-2.0)"

# Addresses the loader must adjust take 330 KB of the program, read at each start. This way they take 5.
gcc $flags -Wl,-z,pack-relative-relocs -o "$app/LumenActivity" \
    activity/{main,SystemSensors,ProcSampler,AppControl,Whereabouts,Facts,Figures,ActivityViews,ActivityStats}.m \
    $libs

rm -f "$app/LumenActivity.d"
chmod 755 "$app/LumenActivity"
echo "Built $app/LumenActivity"
