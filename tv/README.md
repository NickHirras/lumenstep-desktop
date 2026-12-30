# Watch

Watch plays videos and live TV from the internet. It includes a TV guide and records, built with Objective-C, AppKit and GStreamer. Launch with `./lumen watch`, `./lumen tv` or the installed `lumen-watch` (`lumen-tv`) command.

![Watch streaming live TV with closed captions and a program schedule](../docs/screenshots/tour/watch.webp)

Watch uses the unified 48-unit header (`LMBar`), `LMRowList` channel and recording lists, `LMForm` source sheets, `LMCheckpoint` recovery, `LMLifetime` activity management and live Light/Dark palette sync.

## Video files

Double-click a video in Files, choose **File → Open File…** (**Ctrl+O**) in Watch, or run `lumen-watch "/path/to/A movie.mp4"`. MP4, MKV, WebM, MOV, AVI, Ogg Video and MPEG are supported along with other common video containers. Playback uses the installed GStreamer codecs.

The movie window fits the video as you resize it and shows the filename in its title. Move the pointer over the video or press **Tab** to show the playback controls. Use the seek bar, volume, audio tracks and **CC** controls as available. **Space** plays or pauses when the video or seek bar has focus. **Left** and **Right** seek five seconds. Press **F** or **Ctrl+Shift+F** for full screen and **Escape** to leave it. In full screen the pointer hides with the controls and returns when you move it. **Ctrl+Shift+P** switches to Picture in Picture and back.

Choose **Watch** in the controls or **View → Show Watch** (**Ctrl+Shift+L**) to open the full Watch interface with the same movie playing. **View → Show Movie Window** (**Ctrl+Shift+M**) returns to the movie. Closing the movie saves its playback position and stops it. Watch resumes from that position when you reopen the same file revision. Finished movies start at the beginning.

## Channels, Guide and Recordings

