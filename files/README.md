# GWorkspace (Lumen Files)

Run `./lumen desktop-native` and click **Files** to use the native Wayland backend (`libgnustep-wayland`), or `./lumen personal` for persistent `~/Documents` browsing.

Run `./files/run live` from an X11 or XWayland session. Run `./files/run test` to exercise the viewer under Xvfb and capture `build/files/main.png`, `grid.png`, `search.png`, and `preview.png`. Run `bash files/run-verify` to compile the bundle and verify native Wayland interactions, `desktop/files-native-test`, `desktop/drag-test`, and `LUMEN_PERSONAL` persistence inside `localhost/lumen-desktop`.

## Features

Debian's GWorkspace executable runs with the Lumen GNUstep theme and the `FilesDemo.bundle` AppKit plugin (`files/FilesDemo.m`, `files/FilesTypes.inc`, `files/FilesMedia.inc`, `files/FilesQuickLook.inc`):

- **Sidebar & Favorite Locations**: Built-in Favorites (`Studio`/`Documents`, `Projects`, `Assets`, `Notes`) and Locations (`Archive`), plus user-pinned subfolders under **Pinned**. Pin or unpin folders via `Ctrl/Cmd+D`, **File → Pin to Favorites**, the Inspector action button, or by dragging a folder onto the sidebar Pinned drop zone. `Cmd+Click` or middle-click opens a location in a new tab.
- **Tabs**: Multi-tab browsing with independent folder path, back/forward history, selection, search query, view mode, and sort state per tab. Auto-hides when a single tab is open (preserving the default geometry) and opens via the toolbar `+` button, `Ctrl/Cmd+T`, **File → New Tab**, or **View → Show Tab Bar**. Close tabs with `×`, middle-click, or `Ctrl/Cmd+W`; cycle tabs with `Ctrl+Tab` / `Ctrl+Shift+Tab`.
- **Column, List, and Icon Views**: Switch views from the 3-way toolbar control, **View → As List / As Grid / As Columns**, or `Ctrl/Cmd+1`, `2`, `3`.
  - **List view**: Sortable `Name`, `Kind`, and `Date modified` column headers (folders first).
  - **Icon (Grid) view**: Responsive multi-column tiles with arrow-key selection.
  - **Column view (Miller columns)**: Side-by-side folder hierarchy columns from root to the active selection with independent vertical scrolling, horizontal auto-scroll, and Left/Right arrow navigation.
- **Breadcrumb Navigation**: Interactive footer path bar with root folder shortcut, ancestor navigation, `Cmd+Click` / middle-click to open an ancestor in a new tab, middle-segment ellipsis (`…`) for deep paths, and drop-target support onto any ancestor segment.
- **Quick Look via Space**: Press `Space` (or **File → Quick Look** / Inspector **Quick Look** button) to preview images (with pixel dimensions), in-window **video** playback (MP4, M4V, MOV, MKV, WebM, AVI, OGV, MPEG, TS, FLV, WMV, 3GP) with a floating dark-glass transport HUD, in-window **audio** playback (MP3, M4A, AAC, WAV, FLAC, OGG, Opus, AIFF, WMA, MKA) with embedded cover art and a live level visualizer, RTF documents, plain text/Markdown/code, folders (item listing), and packages/binaries (`.deb` metadata). Press `Space` or `Esc` to dismiss, `P`/`K` to play/pause, `M` to mute, `J`/`L` or `Shift+←`/`→` to seek ±5s, `←`/`→` to browse sibling items live, `↑`/`↓` to move by row (including in the icon grid), and `Return` to open folders or launch Editor for text and Markdown in personal mode.
- **Toggleable Inspector Panel**: Toggle via the toolbar button, **View → Hide/Show Inspector**, or `Ctrl/Cmd+I`. Displays image thumbnails, video poster frames and embedded audio artwork, live text snippets for RTF/Markdown/plain-text files, folder summaries, file metadata (`Modified`, `Size`, `Where`, `Duration`, `Dimensions`/`Artist`/`Lines`, `Access`), and quick actions.
- **Search**: Toolbar search box with inline `×` clear button (`Esc` also clears), matching filename and file kind. Defaults to **This Folder**; while searching, a toolbar scope pill switches between **This Folder** and **Subfolders** (recursive search showing relative subfolder paths, also via `Ctrl/Cmd+Shift+F`).
- **Bidirectional Drag and Drop**: Works in List, Icon, and Column views under both native Wayland and X11. Drag items out to other apps (such as Controls or Store for `Assets/Fieldwork.deb`), drag internal items onto folder rows/tiles, columns, sidebar favorites, tabs, or breadcrumbs to move them (`Alt`/`Ctrl` to copy), drag folders onto the sidebar Pinned drop zone to pin them, or drop files from external apps to copy them safely into the target folder without overwriting existing files.
- **Persistence**: In `LUMEN_PERSONAL` mode, pinned favorites, open tabs, active tab, per-tab view/sort mode, and Inspector/tab-bar visibility persist in GNUstep user defaults across relaunches.

## Filesystem access

In an installed LumenStep login, Files starts in your home directory. **File System** opens `/`. The sidebar uses XDG user folders, `/media`, `/mnt`, the GVfs mount directory and local Trash when available. **File → Move to Trash** uses GIO. Remote shares must already be mounted. Hidden entries and symbolic links remain filtered from ordinary listings. Recursive search from `/` is limited to its immediate children.

Nested personal sessions use their own Documents folder. The offline demo starts in a temporary `/tmp/Studio` workspace.
