# Listen

Listen plays local music, podcast episodes and live radio through the desktop’s PulseAudio service, including PipeWire’s PulseAudio server. Open files with **Ctrl+O**, import a folder with **Ctrl+Shift+O**, or start in `~/Music`. The offline sample library uses paced silent playback. Launch with `./lumen listen` or the installed `lumen-listen`. The package `lumenstep-music`, desktop ID, previous commands, playlists and private data directory stay compatible with Music.

## Listen Now

Press **Ctrl+0** to return home. With an empty library, choose Podcasts, Radio or Add Folder. After listening, home shows recent plays, the latest episodes from subscriptions, favorite stations and music from different albums. Arrows select a card and Return opens it. Double-click does the same. Starting a new source replaces Up Next. Use Play Next or Add to Queue for individual episodes.

### Podcasts

Press **Ctrl+5**, then **Ctrl+F**. Enter a show name and press Return to search [Apple Podcasts](https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/iTuneSearchAPI/Searching.html). Science and Comedy are shortcuts. A complete HTTP(S) feed URL goes directly to its publisher. Select a show and press Return for episodes or **Ctrl+B** to subscribe. Escape returns to shows. **Browse → Import OPML** adds subscriptions without contacting the publishers. Opening a subscribed show refreshes its cached episodes. **Ctrl+U** refreshes it.

* Return plays the selected episode. Listen remembers each position separately. The two transport buttons skip back 15 seconds and forward 30 seconds. **Ctrl+T** cycles podcast speed in quarter steps from 0.5× to 3×. **Playback → Sleep Timer** pauses after 30 minutes. Choose it again to cancel.
* **Ctrl+Y** opens show notes. Listen requests linked Podcasting 2.0 JSON chapters and text transcripts when present. Their availability and format depend on the publisher.
* **Ctrl+E** downloads an episode or removes its offline copy. **Ctrl+7** shows Downloads. **Window → Activity** shows current work. **Ctrl+.** cancels a pending request. Only one lookup or transfer runs at a time alongside playback.
* Opt into **Browse → Auto-download Latest on Refresh** per subscribed show. Opening or refreshing that show checks its newest episode and downloads it if unplayed. **Browse → Remove Finished Downloads** opts into cleanup at playback completion. Unsubscribing keeps saved downloads.

### Radio

