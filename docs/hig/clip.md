# Edit a recording

From Screenshots & Recording, **Edit Recording** opens one local MP4, paused, with the entire recording selected. Keep the frame, time range, output dimensions and duration visible together. Preserve the source. Closing the utility discards only the temporary selection.

* Drag across the frame to crop. Drag inside the crop to move it or adjust any edge or corner. Shade the excluded area. With the frame focused, arrows move by two source pixels. Shift+arrows adjust the right and bottom edges, Alt+arrows the left and top. Keep the crop inside the source and at least 16 × 16 pixels. Even pixel boundaries suit the recording’s 4:2:0 video.
* Put the trim grips **outside** the range so even a one-frame selection has two distinct targets. Drag a grip or scrub the ruler. With the timeline focused, Left and Right pause and step one frame. Home and End seek to the first and last frames. **Start** (I) includes the current frame. **End** (O) places the exclusive boundary immediately after it. Preview the last included frame when adjusting End.
* Space plays or pauses a muted preview of the selection. Keep the recording’s audio linked through trim and export. Escape or focus loss during a drag restores the previous values. Each completed drag is one Undo. Reset restores the full frame and range and can itself be undone.
* **Save Copy** writes a new MP4 beside the original. Show progress and keep Cancel reachable until the operation ends. Verify the result before it appears. Keep both files on a name collision, numbering successive copies. Leave the selection available after cancellation or failure. **Copy** places a local file reference on the clipboard for apps accepting files. Enable it only for a saved version of the current selection.
* If the recording changes, stop and ask the person to reopen it. Never substitute a new file that happens to have the same name.

## Acceptance

1. With a disposable 25 fps capture, set Start on frame 100 and End on frame 149. Check for two seconds and an exclusive end at six seconds. Move a grip, press Escape and release. The original range remains. Drag a crop in reverse, resize it, undo and redo. Repeat with the keyboard.
2. Save beside a pre-existing copy. Verify frames 100 through 149, the selected pixels, a synchronized audio cue and an untouched original and prior copy. Copy and paste into a file destination. Change the crop and verify Copy is disabled until the corresponding export exists.
3. Cancel an export and retry. Swap the input before completion. No partial file or replacement is published. Close while idle and confirm process exit. Repeat at compact width, in dark appearance and with reduced motion.

Run `python3 -B desktop/clip/test_clip.py -v` in the desktop test image. For the rendering case, expose only the verified VA-API encoder node to the container and set `LUMEN_CLIP_TEST_DEVICE` to its path. The test uses generated video and audio and requires hardware encoding.
