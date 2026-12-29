# Lumen Camera (`LumenCamera.app`)

Modern native GNUstep AppKit digital camera and removable-media photo importer for LumenStep, modernizing GNUstep **Camera.app** (`camera.app` 0.8.0-15, `GPL-2.0-or-later`).

![Lumen Camera import browser with sample photos](../docs/screenshots/tour/camera.webp)

Camera uses the unified 48-unit header with `LCModeSegments` (`Grid · Photo · Webcam`), a traveling `LMPillMark` filter bar (`All · New · Imported`), tile squircle press morphing and check-badge springs, `LMTransition` EXIF inspector and Loupe reveals, and calm wavy `LMProgress` scanning feedback.

## Upstream Reuse, Licensing & Adaptations

- **Upstream project**: GNUstep `Camera.app` 0.8.0 (`https://github.com/gsimageapps/Camera`, Debian `camera.app` 0.8.0-15).
- **License**: `GPL-2.0-or-later` (fully compatible with LumenStep's `GPL-2.0-or-later`). Upstream copyright notices are preserved in `camera/UPSTREAM-COPYRIGHT` and source headers.
- **Reused / Adapted from Camera.app**:
  - **`libgphoto2` Backend (`LCDigitalCamera` in `camera/LCDigitalCamera.h/.m`)**: Adapted from Stefan Kleine Stegemann's `DigitalCamera.h/.m`, modernized for `libgphoto2 2.5+` (`gp_camera_autodetect`, `gp_port_info_list_get_info`, safe `GPContext` lifecycle) and guarded by `LUMEN_CAMERA_NO_HARDWARE=1` so sandboxed/container environments never probe host USB hardware.
- **Intentional Safety & Architectural Modernizations**:
  - **Strictly Non-Destructive**: Upstream `deleteFile:` was intentionally removed. Removable media, DCIM folders, and connected USB/PTP cameras are treated strictly read-only; originals are never modified, moved, or deleted.
  - **Atomic Safe Import (`LCImportEngine` in `camera/LCModels.m`)**: Copies to a temporary file, calls `fsync()`, verifies SHA-256 checksum parity against the source, and publishes with Linux `renameat2(RENAME_NOREPLACE)`, with optional `YYYY-MM-DD` date subfolders, SHA-256 duplicate skipping, and collision-safe renaming (`IMG_0415_2.JPG`).
  - **Real EXIF Inspection (`libexif`)**: Extracts Camera Make/Model, Lens Model, Exposure Time, Aperture, ISO, Focal Length, DateTimeOriginal, Caption, and pixel dimensions.
  - **Strictly Opt-In V4L2 Webcam (`LCWebcamController` in `camera/LCWebcam.h/.m`)**: Off by default; never probes or opens `/dev/video*` at startup. Only activates on explicit user click of **Enable Webcam**, refuses hardware access cleanly when `LUMEN_CAMERA_NO_HARDWARE=1` or no `/dev/video*` device exists, and immediately closes the file descriptor on Stop/Quit.
  - **Modern LumenKit UI**: Replaces `Camera.gorm` with a unified-header (`LumenHeader`) AppKit workspace featuring native Wayland DBusMenu global menus (`Camera`, `Import`, `View`, `Capture`, `Window`), thumbnail grid with selection & `Imported` badges, Loupe high-resolution preview with filmstrip, and EXIF Photo Inspector.

## Debian Trixie Dependencies

- **Build dependencies** (in addition to `localhost/lumen-desktop`):
  - `libgphoto2-dev`
  - `libexif-dev`
  - `libv4l-dev`
  - `pkg-config`
- **Runtime dependencies**:
  - `libgphoto2-6t64`, `libgphoto2-port12t64`
  - `libexif12`
  - `libv4l-0t64`
  - `python3`, `python3-pil`, `tesseract-ocr`, `zbar-tools` for text and codes (Pillow also seeds the demo card)

## Building, Running & Testing

```bash
# Build LumenCamera.app inside rootless Podman (uses a local image ID and --jobs 2)
bash camera/run build

# Run unit/safety tests + headless native Wayland UI & screenshots (zero host hardware access)
bash camera/run test
```

Inside a container or LumenStep environment:
- **Build**: `bash camera/build.sh` -> produces `build/camera/LumenCamera.app/LumenCamera`
- **Start**: `bash camera/start` -> launches with `-GSBackend libgnustep-wayland`, resolving `/opt/LumenCamera.app/LumenCamera` with fallback to `/work/build/camera/LumenCamera.app/LumenCamera` (and relative `build/camera/...`).

## Browse and import

Choose **Open Folder** to browse a card or folder, or select a connected camera in Sources. In a compact window open **Sources** and press Return on a location. Camera starts with focus on the first image and an empty selection. It keeps a separate selection for each source and filter. The filter menu also offers Select All, Select New and Clear Selection.

| Action | Keyboard |
| --- | --- |
| Fold or reopen Sources | Ctrl+B or the arrow on the divider |
| Cycle panes or controls | F6 or Tab, with Shift to reverse |
| Select a photo or a range | Arrows, Home, End, Shift+arrows |
| Move focus alone or toggle selection | Ctrl+arrows, Space or Ctrl+Space |
| Open the focused photo and return | Return, Escape |
| Grid, Photo, Info, Webcam | Ctrl+1 through Ctrl+4 |
| Zoom, actual size, fit | Ctrl++ / Ctrl+−, Ctrl+0, Ctrl+9 |
| Open folder, choose destination, rescan | Ctrl+O, Ctrl+D, Ctrl+R |
| Import the selected batch, view imports | Ctrl+I, Ctrl+L |
| Extract text and codes, ask Assistant | Ctrl+Shift+T, Ctrl+Shift+A |
| Show Activity, close window, quit | Ctrl+5, Ctrl+W, Ctrl+Q |

In Photo, click the filmstrip or use Left and Right to compare photos without changing the import batch. Pinch or hold Ctrl while scrolling to zoom around the pointer. Drag to pan. Use **Import This Photo** in Info for the single focused image. The footer's Import button always names the selection count.

Copies default to `~/Pictures/Imports`. Choose the destination in Sources and set date folders and duplicate skipping before starting. Camera checks the local file against its scanned hash or checks a device download against its reported size when available. Both paths read back the staged copy and compare SHA-256 before publication. Keep Both adds a suffix on collision. A changed or missing previous copy cannot cause a duplicate skip.

**Window → Activity** shows the current or most recent batch. Closing Camera during a transfer opens Activity. Choose **Show Camera** to return. Cancel stops pending copies and waits for the current read to return. Completed files stay in place. Reconnect a missing source, restore any changed destination settings and choose **Retry Failed**. **Resume Canceled** handles canceled items separately. Quit cancels outstanding work and waits for cleanup.

If a camera is seen but cannot be opened, Camera says to close other photo apps, unlock it and rescan. A webcam that stops answering is turned off and can be enabled again.

The webcam starts only with **Enable Webcam**. Take Photo writes a JPEG to the destination. Stop, switching away, closing Camera and quitting release the device. Demo sessions disable hardware.

## Text and codes

**Extract Text & Codes** in Info, Photo or the View menu reads text, QR codes and barcodes from the focused photo. The same button cancels while it works. Results appear in Info, where you can select them, choose **Copy Text** or choose **Open in Editor**. Editor opens a private Markdown draft from `~/.local/state/lumenstep/drafts`.

Recognition runs on this computer with Tesseract and ZBar, through `desktop/camera_mcp.py` in a child process. It uses no network and never writes beside the photo. It accepts PNG, JPEG and TIFF files up to 25 MB that you own. Import a photo from a USB camera before reading its text. Results last until Camera quits.

**Ask Assistant…** leaves an unsent draft in Assistant with the recognized text and a private copy of the photo, up to 2048 pixels on its long side. The copy carries no location or camera metadata. Nothing is sent until you press Send.

## Opening one photo, and MCP

`bash camera/start -SelectPhoto NAME_OR_PATH` opens Camera on that one photo. A name matches photos in the open sources. A path also scans the photo's folder if it is not open yet.

With `LUMEN_APP_ID=org.lumenstep.camera`, which `camera/start` sets by default, `LumenMenus.bundle` exports `org.lumenstep.MCP`:

| Call | Result |
| --- | --- |
| `GetContext` | View mode, source, photo and selection counts, and the focused photo with any text already read |
| `Perform open_photo` | Shows a photo by `path`, `name` or `query`. Returns `"opening": true` while it scans a new folder |
| `Perform set_view_mode` | Switches to `grid` or `loupe` |

The webcam is out of reach over MCP. Requests that name it are refused, every request is refused while it is on, and `GetContext` never describes its picture. Both calls are refused while the session is locked. Opening a photo keeps a batch already selected for import.

## Verification and limits

`bash camera/run test` uses a network-isolated container with no hardware passed through, a synthetic DCIM card, a device stub, a headless Wayland compositor and private accessibility bus. Screenshots and logs go to `build/camera/`. Tests cover EXIF, collision and duplicate handling, source integrity, short transfers, disconnect and retry, cancellation, closing and reopening during a job, keyboard and pointer selection, AT-SPI and Orca focus, appearance, resizing, output scale, text recognition with a stand-in helper, MCP requests, webcam refusal and the lock. `desktop/test_camera_mcp.py` covers recognition itself. Orca runs with speech and braille disabled, and its focus checks are skipped if the image has no Orca. A prebuilt test image can be supplied with `LUMEN_CAMERA_TEST_IMAGE`.

Physical USB and V4L2 devices require separate validation. Device previews depend on the camera. Supported formats are JPEG, PNG, TIFF, BMP and GIF. Scanning, metadata and thumbnail decoding can still take time on large sources. The import queue and its Activity report are session-only. On relaunch, rescan and keep duplicate skipping enabled to continue a partial import. Camera never automatically resumes capture or imports.
