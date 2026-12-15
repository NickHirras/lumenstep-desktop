#!/bin/bash
set -eu
bundle=build/mail/MailDemo.bundle
mkdir -p "$bundle/Resources"
echo '{ NSExecutable = MailDemo; NSPrincipalClass = MailDemo; }' > "$bundle/Resources/Info-gnustep.plist"
gcc $(gnustep-config --objc-flags) -std=gnu11 -shared -o "$bundle/MailDemo" gnumail/MailDemo.m $(gnustep-config --gui-libs)
