#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Build and run LumenStep Terminal engine & view tests inside a temporary
# build directory (intended for execution inside rootless Podman using
# localhost/lumen-desktop + libvterm-dev).
set -euo pipefail

repo_dir="$(cd "$(dirname "$0")/../.." && pwd)"
build_dir="${LT_TEST_BUILD_DIR:-/tmp/lt-terminal-tests-$$}"
trap 'rm -rf "$build_dir"' EXIT
mkdir -p "$build_dir"

objc_flags="$(gnustep-config --objc-flags) -std=gnu11 -Wall -Wextra -Wno-expansion-to-defined -Werror"
base_libs="$(gnustep-config --base-libs) -lvterm -lutil"
gui_libs="$(gnustep-config --gui-libs) -lvterm -lutil"
gcc $objc_flags -Wno-unused-parameter -c "$repo_dir/terminal/LTComponents.m" -o "$build_dir/LTComponents.o"
gui_libs="$build_dir/LTComponents.o $gui_libs"

echo "=== [1/5] Building and running LTSession headless engine tests ==="
gcc $objc_flags \
    "$repo_dir/terminal/LTSession.m" \
    "$repo_dir/terminal/tests/test_session.m" \
    $base_libs \
    -o "$build_dir/test_session"

"$build_dir/test_session"

echo "=== [2/5] Building and running LTTerminalView AppKit tests under Xvfb ==="
gcc $objc_flags \
    "$repo_dir/terminal/LTSession.m" \
    "$repo_dir/terminal/LTTerminalView.m" \
    "$repo_dir/terminal/LTSessionStore.m" \
    "$repo_dir/terminal/tests/test_view.m" \
    $gui_libs \
    -o "$build_dir/test_view"

xvfb-run -a "$build_dir/test_view"

echo "=== [3/5] Building and running LTWindow status indicator tests under Xvfb ==="
gcc $objc_flags -Wno-unused-parameter -I"$repo_dir/terminal" \
    "$repo_dir/terminal/LTSession.m" \
    "$repo_dir/terminal/LTTerminalView.m" \
    "$repo_dir/terminal/LTSessionStore.m" \
    "$repo_dir/terminal/LTManager.m" \
    "$repo_dir/terminal/LTWorkspace.m" \
    "$repo_dir/terminal/LTWindow.m" \
    "$repo_dir/terminal/tests/test_window.m" \
    $gui_libs \
    -o "$build_dir/test_window"

xvfb-run -a "$build_dir/test_window"

echo "=== [4/5] Building and running TUI input conformance tests under Xvfb ==="
gcc $objc_flags \
    "$repo_dir/terminal/LTSession.m" \
    "$repo_dir/terminal/LTTerminalView.m" \
    "$repo_dir/terminal/LTSessionStore.m" \
    "$repo_dir/terminal/tests/test_conformance.m" \
    $gui_libs \
    -o "$build_dir/test_conformance"

xvfb-run -a "$build_dir/test_conformance"
echo "=== [5/5] Building and running assistant bridge tests ==="
gcc $objc_flags $(pkg-config --cflags gio-2.0) -Wno-unused-parameter \
    "$repo_dir/terminal/LTSession.m" \
    "$repo_dir/terminal/LTTerminalView.m" \
    "$repo_dir/terminal/LTSessionStore.m" \
    "$repo_dir/terminal/LTBridge.m" \
    "$repo_dir/terminal/tests/test_bridge.m" \
    $gui_libs $(pkg-config --libs gio-2.0) \
    -o "$build_dir/test_bridge"

xvfb-run -a "$build_dir/test_bridge" "$repo_dir/terminal/tests/redaction.json"
bash "$repo_dir/terminal/tests/run_store_tests.sh"
echo "=== All LumenStep Terminal tests PASSED ==="
