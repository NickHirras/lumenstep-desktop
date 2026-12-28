#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Comprehensive verification suite executed strictly inside the disposable
# Podman container (localhost/lumen-store). Never touches host state.
set -euo pipefail
# How many pixels differ between two pictures. ImageMagick 7.1.2 writes the
# count with its share after it, "347906 (0.404448)", and earlier ones the
# count alone, at times as 1.2e+06.
differing() {
    local said
    said=$(compare -metric AE "$1" "$2" null: 2>&1 || test "$?" = 1)
    printf '%.0f\n' "${said%% *}"
}

cd /out
rm -f run.log run-deb.log dbg.log dbg.png main.png search.png detail.png repositories.png firmware.png localdeb.png confirm.png helper-tests.log

echo "=== [1/4] Building harmless fixture .deb & signed local APT repository ==="
work=/tmp/store-fixtures
arch=$(dpkg --print-architecture)
rm -rf "$work"
mkdir -p "$work"/{deb-src/DEBIAN,deb-src/usr/share/lumen-fixture-demo,repo/pool/main,repo/dists/trixie/main/binary-$arch,badrepo/dists/trixie/main/binary-$arch,gnupg}
chmod 700 "$work/gnupg"

# Harmless fixture package #1 (for direct .deb drag-and-drop / local install)
cat > "$work/deb-src/DEBIAN/control" <<'CTL'
Package: lumen-fixture-demo
Version: 1.0.0-1
Section: utils
Priority: optional
Architecture: all
Maintainer: LumenStep QA <qa@lumenstep.invalid>
Description: Harmless fixture package for Lumen Store verification
 A tiny documentation-only Debian package used exclusively inside
 disposable Podman verification containers to validate local .deb
 inspection, APT dry-run previews, and scoped installation.
CTL
cat > "$work/deb-src/usr/share/lumen-fixture-demo/README.txt" <<'TXT'
Lumen Store disposable test fixture package.
TXT
dpkg-deb --build --root-owner-group "$work/deb-src" "$work/lumen-fixture-demo_1.0.0-1_all.deb" >/dev/null

# Harmless fixture package #2 (served from a locally GPG-signed APT repository)
mkdir -p "$work/repo-pkg/DEBIAN" "$work/repo-pkg/usr/share/lumen-repo-widget"
cat > "$work/repo-pkg/DEBIAN/control" <<'CTL'
Package: lumen-repo-widget
Version: 2.1.0-1
Section: utils
Priority: optional
Architecture: all
Maintainer: LumenStep QA <qa@lumenstep.invalid>
Description: Signed repository fixture package for Lumen Store
 Harmless documentation-only Debian package served from an ephemeral
 OpenPGP-signed APT repository inside the disposable test container.
CTL
echo "Signed repo fixture" > "$work/repo-pkg/usr/share/lumen-repo-widget/README.txt"
dpkg-deb --build --root-owner-group "$work/repo-pkg" "$work/repo/pool/main/lumen-repo-widget_2.1.0-1_all.deb" >/dev/null

# Generate ephemeral OpenPGP signing key for fixture repo
export GNUPGHOME="$work/gnupg"
gpg --batch --passphrase '' --quick-generate-key "LumenStore Fixture Repo <qa@lumenstep.invalid>" default default never >/dev/null 2>&1
gpg --batch --armor --export "LumenStore Fixture Repo" > "$work/fixture-repo.asc"
gpg --batch --export "LumenStore Fixture Repo" > "$work/fixture-repo.gpg"

# Build signed APT repository metadata (Packages, Release, InRelease, Release.gpg)
(
    cd "$work/repo"
    dpkg-scanpackages --multiversion pool/main > dists/trixie/main/binary-$arch/Packages 2>/dev/null
    gzip -kf dists/trixie/main/binary-$arch/Packages
    apt-ftparchive \
        -o APT::FTPArchive::Release::Origin="LumenFixture" \
        -o APT::FTPArchive::Release::Label="LumenFixture" \
        -o APT::FTPArchive::Release::Suite="trixie" \
        -o APT::FTPArchive::Release::Codename="trixie" \
        -o APT::FTPArchive::Release::Architectures="$arch all" \
        -o APT::FTPArchive::Release::Components="main" \
        release dists/trixie > dists/trixie/Release
    gpg --batch --yes --digest-algo SHA256 --clearsign -o dists/trixie/InRelease dists/trixie/Release
    gpg --batch --yes --digest-algo SHA256 -abs -o dists/trixie/Release.gpg dists/trixie/Release
)

