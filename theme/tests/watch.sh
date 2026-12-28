#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# An idle app sleeps and still follows the appearance.
set -eu
cd "$(dirname "$0")/../.."
mkdir -p build/panel
podman run --init --rm --network=none -v "$PWD:/work:ro" -v "$PWD/build:/work/build:rw" -w /work localhost/lumen-dev bash -ec '
    make -s build/Lumen.theme/Lumen
    gcc $(gnustep-config --objc-flags) -std=gnu11 -Werror -o build/panel/watch theme/tests/watch.m $(gnustep-config --gui-libs)
    timeout -k 2 40 xvfb-run -a build/panel/watch -GSTheme "$PWD/build/Lumen.theme" -GSSuppressAppIcon YES
'
