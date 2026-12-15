# Lumen Music (`LumenMusic.app`)

Modern native GNUstep AppKit music player for LumenStep, modernizing GNUstep **Cynthiune** (`cynthiune.app` 1.0.0-4, `GPL-2.0-or-later`).

## Upstream Reuse, Licensing & Adaptations

- **Upstream project**: GNUstep Cynthiune 1.0.0 (`https://gap.nongnu.org/cynthiune/`, Debian `cynthiune.app` 1.0.0-4).
- **License**: `GPL-2.0-or-later` (fully compatible with LumenStep's `GPL-2.0-or-later`). Upstream copyright notices are preserved in `music/UPSTREAM-COPYRIGHT` and source headers.
- **Reused / Adapted from Cynthiune**:
  - **Playlist Archivers (`LMPlaylistArchiver` in `music/LMModels.m`)**: Adapted from Cynthiune's `M3UArchiver.m` and `PLSArchiver.m` (`#EXTM3U`/`#EXTINF` and `[playlist]` `FileN`/`TitleN`/`LengthN` import & export).
  - **TagLib Metadata (`LMTrack` in `music/LMModels.m`)**: Adapted from Cynthiune's `Bundles/Taglib/Taglib.m` to read and save ID3/Vorbis/FLAC tags via `libtag-c`, updated from deprecated `-cString` to UTF-8 `-fileSystemRepresentation`, and extended with audio properties and `libsndfile` WAV RIFF INFO fallbacks.
  - **Audio Output Architecture (`LMAudioEngine` in `music/LMAudioEngine.m`)**: Adapted from Cynthiune's `Bundles/AO/ao.m` streaming model using `libao`, extended with unified `libsndfile` multi-format decoding, dedicated playback thread, thread-safe `sf_seek` scrubbing, software PCM volume scaling + mute, live RMS/peak level metering, and automatic paced `null` sink fallback in headless containers.
- **Replaced**:
  - Replaced Cynthiune's 2005 multi-window GORM interface (`Cynthiune.gorm`, `SongInspector.gorm`) and 15+ legacy dynamic bundles with a cohesive single-window Objective-C AppKit + `LumenKit` interface featuring `LumenHeader`, native Wayland DBusMenu global menus (`Music`, `Playback`, `Library`, `View`), library views (All Songs, Albums, Artists, Up Next, Playlists), live search & sorting, docked transport bar with seek scrubber & volume slider, and an inline TagLib metadata inspector.

## Debian Trixie Dependencies

- **Build dependencies** (in addition to `localhost/lumen-desktop`):
  - `libsndfile1-dev`
  - `libao-dev`
  - `libtag-c-dev`
  - `pkg-config`
- **Runtime dependencies**:
  - `libsndfile1` (already present in `localhost/lumen-desktop`)
  - `libao4` (already present in `localhost/lumen-desktop`)
  - `libtag-c2` (runtime shared library for TagLib C bindings)
  - `python3` (only needed when seeding demo audio fixtures via `music/seed_fixtures.py`)

## Building, Running & Testing

```bash
# Build LumenMusic.app inside rootless Podman (builds localhost/lumen-music-work:latest with --jobs 2)
bash music/run build

# Run full automated audio/metadata/playlist tests + headless native Wayland UI & screenshots
bash music/run test
```

Inside a container or LumenStep environment:
- **Build**: `bash music/build.sh` -> produces `build/music/LumenMusic.app/LumenMusic`
- **Start**: `bash music/start` -> launches with `-GSBackend libgnustep-wayland`, resolving `/opt/LumenMusic.app/LumenMusic` with fallback to `/work/build/music/LumenMusic.app/LumenMusic` (and relative `build/music/...`).

## Parent Integration Notes

1. **`desktop/Containerfile`**:
   - Install `libsndfile1-dev libao-dev libtag-c-dev pkg-config` (or runtime `libtag-c2` after building).
   - `COPY music music`
   - `RUN bash music/build.sh && cp -r build/music/LumenMusic.app /opt/`
2. **`desktop/config/rc.xml`**:
   ```xml
   <windowRule identifier="LumenMusic" title="Music">
     <action name="SetDecorations" decorations="border"/>
   </windowRule>
   ```
3. **`desktop/shell.py`** (`NATIVE_APPS`):
   ```python
   'Music': ('LumenMusic', ['bash', 'music/start']),
   ```

## Verified Screenshots (`build/music/`)

- `build/music/music-main.png` — All Songs view, active playback equalizer bars, live seek scrubber, volume slider, unified header, and Wayland global menu bar.
- `build/music/music-inspector.png` — Track Inspector drawer with TagLib metadata editing.
- `build/music/music-albums.png` — Responsive Albums cover grid.

## Known Limitations

- **Audio output in headless containers**: Without a running PipeWire/PulseAudio/ALSA daemon inside the sandboxed container, `LMAudioEngine` automatically falls back to `libao`'s `null` driver with real-time frame pacing so PCM decoding, volume scaling, level metering, and seeking are verified end-to-end; live speaker output requires a PulseAudio/PipeWire/ALSA session on the target desktop.
- **Format coverage**: Decoding uses Debian trixie's `libsndfile1` (FLAC, Ogg Vorbis, Opus, MP3, WAV, AIFF, AU). Proprietary/DRM formats (AAC/M4A, ALAC, WMA) are not decoded without an FFmpeg/GStreamer backend.
- **Album artwork**: Uses deterministic procedural vector artwork keyed by album name rather than decoding embedded APIC/PICTURE tag frames.
- **Tag saving on WAV**: TagLib writes Vorbis/FLAC/ID3 tags reliably; writing tags to read-only files or unsupported containers reports an error cleanly in the inspector.