# Build intentionally UNSIGNED repo to verify rejection & rollback
cp -r "$work/repo/pool" "$work/badrepo/"
cp "$work/repo/dists/trixie/main/binary-$arch/Packages"* "$work/badrepo/dists/trixie/main/binary-$arch/"
cp "$work/repo/dists/trixie/Release" "$work/badrepo/dists/trixie/Release"
unset GNUPGHOME

echo "=== [2/4] Verifying scoped privilege helper security boundaries ==="
helper=/usr/libexec/lumen-store-helper
digest() { sha256sum -- "$1" | cut -d' ' -f1; }
review_plan() {
    LC_ALL=C.UTF-8 apt-get -s --no-show-upgraded "$1" -- "$2" | grep -E '^(Inst|Remv|Conf|Purg) '
}
# What Store hands the helper for a reviewed plan: the SHA-256 of its records.
# sha256sum works it out here, so the helper's own arithmetic is checked too.
plan_digest() { review_plan "$@" | sha256sum | cut -d' ' -f1; }
unreviewed=$(printf 'a plan nobody reviewed' | sha256sum | cut -d' ' -f1)
key_digest=$(digest "$work/fixture-repo.asc")

# Check policy status
"$helper" check-policy | grep -q 'OK '

# Unprivileged user cannot run mutating commands directly
if su -s /bin/bash lumen -c "$helper catalog refresh" 2>/dev/null; then
    echo "FAIL: unprivileged user should not execute helper directly" >&2
    exit 1
fi

# Reject invalid package names / shell injection attempts
for bad in ';id' '../etc/passwd' 'foo bar' '-oAPT::Get::AllowUnauthenticated=true' 'UPPER' 'a'; do
    if "$helper" packages install-pkg "$bad" "$unreviewed" 2>/dev/null; then
        echo "FAIL: helper accepted bad package name: $bad" >&2
        exit 1
    fi
done

# Reject HTTP (non-HTTPS) repos, file:// when marker absent, invalid keys, and non-.deb files
if "$helper" sources add-repo badhttp "http://example.invalid/debian" trixie main "$work/fixture-repo.asc" "$key_digest" 2>/dev/null; then
    echo "FAIL: helper accepted insecure http:// repository" >&2; exit 1
fi
if "$helper" sources add-repo badfile "file://$work/repo" trixie main "$work/fixture-repo.asc" "$key_digest" 2>/dev/null; then
    echo "FAIL: helper accepted file:// repo without root marker" >&2; exit 1
fi
echo "not a gpg key" > "$work/fake.gpg"
if "$helper" sources add-repo badkey "https://example.invalid/debian" trixie main "$work/fake.gpg" "$(digest "$work/fake.gpg")" 2>/dev/null; then
    echo "FAIL: helper accepted non-OpenPGP keyring file" >&2; exit 1
fi
if "$helper" sources install-deb "$work/fake.gpg" "$(digest "$work/fake.gpg")" "$unreviewed" 2>/dev/null; then
    echo "FAIL: helper accepted non-.deb file" >&2; exit 1
fi

# Enable root-owned marker ONLY in this disposable test container to test local signed vs unsigned repo flows
mkdir -p /etc/lumen-store
touch /etc/lumen-store/allow-file-repos
chmod 644 /etc/lumen-store/allow-file-repos

# Unsigned repo MUST fail and roll back cleanly!
if "$helper" sources add-repo unsigned-test "file://$work/badrepo" trixie main "$work/fixture-repo.asc" "$key_digest" 2>>helper-tests.log; then
    echo "FAIL: helper accepted unsigned repository" >&2; exit 1
fi
test ! -e /etc/apt/sources.list.d/lumen-store-unsigned-test.sources
test ! -e /etc/apt/keyrings/lumen-store-unsigned-test.gpg

# The helper works from its own private copy of the reviewed key. A file that is
# not the reviewed one is refused, and so is a link to one.
ln -s "$work/fixture-repo.asc" "$work/key-link.asc"
for key in "$work/fixture-repo.gpg" "$work/key-link.asc"; do
    rc=0; "$helper" sources add-repo swap-test "file://$work/repo" trixie main "$key" "$key_digest" 2>>helper-tests.log || rc=$?
    if [[ $rc != 42 ]]; then echo "FAIL: helper took a signing key nobody reviewed ($rc): $key" >&2; exit 1; fi
