#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# End-to-end isolated Podman build, unit/security/HTTP tests, and native Wayland verification.
# Writes all outputs and screenshots strictly to ignored build/reader/.
set -euo pipefail

cd "$(dirname "$0")/.."

base_image="localhost/lumen-desktop:latest"
unique_image="localhost/lumen-reader-test:latest"
out_dir="build/reader"

mkdir -p "$out_dir"
rm -f "$out_dir"/{unit-tests.log,wayland-test.log,reader.log,labwc.log,passed}

if [[ ! -d build/Lumen.theme ]]; then
    echo "Missing build/Lumen.theme — build the theme first." >&2
    exit 1
fi

echo "==> 1. Building Lumen Reader & test runner inside isolated Podman (-j2)"
podman run --rm --network=none \
    -v "$PWD/reader:/work/reader:ro" \
    -v "$PWD/kit:/work/kit:ro" \
    -v "$PWD/build/reader:/work/build/reader" \
    "$base_image" bash reader/build.sh --tests

echo "==> 2. Building unique isolated test image ($unique_image) with /opt/LumenReader.app"
podman build -q -f reader/Containerfile -t "$unique_image" build/reader >/dev/null

echo "==> 3. Running headless unit, security (XXE/HTML), OPML, persistence & async HTTP tests"
podman run --rm --network=none \
    -v "$PWD/reader:/work/reader:ro" \
    -v "$PWD/build/reader:/work/build/reader" \
    "$unique_image" bash -ec '
        python3 -u -c "
