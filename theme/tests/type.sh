#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Glyphs the interface font lacks, italic headings and Shift in menu shortcuts.
set -eu
cd "$(dirname "$0")/../.."
mkdir -p build/text
podman run --init --rm --network=none -v "$PWD:/work:ro" -v "$PWD/build:/work/build:rw" -w /work localhost/lumen-dev bash -ec '
    make -s build/Lumen.theme/Lumen
    gcc $(gnustep-config --objc-flags) -std=gnu11 -Werror -o build/text/type theme/tests/type.m $(gnustep-config --gui-libs)
    timeout -k 2 40 xvfb-run -a build/text/type -GSTheme "$PWD/build/Lumen.theme" -GSSuppressAppIcon YES
'
