#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Run in the test image. Only Weston uses Xvfb for a virtual monitor and input devices.
set -euo pipefail
export HOME=/tmp XDG_RUNTIME_DIR=/tmp/runtime WAYLAND_DISPLAY=lumen-test
mkdir -m700 "$XDG_RUNTIME_DIR"
(
    cd /tmp/gnustep-back-0.32.0
    gcc $(gnustep-config --objc-flags) -std=gnu11 -UNDEBUG -IHeaders -I. $(pkg-config --cflags cairo) \
        -ISource/wayland -o /tmp/scroll-test /tests/scroll-test.m Source/libgnustep-wayland-*.bundle/libgnustep-wayland-??? \
        $(gnustep-config --gui-libs)
    /tmp/scroll-test
    LUMEN_REDUCED_MOTION=1 /tmp/scroll-test
    gcc $(gnustep-config --objc-flags) -std=gnu11 -UNDEBUG -IHeaders -I. $(pkg-config --cflags cairo) \
        -o /tmp/keyboard-test /tests/keyboard-test.m Source/libgnustep-wayland-*.bundle/libgnustep-wayland-??? \
        $(gnustep-config --gui-libs) -lxkbcommon
    /tmp/keyboard-test
    gcc $(gnustep-config --objc-flags) -std=gnu11 -UNDEBUG -IHeaders -I. $(pkg-config --cflags cairo) \
        -o /tmp/seat-test /tests/seat-test.m Source/libgnustep-wayland-*.bundle/libgnustep-wayland-??? \
        $(gnustep-config --gui-libs) -lwayland-client -lwayland-server
    /tmp/seat-test
    gcc $(gnustep-config --objc-flags) -std=gnu11 -UNDEBUG -IHeaders -I. $(pkg-config --cflags cairo) \
        -o /tmp/cursor-test /tests/cursor-test.m Source/libgnustep-wayland-*.bundle/libgnustep-wayland-??? \
        $(gnustep-config --gui-libs) -lwayland-client -lwayland-server
    /tmp/cursor-test
    xml=/usr/share/wayland-protocols/stable/tablet/tablet-v2.xml
    wayland-scanner server-header "$xml" /tmp/tablet-server.h
    gcc -std=gnu11 -c Source/wayland/tablet-code.c -o /tmp/tablet-code.o
    gcc $(gnustep-config --objc-flags) -std=gnu11 -UNDEBUG -IHeaders -I. -I/tmp -ISource/wayland $(pkg-config --cflags cairo) \
        -o /tmp/touch-test /tests/touch-test.m /tmp/tablet-code.o Source/libgnustep-wayland-*.bundle/libgnustep-wayland-??? \
        $(gnustep-config --gui-libs) -lwayland-client -lwayland-server -lwayland-cursor
    /tmp/touch-test
    gcc $(gnustep-config --objc-flags) -std=gnu11 -UNDEBUG -IHeaders -ISource/wayland $(pkg-config --cflags cairo) \
        -o /tmp/text-input-test /tests/text-input-test.m $(gnustep-config --gui-libs) -lwayland-client -lxkbcommon
    /tmp/text-input-test
    xml=/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml
    wayland-scanner server-header "$xml" /tmp/xdg-shell-server.h
    wayland-scanner private-code "$xml" /tmp/xdg-shell-code.c
    gcc -std=gnu11 -c /tmp/xdg-shell-code.c -o /tmp/xdg-shell-code.o
    gcc $(gnustep-config --objc-flags) -std=gnu11 -UNDEBUG -IHeaders -I. -I/tmp $(pkg-config --cflags cairo) \
        -o /tmp/popup-test /tests/popup-test.m /tmp/xdg-shell-code.o Source/libgnustep-wayland-*.bundle/libgnustep-wayland-??? \
        $(gnustep-config --gui-libs) -lwayland-client -lwayland-server
    /tmp/popup-test
    xml=/usr/share/wayland-protocols/stable/viewporter/viewporter.xml
    wayland-scanner client-header "$xml" /tmp/viewporter-client.h
    wayland-scanner server-header "$xml" /tmp/viewporter-server.h
    wayland-scanner private-code "$xml" /tmp/viewporter-code.c
    gcc -std=gnu11 -c /tmp/viewporter-code.c -o /tmp/viewporter-code.o
    gcc $(gnustep-config --objc-flags) -std=gnu11 -UNDEBUG -IHeaders -I. -I/tmp $(pkg-config --cflags cairo) \
        -o /tmp/frame-test /tests/frame-test.m /tmp/viewporter-code.o Source/libgnustep-wayland-*.bundle/libgnustep-wayland-??? \
        $(gnustep-config --gui-libs) $(pkg-config --libs cairo) -lwayland-client -lwayland-server
    /tmp/frame-test
    gcc $(gnustep-config --objc-flags) -ITools /tests/test-pasteboard.m -o /tmp/test-pasteboard \
        $(gnustep-config --gui-libs) -lwayland-client
    /tmp/test-pasteboard
    gcc $(gnustep-config --objc-flags) -std=gnu11 /tests/scroll-live.m -o /tmp/scroll-live $(gnustep-config --gui-libs)
    gcc $(gnustep-config --objc-flags) -std=gnu11 /tests/clip-test.m -o /tmp/clip-test $(gnustep-config --gui-libs)
    gcc $(gnustep-config --objc-flags) -std=gnu11 /tests/glyphs-test.m -o /tmp/glyphs-test $(gnustep-config --gui-libs)
)
weston --backend=x11 --renderer=pixman --width=1440 --height=960 \
    --socket="$WAYLAND_DISPLAY" --idle-time=0 --no-config >/out/weston.log 2>&1 &