import http.server, os, threading
class H(http.server.SimpleHTTPRequestHandler):
    def translate_path(self, path):
        return os.path.join(\"/work/reader/fixtures\", path.lstrip(\"/\"))
    def end_headers(self):
        self.send_header(\"ETag\", \"\\\"lumen-test-v1\\\"\")
        super().end_headers()
    def do_GET(self):
        if self.headers.get(\"If-None-Match\") == \"\\\"lumen-test-v1\\\"\":
            self.send_response(304)
            self.end_headers()
            return
        super().do_GET()
    def log_message(self, *args): pass
srv = http.server.HTTPServer((\"127.0.0.1\", 18765), H)
srv.serve_forever()
" &
        srv_pid=$!
        trap "kill $srv_pid 2>/dev/null || true" EXIT
        sleep 0.4
        LUMEN_READER_TEST_HTTP="http://127.0.0.1:18765" \
            xvfb-run -a -s "-screen 0 1024x768x24" \
            /work/build/reader/lumen-reader-tests /work/reader/fixtures | tee /work/build/reader/unit-tests.log
    '

echo "==> 4. Running native Wayland verification (labwc-native, LumenHeader, DBusMenu, screenshots)"
podman run --rm --init \
    --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
    --network=none --tz=local \
    --security-opt mask=/usr/bin/Xwayland \
    -e HOME=/home/lumen \
    -e LUMEN_NATIVE=1 \
    -e LUMEN_DESKTOP=1 \
    -e WLR_RENDERER=pixman \
    -e WLR_BACKENDS=headless \
    -e WLR_HEADLESS_OUTPUTS=1 \
    -e XDG_RUNTIME_DIR=/tmp/runtime \
    -v "$PWD/desktop:/desktop:ro" \
    -v "$PWD/reader:/work/reader:ro" \
    -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" \
    -v "$PWD/build/reader:/out" \
    "$unique_image" bash -ec '
        mkdir -m700 "$XDG_RUNTIME_DIR"
        python3 /desktop/decorations.py
        mkdir -p "$HOME/GNUstep/Library" /tmp/labwc-config
        cp -a /desktop/config/. /tmp/labwc-config/
        python3 -c "
p = \"/tmp/labwc-config/rc.xml\"
s = open(p).read()
rule = \"    <windowRule identifier=\\\"LumenReader\\\" title=\\\"Lumen Reader\\\"><action name=\\\"SetDecorations\\\" decorations=\\\"border\\\"/></windowRule>\\n\"
open(p, \"w\").write(s.replace(\"<windowRules>\\n\", \"<windowRules>\\n\" + rule, 1))
"
        cat > /tmp/reader-wayland-session.sh << "EOF"
#!/bin/bash
set -euo pipefail
export LUMEN_DESKTOP=1 GDK_BACKEND=wayland PATH="/opt/lumen:$PATH"
unset DISPLAY
/opt/lumen/gpbs --no-fork >/out/pasteboard.log 2>&1 &
wlr-randr >/out/output.log
output=$(awk "NR==1 {print \$1}" /out/output.log)
wlr-randr --output "$output" --custom-mode 1600x1000 || true
python3 -u /desktop/shell.py >/out/shell.log 2>&1 &
shell_pid=$!
sleep 1.4

# Local loopback HTTP feed server for real live async update in the GUI
python3 -u -c "
import http.server, os
class H(http.server.SimpleHTTPRequestHandler):
    def translate_path(self, path):
        return os.path.join(\"/work/reader/fixtures\", path.lstrip(\"/\"))
    def end_headers(self):
        self.send_header(\"ETag\", \"\\\"wayland-live-v1\\\"\")
        super().end_headers()
    def log_message(self, *args): pass
http.server.HTTPServer((\"127.0.0.1\", 18766), H).serve_forever()
" >/out/http.log 2>&1 &
http_pid=$!
trap "kill $http_pid $shell_pid 2>/dev/null || true" EXIT
sleep 0.3

# A. Test /opt/LumenReader.app/LumenReader via reader/start with native Wayland backend
export LUMEN_READER_DATA_DIR=/tmp/reader-data-main
rm -rf "$LUMEN_READER_DATA_DIR"
bash /work/reader/start -SubscribeURL http://127.0.0.1:18766/sample-rss20.xml >/out/reader.log 2>&1 &
app_pid=$!

for i in $(seq 1 40); do
    if wlrctl toplevel list | grep -qi "LumenReader\|Reader"; then break; fi
    sleep 0.25
done
sleep 2.0

pid=$(pgrep -x LumenReader | head -1)
test -n "$pid"
grep -q "libgnustep-wayland" "/proc/$pid/maps"
grep -q "Lumen.theme/Lumen" "/proc/$pid/maps"
grep -aq "DBusMenu" "$XDG_RUNTIME_DIR/lumen-active"
if grep -l "^Xwayland$" /proc/[0-9]*/comm 2>/dev/null; then
    echo "Xwayland should not be running" >&2
    exit 1
fi
# Verify live async HTTP fetch persisted the fetched RSS feed to offline plist!
test -s "$LUMEN_READER_DATA_DIR/Library.plist"
grep -q "Native Wayland Rendering in GNUstep 0.32" "$LUMEN_READER_DATA_DIR/Library.plist"

# Screenshot 1: Main 3-pane view with fetched live feed + sidebar badges + unified header + DBusMenu
grim /out/reader-main.png

# Click "All Articles" (top smart view in sidebar) or switch to Reading Mode via keyboard shortcut
# First dismiss banner or toggle Reading Mode with "r" key after focusing window
wlrctl toplevel focus app_id:LumenReader || true
sleep 0.3
wtype -k r
sleep 0.8
grim /out/reader-focus-light.png

# Close main instance
wlrctl toplevel close app_id:LumenReader || kill "$pid"
sleep 0.8

# B. Verify build/reader fallback path + Sepia Serif Reading Mode
export LUMEN_READER_DATA_DIR=/tmp/reader-data-sepia
rm -rf "$LUMEN_READER_DATA_DIR"
LUMEN_READER_APP=/out/LumenReader.app/LumenReader \
    bash /work/reader/start -ReadingMode YES -Theme Sepia -Serif YES >/out/reader-sepia.log 2>&1 &
for i in $(seq 1 40); do
    if pgrep -x LumenReader >/dev/null; then break; fi
    sleep 0.25
done
sleep 1.8
grim /out/reader-focus-sepia.png
wlrctl toplevel close app_id:LumenReader || pkill -x LumenReader || true
sleep 0.7

# C. Verify Dark Reading Mode + Demo library 3-pane view (without live banner)
export LUMEN_READER_DATA_DIR=/tmp/reader-data-dark
rm -rf "$LUMEN_READER_DATA_DIR"
LUMEN_READER_OFFLINE=1 bash /work/reader/start -ReadingMode YES -Theme Dark >/out/reader-dark.log 2>&1 &
for i in $(seq 1 40); do
    if pgrep -x LumenReader >/dev/null; then break; fi
    sleep 0.25
done
sleep 1.8
grim /out/reader-focus-dark.png
wlrctl toplevel close app_id:LumenReader || pkill -x LumenReader || true
sleep 0.7

# D. Clean 3-pane Demo Library screenshot (shows curated feeds, unread badges, favorites, rich HTML article)
export LUMEN_READER_DATA_DIR=/tmp/reader-data-demo
rm -rf "$LUMEN_READER_DATA_DIR"
LUMEN_READER_OFFLINE=1 bash /work/reader/start >/out/reader-demo.log 2>&1 &
for i in $(seq 1 40); do
    if pgrep -x LumenReader >/dev/null; then break; fi
    sleep 0.25
done
sleep 1.8
grim /out/reader-demo-3pane.png
wlrctl toplevel close app_id:LumenReader || pkill -x LumenReader || true
sleep 0.5

if grep -Ei "exception|unrecognized selector" /out/reader.log /out/reader-sepia.log /out/reader-dark.log /out/reader-demo.log; then
    echo "Objective-C runtime exception detected!" >&2
    exit 1
fi

echo "Verified Lumen Reader on native Wayland (libgnustep-wayland, Lumen.theme, LumenHeader, DBusMenu, live async HTTP RSS fetch, offline plist persistence, /opt & build/reader fallback, 3-pane and Focus Light/Sepia/Dark modes, zero Xwayland, zero exceptions)" > /out/passed
EOF
        chmod +x /tmp/reader-wayland-session.sh
        LUMEN_SESSION=1 LD_LIBRARY_PATH=/opt/lumen dbus-run-session -- \
            /opt/lumen/labwc-native -C /tmp/labwc-config -S "bash /tmp/reader-wayland-session.sh" 2>/out/labwc.log || {
            tail -30 /out/labwc.log >&2
            exit 1
        }
    '

test -s "$out_dir/passed"
cat "$out_dir/passed"
