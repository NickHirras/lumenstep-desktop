#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Inside a disposable container with Xvfb and a fresh HOME.
set -euo pipefail
export HOME=$(mktemp -d)
make build/Lumen.theme/Lumen
bash editor/build.sh
objects=()
for file in editor/*.m; do
    if [[ $file != editor/main.m ]]; then objects+=("build/editor/$(basename "$file" .m).o"); fi
done
for test in editor/tests/*.m; do
    binary="build/editor/$(basename "$test" .m)"
    gcc $(gnustep-config --objc-flags) -std=gnu11 -Ieditor -Ikit -o "$binary" \
        "$test" "${objects[@]}" $(gnustep-config --gui-libs) -laspell
    echo "Running $test"
    "$binary"
done
bash editor/tests/relaunch.sh
