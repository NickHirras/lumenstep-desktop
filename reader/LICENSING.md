# Lumen Reader Licensing & Upstream Attribution

## Principal License

Lumen Reader (`reader/`) is licensed under **GNU General Public License version 3 or later (`GPL-3.0-or-later`)**.

This matches upstream GNUstep **Grr** (`grr.app` 1.0-3, `GPL-3+`) and is fully compatible with:
- **LumenKit** (`kit/LumenKit.h`, `LGPL-2.1-or-later`, via LGPL-2.1 §3)
- **LumenStep Theme** (`theme/`, `LGPL-2.1-or-later`)
- **GNUstep Base / GUI / Back** (`LGPL-2.1-or-later`)

## Upstream Components Evaluated & Reused

| Component | Upstream Version & Source | License | Disposition |
| --- | --- | --- | --- |
| **GNUstep Grr** (`grr.app`) | Debian Trixie `grr.app` `1.0-3` (`https://gap.nongnu.org/grr/`) | `GPL-3.0-or-later` | **Reused & modernized:** Directly reuses `Resources/Data/HTML-Entities.plist` (252 named HTML4/XHTML entities, preserved at `reader/Resources/HTML-Entities.plist` and bundled in `LumenReader.app/Resources/HTML-Entities.plist`). Evolves Grr's non-executing `NSString+TolerantHTML` concept into `LRHTMLRenderer` and implements legacy Grr `Database.plist` migration (`LRStore`). Upstream copyright file is preserved verbatim in `reader/UPSTREAM-COPYRIGHT`. |
| **GNUstep RSSKit** (`rsskit`) | Debian Trixie `rsskit` `0.4-3` (`https://gap.nongnu.org/grr/`) | `LGPL-2.1-only` (library), `GPL-2-only` (`NewRSSArticleListener.h`) | **Evaluated and replaced (not linked or vendored):** Replaced by `LRFeedParser` + `LRFeedFetcher` on top of GNUstep Foundation (`NSXMLParser` + `/usr/bin/curl`). Reasons: (1) `librsskit0d`/`librsskit-dev` are not preinstalled in `localhost/lumen-desktop`; (2) `RSSKit`'s `RSSFeed+Fetching.m` passes XML directly to `NSXMLParser` without rejecting DTD/XXE/Billion-Laughs and uses deprecated `NSURLHandle` without redirect protocol allowlists or size/timeout ceilings; (3) `RSSKit`'s `LGPL-2.1-only` / `GPL-2-only` mix creates license friction with `GPL-3.0-or-later`. |
| **LumenKit** | Local repo `kit/LumenKit.h` | `LGPL-2.1-or-later` | **Reused:** Shared AppKit color, typography, drawing, text-fitting (`LMFit`), and unified header (`LMHeaderClass`) primitives. |
| **LumenHeader & LumenMenus** | Local repo `desktop/LumenHeader.m`, `desktop/LumenMenus.m` | `GPL-2.0-or-later` | **Runtime integration:** Loaded dynamically by `LumenKit` / `Lumen.theme` when running in the LumenStep native Wayland session. |

## Notices

- Complete upstream GNUstep Grr Debian copyright notice is preserved in [UPSTREAM-COPYRIGHT](UPSTREAM-COPYRIGHT).
- Every original source file and script in `reader/` carries an explicit `SPDX-License-Identifier: GPL-3.0-or-later` header.
