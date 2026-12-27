# SPDX-License-Identifier: GPL-2.0-or-later
# Sourced by the tests that put an app on folders that answer late
# (files/slow-test.sh, theme/panel-slow-test.sh), inside their container.
# Makes the same made-up files in two places behind files/slowfs.c, one that
# the shell lists as an online account and one as a plugged-in drive, and
# times each thing a person does by how long the main run loop went without
# turning (kit/LumenStall.h, which the theme starts in every app).
#
# Before sourcing: HOME, LUMEN_RUN and slowfs on the PATH. `log` names the
# log of the app being driven, which `await` reads.

export LUMEN_STALL_LOG=/out/stalls.log LUMEN_STALL_MS=100

cloud=/srv/cloud stick=/srv/stick
drive=$HOME/.cache/lumenstep/drive/sam plugged=/media/sam/Recorder
label='Google Drive · sam@example.com'

sample() {
    local root=$1
    mkdir -p "$root"/{Big,'Holiday 2026',Recipes,Taxes/2025}
    convert -size 640x480 gradient:'#f6a04d-#3b2a6b' "$root/Sunset.png"
    for n in $(seq -w 1 24); do cp "$root/Sunset.png" "$root/Holiday 2026/Beach $n.png"; done
    printf '%%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%%%EOF\n' > "$root/Budget.pdf"
    head -c 3000000 /dev/urandom >> "$root/Budget.pdf"
    printf 'Monday\n\nAsk Dana about the lease.\nBook the van for Saturday.\n' > "$root/Meeting notes.txt"
    printf '# Plan\n\n- Paint the hallway\n- Fix the gate\n' > "$root/Plan.md"
    head -c 400000 /dev/urandom > "$root/Voice memo.wav"
    for dish in Bread Chili Dumplings Flatbread Granola Hummus; do printf '%s\n\nFlour, water, salt.\n' "$dish" > "$root/Recipes/$dish.txt"; done
    printf 'Receipts for 2025\n' > "$root/Taxes/2025/Receipts.txt"
    for n in $(seq -w 1 300); do printf 'Page %s\n' "$n" > "$root/Big/Page $n.txt"; done
}

# A test turns the delays by writing the control file.
set_drive() { echo "$*" > /tmp/drive.new; mv /tmp/drive.new /tmp/drive.ctl; }
set_stick() { echo "$*" > /tmp/stick.new; mv /tmp/stick.new /tmp/stick.ctl; }
quick='stat=0'
cloudy='list=3000 stat=2000 open=2000 read=250 write=1500 warm=60'   # a cloud drive with a directory cache
harsh='list=3000 stat=2000 open=2000 read=250 write=1500'            # every single call is late
seeking='list=1500 stat=400 open=800 read=120 write=400'             # a disc or a worn stick

# The drive is plugged in: at the start, and again after a test pulled it out.
plug_stick() {
    fusermount3 -uz "$plugged" 2>/dev/null || umount -l "$plugged" 2>/dev/null || true
    set_stick $quick
    slowfs $stick "$plugged" /tmp/stick.ctl /out/stick-calls.log >>/out/slowfs-stick.log 2>&1 &
    stick_pid=$!
    for _ in {1..50}; do mountpoint -q "$plugged" && break; sleep .1; done
    mountpoint -q "$plugged"
}

# Make both places and tell the apps about them as the shell would.
slow_places() {
    mkdir -p "$HOME"/{Documents,Downloads,Pictures} "$drive" "$plugged" $cloud $stick
    sample $cloud
    sample $stick
    set_drive $quick
    slowfs $cloud "$drive" /tmp/drive.ctl /out/drive-calls.log >/out/slowfs-drive.log 2>&1 &
    drive_pid=$!
    plug_stick
    for _ in {1..50}; do mountpoint -q "$drive" && break; sleep .1; done
    mountpoint -q "$drive"
    printf '{"%s":{"path":"%s","provider":"rclone","uri":"file://%s"}}' "$label" "$drive" "$drive" > "$LUMEN_RUN/drives.json"
    printf '{"Field Recorder":{"path":"%s","action":"stop","device":"/dev/sdv"}}' "$plugged" > "$LUMEN_RUN/volumes.json"
    : > /out/table.tsv
}

mark=0 t0=0
key() { for k; do xdotool key "$k"; sleep .12; done; }
# Each action starts with `begin`, and `row` writes down the longest stall since.
# The time in milliseconds, from the shell: `date +%s%3N` of Ubuntu's coreutils
# leaves out the zeros of a second's first tenth and is up to 0.9 s ahead then.
now_ms() { local t=${EPOCHREALTIME/[.,]/}; echo $((t / 1000)); }
begin() { sleep .25; mark=$(wc -l < "$log"); t0=$(now_ms); }
since() { tail -n +$((mark + 1)) "$log"; }
# Wait for a line in the log written since `begin`. Says so and goes on when it never comes.
await() {
    local limit=${2:-40}
    for ((i = 0; i < limit * 10; i++)); do
        since | grep -Fq -- "$1" && return 0
        sleep .1
    done
    echo "never logged: $1" >> /out/missing.log
    return 0
}
# The longest the main loop went without turning since `begin`, in ms.
worst_since() {
    awk -v t="$t0" '($1 == "stall" || $1 == "stuck") && $2 + $3 >= t && $3 > m { m = $3 } END { print m + 0 }' /out/stalls.log 2>/dev/null || echo 0
}
# A row of the table: what was done, on which kind of place, and the longest
# block. A third argument is a block that belongs to the action wherever it is
# done, such as an app building its first window: the row says what is beyond it.
row() {
    sleep .35
    local worst
    worst=$(worst_since)
    [[ -z ${3:-} ]] || worst=$(( worst > $3 ? worst - $3 : 0 ))
    printf '%s\t%s\t%s\n' "$1" "$2" "$worst" >> /out/table.tsv
    printf '%-46s %-22s %6s ms\n' "$1" "$2" "$worst"
}
# Still running: the main thread of the named program has not left. Reads that
# a place never answers may keep the rest of the process in the kernel for a
# while after.
alive() {
    local pid state
    for pid in $(pgrep -x "$1"); do
        state=$(awk '{ print $3 }' "/proc/$pid/stat" 2>/dev/null) || continue
        [[ $state == Z || $state == X ]] || return 0
    done
    return 1
}
wanted() { [[ -z ${SLOW_ONLY:-} || " $SLOW_ONLY " == *" $1 "* ]]; }

# The table, the longest stall and what never happened. Fails over the limit.
slow_verdict() {
    kill "$drive_pid" "$stick_pid" 2>/dev/null || true
    echo
    column -t -s $'\t' /out/table.tsv > /out/table.txt
    local worst
    worst=$(awk -F'\t' '$3 > m { m = $3 } END { print m + 0 }' /out/table.tsv)
    echo "Longest the main loop went without turning: $worst ms (limit 250)"
    [[ ! -s /out/missing.log ]] || { echo 'Missing:'; sort -u /out/missing.log; }
    [[ -n ${SLOW_REPORT:-} ]] && return 0
    [[ $worst -le 250 && ! -s /out/missing.log ]]
}
