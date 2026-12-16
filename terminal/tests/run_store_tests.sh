#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Run in the disposable Terminal image with --init and --network none.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
export TMUX_TMPDIR="$build"
mkdir "$build/space %7C|quote' Ο"
gcc $(gnustep-config --objc-flags) -std=gnu11 -Wextra -Wno-expansion-to-defined -Werror \
  "$src/LTSession.m" "$src/LTSessionStore.m" "$src/tests/test_store.m" \
  $(gnustep-config --base-libs) -lvterm -lutil -o "$build/test-store"
"$build/test-store" "$build/space %7C|quote' Ο"

# Explicit opt-in for a disposable, network-isolated image with openssh-server.
# All keys, the test account, and the loopback daemon exist in the container only.
if [[ ${LUMEN_TEST_STORE_SSH:-} = 1 ]]; then
    test -f /run/.containerenv
    test "$(ls /sys/class/net)" = lo
    test "$(id -u)" = 0
    useradd -m -s /bin/bash -p '*' lt-test
    chmod 755 "$build"
    mkdir -p /run/sshd /home/lt-test/.ssh
    ssh-keygen -q -t ed25519 -N '' -f "$build/host"
    ssh-keygen -q -t ed25519 -N '' -f /home/lt-test/.ssh/id_ed25519
    cp /home/lt-test/.ssh/{id_ed25519.pub,authorized_keys}
    echo "127.0.0.1 $(cat "$build/host.pub")" >/home/lt-test/.ssh/known_hosts
    chown -R lt-test:lt-test /home/lt-test/.ssh
    /usr/sbin/sshd -f /dev/null -h "$build/host" -o ListenAddress=127.0.0.1 \
        -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
        -o PidFile="$build/sshd.pid"
    trap 'kill "$(cat "$build/sshd.pid")"; rm -rf "$build"' EXIT
    runuser -u lt-test -- "$build/test-store" "$build/space %7C|quote' Ο" 127.0.0.1
fi
