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
source=$(cd "$(dirname "$0")" && pwd)
kit=$root/kit
[[ -d $kit ]] || kit=/kit
tmp=$(mktemp -d "$app/.build.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
build() {
    # shellcheck disable=SC2086
    gcc $flags -std=gnu11 -Wall -Werror -Wno-unused-function -I"$source" -I"$kit" ${LUMEN_CALENDAR_CFLAGS:-} \
        -MF /dev/null -o "$tmp/$1" "$source/$2" $3 $(pkg-config --cflags --libs gio-2.0)
    chmod 755 "$tmp/$1"
}
build LumenCalendar AgendaDemo.m "$(gnustep-config --gui-libs)" &
# What gives the reminders has no window, and none of the libraries for one.
build LumenCalendarReminders AgendaReminderService.m "$(gnustep-config --base-libs)"
wait $!
mv -f "$tmp"/LumenCalendar{,Reminders} "$app/"
