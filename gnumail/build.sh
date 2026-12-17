#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
bundle=build/mail/MailDemo.bundle
mkdir -p "$bundle/Resources"
echo '{ NSExecutable = MailDemo; NSPrincipalClass = MailDemo; }' > "$bundle/Resources/Info-gnustep.plist"
flags=$(gnustep-config --objc-flags)
gcc $flags -std=gnu11 -shared -o "$bundle/MailDemo" gnumail/MailDemo.m $(gnustep-config --gui-libs)
# LumenMail is the installed personal Mail app. It ships beside the GNUMail
# plug-in so both reach installs and test images through /opt/MailDemo.bundle.
gcc $flags -std=gnu11 -Wall -Wno-unused-function -Ikit -Ignumail -o "$bundle/LumenMail" \
    gnumail/LumenMail.m gnumail/LMailCore.m gnumail/LMDocumentView.m gnumail/LMLayoutJob.m $(gnustep-config --gui-libs) $(pkg-config --cflags --libs poppler-glib cairo)
install -m644 gnumail/{mail_layout,mail_pictures}.py "$bundle/Resources/"
