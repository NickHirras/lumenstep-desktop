# Listen

Listen plays local music, DRM-free audiobooks, podcast episodes and live radio through the desktop’s PulseAudio service, including PipeWire’s PulseAudio server. Open files with **Ctrl+O**, import a folder with **Ctrl+Shift+O**, or start in `~/Music`. The offline sample library uses paced silent playback. Launch with `./lumen listen` or the installed `lumen-listen`. The package `lumenstep-music`, desktop ID, previous commands, playlists and private data directory stay compatible with Music.

![Listen displaying music, podcasts, audiobooks, and internet radio](../docs/screenshots/tour/listen.webp)

Listen uses the unified 48-unit header, spring-driven `LMRowList` navigation, tactile `LMBarButton` transport controls (`-acknowledgePress`), calm `LMLoadingIndicator` category/service loading states and wavy `LMProgress` offline download transfers, and live Light/Dark palette sync.

In the library, use the sidebar button or **Ctrl+Shift+B** to switch between browsing and the collection. Drag the divider to resize the sidebar, drag past its minimum to fold it, or click its arrow to reopen it. Narrow and portrait windows show one page at a time. Listen remembers your chosen width and visibility when space returns. **View → Reset Sidebar** restores the defaults.

## Play audio files

Double-click an MP3 or other supported audio file in Files, or use **Ctrl+O** in Listen. A compact player starts the first file and plays the selected files in order. It shows the file’s title, artist and embedded cover when available. Press **Space** on the seek bar to play or pause, use **Left** or **Right** there to seek five seconds, and press **Tab** to reach volume and other controls. **Ctrl+[** and **Ctrl+]** move between tracks.

**Add to Library** remembers the current file at its existing location. **Open Library** (**Ctrl+Shift+L**) expands Listen while playback continues. **Playback → Return to Library Queue** (**Ctrl+Shift+P**) restores the previous queue and leaves playback paused at the saved position. Starting Listen again without a file also restores that queue in the full library.

Closing the compact player leaves active playback in desktop Activities. Choose the activity to reopen the player. Pausing or finishing playback ends Listen when it has no open windows or other work. The temporary file list lasts for the current playback session.

## Transcripts

Press **Ctrl+T** or choose **Transcript** in the player to turn speech into text on this computer. It works for a local track, a downloaded episode and the current chapter of an audiobook. Live radio, server audio and episodes you have not downloaded have no local file, so the button explains what to do instead. The buttons in Downloads and in an open book transcribe the selected row. The first run needs the speech model from **System Settings → Input Devices → Voice Dictation**. Nothing is uploaded and the microphone is never used.

* The transcript opens beside the library or below the compact player and highlights the phrase you hear. Click a phrase, or choose one with the arrows and press Return, to move playback there. Paused audio stays paused. If another track is playing, the transcript’s track is loaded first.
* **Ctrl+F** searches the transcript while it has the keyboard, ignoring case and accents. Return moves to the results. Escape clears the search, then closes the transcript.
* **Save Quote to Editor** saves the selected phrase, the search results or the phrase now playing as Markdown with its title and timestamps, then opens it. Quotes are private files in `~/.local/state/lumenstep/listen-quotes/`. The preview keeps them in its runtime directory.
* **Summarize in Assistant…** prepares a draft with the transcript attached. Nothing is sent until you send it.
* **Cancel** or **Ctrl+T** stops a transcription. Closing the window lets it finish in **Window → Activity**. A finished transcript is kept in a private cache and opens at once next time, until the audio file changes.

`lumen-listen -SeekSeconds 754 "/path/to/episode.mp3"` opens audio at a position. Without a file it moves whatever is loaded. A running Listen moves in place. Assistant uses the same controls through [`listen_mcp.py`](../desktop/listen_mcp.py), which refuses while the session is locked and never receives server addresses or tokens.

## Listen Now

Press **Ctrl+0** to return home. With an empty library, choose Podcasts, Radio, Audiobooks or Add Folder. After listening, home shows recent plays, the latest episodes from subscriptions, favorite stations and music from different albums. Arrows select a card and Return opens it. Double-click does the same. Starting a new source replaces Up Next. Use Play Next or Add to Queue for individual episodes.

### Services and Now Playing

