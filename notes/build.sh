#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/notes/LumenNotes.app
mkdir -p "$app/Resources/samples"
if compgen -G "notes/samples/*.lumenbook" >/dev/null; then
    cp notes/samples/*.lumenbook "$app/Resources/samples/"
fi
cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenNotes;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Notes";
    ApplicationDescription = "Write, sketch and connect ideas";
}
PLIST
gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall $(pkg-config --cflags cairo poppler-glib gio-2.0 libarchive libxml-2.0) \
    -o "$app/LumenNotes" notes/main.m notes/LN{Library,Diagram,Capture,Recognition,Recording,Store,Control,Canvas,Export,Jobs,Workspace,Collections,Connections,Knowledge,References,Pages,Import,ReferencePane,Audio,Notebook,Agent,Conversion,ChangeReview,History,Assets,Project,Bundle,Presentation}.m \
    $(gnustep-config --gui-libs) $(pkg-config --libs cairo poppler-glib gio-2.0 libarchive libxml-2.0) -lsqlite3
