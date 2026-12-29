# Lumen Preview

Lumen Preview is a native Objective-C AppKit + LumenKit document and image viewer, annotator, cropper, and PRICE-inspired image adjuster for LumenStep. It unifies the core roles of GNUstep Preview (image viewing/inspection), ViewPDF (Poppler PDF rendering and navigation), and PRICE (tone/color adjustments, flip, rotate, crop) into one modern native Wayland application with a unified header bar and DBusMenu global menus.

![Lumen Preview inspecting Afterglow with markup and adjustment tools](../docs/screenshots/tour/preview.webp)

Preview uses the unified 48-unit header, `LPPillButton` squircle press morphing and contrast-aware color swatches, asymmetric `LMSegments` (`Pages ↔ Outline`, `Info ↔ Markup`), traveling `LPToolSelectionMark`, velocity-preserving sub-bar `LMDisclosure` reveals, contained `LMLoadingIndicator` file-open feedback, and wavy `LMProgress` multi-page PDF search/export progress.

## Features

- **Real PDF Viewing & Navigation** (Poppler GLib + Cairo):
  - Multi-page continuous vertical scrolling and single-page view modes
  - Collapsible sidebar with live page thumbnails and PDF Table of Contents (Outline)
  - Full-text PDF search with on-page match highlights (`Ctrl+F`, `Ctrl+G`, `Ctrl+Shift+G`) and page text copy (`Ctrl+C`)
  - Password-protected PDF prompt handling and structured error banners
- **Scanned Pages** (Tesseract, on this device):
  - Spots pages that hold a picture of text but no selectable text and offers **Recognize Page Text** in a notice over the lower edge of the page
  - **Tools → Recognize Page Text** (`Ctrl+Shift+T`) and **Recognize All Pages**, with progress and Cancel
  - A **Text** pane in the inspector with **Copy Page Text**, **Open in Editor**, **Ask Assistant…** and **Hide Text**. Recognized text also takes part in Find
- **Real Image Viewing & PRICE-Inspired Adjustments** (`NSBitmapImageRep` + Cairo):
  - Opens PNG, JPEG, TIFF, GIF, BMP, ICO, and PNM images
  - Non-destructive Brightness, Contrast, Saturation, Grayscale, Invert, Flip Horizontal, and Flip Vertical controls
- **Geometry & Editing**:
  - Zoom In/Out (`Ctrl+=`/`Ctrl+-`), Actual Size (`Ctrl+0`), Zoom to Fit (`Ctrl+9`), Fit Width, and `Ctrl+ScrollWheel`
  - Per-page 90° Rotate Left/Right (`Ctrl+L`/`Ctrl+R`)
  - Interactive visual Crop overlay (`Ctrl+K`) with rule-of-thirds guides, live dimension readout, Apply (`Return`), Reset, and Cancel (`Esc`)
  - Multi-step Undo stack (`Ctrl+Z`)
- **Markup & Annotations**:
  - Toggleable Markup toolbar (`Ctrl+Shift+A`) with **Select**, **Highlight**, **Box**, **Oval**, **Arrow**, **Text**, **Note** and **Pen** (which also signs), color swatches and line thickness
  - **Pen** accepts [stylus input](../docs/hig/pen.md) with pressure on compatible Wayland devices. Tap for a dot or draw a stroke. With Pen selected, use the pen's eraser end or hold its second side button to highlight an editable ink stroke and lift to erase it. **Undo** restores the stroke. You can also use **Select** and Delete. A mouse gives fixed pressure. New marks use the same [LumenKit outline](../kit/README.md#ink-on-a-canvas) while writing, after draft recovery and on export. Existing fixed-width marks and embedded PDF annotations retain their original rendering.
  - Imports existing PDF annotations and saves native Poppler annotations or vector Cairo PDF exports
- **File Information (`Ctrl+I`)**:
  - Displays real file info, geometry, image color space/DPI/bit depth, PDF metadata (Title, Author, Subject, Creator, Producer, PDF Version, Creation Date, Encryption), and page annotations list