done
# Swap the key for a link to a file only root can read, right after GnuPG has
# checked it. The reviewed key must be installed, never the other file.
echo "only root may read this" > "$work/root-only"
chmod 600 "$work/root-only"
cp "$work/fixture-repo.gpg" "$work/swap.gpg"
mv /usr/bin/gpg /usr/bin/gpg.real
cat > /usr/bin/gpg <<SWAP
#!/bin/bash
/usr/bin/gpg.real "\$@"; rc=\$?
ln -sf "$work/root-only" "$work/swap.gpg"
exit \$rc
SWAP
chmod 755 /usr/bin/gpg
rc=0; "$helper" sources add-repo swap-test "file://$work/repo" trixie main "$work/swap.gpg" "$(digest "$work/swap.gpg")" >>helper-tests.log 2>&1 || rc=$?
mv /usr/bin/gpg.real /usr/bin/gpg
test -L "$work/swap.gpg"
if [[ $rc != 0 ]] || ! cmp -s /etc/apt/keyrings/lumen-store-swap-test.gpg "$work/fixture-repo.gpg"; then
    echo "FAIL: a signing key swapped during its check reached the helper ($rc)" >&2; exit 1
fi
"$helper" sources remove-repo swap-test "$(digest /etc/apt/sources.list.d/lumen-store-swap-test.sources)" >>helper-tests.log 2>&1

# A new source is judged by itself. One that is fine stays while another is
# broken, and what APT says names the broken one. The lists of the others stay.
broken() { printf 'Types: deb\nURIs: %s\nSuites: trixie\nComponents: main\nSigned-By: %s\n' "$2" "$3" >"/etc/apt/sources.list.d/$1.sources"; }
lists_before=$(cd /var/lib/apt/lists; ls | grep -v '^_tmp' | sort)
[[ -n $lists_before ]]
broken old-shop "https://gone.example.invalid/apt" "$work/fixture-repo.gpg"
rc=0; "$helper" sources add-repo beside-broken "file://$work/repo" trixie main "$work/fixture-repo.asc" "$key_digest" >beside.log 2>&1 || rc=$?
cat beside.log >>helper-tests.log
if [[ $rc != 0 || ! -f /etc/apt/sources.list.d/lumen-store-beside-broken.sources ]]; then
    echo "FAIL: a good source was undone because of another one ($rc)" >&2; exit 1
fi
grep -Fq 'Added verified repository lumen-store-beside-broken.' beside.log
grep -Fq 'E: Failed to fetch https://gone.example.invalid/apt' beside.log
grep -Fq 'Package: lumen-repo-widget' <<<"$(apt-cache show lumen-repo-widget)"
test "$lists_before" = "$(cd /var/lib/apt/lists; ls | grep -v '^_tmp' | sort)"
# A new source that is no good is still taken away, and so is one that
# contradicts a source already there: APT would then read none of them.
if "$helper" sources add-repo unsigned-test "file://$work/badrepo" trixie main "$work/fixture-repo.asc" "$key_digest" 2>>helper-tests.log; then
    echo "FAIL: helper accepted an unsigned source beside a broken one" >&2; exit 1
fi
"$helper" sources remove-repo beside-broken "$(digest /etc/apt/sources.list.d/lumen-store-beside-broken.sources)" >>helper-tests.log 2>&1 || true
rm /etc/apt/sources.list.d/old-shop.sources
broken twin "file://$work/repo" "$work/fixture-repo.gpg"
rc=0; "$helper" sources add-repo contradicts "file://$work/repo" trixie main "$work/fixture-repo.asc" "$key_digest" >beside.log 2>&1 || rc=$?
cat beside.log >>helper-tests.log
if [[ $rc = 0 ]]; then echo "FAIL: a source that contradicts another was kept" >&2; exit 1; fi
grep -Fq 'Conflicting values set for option Signed-By' beside.log
rm /etc/apt/sources.list.d/twin.sources
for id in beside-broken unsigned-test contradicts; do
    test ! -e "/etc/apt/sources.list.d/lumen-store-$id.sources"
    test ! -e "/etc/apt/keyrings/lumen-store-$id.gpg"
