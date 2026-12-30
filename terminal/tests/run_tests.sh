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

echo "=== [1/6] Building and running LTSession headless engine tests ==="
gcc $objc_flags \
    "$repo_dir/terminal/LTSession.m" \
    "$repo_dir/terminal/tests/test_session.m" \
    $base_libs \
    -o "$build_dir/test_session"

"$build_dir/test_session"

echo "=== [2/6] Building and running LTTerminalView AppKit tests under Xvfb ==="
gcc $objc_flags \
    "$repo_dir/terminal/LTSession.m" \
    "$repo_dir/terminal/LTTerminalView.m" \
    "$repo_dir/terminal/LTSessionStore.m" \
    "$repo_dir/terminal/tests/test_view.m" \
    $gui_libs \
    -o "$build_dir/test_view"

xvfb-run -a "$build_dir/test_view"

echo "=== [3/6] Building and running LTWindow status indicator tests under Xvfb ==="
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

echo "=== [4/6] Building and running TUI input conformance tests under Xvfb ==="
gcc $objc_flags \
    "$repo_dir/terminal/LTSession.m" \
    "$repo_dir/terminal/LTTerminalView.m" \
    "$repo_dir/terminal/LTSessionStore.m" \
    "$repo_dir/terminal/tests/test_conformance.m" \
    $gui_libs \
    -o "$build_dir/test_conformance"

xvfb-run -a "$build_dir/test_conformance"
echo "=== [5/6] Building and running assistant bridge tests ==="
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

echo "=== [6/6] Building the app and running Show in Terminal tests ==="
ln -s "$repo_dir/terminal" "$repo_dir/kit" "$build_dir"
(cd "$build_dir" && bash terminal/build.sh)
mkdir -m 700 "$build_dir/home" "$build_dir/run"
# A bus, a home and a session server of its own. It leaves nothing of them behind.
HOME="$build_dir/home" XDG_RUNTIME_DIR="$build_dir/run" LUMEN_RUN="$build_dir/run" TMUX_TMPDIR="$build_dir/run" \
    SHOW_TTY_LOG="$build_dir/show-tty.log" timeout 240 xvfb-run -a dbus-run-session -- \
    python3 -B "$repo_dir/terminal/tests/test_show_tty.py" "$build_dir/build/terminal/LumenTerminal.app/LumenTerminal" || {
        tail -n 40 "$build_dir/show-tty.log" >&2
        exit 1
    }
echo "=== All LumenStep Terminal tests PASSED ==="
