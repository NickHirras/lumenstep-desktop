# Media Controls

Open the panel speaker to adjust sound or choose a device. Keep output first, input second and webcam last. Leave Sound settings within reach. Scrolling the speaker changes output by five percentage points. A zero setting and a muted device are different states.

## Adjust a level

Give each audio route a separate mute target, device disclosure and graduated slider with an editable percentage. Keep the gain visible while muted. Mark mute in words and on the symbol. Never unmute on a gain change. Use a check for the selected device and an independent ring for keyboard focus.

Use [LMLevelSlider](../../kit/LumenTransport.h) for a percentage with one-point precision (`0–100%` for output volume, and `0–150%` for microphone input gain so quiet microphones can use up to `+10.6 dB` of PipeWire/PulseAudio cubic pre-gain above `100%` unity). When a slider extends past `100%`, mark the `100%` unity graduation visibly and snap pointer drags gently within two points of `100%` while preserving exact one-point keyboard and numeric entry. The thumb follows the pointer exactly. Its grip grows by one track thickness on press and settles on release. Keyboard and external changes update the number immediately and retarget the [shared spring](README.md#one-action-one-moving-detail) from its current position and velocity. Start a new device at its own value. Stop requesting frames at rest. Reduced motion places everything directly.

Bind a drag to its starting device and instance. Release commits once. Escape cancels the preview. Left and Right change one point, Home and End reach the limits and typing a percentage followed by Return commits the exact setting. Expose the name, range, value and increment actions through AT-SPI. Committing a non-zero output volume change or selecting a different unmuted output plays a brief confirmation chime pinned to that output unless a speaker tour is already playing or the session is locked.

## Switch devices

Open one list inline below its controls. Clip the rows at the moving edge and move adjoining controls with that edge. Keep text at its resting size. Reverse in place. Scroll a long list to the current route. Up and Down move focus, Return selects and Escape returns to the disclosure without a change.

Lead with the active port and connected display when known. HDMI / DP numbers identify audio routes and need not match socket markings. Never infer a display from enumeration order. Give remaining collisions a short distinguishing prefix. Keep the full device ID as the command target. Sort available routes above disconnected hardware ports, separate the disconnected group with a subtle rule, dim disconnected rows to `disabledText` (`46%` ink) with no hover wash or focus stop, and mark each disconnected row with a trailing **Unplugged** capsule badge rather than mutating its device name. On hotplug retain focus by identity, cancel stale edits and refresh after failures. Never retry a failed edit on the next default.

## Test speakers and microphone

Opening the panel reads metadata only. Exclude playback monitors and infrared biometric camera interfaces (including composite UVC functions whose 31-byte V4L2 card name truncates the `IR` suffix). The camera chooser never opens a video device.

* **Test speakers.** Offer **Test speakers** below the output level slider (and in **System Settings → Sound**) when the selected output is available and unmuted. Walk through the output's actual channel layout—**Left → Right → All speakers** on stereo, or **Front left → Front center → Front right → … → Subwoofer → All speakers** on surround—combining isolated per-channel musical motifs with spoken channel identification, ending with a full-stage musical cadence across all channels. Show the active channel inline (**Stop test · Left**, **Stop test · Right**, **Stop test · All speakers**) with zero layout shift. Stop immediately on **Stop test**, panel dismissal, mute, output change, disconnect, lock or completion. Never unmute or change gain for a test.
* **Test microphone.** Only **Test microphone** or **Adjust for me** starts sampling, with the selected, unmuted microphone pinned for that check. Offer **Stop test** in the same place. Stop on dismissal, mute, input change, disconnect, lock, error or timeout. **Test microphone** is strictly diagnostic: never record to disk, play back, change gain or unmute for a test.
* **Adjust for me.** Offer **Adjust for me** alongside **Test microphone** (and in **System Settings → Sound**) when the selected microphone is available and unmuted. Clicking **Adjust for me** displays **Stop · Speak…** and the live peak meter in place with zero layout shift, waits for sustained voiced activity above ambient room noise (ignoring silence and isolated transient taps so a silent room never cranks gain up), adjusts `0–150%` cubic input gain so speech peaks land near `65–75%`, and finishes automatically. Pressing Escape during calibration cancels and restores the starting gain; manual slider edits, mute, input change, disconnect, lock or dismissal stop calibration immediately. Never record to disk, play back or unmute during calibration.

The percentage describes configured gain. Show measured signal separately, only during the test. Use [LMPeakMeter](../../kit/LumenTransport.h) with linear, normalized peak observations. Rise immediately, decay a full scale in 650 ms and hold the peak marker for 450 ms before decay. With reduced motion show the sampled level directly. Reset when measurement ends. Keep missing data distinct from silence and avoid announcing each sample.

## Live Captions

Offer an opt-in **Live Captions** toggle in Media Controls and via **Super+Shift+C**, powered entirely offline by the shared on-device Whisper speech model. Never start Live Captions automatically on login; persist only the chosen audio source, text scale and model in personal sessions, and keep Preview sessions in memory only.

* **Floating caption strip.** Present a centered `OVERLAY` strip above the Dock reservation (`radius 12`, raised semantic surface passing 4.5:1 in Light and Dark modes, `0 ms` transitions and stationary level bars under Reduce Motion) that lifts cleanly above the Voice Dictation pill when both are open. Show up to two wrapped lines in `Google Sans Flex` with tabular figures alongside compact controls for **System Audio** / **Mic**, **Aa** (`normal` / `large`), **Copy**, **Editor** and **×** Close.
* **Sources, privacy and lock.** Default to **System Audio** by monitoring the active output sink and rebinding automatically if the default output changes mid-session without lighting the microphone indicator. Selecting **Mic** registers an active microphone lease so the top-panel green **Hardware Privacy Pill** lights (**Live Captions · Microphone**) and lingers for five seconds after stopping. Store ephemeral audio chunks only in `$XDG_RUNTIME_DIR/lumen-captions/` (`0700` directory, `0600` files), unlink each chunk immediately after transcription, and keep the rolling transcript bounded to 200 lines in memory—writing nothing to user storage unless the user chooses **Editor** (`0600` Markdown draft in `$XDG_STATE_HOME/lumenstep/drafts/`). Stop immediately and wipe all ephemeral audio buffers when the screen locks.

## Now Playing

Keep a single independent transport window reachable from either sound menu renderer. Display the current player and allow an explicit choice among controllable MPRIS sessions. Automatic routing resumes on dismissal or player loss. Address the unique player owner and bind the time rail to that owner and track. Discard a stale seek. Keep unavailable commands disabled and reserve space for status. Never fetch artwork from the network on behalf of a player.

Close the window on lock and suppress identifying feedback. Offer a persistent choice to disable playback keys while locked. Keep output changes in the shared device chooser. Switching players must never start, pause or reroute audio by itself.

## When something will not play

Media comes from places nobody here controls. Say what a person needs to know and leave out how it works.

* **Where the picture or title would be**, say what happened in a short title that names the channel, video, show or station, then one sentence on what to do. Never show the player's own message, a status code, a package name or a path. Send those to the session log, with addresses redacted.
* **Offer a way on.** Lead with **Try Again**, and beside it the next thing to watch or hear (**Next Channel**). Keep the list, search and everything already loaded usable.
* **Reconnect before asking.** When a live source drops, keep the last picture, say **Reconnecting…** over it and open it again with growing waits. Show the error only when that has failed repeatedly. A pause during a drop stays a pause.
* **A first run asks what the person wants**, not where their playlist is. Lead with one button that works without anything of their own, then their own files, then a link. Show the sidebar, search and transport once there is something to use them on.
* **A recording that ends by itself** keeps what it has, plays, and says why it stopped.

## Acceptance

* In Watch with no channels, press Return: channels arrive and the list has the keyboard. Open a channel that is gone, one that refuses, and one that hangs up mid-program, in light and dark. Each says so without a code or package name, **Next Channel** plays the next one, and the one that hung up comes back by itself.

* Start two players, pin the paused one and verify only that player receives the next key. Change tracks during a seek and remove the selected player during a command. Verify no redirected command. Lock with keys allowed and disabled and check privacy in both cases.
* Enter a fixture password in a secure form. Verify keyboard order, masking, validation and the AT-SPI password role. Inspect the tree and saved state for the fixture string after dismissal.

* Present four Radeon outputs, including one unavailable port, alongside a USB device. The first words distinguish all routes. Reorder them during selection and check the committed ID.
* Drag, reverse and release. Repeat while changing the default. Check for one write in the first case and none in the second. Try typing 64, muting, adjusting, unmuting and handling a failed write.
* Use the keyboard and AT-SPI in both appearances and at 2× with 480 logical units of height. Check that selection, focus, status and settings remain reachable with reduced motion.
* With a private sound server verify no new stream on open. Exercise **Test speakers** across stereo and surround channel maps, verifying zero bleed into inactive channels, live channel labels, and immediate stop on mute, output change, lock and dismissal. Test a known microphone signal, mute, lock, remove the source and close the panel in separate runs. Verify `0–150%` microphone input gain (including `100%` unity snap and exact entry above `100%`), confirm **Test microphone** never alters gain, and verify **Adjust for me** leaves gain untouched on silence, boosts quiet speech, backs off clipping speech, and reverts on Escape. Confirm no surviving stream and no transfer to another input or output.
* Toggle **Live Captions** from Media Controls and **Super+Shift+C**. Verify **System Audio** rebinds across default output changes without lighting the privacy pill, **Mic** lights **Live Captions · Microphone** with a five-second linger on stop, **Copy** and **Editor** preserve the bounded 200-line rolling transcript on explicit request only, and locking the screen stops capture and wipes `$XDG_RUNTIME_DIR/lumen-captions/` immediately.