done
apt-get indextargets >/dev/null

# Signed fixture repo MUST succeed, expose lumen-repo-widget, install & remove it, and remove repo cleanly!
"$helper" sources add-repo fixture-repo "file://$work/repo" trixie main "$work/fixture-repo.asc" "$key_digest" >>helper-tests.log 2>&1
if "$helper" sources add-repo fixture-repo "file://$work/badrepo" trixie main "$work/fixture-repo.asc" "$key_digest" 2>>helper-tests.log; then
    echo "Duplicate repository ID was accepted" >&2; exit 1
fi
test -f /etc/apt/sources.list.d/lumen-store-fixture-repo.sources
test -f /etc/apt/keyrings/lumen-store-fixture-repo.gpg
grep -Fq 'Signed-By: /etc/apt/keyrings/lumen-store-fixture-repo.gpg' /etc/apt/sources.list.d/lumen-store-fixture-repo.sources
! grep -qi 'trusted' /etc/apt/sources.list.d/lumen-store-fixture-repo.sources
grep -Fq 'Package: lumen-repo-widget' <<<"$(apt-cache show lumen-repo-widget)"

# Nothing but the digest of the reviewed plan will do: not words, not the
# plan's own records as earlier versions passed them, not another plan's digest.
for bad in "stale plan" "$unreviewed" "$(review_plan install lumen-repo-widget)"$'\n' "$(plan_digest remove lumen-repo-widget || true)"; do
    rc=0; "$helper" packages install-pkg lumen-repo-widget "$bad" 2>>helper-tests.log || rc=$?
    if [[ $rc != 42 ]]; then echo "Stale simulation was accepted ($rc): $bad" >&2; exit 1; fi
done
! dpkg-query -W -f='${Status}\n' lumen-repo-widget 2>/dev/null | grep -Fq 'install ok installed'

