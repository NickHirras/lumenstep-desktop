#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Comprehensive verification suite executed strictly inside the disposable
# Podman container (localhost/lumen-store). Never touches host state.
set -euo pipefail

cd /out
rm -f run.log run-deb.log dbg.log dbg.png main.png search.png detail.png repositories.png localdeb.png confirm.png helper-tests.log

echo "=== [1/4] Building harmless fixture .deb & signed local APT repository ==="
work=/tmp/store-fixtures
rm -rf "$work"
mkdir -p "$work"/{deb-src/DEBIAN,deb-src/usr/share/lumen-fixture-demo,repo/pool/main,repo/dists/trixie/main/binary-amd64,badrepo/dists/trixie/main/binary-amd64,gnupg}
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
    dpkg-scanpackages --multiversion pool/main > dists/trixie/main/binary-amd64/Packages 2>/dev/null
    gzip -kf dists/trixie/main/binary-amd64/Packages
    apt-ftparchive \
        -o APT::FTPArchive::Release::Origin="LumenFixture" \
        -o APT::FTPArchive::Release::Label="LumenFixture" \
        -o APT::FTPArchive::Release::Suite="trixie" \
        -o APT::FTPArchive::Release::Codename="trixie" \
        -o APT::FTPArchive::Release::Architectures="amd64 all" \
        -o APT::FTPArchive::Release::Components="main" \
        release dists/trixie > dists/trixie/Release
    gpg --batch --yes --digest-algo SHA256 --clearsign -o dists/trixie/InRelease dists/trixie/Release
    gpg --batch --yes --digest-algo SHA256 -abs -o dists/trixie/Release.gpg dists/trixie/Release
)

# Build intentionally UNSIGNED repo to verify rejection & rollback
cp -r "$work/repo/pool" "$work/badrepo/"
cp "$work/repo/dists/trixie/main/binary-amd64/Packages"* "$work/badrepo/dists/trixie/main/binary-amd64/"
cp "$work/repo/dists/trixie/Release" "$work/badrepo/dists/trixie/Release"
unset GNUPGHOME

echo "=== [2/4] Verifying scoped privilege helper security boundaries ==="
helper=/usr/libexec/lumen-store-helper
digest() { sha256sum -- "$1" | cut -d' ' -f1; }
review_plan() {
    LC_ALL=C.UTF-8 apt-get -s --no-show-upgraded "$1" -- "$2" | grep -E '^(Inst|Remv|Conf|Purg) '
}
key_digest=$(digest "$work/fixture-repo.asc")

# Check policy status
"$helper" check-policy | grep -q 'OK '

# Unprivileged user cannot run mutating commands directly
if su -s /bin/bash lumen -c "$helper refresh" 2>/dev/null; then
    echo "FAIL: unprivileged user should not execute helper directly" >&2
    exit 1
fi

# Reject invalid package names / shell injection attempts
for bad in ';id' '../etc/passwd' 'foo bar' '-oAPT::Get::AllowUnauthenticated=true' 'UPPER' 'a'; do
    if "$helper" install-pkg "$bad" "invalid plan" 2>/dev/null; then
        echo "FAIL: helper accepted bad package name: $bad" >&2
        exit 1
    fi
done

# Reject HTTP (non-HTTPS) repos, file:// when marker absent, invalid keys, and non-.deb files
if "$helper" add-repo badhttp "http://example.invalid/debian" trixie main "$work/fixture-repo.asc" "$key_digest" 2>/dev/null; then
    echo "FAIL: helper accepted insecure http:// repository" >&2; exit 1
fi
if "$helper" add-repo badfile "file://$work/repo" trixie main "$work/fixture-repo.asc" "$key_digest" 2>/dev/null; then
    echo "FAIL: helper accepted file:// repo without root marker" >&2; exit 1
fi
echo "not a gpg key" > "$work/fake.gpg"
if "$helper" add-repo badkey "https://example.invalid/debian" trixie main "$work/fake.gpg" "$(digest "$work/fake.gpg")" 2>/dev/null; then
    echo "FAIL: helper accepted non-OpenPGP keyring file" >&2; exit 1
