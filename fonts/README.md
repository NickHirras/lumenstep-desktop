# Fonts

Fonts (`LumenFonts`) is the GNUstep AppKit font browser for LumenStep. Launch it from the desktop or run `./lumen fonts` for a disposable nested desktop.

![Fonts showing typeface collections and specimen preview](../docs/screenshots/tour/fonts.webp)

Fonts features the unified 48-unit header, an `LMRowList` family browser with hover washes and spring favorite stars, an asymmetric `LMSegments` view switcher (`Sample · Sizes · Characters · Info`), pooled smooth specimen scaling, outlined/primary `LMBarButton` actions, and delayed shape-morphing `LMLoadingIndicator` indexing feedback.

## Browse and compare

Drag the divider to size the family list. Click its arrow or press **Ctrl+B** to fold or reopen it. A narrow or portrait window shows one pane at a time and restores your chosen layout when there’s room again.

Choose All Fonts, Favorites, User Installed, Sans-Serif, Serif, Monospace or Display above the family list. Classification uses spacing and family names. **Ctrl+F** searches within that collection by family, classification, full name, style, foundry, PostScript name, format or filename. Escape clears the search. Up and Down browse families. Return opens the selected family. Use **F6** to switch panes, or Back in a compact window. Pick a style below the family name.

Click a star, press Space on a family row or use **Ctrl+D** to toggle a favorite. The existing array of family names in `$XDG_CONFIG_HOME/lumenstep/fonts-favorites.plist` is retained, including names temporarily missing from this machine. A list that can no longer be read is renamed `fonts-favorites-damaged.plist` when you next change a favorite, and a new list starts.

| Shortcut | View |
| --- | --- |
| Ctrl+1 | **Sample** shows editable text, a character sample and a comparison at 24, 16 and 12 pt. Choose a preset or type your own sample. Pinch or Ctrl+scroll over the rendered sample to change its size, drag the slider, use its arrows or enter 12–68 pt and press Return. Ctrl+plus, Ctrl+equals and Ctrl+minus step by four points. Ctrl+0 returns to 32 pt. |
| Ctrl+2 | **Sizes** compares the same text at eight sizes from 11 to 56 pt. |
| Ctrl+3 | **Characters** shows a Latin and punctuation sample. Click a cell or use arrows, Home and End. The inspector gives the character and Unicode value. A cross marks missing coverage. Ctrl+C copies a supported character. |
| Ctrl+4 | **Info** shows the face, source file, version, Unicode coverage, language tags and available designer, manufacturer, copyright and license records. Coverage counts encoded Unicode characters. |

Fontconfig supplies the catalog, face indexes and coverage. AppKit renders the samples, each in the font itself even for the family of the interface, and may substitute a fallback when a face or script is unavailable. The Font menu also copies the full name or the sample text, or opens **Print Sample…** (`Ctrl+P`) to print a vector character set, optical waterfall and optional font metadata sheet. The view controls use LumenKit's selection mark and respect reduced motion. Feedback stays in the footer.

## Install and recover

Choose **Install…** (Ctrl+I), drop one font on the window or open it with Fonts. A regular .ttf, .otf or .ttc file may take up to 256 MB, which is enough for the large East Asian families. Fonts checks the header and asks fontconfig to identify the staged copy. Installation requires a filesystem supporting Linux unnamed temporary files. The app publishes that same file under `~/.local/share/fonts/LumenFonts/` and keeps both files on a name collision by adding a numeric suffix. A font that is already there, under any name, is not copied again.

**Move to Trash** moves the entire selected file, including all faces of a collection. Restore it from Trash in Files and press **Ctrl+R** in Fonts. Only unchanged, user-owned regular files under `~/.local/share/fonts/` and legacy `~/.fonts/` qualify. Symlinks and redirected directories are excluded. If Trash is unavailable the file stays in place.

Stop cancels pending changes. Once the file has been installed or moved, stopping the cache update preserves the file operation. Refresh retries the cache without repeating the copy or move. Closing the window lets an accepted operation finish. Quit requests cancellation and waits for the worker.

## Integration and tests

The desktop builds with GNUstep, fontconfig and GIO development headers. The launcher prefers `/opt/LumenFonts.app/LumenFonts` and falls back to the checkout build. It accepts `-SelectFamily`, `-SampleText`, `-SpecimenSize`, `-View` and `-InstallFont`. The native Wayland app ID, global menu and unified header use the existing Fonts registration.

`-SelectFamily <family>` opens that family, ignoring case. `-SampleText` sets one printable line of up to 160 characters and `-SpecimenSize` a whole size from 12 to 68. A running window updates in place and clears its search or collection only when they hide the family. The window answers `org.lumenstep.MCP` as `org.lumenstep.fonts`. `GetContext` returns the collection, search, sample, counts and selected family. `Perform` accepts `open_specimen` with `family` and optional `sample_text` and `size`. Both stop while the session is locked.

Run `bash fonts/test.sh` with the local desktop image available. The test builds in Podman, uses separate disposable homes for catalog and Wayland tests, masks XWayland and writes captures and logs under `build/fonts/test-out/`. To exercise AT-SPI actions and Orca focus events, set `LUMEN_FONTS_TEST_IMAGE` to a desktop-derived image with `orca`, `gir1.2-atspi-2.0`, `xvfb` and `x11-xkb-utils`. Only Orca uses the private Xvfb keymap. Speech and braille output are disabled.

Fonts is a clean-room implementation inspired by Étoilé FontManager, distributed under GPL-2.0-or-later. See [licensing](../LICENSING.md).