# Regression test: helper + real apt-get install MUST NOT strip O_NONBLOCK from an inherited
# non-blocking pipe on fd 0, and MUST emit structured @@LUMEN_STORE:STAGE/APT_STATUS telemetry.
WidgetPlan="$(plan_digest install lumen-repo-widget)"
python3 - "$helper" "$WidgetPlan" <<'PYTEST'
import fcntl, os, subprocess, sys
helper, plan = sys.argv[1], sys.argv[2]
r, w = os.pipe()
fcntl.fcntl(r, fcntl.F_SETFL, os.O_NONBLOCK)
res = subprocess.run([helper, "packages", "install-pkg", "lumen-repo-widget", plan],
                     stdin=r, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
flags_after = fcntl.fcntl(r, fcntl.F_GETFL)
os.close(r)
os.close(w)
assert res.returncode == 0, f"helper install failed: {res.returncode}\n{res.stderr}"
assert (flags_after & os.O_NONBLOCK) != 0, f"O_NONBLOCK was stripped from inherited stdin pipe! flags={oct(flags_after)}"
assert "@@LUMEN_STORE:STAGE:verifying" in res.stderr, f"missing verifying stage:\n{res.stderr}"
assert "@@LUMEN_STORE:STAGE:committing" in res.stderr, f"missing committing stage:\n{res.stderr}"
assert "@@LUMEN_STORE:CANCEL:listening" in res.stderr, f"a pipe as standard input was not taken for the cancel line:\n{res.stderr}"
assert "@@LUMEN_STORE:APT_STATUS:pmstatus:" in res.stderr, f"missing APT_STATUS pmstatus telemetry:\n{res.stderr}"
PYTEST
cat >>helper-tests.log <<<"Verified O_NONBLOCK preservation and APT_STATUS telemetry on install-pkg."
dpkg-query -W -f='${Status}\n' lumen-repo-widget | grep -Fq 'install ok installed'
"$helper" packages remove-pkg lumen-repo-widget "$(plan_digest remove lumen-repo-widget)" 0<&- >remove.log 2>&1
cat remove.log >>helper-tests.log
if grep -Fq 'CANCEL:listening' remove.log; then echo "FAIL: a helper with no pipe as standard input said it could be cancelled" >&2; exit 1; fi
! dpkg-query -W -f='${Status}\n' lumen-repo-widget 2>/dev/null | grep -Fq 'install ok installed'

# Update All runs only under the packages class, and only with the digest of
# the updates that were reviewed: nothing here matches one, so nothing may
# change. With no update to install, even the digest of what APT proposes
# (nothing at all) is refused. store/auth-test runs whole batches against a
# made-up archive.
rc=0; "$helper" catalog upgrade-all "$unreviewed" 2>/dev/null || rc=$?
test "$rc" = 2
for bad in "stale plan" "$unreviewed" "$(printf '' | sha256sum | cut -d' ' -f1)" \
    "Inst lumen-repo-widget (2.1.0-1 LumenFixture:trixie [all])"$'\n' \
    "$(printf 'Remv lumen-repo-widget [2.1.0-1]\n' | sha256sum | cut -d' ' -f1)"; do
    rc=0; "$helper" packages upgrade-all "$bad" 2>>helper-tests.log || rc=$?
    if [[ $rc != 42 ]]; then echo "FAIL: Update All ran with a plan nobody reviewed ($rc): $bad" >&2; exit 1; fi
done
! dpkg-query -W -f='${Status}\n' lumen-repo-widget 2>/dev/null | grep -Fq 'install ok installed'

# Firmware helper security & argument-injection checks (with disposable container mock /usr/bin/fwupdmgr)
if su -s /bin/bash lumen -c "$helper firmware fwupd-refresh" 2>/dev/null; then
    echo "FAIL: unprivileged user should not execute helper fwupd-refresh" >&2; exit 1
fi
for bad_id in ';id' '--force-1234567890abcdef' '../etc/passwd1234' 'short' 'UPPER0123456789abcdef' '2e5dfda6--06db5951d9defd894a45dc737a76da7'; do
    if "$helper" firmware fwupd-update "$bad_id" "0.1.70" "0.1.72" 2>/dev/null; then
        echo "FAIL: helper accepted bad firmware device ID: $bad_id" >&2; exit 1
    fi
done
for bad_ver in '-y' '--allow-older' '1..2' '1.0;id' '1.0 2.0' ''; do
    if "$helper" firmware fwupd-update "2e5dfda6e06db5951d9defd894a45dc737a76da7" "0.1.70" "$bad_ver" 2>/dev/null; then
        echo "FAIL: helper accepted bad firmware version: $bad_ver" >&2; exit 1
    fi
done
if "$helper" firmware fwupd-update-all "Inst 2e5dfda6e06db5951d9defd894a45dc737a76da7 0.1.70 0.1.72"$'\n' 2>/dev/null; then
    echo "FAIL: helper accepted invalid fwupd-update-all plan" >&2; exit 1
fi

fw_state="$work/fwupd-applied"
fw_log="$work/fwupd-calls.log"
rm -f "$fw_state" "$fw_log"
cat > /usr/bin/fwupdmgr <<MOCKBIN
#!/bin/bash
set -euo pipefail
state_file="$fw_state"
echo "\$*" >> "$fw_log"
applied() { test -f "\$state_file" && grep -Fqx "\$1" "\$state_file"; }
cmd=""
target=""
for a in "\$@"; do
    if [[ -z "\$cmd" ]]; then
        case "\$a" in get-devices|get-updates|refresh|update) cmd="\$a" ;; esac
    else
        case "\$a" in -*) ;; *) target="\$a" ;; esac
    fi
