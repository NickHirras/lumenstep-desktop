# Lumen Chess

Lumen Chess is a native Objective-C and LumenKit app for LumenStep on Wayland. Play locally with another person, against Stockfish, or against the built-in engine. The app draws its [original vector pieces](LCPieceArt.m) at the current board size.

![Lumen Chess board on native Wayland](../docs/screenshots/tour/chess.webp)

Chess features spatial piece pickup and travel springs (`LMSpringSpatialFast` / `LMSpringSpatialDefault`), fading legal-move dots, a single-shot `LMSpringImpulse` check pulse, `LMSegments` + `LMPillMark` strength and theme pills, and a calm shape-morphing `LMLoadingIndicator` pondering indicator.

## Play and review

Click a piece and its destination, drag it, or use the arrow keys from e2. Space or Return selects a piece and confirms a legal destination. Home and End reach the first and last displayed squares. Escape cancels a selection or promotion. Flip with Ctrl+F to change the direction of play without losing the selected square. Use Q, R, B or N to promote, or move through the picker with Up and Down and press Return.

F6 moves between the board and Moves. In a narrow or portrait window these occupy separate pages. In landscape, Ctrl+B shows or hides the Moves pane. Drag its divider to adjust the width or drag toward the window edge to fold it. Click the grip or drag inward to reopen. Escape cancels a drag. **View → Reset Moves Pane** restores automatic sizing. Page Up and Page Down on the board step through the game. In Moves, use the arrows to review or Ctrl+arrows to explore without changing the position. **Live** or Escape returns to play. Reviewing pauses any computer reply. Ctrl+Z undoes your turn, including a computer reply, and Ctrl+Shift+Z redoes it. A resignation or agreed draw is its own undo step.

Ctrl+S opens the save panel. PGN saves the live game and FEN saves the displayed position, including a position under review. Ctrl+Shift+C copies that position. Ctrl+O opens a file and Ctrl+Shift+V imports clipboard text. In computer mode the computer plays if it is its turn. For study, choose **2 Players** first.

Chess keeps a private checkpoint at `~/.local/state/lumenstep/chess/session.plist` with the live game, settings, window size and one previous game. Choose **Game → Restore Previous Game** after New or a successful import to swap games. Save a PGN to keep a game permanently. The checkpoint does not include undone moves or a pending promotion.

## Options and rules

* Use **Game** (or the sidebar segments and strength pills) to switch between Computer and 2 Players, choose White or Black, pick one of five strength levels, request a hint (Ctrl+H), resign or agree to a draw. Stockfish runs asynchronously with one thread, revealing a calm shape-morphing `LMLoadingIndicator` only when pondering exceeds 300 ms. When Stockfish is unavailable, the built-in alpha-beta engine runs on a worker thread. Set `LUMEN_CHESS_ENGINE=builtin` to try it.
* Use **View** (or the theme pill strip) for Lumen Slate, Warm Walnut and Tournament Sage, coordinates and legal move markers. Piece selection lift (`LMSpringSpatialFast`), committed click/keyboard/engine piece travel (`LMSpringSpatialDefault`), legal-move dot/ring fade (`LMSpringEffectsFast`) and check-square impulse highlights use analytical LumenKit springs, while drag-and-drop and Reduce Motion settle directly in 0 ms. The starting square remains selected when the board rotates, and Light/Dark appearance changes refresh live.
* The [rules engine](LCChessEngine.m) handles castling, en passant, promotion, checkmate, stalemate, repetition, insufficient material and the fifty-move rule. Tests include the initial position through perft depth 3 (8,902) and Kiwipete through depth 2 (2,039).
* The native board and move history expose virtual items through AT-SPI. A promotion temporarily replaces the square list with four choices. Status and review use the existing layout so feedback keeps the board and buttons in place.

## Dependencies

See [`chess/deps.txt`](deps.txt):
- Build/runtime base: `localhost/lumen-desktop:latest` (GNUstep Base/GUI 0.32, Cairo, `libgnustep-wayland-032.bundle`, `Lumen.theme`, `LumenHeader.bundle`, `LumenMenus.bundle`).
- Recommended runtime engine package: Debian `stockfish` (`/usr/games/stockfish`).

## Build & Run

### Build (`build/chess/LumenChess.app`)

Inside the LumenStep container environment (or any Debian 13 environment with GNUstep dev packages):

```bash
bash chess/build.sh
```

This builds `build/chess/LumenChess.app/LumenChess` with `Resources/Info-gnustep.plist`.

### Launch (`chess/start`)

```bash
bash chess/start
```

`chess/start` automatically:
1. Resolves the binary in order: `$LUMEN_CHESS_APP` → `/opt/LumenChess.app/LumenChess` → `/work/build/chess/LumenChess.app/LumenChess` → `<repo>/build/chess/LumenChess.app/LumenChess`.
2. Passes `-GSBackend libgnustep-wayland` (unless `-GSBackend` is explicitly supplied in arguments or `LUMEN_CHESS_BACKEND` is set).
3. Loads `Lumen.theme` and standard LumenStep GNUstep defaults.

Optional command-line defaults:
- `-LCMode computer|2p`
- `-LCDifficulty 0..4`
- `-LCTheme slate|walnut|sage`
- `-LCFile /path/to/game.pgn` (or positional `.pgn`/`.fen` path)

## Testing

Run the full isolated rootless Podman build, unit/Stockfish suite, and headless native Wayland integration & screenshot suite:

```bash
bash chess/test.sh
```

The test writes screenshots to `build/chess/screenshots/` and logs to `build/chess/test-out/`. It exercises perft, Stockfish, delayed replies, canceled searches, the built-in engine, file round trips, keyboard and pointer play, AT-SPI, Orca focus, appearance changes, compact mode and scaling. Use `LUMEN_CHESS_BASE` to reuse a prepared desktop image with the test dependencies. That path launches the worktree binary. Chess runs on Wayland. Only Orca uses a private Xvfb display, with speech and braille disabled.

## Scope

PGN imports replay the main line of the first game in a file, also past a third repetition or fifty quiet moves. Comments, variations and arbitrary tag metadata are not preserved. A position that cannot come up in a game, such as one where the side that just moved is in check, is refused. Games are untimed. The app adjudicates threefold repetition and the fifty-move rule automatically. The automated suite exercises the file commands directly, leaving interactive file panel navigation for manual checks.
