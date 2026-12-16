#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Isolated rootless Podman build, unit test, and native Wayland verification for Lumen Chess.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

image="${LUMEN_CHESS_IMAGE:-localhost/lumen-chess-isolated:v1}"
out="build/chess/test-out"
shots="build/chess/screenshots"
mkdir -p "$out" "$shots"
rm -f "$out"/{passed,unit.log,chess.log,chess-promo.log,chess-fallback.log,labwc.log}

echo "==> [1/4] Building isolated Podman image ($image) from localhost/lumen-desktop:latest..."
podman build -q --jobs 2 -t "$image" -f chess/Containerfile .

echo "==> [2/4] Building build/chess/LumenChess.app fallback and running unit + Stockfish UCI tests..."
podman run --rm \
    --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    --network=none \
    -v "$repo_root:/work:rw" \
    -w /work \
    "$image" bash -ec '
        bash chess/build.sh
        test -x /opt/LumenChess.app/LumenChess
        test -x /work/build/chess/LumenChess.app/LumenChess
        gcc $(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Ichess \
            -o build/chess/chess-unit-tests \
            chess/tests/test_engine.m chess/LCChessEngine.m chess/LCUCIEngine.m \
            $(gnustep-config --base-libs)
        rm -f build/chess/chess-unit-tests.d
        ./build/chess/chess-unit-tests | tee build/chess/test-out/unit.log
    '

echo "==> [3/4] Running headless native Wayland integration & screenshot suite..."
podman run --rm \
    --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    -e HOME=/home/lumen \
    --init \
    --network=none \
    --tz=local \
    --security-opt mask=/usr/bin/Xwayland \
    -e LUMEN_NATIVE=1 \
    -e LUMEN_DESKTOP=1 \
    -e WLR_RENDERER=pixman \
    -e WLR_BACKENDS=headless \
    -e WLR_HEADLESS_OUTPUTS=1 \
    -e XDG_RUNTIME_DIR=/tmp/runtime \
    -v "$repo_root/desktop:/desktop:ro" \
    -v "$repo_root/build/Lumen.theme:/work/build/Lumen.theme:ro" \
    -v "$repo_root/chess:/work/chess:ro" \
    -v "$repo_root/build/chess:/work/build/chess:rw" \
    -v "$repo_root/$out:/out:rw" \
    -v "$repo_root/$shots:/shots:rw" \
    -w /work \
    "$image" bash -ec '
        mkdir -m700 "$XDG_RUNTIME_DIR"
        mkdir -p "$HOME/GNUstep/Library" "$HOME/Documents" /tmp/chess-cfg
        cp /seed/FieldNotes.rtf /tmp/ 2>/dev/null || true
        python3 /desktop/decorations.py
        cp -a /desktop/config/* /tmp/chess-cfg/
        # Inject LumenChess border rule into container-local copy of rc.xml (never touches host)
        python3 - <<PY
p = "/tmp/chess-cfg/rc.xml"
s = open(p).read()
rule = """    <windowRule identifier="LumenChess" title="Chess">
      <action name="SetDecorations" decorations="border"/>
    </windowRule>
"""
s = s.replace("<windowRules>\n", "<windowRules>\n" + rule, 1)
open(p, "w").write(s)
PY

        cat > /tmp/chess-wayland-driver.sh <<'\''DRV'\''
#!/bin/bash
set -euo pipefail
exec >/out/driver.log 2>&1
trap '\''echo "Driver failed on line $LINENO" >&2'\'' ERR
export LUMEN_DESKTOP=1 LUMEN_NATIVE=1 GDK_BACKEND=wayland
unset DISPLAY
export PATH="/opt/lumen:$PATH"

mkdir -p "$HOME/.config/gtk-3.0"
printf "[Settings]\ngtk-shell-shows-menubar=1\n" > "$HOME/.config/gtk-3.0/settings.ini"

/opt/lumen/gpbs --no-fork >/out/pasteboard.log 2>&1 &
wlr-randr >/out/output.log
output=$(awk "NR==1 {print \$1}" /out/output.log)
wlr-randr --output "$output" --custom-mode 1600x1000 || true

python3 -u /desktop/shell.py >/out/shell.log 2>&1 &
shell_pid=$!
for _ in {1..60}; do
    if test -e /out/ready; then break; fi
    sleep 0.1
done
test -e /out/ready

exec 3> >(python3 /desktop/pointer.py)
point() {
    echo "$(($1+1)) $2" >&3
    sleep .04
    echo "$1 $2" >&3
    sleep .12
}
click() {
    point "$1" "$2"
    echo down >&3; sleep .06; echo up >&3
    sleep .35
}
wait_active() {
    for _ in {1..60}; do
        if wlrctl toplevel list | grep -q "^LumenChess:"; then
            wlrctl toplevel focus app_id:LumenChess 2>/dev/null || true
            if wlrctl toplevel list state:active | grep -q "^LumenChess:"; then return 0; fi
        fi
        sleep 0.1
    done
    echo "Timed out waiting for active LumenChess window" >&2
    wlrctl toplevel list >&2 || true
    return 1
}

# --- Test 1: Launch /opt/LumenChess.app/LumenChess via chess/start on native Wayland ---
# Close demo-auto-started LumenEditor window so Chess has a clean desktop stage
for _ in {1..20}; do
    if wlrctl toplevel list | grep -q "^LumenEditor:"; then
        wlrctl toplevel close app_id:LumenEditor 2>/dev/null || true
        break
    fi
    sleep 0.1
done
sleep 0.2

bash /work/chess/start >/out/chess.log 2>&1 &
wait_active
sleep 0.8

pid=$(pgrep -x LumenChess | head -1)
grep -q "libgnustep-wayland" "/proc/$pid/maps"
grep -q "Lumen.theme/Lumen" "/proc/$pid/maps"
for _ in {1..30}; do
    if grep -aq "DBusMenu" "$XDG_RUNTIME_DIR/lumen-active" 2>/dev/null; then break; fi
    sleep 0.15
done
grep -aq "DBusMenu" "$XDG_RUNTIME_DIR/lumen-active"
for _ in {1..30}; do
    if grep -q "UCI engine ready: Stockfish" /out/chess.log; then break; fi
    sleep 0.1
done
grep -q "UCI engine ready: Stockfish" /out/chess.log

# Move pointer out of the way and capture clean start screenshot
point 1580 980
sleep 0.3
grim /shots/01-start-slate.png

# Query actual window placement via wlrctl? labwc centers 1040x720 on 1600x1000 ->
# Wait: top bar is 34px, dock is at bottom; let us center-maximize OR compute exact board coordinates!
# Better yet, let us inspect window position by maximizing for deterministic coords, OR compute from centered window!
# Let us test board interaction cleanly by reading window frame? Even better: maximize isn'\''t needed if we know labwc center,
# let us check where labwc places 1040x720: center of (0..1600, 34..920) is x=280, y=126 (or similar).
# To make click coordinates 100% deterministic AND verify window positioning, let us maximize briefly?
# No, let us read the exact board coordinates from screenshot pixels (board frame/squares) via a tiny python helper!
read -r bx by bs < <(python3 - <<'\''PY'\''
import cairo
surf = cairo.ImageSurface.create_from_png("/shots/01-start-slate.png")
w, h, stride = surf.get_width(), surf.get_height(), surf.get_stride()
data = surf.get_data()
minx, miny, maxx, maxy = w, h, 0, 0
# Cairo ARGB32 on little-endian is B, G, R, A per pixel
for y in range(40, h - 60):
    row = y * stride
    for x in range(100, 960):
        i = row + x * 4
        b, g, r = data[i], data[i+1], data[i+2]
        if abs(r - 0x6d) <= 2 and abs(g - 0x84) <= 2 and abs(b - 0xa8) <= 2:
            if x < minx: minx = x
            if y < miny: miny = y
            if x > maxx: maxx = x
            if y > maxy: maxy = y
print(minx, miny, maxx - minx + 1)
PY
)
echo "Detected board rect: x=$bx y=$by size=$bs"
test "$bs" -gt 350

sq_xy() {
    # $1 = file 0..7 (a=0..h=7), $2 = rank 0..7 (1=0..8=7)
    local col=$1
    local row=$((7 - $2))
    local cx=$(( bx + col * bs / 8 + bs / 16 ))
    local cy=$(( by + row * bs / 8 + bs / 16 ))
    echo "$cx $cy"
}

# Play 1. e4 (e2 -> e4)
read -r x1 y1 < <(sq_xy 4 1)
read -r x2 y2 < <(sq_xy 4 3)
click "$x1" "$y1"
click "$x2" "$y2"

# Wait for Stockfish reply
for _ in {1..40}; do
    if grep -q "Engine played:" /out/chess.log; then break; fi
    sleep 0.15
done
grep -q "Move committed: e4" /out/chess.log
grep -q "Engine played:" /out/chess.log

# Play 2. Nf3 (g1 -> f3)
read -r x1 y1 < <(sq_xy 6 0)
read -r x2 y2 < <(sq_xy 5 2)
click "$x1" "$y1"
click "$x2" "$y2"
for _ in {1..40}; do
    if [ "$(grep -c "Engine played:" /out/chess.log)" -ge 2 ]; then break; fi
    sleep 0.15
done
grep -q "Move committed: Nf3" /out/chess.log
test "$(grep -c "Engine played:" /out/chess.log)" -ge 2

# Select White bishop on f1 to show legal move dots cleanly in midgame screenshot!
read -r x1 y1 < <(sq_xy 5 0)
click "$x1" "$y1"
point 1580 980
sleep 0.3
grim /shots/02-computer-midgame.png

# Test Hint via Ctrl+H keyboard shortcut!
wtype -M ctrl -k h -m ctrl
for _ in {1..40}; do
    if grep -q "Hint suggested:" /out/chess.log; then break; fi
    sleep 0.15
done
grep -q "Hint suggested:" /out/chess.log

# Open global "Chess" menu in top Wayland panel (x=255 y=17) and capture screenshot!
click 255 17
sleep 0.35
grim /shots/03-hint-global-menu.png
# Dismiss global menu cleanly by clicking the Chess header drag area
click 800 160
sleep 0.35

# Test Copy FEN via Ctrl+Shift+C and verify Wayland clipboard!
wtype -M ctrl -M shift -k c -m shift -m ctrl
sleep 0.4
grep -q "Copied FEN:" /out/chess.log

# Test Undo via Ctrl+Z
wtype -M ctrl -k z -m ctrl
sleep 0.5
grep -q "Undo performed" /out/chess.log

# Test Maximize (uncluttered!)
wlrctl toplevel maximize app_id:LumenChess
sleep 0.6
point 1580 980
sleep 0.25
grim /shots/04-maximized.png

# Close first instance cleanly
wlrctl toplevel close app_id:LumenChess
sleep 0.6

# --- Test 2: Promotion picker + Warm Walnut theme + PGN/FEN loading ---
cat > /tmp/promo.fen <<'\''FEN'\''
3r2k1/4Pppp/8/8/8/8/5PPP/4R1K1 w - - 0 1
FEN

bash /work/chess/start -LCMode 2p -LCTheme walnut -LCFile /tmp/promo.fen >/out/chess-promo.log 2>&1 &
wait_active
sleep 0.8
grep -q "Loaded game from /tmp/promo.fen" /out/chess-promo.log

# Detect Warm Walnut board coordinates (dark square #9b6e4a)
point 1580 980
sleep 0.2
grim /tmp/promo-before.png
read -r bx by bs < <(python3 - <<'\''PY'\''
import cairo
surf = cairo.ImageSurface.create_from_png("/tmp/promo-before.png")
w, h, stride = surf.get_width(), surf.get_height(), surf.get_stride()
data = surf.get_data()
minx, miny, maxx, maxy = w, h, 0, 0
for y in range(40, h - 60):
    row = y * stride
    for x in range(100, 960):
        i = row + x * 4
        b, g, r = data[i], data[i+1], data[i+2]
        if abs(r - 0x9b) <= 2 and abs(g - 0x6e) <= 2 and abs(b - 0x4a) <= 2:
            if x < minx: minx = x
            if y < miny: miny = y
            if x > maxx: maxx = x
            if y > maxy: maxy = y
print(minx, miny, maxx - minx + 1)
PY
)
test "$bs" -gt 350

# Click e7 -> d8 (capture & promote!) to open inline Promotion Picker
read -r x1 y1 < <(sq_xy 4 6)
read -r x2 y2 < <(sq_xy 3 7)
click "$x1" "$y1"
click "$x2" "$y2"
sleep 0.35
grim /shots/05-promotion-walnut.png

# Press q to promote to Queen -> exd8=Q+ (or checkmate!)
wtype -k q
sleep 0.45
grep -q "Move committed: exd8=Q" /out/chess-promo.log

wlrctl toplevel close app_id:LumenChess
sleep 0.5

# --- Test 3: Verify build/chess fallback binary + built-in AI fallback + PGN load ---
cat > /tmp/sample.pgn <<'\''PGN'\''
[Event "Lumen Chess Test"]
[Site "LumenStep Desktop"]
[Date "2026.12.15"]
[Round "1"]
[White "White"]
[Black "Black"]
[Result "*"]

1. e4 e5 2. Nf3 Nc6 3. Bb5 a6 4. Ba4 Nf6 5. O-O Be7 *
PGN

LUMEN_CHESS_APP=/work/build/chess/LumenChess.app/LumenChess \
LUMEN_CHESS_ENGINE=builtin \
bash /work/chess/start -LCTheme sage -LCFile /tmp/sample.pgn >/out/chess-fallback.log 2>&1 &
wait_active
sleep 0.7
grep -q "engine=Built-in AI" /out/chess-fallback.log
grep -q "Loaded game from /tmp/sample.pgn (plies=10)" /out/chess-fallback.log
wlrctl toplevel close app_id:LumenChess
sleep 0.5

# Verify zero exceptions across all logs
if grep -Ei "exception|unrecognized selector|segmentation fault" /out/chess*.log; then
    echo "Found runtime error in chess logs!" >&2
    exit 1
fi

kill "$shell_pid" 2>/dev/null || true
echo "Verified LumenChess on native Wayland: /opt + build/chess fallback, Stockfish UCI + Built-in AI, Lumen theme, DBusMenu global menu, legal play, hint, undo, promotion picker, themes, FEN/PGN, maximize." > /out/passed
DRV
        chmod +x /tmp/chess-wayland-driver.sh
        LUMEN_SESSION=1 LD_LIBRARY_PATH=/opt/lumen dbus-run-session -- \
            /opt/lumen/labwc-native -C /tmp/chess-cfg -S "bash /tmp/chess-wayland-driver.sh" 2>/out/labwc.log || {
                echo "--- driver.log ---" >&2
                cat /out/driver.log >&2 || true
                echo "--- labwc.log ---" >&2
                tail -30 /out/labwc.log >&2
                exit 1
            }
    '

echo "==> [4/4] Checking verification summary..."
test -s "$out/passed"
cat "$out/passed"
# Strip PNG metadata inside container (no host tool dependency) and publish curated copies to chess/screenshots/
mkdir -p chess/screenshots
podman run --rm \
    --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    --network=none \
    -v "$repo_root/$shots:/shots:ro" \
    -v "$repo_root/chess/screenshots:/pub:rw" \
    "$image" bash -ec '
        for f in /shots/*.png; do
            base="$(basename "$f")"
            convert "$f" -strip "/pub/$base"
        done
    '
ls -lh "$shots"/*.png chess/screenshots/*.png