* Use the sidebar button or **Ctrl+0** to hide or show the library. Drag a divider to resize a pane, drag past its minimum to fold it, or click its arrow to reopen it. In a narrow or portrait window, use **Back** or **Alt+Left** to reach channels and categories while playback continues. Watch restores your chosen widths and folded panes when space returns. **View → Reset Sidebar** restores the defaults.
* **Ctrl+1** opens Live channels, **Ctrl+2** opens the TV guide for all channels with the live video stage and transport bar docked above an adjustable horizontal split divider (**Ctrl+Shift+[** / **Ctrl+Shift+]** or drag the divider from 3–4 rows up to ~75% height), and **Ctrl+3** opens Recordings.
* With nothing to watch yet, Watch opens on **What would you like to watch?** with **Watch Free TV** (public U.S., science and news channels), **Open a Video…**, **I Have a Link…** and collections by country and topic. The sidebar, list and search appear once there are channels. **Find Channels…** (**Ctrl+Shift+D**) opens the same collections later: Free-TV line-ups, some with a TV guide, and `iptv-org` topics.
* **Add Link…** (**Ctrl+N**) opens **Add Your Own Channels** for an M3U/M3U8 list, or a link to one channel, and an optional XMLTV guide, each a link or a file. A link without `https://` gets it. The name is worked out from the country, language, category or `#PLAYLIST:` when left blank (for example, `countries/gr.m3u` → **Greece**). Double-click or right-click a list under **My Channel Lists**, or press **Ctrl+E**, to rename it, change its links, copy its address or remove it. **Ctrl+O** opens a list or video from this computer, and **Ctrl+R** refreshes the channels. Refreshing keeps the channels you had when a list does not answer.
* **Ctrl+F** filters thousands of channels and airing XMLTV programs in real time without interrupting video playback. Escape clears an active search, snaps a previewed channel back to the actively playing broadcast, or dismisses an open sheet.
* Each channel shows its language when one is known: in the list, in the guide under its name and above its schedule. **Greek +1** means Greek and one more, which the schedule and the guide's details name. Choose a language above the list, in the guide's bar or with **Channels → Filter by Language…** to see only its channels. The filter works together with the category and the search, covers the list and the guide, and is still there the next time. **Not Listed** shows the channels without a language, and **All Languages** shows everything again. Type a few letters to find a language: with more than 20 of them the choice shows a search field. The choice appears once at least one channel has a language. See [Where a channel's language comes from](#where-a-channels-language-comes-from).
* **Theatre** in the transport bar, **F** or a double-click on the picture leaves only the picture. Moving the pointer anywhere or pressing **Tab** shows the playback controls over its lower edge. They stay while you use them or while nothing plays, and leave after 2.8 seconds of watching. The channel's name in the corner leaves with them, and in full screen so does the pointer. **Exit**, **F** or **Escape** brings the channels back, and so does **Ctrl+F**, with the search ready.
* Single-clicking or arrow-keying a channel previews its schedule while keeping the active stream's **Now Playing** banner anchored; click the inline **Play** button on any hovered/selected row (or double-click / press **Return**) to switch streams immediately.
* Favorite channels can be toggled, reordered and restored to defaults with full **Ctrl+Z** / **Ctrl+Shift+Z** Undo/Redo support.

## When a channel does not play

* The picture's place says what happened and what to do, in words for the person watching: the channel is off the air, isn't available here, needs something this computer doesn't have, or the computer is offline. **Try Again** and **Next Channel** are always there. What GStreamer said goes to the session log with addresses redacted. `LWProblem.inc` holds the kinds and their sentences.
* A live channel that hangs up or falls silent keeps its last picture under **The channel dropped out. Reconnecting…** and is opened again, waiting a little longer each time. After repeated failures the error page appears. Pausing during a drop stays paused.
* Channels in several qualities play through Watch's own copy of GStreamer's HLS demuxer, which has a fix for a crash when the quality of an encrypted channel changes. See [hls](hls/README.md).
* A window that shows no picture (hidden, minimized or on Recordings) keeps the sound and decodes no more than it must.
* The picture goes to the compositor as the decoder made it, through LumenKit's [LumenPicture.h](../kit/LumenPicture.h), and the compositor scales it under the window. The stage is drawn for its captions, controls and state, and no longer for each picture. This holds full screen, maximized and on the main window's stage. Where the picture reaches a rounded corner of its window, as in the movie window and Picture in Picture, Watch draws it, once for each frame the display shows (`LMRedrawAtFrame`). Set `LUMEN_PICTURE_DRAWN=1` to have Watch draw it everywhere. See [Drawing](../wayland/README.md#drawing).

## Audio, Subtitles, Tray and Now Playing

* Watch discovers embedded audio and subtitle tracks dynamically via GStreamer (`playbin` / `appsink`). Choose alternate audio languages or toggle subtitle cues from the stage track menus.
* Choose the transport bar **Cast** icon or **Playback → Cast to Device** to stream the active movie file, DVR recording or live IPTV channel to a Google Cast, AirPlay 2 or Miracast device (shared `LumenCast.h` IPC). Local audio mutes and pauses while casting, Play/Pause/Seek/Stop forward to the receiver, and local playback restores when casting stops.
* Press **Ctrl+Shift+P** (or choose **View → Picture in Picture** or the transport bar PiP button) to float video in a compact 16:9 **Watch — Picture in Picture** window (`384 × 216` default, `288 × 162` minimum) with Play/Pause, Mute, Return to Full Window, and Close controls. Drag to snap magnetically to any of the four work-area corners (or over-drag past an outer left/right edge to tuck to a `28`-unit peek handle), or use `Super+Shift+P` / `Super+Shift+T` / `Alt+Space` for keyboard corner cycling and tucking. Closing the PiP window stops playback per Purposeful Lifetime; **Return to Full Window** restores the full layout seamlessly.
* Watch registers on the session D-Bus at `org.mpris.MediaPlayer2.LumenWatch` (`Identity = "Watch"`), exposing Play, Pause, PlayPause, Stop, Next, Previous, Raise and current movie or channel/program metadata to the desktop **Now Playing** window and hardware media keys. Rapid channel stepping silences the prior stream immediately, coalesces intermediate hops on the main thread, and tears down old GStreamer pipelines asynchronously on a bounded background pool so slow or unresponsive streams never freeze the UI or block quitting.
* Watch also exports `org.lumenstep.MCP` (`org.lumenstep.tv`) for **Assistant** (`Super+A`) and **Desktop MCP (`lumen-mcp`)** (`watch_get_status`, `watch_search_channels`, `watch_get_schedule`, `watch_list_recordings`, `watch_play_channel`, `watch_control_playback`, and Tier-3 `watch_record_stream`), allowing agents to search thousands of channels and XMLTV listings, tune directly by channel ID/number/name, inspect stream connection health, switch audio/subtitle tracks or PiP, and manage DVR recordings without exposing embedded stream credentials or query tokens.
* Closing the main window (**Ctrl+W** or window Close) during live playback or an active DVR recording keeps the stream running quietly in the background and shows a Watch TV status icon in the top-panel **Tray** (`org.kde.StatusNotifierItem`): click the tray icon (or Watch in the Dock) to reopen the window, scroll to adjust volume, or right-click the tray icon to pause, switch channels or choose **Stop & Quit Watch**. **Ctrl+Q** ends active work and quits cleanly.

## DVR Recordings

* Press **Ctrl+D** while watching a channel to capture the live stream losslessly with `ffmpeg -c copy -f mpegts` into the recordings directory. Recording stops by itself before the drive is full, and ends with Watch if Watch is killed. What was saved until then plays.
* Recordings appear in **Ctrl+3** with duration, file size and status. One that ended early says **Stopped early** and why. You can play back any completed `.ts` recording directly in Watch, reveal it in Files or move it to Trash with **Ctrl+Z** Undo file restoration.

## M3U, XMLTV and Offline Preview Boundaries

* **M3U / M3U8**: Supports `#EXTM3U` `url-tvg` / `x-tvg-url`, `#EXTINF` (`tvg-id`, `tvg-name`, `tvg-chno`, `tvg-logo`, `tvg-language`, `group-title`, `catchup-days`, `radio`), `#EXTGRP`, `#EXTVLCOPT` (`http-user-agent`, `http-referrer`), relative stream paths, direct single-HLS `.m3u8` detection and clean M3U export.
* **XMLTV**: Parses plain `.xml` and gzipped `.xml.gz` XMLTV guides with timezone-aware timestamps (`+0000`, `+0100`, `-0500`) and XXE/entity expansion disabled.
* **What a list may do**: Lists and guides are read on a background thread, up to 64 MB each, over HTTP or HTTPS only. A list from the internet can name only `http(s)`, `rtsp(s)`, `rtp` and `udp` channels, never a file on this computer, and cannot add request headers of its own. A web page or guide where a list should be is explained.
* **Offline Demo & Security**: Watch fetches nothing until you choose a collection or add a link. Non-personal sessions seed synthetic demo fixtures (`tv/seed_fixtures.py`) into `/tmp/lumen-tv-demo` with `LUMEN_TV_AUDIO_SINK=null`. In offline mode (`offlineOnly`), `LWSourceFetcher` refuses outbound HTTP/HTTPS URLs; local loopback testing requires explicit `LUMEN_TV_ALLOW_LOCALHOST=1`. Private playlists, sources and history stay in the user's checkpoint directory without credential logging.

### Where a channel's language comes from

Few lists say it. Watch takes the first answer it finds:

1. `tvg-language` in the list, as codes (`eng`, `es-MX`) or names, several between semicolons. Nothing replaces it.
2. The public list of feeds that [iptv-org](https://github.com/iptv-org/database) publishes, by the channel's `tvg-id` (`ERT1.gr`, or `Euronews.fr@English` for one feed of a channel).
3. A `group-title` that spells a language out, such as `Spanish` or `Arabic | News`. Prefixes such as `AR |` are left alone: they name a country as often as a language.
4. The sound of the channel, when it plays and its tracks name their languages. Watch never opens a channel only to ask.

The list of feeds (`https://iptv-org.github.io/api/feeds.json`, under a megabyte to download) is fetched only when one of your lists comes from iptv-org or Free-TV. The request says nothing about your channels: Watch looks them up on this computer, in `channel-languages.tsv` beside its other state, and fetches a new one with a refresh after 14 days. If that fails, an older one still answers. Lists of your own never cause the download.

`LWLanguages.inc` holds the names and reads the list of feeds. An agent sees `languages` for each channel, and `watch_search_channels` takes a `language`.

## Build and Verify

```bash
# Build LumenWatch.app and unit/engine test binary in rootless Podman
bash tv/run build

# Change the quality of an encrypted channel under Valgrind
bash tv/run hls

# Run full unit, GStreamer stream engine, DVR recorder, and headless Wayland walkthrough
./lumen watch-test
```

The test suite (`tv/test.sh`) seeds synthetic multi-channel M3U, XMLTV (`.xml` and `.xml.gz`), HLS and multi-track audio/subtitle streams, serves them over loopback HTTP (`127.0.0.1:18923`) inside `--network=none`, runs `tv/tests_tv.m` (`lumen-tv-tests`) and `tv/tests_resilience.m` (channels that drop, freeze, vanish or send rubbish, hostile lists, and recordings that end early), and drives `LumenWatch` on headless `labwc-native` (`tv/session-test`) verifying `libgnustep-wayland`, `Lumen.theme`, `DBusMenu`, the first page and **Watch Free TV**, channels that do not play, channels by language in the list and the guide, **Find Free Channels** (`Ctrl+Shift+D`), MPRIS2, live playback, Program Guide, the sheet for your own channels, recording, movie file playback and resume, and dark appearance. Outputs and screenshots are saved under `build/tv/`.
