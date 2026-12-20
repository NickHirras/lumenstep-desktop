#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
app=build/mail/LumenMail.app
mkdir -p "$app/Resources"
cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenMail;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Mail";
    NSApplicationName = "Mail";
}
PLIST
flags=$(gnustep-config --objc-flags)
gcc $flags -std=gnu11 -Wall -Wno-unused-function -Ikit -Imail -o "$app/LumenMail" \
    mail/LumenMail.m mail/LMailCore.m mail/LMDocumentView.m mail/LMLayoutJob.m $(gnustep-config --gui-libs) $(pkg-config --cflags --libs poppler-glib cairo)
install -m644 mail/{mail_layout,mail_pictures}.py "$app/Resources/"
