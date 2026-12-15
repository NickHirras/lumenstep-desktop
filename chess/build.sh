#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

app="build/chess/LumenChess.app"
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenChess;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Chess";
    ApplicationDescription = "Native GNUstep and LumenKit Chess application for LumenStep";
    NSTypes = (
        {
            NSUnixExtensions = ( "pgn" );
            NSRole = Editor;
            NSHumanReadableName = "Portable Game Notation";
        },
        {
            NSUnixExtensions = ( "fen" );
            NSRole = Editor;
            NSHumanReadableName = "Forsyth-Edwards Notation";
        }
    );
}
PLIST

sources=(
    chess/main.m
    chess/LCChessEngine.m
    chess/LCUCIEngine.m
    chess/LCPieceArt.m
    chess/LCBoardView.m
    chess/LCWindow.m
)

flags="$(gnustep-config --objc-flags) -std=gnu11 -O2 -Wall -Ichess -Ikit"
libs="$(gnustep-config --gui-libs) -lm"

gcc $flags -o "$app/LumenChess" "${sources[@]}" $libs
rm -f "$app/LumenChess.d"
chmod 755 "$app/LumenChess"
echo "Built $app/LumenChess"
