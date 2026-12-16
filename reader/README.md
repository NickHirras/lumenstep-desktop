# Lumen Reader

**Lumen Reader** is a modernized native Objective-C / GNUstep AppKit RSS & Atom feed reader for LumenStep, reimagining classic GNUstep **Grr** (`grr.app`) for native Wayland with **LumenKit**, unified headers (`LumenHeader`), and global menus (`LumenMenus` / `DBusMenu`).

## Features

- **Native Wayland & LumenStep Integration**: Launches with `-GSBackend libgnustep-wayland`, auto-loads `Lumen.theme`, attaches `LumenHeader` (with `ownsHeaderPoint:` interactive toolbar hit-testing), and exports the full application menu bar over `DBusMenu`.
- **Polished 3-Pane Editorial UI**:
  - **Subscription Sidebar**: Smart views (`All Articles`, `Unread`, `Favorites`), grouped folders, feed accent monograms, live unread count badges, and quick OPML Import/Export buttons.
  - **Article List**: Unread indicator dots, bold unread typography, relative timestamps, excerpts, per-view filters (`All`, `Unread`, `★`), live full-text search, and one-click favorite star toggling.
  - **Editorial Reader Pane**: Crisp typographic article header (monogram, feed name, author, timestamp, reading-time estimate) and selectable read-only `NSTextView` with adjustable text size (`A-`/`A+`), `Sans`/`Serif` typography toggle, and `Auto` (follows the desktop's light or dark appearance, the default) / `Light` / `Warm Sepia` / `Slate Dark` themes.
- **Distraction-Free Reading Mode**: Collapses sidebar and article list (`Focus` button or `r` / `Cmd+Shift+R`, `Esc` to exit) into a centered 760pt editorial column.
- **OPML 1.0/2.0 & Classic Grr Migration**: Import and export nested folder OPML subscription lists, plus import legacy GNUstep Grr `Database.plist` archives (`Reader -> Import Classic Grr Library…`).
- **Real Safe Async RSS/Atom Updates**: Supports RSS 2.0 (incl. `content:encoded`, `dc:creator`), Atom 1.0, and RSS 1.0/RDF via non-blocking background workers (concurrency capped at 2) with conditional `ETag` / `Last-Modified` (`304 Not Modified`) support.
- **Offline-First Persistence & Curated Demo Library**: Atomically persists subscriptions, articles, read markers, and favorites to `~/GNUstep/Library/LumenReader/Library.plist` (or `$LUMEN_READER_DATA_DIR/Library.plist`), and seeds a curated multi-folder demo library on first launch.

## Security Hardening

- **Zero Untrusted Markup Execution**: Never embeds a web view or JavaScript engine. Evolves Grr's non-executing HTML-to-`NSAttributedString` approach (`LRHTMLRenderer`), completely discarding `<script>`, `<style>`, `<iframe>`, `<object>`, `<embed>`, `<applet>`, `<svg>`, `<math>`, `<form>`, and `<template>` subtrees, stripping unsafe link schemes (`javascript:`, `data:`, `file:`, `vbscript:`), and never auto-fetching remote images/tracking pixels.
- **Strict XXE & XML Bomb Blocking**: Both `LRFeedParser` and `LROPMLCodec` reject XML payloads > 4 MiB or containing `<!DOCTYPE`, `<!ENTITY`, `<!ELEMENT`, or `<!ATTLIST` declarations before parsing, AND disable `[NSXMLParser setShouldResolveExternalEntities:NO]` with aborting entity delegate callbacks as defense in depth.
- **Hardened HTTP/HTTPS Transport**: `LRFeedFetcher` allows only `http://` and `https://` URLs, invokes `/usr/bin/curl` with `--proto =http,https --proto-redir =http,https`, `--max-redirs 5`, `--connect-timeout 8`, `--max-time 18`, and `--max-filesize 4194304`.

## Dependency List

No additional Debian packages are required beyond `localhost/lumen-desktop:latest`.

### Build Dependencies
- `gcc` / `gobjc` (GNU Objective-C compiler, `-std=gnu11`)
- `gnustep-make` (`gnustep-config`)
- `libgnustep-base-dev` (Foundation, `NSXMLParser`, `NSPropertyListSerialization`, `NSTask`)
- `libgnustep-gui-dev` (AppKit)
- `kit/LumenKit.h` (local repository header)

### Runtime Dependencies
- `libgnustep-base1.31`, `libgnustep-gui0.32`, `gnustep-back0.32-cairo`
- `libgnustep-wayland` bundle (`/usr/local/lib/GNUstep/Bundles/libgnustep-wayland-032.bundle`)
- `curl` (`/usr/bin/curl`, for async HTTP/HTTPS feed fetching)
- `fonts-inter`, `fonts-dejavu-core` (UI & serif/monospace reading typography)
- `build/Lumen.theme` (LumenStep theme)
- Optional LumenStep desktop bundles: `/opt/LumenHeader.bundle`, `/opt/LumenMenus.bundle`
- Optional external link opener: `xdg-open` (gracefully falls back to copying link to clipboard)

## Building & Running

```bash
# Build Lumen Reader (object compilation capped at -j2)
bash reader/build.sh

# Build with headless unit/security test binary
bash reader/build.sh --tests

# Launch on native Wayland (uses /opt/LumenReader.app/LumenReader with build/reader fallback)
bash reader/start

# Launch in offline demo mode or Focus Sepia mode
LUMEN_READER_OFFLINE=1 bash reader/start
bash reader/start -ReadingMode YES -Theme Sepia -Serif YES
```

### Environment Variables & CLI Defaults
- `LUMEN_READER_APP`: Override path to `LumenReader` executable.
- `LUMEN_READER_THEME`: Override path to `Lumen.theme`.
- `LUMEN_READER_BACKEND`: Override GNUstep backend (default: `libgnustep-wayland`).
- `LUMEN_READER_DATA_DIR`: Override offline persistence directory (default: `~/GNUstep/Library/LumenReader`).
- `LUMEN_READER_OFFLINE=1`: Disable outbound network fetches and serve cached/demo articles.
- `-ReadingMode YES`, `-Theme Auto|Light|Sepia|Dark`, `-Serif YES`, `-ImportOPML <path>`, `-SubscribeURL <url>`

## Verification & Tests

Run the full isolated Podman build, unit/security/HTTP test suite, and native Wayland verification + screenshot capture:

```bash
bash reader/test.sh
```

Outputs and screenshots are written strictly to ignored `build/reader/`:
- `build/reader/unit-tests.log` — RSS 2.0, Atom 1.0, RSS 1.0/RDF, XXE, Billion Laughs, OPML XXE, HTML XSS/link sanitization, Grr entity decoding, OPML round-trip, offline persistence, legacy Grr migration, and live loopback async HTTP + HTTP 304 tests.
- `build/reader/reader-demo-3pane.png` — Native Wayland 3-pane demo view with `LumenHeader`, `Lumen.theme`, and `DBusMenu`.
- `build/reader/reader-main.png` — Native Wayland 3-pane view after live async HTTP RSS 2.0 fetch.
- `build/reader/reader-focus-light.png` — Distraction-free Reading Mode (Light).
- `build/reader/reader-focus-sepia.png` — Distraction-free Reading Mode (Warm Sepia + Serif, verifying `build/reader` fallback).
- `build/reader/reader-focus-dark.png` — Distraction-free Reading Mode (Slate Dark).

## Parent Repo Integration Notes

To integrate Lumen Reader into the desktop image and shell (left to the parent integrator):
1. `desktop/Containerfile`: `COPY reader reader` and `RUN bash reader/build.sh && cp -r build/reader/LumenReader.app /opt/`
2. `desktop/config/rc.xml`: add a `<windowRule>` so labwc suppresses its duplicate server-side titlebar in favor of `LumenHeader`:
   ```xml
   <windowRule identifier="LumenReader" title="Lumen Reader">
     <action name="SetDecorations" decorations="border"/>
   </windowRule>
   ```
3. `desktop/shell.py`: add `'Reader': ('LumenReader', ['bash', 'reader/start'])` to `NATIVE_APPS` (and `desktop/art.py` icon if desired).
4. `LICENSING.md`: add a row referencing `reader/LICENSING.md` (`GPL-3.0-or-later`, modernized from GNUstep Grr `1.0-3`).
