# SPDX-License-Identifier: GPL-2.0-or-later
# The pointer, keyboard, checks and app launcher that the session tests share.
# shellcheck shell=bash disable=SC2034
unset DISPLAY
export PATH=/opt/lumen:$PATH
mkdir -p /out/shots; : >/out/result
gpbs --no-fork >/dev/null 2>&1 &
wlr-randr --output HEADLESS-1 --custom-mode 1600x1000; sleep 1
mkfifo /tmp/pointer
python3 -u /stage/pointer.py </tmp/pointer & exec 7>/tmp/pointer

p() { echo "$@" >&7; sleep "${D:-.12}"; }
click() { p "$1" "$2"; p down; p up; sleep .4; }
double() { p "$1" "$2"; D=.04; p down; p up; p down; p up; D=.12; sleep .5; }
drag() {
    local i
    p "$1" "$2"; p down
    for i in 1 2 3 4 5 6 7 8; do p $(($1+($3-$1)*i/8)) $(($2+($4-$2)*i/8)); done
    sleep .3; p up; sleep .6
}
shot() { sleep "${2:-.7}"; grim "/out/shots/$1.png"; }
key() { wtype -M ctrl -s 60 -k "$1" -s 60 -m ctrl; }
check() { # description, command...
    local what=$1; shift
    if "$@" >/dev/null 2>&1; then echo "ok   $what" >>/out/result; else echo "FAIL $what" >>/out/result; failed=1; fi
}
titled() { wlrctl toplevel list | grep -qF "$1"; }
start() {
    bash /stage/start "$@" >>/out/gorm.log 2>&1 & gorm=$!
    for _ in {1..60}; do titled '— Interface Builder' && break; sleep .25; done
    sleep 2
}
stop() { kill "$gorm" 2>/dev/null; wait "$gorm" 2>/dev/null; sleep .5; }
bridge() { # method, arguments...
    gdbus call --session --dest org.lumenstep.gorm --object-path /org/lumenstep/gorm --method "org.lumenstep.MCP.$1" "${@:2}"
}
answers() { local want=$1; shift; bridge "$@" | grep -qF "$want"; }
failed=
