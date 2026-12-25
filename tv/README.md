# Watch

Watch plays local videos and live IPTV. It includes an XMLTV program guide and DVR, built with Objective-C, AppKit and GStreamer. Launch with `./lumen watch`, `./lumen tv` or the installed `lumen-watch` (`lumen-tv`) command.

![Watch streaming live IPTV with closed captions and an XMLTV program schedule](../docs/screenshots/tour/watch.webp)

Watch uses the unified 48-unit header (`LMBar`), `LMRowList` channel and recording lists, `LMForm` source sheets, `LMCheckpoint` recovery, `LMLifetime` activity management and live Light/Dark palette sync.

## Video files

Double-click a video in Files, choose **File → Open File…** (**Ctrl+O**) in Watch, or run `lumen-watch "/path/to/A movie.mp4"`. MP4, MKV, WebM, MOV, AVI, Ogg Video and MPEG are supported along with other common video containers. Playback uses the installed GStreamer codecs.

The movie window fits the video as you resize it and shows the filename in its title. Move the pointer over the video or press **Tab** to show the playback controls. Use the seek bar, volume, audio tracks and **CC** controls as available. **Space** plays or pauses when the video or seek bar has focus. **Left** and **Right** seek five seconds. Press **F** or **Ctrl+Shift+F** for full screen and **Escape** to leave it. **Ctrl+Shift+P** switches to Picture in Picture and back.

Choose **Watch** in the controls or **View → Show Watch** (**Ctrl+Shift+L**) to open the full Watch interface with the same movie playing. **View → Show Movie Window** (**Ctrl+Shift+M**) returns to the movie. Closing the movie saves its playback position and stops it. Watch resumes from that position when you reopen the same file revision. Finished movies start at the beginning.

## Channels, Guide and Recordings

* **Ctrl+1** opens Live channels, **Ctrl+2** opens the multi-channel XMLTV Program Guide with the live video stage and transport bar docked above an adjustable horizontal split divider (**Ctrl+Shift+[** / **Ctrl+Shift+]** or drag the divider from 3–4 rows up to ~75% height), and **Ctrl+3** opens DVR Recordings.
* **Ctrl+Shift+D** (or **Directory…**) opens the **Public Channel Directory** featuring curated regional Free-TV lineups with XMLTV guides and 9 `iptv-org` topic packs. When Watch starts with no configured sources, the **Get started with Watch** empty-state catalog offers 1-click **Add Starter Set** (*Free-TV USA + Guide*, *Science & Space*, and *World & Live News*) or individual regional and topic packs.
* **Ctrl+N** opens the Add Source sheet for an M3U/M3U8 playlist and optional XMLTV EPG file or URL, auto-detecting country, language, category or `#PLAYLIST:` names when left blank (for example, `countries/gr.m3u` → **Greece**). Double-click or right-click any source in the sidebar—or press **Ctrl+E** (**Channels → Edit Selected Source…**)—to rename it, edit its M3U/XMLTV URLs, copy its address or remove it. **Ctrl+O** opens a local playlist or video file, and **Ctrl+R** refreshes active sources.
* **Ctrl+F** filters thousands of channels and airing XMLTV programs in real time without interrupting video playback. Escape clears an active search, snaps a previewed channel back to the actively playing broadcast, or dismisses an open sheet.
* Single-clicking or arrow-keying a channel previews its schedule while keeping the active stream's **Now Playing** banner anchored; click the inline **Play** button on any hovered/selected row (or double-click / press **Return**) to switch streams immediately.
* Favorite channels can be toggled, reordered and restored to defaults with full **Ctrl+Z** / **Ctrl+Shift+Z** Undo/Redo support.

## Audio, Subtitles, Tray and Now Playing

* Watch discovers embedded audio and subtitle tracks dynamically via GStreamer (`playbin` / `appsink`). Choose alternate audio languages or toggle subtitle cues from the stage track menus.
* Choose the transport bar **Cast** icon or **Playback → Cast to Device** to stream the active movie file, DVR recording or live IPTV channel to a Google Cast, AirPlay 2 or Miracast device (shared `LumenCast.h` IPC). Local audio mutes and pauses while casting, Play/Pause/Seek/Stop forward to the receiver, and local playback restores when casting stops.
* Press **Ctrl+Shift+P** (or choose **View → Picture in Picture** or the transport bar PiP button) to float video in a compact 16:9 **Watch — Picture in Picture** window (`384 × 216` default, `288 × 162` minimum) with Play/Pause, Mute, Return to Full Window, and Close controls. Drag to snap magnetically to any of the four work-area corners (or over-drag past an outer left/right edge to tuck to a `28`-unit peek handle), or use `Super+Shift+P` / `Super+Shift+T` / `Alt+Space` for keyboard corner cycling and tucking. Closing the PiP window stops playback per Purposeful Lifetime; **Return to Full Window** restores the full layout seamlessly.
* Watch registers on the session D-Bus at `org.mpris.MediaPlayer2.LumenWatch` (`Identity = "Watch"`), exposing Play, Pause, PlayPause, Stop, Next, Previous, Raise and current movie or channel/program metadata to the desktop **Now Playing** window and hardware media keys. Rapid channel stepping silences the prior stream immediately, coalesces intermediate hops on the main thread, and tears down old GStreamer pipelines asynchronously on a bounded background pool so slow or unresponsive streams never freeze the UI or block quitting.
* Watch also exports `org.lumenstep.MCP` (`org.lumenstep.tv`) for **Assistant** (`Super+A`) and **Desktop MCP (`lumen-mcp`)** (`watch_get_status`, `watch_search_channels`, `watch_get_schedule`, `watch_list_recordings`, `watch_play_channel`, `watch_control_playback`, and Tier-3 `watch_record_stream`), allowing agents to search thousands of channels and XMLTV listings, tune directly by channel ID/number/name, inspect stream connection health, switch audio/subtitle tracks or PiP, and manage DVR recordings without exposing embedded stream credentials or query tokens.
* Closing the main window (**Ctrl+W** or window Close) during live playback or an active DVR recording keeps the stream running quietly in the background and shows a Watch TV status icon in the top-panel **Tray** (`org.kde.StatusNotifierItem`): click the tray icon (or Watch in the Dock) to reopen the window, scroll to adjust volume, or right-click the tray icon to pause, switch channels or choose **Stop & Quit Watch**. **Ctrl+Q** ends active work and quits cleanly.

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

The test suite (`tv/test.sh`) seeds synthetic multi-channel M3U, XMLTV (`.xml` and `.xml.gz`), HLS and multi-track audio/subtitle streams, serves them over loopback HTTP (`127.0.0.1:18923`) inside `--network=none`, runs `tv/tests_tv.m` (`lumen-tv-tests`), and drives `LumenWatch` on headless `labwc-native` (`tv/session-test`) verifying `libgnustep-wayland`, `Lumen.theme`, `DBusMenu`, the empty-state starter catalog, **Public Channel Directory** (`Ctrl+Shift+D`), MPRIS2, live playback, Program Guide, Add Source sheet, DVR recording, movie file playback and resume, and dark appearance. Outputs and screenshots are saved under `build/tv/`.