fi
if "$helper" install-deb "$work/fake.gpg" "$(digest "$work/fake.gpg")" "invalid plan" 2>/dev/null; then
    echo "FAIL: helper accepted non-.deb file" >&2; exit 1
fi

# Enable root-owned marker ONLY in this disposable test container to test local signed vs unsigned repo flows
mkdir -p /etc/lumen-store
touch /etc/lumen-store/allow-file-repos
chmod 644 /etc/lumen-store/allow-file-repos

# Unsigned repo MUST fail and roll back cleanly!
if "$helper" add-repo unsigned-test "file://$work/badrepo" trixie main "$work/fixture-repo.asc" "$key_digest" 2>>helper-tests.log; then
    echo "FAIL: helper accepted unsigned repository" >&2; exit 1
fi
test ! -e /etc/apt/sources.list.d/lumen-store-unsigned-test.sources
test ! -e /etc/apt/keyrings/lumen-store-unsigned-test.gpg

# Signed fixture repo MUST succeed, expose lumen-repo-widget, install & remove it, and remove repo cleanly!
"$helper" add-repo fixture-repo "file://$work/repo" trixie main "$work/fixture-repo.asc" "$key_digest" >>helper-tests.log 2>&1
if "$helper" add-repo fixture-repo "file://$work/badrepo" trixie main "$work/fixture-repo.asc" "$key_digest" 2>>helper-tests.log; then
    echo "Duplicate repository ID was accepted" >&2; exit 1
fi
test -f /etc/apt/sources.list.d/lumen-store-fixture-repo.sources
test -f /etc/apt/keyrings/lumen-store-fixture-repo.gpg
grep -Fq 'Signed-By: /etc/apt/keyrings/lumen-store-fixture-repo.gpg' /etc/apt/sources.list.d/lumen-store-fixture-repo.sources
! grep -qi 'trusted' /etc/apt/sources.list.d/lumen-store-fixture-repo.sources
apt-cache show lumen-repo-widget | grep -Fq 'Package: lumen-repo-widget'

if "$helper" install-pkg lumen-repo-widget "stale plan" 2>>helper-tests.log; then
    echo "Stale simulation was accepted" >&2; exit 1
else
    test "$?" = 42
fi
"$helper" install-pkg lumen-repo-widget "$(review_plan install lumen-repo-widget)"$'\n' >>helper-tests.log 2>&1
dpkg-query -W -f='${Status}\n' lumen-repo-widget | grep -Fq 'install ok installed'
"$helper" remove-pkg lumen-repo-widget "$(review_plan remove lumen-repo-widget)"$'\n' >>helper-tests.log 2>&1
! dpkg-query -W -f='${Status}\n' lumen-repo-widget 2>/dev/null | grep -Fq 'install ok installed'

echo "Helper security & signed-repo transaction tests PASSED."

echo "=== [3/4] Launching LumenStore GUI on Xvfb & exercising all App Store flows ==="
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
"$helper" remove-repo fixture-repo "$(digest /etc/apt/sources.list.d/lumen-store-fixture-repo.sources)" >>helper-tests.log 2>&1
test ! -e /etc/apt/sources.list.d/lumen-store-fixture-repo.sources
test ! -e /etc/apt/keyrings/lumen-store-fixture-repo.gpg

# Verify no unhandled GNUstep exceptions occurred in either GUI run
if grep -Ei 'exception|unrecognized selector' run.log run-deb.log; then exit 1; fi

# Verify screenshots are distinct and non-blank
for shot in main.png search.png detail.png repositories.png localdeb.png confirm.png; do
    test -s "$shot"
done
test "$(compare -metric AE main.png detail.png null: 2>&1 || test "$?" = 1)" -gt 20000
test "$(compare -metric AE main.png repositories.png null: 2>&1 || test "$?" = 1)" -gt 20000
test "$(compare -metric AE main.png localdeb.png null: 2>&1 || test "$?" = 1)" -gt 20000

echo "ALL LUMEN STORE VERIFICATION CHECKS PASSED!"
