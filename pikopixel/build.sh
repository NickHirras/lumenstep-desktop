#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
version=1.0-b10c
sha=c33b11fe3dfb519ef92d225eb4dee8bd8f878d807faa2191619492ca3a1e12ec
mkdir -p build/piko
cd build/piko
if [[ ! -f source.tgz ]]; then
    curl -fLsS --retry 2 "https://twilightedge.com/downloads/PikoPixel.Sources.$version.tar.gz" -o source.tgz.part
    echo "$sha  source.tgz.part" | sha256sum --check
    mv source.tgz.part source.tgz
fi
echo "$sha  source.tgz" | sha256sum --check --quiet
if [[ ! -x source/PikoPixel/PikoPixel.app/PikoPixel || ! -f built-$sha ]]; then
    mkdir -p source
    tar -xzf source.tgz -C source --strip-components=1
    podman run --rm --network none -v "$PWD:/piko" localhost/lumen-dev bash -ec '
        . /usr/share/GNUstep/Makefiles/GNUstep.sh
        cd /piko/source/PikoPixel
        make -s -j6
        cp ../LICENSE_agpl-3.0.txt PikoPixel.app/Resources/
    ' >build.log 2>&1 || { tail -30 build.log; exit 1; }
    touch "built-$sha"
fi
