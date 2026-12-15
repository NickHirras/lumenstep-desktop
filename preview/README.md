# Lumen Preview

Lumen Preview is a native Objective-C AppKit + LumenKit document and image viewer, annotator, cropper, and PRICE-inspired image adjuster for LumenStep. It unifies the core roles of GNUstep Preview (image viewing/inspection), ViewPDF (Poppler PDF rendering and navigation), and PRICE (tone/color adjustments, flip, rotate, crop) into one modern native Wayland application with a unified header bar and DBusMenu global menus.

## Features

- **Real PDF Viewing & Navigation** (Poppler GLib + Cairo):
  - Multi-page continuous vertical scrolling and single-page view modes
  - Collapsible sidebar with live page thumbnails and PDF Table of Contents (Outline)
  - Full-text PDF search with on-page match highlights (`Ctrl+F`, `Ctrl+G`, `Ctrl+Shift+G`) and page text copy (`Ctrl+C`)
  - Password-protected PDF prompt handling and structured error banners
- **Real Image Viewing & PRICE-Inspired Adjustments** (`NSBitmapImageRep` + Cairo):
  - Opens PNG, JPEG, TIFF, GIF, BMP, ICO, and PNM images
  - Non-destructive Brightness, Contrast, Saturation, Grayscale, Invert, Flip Horizontal, and Flip Vertical controls
- **Geometry & Editing**:
  - Zoom In/Out (`Ctrl+=`/`Ctrl+-`), Actual Size (`Ctrl+0`), Zoom to Fit (`Ctrl+9`), Fit Width, and `Ctrl+ScrollWheel`
  - Per-page 90° Rotate Left/Right (`Ctrl+L`/`Ctrl+R`)
  - Interactive visual Crop overlay (`Ctrl+K`) with rule-of-thirds guides, live dimension readout, Apply (`Return`), Reset, and Cancel (`Esc`)
  - Multi-step Undo stack (`Ctrl+Z`)
- **Markup & Annotations**:
  - Toggleable Markup toolbar (`Ctrl+Shift+A`) with Select, Highlight, Rectangle, Ellipse, Arrow, Text Box, Sticky Note, and Freehand Pen tools, color swatches, and stroke width toggle
  - Imports existing PDF annotations and saves native Poppler annotations or vector Cairo PDF exports
- **Document Inspector (`Ctrl+I`)**:
  - Displays real file info, geometry, image color space/DPI/bit depth, PDF metadata (Title, Author, Subject, Creator, Producer, PDF Version, Creation Date, Encryption), and page annotations list
- **Safe Atomic Save As / Export**:
  - Save As PDF (`Ctrl+Shift+S`) and Export (`Ctrl+E`) to PDF, PNG, JPEG, or TIFF
  - Writes to a sibling temporary file (`mkstemp`), calls `fsync`, refuses overwriting symbolic links or non-regular files, and atomically `rename()`s into place so the original file is never corrupted on failure
- **Native Wayland & LumenStep Integration**:
  - Unified `LumenHeader` drag/window-controls integration (`ownsHeaderPoint:`)
  - Full global menu bar exported over DBusMenu via `LumenMenus.bundle`
  - Drag-and-drop file opening (`NSFilenamesPboardType`)

## Upstream Evaluation & Licensing

- **Lumen Preview source**: `GPL-2.0-or-later` (aligned with LumenStep's project license and Poppler).
- **Debian Trixie upstream evaluation**:
  - `preview.app` (`0.8.5-12+b2`, GPL-2+): dead 2005 upstream, single-image `NSImageView` viewer without PDF, crop, annotations, or LumenKit architecture — not reused.
  - `viewpdf.app` (`1:0.2dfsg1-9`, GPL-2+): dead 2005 upstream depending on unmaintained 2005 SVN `libpopplerkit0` without modern annotation saving or image support — not reused.
  - `price.app` (`1.3.0-6+b2`, GPL-2-only + LGPLv3 exception): GPL-2-only exception licensing and modal Gorm filter architecture are misaligned with a unified GPL-2.0-or-later LumenKit viewer; tone/color/flip/crop workflows are implemented natively on `NSBitmapImageRep`/Cairo.
- **Supported libraries**: Dynamically links Debian Trixie `libpoppler-glib8t64` (`libpoppler-glib-dev`, GPL-2.0-or-later), `libcairo2` (`libcairo2-dev`, LGPL-2.1-or-later / MPL-1.1), `libglib2.0-0t64`, and GNUstep GUI/Base (`LumenKit.h`, LGPL-2.1-or-later). See `preview/dependencies.json`.

## Build, Run & Test

All compilation limits parallelism to at most 2 jobs (`LUMEN_JOBS=2`).

```bash
# Build isolated test image on top of localhost/lumen-desktop with a unique tag
podman build -f preview/Containerfile -t localhost/lumen-preview-test:latest .

# Build LumenPreview.app into build/preview/LumenPreview.app
podman run --rm --network=none \
    -v "$PWD/preview:/work/preview:ro" \
    -v "$PWD/kit:/work/kit:ro" \
    -v "$PWD/build/preview:/work/build/preview" \
    localhost/lumen-preview-test:latest bash /work/preview/build.sh

# Run full unit + native Wayland verification & screenshot capture
podman run --rm --network=none --init \
    -v "$PWD/preview:/work/preview:ro" \
    -v "$PWD/kit:/work/kit:ro" \
    -v "$PWD/build/Lumen.theme:/work/build/Lumen.theme:ro" \
    -v "$PWD/build/preview:/work/build/preview" \
    localhost/lumen-preview-test:latest bash /work/preview/test.sh
```

### Launching

`preview/start` checks `$LUMEN_PREVIEW_APP`, then `/opt/LumenPreview.app/LumenPreview`, then `build/preview/LumenPreview.app/LumenPreview`, and forwards `-GSBackend libgnustep-wayland` and document paths:

```bash
bash preview/start -GSBackend libgnustep-wayland /path/to/document.pdf
```
