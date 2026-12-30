#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

app=build/terminal/LumenTerminal.app
mkdir -p "$app/Resources"
install -m 755 terminal/watch-job "$app/Resources/watch-job"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenTerminal;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Terminal";
    ApplicationDescription = "Modern Ptyxis-inspired native GNUstep Terminal for LumenStep";
}
PLIST

engine_dir=terminal
if [[ ! -f terminal/LTTerminalView.m && -n "${LUMEN_TERMINAL_ENGINE_DIR:-}" && -f "${LUMEN_TERMINAL_ENGINE_DIR}/LTTerminalView.m" ]]; then
    engine_dir="${LUMEN_TERMINAL_ENGINE_DIR}"
fi

if [[ ! -f "$engine_dir/LTTerminalView.m" ]]; then
    echo "Missing $engine_dir/LTTerminalView.m (set LUMEN_TERMINAL_ENGINE_DIR to test with external stubs)" >&2
    exit 1
fi

sources=(terminal/LTComponents.m terminal/main.m terminal/LTSessionStore.m terminal/LTManager.m terminal/LTWorkspace.m terminal/LTBridge.m terminal/LTContainers.m)
for f in terminal/LTWindow*.m; do
    if [[ -f "$f" ]]; then
        sources+=("$f")
    fi
done
sources+=("$engine_dir/LTTerminalView.m")
if [[ -f "$engine_dir/LTSession.m" ]]; then
    sources+=("$engine_dir/LTSession.m")
fi

flags="$(gnustep-config --objc-flags) -std=gnu11 -Wall -Iterminal $(pkg-config --cflags gio-2.0)"
if [[ "$engine_dir" != "terminal" ]]; then
    flags="$flags -I$engine_dir"
fi
libs="$(gnustep-config --gui-libs) -lvterm -lutil $(pkg-config --libs gio-2.0)"

gcc $flags -o "$app/LumenTerminal" "${sources[@]}" $libs
rm -f "$app/LumenTerminal.d"
chmod 755 "$app/LumenTerminal"
echo "Built $app/LumenTerminal"
