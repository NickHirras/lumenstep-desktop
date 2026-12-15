#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

cd "$(dirname "$0")/.."
revision=ea0a4af91db2421c17bc9c189b0ea0a4a96e2390
upstream=build/vienna/upstream
repository=https://github.com/ViennaRSS/vienna-rss.git
mkdir -p build/vienna

if [[ ! -d "$upstream/.git" ]]; then
    git init -q "$upstream"
fi
if ! git -C "$upstream" cat-file -e "$revision^{commit}" 2>/dev/null; then
    git -C "$upstream" fetch -q --depth 1 "$repository" "$revision"
fi
if [[ "$(git -C "$upstream" rev-parse --verify HEAD 2>/dev/null || true)" != "$revision" ]]; then
    git -C "$upstream" checkout -q --detach "$revision"
fi

if ! podman image exists localhost/lumen-dev; then
    podman build -t localhost/lumen-dev -f Containerfile .
fi
podman build -t localhost/lumen-vienna -f vienna/Containerfile vienna
python3 vienna/prepare.py "$upstream" build/vienna/portable

if command -v swiftc >/dev/null; then
    for file in "Main window/MainWindow.swift" "Parsing/XMLFeedItem.swift"; do
        log="build/vienna/$(basename "$file").log"
        if ! swiftc -typecheck "$upstream/Vienna/Sources/$file" >"$log" 2>&1; then
            grep -m1 "error:" "$log" || head -1 "$log"
        fi
    done
fi
podman run --rm -i --network none -v "$PWD/vienna:/work/vienna:ro" \
    -v "$PWD/build/vienna:/work/build/vienna" localhost/lumen-vienna bash -e <<'CONTAINER'
printf '\nVienna upstream development build\n'
if (cd build/vienna/upstream && make development); then
    printf 'Upstream development build completed\n'
fi

printf '\nVienna XML feed parser on GNUstep\n'
cd build/vienna/portable
read -ra objc_flags <<< "$(gnustep-config --objc-flags)"
read -ra base_libs <<< "$(gnustep-config --base-libs)"
clang "${objc_flags[@]}" -I"$(gcc -print-file-name=include)" -I../../../vienna \
    -include Compatibility.h -Wno-incomplete-implementation \
    XMLFeedParser.m XMLFeed.m RSSFeed.m AtomFeed.m StringExtensions.m \
    ../../../vienna/Compatibility.m ../../../vienna/smoke.m -o smoke "${base_libs[@]}"
./smoke "../upstream/Vienna Tests/Files"
CONTAINER
