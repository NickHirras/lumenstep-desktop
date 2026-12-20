# Watch

Watch is a native IPTV, XMLTV program guide and DVR player for LumenStep built with Objective-C, AppKit and GStreamer. Launch with `./lumen watch`, `./lumen tv` or the installed `lumen-watch` (`lumen-tv`) command.

![Watch streaming live IPTV with closed captions and an XMLTV program schedule](../docs/screenshots/tour/watch.webp)

Watch uses the unified 48-unit header (`LMBar`), `LMRowList` channel and recording lists, `LMForm` source sheets, `LMCheckpoint` recovery, `LMLifetime` activity management and live Light/Dark palette sync.

## Channels, Guide and Recordings

* **Ctrl+1** opens Live channels, **Ctrl+2** opens the multi-channel XMLTV Program Guide grid and **Ctrl+3** opens DVR Recordings.
* **Ctrl+Shift+D** (or **Directory…**) opens the **Public Channel Directory** featuring curated regional Free-TV lineups with XMLTV guides and 9 `iptv-org` topic packs. When Watch starts with no configured sources, the **Get started with Watch** empty-state catalog offers 1-click **Add Starter Set** (*Free-TV USA + Guide*, *Science & Space*, and *World & Live News*) or individual regional and topic packs.
* **Ctrl+N** opens the Add Source sheet for an M3U/M3U8 playlist and optional XMLTV EPG file or URL. **Ctrl+O** opens a local playlist or stream directly. **Ctrl+R** refreshes active sources and **Ctrl+.** cancels an in-flight refresh.
* **Ctrl+F** filters channels, programs or recordings by title, group or channel number. Escape clears the active search or closes the source sheet.
* Arrow keys select channels and Return tunes the selected stream. **Space** or **Ctrl+P** toggles play/pause. Use the channel transport controls or **Next**/**Previous** to switch channels, and adjust volume, mute or aspect ratio (`Fit`, `Fill`, `16:9`, `4:3`) from the stage bar or menus.
* Favorite channels can be toggled, reordered and restored to defaults with full **Ctrl+Z** / **Ctrl+Shift+Z** Undo/Redo support.

## Audio, Subtitles and Now Playing

* Watch discovers embedded audio and subtitle tracks dynamically via GStreamer (`playbin` / `appsink`). Choose alternate audio languages or toggle subtitle cues from the stage track menus.
* Watch registers on the session D-Bus at `org.mpris.MediaPlayer2.LumenWatch` (`Identity = "Watch"`), exposing Play, Pause, PlayPause, Stop, Next, Previous, Raise and current channel/program metadata to the desktop **Now Playing** window and hardware media keys.
* Closing the main window during live playback or an active DVR recording keeps a compact **Watch Activity** window open (`LMLifetime`) until playback stops or recording completes. **Ctrl+Q** ends active work and quits cleanly.

## DVR Recordings

* Press **Ctrl+D** while watching a channel to capture the live stream losslessly with `ffmpeg -c copy -f mpegts` into the recordings directory.
* Recordings appear in **Ctrl+3** with duration, file size and status. You can play back any completed `.ts` recording directly in Watch, reveal it in Files or move it to Trash with **Ctrl+Z** Undo file restoration.

## M3U, XMLTV and Offline Preview Boundaries

* **M3U / M3U8**: Supports `#EXTM3U` `url-tvg` / `x-tvg-url`, `#EXTINF` (`tvg-id`, `tvg-name`, `tvg-chno`, `tvg-logo`, `group-title`, `catchup-days`, `radio`), `#EXTGRP`, `#EXTVLCOPT` (`http-user-agent`, `http-referrer`), relative stream paths, direct single-HLS `.m3u8` detection and clean M3U export.
* **XMLTV**: Parses plain `.xml` and gzipped `.xml.gz` XMLTV guides with timezone-aware timestamps (`+0000`, `+0100`, `-0500`) and XXE/entity expansion disabled.
* **Offline Demo & Security**: Watch makes zero unsolicited network calls prior to selection—neither the **Get started with Watch** empty-state catalog nor the **Public Channel Directory** fetches playlists or guides until you click **Add Starter Set** or add a pack. Non-personal sessions seed synthetic demo fixtures (`tv/seed_fixtures.py`) into `/tmp/lumen-tv-demo` with `LUMEN_TV_AUDIO_SINK=null`. In offline mode (`offlineOnly`), `LWSourceFetcher` refuses outbound HTTP/HTTPS URLs; local loopback testing requires explicit `LUMEN_TV_ALLOW_LOCALHOST=1`. Private playlists, sources and history stay in the user's checkpoint directory without credential logging.

## Build and Verify

```bash
# Build LumenWatch.app and unit/engine test binary in rootless Podman
bash tv/run build

# Run full unit, GStreamer stream engine, DVR recorder, and headless Wayland walkthrough
./lumen watch-test
```

The test suite (`tv/test.sh`) seeds synthetic multi-channel M3U, XMLTV (`.xml` and `.xml.gz`), HLS and multi-track audio/subtitle streams, serves them over loopback HTTP (`127.0.0.1:18923`) inside `--network=none`, runs `tv/tests_tv.m` (`lumen-tv-tests`), and drives `LumenWatch` on headless `labwc-native` (`tv/session-test`) verifying `libgnustep-wayland`, `Lumen.theme`, `DBusMenu`, the empty-state starter catalog, **Public Channel Directory** (`Ctrl+Shift+D`), MPRIS2, live playback, Program Guide, Add Source sheet, DVR recording and dark appearance. Outputs and screenshots are saved under `build/tv/`.
