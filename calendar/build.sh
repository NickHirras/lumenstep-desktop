#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${LUMEN_CALENDAR_OUT:-$root/build/calendar}"
app="$out/LumenCalendar.app"
mkdir -p "$app/Resources"
cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenCalendar;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Calendar";
    ApplicationDescription = "Calendar and agenda for LumenStep";
}
PLIST

flags=$(gnustep-config --objc-flags)
libs="$(gnustep-config --gui-libs) $(pkg-config --cflags --libs gio-2.0)"
tmp=$(mktemp "$app/.LumenCalendar.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
gcc $flags -std=gnu11 -Wall -Werror -Wno-unused-function -I"$(cd "$(dirname "$0")" && pwd)" -I"$(if [[ -d "$root/kit" ]]; then echo "$root/kit"; else echo /kit; fi)" ${LUMEN_CALENDAR_CFLAGS:-} \
    -MF /dev/null -o "$tmp" "$(cd "$(dirname "$0")" && pwd)/AgendaDemo.m" $libs
chmod 755 "$tmp"
mv -f "$tmp" "$app/LumenCalendar"
