# Editor

Open **All Apps → Editor** or run `lumen-editor` with one or more existing files. Files opens plain text and Markdown here in personal sessions. Preview RTF in Files and use a separate rich-text application to edit it. Existing RTF documents remain untouched when upgrading. Editor runs locally and uses GNUstep AppKit, LumenKit and the installed US English Aspell dictionary.

Open **Editor → Settings** for application preferences. **Editor → Quit Editor** closes the application. **File → Close Tab** closes just the current tab.

## Working with text

Right-click inside a selection to keep it and open editing commands. A right-click outside the selection moves the caret. You can also press Shift+F10 or the Menu key. Hover or click **Lines**, **Markdown** or another submenu to see its commands beside the original menu. Move directly to a different row to switch submenus. Use the arrow keys to navigate, type the start of a command to highlight it, press Enter to choose it or Escape to close one level.

| Action | Shortcut |
| --- | --- |
| New tab, open, close tab | Ctrl+N or Ctrl+T, Ctrl+O, Ctrl+W |
| Previous or next tab | Ctrl+[ or Ctrl+] |
| Save, Save As | Ctrl+S, Ctrl+Shift+S |
| Undo, redo | Ctrl+Z, Ctrl+Shift+Z or Ctrl+Y |
| Find and replace, go to line | Ctrl+F, Ctrl+G |
| Zoom in, out, reset | Ctrl+= or Ctrl++, Ctrl+-, Ctrl+0 |

An unsaved tab takes its name from the first line containing a letter or number, without Markdown list or heading markers. It stays “Untitled” until there is one. Save suggests the same text as a filename, replacing characters that Linux, Windows or common USB formats reject. Once saved, the tab shows the filename.

Drag tabs to reorder them. The dot marks unsaved changes. Click the line and column in the status bar to jump to a physical line. Soft wraps leave the text unchanged. Click zoom, encoding, line ending or language to change it for this tab. Hold Ctrl while scrolling to zoom at the pointer. Pinch requires a backend that sends magnification events.

Find counts matches in the current tab on a worker thread as you type. The first match at or after the caret is selected while you type in Find. Previous and Next move the gold highlight between matches. Other matches on the page have a softer amber tint. Tints are drawn behind the text and never modify the document. “No results” means the pattern matched nowhere in the tab. **Replace** changes a matching selection or finds the next match. **Replace All** covers the entire tab. Regular expressions support capture references such as `$1`. Escape dismisses the bar and invalidates pending results.

Use **Edit → Lines** to work with selected lines. Spelling and autocorrect are opt-in for Plain Text and Markdown.

## Markdown

The formatting toolbar appears only in Markdown tabs. Open a `.md` file or choose **View → Language → Markdown**. Pasting recognizable Markdown into an empty, untitled tab with Automatic language also selects Markdown. Examples include a heading, a pair of list items, bold text or a table. Choose **Plain Text** before pasting to keep the text literal.

**Formatted** opens by default. Edit headings, emphasis, lists, link labels and table cells directly. Use the toolbar or **Edit → Markdown** to apply formatting. **Ctrl+B** toggles bold, **Ctrl+I** toggles italic and **Ctrl+K** inserts a link. With no selection, type over the selected placeholder. Save a new Markdown tab as `.md` to keep the same behavior when reopening it.

Switch between **Formatted** and **Source** in the status bar or the **View** menu. The choice stays with the tab. Both views edit the same Markdown text. Switching views leaves the file and undo history unchanged. Find, line and character counts, recovery and saving use the source. Use **Source** to edit link addresses, table structure or syntax outside the supported subset. Tables use tab stops and very wide cells can wrap. Formatting context can be incomplete where a long document crosses a layout page.

Turn off **Editor → Settings → Markdown Formatting** to hide the toolbar and view switch, disable paste detection and commands, and always show source. Syntax highlighting has its own setting. **File → Export Plain Text** saves a separate copy with common Markdown markers removed.

## Saving and recovery

New documents use UTF-8 without a BOM and LF. Open recognizes UTF-8 and UTF-16 BOMs and falls back to Latin-1 for invalid UTF-8 without a BOM. Use **File → Open with Encoding** for a different interpretation. The status bar controls conversion on the next save. Mixed line endings normalize to the first detected style. Editor refuses lossy conversion, unsafe replacement of linked files, and writes when the original changed on disk. Use **Save As** to keep a separate version. Atomic replacement preserves the group, ordinary permission bits, user extended attributes and POSIX access ACL. Special permission bits and security capabilities are not transferred.

Auto Save defaults to **Off**. Choose **Editor → Settings → Auto Save → After Delay → 1–5 seconds** to set the interval and enable delayed saving together. You can also save on focus changes or window blur and close. Explicitly closing a dirty tab offers a chance to save before discarding it. Quitting keeps untitled drafts. Recovery operates independently of Auto Save.

The private `LumenEditor` folder in GNUstep Application Support contains a session manifest and unencrypted drafts. Editor checks for changes every 750 ms while the event loop is running. An abrupt exit may lose work since the last successful checkpoint. Recovery writes complete drafts and syncs a new manifest before removing obsolete drafts. The lock keeps one session writer per account. Subsequent launches forward open requests. Preview sessions discard their temporary home on logout.

## Implementation and verification

LEBuffer decodes chunks into indexed pieces of up to 16,384 UTF-16 units. ASCII and Latin-1 pieces use single-byte storage. Each piece indexes its own line breaks. The text view loads a window of about 32,768 units and translates selections into document offsets. Counts and columns use AppKit UTF-16 units. Layout and token coloring are bounded. Very long multiline tokens can miss context. The document itself resides in memory. Large selections copied to the clipboard, regex searches, replace-all, undo and export can require additional memory. Loading, saving and recovery writes are synchronous.

Run `./lumen editor-test` with Podman. The test image builds Editor and the Lumen theme, tests the buffer, session, tools, spelling and views, then drives the app under Xvfb. It kills and relaunches a disposable instance, checks draft contents and selection, exercises save policies and edits across page boundaries. Run `./lumen editor` for an interactive nested Wayland session and `./lumen apps-test` for the desktop launcher checks.
