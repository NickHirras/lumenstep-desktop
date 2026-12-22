#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Keep all work in one function so a truncated download fails closed.
install_lumenstep() (
    set -euo pipefail
    export LC_ALL=C
    die() { printf 'LumenStep: %s\n' "$*" >&2; exit 1; }
    local arch suite base tmp digest package
    local elevate=()
    case "${1:-}" in
        --help) echo 'Usage: bash install.sh [trixie|sid]'; exit ;;
    esac
    (( $# <= 1 )) || die 'Unexpected arguments. See --help.'
    source /etc/os-release
    [[ $ID == debian ]] || die 'Requires Debian.'
    arch=$(dpkg --print-architecture)
    [[ $arch == amd64 || $arch == arm64 ]] || die 'Requires amd64 or arm64 Debian.'
    case "${VERSION_CODENAME:-}:${1:-}" in
        trixie:|trixie:trixie) suite=trixie ;;
        :sid|sid:sid|forky:sid) suite=sid ;;
        *) die 'Requires Debian 13. On Debian unstable, explicitly pass sid.' ;;
    esac
    for cmd in curl sqv sha256sum; do
        command -v "$cmd" >/dev/null || die "Install curl, ca-certificates and sqv first."
    done
    if (( EUID )); then
        command -v sudo >/dev/null || die 'Use sudo or run the reviewed script as administrator.'
        elevate=(sudo)
    fi
    base=https://lumenstep.org/apt/$suite
    tmp=$(mktemp -d)
    trap 'rm -rf -- "$tmp"' EXIT
    cd "$tmp"
    fetch() { curl --proto '=https' --proto-redir '=https' --fail --silent --show-error --location --retry 2 "$1" -o "$2"; }
    echo "Verifying the LumenStep archive for Debian $suite..."
    fetch https://lumenstep.org/lumenstep-archive.gpg archive.gpg
    echo '449e0bc43b06103960524e2524c6d8ad5a68e13784af6834f038c47d093a8e14  archive.gpg' | sha256sum -c -
    fetch "$base/SHA256SUMS" SHA256SUMS
    fetch "$base/SHA256SUMS.asc" SHA256SUMS.asc
    sqv --keyring "$tmp/archive.gpg" --signature-file SHA256SUMS.asc SHA256SUMS
    grep -q "_$arch\.deb$" SHA256SUMS || die "The current release has no $arch packages."
    read -r digest package < <(awk '/  \.\/lumenstep-archive_/ {print $1, substr($2,3)}' SHA256SUMS)
    [[ $digest =~ ^[a-f0-9]{64}$ && $package =~ ^lumenstep-archive_[0-9][0-9a-z.+~-]*_all\.deb$ ]] || die 'Invalid installer manifest.'
    fetch "$base/$package" "$package"
    echo "$digest  $package" | sha256sum -c -
    echo 'Adding the LumenStep APT source and its dedicated public key.'
    echo 'Review the desktop installation plan before confirming.'
    "${elevate[@]}" apt-get install -y --no-remove "./$package"
    "${elevate[@]}" apt-get -o APT::Update::Error-Mode=any update
    "${elevate[@]}" apt-get install lumenstep-desktop </dev/tty
    echo 'Reboot on a fresh install, or log out. Choose LumenStep at the login screen.'
)
install_lumenstep "$@"