**Ctrl+/** opens Services to stream music directly from your own Navidrome or Jellyfin server, or listen to books by chapter from Audiobookshelf. Listen lists only sources it plays natively inside the app. The offline preview never connects to servers.

Choose **Now Playing** from the desktop sound menu or press **Ctrl+;** in Listen. This independent player window works even when Listen is closed. It shows the active MPRIS player, title, artist, available artwork and supported transport controls. **Ctrl+P** toggles playback. Use **Output…** to open the shared sound settings. In Automatic mode the most recently started playing session wins. Choosing a player directs both the window and hardware keys to that session until you select Automatic, close the window or the player disappears. Some browsers expose only the active media tab. Missing artwork and unavailable seeking are expected for some players.

The window closes on lock. Playback keys work while locked by default, with no track information in the key overlay. Clear **Allow playback keys while locked** to disable those commands while locked. The preference survives closing the window. Other applications control their own audio routing and responses to device loss.

### Personal servers

From Services choose a server and enter its trusted HTTPS address, including any base path. A certificate trusted by the system is required. Redirects are refused. Only one server is connected at a time. **Ctrl+F**, type and Return searches the server. Return on a song plays from the selected result. Use the Browse menu for page controls or **Disconnect Server** at narrow widths.

* **Navidrome** uses your username and password with the [Subsonic API](https://www.navidrome.org/docs/developers/subsonic-api/). Each request uses a fresh salt. Enable compatible password authentication on the server.
* **Jellyfin** exchanges your username and password for a session token. Music playback uses the original file. Neither music adapter requests transcoding. Lists load 100 songs at a time.
* **Audiobookshelf** uses a bearer API token. Choose a book library, open a book and play a chapter. Listen uses the [Audiobookshelf API](https://api.audiobookshelf.org/) and requires file download permission for ranged playback. Search returns up to 100 matches. Bookmarks and position are local to Listen. Listen does not update the server’s listening history.

Use **Disconnect** to stop that server’s stream and forget local credentials. Quit also clears the local session. Server-side tokens may remain valid. Manage those on the server. Listen keeps titles, media identifiers, queue entries and book progress locally for recovery. Reconnect to the same library before resuming. Listen never starts a saved stream on launch. There is no built-in subscription catalogue, DRM decryption or cross-service queue; use compatible desktop or browser players directly with Now Playing where MPRIS is supported.

### Audiobooks

Press **Ctrl+8** and choose **Add Book** for a single file or **Add Folder** for a book split across files. The installed launcher also accepts a folder or M4B file, for example `lumen-listen "/path/to/book folder"`. Listen reads M4B, M4A, MP3, FLAC, Ogg, Opus and WAV files in place. Folder imports include subfolders and sort numbers naturally so chapter 2 precedes chapter 10. Embedded chapter names and times take precedence. Files without chapters each form one chapter. The first file supplies the author and narrator when tagged. Listen uses the composer tag as a fallback for narration.

* Return opens the chapter list. **Ctrl+F** searches the shelf by title, author or narrator, or filters chapters and bookmarks by name. Escape clears a search or goes back. Choose **Play** on the shelf or a book on Listen Now to continue. Listen saves each book’s position and replays up to five seconds for context within the same chapter.
* Return on a chapter or bookmark plays from its exact position. **Ctrl+[** restarts a chapter or goes to the preceding one near the start. **Ctrl+]** advances. Previous and Next media keys use the same actions.
* **Ctrl+'** captures the current position. Type a name and press Return, or leave it blank to use the timestamp. **Ctrl+9** opens bookmarks for the selected or current book. Delete removes the selected bookmark. In Bookmarks, **Ctrl+Z** and **Ctrl+Shift+Z** undo and redo changes for that book.
* **Ctrl+Shift+T** changes book speed from 0.5× to 3× independently of podcasts. The time remaining reflects that speed. The playhead and bookmarks use the original timeline.
* **Ctrl+H** pauses playback at the end of the current chapter. Press again to cancel. Pausing, seeking or switching books clears the chapter timer. For a fixed interval, use **Playback → Sleep Timer** to pause in 30 minutes.

**Remove from Shelf** leaves the originals, bookmarks, queue and progress intact. Adding the same path again refreshes the index. Missing or replaced files pause playback. Restore the original or re-add the book, then choose Play. Changing the order or lengths of files can change what a saved timestamp points to. A different path creates a separate book. Imports are limited to 1,000 parts and ten days of audio per book. Audible AAX, other protected formats and account libraries are unsupported.

### Podcasts

Press **Ctrl+5** to browse **Subscribed**, **Science**, **History** or **Comedy** shows, or press **Ctrl+F**, enter a show name and press Return to search [Apple Podcasts](https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/iTuneSearchAPI/Searching.html). A complete HTTP(S) feed URL goes directly to its publisher. Click **Episodes** (or select a show and press Return) for episodes, or click the row’s star (**★** / **Ctrl+B**) to subscribe. Escape clears a directory search or returns to shows. **Browse → Import Podcasts…** adds the subscriptions another podcast app exported (an OPML file) without contacting the publishers. Opening a subscribed show refreshes its cached episodes. **Ctrl+U** refreshes it.

Use **Back** or **Alt+Left** to return from episodes to shows, from chapters to the audiobook shelf, or from bookmarks to chapters. **Alt+Right** revisits the same detail with its selection and scroll position. Revisiting a detail leaves playback, downloads and subscriptions alone.

* Return plays the selected episode. Listen remembers each position separately. The two transport buttons skip back 15 seconds and forward 30 seconds. **Ctrl+Shift+T** cycles podcast speed in quarter steps from 0.5× to 3×. **Playback → Sleep Timer** pauses after 30 minutes. Choose it again to cancel.
* **Ctrl+Y** opens show notes. Listen requests linked Podcasting 2.0 JSON chapters and text transcripts when present. Their availability and format depend on the publisher.
* **Ctrl+E** downloads an episode or removes its offline copy. **Ctrl+7** shows Downloads. **Window → Activity** shows current work. **Ctrl+.** cancels a pending request. Only one lookup or transfer runs at a time alongside playback.
* Opt into **Browse → Auto-download Latest on Refresh** per subscribed show. Opening or refreshing that show checks its newest episode and downloads it if unplayed. **Browse → Remove Finished Downloads** opts into cleanup at playback completion. Unsubscribing keeps saved downloads.

### Radio

Press **Ctrl+6**. Use the leading **Stations | Program Guide** switcher to move between live station streams and broadcast schedules, and use **Saved | Popular | AM | FM** to browse saved favorites, top [Radio Browser](https://docs.radio-browser.info/) streams, or AM and FM broadcasts (combining verified US public radio streams with matching Radio Browser stations). Press **Ctrl+F** and Return to search Radio Browser. A word looks for the name of a station or its call sign, then for a kind of music, then for a state. To choose which, write `state:Illinois`, `country:Canada`, `countrycode:US`, `tag:jazz` or `language:Spanish`. Escape or **Clear Search** returns to your selected band tab.

You can also enter a direct HTTP(S) audio URL or a static M3U or PLS URL containing an absolute stream address. Listen uses the first eligible address. Click **Play** on a row (or press Return) to tune in, and click a row’s star (**★** / **Ctrl+B**) to save or remove a station in **Saved**. Live streams display ICY titles when supplied. Pause disconnects. Play reconnects at the live position.

#### Program Guide

Switch to **Program Guide** in Radio, choose **Browse → Program Guide**, or press **Ctrl+\\**. The guide covers 37 US public radio streams across 17 states. It combines [New York Public Radio](https://www.wnyc.org/live?schedule=true) with schedules from 34 stations using NPR’s Cadence widgets. The station directory covers many more stations than the guide.

Search for a call sign, frequency or city such as `WKAR`, `670 AM` or `Austin`. A simulcast has one listing even when it airs on both bands. Program details and the number of days ahead vary by broadcaster.

| Region | Stations and streams |
| --- | --- |
| Alaska | KBBI, KDLG, KOTZ, KYUK |
| West | KAZU, KJZZ, KUAZ, KUER, KUNC, KUOW |
| Midwest | KBIA, KCUR, WBAA News, WBAA Classical, WEMU, WFYI, WGUC, WKAR NewsTalk, WKAR FM, WOSA, WOSU, WVXU |
| Northeast | New Sounds, WAMC, WESA, WNYC FM, WQXR, WSHU News and Talk, WXXI News |
| South | KUT, KUTX, WFAE, WHRV, WLRN, WQCS, WUNC, WUSF |

* Press **Ctrl+F** and type a program, station, episode or topic. Listen searches the published titles and descriptions locally. Return moves focus to the results. Escape clears the search.
* Times are local. Use the **All | On Now | Following** switcher to view the full schedule, narrow to live broadcasts, or see upcoming airings of followed shows. Click **Listen** (or press Return) on a live program to tune in, or click **Details** on a future airing to read its description and start time. Future listings never start playback automatically.
* Click a row’s star (**★**) or **Follow** (**Ctrl+B**) to save a show by title across all 37 stations. Switch to **Stations** (or press Escape with the search cleared) to return to station browsing.
* Opening the guide reuses schedules less than 15 minutes old. **Refresh** requests new schedules from New York Public Radio and NPR Cadence immediately. Listen keeps the last usable schedule per station in its private data directory for connection failures. Expired listings disappear. Cached times may change. **Ctrl+.** cancels a lookup. The offline preview uses sample listings only.

### Network and storage

A personal session is required for network use. No account is required. Directory providers see submitted searches. Publishers see requests for feeds, episode details and audio. Private RSS URLs can contain access tokens. Use HTTPS and keep the local checkpoint private. Listen stores subscriptions, feed and media URLs, listening history and progress in the user-only checkpoint, without encryption. It excludes addresses from command lines and error messages. Plain HTTP stations and feeds are unencrypted. The preview uses synthetic samples only.

Listen accepts RSS feeds with audio enclosures and keeps up to 100 episodes per response. Imports accept up to 500 unique feed URLs. Downloads are limited to 512 MiB each. Local network addresses, authenticated logins, DRM, HLS and nested playlists are unsupported. Seeking a streamed episode may require reading from its beginning. A lost connection leaves playback paused for explicit retry.

## Browse and play

* **Ctrl+1** opens Songs, **Ctrl+2** Albums, **Ctrl+3** Artists and **Ctrl+4** Up Next. Use arrows and Return or double-click. Opening an album or artist leaves playback alone. Escape or Alt+Left returns to it. At narrow widths use Library to reach playlists.
* **Ctrl+F** filters the current collection. Escape restores the previous selection and scroll. F6 and Shift+F6 rotate through visible regions. Tab reaches individual actions.
* **Ctrl+P** toggles playback. Space works on the song list and playhead. On the playhead, Left and Right seek five seconds, Home and End reach the bounds. Drag to preview, release to seek or press Escape to cancel. A track switch cancels the drag.
* **Ctrl+J** appends the selected song. **Ctrl+K** inserts it after the playing occurrence. In Up Next, Alt+Up and Alt+Down move one occurrence and Delete removes it. Ctrl+Z and Ctrl+Shift+Z undo and redo queue changes. Removing the current song pauses playback. Starting a new list replaces the queue.
* **Ctrl+N** creates a playlist with the selected song. **Ctrl+L** offers a playlist destination. Adding to an imported list creates a private copy. Listen imports and exports M3U and PLS. A playlist is read up to 100,000 songs. A song’s title, artist, album and genre are read up to about a thousand characters each, on one line. **Ctrl+D** toggles a favorite.
* **Ctrl+I** opens Track Tags. Save Tags (Ctrl+S) writes through TagLib. A pending edit stays bound to its file as you browse. Revert discards that edit. Listen refuses to save over a changed file.
* Closing the library during playback keeps a small Activity window with transport and Library controls. Reopening Listen raises the same player. Pause there to save and exit. Ctrl+Q ends playback and exits. Listen stores private recovery state in `~/.local/share/lumen-music/player.plist` and keeps existing playlists under `playlists/`. Restart always opens paused.
* Listen remembers what it read from each song in `songs.plist` there and opens a file again only when it has changed. More than 48 new songs at a launch, an imported folder and **Rescan Library** are read on a reader thread with **Stop** at hand. The folder, favorites and playlists of a drive that is not plugged in are kept for when it is back.
* Choose the transport bar **Cast** icon or **Playback → Cast Audio to Device** to stream the active song, downloaded podcast episode, audiobook chapter or live radio URL to a Google Cast or AirPlay 2 TV or speaker via shared `LumenCast.h`. Local audio mutes and pauses while casting, Play/Pause/Seek/Stop forward to the receiver, and local mute restores when casting stops.

## Output and media keys

Listen requests a non-movable output stream before submitting PCM. Automatic track changes and seeks retain the sink name, index and port. Losing the stream or changing its port pauses playback. Choose an output in Sound & Media and explicitly resume. There is no automatic fallback to ALSA, another sink or silence during personal playback. A server that retasks a port on the same sink can deliver samples before reporting a change. Separate sink removal is tested. Physical jack switching and PipeWire policy need hardware verification.

The shell chooses one MPRIS player for each hardware key. Listen publishes playback state, occurrence identity, title, artist, generated artwork, duration, position and transport capabilities. Raise returns to the current player.

## Build and verify

Run `bash music/run build` or `./lumen listen-test` from the project root with the desktop image available. The standalone build uses GNUstep, libsndfile, TagLib C bindings, libpulse and GIO. The isolated Python helper uses defusedxml, PyAV and FFmpeg’s ffprobe for local book metadata. It sends decoded PCM to the same output engine as local tracks. The test image includes PulseAudio, Orca and pyatspi. It receives no host audio sockets or devices. `music/test.sh` also runs from the project root in the desktop image alone, without the Orca checks.

`bash music/transcript-test` drives transcripts in private headless sessions with sample phrases. It covers start positions, search, phrase playback, quotes, the Assistant draft, books, episodes, cancellation, closing during a job and a missing speech model, by keyboard, pointer and accessibility actions. Name `compact`, `library` or `jobs` to run one part. Captures go to `build/music/transcripts/`. `python3 -m unittest desktop/test_listen_mcp.py` checks the recognition helper, its cache and its desktop tools.

A loopback-only fixture server supplies directory searches, subscriptions, chapter data, radio metadata, all three personal server protocols and audio. Tests exercise app and desktop playback, stale seeks, lock-marker privacy, secret masking, authentication recovery, range reads and multipart streaming. The test stops the server before checking downloaded playback after restart. The test synthesizes a chaptered M4B, a multipart MP3 book and FLAC, Ogg and WAV tracks, runs decoder and playlist checks, then starts a private Wayland session. It records both null-sink monitors, removes the headphone sink and checks the speaker monitor for silence. It also tests duplicate reorder, keyboard and pointer commands, AT-SPI slider actions, Orca focus, media keys with a focused paused video fixture, compact file playback and library recovery, close, reopen, recovery and failed writes. Look under `build/music/` for captures and logs. Orca runs with speech and braille disabled.

Local music file coverage depends on libsndfile. Typical builds support FLAC, Ogg Vorbis, Opus, MP3, WAV, AIFF and AU. The separate audiobook decoder supports unprotected AAC in M4B and M4A. Sleeves are deterministic drawings based on album, book, station or show names.

## Upstream Reuse, Licensing & Adaptations

- **Upstream project**: GNUstep Cynthiune 1.0.0 (`https://gap.nongnu.org/cynthiune/`, Debian `cynthiune.app` 1.0.0-4).
- **License**: `GPL-2.0-or-later` (fully compatible with LumenStep's `GPL-2.0-or-later`). Upstream copyright notices are preserved in `music/UPSTREAM-COPYRIGHT` and source headers.
- **Reused / Adapted from Cynthiune**:
  - **Playlist Archivers (`LMPlaylistArchiver` in `music/LMModels.m`)**: Adapted from Cynthiune's `M3UArchiver.m` and `PLSArchiver.m` (`#EXTM3U`/`#EXTINF` and `[playlist]` `FileN`/`TitleN`/`LengthN` import & export).
  - **TagLib Metadata (`LMTrack` in `music/LMModels.m`)**: Adapted from Cynthiune's `Bundles/Taglib/Taglib.m` to read and save ID3/Vorbis/FLAC tags via `libtag-c`, updated from deprecated `-cString` to UTF-8 `-fileSystemRepresentation`, and extended with audio properties and `libsndfile` WAV RIFF INFO fallbacks.
  - The original streaming loop was adapted from Cynthiune’s `Bundles/AO/ao.m`. Listen now feeds libsndfile PCM to a nonblocking PulseAudio stream. The worker owns decoding, gain and metering. AppKit owns queue identity and playback commands.
