#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
set -eu
cd "$(dirname "$0")/../.."
mkdir -p build/text
podman run --init --rm --network=none -v "$PWD:/work:ro" -v "$PWD/build:/work/build:rw" -w /work localhost/lumen-dev bash -ec '
    make -s build/Lumen.theme/Lumen
    gcc $(gnustep-config --objc-flags) -std=gnu11 -Werror -o build/text/probe theme/tests/text.m $(gnustep-config --gui-libs)
    timeout 15 xvfb-run -a build/text/probe -GSTheme "$PWD/build/Lumen.theme" -GSSuppressAppIcon YES
'
