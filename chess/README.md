# Lumen Chess

**Lumen Chess** is a native Objective-C / AppKit / LumenKit chess application built for **LumenStep Desktop** on **native Wayland** (`libgnustep-wayland`), replacing legacy GNUstep `Chess.app` with a modern unified-header interface, original scalable vector Staunton pieces, full FIDE chess rules, local two-player play, and asynchronous Debian **Stockfish** UCI support.

## Screenshots

Captured on headless native Wayland (`labwc-native`, XWayland disabled, `DISPLAY` unset) via [`chess/test.sh`](test.sh):

| Starting position (Lumen Slate) | Midgame vs Stockfish 17 (legal move indicators) |
| --- | --- |
| [![Lumen Chess opening position](screenshots/01-start-slate.png)](screenshots/01-start-slate.png) | [![Lumen Chess midgame vs Stockfish](screenshots/02-computer-midgame.png)](screenshots/02-computer-midgame.png) |
| **Stockfish Hint & Native Wayland Global Menu** | **Inline Promotion Picker (Warm Walnut)** |
| [![Stockfish hint arrow and global menu](screenshots/03-hint-global-menu.png)](screenshots/03-hint-global-menu.png) | [![Inline pawn promotion picker in Warm Walnut](screenshots/05-promotion-walnut.png)](screenshots/05-promotion-walnut.png) |

Also verified at full maximized scale: [`screenshots/04-maximized.png`](screenshots/04-maximized.png).

## Features

- **Native LumenStep UI & Wayland Integration**
  - Built in Objective-C with GNUstep AppKit and [`kit/LumenKit.h`](../kit/LumenKit.h).
  - Unified window header via `LumenHeader.bundle` (`LMHeaderClass()` + `-ownsHeaderPoint:`), with window dragging, double-click maximize, traffic lights, mode toggle, and quick action pills.
  - Native Wayland global menus (`Chess`, `Game`, `View`) exported over KDE AppMenu / DBusMenu via `Lumen.theme` + `LumenMenus.bundle`.
  - Responsive layout that scales cleanly from `840×600` to maximized `1600×1000+` with razor-sharp vector pieces rendered via AppKit `NSBezierPath` / Cairo.
- **Original Vector Staunton Artwork & Board Themes**
  - 100% original Staunton chess piece silhouettes drawn procedurally in [`LCPieceArt.m`](LCPieceArt.m) with ivory/obsidian shading, inner specular contours, and soft base shadows.
  - Three curated board themes: **Lumen Slate**, **Warm Walnut**, and **Tournament Sage**, with toggleable coordinates (`a–h`, `1–8`) and legal move indicators.
- **Complete FIDE-Legal Rules Engine** ([`LCChessEngine.m`](LCChessEngine.m))
  - Legal move generation verified against standard Perft benchmarks (`Perft(1)=20`, `Perft(2)=400`, `Perft(3)=8902`, Kiwipete `Perft(1)=48`, `Perft(2)=2039`).
  - Kingside and queenside castling (checking rights, empty path, not in check, not passing through or landing on attacked squares).
  - En passant captures (including horizontal discovered-check pin legality).
  - Inline **Pawn Promotion Picker** (Queen, Rook, Bishop, Knight — click or press `Q`/`R`/`B`/`N`, `Esc` to cancel).
  - Full game termination detection: Check, Checkmate, Stalemate, 50-move rule, Threefold repetition (with legal-EP repetition keys), Insufficient material, Resign, and Draw agreement.
- **Play Modes & Computer Engine** ([`LCUCIEngine.m`](LCUCIEngine.m))
  - **vs Computer**: Asynchronous non-blocking UCI bridge to Debian's `/usr/games/stockfish` with 5 strength levels (`Beginner 1320`, `Casual 1550`, `Club 1900`, `Strong 2300`, `Master Max`), selectable White/Black side, and on-demand **Hint** arrows (`Ctrl+H`).
  - **Built-in Fallback AI**: If Stockfish is not installed (or `LUMEN_CHESS_ENGINE=builtin`), Lumen Chess transparently falls back to its built-in Negamax + Alpha-Beta + piece-square table engine so computer play always works.
  - **Local 2 Players**: Pass-and-play mode on a single board with optional board flipping (`Ctrl+F`).
- **History, Undo/Redo, and Save/Load**
  - Scrollable two-column Standard Algebraic Notation (SAN) move list with click-to-inspect history review (`|<`, `<`, `>`, `>|`, plus a `"Return to Live Position"` banner).
  - Smart **Undo** (`Ctrl+Z`, undoes both computer reply and human move in vs-Computer mode) and **Redo** (`Ctrl+Shift+Z`).
  - Full **PGN** and **FEN** export/import (`Ctrl+S` Save Game, `Ctrl+O` Open Game, `Ctrl+Shift+C` Copy FEN, `Ctrl+Shift+V` Paste FEN/PGN), plus captured pieces and material advantage badges.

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

This builds an isolated image (`localhost/lumen-chess-isolated:v1`, `--jobs 2`, leaving `localhost/lumen-desktop:latest` untouched), runs 91 FIDE/Perft/PGN/FEN/UCI unit tests, exercises live native Wayland gameplay/menus/hints/undo/promotion/PGN loading/maximize, and writes screenshots to `build/chess/screenshots/` and stripped showcase copies to `chess/screenshots/`.

## Parent Integration Notes

Because this module is self-contained inside `chess/` (+ ignored `build/chess/`), the parent desktop integration only needs to wire:

1. **`desktop/Containerfile`**:
   - Add `stockfish` to `apt-get install` (optional/recommended for UCI play).
   - `COPY chess chess` and `RUN bash chess/build.sh && cp -r build/chess/LumenChess.app /opt/`
2. **`desktop/config/rc.xml`**:
   ```xml
   <windowRule identifier="LumenChess" title="Chess">
     <action name="SetDecorations" decorations="border"/>
   </windowRule>
   ```
3. **`desktop/shell.py`**:
   ```python
   'Chess': ('LumenChess', ['bash', 'chess/start', '-GSBackend', 'libgnustep-wayland']),
   ```
4. **`desktop/art.py`**: Add a dock icon for `'Chess'` if adding it to the dock, or expose it under the Applications launcher.
5. **Debian packaging (`login/`)**: Package `/opt/LumenChess.app` (and `chess/start`) as `lumenstep-chess` with `Recommends: stockfish`.

## Known Gaps & Scope Notes

- **Parent desktop wiring intentionally deferred**: `desktop/Containerfile`, `desktop/config/rc.xml`, `desktop/shell.py`, `desktop/art.py`, `lumen`, and `login/` were not edited per isolation scope.
- **No chess clock / time controls or sound effects**: Current release focuses on untimed casual/study games and full FIDE legality; Fischer increment clocks and optional move audio can be added in a follow-up.
- **PGN variations**: When importing PGN files, nested sideline variations `(...)` and comments `{...}` are stripped so the main line replays cleanly; full variation tree browsing is not yet implemented.
- **Opening book / Syzygy tablebases**: Stockfish runs with its bundled Debian NNUE weights (`Threads=1`, `Hash=32`) without external opening books or Syzygy tablebase files.
- **Save/Open modal dialogs**: `NSSavePanel` / `NSOpenPanel` work interactively in GUI sessions; automated headless testing verifies file loading via `-LCFile` and PGN/FEN serialization round-trips in unit tests.