Press **Ctrl+6**. Find Stations browses popular stations from [Radio Browser](https://docs.radio-browser.info/). Search by station name, `tag:jazz`, `country:Canada` or `language:Spanish`. A direct HTTP(S) audio URL works too. Press **Ctrl+B** to save or remove a favorite. Live streams display ICY titles when supplied. Pause disconnects. Play reconnects at the live position.

### Network and storage

A personal session is required for network use. No account is required. Directory providers see submitted searches. Publishers see requests for feeds, episode details and audio. Private RSS URLs can contain access tokens. Use HTTPS and keep the local checkpoint private. Listen stores subscriptions, feed and media URLs, listening history and progress in the user-only checkpoint, without encryption. It excludes addresses from command lines and error messages. Plain HTTP stations and feeds are unencrypted. The preview uses synthetic samples only.

Listen accepts RSS feeds with audio enclosures and keeps up to 100 episodes per response. Imports accept up to 500 unique feed URLs. Downloads are limited to 512 MiB each. Local network addresses, authenticated logins, DRM, HLS and playlist-based streams are unsupported. Seeking a streamed episode may require reading from its beginning. A lost connection leaves playback paused for explicit retry.

## Browse and play

* **Ctrl+1** opens Songs, **Ctrl+2** Albums, **Ctrl+3** Artists and **Ctrl+4** Up Next. Use arrows and Return or double-click. Opening an album or artist leaves playback alone. Escape or Alt+Left returns to it. At narrow widths use Library to reach playlists.
* **Ctrl+F** filters the current collection. Escape restores the previous selection and scroll. F6 and Shift+F6 rotate through visible regions. Tab reaches individual actions.
* **Ctrl+P** toggles playback. Space works on the song list and playhead. On the playhead, Left and Right seek five seconds, Home and End reach the bounds. Drag to preview, release to seek or press Escape to cancel. A track switch cancels the drag.
* **Ctrl+J** appends the selected song. **Ctrl+K** inserts it after the playing occurrence. In Up Next, Alt+Up and Alt+Down move one occurrence and Delete removes it. Ctrl+Z and Ctrl+Shift+Z undo and redo queue changes. Removing the current song pauses playback. Starting a new list replaces the queue.
* **Ctrl+N** creates a playlist with the selected song. **Ctrl+L** offers a playlist destination. Adding to an imported list creates a private copy. Listen imports and exports M3U and PLS. **Ctrl+D** toggles a favorite.
* **Ctrl+I** opens Track Tags. Save Tags (Ctrl+S) writes through TagLib. A pending edit stays bound to its file as you browse. Revert discards that edit. Listen refuses to save over a changed file.
* Closing the library during playback keeps a small Activity window with transport and Library controls. Reopening Listen raises the same player. Pause there to save and exit. Ctrl+Q ends playback and exits. Listen stores private recovery state in `~/.local/share/lumen-music/player.plist` and keeps existing playlists under `playlists/`. Restart always opens paused.

## Output and media keys

Listen requests a non-movable output stream before submitting PCM. Automatic track changes and seeks retain the sink name, index and port. Losing the stream or changing its port pauses playback. Choose an output in Sound & Media and explicitly resume. There is no automatic fallback to ALSA, another sink or silence during personal playback. A server that retasks a port on the same sink can deliver samples before reporting a change. Separate sink removal is tested. Physical jack switching and PipeWire policy need hardware verification.

The shell chooses one MPRIS player for each hardware key. Listen publishes playback state, title, artist and transport capabilities. Raise returns to the library. The shell does not yet display LumenKit activities in its notification panel.

## Build and verify

Run `bash music/run build` or `./lumen listen-test` from the project root with the desktop image available. The standalone build uses GNUstep, libsndfile, TagLib C bindings, libpulse and GIO. The isolated Python helper uses defusedxml and PyAV. It sends decoded PCM to the same output engine as local tracks. The test image includes PulseAudio, Orca and pyatspi. It receives no host audio sockets or devices.

A loopback-only fixture server supplies directory searches, subscriptions, chapter data, radio metadata and audio. The test stops the server before checking downloaded playback after restart. The test synthesizes FLAC, Ogg and WAV tracks, runs decoder and playlist checks, then starts a private Wayland session. It records both null-sink monitors, removes the headphone sink and checks the speaker monitor for silence. It also tests duplicate reorder, keyboard and pointer commands, AT-SPI slider actions, Orca focus, media keys with a focused paused video fixture, close, reopen, recovery and failed writes. Look under `build/music/` for captures and logs. Orca runs with speech and braille disabled.

Local file coverage depends on libsndfile. Typical builds support FLAC, Ogg Vorbis, Opus, MP3, WAV, AIFF and AU. AAC, ALAC and DRM playback are outside this decoder. Sleeves are deterministic drawings based on album, station or show names.

## Upstream Reuse, Licensing & Adaptations

- **Upstream project**: GNUstep Cynthiune 1.0.0 (`https://gap.nongnu.org/cynthiune/`, Debian `cynthiune.app` 1.0.0-4).
- **License**: `GPL-2.0-or-later` (fully compatible with LumenStep's `GPL-2.0-or-later`). Upstream copyright notices are preserved in `music/UPSTREAM-COPYRIGHT` and source headers.
- **Reused / Adapted from Cynthiune**:
  - **Playlist Archivers (`LMPlaylistArchiver` in `music/LMModels.m`)**: Adapted from Cynthiune's `M3UArchiver.m` and `PLSArchiver.m` (`#EXTM3U`/`#EXTINF` and `[playlist]` `FileN`/`TitleN`/`LengthN` import & export).
  - **TagLib Metadata (`LMTrack` in `music/LMModels.m`)**: Adapted from Cynthiune's `Bundles/Taglib/Taglib.m` to read and save ID3/Vorbis/FLAC tags via `libtag-c`, updated from deprecated `-cString` to UTF-8 `-fileSystemRepresentation`, and extended with audio properties and `libsndfile` WAV RIFF INFO fallbacks.
  - The original streaming loop was adapted from Cynthiune’s `Bundles/AO/ao.m`. Listen now feeds libsndfile PCM to a nonblocking PulseAudio stream. The worker owns decoding, gain and metering. AppKit owns queue identity and playback commands.