- **Safe Atomic Save As / Export & Print**:
  - Save As PDF (`Ctrl+Shift+S`), Export (`Ctrl+E`) to PDF, PNG, JPEG, or TIFF, and **Print…** (`Ctrl+P`) via `LMPrintSheet` with live physical-paper preview, **Save as PDF**, vector Poppler/Cairo page spooling, current-page and page-range selection, and an **Include my marks** option when markup is present
  - Writes to a sibling temporary file (`mkstemp`), calls `fsync`, refuses overwriting symbolic links or non-regular files, and atomically `rename()`s into place so the original file is never corrupted on failure
- **Visual Version History (`Ctrl+Alt+H`)**:
  - Preserves previous durable document bytes before saved markup/annotation changes and merges them with deduplicated local File History snapshots (via `LMVersions`)
  - **File → Version History** and the header document title context menu (**Version History…**, **Save a Copy…**, **Reveal in Files**) open an in-window read-only comparison stage showing **Current** beside the selected PDF or image with synchronized page navigation and zoom controls (switching to a labeled **Current** / **Selected Version** segmented toggle below `680` units)
  - **Save a Copy…** writes the selected version without changing the original file; **Restore This Version** preserves the working copy first and restores as a new undoable revision (`Ctrl+Z`); **Escape** or **Done** leaves the document untouched
- **Native Wayland & LumenStep Integration**:
  - Shared document header with the filename, a modified indicator and a separate Close target
  - Full global menu bar exported over DBusMenu via `LumenMenus.bundle`
  - Live `org.lumenstep.MCP` (`org.lumenstep.preview`) bridge for **Assistant** (`Super+A`) and **Desktop MCP (`lumen-mcp`)** (`preview_get_active_window`, `preview_read_pdf_pages`, `preview_search_pdf`, and `preview_open_page`), omitting page text with `"locked": true` whenever a PDF tab is password-locked or awaiting a password
  - Drag-and-drop file opening (`NSFilenamesPboardType`)

## Using Preview

