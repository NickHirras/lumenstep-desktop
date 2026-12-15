#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

app=build/calculator/LumenCalculator.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenCalculator;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Calculator";
    ApplicationDescription = "Modern scientific calculator for LumenStep, adapting GNUstep EdenMath";
}
PLIST

flags="$(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Icalculator"
libs="$(gnustep-config --gui-libs) -lm"

gcc $flags -o "$app/LumenCalculator" \
    calculator/main.m \
    calculator/EMResponder.m \
    calculator/LMCalcEngine.m \
    calculator/LMCalcViews.m \
    $libs

rm -f "$app/LumenCalculator.d"
chmod 755 "$app/LumenCalculator"
echo "Built $app/LumenCalculator"
