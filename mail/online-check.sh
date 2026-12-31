#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Runs inside the test container: drives LumenMail against fake-library.py under
# Xvfb with xdotool. Uses only synthetic data, a private HOME and a private bus.
# Every session starts with an empty home and a new stand-in service, so any of them can run alone
# and in any order: online-check.sh [SESSION...]
set -euo pipefail
[[ -e /run/.containerenv ]] || { echo 'Run mail/online-test. This empties the home folder it runs in.' >&2; exit 2; }
OUT=/out
APP=/work/build/mail/LumenMail.app/LumenMail
export HOME=/tmp/home XDG_RUNTIME_DIR=/tmp/run LUMEN_RUN=/tmp/run LUMEN_INSTALLED=1 LUMEN_PERSONAL=1
export LUMEN_MAIL_TRACE=1 LUMEN_MAIL_DATA_DIR=/tmp/maildata
mkdir -p "$OUT"
rm -f "$OUT"/*.png "$OUT"/*.log "$OUT"/*.jsonl
SOCK=$LUMEN_RUN/library.sock

fake_pid=
app_pid=
cleanup() { kill "$app_pid" "$fake_pid" 2>/dev/null || true; }
trap cleanup EXIT
start_fake() {
    python3 -I /work/mail/fake-library.py "$SOCK" "$OUT/writes.jsonl" >>"$OUT/fake.log" 2>&1 &
    fake_pid=$!
    for _ in {1..50}; do [[ -S $SOCK ]] && return; sleep .1; done
    echo "fake library did not start" >&2; exit 1
}
fake() {
    python3 -I -c 'import socket, sys
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
s.sendall((sys.argv[2] + "\n").encode()); print(s.makefile().readline().strip())' "$SOCK" "$1"
}
changed() { echo "$RANDOM$RANDOM" >"$LUMEN_RUN/library.changed"; }

# The start script of the mail on this computer, which only notes that it was asked for.
printf '#!/bin/bash\ntouch /tmp/local-mail-started\n' >/tmp/local-start
chmod +x /tmp/local-start
export LUMEN_MAIL_START=/tmp/local-start
APPENV=(env)
LOG=$OUT/run.log; : >"$LOG"
mark() { MARK=$(wc -l <"$LOG"); }
# Waits for a trace line after the last mark.
expect() {
    for _ in $(seq 1 ${2:-80}); do
        if tail -n +"$((MARK + 1))" "$LOG" | grep -Eq -- "$1"; then return 0; fi
        sleep .1
    done
    echo "TIMEOUT waiting for: $1" >&2
    tail -20 "$LOG" >&2
    exit 1
}
launch() {
    : >"$LOG"
    "${APPENV[@]}" "$APP" -GSTheme /work/build/Lumen.theme -NSInterfaceStyleDefault NSWindows95InterfaceStyle "$@" >>"$LOG" 2>&1 &
    app_pid=$!
    MARK=0
    expect 'Mail started' 150
    sleep .6
    WIN=$(timeout 15 xdotool search --sync --onlyvisible --name '^Mail$' | tail -1)
    xdotool windowfocus "$WIN"
    # Like the offline preview, the X backend can add a menu above Mail's
    # 820-unit content view. The scripted control positions are content-relative.
    menu=$(( $(xdotool getwindowgeometry --shell "$WIN" | sed -n 's/^HEIGHT=//p') - 820 ))
    sleep .3
}
quit_app() {
    [[ -n $app_pid ]] || return 0
    kill "$app_pid" 2>/dev/null || true
    # Ubuntu's tail cannot watch /dev/null in a rootless container.
    if ! timeout 8 tail --pid="$app_pid" -s .1 -f "$LOG" >/dev/null; then
        echo 'Mail did not exit cleanly' >&2
        kill -KILL "$app_pid" 2>/dev/null || true
        exit 1
    fi
    local status=0
    wait "$app_pid" 2>/dev/null || status=$?
    if (( status != 0 && status != 143 )); then
        echo "Mail exited unexpectedly ($status)" >&2
        tail -50 "$LOG" >&2
        exit 1
    fi
    app_pid=
}
stop_fake() {
    [[ -n $fake_pid ]] || return 0
    kill "$fake_pid" 2>/dev/null || true
    wait "$fake_pid" 2>/dev/null || true
    fake_pid=
    rm -f "$SOCK"
}
# GNUstep keeps an account's settings in its real home, whatever HOME says.
settings=$(getent passwd "$(id -u)" | cut -d: -f6)/GNUstep
fresh() {
    rm -rf "$HOME" "$settings" "$LUMEN_MAIL_DATA_DIR" "$XDG_RUNTIME_DIR" "$OUT/writes.jsonl" /tmp/mail-opened /tmp/local-mail-started
    mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$LUMEN_RUN/out"
    chmod 700 "$XDG_RUNTIME_DIR"
    echo "${LUMEN_TEST_APPEARANCE:-light} 4263eb 0" >"$XDG_RUNTIME_DIR/lumen-appearance"
    start_fake
}
open_inbox() { launch; expect 'Mail view: Inbox rows=50'; }
dismiss() { click 1228 802; }
click() { xdotool mousemove --window "${3:-$WIN}" "$1" "$(($2 + menu))" sleep .08 mousedown 1 sleep .08 mouseup 1 sleep .3; }
shot() { sleep .25; import -window "${2:-$WIN}" "$OUT/$1.png"; }
type_text() { xdotool type --delay 35 -- "$1"; sleep .15; }
size() { xdotool windowsize "$WIN" "$1" "$2"; sleep .6; }
expect_writes() {
    local n; n=$(writes "$1")
    [[ $n = "$2" ]] || { echo "expected $2 '$1' write(s), saw $n" >&2; exit 1; }
}
writes() { if [[ ! -f $OUT/writes.jsonl ]]; then echo 0; return; fi; grep -c "\"action\": \"$1\"" "$OUT/writes.jsonl" || true; }

first_session() {
    # ---- 1. Start: sources, first page, default selection -----------------
    mark
    launch
    expect 'Mail sources: 2 accounts, 10 sources'
    expect 'Mail view: Inbox rows=50 more=1 total=130'
    shot 01-inbox

    # ---- 2. Open an unread message: body and attachments with no implicit writes -----------
    fake '{"op":"test-delay-next"}' >/dev/null
    mark; click 440 194
    shot 02-loading
    shot 02-pulse
    expect 'Mail body: loaded attachments=2'
    expect 'Mail reader: waiting for HTML'
    expect 'Mail format: HTML remote=1 loaded=0 automatic=0'
    if tail -n +"$((MARK+1))" "$LOG" | grep -q 'Mail reader: showing text'; then exit 1; fi
    sleep .3
    expect_writes read 0
    shot 02-html
    mark
    xdotool key ctrl+equal ctrl+equal
    expect 'Mail reading zoom: 121%'
    shot 02-html-zoom
    xdotool key ctrl+0
    expect 'Mail reading zoom: 100%'
    if tail -n +"$((MARK+1))" "$LOG" | grep -Eq 'Mail (body: loaded|format: HTML|layout:)'; then exit 1; fi
    mark; click 1207 77
    expect 'Mail write: read ok'
    expect_writes read 1
    shot 02-message
    mark; click 908 24; expect 'Reading settings: open'
    shot 02-reading
    mark; click 1185 140; expect 'Reading preference: text'
    shot 02-reading-plain
    mark; click 1215 85; expect 'Mail body: loaded'
    shot 02-plain
    click 908 24
    mark; click 984 140; expect 'Reading preference: HTML'
    mark; click 1215 85; expect 'Mail layout: cached'
    # Malformed markup must fall back locally, leaving the list in place.
    mark; click 440 354; expect 'Mail layout: text fallback'
    shot 02-fallback
    mark; click 440 194; expect 'Mail layout: cached'
    expect_writes read 1
    sleep .3

    # ---- 3. Save a received attachment ---------------------------------------
    mark; click 770 230
    expect 'Mail attachment: saved hanging-plan.txt'
    grep -q 'Synthetic attachment' "$HOME/Downloads/hanging-plan.txt"
    shot 03-attachment
    # Chosen again it opens the saved copy instead of saving another. No app here can.
    mark; click 770 230
    expect 'Mail attachment: open hanging-plan.txt'
    [[ $(ls "$HOME/Downloads") = hanging-plan.txt ]]
    sleep .5; xdotool key Escape; sleep .3
    dismiss

    # ---- 4. Star and unread from the toolbar ----------------------------------
    mark; click 1249 77
    expect 'Mail write: star ok'
    shot 04-starred
    mark; click 1249 77
    expect 'Mail write: unstar ok'
    mark; click 1207 77
    expect 'Mail write: unread ok'
    mark; click 1207 77
    expect 'Mail write: read ok'

    # ---- 5. Keyboard: j/k move, s stars, u toggles ----------------------------
    mark; xdotool key j; expect 'Mail selected: m1'
    expect 'Mail body: loaded'
    mark; xdotool key k; expect 'Mail selected: m0'
    mark; xdotool key s; expect 'Mail write: star ok'
    mark; xdotool key s; expect 'Mail write: unstar ok'

    # ---- 6. Paging by scrolling the list ----------------------------------------
    mark
    xdotool mousemove --window "$WIN" 440 400
    for _ in {1..10}; do
        xdotool click --repeat 200 --delay 4 5
        tail -n +"$((MARK + 1))" "$LOG" | grep -q 'rows=130 more=0' && break
    done
    expect 'Mail view: Inbox rows=100 more=1'
    expect 'Mail view: Inbox rows=130 more=0'
    shot 05-paged-end
    xdotool mousemove --window "$WIN" 440 400
    xdotool click --repeat 900 --delay 2 4
    sleep .4

    # ---- 7. Search ------------------------------------------------------------------
    mark; click 440 128
    type_text 'gallery'
    expect 'Mail search: set'
    expect 'Mail view: Inbox rows=12 more=0'
    shot 06-search
    mark; click 515 128
    expect 'Mail search: cleared'
    expect "Mail selected: m0"
    expect 'Mail view: Inbox rows=130 more=0'
    mark; click 440 128
    type_text 'zzzzzz'
    expect 'Mail view: Inbox rows=0'
    shot 07-no-results
    mark; xdotool key Escape; expect 'Mail view: Inbox rows=130'

    # ---- 8. Other mailboxes and a read-only mailbox ---------------------------------
    mark; click 100 146; expect 'Mail view: Sent rows=1'
    shot 08-sent
    mark; click 100 471; expect 'Mail view: Team Shared rows=1'
    mark; click 440 194; expect 'Mail body: loaded'
    mark; xdotool key s; sleep .6
    shot 09-readonly
    dismiss
    expect_writes star 2   # the read-only mailbox sent nothing
    mark; click 100 110; expect 'Mail view: Inbox rows=130'

    # ---- 9. Refresh when the service reports a change --------------------------------
    fake '{"op":"test-add","source":"mail:alex@example.invalid/inbox","title":"A brand new message"}' >/dev/null
    mark; changed
    expect 'Mail view: Inbox rows=130 more=1 total=131'
    shot 10-refreshed
}

composer() { CW=$(timeout 10 xdotool search --sync --onlyvisible --name '^New message' | tail -1); xdotool windowfocus "$CW"; sleep .4; }
drafts_count() { find "$LUMEN_MAIL_DATA_DIR/drafts" -name 'draft-*.json' 2>/dev/null | wc -l; }
discarded_count() { find "$LUMEN_MAIL_DATA_DIR/drafts" -name 'discarded-*.json' 2>/dev/null | wc -l; }
discard_composer() { click 446 568 "$CW"; }

compose_session() {
    open_inbox
    # ---- 10. New message: validation, duplicate click during delivery, accepted send ------------
    mark; click 1060 24
    expect 'Mail compose: open new'
    composer
    shot 11-compose "$CW"
    type_text 'invalid address'    # lands in To until Tab; fix below
    xdotool key Tab; type_text 'Plans for Friday'
    xdotool key Tab; type_text $'Hello Maya,\nThe prints are ready.'
    mark; click 585 568 "$CW"
    expect 'Mail send: invalid'
    shot 12-compose-invalid "$CW"
    click 220 72 "$CW"; xdotool key ctrl+a ctrl+k; type_text 'Maya Brooks <maya.brooks@example.invalid>'
    sleep 2.5
    [[ $(drafts_count) = 1 ]]           # autosaved while typing
    mark; click 585 568 "$CW"
    expect 'Mail send: requested'
    click 585 568 "$CW"   # Send is disabled while waiting for SMTP
    shot 13-compose-sending "$CW"
    expect 'Mail send: accepted'
    expect_writes send 1
    sleep .6
    grep -q '"maya.brooks@example.invalid", "Plans for Friday", "Hello Maya' "$OUT/writes.jsonl"
    [[ $(drafts_count) = 0 ]]           # accepted sends leave no draft behind
    shot 14-sent-banner
    dismiss

    # ---- 11. A refused send keeps the window and the draft --------------------------
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    type_text 'maya.brooks@example.invalid'
    xdotool key Tab; type_text 'BOUNCE this one'
    xdotool key Tab; type_text 'Body text'
    mark; click 585 568 "$CW"
    expect 'Mail send: failed'
    sleep .3; shot 15-compose-refused "$CW"
    [[ $(drafts_count) = 1 ]]
    discard_composer               # at once, with Undo in the main window
    sleep .6; shot 15b-discarded
    [[ $(drafts_count) = 0 && $(discarded_count) = 1 ]]

    # ---- 12. Reply and forward prefill ------------------------------------------------
    click 100 110; sleep .5
    mark; click 440 265; expect "Mail body: loaded"
    sleep .4
    mark; click 597 77; expect 'Mail compose: open reply'
    composer
    shot 16-reply "$CW"
    discard_composer; sleep .5
    xdotool windowfocus "$WIN"; sleep .3
    mark; xdotool key f; expect 'Mail compose: open forward'
    composer
    shot 17-forward "$CW"
    discard_composer; sleep .5
    xdotool windowfocus "$WIN"
    [[ $(drafts_count) = 0 ]]
}

recovery_session() {
    open_inbox
    # ---- 13. Draft recovery after a crash ------------------------------------------
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    type_text 'ada.moore@example.invalid'
    xdotool key Tab; type_text 'Unfinished thought'
    xdotool key Tab; type_text 'Half a sentence that never got sent'
    sleep 3
    [[ $(drafts_count) = 1 ]]
    kill -9 "$app_pid"; wait "$app_pid" 2>/dev/null || true
    launch
    expect 'Mail started: available=1 drafts=1'
    expect 'Mail view: Inbox rows=50'
    shot 18-recovered
    mark; click 105 545
    expect 'Mail view: Unsent Drafts rows=1'
    mark; click 440 194; expect 'Mail selected'
    shot 19-drafts
    mark; click 620 77
    expect 'Mail compose: open draft'
    composer
    shot 20-draft-resumed "$CW"
    grep -q 'Half a sentence that never got sent' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    discard_composer; sleep .6
    [[ $(drafts_count) = 0 ]]
    xdotool windowfocus "$WIN"; sleep .3
    shot 21-drafts-empty
    mark; xdotool key ctrl+z; expect 'Mail view: Unsent Drafts rows=1'
    mark; click 440 194; expect 'Mail selected'
    mark; click 748 77; expect 'Mail view: Unsent Drafts rows=0'
    [[ $(drafts_count) = 0 ]]
    # A discarded draft outlives the app, out of the way until Undo asks for it.
    quit_app
    launch
    expect 'drafts=0'
    mark; click 105 545; expect 'Mail view: Unsent Drafts rows=0'
    mark; xdotool key ctrl+z; expect 'Mail view: Unsent Drafts rows=1'
    mark; click 440 194; expect 'Mail selected'
    mark; click 748 77; expect 'Mail view: Unsent Drafts rows=0'
    # Sidebar footer: Local Mail launches the original launcher, Accounts opens Settings.
    rm -f /tmp/local-mail-started "$LUMEN_RUN/out/show-settings"
    mark; click 60 758
    for _ in {1..40}; do [[ -e /tmp/local-mail-started ]] && break; sleep .1; done
    [[ -e /tmp/local-mail-started ]]
    mark; click 170 758
    for _ in {1..40}; do [[ -e $LUMEN_RUN/out/show-settings ]] && break; sleep .1; done
    [[ -e $LUMEN_RUN/out/show-settings ]]
}

quitting_session() {
    # Being asked to end keeps what was typed a moment ago, also under a sheet that holds Mail open.
    open_inbox
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    type_text 'ada@example.invalid'
    xdotool key Tab; type_text 'Typed'
    xdotool key Tab; type_text 'just before logging out'
    quit_app
    grep -q 'just before logging out' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    launch; expect 'drafts=1'; expect 'Mail view: Inbox rows=50'
    mark; click 105 545; expect 'Mail view: Unsent Drafts rows=1'
    click 440 194; mark; xdotool key Return; expect 'Mail compose: open draft'
    composer
    click 300 300 "$CW"; xdotool key ctrl+End; xdotool type ' again'; xdotool key ctrl+p
    kill "$app_pid"; sleep .5
    shot quitting-sheet "$CW"
    kill -0 "$app_pid"
    grep -q 'just before logging out again' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    xdotool key Escape; sleep .3
    quit_app
    [[ $(drafts_count) = 1 ]]
}

layout_session() {
    open_inbox
    size 872 700; shot 22-wide
    mark; size 871 700; expect 'Mail layout: medium'
    mark; click 190 194; expect 'Mail body: loaded'
    size 680 700
    shot 22-medium
    click 27 78; sleep .4
    shot 23-medium-mailboxes
    mark; click 100 146; expect 'Mail view: Sent'
    mark; size 679 760; expect 'Mail layout: compact'
    shot 24-compact-list
    mark; click 260 194; expect 'Mail body: loaded'
    shot 25-compact-message
    click 66 77; sleep .4
    click 27 78; sleep .4
    shot 26-compact-mailboxes
    size 320 500; shot 27-smallest
    mark; size 1280 820; expect 'Mail layout: wide'
    mark; click 100 110; expect 'Mail view: Inbox rows=50'   # the last mailbox is remembered across launches
}

people_session() {
    # ---- Reply All reaches everybody, Forward takes the files, copies can be added -----
    local before
    open_inbox
    mark; click 105 110; click 440 194; expect 'Mail body: loaded attachments=2'; sleep .5
    before=$(writes send)
    mark; xdotool key alt+shift+r; expect 'Mail compose: open reply-all'
    composer
    shot people-reply-all "$CW"
    xdotool key ctrl+Return
    expect 'Mail send: accepted'
    expect_writes send "$((before+1))"
    tail -1 "$OUT/writes.jsonl" >"$OUT/reply-all.json"
    python3 -I - "$OUT/reply-all.json" <<'PY'
import json, sys
sent = json.load(open(sys.argv[1]))
assert sent["values"][0] == "gallery@example.invalid", sent
# Everybody else once, and none of this person's own addresses.
assert sent["cc"] == "ada.moore@example.invalid, lucas.chen@example.invalid", sent
assert sent["inReplyTo"] == "<north-shore@example.invalid>", sent
PY
    dismiss; xdotool windowfocus "$WIN"; sleep .3

    mark; xdotool key f; expect 'Mail compose: open forward'
    composer
    expect 'Mail compose: attachments=2'
    sleep .4; shot people-forward "$CW"
    type_text 'ada@example.invalid, "Chen, Lucas" <lucas.chen@example.invalid>'
    click 625 74 "$CW"; sleep .3            # Cc/Bcc
    type_text 'nobody'
    mark; xdotool key ctrl+Return; expect 'Mail send: invalid'
    xdotool key ctrl+a; type_text 'nina.young@example.invalid'
    xdotool key Tab; type_text 'studio@example.invalid'
    sleep .4; shot people-copies "$CW"
    mark; xdotool key ctrl+Return; expect 'Mail send: accepted'
    tail -1 "$OUT/writes.jsonl" >"$OUT/forward.json"
    python3 -I - "$OUT/forward.json" <<'PY'
import json, sys
sent = json.load(open(sys.argv[1]))
assert sent["values"][0] == "ada@example.invalid, lucas.chen@example.invalid", sent
assert (sent["cc"], sent["bcc"]) == ("nina.young@example.invalid", "studio@example.invalid"), sent
assert [f["name"] for f in sent["files"]] == ["hanging-plan.txt", "lake-study.png"], sent
assert all(f["data"] for f in sent["files"])
PY
    dismiss; xdotool windowfocus "$WIN"; sleep .3
    quit_app
}

states_session() {
    open_inbox
    # ---- No accounts, service errors and an unavailable session ---------------------
    fake '{"op":"test-empty","value":true}' >/dev/null
    mark; changed; expect 'Mail sources: 0 accounts'
    sleep .3; shot 28-no-accounts
    # A message can be written before there is an account, and sent once there is one.
    rm -f "$LUMEN_RUN/out/show-settings"
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    type_text 'ada@example.invalid'; xdotool key Tab; type_text 'First'; xdotool key Tab; type_text 'Hello'
    sleep 1.2; shot no-account-compose "$CW"
    mark; click 585 568 "$CW"; expect 'Mail settings: opened'
    [[ $(drafts_count) = 1 ]]
    fake '{"op":"test-empty","value":false}' >/dev/null
    mark; changed; expect 'Mail sources: 2 accounts'
    sleep .4; shot account-arrived "$CW"
    mark; click 585 568 "$CW"; expect 'Mail send: accepted'
    dismiss
    fake '{"op":"test-empty","value":true}' >/dev/null
    mark; changed; expect 'Mail sources: 0 accounts'
    rm -f "$LUMEN_RUN/out/show-settings"
    click 384 464; sleep .5
    [[ -e $LUMEN_RUN/out/show-settings ]]
    fake '{"op":"test-empty","value":false}' >/dev/null
    mark; changed; expect 'Mail view: Inbox rows=50'
    quit_app
    stop_fake
    launch
    sleep 1.5; shot 29-service-down
    start_fake
    mark; click 384 464; expect 'Mail view: Inbox rows=50'
    quit_app
    APPENV=(env -u LUMEN_INSTALLED)
    launch
    sleep .8; shot 30-unavailable
    rm -f /tmp/local-mail-started
    click 384 461
    for _ in {1..40}; do [[ -e /tmp/local-mail-started ]] && break; sleep .1; done
    [[ -e /tmp/local-mail-started ]]
    quit_app
    APPENV=(env)
}

dark_session() {
    echo 'dark 4263eb 0' >"$XDG_RUNTIME_DIR/lumen-appearance"
    launch
    expect 'Mail view: Inbox rows=50'
    mark; click 440 194; expect 'Mail body: loaded'
    sleep .5; shot 31-dark
    expect 'Mail format: HTML remote=1 loaded=0'
    shot 31-dark-html
    click 908 24
    shot 31-dark-prefs
    mark; click 983 215; expect 'Automatic pictures: 1'
    shot 31-dark-enabled
    mark; click 1215 85; expect 'Mail format: HTML remote=1 loaded=0 automatic=1'
    shot 31-dark-automatic
    quit_app
    launch
    expect 'Reading defaults: HTML pictures=1'
    fake '{"op":"test-delay-next"}' >/dev/null
    mark; click 440 194
    shot 31-dark-loading
    expect 'Mail format: HTML remote=1 loaded=0 automatic=1'
    if tail -n +"$((MARK+1))" "$LOG" | grep -q 'Mail reader: showing text'; then exit 1; fi
    shot 31-dark-reopened
    click 908 24
    mark; click 983 215; expect 'Automatic pictures: 0'
    mark; click 1215 85; expect 'Mail format: HTML remote=1 loaded=0 automatic=0'
    click 908 24; click 1185 140; click 1215 85
    quit_app
    launch
    expect 'Reading defaults: text pictures=0'
    mark; click 440 194; expect 'Mail body: loaded'
    shot 31-dark-plain
    click 908 24; click 984 140
    mark; click 1215 85; expect 'Mail format: HTML remote=1 loaded=0'
    mark; click 440 354; expect 'Mail layout: text fallback'
    shot 31-dark-fallback
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    type_text 'maya.brooks@example.invalid'
    xdotool key Tab; type_text 'Dark mode check'
    sleep .3; shot 32-dark-compose "$CW"
    discard_composer; sleep .5
    quit_app
}

# Where a message puts its link depends on the fonts here, so the link is found by its color.
click_link() {
    local at
    shot link-now
    at=$(python3 -I - "$OUT/link-now.png" <<'PY'
import sys
from PIL import Image
image = Image.open(sys.argv[1]).convert('RGB')
found = [(x, y) for y in range(260, image.height - 40) for x in range(615, 1190)
         if (p := image.getpixel((x, y)))[2] > 200 and max(p[:2]) < 40]
if not found:
    sys.exit('no link in sight')
print(sum(x for x, _ in found) // len(found), sum(y for _, y in found) // len(found))
PY
    )
    # These coordinates already include the menu in the window capture.
    # shellcheck disable=SC2086
    menu=0 click $at
}
link_session() {
    : >/tmp/mail-opened
    launch
    expect 'Mail view: Inbox rows=50'
    mark; click 440 194; expect 'Mail format: HTML'
    xdotool mousemove --window "$WIN" 740 700 click --repeat 8 5
    shot link-source
    mark; xdotool key Return Tab Return; expect 'Mail link: asking'
    shot link-ask
    xdotool key Escape; expect 'Mail link: closed'
    test ! -s /tmp/mail-opened
    mark; click_link; expect 'Mail link: asking'
    xdotool key Return; expect 'Mail link: sent to browser'
    mark; click_link; expect 'Mail link: asking'
    test "$(wc -l </tmp/mail-opened)" = 1
    size 320 500; shot link-small
    size 1280 820
    mark; click 679 230; expect 'Mail links: direct'
    expect 'Mail link: sent to browser'
    test "$(wc -l </tmp/mail-opened)" = 2
    quit_app
    launch
    expect 'Mail view: Inbox rows=50'
    mark; click 440 194; expect 'Mail format: HTML'
    xdotool mousemove --window "$WIN" 740 700 click --repeat 8 5
    mark; click_link; expect 'Mail link: sent to browser'
    test "$(wc -l </tmp/mail-opened)" = 3
    click 908 24; shot link-settings
    click 1215 85
    touch /tmp/browser-offline
    mark; click_link; expect 'Mail link: failed'
    shot link-error
    rm /tmp/browser-offline
    mark; xdotool key Return; expect 'Mail link: sent to browser'
    click 908 24
    mark; click 990 373; expect 'Mail links: ask'
    click 1215 85
    mark; click_link; expect 'Mail link: asking'
    click 473 230; expect 'Mail link: closed'
    test "$(wc -l </tmp/mail-opened)" = 4
    quit_app
}

progressive_session() {
    # Use a private copy so only this test has a delayed picture transport.
    # The real renderer, pipe, main-thread delivery and cache stay in use.
    local APP=$APP
    rm -rf /tmp/progressive-mail
    cp -r "$(dirname "$APP")" /tmp/progressive-mail
    APP=/tmp/progressive-mail/LumenMail
    cat >>/tmp/progressive-mail/Resources/mail_pictures.py <<'PY'
def delayed(self, url, idle, retry):
    from io import BytesIO
    from pathlib import Path
    from PIL import Image
    while not Path('/tmp/picture-ready').exists() and time.monotonic() < self.deadline:
        time.sleep(0.03)
    out = BytesIO()
    Image.new('RGB', (96, 36), 'teal').save(out, 'PNG')
    return out.getvalue()
_Batch.fetch = delayed
PY
    launch -LumenMailRemotePictures YES
    expect 'Mail view: Inbox rows=50'
    mark; click 440 194; expect 'Mail format: HTML remote=1 loaded=0 automatic=1'
    # Leaving the message during the first layout must cancel its download.
    mark; click 440 274; expect 'Mail reader: showing text'
    mark; click 440 194; expect 'Mail format: HTML remote=1 loaded=0 automatic=1'
    if tail -n +"$((MARK+1))" "$LOG" | grep -q 'Mail reader: showing text'; then exit 1; fi
    mark; touch /tmp/picture-ready
    expect 'Mail format: HTML remote=1 loaded=1 automatic=1'
    click 440 274
    mark; click 440 194; expect 'Mail layout: cached'
    expect 'Mail format: HTML remote=1 loaded=1 automatic=1'
    quit_app
}

notes_session() {
    # Open only the designated account folder, even with the same id
    # elsewhere. The second message is outside the initial page of 50.
    launch -SelectMessage 'online-id:mail:studio@example.invalid/inbox|t1'
    expect 'Mail selected: t1'
    expect 'Mail body: loaded'
    quit_app
    launch -SelectMessage 'online-id:mail:alex@example.invalid/inbox|m129'
    expect 'Mail body: loaded'
    quit_app
    launch -SelectMessage 'online-id:mail:studio@example.invalid/inbox|m0'
    expect 'Mail view: Inbox'
    sleep .4
    if grep -Eq 'Mail selected: m0|Mail body: loaded attachments=2' "$LOG"; then exit 1; fi
}

launcher_session() {
    # The installed personal launcher starts online LumenMail; LUMEN_MAIL_LEGACY opens local mailboxes in LumenMail.
    : >"$LOG"
    bash /work/mail/start >>"$LOG" 2>&1 &
    app_pid=$!
    MARK=0; expect 'Mail started'
    # The trace precedes the first event loop. Let AppKit finish opening the
    # window before terminating this instance and testing the local launcher.
    timeout 15 xdotool search --sync --onlyvisible --name '^Mail$' >/dev/null
    sleep .6
    quit_app
    : >"$LOG"
    LUMEN_MAIL_LEGACY=1 bash /work/mail/start >>"$LOG" 2>&1 &
    app_pid=$!
    MARK=0; expect 'Mail started'
    timeout 15 xdotool search --sync --onlyvisible --name '^Local - Inbox$' >/dev/null
    grep -q 'Demo: 0 rows, 0 selected' "$LOG"
    quit_app
}

outbox_session() {
    local before
    before=$(writes send)
    launch
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    type_text 'ada@example.invalid'
    xdotool key Tab; type_text 'LOSE ACK'
    xdotool key Tab; type_text 'Synthetic delivery'
    click 330 568 "$CW"
    sleep .5
    grep -q '"paused"' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    quit_app
    launch
    mark; changed; expect 'Mail sources:'
    expect_writes send "$before"
    mark; click 100 581; expect 'Mail view: Outbox rows=1'
    mark; xdotool key Down Return; expect 'Mail compose: open draft'
    composer
    shot outbox-paused "$CW"
    mark; click 585 568 "$CW"; expect 'Mail send: failed'
    grep -q '"unknown"' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    shot outbox-unknown "$CW"
    quit_app
    launch
    mark; click 100 581; expect 'Mail view: Outbox rows=1'
    mark; xdotool key Down Return; expect 'Mail compose: open draft'
    composer
    mark; click 585 568 "$CW"; expect 'Mail view: Sent'
    expect_writes send "$((before+1))"
    quit_app
}

damaged_pictures_session() {
    launch
    expect 'Mail view: Inbox rows=50'
    # What cannot be shown is named, what can be is shown, and Mail stays open.
    mark; click 440 434; expect 'Mail format: HTML remote=0'
    shot damaged-pictures
    kill -0 "$app_pid"
    quit_app
}

unreached_session() {
    local before
    before=$(writes send)
    launch
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    type_text 'ada@example.invalid'
    xdotool key Tab; type_text 'No service'
    xdotool key Tab; type_text 'Synthetic delivery'
    sleep .5
    # The account service is gone before a word of the message has left Mail.
    kill -KILL "$fake_pid"; wait "$fake_pid" 2>/dev/null || true
    mark; click 585 568 "$CW"; expect 'Mail send: failed'
    shot send-unreached "$CW"
    grep -q '"failed"' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    grep -q 'Nothing was sent' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    rm -f "$SOCK"; start_fake
    mark; click 585 568 "$CW"; expect 'Mail send: accepted'
    expect_writes send "$((before+1))"
    quit_app
}

attachment_close_session() {
    launch
    # Check Sent above persists the last mailbox.
    click 105 110
    expect 'Mail view: Inbox rows=50'
    mark; click 440 194; expect 'Mail format: HTML'
    fake '{"op":"test-delay-attachment"}' >/dev/null
    mark; click 770 230
    xdotool key ctrl+w
    sleep .4
    kill -0 "$app_pid"
    if xdotool search --onlyvisible --name '^Mail$' >/dev/null; then exit 1; fi
    expect 'Mail attachment: saved hanging-plan'
    timeout 5 tail --pid="$app_pid" -s .1 -f /dev/null
    wait "$app_pid"
    app_pid=
}

outgoing_files_session() {
    # Explicitly wait for the picker. A failed import must never submit a partial draft.
    local before
    before=$(writes send)
    launch
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    type_text 'ada@example.invalid'
    xdotool key Tab; type_text 'Print proofs'
    xdotool key Tab; type_text 'Please review the new proofs.'
    mkdir -p /tmp/mail-proof
    echo "West Gallery" >"/tmp/mail-proof/hanging-plan.txt"
    xdotool key ctrl+u
    local panel
    panel=$(timeout 12 xdotool search --sync --onlyvisible --name '^Attach Files$' | tail -1)
    sleep .5
    xdotool windowfocus "$panel"
    xdotool mousemove 620 667 click 1
    type_text "/tmp/mail-proof/hanging-plan.txt"
    # Return on a whole path opens the file and the panel is gone.
    xdotool key Return
    expect 'Mail compose: attachments=1'
    xdotool windowfocus "$CW"
    shot attached "$CW"
    echo "Different text" >"/tmp/mail-proof/hanging-plan.txt"
    fake '{"op":"test-smtp","ready":false}' >/dev/null
    # One Send. Without a server it waits, and closing the message leaves it waiting.
    mark; click 585 568 "$CW"; expect 'Mail send: waiting$'
    grep -q '"paused"' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    shot waiting "$CW"
    mark; xdotool key ctrl+w; expect 'Mail send: waiting away'
    if xdotool search --onlyvisible --name '^New message' >/dev/null; then exit 1; fi
    xdotool windowfocus "$WIN"; sleep .3
    mark; click 100 581; expect 'Mail view: Outbox rows=1'
    shot waiting-outbox
    # Review brings the same waiting message back, with Cancel.
    click 440 194; xdotool key Return
    composer
    shot waiting-review "$CW"
    mark; xdotool key ctrl+w; expect 'Mail send: waiting away'
    # With every window closed Mail stays for the message, sends it and leaves.
    xdotool windowfocus "$WIN"; sleep .3
    xdotool key ctrl+w; sleep 1
    kill -0 "$app_pid"
    if xdotool search --onlyvisible --name '^Mail$' >/dev/null; then exit 1; fi
    expect_writes send "$before"
    fake '{"op":"test-smtp","ready":true}' >/dev/null
    expect 'Mail send: accepted' 400
    timeout 5 tail --pid="$app_pid" -s .1 -f /dev/null
    wait "$app_pid"
    app_pid=
    grep -q 'V2VzdCBHYWxsZXJ5Cg==' "$OUT/writes.jsonl"
    expect_writes send "$((before+1))"
    [[ $(drafts_count) = 0 ]]
}

waiting_choices_session() {
    # Cancel returns a waiting message to drafts, quitting pauses it, and a
    # refusal after the wait brings the closed message back.
    local before
    before=$(writes send)
    fake '{"op":"test-smtp","ready":false}' >/dev/null
    launch
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    type_text 'ada@example.invalid'
    xdotool key Tab; type_text 'BOUNCE later'
    xdotool key Tab; type_text 'Synthetic delivery'
    mark; xdotool key ctrl+Return; expect 'Mail send: waiting$'
    click 330 568 "$CW"; sleep .5
    grep -q '"delivery" *: *""' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    xdotool windowfocus "$WIN"; sleep .3
    mark; click 105 545; expect 'Mail view: Unsent Drafts rows=1'
    click 440 194; mark; xdotool key Return; expect 'Mail compose: open draft'
    composer
    mark; click 585 568 "$CW"; expect 'Mail send: waiting$'
    mark; xdotool key ctrl+w; expect 'Mail send: waiting away'
    quit_app
    fake '{"op":"test-smtp","ready":true}' >/dev/null
    launch
    mark; changed; expect 'Mail sources:'; sleep 1
    expect_writes send "$before"            # a new start never sends by itself
    fake '{"op":"test-smtp","ready":false}' >/dev/null
    mark; click 100 581; expect 'Mail view: Outbox rows=1'
    click 440 194; mark; xdotool key Return; expect 'Mail compose: open draft'
    composer
    mark; click 585 568 "$CW"; expect 'Mail send: waiting$'
    mark; xdotool key ctrl+w; expect 'Mail send: waiting away'
    fake '{"op":"test-smtp","ready":true}' >/dev/null
    expect 'Mail send: failed' 400
    composer
    shot waiting-refused "$CW"
    discard_composer; sleep .5
    [[ $(drafts_count) = 0 ]]
    quit_app
}

# Stands in for Activities: presses one button of the first job Mail reports.
activity() {
    timeout 10 python3 -I -c 'import json, os, socket, sys
path = os.environ["XDG_RUNTIME_DIR"] + "/lumen-activities.sock"
s = socket.socket(socket.AF_UNIX); s.bind(path); s.listen()
c, _ = s.accept()
job = json.loads(c.makefile().readline())
assert job["label"] == "Waiting to send mail" and job["can_stop"], job
c.sendall((json.dumps({"type": sys.argv[1], "id": job["id"]}) + "\n").encode())
c.settimeout(5); c.recv(65536)
os.unlink(path)' "$1"
}

activities_session() {
    # Show and Cancel in Activities reach a message whose window is closed.
    local before
    before=$(writes send)
    fake '{"op":"test-smtp","ready":false}' >/dev/null
    launch
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    type_text 'ada@example.invalid'
    xdotool key Tab; type_text 'Not yet'; xdotool key Tab; type_text 'Synthetic delivery'
    mark; xdotool key ctrl+Return; expect 'Mail send: waiting$'
    mark; xdotool key ctrl+w; expect 'Mail send: waiting away'
    activity show
    composer
    mark; xdotool key ctrl+w; expect 'Mail send: waiting away'
    activity stop
    sleep .5
    grep -q '"delivery" *: *""' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    shot waiting-canceled
    fake '{"op":"test-smtp","ready":true}' >/dev/null
    expect_writes send "$before"
    rm -f "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    quit_app
}

cancel_online_session() {
    local before
    before=$(writes send)
    launch -LumenRightToLeft YES -LumenTextScale 2 -LumenReducedMotion YES
    size 320 620
    mark; xdotool key Down Return
    expect 'Mail detail: entered'
    shot rtl-reader
    xdotool key Escape
    shot rtl-list
    mark; xdotool key c; expect 'Mail compose: open new'
    composer
    xdotool windowsize "$CW" 320 520
    type_text 'ada@example.invalid'
    xdotool key Tab; type_text 'Proofs'
    xdotool key Tab; type_text 'Please review'
    shot rtl-compose "$CW"
    # Edit while the message waits for the server.
    fake '{"op":"test-smtp","ready":false}' >/dev/null
    mark; click 90 488 "$CW"; expect 'Mail send: waiting$'
    shot rtl-waiting "$CW"
    grep -q '"paused"' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json
    xdotool mousemove --window "$CW" 150 211 click 1
    type_text ' more'
    sleep 1.5
    expect_writes send "$before"
    if grep -q '"paused"' "$LUMEN_MAIL_DATA_DIR"/drafts/draft-*.json; then exit 1; fi
    quit_app
}

declare -A checks=(
    [launcher]="Launcher"
    [notes]="Exact message links from Notes"
    [first]="First look"
    [compose]="Compose"
    [recovery]="Recovery"
    [quitting]="Quitting when the system asks"
    [layout]="Layout"
    [people]="Reply All, Forward with files and copies"
    [states]="States"
    [dark]="Dark"
    [link]="Browser link choices"
    [progressive]="Progressive HTML"
    [outbox]="Paused Outbox, lost acknowledgement and Check Sent"
    [damaged_pictures]="Damaged pictures"
    [unreached]="Message that never left"
    [attachment_close]="Attachment completion after last window closed"
    [outgoing_files]="Attachment snapshot and one Send that waits for the server"
    [waiting_choices]="Canceling and quitting while a message waits"
    [activities]="A refusal after the wait"
    [cancel_online]="Compact RTL compose, 200% text and revoking a queued send"
)
order=(launcher notes first compose recovery quitting layout people states dark link progressive outbox damaged_pictures unreached attachment_close outgoing_files waiting_choices activities cancel_online)
if (( $# )); then order=("$@"); fi
for name in "${order[@]}"; do
    [[ -n ${checks[$name]:-} ]] || { echo "No session '$name'. There are: ${!checks[*]}" >&2; exit 2; }
done
for name in "${order[@]}"; do
    fresh
    "${name}_session"
    quit_app
    stop_fake
    echo "${checks[$name]} passed"
done
