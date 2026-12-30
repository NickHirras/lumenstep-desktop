#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds Lumen Reader into build/reader/LumenReader.app (with -j2 compile limit).
set -euo pipefail

cd "$(dirname "$0")/.."

app="build/reader/LumenReader.app"
obj_dir="build/reader/obj"
mkdir -p "$app/Resources" "$obj_dir"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenReader;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Reader";
    ApplicationDescription = "Modernized GNUstep Grr RSS and Atom Reader for LumenStep";
    NSTypes = (
        {
            NSUnixExtensions = ( "opml", "xml" );
            NSRole = Viewer;
            NSHumanReadableName = "OPML Subscription List";
        }
    );
}
PLIST

cp reader/Resources/HTML-Entities.plist "$app/Resources/HTML-Entities.plist"
cp reader/Resources/StarterCatalog.json "$app/Resources/StarterCatalog.json"

flags="$(gnustep-config --objc-flags) -std=gnu11 -Wall -Ireader -Ikit"
libs="$(gnustep-config --gui-libs)"

core_sources=(
    reader/LRModels.m
    reader/LRHTMLRenderer.m
    reader/LRFeedParser.m
    reader/LROPMLCodec.m
    reader/LRFeedFetcher.m
    reader/LRDiscovery.m
)

app_sources=(
    "${core_sources[@]}"
    reader/LRWindow.m
    reader/main.m
)

compile_one() {
    local src="$1"
    local base
    base="$(basename "$src" .m)"
    local obj="$obj_dir/${base}.o"
    gcc $flags -c -o "$obj" "$src"
    rm -f "$obj_dir/${base}.d"
}

export -f compile_one
export flags obj_dir

# Compile object files with concurrency strictly limited to -j2
printf '%s\n' "${app_sources[@]}" | xargs -P 2 -I{} bash -c 'compile_one "$1"' _ {}

app_objs=()
for src in "${app_sources[@]}"; do
    app_objs+=("$obj_dir/$(basename "$src" .m).o")
done

gcc $flags -o "$app/LumenReader" "${app_objs[@]}" $libs
rm -f "$app/LumenReader.d"
chmod 755 "$app/LumenReader"
echo "Built $app/LumenReader"

if [[ "${1:-}" == "--tests" ]]; then
    compile_one reader/tests.m
    test_objs=()
    for src in "${core_sources[@]}" reader/LRWindow.m reader/tests.m; do
        test_objs+=("$obj_dir/$(basename "$src" .m).o")
    done
    gcc $flags -o build/reader/lumen-reader-tests "${test_objs[@]}" $libs
    chmod 755 build/reader/lumen-reader-tests
    echo "Built build/reader/lumen-reader-tests"
fi