done
d1="2e5dfda6e06db5951d9defd894a45dc737a76da7"
d2="b7787ed5-7008-4da9-8475-b8779d835882"
v1="0.1.70"; applied "\$d1" && v1="0.1.72"
v2="31.00"; applied "\$d2" && v2="33.00"
case "\$cmd" in
    refresh) exit 0 ;;
    get-devices)
        printf '{"Devices":[{"Name":"System Firmware","DeviceId":"%s","Vendor":"Lenovo","Plugin":"uefi_capsule","Version":"%s","Flags":["internal","updatable","supported","require-ac","needs-reboot"]},{"Name":"Thunderbolt Controller","DeviceId":"%s","Vendor":"Intel","Plugin":"thunderbolt","Version":"%s","Flags":["internal","updatable","supported","needs-reboot"]}]}\n' "\$d1" "\$v1" "\$d2" "\$v2"
        exit 0 ;;
    get-updates)
        entries=()
        if ! applied "\$d1"; then
            entries+=("{\"Name\":\"System Firmware\",\"DeviceId\":\"\$d1\",\"Vendor\":\"Lenovo\",\"Version\":\"0.1.70\",\"Flags\":[\"internal\",\"updatable\",\"require-ac\",\"needs-reboot\"],\"Releases\":[{\"Version\":\"0.1.72\",\"RemoteId\":\"lvfs\",\"Summary\":\"UEFI security update\"}]}")
        fi
        if ! applied "\$d2"; then
            entries+=("{\"Name\":\"Thunderbolt Controller\",\"DeviceId\":\"\$d2\",\"Vendor\":\"Intel\",\"Version\":\"31.00\",\"Flags\":[\"internal\",\"updatable\",\"needs-reboot\"],\"Releases\":[{\"Version\":\"33.00\",\"RemoteId\":\"lvfs\",\"Summary\":\"Dock stability update\"}]}")
        fi
        test \${#entries[@]} -gt 0 || exit 2
        printf '{"Devices":[%s]}\n' "\$(IFS=,; echo "\${entries[*]}")"
        exit 0 ;;
    update)
        test -n "\$target"
        echo "\$target" >> "\$state_file"
        echo "Successfully updated \$target"
        exit 0 ;;
    *) exit 1 ;;
esac
MOCKBIN
chmod 755 /usr/bin/fwupdmgr

"$helper" firmware fwupd-refresh >>helper-tests.log 2>&1
if "$helper" firmware fwupd-update "2e5dfda6e06db5951d9defd894a45dc737a76da7" "0.1.70" "0.1.99" 2>>helper-tests.log; then
    echo "FAIL: stale firmware target version was accepted" >&2; exit 1
else
    test "$?" = 42
fi
"$helper" firmware fwupd-update "2e5dfda6e06db5951d9defd894a45dc737a76da7" "0.1.70" "0.1.72" >>helper-tests.log 2>&1
grep -Fqx "2e5dfda6e06db5951d9defd894a45dc737a76da7" "$fw_state"

if "$helper" firmware fwupd-update-all "Fwupd 2e5dfda6e06db5951d9defd894a45dc737a76da7 0.1.70 0.1.72"$'\n' 2>>helper-tests.log; then
    echo "FAIL: stale fwupd-update-all plan was accepted" >&2; exit 1
else
    test "$?" = 42
fi
"$helper" firmware fwupd-update-all "Fwupd b7787ed5-7008-4da9-8475-b8779d835882 31.00 33.00"$'\n' >>helper-tests.log 2>&1
grep -Fqx "b7787ed5-7008-4da9-8475-b8779d835882" "$fw_state"

# Reset mock firmware state so the GUI run sees live firmware devices and updates
rm -f "$fw_state"

echo "Helper security, firmware & signed-repo transaction tests PASSED."

echo "=== [3/4] Launching LumenStore GUI on Xvfb & exercising all App Store flows ==="
# The image's package lists may be days old. This suite is not about bringing
# them up to date (store/auth-test is), so mark them as just checked.
touch /var/lib/apt/lists
bash /demo/start >run.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT

win=$(timeout 20 xdotool search --sync --onlyvisible --name '^Lumen Store$' | head -1)
xdotool windowfocus "$win" sleep .6

# Verify real Lumen.theme is mapped in process
grep -q 'Lumen.theme/Lumen' "/proc/$pid/maps"

# Wait for real async Debian APT catalog to finish loading
for _ in $(seq 1 60); do
    if grep -Fq 'Store: catalog-loaded' run.log; then break; fi
    sleep 0.25
done
grep -Fq 'Store: catalog-loaded' run.log
cat run.log | grep 'Store: catalog-loaded'

# Verify real catalog has >50,000 real Debian trixie packages
total_pkgs=$(sed -n 's/.*catalog-loaded total=\([0-9]*\).*/\1/p' run.log | tail -1)
test "${total_pkgs:-0}" -gt 50000
sleep 0.5
import -window "$win" main.png


# Search for 'gimp' in the search field
xdotool key alt+f
xdotool type --delay 55 'gimp'
sleep 0.8
grep -Fq 'Store: search=<gimp>' run.log
import -window "$win" search.png

