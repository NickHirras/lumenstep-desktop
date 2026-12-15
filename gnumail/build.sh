#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
bundle=build/mail/MailDemo.bundle
mkdir -p "$bundle/Resources"
echo '{ NSExecutable = MailDemo; NSPrincipalClass = MailDemo; }' > "$bundle/Resources/Info-gnustep.plist"
gcc $(gnustep-config --objc-flags) -std=gnu11 -shared -o "$bundle/MailDemo" gnumail/MailDemo.m $(gnustep-config --gui-libs)
