#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

app=build/dictionary/LumenDictionary.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenDictionary;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Dictionary";
    ApplicationDescription = "Offline GNUstep dictionary reader for LumenStep, adapting DictionaryReader";
}
PLIST

python3 dictionary/make-fallback.py "$app/Resources"

flags="$(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Idictionary"
libs="$(gnustep-config --gui-libs) -lz -lm"

gcc $flags -o "$app/LumenDictionary" \
    dictionary/main.m \
    dictionary/NSScanner+Base64Encoding.m \
    dictionary/LMDictStore.m \
    dictionary/LMDictHistory.m \
    dictionary/LMDictFormatter.m \
    dictionary/LMDictViews.m \
    $libs

rm -f "$app/LumenDictionary.d"
chmod 755 "$app/LumenDictionary"
echo "Built $app/LumenDictionary"