# Open first search result (GIMP detail page) & wait for live screenshots.debian.net fetch
xdotool key Return
for _ in $(seq 1 40); do
    if grep -Fq 'Store: screenshots pkg=gimp' run.log; then break; fi
    sleep 0.35
done
grep -Fq 'Store: detail=gimp' run.log
grep -Fq 'Store: screenshots pkg=gimp' run.log
sleep 0.5
import -window "$win" detail.png

# Tab through the review command to the first available screenshot.
xdotool key Tab Tab space
lwin=$(timeout 10 xdotool search --sync --onlyvisible --name 'GIMP .*Screenshot' | head -1)
xdotool windowfocus "$lwin" sleep 1.0
import -window "$lwin" lightbox.png
# Click Close button on lightbox (840x580 non-flipped y=16..48 => from top y=532..564, x=728..820)
xdotool mousemove --window "$lwin" 774 548 sleep .08 mousedown 1 sleep .08 mouseup 1 sleep .3
xdotool windowfocus "$win" sleep .3

# Navigate to Firmware through the Browse menu
xdotool key alt+u
sleep 0.5
grep -Fq 'Store: view=Firmware' run.log
grep -Fq 'Store: firmware-loaded installed=1 devices=2 updates=2' run.log
import -window "$win" firmware.png

# Navigate to Repositories through the Browse menu
xdotool key alt+k
sleep 0.5
grep -Fq 'Store: view=Repositories' run.log
import -window "$win" repositories.png

# Close first instance and launch with fixture .deb to test Local .deb Inspector + real Confirmation + Install!
kill "$pid" 2>/dev/null || true
wait "$pid" 2>/dev/null || true

echo "=== [4/4] Exercising Local .deb Inspector, Confirmation Modal & Real Disposable Install ==="
bash /demo/start -LocalDeb "$work/lumen-fixture-demo_1.0.0-1_all.deb" >run-deb.log 2>&1 &
pid=$!
win=$(timeout 20 xdotool search --sync --onlyvisible --name '^Lumen Store$' | head -1)
xdotool windowfocus "$win" sleep .6

for _ in $(seq 1 60); do
    if grep -Fq 'Store: local-deb pkg=lumen-fixture-demo ok=1' run-deb.log; then break; fi
    sleep 0.25
done
grep -Fq 'Store: local-deb pkg=lumen-fixture-demo ok=1' run-deb.log
sleep 0.5
import -window "$win" localdeb.png

# Wait for the catalog too. The initial review must have a current snapshot.
for _ in $(seq 1 60); do
    if grep -Fq 'catalog-loaded total=' run-deb.log; then break; fi
    sleep .25
done
xdotool key Tab space
sleep .6
grep -Fq 'Store: preview-ready action=install-deb' run-deb.log
import -window "$win" confirm.png
# Return and Escape both cancel. Only a deliberate choice applies the plan.
xdotool key Tab space
for _ in $(seq 1 60); do
    if grep -Fq 'Store: transaction-done action=install-deb status=0' run-deb.log; then break; fi
    sleep 0.35
done
grep -Fq 'Store: transaction-done action=install-deb status=0' run-deb.log

# Verify package is genuinely installed inside the disposable container!
dpkg-query -W -f='${Status}\n' lumen-fixture-demo | grep -Fq 'install ok installed'
test -f /usr/share/lumen-fixture-demo/README.txt

# Cleanly remove fixture repo via helper as final check
"$helper" sources remove-repo fixture-repo "$(digest /etc/apt/sources.list.d/lumen-store-fixture-repo.sources)" >>helper-tests.log 2>&1
test ! -e /etc/apt/sources.list.d/lumen-store-fixture-repo.sources
test ! -e /etc/apt/keyrings/lumen-store-fixture-repo.gpg

# Verify no unhandled GNUstep exceptions occurred in either GUI run
if grep -Ei 'exception|unrecognized selector' run.log run-deb.log; then exit 1; fi

# Verify screenshots are distinct and non-blank
for shot in main.png search.png detail.png repositories.png firmware.png localdeb.png confirm.png; do
    test -s "$shot"
done
test "$(differing main.png detail.png)" -gt 20000
test "$(differing main.png repositories.png)" -gt 20000
test "$(differing main.png firmware.png)" -gt 20000
test "$(differing main.png localdeb.png)" -gt 20000

echo "ALL LUMEN STORE VERIFICATION CHECKS PASSED!"