Open several files from the picker, drop them on Preview, or pass their paths to the launcher. A file on a drive that answers late is read in the background: the window keeps working, says **Opening “Budget.pdf”…** with **Stop** at its foot, and names the place when it stops answering (see [Never wait for a disk](../docs/hig/workflows.md#never-wait-for-a-disk)). One that Assistant names is refused when sign-ins and keys are kept where it leads. A GIF or WebP that moves shows its first frame. The documents of last time that are on a drive, a disc, a share or an online account are read the same way after the window has come, and one that could not be read yet stays in the session for next time. When nothing else is open, a file that cannot be opened says so in the middle of the window, with what to do. Each document keeps its page, zoom and editing history in an adaptive horizontal tab (`LMTabScrollView`, `LMTabItemButton`, `LMTabCloseButton`, `LMTabOverflowButton` and `LMPillMark`). While 2–4 tabs fit comfortably, they share the 48-unit header; opening more promotes the strip to a full-width row below the toolbar, shrinks tabs down to a comfortable minimum with middle truncation, and scrolls horizontally via mouse wheel or touchpad flicks with edge fades and an **All Tabs** count pill. Drag tabs to reorder them (or use **Window → Move Tab Left / Move Tab Right**), middle-click a tab to close it, and use **Ctrl+Tab** and **Ctrl+Shift+Tab** to cycle through tabs. **Ctrl+W** (or a tab's `×` button) explicitly retires that tab and presents a review sheet when it has unsaved edits (**Save As…**, **Discard Changes**, **Cancel**; **Escape** cancels); closing an inactive clean tab leaves the active document undisturbed. Closing the Preview window (**Ctrl+Shift+W** or the header Close button), quitting (**Ctrl+Q**), or logging out flushes open tabs and non-destructive drafts silently and closes without a prompt, restoring them the next time Preview opens without explicit file arguments.

Pages and pictures are drawn on a thread of their own ([LPDrawing.inc](LPDrawing.inc)), what is in view first. A page that takes longer than a moment says **Drawing this page…** while the window goes on working, and one that cannot be drawn says so. While you zoom or adjust, the last drawing stays until the next is ready. Photos open the way the camera was held. A picture of more than 130 megapixels or 16,384 pixels to a side is refused from its header, before it takes any memory.

Text is searched and read the same way ([LPReading.inc](LPReading.inc)), each time on a thread and a copy of the PDF of its own. Matches appear as their pages are searched. **Copy Page Text** copies at once, or says **Reading page 3…** with **Cancel** when a page takes longer. A page that takes ten seconds counts as damaged: the search goes on behind it and says at the end that some pages could not be searched. What was asked for another document or another search is dropped. Assistant gets what could be read in two seconds, with `"complete": false` when that was not every page. A GIF that moves shows its first picture, and the others are never decoded.

Drag the divider beside **Pages** or **Outline** to adjust its width. Drag toward the edge to fold the sidebar and pull the edge handle back to reopen it. The sidebar folds automatically in portrait or when the page needs the space. Tap the sidebar button or use **Ctrl+1** to browse temporarily, then choose a page or press **Escape**. Returning to a wide window restores your previous layout. **View → Reset Sidebar** restores the default width and visibility.

Use **F6** to move between regions and **Tab** to reach individual controls. **Ctrl+1** shows PDF navigation. Choose Pages or Outline, use Up and Down to move, and press Return to go back to the page. **Page Up**, **Page Down**, **Home** and **End** navigate the document. **Ctrl+F** searches the current PDF. Return and Shift+Return step through matches. Escape exits Find. **Ctrl+C** copies page text when the canvas has focus.

Fit follows window size and rotation. Pinch or **Ctrl+scroll** keeps the point under the pointer in place where the scroll limits allow it. Keyboard zoom uses the viewport center. Drag with Select or use the arrow keys to pan. In Crop mode, drag a selection or start with **Shift+Left** or **Shift+Up** to trim the right or bottom edge. Shift+arrows resize the selection, arrows move it, Return applies and Escape cancels. In the Adjust inspector, arrows change a slider by one percent. One drag is one undo step. **Ctrl+Shift+Z** redoes an edit.

## Recognizing text in scans

A page counts as scanned when it has marks on it but no text of its own. Preview shows **Scanned page without selectable text** over the bottom of such a page. The notice covers part of the canvas and moves nothing. Its × hides it for that document. Press **Ctrl+Shift+T** or choose **Recognize Page Text** to read the page. **Recognize All Pages** reads every scanned page that has not been read yet, 15 at a time. **Escape** or **Cancel** stops the work and keeps the pages that are already done.

The result opens in the inspector's **Text** pane. Find outlines the whole page for a match in recognized text, because recognition does not record where each word is. Recognized text can contain mistakes, so check names and numbers against the page.

Recognition runs offline through `desktop/preview_ocr.py`, which calls Tesseract at low priority. Page pictures go to a private folder in `$XDG_RUNTIME_DIR` and are deleted when the work ends or is cancelled. Preview keeps the text in memory until the tab closes and never writes it into the PDF. Password-locked PDFs are refused until you unlock them. PDFs over 64 MiB are refused as well.

**Open in Editor** is the only action that saves recognized text. It writes a private, **unencrypted** Markdown draft to `$XDG_STATE_HOME/lumenstep/preview-ocr` (default `~/.local/state/lumenstep/preview-ocr`) and leaves it there for you to move or delete. This applies to a password-protected PDF you have unlocked too. **Ask Assistant…** prepares a draft that is not sent until you send it.

## Files and recovery

Files shows successfully opened documents and saved copies in **Recents**. Use **System Settings → Privacy → Recent Files** to manage this local history. Preview records explicit opens and file exports after they succeed.

**Ctrl+C** copies an image with all applied edits as PNG. **Ctrl+S** saves a separate PNG for images and a PDF for documents. **Ctrl+Shift+S** always creates a PDF copy. A successful save marks the captured edit revision saved. The open tab keeps the original source and its history. **Ctrl+E** exports a derivative and leaves the tab's modified state alone. PDF includes all pages. PNG, JPEG and TIFF export the current page. Choose the matching filename extension. JPEG flattens transparency onto white. Geometry changes, pen and arrow drawings use a rendered PDF, which can lose interactive features. Exported copies of password-protected documents are unencrypted. Crop limits the visible area and is unsafe for redaction.

Preview checks the source version and destination before publishing a copy. Use **Cancel** or **Escape** during export. An encoder can take time to finish its current work. Keep the source window open until the result appears. Opening a file during export queues it until the worker replies. Success, cancellation and errors use the existing footer space.

Preview stores per-document drafts and the open tab session (`session.plist`) as private, **unencrypted** checkpoints in `$XDG_STATE_HOME/lumenstep/preview` (default `~/.local/state/lumenstep/preview`). Closing the window, quitting, or logging out flushes all dirty drafts and the open tab list synchronously without prompting; reopening Preview without file arguments restores those tabs and their edits, while launching with explicit file arguments opens the requested files and attaches their saved drafts. Explicitly closing a tab with **Ctrl+W** updates the session so retired tabs do not resurrect. Each document checkpoint references the source version and stores editing instructions, including annotation text. Keep the source in its original location. If it has changed or the draft cannot be read, Preview leaves the older checkpoint alone. Password-protected documents skip recovery. Only if flushing a dirty draft to local storage fails does window close or quit show a `"Close without saving?"` review so you can cancel and save a copy or close anyway.

## Upstream Evaluation & Licensing

- **Lumen Preview source**: `GPL-2.0-or-later` (aligned with LumenStep's project license and Poppler).
- **Debian Trixie upstream evaluation**:
  - `preview.app` (`0.8.5-12+b2`, GPL-2+): dead 2005 upstream, single-image `NSImageView` viewer without PDF, crop, annotations, or LumenKit architecture — not reused.
  - `viewpdf.app` (`1:0.2dfsg1-9`, GPL-2+): dead 2005 upstream depending on unmaintained 2005 SVN `libpopplerkit0` without modern annotation saving or image support — not reused.
  - `price.app` (`1.3.0-6+b2`, GPL-2-only + LGPLv3 exception): GPL-2-only exception licensing and modal Gorm filter architecture are misaligned with a unified GPL-2.0-or-later LumenKit viewer; tone/color/flip/crop workflows are implemented natively on `NSBitmapImageRep`/Cairo.
- **Supported libraries**: Dynamically links Debian Trixie `libpoppler-glib8t64` (`libpoppler-glib-dev`, GPL-2.0-or-later), `libcairo2` (`libcairo2-dev`, LGPL-2.1-or-later / MPL-1.1), `libglib2.0-0t64`, and GNUstep GUI/Base (`LumenKit.h`, LGPL-2.1-or-later). See `preview/dependencies.json`.

## Recognition for Assistant and `lumen-mcp`

The `org.lumenstep.MCP` context of a PDF window adds `current_page_scanned` and `current_page_has_ocr`. For a locked PDF the first is false and the second is absent. The `ocr_page` operation (also `recognize_text`) reads the current page or a 1-based `page` and returns its text. It waits up to two seconds, then answers with `"pending": true` while recognition continues. Call it again for the text.

`desktop/preview_ocr.py` also holds the MCP tool definitions and the reader for files that are not open. It has its own commands:

```bash
python3 desktop/preview_ocr.py --ocr-json /path/to/scan.pdf --start-page 1 --end-page 3
python3 desktop/preview_ocr.py --ask-assistant /path/to/scan.pdf --page 1
```

## Build, Run & Test

From the checkout root with the desktop development image available, run `preview/test`. The wrapper builds the theme and isolated test image as needed, compiles Preview with up to two jobs and runs without network access. Set `LUMEN_PREVIEW_TEST_IMAGE` to reuse a prepared image.

The suite checks the engine, exported formats, clipboard contents, draft recovery, tab switching, anchored zoom, cancellation and revision tracking. Native Wayland captures and logs are under `build/preview/`. Orca tracks focus with speech and braille disabled. Only its keyboard helper uses Xvfb. The workflow probe runs with reduced motion and again with motion.

Recognition tests use made-up scans from `desktop/test_preview_ocr.py --fixtures FOLDER` and the real Tesseract. `lp-tests` takes that folder as its fourth argument. Run `python3 desktop/test_preview_ocr.py` for the helper alone.

### Launching

`preview/start` checks `$LUMEN_PREVIEW_APP`, then `/opt/LumenPreview.app/LumenPreview`, then `build/preview/LumenPreview.app/LumenPreview`, and forwards `-GSBackend libgnustep-wayland`, `-Page <N>` (1-based page jump), `-Find <text>` (PDF search highlight), and document paths:

```bash
bash preview/start -GSBackend libgnustep-wayland /path/to/document.pdf
bash preview/start -GSBackend libgnustep-wayland -Page 14 -Find "Wayland" /path/to/document.pdf
```
