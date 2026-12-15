# Licensing & Upstream Evaluation — Lumen Chess

## License Summary

| Component | Path / Package | License | Notes |
| --- | --- | --- | --- |
| **Lumen Chess application** | `chess/*.{h,m}`, `chess/tests/*`, `chess/{build.sh,start,test.sh,Containerfile}` | **GPL-2.0-or-later** | Original Objective-C / AppKit implementation written for LumenStep Desktop |
| **Original vector chess pieces** | `chess/LCPieceArt.{h,m}` | **GPL-2.0-or-later** | Original Staunton-inspired Bézier silhouettes drawn procedurally via AppKit `NSBezierPath` (no third-party raster or SVG assets) |
| **LumenKit helpers** | `kit/LumenKit.h` | **LGPL-2.1-or-later** | Shared LumenStep header-only AppKit drawing helpers |
| **GNUstep Base / GUI / Back** | Debian `libgnustep-*`, `libgnustep-wayland` | **LGPL-2.1-or-later** | System Objective-C runtime and AppKit libraries |
| **Stockfish** (external UCI engine) | Debian `stockfish` (`/usr/games/stockfish`) | **GPL-3.0-or-later** | Optional external subprocess communicated with solely via standard UCI text protocol over `stdin`/`stdout` pipes |

## Evaluation of Upstream GNUstep `chess.app`

Before writing Lumen Chess, Debian's packaged GNUstep Chess (`chess.app` 2.8-6+b2, from [GNUstep Application Project `ported-apps/Games/Chess`](https://github.com/gnustep/gap/tree/master/ported-apps/Games/Chess)) was inspected directly in the Debian 13 (`trixie`) container image:

1. **Restrictive & mixed legacy licensing**:
   - The AppKit front end carries the **Apple Sample Code License (`AML`)** (Copyright 2000–2017 Apple Computer, Gregory Casamento, Riccardo Mottola), which requires special distribution exceptions (as noted for TextEdit in [`LICENSING.md`](../LICENSING.md)).
   - Its embedded engine (`gnuchess.*`) carries the **1986–1988 pre-GPLv1 `GNU-CHESS-GPL`** license rather than modern GPL-2.0+/GPL-3.0+.
2. **Legacy UI & assets**:
   - The UI is tightly bound to a legacy OPENSTEP `Chess.nib` archive and fixed low-resolution 1990s raster `.tiff` sprites (`3d_board.tiff`, `white_king.tiff`, etc.) that do not scale cleanly or integrate with LumenKit unified headers and native Wayland resizing.
3. **No modern engine support**:
   - Its engine is hard-wired to legacy embedded GNU Chess rather than standard UCI (`stockfish`), and lacks modern features like PGN round-trip, SAN history review, inline promotion picker, hints, and multi-theme scalable boards.

Because of these licensing and architectural constraints, **zero code or assets from `chess.app` were reused**. Lumen Chess is a clean, original GPL-2.0-or-later native GNUstep/LumenKit application with original procedural vector artwork and a clean subprocess boundary to Debian's `stockfish` (GPL-3.0-or-later) over UCI.
