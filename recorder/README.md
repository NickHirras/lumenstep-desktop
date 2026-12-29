# Lumen Recorder

**Lumen Recorder** (`LumenRecorder.app` / `lumen-recorder` / `org.lumenstep.recorder`) is a native Objective-C GNUstep AppKit + LumenKit application for local voice memos, lectures, and dual-channel local meeting transcripts.

## Features

- **Capture Modes**:
  - **Microphone** (`Ctrl+1`): Local default microphone capture into private `0600` audio files.
  - **System Audio** (`Ctrl+2`): Captures the active PipeWire/PulseAudio output monitor (`@DEFAULT_MONITOR@`) without touching the microphone or lighting the mic privacy lease.
  - **Meeting** (`Ctrl+3`): Captures microphone and system output monitor on separate channels/tracks and merges local Whisper segments deterministically into `[You]` and `[System]` speaker rows with zero cloud diarization.
- **Click-to-Scrub Audio**: Click or press `Return` on any timestamped transcript row (`00:12 · [You] ...` / `00:19 · [System] ...`) to seek playback directly to that segment's `start_seconds`.
- **Instant Search (`Ctrl+F`)**: `0 ms` filtering across recording titles and full transcript segments.
- Drag the divider to size the recording list. Use its arrow or **Ctrl+B** to fold or reopen it. In a narrow or portrait window, **Recordings** or **Alt+Left** returns to the list. Choosing a recording opens its transcript.
- **1-Click Actions**, shown once a recording has words:
  - **Copy Transcript** (`Ctrl+Shift+C`)
  - **Open in Editor** (`Ctrl+E`) — writes a `0600` Markdown draft under `~/.local/state/lumenstep/drafts/` and opens it in `LumenEditor`.
  - **Save Transcript…** (`Ctrl+Shift+E`) — a Markdown file
  - **Summarize in Assistant…** (`Ctrl+Shift+A`) — stages an unsent transcript attachment and prompt over `$XDG_RUNTIME_DIR/lumen-assistant.sock` without auto-sending.
- **Keep on Desktop** (**File → Keep on Desktop**) places a [desktop widget](../docs/hig/widgets.md) with the selected recording's title, duration and transcript excerpt. With no recording selected it places **Quick Voice Memo**, which shows the latest recording. **Open** returns to the recording. **New Memo** starts a microphone recording at once and shows Recorder, with the usual privacy indicator.
- **Privacy & Purposeful Lifetime**:
  - Stores recordings and `index.json` privately (`0700` directory, `0600` files) in `~/GNUstep/Library/LumenRecorder/` (overridable via `LUMEN_RECORDER_DATA_DIR`).
  - Publishes an active microphone privacy lease (`$LUMEN_RUN/lumen-recorder-mic.json`) only while actively capturing Microphone or Meeting audio.
  - Registers active recordings with `LMLifetime` (`$XDG_RUNTIME_DIR/lumen-activities.sock`) so closing the window mid-recording keeps capture controllable in **Live Activities**, while closing an idle window exits cleanly.
- **Desktop MCP (`lumen-mcp`)**:
  - Exports live `org.lumenstep.MCP` on `org.lumenstep.recorder` (`open_recording`, `seek`, `play_pause`, `start_recording`, `stop_recording`, `search_recordings`, `read_transcript`) and supports offline `index.json` store queries via `recorder_get_status`, `recorder_list_recordings`, `recorder_read_transcript`, `recorder_open_recording`, `recorder_start_recording` (`TIER_WRITE`), and `recorder_stop_recording`.

## Take notes during a meeting

Click **Add to Notes** or press **Ctrl+Shift+N** while recording or paused. Notes creates a private note in its Inbox with a link to the current take. Recording continues as before. The link still works when you stop or rename the recording.

For a saved recording, select it and click **Add to Notes** for just the link. To include a copy of the timestamped speaker lines, click the arrow beside the button and choose **Add Link and Transcript**. Both commands are also in **File**. Each creates a new note. Transcripts longer than 65,536 UTF-16 units stay in Recorder. You can still add the link and copy the parts you want.

In Notes, choose **Note → Capture Details… → Open in Recorder**. Opening a link never starts playback, recording or transcription. The audio stays in Recorder and nothing goes to Assistant. If you delete the recording, or no sound was saved, its link stops working. Any words you copied into Notes remain there.

The commands require Notes and an unlocked desktop session. The native handoff runs `/usr/bin/lumen-notes --json` with the request on standard input. A `lumen-recording:<id>` argument opens only that ID, including when a running Recorder receives it through the session bus. It never falls back to a title or transcript search.

## After you press Stop

The recording is saved and listed at once, and you can play, rename, export or delete it while Recorder turns the speech into words. The transcript area shows how far it has got, with **Cancel**. Recordings are transcribed one at a time, and you can start a new recording meanwhile. The job shows in **Live Activities**, so you can close the window: Recorder leaves when the words are done.

A recording with no transcript, because you canceled, quit in the middle or it was **Recovered**, offers **Make Transcript** (also in the **Recording** menu). One that failed offers **Try Again**. On a computer where transcripts aren't set up, the sound is saved and Recorder says so.

Recorder writes the words in the language spoken when the installed speech model knows more than one language, and finds that language by itself. With a model that knows only English, it asks for English, and a recording in another language says so instead of showing made-up words.

## When something goes wrong

Sound is written to disk as it arrives, so a recording survives a full disk, a killed app or a power cut up to the last moment written. If the microphone or sound system goes away, or the disk fills, Recorder stops, keeps what it has and says so until you do something else. It saves nothing, rather than silence, when no sound arrived at all. At the next start it lists any recording left unlisted as **Recovered**. A list of recordings it cannot read is set aside as `index.json.damaged-…`, never written over. Made-up sound is only used in tests and previews.

## Try & Test

```bash
./lumen recorder
./lumen recorder-test
```

CLI flags:
- `-SelectRecording <id_or_query>` — open directly to a recording matching an ID, title, or transcript query.
- `-SeekSeconds <float>` — jump playback position directly to `<float>` seconds.
