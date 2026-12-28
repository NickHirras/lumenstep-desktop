#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# The Open panel: paths typed as the name, ten thousand files, and photos of 24 megapixels.
set -eu
cd "$(dirname "$0")/../.."
mkdir -p build/panel
podman run --init --rm --network=none -v "$PWD:/work:ro" -v "$PWD/build:/work/build:rw" -w /work localhost/lumen-dev bash -ec '
    make -s build/Lumen.theme/Lumen
    gcc $(gnustep-config --objc-flags) -std=gnu11 -Werror -o build/panel/probe theme/tests/panel.m $(gnustep-config --gui-libs)
    timeout 100 xvfb-run -a -s "-screen 0 1280x900x24" build/panel/probe -GSTheme "$PWD/build/Lumen.theme" -GSSuppressAppIcon YES
'
