#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Refresh only the curated captures. No host desktop, profiles or Documents.
set -euo pipefail
cd "$(dirname "$0")/.."
for task in suite-test store-test mail-test textedit-test piko-test wayland-test desktop-mixed-test desktop-test drag-test; do
    ./lumen "$task"
done
# Publish captures to the working tree only after every interaction test passes.
podman run --rm -i --network=none -v "$PWD/build:/shots:ro" \
    -v "$PWD/docs/screenshots:/gallery" localhost/lumen-dev bash -se <<'CAPTURES'
set -eu
cd /shots
shot() {
    convert "$1.png" -strip "/gallery/$2.png"
}
shot desktop/files desktop
shot desktop/wallpaper wallpaper
shot desktop/desktop windows
shot desktop/window-menu window-menu
shot desktop/global-menu global-menu
shot desktop/native-files native-files
shot desktop/native-calendar native-calendar
shot desktop/native-appointment native-appointment
shot desktop/native-contacts native-contacts
shot desktop/native-mail native-mail
shot desktop/native-compose native-compose
shot desktop/native-package native-package
shot store/main store
shot store/detail store-detail
shot desktop/drag-hover drag-drop
shot desktop/native-gallery native-gallery
shot desktop/native-textedit native-textedit
shot desktop/native-featherpad-drop qt-menu
shot desktop/native-mousepad-drop gtk-menu
shot desktop/calendar desktop-calendar
shot desktop/contacts desktop-contacts
shot desktop/mail desktop-mail
shot files/main files
shot files/grid files-grid
shot calendar/selected calendar
shot calendar/filtered calendar-filter
shot contacts/main contacts
shot contacts/edit contacts-edit
shot mail/results/inbox mail
shot mail/results/search mail-search
shot editor/sample textedit
shot piko/workspace pikopixel
shot wayland/gallery wayland
CAPTURES
for image in desktop native-calendar native-appointment native-contacts native-mail native-compose native-files native-package store store-detail drag-drop desktop-calendar desktop-contacts desktop-mail wallpaper windows window-menu global-menu qt-menu gtk-menu files files-grid calendar calendar-filter contacts contacts-edit mail mail-search textedit pikopixel wayland; do
    test -s "docs/screenshots/$image.png"
done
