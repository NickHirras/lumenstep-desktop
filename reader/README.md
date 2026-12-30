# Reader

Reader is a native RSS and Atom library for LumenStep, derived from GNUstep Grr. It uses AppKit on Wayland, the desktop header and global menus. Run `./lumen reader` for the disposable sample library. Personal sessions start empty.

![Reader displaying feed subscriptions and saved offline articles](../docs/screenshots/tour/reader.webp)

Reader features the unified 48-unit header, an interruptible Reading Mode spring carriage (`LMTransition`), `formHost` Subscribe/Feed Settings reveals, an in-window `Aa` typography popover (`Auto · Paper · Sepia · Night`), star-pop physics, dark-mode link contrast, inline `LMLoadingIndicator` single-feed checks, and calm delayed wavy `LMProgress` multi-feed refresh states.

## Read and organize

* A new library opens to **What do you like to read?**, a calm interest picker with 12 curated topics (**World News**, **Technology**, **Linux & Open Source**, **Science & Space**, **Design**, **Indie Blogs**, **Culture & Essays**, **Gaming**, **Business & Finance**, **Food & Cooking**, **Sports**, **Comics**), a live preview with **Customize feeds**, and a 1-click **Start with Essentials** default. Nothing connects to the network until you start. Later, choose **Add Feeds…** (or **Ctrl+Shift+D**) for the unified **Discover | By Address** panel: browse the built-in catalog offline, press **Return** to search **Feedly**'s public feed index alongside a **Feedle** topic feed, or paste a site/platform address (including Substack, YouTube channels, Bluesky, Mastodon, and GitHub repositories). Press **Ctrl+N** to jump directly to **By Address** for a custom title and folder. Enter a new folder name to create a group. Select the folder to browse its feeds together. **Reader → Feed Settings…** edits the selected subscription's address, custom title and folder. **Reader → Unsubscribe Selected Feed** keeps a local copy. **Restore Last Subscription** returns it with its articles and markers, even after restart. Subscribing to its address also restores it.
* Use the sidebar button or **Ctrl+B** to hide or show the folders and articles. Drag a divider to resize a pane, drag past its minimum to fold it, or click the arrow to fold or reopen it. Narrow and portrait windows show one page at a time. Returning to landscape restores your choices. **View → Reset Sidebar** restores the defaults.
* **F6** and **Shift+F6** cycle panes. Use arrows to browse, **Ctrl+arrow** to focus a row without selecting it, **Return** to open and **Escape** to return. Narrow windows offer **Folders** and **Articles**. The **More** menu and **F10** provide commands that no longer fit.
* **Ctrl+F** or **/** searches downloaded titles, authors, feed names and text. **Ctrl+1**, **Ctrl+2** and **Ctrl+3** select All, Unread and Favorites within the current scope. Escape clears search after leaving detail. Clearing returns to the previous article and position.
* Use **J** and **K** for next and previous, **M** for read status and **F** for favorites. Browsing marks articles read except in Unread, where **M** removes the current article from the results. **Ctrl+Shift+A** marks only visible results read. **Ctrl+Z** and **Ctrl+Shift+Z** undo and redo explicit marker changes.
* **R** or **Ctrl+Shift+R** enters Focus. Use **Aa** (**T** or **Ctrl+Shift+T**) for type size, serif and paper choices. **Ctrl++**, **Ctrl+−**, Ctrl+scroll and pinch adjust size; **Ctrl+0** resets it. System follows the live desktop palette. In the article use **Tab** and **Shift+Tab** for links, then Return. **Ctrl+O** opens the original article, **Ctrl+Shift+L** copies its address, and **Ctrl+P** (**Article → Print Article…**) opens the Print sheet with **Editorial Serif** or **Sans-Serif** paper typography.
* **Ctrl+Shift+S**, **Article → Summarize** or **Summarize** in the article bar shows three or four points in a card above the article. The card names the on-device model and follows the reading theme. **Copy Summary** copies plain text. **Dismiss** or Escape removes the card.
* **Ctrl+R** refreshes subscriptions. Reader checks up to two feeds at once, with conditional requests for unchanged feeds. The status area shows progress, Cancel and Retry. Closing stops outstanding reads. Completed articles stay available. The offline switch disables feed requests.
* **Ctrl+I** imports a feed list (an OPML file, which most readers can write), skipping existing addresses. **Ctrl+E** exports active subscriptions to one. **Reader → Import Classic Grr Library…** also imports saved articles from a Grr Database.plist. Large libraries can take time to import or save.
* **File → Keep on Desktop**, also in a feed's context menu, places a [desktop widget](../docs/hig/widgets.md) for the selected feed or the feed of the selected article. It shows the unread count and newest headlines, and follows Reader's saved library without fetching. **Open Reader** opens the newest article. The widget never keeps or shows the feed address.
* Reader exports `org.lumenstep.MCP` (`org.lumenstep.reader`) for **Assistant** (`Super+A`) and **Desktop MCP (`lumen-mcp`)** (`reader_get_active_window`, `reader_list_articles`, `reader_read_article`, and `reader_open_article`), supporting live and offline article search, sanitized plain-text reading, undoable marker toggles, and 1-click **Open in Reader** citations without exposing feed URLs that may carry secret query tokens.

## Feeds as they are

Enter the address of a site or of its feed. When a page names a feed, Reader subscribes to that. `example.org` and `feed://` addresses work too. Feeds with common mistakes still open: letters in the older Windows encoding, a stray `&` or control character, and a damaged end, before which the articles are kept. A `<` that begins no element is shown as text, and an element or comment that never ends does not hide what follows it. An article without a date keeps the day Reader first saw it.

## Local storage

Reader keeps a private, unencrypted XML property list at `~/GNUstep/Library/LumenReader/Library.plist`. It includes cached content, markers, unsubscribed feeds and feed addresses. Treat the library and OPML exports as private, especially for feeds with secret query parameters. One writer locks the profile. Reading along and incoming feeds are written together within half a second on another thread, and closing writes what is left. A library over 8 MB is read on another thread too: the window is there at once and says that it opens your feeds. Saves use a private staged file and sync the file and directory. A damaged or newer library stays untouched. Check the file and restore a backup before reopening. Each active feed retains up to 250 recent articles, keeping favorites even beyond that limit.

## Security Hardening

- **Summaries Stay on This Device**: Only an installed **On This Device** model runs, in a sandbox without network access. Reader never uses a cloud model, a subscription command or a local model server for this. Article text goes to [local_summarize.py](../desktop/local_summarize.py) through a pipe, never as an argument or a file. The summary stays in memory and goes away, with any work in progress, when you change article, feed, folder or filter, lock the screen, close the window or quit. Without a model, **Ask Assistant…** puts the article in an unsent draft for you to review.
- **Zero Untrusted Markup Execution**: Never embeds a web view or JavaScript engine. Evolves Grr's non-executing HTML-to-`NSAttributedString` approach (`LRHTMLRenderer`), completely discarding `<script>`, `<style>`, `<iframe>`, `<object>`, `<embed>`, `<applet>`, `<svg>`, `<math>`, `<form>`, and `<template>` subtrees, stripping unsafe link schemes (`javascript:`, `data:`, `file:`, `vbscript:`), and never auto-fetching remote images/tracking pixels.
- **Strict XXE & XML Bomb Blocking**: Both `LRFeedParser` and `LROPMLCodec` reject XML payloads > 16 MiB or containing `<!DOCTYPE`, `<!ENTITY`, `<!ELEMENT`, or `<!ATTLIST` declarations before parsing, AND disable `[NSXMLParser setShouldResolveExternalEntities:NO]` with aborting entity delegate callbacks as defense in depth.
- **Hardened HTTP/HTTPS Transport**: `LRFeedFetcher` allows only `http://` and `https://` URLs, invokes `/usr/bin/curl` with `--proto =http,https --proto-redir =http,https`, `--max-redirs 5`, `--connect-timeout 8`, `--max-time 18`, and `--max-filesize` at 16 MiB. A file-size limit on the process stops an answer that unpacks to more. Six feeds load at once.

## Dependency List

No additional Debian packages are required beyond `localhost/lumen-desktop:latest`.

### Build Dependencies
- `gcc` / `gobjc` (GNU Objective-C compiler, `-std=gnu11`)
- `gnustep-make` (`gnustep-config`)
- `libgnustep-base-dev` (Foundation, `NSXMLParser`, `NSPropertyListSerialization`, `NSTask`)
- `libgnustep-gui-dev` (AppKit)
- `kit/LumenKit.h` (local repository header)
- `mail/LMSummary.h` and `mail/LMSummary.inc` (the summary card shared with Mail)

### Runtime Dependencies
- `libgnustep-base1.31`, `libgnustep-gui0.32`, `gnustep-back0.32-cairo`
- `libgnustep-wayland` bundle (`/usr/local/lib/GNUstep/Bundles/libgnustep-wayland-032.bundle`)
- `curl` (`/usr/bin/curl`, for async HTTP/HTTPS feed fetching)
- `desktop/local_summarize.py`, installed in `/usr/lib/lumenstep/desktop`, for summaries. Set `LUMEN_LOCAL_SUMMARIZE_HELPER` to use another copy.
- Google Sans Flex and Geist Mono from the LumenStep theme, with `fonts-inter` and `fonts-dejavu-core` for fallbacks and serif reading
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
- `LUMEN_READER_OFFLINE=1`: Disable outbound network fetches and online directory lookups, serving cached/demo articles and the built-in catalog.
- `LUMEN_READER_CATALOG_PATH`, `LUMEN_READER_DIRECTORY_URL`, `LUMEN_READER_FEEDLE_URL`: Override starter catalog path or directory/topic search base URLs (used for loopback testing).
- `-ReadingMode YES`, `-Theme Auto|Light|Sepia|Dark`, `-Serif YES`, `-ImportOPML <path>`, `-SubscribeURL <url>`, `-SelectArticle <id_or_query>`

## Verification

Build the theme with `./lumen build` and have a desktop test image available. Run `bash reader/test.sh`. Set `LUMEN_READER_TEST_IMAGE` to a desktop image containing Orca and the AT-SPI Python bindings to include the assistive client checks. Only the Orca keymap uses Xvfb in the native session.

The tests mount this checkout’s Reader and LumenKit, build the application and run isolated parser, storage and AppKit workflow checks. The server listens only on container loopback. Fixtures include HTTP 304, 503 followed by recovery, delayed responses and malformed input. Summaries run against a stand-in for the model and cover every card state, cancellation, locking and closing. The native session checks the new executable, global menu, keyboard, pointer, appearance, restart and exit.

Inspect `build/reader/unit-tests.log`, `labwc.log`, `reader-*.png` and, with Orca, `atspi.log` and `focus.log`. For a manual regression check, select text midway through a long article. Change size and theme, narrow and widen the window, refresh, search for a different item and clear the query. Verify that the selection and reading position return. Repeat with reduced motion and RTL.
