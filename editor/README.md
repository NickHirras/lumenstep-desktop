# Editor

Open **All Apps → Editor** or run `lumen-editor` with one or more existing files. Files opens plain text and Markdown here in personal sessions. A file on a drive that answers late is read in the background: the window keeps working, says **Opening “Plan.md”…** with **Stop** at its foot, and names the place when it stops answering (see [Never wait for a disk](../docs/hig/workflows.md#never-wait-for-a-disk)). A document of last time that is on a drive, a disc, a share or an online account is read the same way after the window has come, so Editor starts when that place is slow or away, and the document comes back next time if it could not be read. Preview RTF in Files and use a separate rich-text application to edit it. Existing RTF documents remain untouched when upgrading. Editor runs locally and uses GNUstep AppKit, LumenKit and the installed US English Aspell dictionary.

![Editor highlighting matches in a Markdown journal on native Wayland](../docs/screenshots/tour/editor.webp)

Editor integrates adaptive horizontal tabs (`LMTabScrollView`, `LMTabItemButton`, `LMTabCloseButton`, `LMTabOverflowButton`, and `LMPillMark`) directly into the unified 48-unit header—promoting cleanly to a dedicated full-width row when tabs outgrow the header and scrolling horizontally with edge fades and an `All Tabs` count pill on overflow—alongside `LEBarButton` vector-icon toolbar controls (`LMControlMotion`), a `Formatted ↔ Source` traveling segment track, velocity-preserving `LMDisclosure` Find/Replace/Go-to-Line bars, `LEComparisonView` Version History, and calm delayed `LMLoadingIndicator` search feedback.

Open **Editor → Settings** for application preferences. **File → Close Tab** removes the current view from the session, asking before discarding unsaved edits or scratch notes. Closing the Editor window or choosing **Editor → Quit Editor** exits immediately and keeps the open documents and their drafts for next time. The window remembers its size and maximized state. The compositor chooses where it opens.

## Working with text

Right-click inside a selection to keep it and open editing commands. A right-click outside the selection moves the caret. You can also press Shift+F10 or the Menu key. Hover or click **Lines**, **Markdown** or another submenu to see its commands beside the original menu. Move directly to a different row to switch submenus. Use the arrow keys to navigate, type the start of a command to highlight it, press Enter to choose it or Escape to close one level.

| Action | Shortcut |
| --- | --- |
| New tab, open, close tab | Ctrl+N or Ctrl+T, Ctrl+O, Ctrl+W |
| New window, Open Beside | Ctrl+Shift+N, Ctrl+Alt+N |
| Version History | Ctrl+Shift+H |
| Start or end of document | Ctrl+Home, Ctrl+End. Hold Shift to extend the selection |
| Next or previous tab | Ctrl+Tab or Ctrl+Shift+Tab. Ctrl+] and Ctrl+[ also work |
| Move tab left or right | Ctrl+Shift+Page Up or Ctrl+Shift+Page Down |
| Change region, then move between controls | F6 or Shift+F6, then Tab or Shift+Tab |
| Close window and resume later, quit | Ctrl+Shift+W, Ctrl+Q |
| Save, Save As, Print | Ctrl+S, Ctrl+Shift+S, Ctrl+P |
| Undo, redo | Ctrl+Z, Ctrl+Shift+Z or Ctrl+Y |
| Find, replace, go to line | Ctrl+F, Ctrl+H, Ctrl+G |
| Zoom in, out, reset | Ctrl+= or Ctrl++, Ctrl+-, Ctrl+0 |

An unsaved tab takes its name from the first line containing a letter or number, without Markdown list or heading markers. It stays “Untitled” until there is one. Save suggests the same text as a filename, replacing characters that Linux, Windows or common USB formats reject. Once saved, the tab shows the filename.

A single document uses the header for its name. Opening a second document reveals the tab strip in the header; when more tabs are open than fit comfortably in the header, the strip promotes to its own full-width row below the header and restores the document title above. Tabs shrink down to a comfortable minimum with middle truncation and then scroll horizontally via mouse wheel or touchpad flicks, with edge fades and automatic active-tab reveal. New tabs open after the current tab. Drag tabs to reorder them (auto-scrolling at the strip edges) or drag vertically away from the strip to detach a tab into a new window; **View → Move Tab Left** and **Move Tab Right** also reorder from the keyboard, and middle-clicking a tab closes it. Open **All Tabs** (which displays the total count when overflowing) at the right and type the start of a name to jump to it. The dot marks unsaved changes. Click the line and column in the status bar to jump to a physical line. Soft wraps leave the text unchanged. Zoom and language belong to the view. Encoding and line endings apply to the whole document. Hold Ctrl while scrolling to zoom at the pointer. Pinch requires a backend that sends magnification events.

**Find** searches this document. Return moves forward and Shift+Return moves back. **Aa** opens the case, word, regular expression and wrapping options. Use **Replace** or the compact + button to reveal the second row.

Find counts matches in the current tab on a worker thread as you type. The first match at or after the caret is selected while you type in Find. Previous and Next move the gold highlight between matches. Other matches on the page have a softer amber tint. Tints are drawn behind the text and never modify the document. “No results” means the pattern matched nowhere in the tab. **Replace** changes a matching selection or finds the next match. **Replace All** covers the entire tab. Regular expressions support capture references such as `$1`. Escape dismisses the bar and invalidates pending results.

Use **Edit → Lines** to work with selected lines. Spelling and autocorrect are opt-in for Plain Text and Markdown.

**File → Keep on Desktop** places the saved file in a desktop widget. A document that has no file yet is kept as a note with its first 600 characters.

## Markdown

The formatting toolbar appears only in Markdown tabs. Open a `.md` file or choose **View → Language → Markdown**. Pasting recognizable Markdown into an empty, untitled tab with Automatic language also selects Markdown. Examples include a heading, a pair of list items, bold text or a table. Choose **Plain Text** before pasting to keep the text literal.

**Formatted** opens by default. Edit headings, emphasis, lists, link labels and table cells directly. Use the toolbar or **Edit → Markdown** to apply formatting. **Ctrl+B** toggles bold, **Ctrl+I** toggles italic and **Ctrl+K** inserts a link. With no selection, type over the selected placeholder. Save a new Markdown tab as `.md` to keep the same behavior when reopening it.

Switch between **Formatted** and **Source** in the formatting bar or the **View** menu. The choice stays with the tab. Both views edit the same Markdown text. Switching views leaves the file and undo history unchanged. Find, line and character counts, recovery and saving use the source. Use **Source** to edit link addresses, table structure or syntax outside the supported subset. Tables use tab stops and very wide cells can wrap. Formatting context can be incomplete where a long document crosses a layout page.

Turn off **Editor → Settings → Markdown Formatting** to hide the toolbar and view switch, disable paste detection and commands, and always show source. Syntax highlighting has its own setting. **File → Export Plain Text** saves a separate copy with common Markdown markers removed.

## Working across windows

Use **Window → Open Beside** to edit the same document in two places. For Markdown, try **Formatted** on one side and **Source** on the other. The views share text, Undo, file destination and save status. Each keeps its own selection, scroll position, zoom and formatting view. When the compositor cannot place the pair, Editor opens a linked tab. Right-click a tab for the same action. **Move Tab to New Window** takes a tab out of a group. **New Window** starts a fresh document.

Closing a tab asks about changes only when the last view of that document closes. Closing the last Editor window or quitting remembers the windows, tab order and unsaved drafts for next launch. The session contains one draft per edited document. A second request to open the same file brings an existing view forward.

## Version history

**File → Version History** compares the current source with earlier local versions. Press Up or Down to browse. Added and removed lines carry signs as well as color. On narrow windows choose Earlier or Current. Copy selected text or save an earlier version separately. Escape returns to the working document. **Restore This Version** first records the working copy, including unsaved changes. If another view edited it during preview, review the updated comparison and choose Restore again. Undo reverses the whole restore. Explicitly save when ready. Auto Save stays paused for the restored revision until you do.

History keeps up to 20 distinct previous versions, including the text before changed saves, Replace All and restores. Automatic saves take a milestone at most once per 15 minutes. **Clear History…** permanently removes this document's local versions after review. Draft recovery is independent. Files are identified by path and the last saved file fingerprint. External replacement or moving a file outside Editor can start a fresh history.

## Saving and recovery

**File → Recent Files** lists up to 12 recent paths used in Editor. Successful opens, explicit saves and exports add entries to the local history shared with Files. **Clear Recent** removes Editor’s activity from the shared history. Control retention and excluded folders in **System Settings → Privacy → Recent Files**. Older Editor releases stored a list without dates, so this menu starts fresh after upgrading. Saving an untitled document starts in `~/Documents` when available (or the last folder chosen), preselects the filename stem while leaving the extension visible, and suggests `.md` for Markdown notes.

New documents use UTF-8 without a BOM and LF. Open recognizes UTF-8 and UTF-16 BOMs and reads other text as Windows-1252, which older Windows files with curly quotes use, or as Latin-1 when Windows has no such character. Use **File → Open with Encoding** for a different interpretation. **View → Encoding** and **Line Endings** control conversion on the next save. The status bar shows them too when a file is stored in another way than UTF-8 with LF. Mixed line endings normalize to the first detected style. Editor refuses lossy conversion, unsafe replacement of linked files, and writes when the original changed on disk. When another app changes a file that has no unsaved edits, the document follows it as soon as its window is used again, and **Undo** brings the earlier text back. When that file changes while you have unsaved edits, your text stays on screen and the status row says so. **Choose…** there, or **Save**, asks what to keep. **Keep Both** saves your text beside the file as “Notes (2).md” and goes on in that copy. **Replace** puts your text in the file and keeps the other text in Version History. **Review Changes** opens Version History with the other text, so you can compare the two or copy parts of it. Auto Save waits until you have chosen. When the file was moved or deleted, the document counts as unsaved, so closing it asks, and **Save** asks where to put it. A failed save stays in the status row. **Save As** moves the tab to a different destination. Choosing the same file there replaces it after the panel asked, and history keeps the text that was in it. On online accounts and network folders, which report times and file numbers of their own, a file is recognized by its size and time of change. **Save a Copy** writes a separate file and leaves the original tab, its unsaved changes and its destination intact. Atomic replacement preserves the group, ordinary permission bits, user extended attributes and POSIX access ACL. Special permission bits and security capabilities are not transferred.

Auto Save defaults to **Off**. Choose **Editor → Settings → Auto Save → After Delay → 1–5 seconds** to set the interval and enable delayed saving together. You can also save on focus changes or window blur and close. Explicitly closing an edited tab (or retiring one of several open Editor windows holding unique edited tabs) presents a review: choose **Save** or **Save All**, **Cancel** or **Discard Changes**. Return and Escape cancel. Use Tab and Space to choose another action. Canceling a destination picker keeps all affected tabs open. Closing the Editor window or quitting keeps named and untitled drafts silently for the next launch, prompting only if recovery storage fails. Recovery operates independently of Auto Save. A change that Assistant made in a tab is never saved by Auto Save. It waits until you save it or undo it.

The private `LumenEditor` folder in GNUstep Application Support contains a session manifest, unencrypted drafts and a private, unencrypted Versions directory. These local copies do not protect against drive failure. Editor checks for changes every 750 ms while the event loop is running. An abrupt exit may lose work since the last successful checkpoint. Recovery writes complete drafts and syncs a new manifest before removing obsolete drafts. When drafts cannot be written, on a full disk for one, the status row says so and Editor tries again every 15 seconds. A manifest that cannot be read is set aside, and every draft comes back in an untitled tab. A document whose file is gone is mentioned at one start and returns when the file does. The lock keeps one session writer per account. Subsequent launches forward open requests. Preview sessions discard their temporary home on logout.

## Implementation and verification

LEBuffer decodes chunks into indexed pieces of up to 16,384 UTF-16 units. ASCII and Latin-1 pieces use single-byte storage. Each piece indexes its own line breaks. The text view loads a window of about 32,768 units and translates selections into document offsets. Counts and columns use AppKit UTF-16 units. Layout and token coloring are bounded. Very long multiline tokens can miss context. The document itself resides in memory. Large selections copied to the clipboard, regex searches, replace-all, undo and export can require additional memory. Regular recovery writes run on a serial worker using snapshots of the indexed pieces. While it writes, typing advances the live revision. The worker can clear the pending draft flag only for the revision it wrote. Version storage and comparison run synchronously and can require memory for whole documents. Explicitly saving files and committing a close or quit can still block on storage.

Run `./lumen editor-test` with Podman. The test image builds Editor and the Lumen theme, tests the buffer, session, tools, spelling and views, then drives the app under Xvfb. It kills and relaunches a disposable instance, checks draft contents and selection, exercises save policies and edits across page boundaries. With the desktop image built, run `bash editor/wayland-test` for headless native Wayland interactions and screenshots, `bash desktop/beside-test` for multi-output placement and `bash desktop/accessibility-test` for the AT-SPI and Orca tests. The accessible text is the displayed page. Run `./lumen editor` for an interactive nested Wayland session and `./lumen apps-test` for the desktop launcher checks.
