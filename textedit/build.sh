#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
cp -r /src/textedit.app-5.0 /tmp/ed
cd /tmp/ed
cp /work/textedit/*.inc .
patch -p1 < /work/textedit/editor.patch
set +u
. /usr/share/GNUstep/Makefiles/GNUstep.sh
make -s -j3
cp debian/copyright TextEdit.app/Resources/Copyright
mkdir -p /work/build/editor
cp --remove-destination -r TextEdit.app /work/build/editor/
