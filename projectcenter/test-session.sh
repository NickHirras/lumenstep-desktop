# SPDX-License-Identifier: GPL-2.0-or-later
# The pointer, keyboard, checks and app launcher that the session tests share.
# shellcheck shell=bash disable=SC2034
done_steps=()

fail() { echo "FAIL: $*"; grim /out/failure.png || true; exit 1; }
pass() { echo "ok: $*"; done_steps+=("$*"); }
wait_for() { # seconds, description, command…
    local tries=$(( $1 * 5 )) what=$2; shift 2
    for ((; tries; tries--)); do "$@" >/dev/null 2>&1 && return; sleep .2; done
    fail "timed out waiting for $what"
}
gone() { ! pgrep -x "$1" >/dev/null; }
window() { wlrctl toplevel list | grep -qF "$1"; }
key() { # ctrl r, ctrl+shift F, Return
    case $1 in
        ctrl) wtype -M ctrl -k "$2" -m ctrl ;;
        ctrl+shift) wtype -M ctrl -M shift -k "$2" -m shift -m ctrl ;;
        *) wtype -k "$1" ;;
    esac
    sleep .25
}
click() { for step in "$1 $2" down up; do echo "$step" >&3; sleep .08; done; sleep .35; }
shot() { sleep "${2:-.4}"; grim -g "${3:-160,108 1280x820}" "/out/$1.png"; } # name, delay, area
start() { bash /src/projectcenter/start "$@" >>/out/projectcenter.log 2>&1 & pc_pid=$!; }

mkfifo /tmp/pointer
python3 /desktop/pointer.py </tmp/pointer &
exec 3>/tmp/pointer
: >/out/projectcenter.log

quit_app() {
    key ctrl q
    wait_for 10 "ProjectCenter to quit" gone ProjectCenter
    wait "$pc_pid" || fail "ProjectCenter did not exit cleanly"
}
finish() { # what passed
    if grep -aE "Uncaught|exception|has no " /out/projectcenter.log; then fail "ProjectCenter logged an error"; fi
    printf '%s passed:\n' "$1" >/out/passed
    printf '  - %s\n' "${done_steps[@]}" >>/out/passed
}
