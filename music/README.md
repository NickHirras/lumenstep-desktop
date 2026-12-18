# Music

Music plays local audio through the desktop’s PulseAudio service, including PipeWire’s PulseAudio server. Open files with **Ctrl+O**, import a folder with **Ctrl+Shift+O**, or start in `~/Music`. The offline sample library uses paced silent playback.

## Browse and play

* **Ctrl+1** opens Songs, **Ctrl+2** Albums, **Ctrl+3** Artists and **Ctrl+4** Up Next. Use arrows and Return or double-click. Opening an album or artist leaves playback alone. Escape or Alt+Left returns to it. At narrow widths use Library to reach playlists.
* **Ctrl+F** filters the current collection. Escape restores the previous selection and scroll. F6 and Shift+F6 rotate through visible regions. Tab reaches individual actions.
* **Ctrl+P** toggles playback. Space works on the song list and playhead. On the playhead, Left and Right seek five seconds, Home and End reach the bounds. Drag to preview, release to seek or press Escape to cancel. A track switch cancels the drag.
* **Ctrl+J** appends the selected song. **Ctrl+K** inserts it after the playing occurrence. In Up Next, Alt+Up and Alt+Down move one occurrence and Delete removes it. Ctrl+Z and Ctrl+Shift+Z undo and redo queue changes. Removing the current song pauses playback. Starting a new list replaces the queue.
* **Ctrl+N** creates a playlist with the selected song. **Ctrl+L** offers a playlist destination. Adding to an imported list creates a private copy. Music imports and exports M3U and PLS. **Ctrl+D** toggles a favorite.
* **Ctrl+I** opens Track Tags. Save Tags (Ctrl+S) writes through TagLib. A pending edit stays bound to its file as you browse. Revert discards that edit. Music refuses to save over a changed file.
* Closing the library during playback keeps a small Activity window with transport and Library controls. Reopening Music raises the same player. Pause there to save and exit. Ctrl+Q ends playback and exits. Music stores private recovery state in `~/.local/share/lumen-music/player.plist` and keeps existing playlists under `playlists/`. Restart always opens paused.

## Output and media keys

Music requests a non-movable output stream before submitting PCM. Automatic track changes and seeks retain the sink name, index and port. Losing the stream or changing its port pauses playback. Choose an output in Sound & Media and explicitly resume. There is no automatic fallback to ALSA, another sink or silence during personal playback. A server that retasks a port on the same sink can deliver samples before reporting a change. Separate sink removal is tested. Physical jack switching and PipeWire policy need hardware verification.

The shell chooses one MPRIS player for each hardware key. Music publishes playback state, title, artist and transport capabilities. Raise returns to the library. The shell does not yet display LumenKit activities in its notification panel.

## Build and verify

Run `bash music/run build` or `bash music/run test` from the project root with the desktop image available. The standalone build uses GNUstep, libsndfile, TagLib C bindings, libpulse and GIO. The test image includes PulseAudio, Orca and pyatspi. It receives no host audio sockets or devices.

The test synthesizes FLAC, Ogg and WAV tracks, runs decoder and playlist checks, then starts a private Wayland session. It records both null-sink monitors, removes the headphone sink and checks the speaker monitor for silence. It also tests duplicate reorder, keyboard and pointer commands, AT-SPI slider actions, Orca focus, media keys with a focused paused video fixture, close, reopen, recovery and failed writes. Look under `build/music/` for captures and logs. Orca runs with speech and braille disabled.

Format coverage depends on libsndfile. Typical builds support FLAC, Ogg Vorbis, Opus, MP3, WAV, AIFF and AU. AAC, ALAC and DRM playback are outside this decoder. Sleeves are deterministic drawings based on album names.

## Upstream Reuse, Licensing & Adaptations

- **Upstream project**: GNUstep Cynthiune 1.0.0 (`https://gap.nongnu.org/cynthiune/`, Debian `cynthiune.app` 1.0.0-4).
- **License**: `GPL-2.0-or-later` (fully compatible with LumenStep's `GPL-2.0-or-later`). Upstream copyright notices are preserved in `music/UPSTREAM-COPYRIGHT` and source headers.
- **Reused / Adapted from Cynthiune**:
  - **Playlist Archivers (`LMPlaylistArchiver` in `music/LMModels.m`)**: Adapted from Cynthiune's `M3UArchiver.m` and `PLSArchiver.m` (`#EXTM3U`/`#EXTINF` and `[playlist]` `FileN`/`TitleN`/`LengthN` import & export).
  - **TagLib Metadata (`LMTrack` in `music/LMModels.m`)**: Adapted from Cynthiune's `Bundles/Taglib/Taglib.m` to read and save ID3/Vorbis/FLAC tags via `libtag-c`, updated from deprecated `-cString` to UTF-8 `-fileSystemRepresentation`, and extended with audio properties and `libsndfile` WAV RIFF INFO fallbacks.
  - The original streaming loop was adapted from Cynthiune’s `Bundles/AO/ao.m`. Music now feeds libsndfile PCM to a nonblocking PulseAudio stream. The worker owns decoding, gain and metering. AppKit owns queue identity and playback commands.