server=$!
trap 'kill "${client:-}" "$server" 2>/dev/null || true' EXIT
for i in {1..100}; do
    [[ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ]] && break
    kill -0 "$server" || { tail /out/weston.log; exit 1; }
    sleep .05
done
# A slow computer answers late. Wait for a line in a log, or fail and name it.
seen() {
    local i
    for i in {1..100}; do grep -q "$1" "$2" && return; sleep .1; done
    echo "Never reported in $2: $1"; return 1
}
env -u DISPLAY /tmp/clip-test -GSBackend libgnustep-wayland -GSSuppressAppIcon YES
# Ubuntu enables LCD RGB subpixel antialiasing by default, which colors the
# edges of monochrome text. Disable subpixel RGB while checking color emoji
# versus monochrome outline fallback.
cat >/tmp/glyphs-fonts.conf <<'FONTS'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <include ignore_missing="yes">/etc/fonts/fonts.conf</include>
  <match target="font">
    <edit name="rgba" mode="assign"><const>none</const></edit>
  </match>
</fontconfig>
FONTS
env -u DISPLAY FONTCONFIG_FILE=/tmp/glyphs-fonts.conf /tmp/glyphs-test /out/glyphs.png -GSBackend libgnustep-wayland -GSSuppressAppIcon YES
# A real wheel through Weston: one event per notch, counted once, whatever the
# compositor's axis calibration. Weston omits axis_source and sends discrete steps.
env -u DISPLAY WAYLAND_DEBUG=client /tmp/scroll-live -GSBackend libgnustep-wayland -GSSuppressAppIcon YES \
    >/out/scroll-live.log 2>/out/scroll-live.err &
probe=$!
seen '^ready' /out/scroll-live.log
sleep 1
xdotool mousemove 700 500 sleep .3 click 5 sleep .2 click 5 sleep .2 click 4 sleep .2 click --repeat 4 --delay 3 5
for i in {1..50}; do [[ $(grep -c '^scroll ' /out/scroll-live.log) -ge 7 ]] && break; sleep .1; done
sleep .5 # Any wheel event counted twice would follow by now.
kill "$probe"
grep -c '^scroll ' /out/scroll-live.log | grep -qx 7
grep -q 'axis_discrete' /out/scroll-live.err
[[ $(grep -c '^scroll dx=0 dy=-1 wheel=1 source=1 detents=-1$' /out/scroll-live.log) == 6 ]]
[[ $(grep -c '^scroll dx=0 dy=1 wheel=1 source=1 detents=1$' /out/scroll-live.log) == 1 ]]
env -u DISPLAY WAYLAND_DEBUG=client LUMEN_TEST=1 /work/build/Gallery.app/Gallery \
    -GSBackend libgnustep-wayland -GSSuppressAppIcon YES >/out/client.log 2>&1 &
client=$!
for i in {1..100}; do
    if grep -q 'Page 0 Lumen' /out/client.log && grep -q 'wl_pointer.*enter(' /out/client.log; then break; fi
    kill -0 "$client" || { tail /out/client.log; exit 1; }
    sleep .1
done
grep -q 'Page 0 Lumen' /out/client.log
grep -q 'get_toplevel' /out/client.log
grep -q 'attach(wl_buffer' /out/client.log
sleep .5
kill -0 "$client"
import -window root /out/gallery.png
# Weston positions the window. Use the initial Wayland enter event to translate
# the virtual pointer from monitor coordinates into the decorated window.
read -r px py < <(sed -nE 's/.*wl_pointer.*enter\([^,]*, wl_surface#[0-9]+, ([0-9]+)\.[0-9]+, ([0-9]+)\.[0-9]+\).*/\1 \2/p' /out/client.log | tail -1)
eval "$(xdotool getmouselocation --shell)"
left=$((X-px))
top=$((Y-py+23))
click() {
    xdotool mousemove "$((left+$1))" "$((top+$2))" sleep .1 mousedown 1 sleep .1 mouseup 1 sleep .35
}
click 340 198
click 841 224
xdotool key End type " Demo"
sleep .35
click 93 164
seen 'Pressed Primary' /out/client.log
seen 'Edited name' /out/client.log
seen 'Page 1 Lumen' /out/client.log
import -window root /out/buttons.png
echo 'Lumen rendered a Wayland window and handled typing, button and sidebar clicks.'
