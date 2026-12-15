# Lumen Camera (`LumenCamera.app`)

Modern native GNUstep AppKit digital camera and removable-media photo importer for LumenStep, modernizing GNUstep **Camera.app** (`camera.app` 0.8.0-15, `GPL-2.0-or-later`).

## Upstream Reuse, Licensing & Adaptations

- **Upstream project**: GNUstep `Camera.app` 0.8.0 (`https://github.com/gsimageapps/Camera`, Debian `camera.app` 0.8.0-15).
- **License**: `GPL-2.0-or-later` (fully compatible with LumenStep's `GPL-2.0-or-later`). Upstream copyright notices are preserved in `camera/UPSTREAM-COPYRIGHT` and source headers.
- **Reused / Adapted from Camera.app**:
  - **`libgphoto2` Backend (`LCDigitalCamera` in `camera/LCDigitalCamera.h/.m`)**: Adapted from Stefan Kleine Stegemann's `DigitalCamera.h/.m`, modernized for `libgphoto2 2.5+` (`gp_camera_autodetect`, `gp_port_info_list_get_info`, safe `GPContext` lifecycle) and guarded by `LUMEN_CAMERA_NO_HARDWARE=1` so sandboxed/container environments never probe host USB hardware.
- **Intentional Safety & Architectural Modernizations**:
  - **Strictly Non-Destructive**: Upstream `deleteFile:` was intentionally removed. Removable media, DCIM folders, and connected USB/PTP cameras are treated strictly read-only; originals are never modified, moved, or deleted.
  - **Atomic Safe Import (`LCImportEngine` in `camera/LCModels.m`)**: Copies to a temporary file, calls `fsync()`, verifies SHA-256 checksum parity against the source, and atomically `rename()`s into place, with optional `YYYY-MM-DD` date subfolders, SHA-256 duplicate skipping, and collision-safe renaming (`IMG_0415_2.JPG`).
  - **Real EXIF Inspection (`libexif`)**: Extracts Camera Make/Model, Lens Model, Exposure Time, Aperture, ISO, Focal Length, DateTimeOriginal, Caption, and pixel dimensions.
  - **Strictly Opt-In V4L2 Webcam (`LCWebcamController` in `camera/LCWebcam.h/.m`)**: Off by default; never probes or opens `/dev/video*` at startup. Only activates on explicit user click of **Enable Webcam**, refuses hardware access cleanly when `LUMEN_CAMERA_NO_HARDWARE=1` or no `/dev/video*` device exists, and immediately closes the file descriptor on Stop/Quit.
  - **Modern LumenKit UI**: Replaces `Camera.gorm` with a unified-header (`LumenHeader`) AppKit workspace featuring native Wayland DBusMenu global menus (`Camera`, `Import`, `View`, `Capture`), thumbnail grid with selection & `Imported` badges, Loupe high-resolution preview with filmstrip, and EXIF Photo Inspector.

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
  - `python3`, `python3-pil` (only needed when seeding realistic EXIF-tagged DCIM demo fixtures via `camera/seed_fixtures.py`)

## Building, Running & Testing

```bash
# Build LumenCamera.app inside rootless Podman (builds localhost/lumen-camera-work:latest with --jobs 2)
bash camera/run build

# Run unit/safety tests + headless native Wayland UI & screenshots (zero host hardware access)
bash camera/run test
```

Inside a container or LumenStep environment:
- **Build**: `bash camera/build.sh` -> produces `build/camera/LumenCamera.app/LumenCamera`
- **Start**: `bash camera/start` -> launches with `-GSBackend libgnustep-wayland`, resolving `/opt/LumenCamera.app/LumenCamera` with fallback to `/work/build/camera/LumenCamera.app/LumenCamera` (and relative `build/camera/...`).

## Parent Integration Notes

1. **`desktop/Containerfile`**:
   - Install `libgphoto2-dev libexif-dev libv4l-dev pkg-config` (plus `python3-pil` if seeding demo DCIM fixtures at runtime).
   - `COPY camera camera`
   - `RUN bash camera/build.sh && cp -r build/camera/LumenCamera.app /opt/`
2. **`desktop/config/rc.xml`**:
   ```xml
   <windowRule identifier="LumenCamera" title="Camera">
     <action name="SetDecorations" decorations="border"/>
   </windowRule>
   ```
3. **`desktop/shell.py`** (`NATIVE_APPS`):
   ```python
   'Camera': ('LumenCamera', ['bash', 'camera/start']),
   ```

## Verified Screenshots (`build/camera/`)

- `build/camera/camera-grid.png` — Removable DCIM card grid, 3 selected photos, real `libexif` EXIF inspector, unified header, and Wayland global menu bar.
- `build/camera/camera-imported.png` — Post non-destructive import state with green `Imported` badges and confirmation banner (all 6 source originals verified untouched).
- `build/camera/camera-loupe.png` — High-resolution Loupe preview with bottom filmstrip and EXIF summary bar.
- `build/camera/camera-webcam-optin.png` — Privacy-first Opt-In Webcam screen confirming hardware stays off by default.

## Known Limitations

- **No physical hardware verification in sandbox**: Both `libgphoto2` USB/PTP camera enumeration and opt-in V4L2 `/dev/video*` capture are compiled against real Debian trixie headers/libraries and exercised against the no-hardware sandbox guard (`LUMEN_CAMERA_NO_HARDWARE=1`), but live physical USB cameras and webcams were not attached or accessed during containerized testing.
- **RAW formats**: Supports JPEG, PNG, TIFF, BMP, and GIF previews via AppKit + `libexif`; camera-specific RAW formats (CR3, NEF, ARW, RAF) would require adding `libraw` decoding.
- **Synchronous import**: Imports run synchronously on the main thread; very large batches of multi-megabyte photos could briefly pause UI redraws until moved to a background import queue with progress updates.
