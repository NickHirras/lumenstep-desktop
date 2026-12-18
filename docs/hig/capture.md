# Screen capture

Part of the [LumenStep HIG](README.md). The camera in the panel and **Print Screen** share one operation on the seat. Opening it never opens a microphone or webcam. Use a single-purpose utility with one layout for screenshot and recording. Keep the target, delay, folder, Cancel and primary action at the same positions as the mode changes.

## Choose what to capture

* Put **Screenshot** and **Record** first. Keep **Selection**, **Window** and **Full Screen** in the same order in both modes. S and R switch modes. 1, 2 and 3 choose the target. Return starts from a selector. With a button focused, Space activates it. Escape closes the current menu or picker before closing the utility.
* Use [LumenKit segments](../../kit/LumenSegments.h) for joined choices. Provide one Tab stop per group. Arrow keys transfer selection and focus immediately. Keep each option exposed with its own name, action and selected state. Compress the glyph on press. Move one outline and fill behind fixed labels with the [shared edge springs](README.md#one-action-one-moving-detail). Resize, first display and reduced motion settle immediately.
* Show the selected display and its logical dimensions. A still can span displays. The recorder uses one output. For windows explain that the **visible rectangle** is captured, including overlapping content. The primary action names the selection step when a target is still missing. Offer an explicit picker to inspect a region or window before starting.
* Dim the outside of the target, leave the inside clear and show its dimensions while dragging. Release to accept. A click must begin and end on the same window. Arrows cycle windows or move a centered area in eight-unit steps. Shift with an arrow adjusts the far edge. Add Ctrl for one unit. Enter accepts. Escape or a secondary click returns to the utility without starting capture.
* Show what is included and where the file goes. Keep pointer and touch visibility and automatic copying in both modes. Offer shutter sound for screenshots. Show device audio, microphone and webcam separately with their source names, availability and checked states for video. Recheck the actual input identities after a delay. Never start with a substitute device or expand a missing target to the desktop.

## Sample a color

Use **Sample** in the shared Colors panel. Show a high-contrast outline around one logical pixel on the undimmed desktop. A click selects it. Arrows move by one unit and Return accepts. Escape, a secondary click, locking or closing the owner cancels. Keep the target clear of the pointer and instructions. Return only the RGB value to the requesting panel, preserving opacity, capture preferences, files and the clipboard.

Pair a visible swatch with an editable `#RRGGBB` value for a custom accent. Accept pasted values with or without `#`. Keep the swatch, field and picker in sync. **Apply color** commits one reversible change.

## During and after capture

Remove the utility and picker before capture. Suppress notification previews. Count down against elapsed time and keep Cancel at the camera. During recording show a stop square, elapsed time and the enabled inputs. Do not blink or announce every tick. Press Print Screen or activate the indicator once to cancel the countdown or stop recording. Stop input before finalizing the file. Keep the seat busy through finalization.

Show a brief check on success. On failure mark the indicator and give the reason and remedy in the utility. Reserve the result row for **Edit Screenshot** or **Edit Recording**, **Copy** and **Reveal** on the last successful file. Leave recovery fragments on disk and out of this row. Never open an editor on completion.

**Edit Screenshot** opens Preview in Markup. Expose crop, highlights, drawing and text. Ctrl+C copies the rendered edits without clearing the draft. Ctrl+S suggests a new PNG. [Edit Recording](clip.md) previews a silent selection and preserves its audio on export. Copy only a verified, finalized file. Publish PNG bytes for screenshots and a local file reference for recordings. A clipboard failure must keep the saved result available.

[Command-line capture](../capture-cli.md) shares the same target checks, visible panel controls and lock behavior. A script must explicitly request clipboard publication. Capture commands leave interactive preferences alone and never acquire camera or audio input. Sandboxed clients use the desktop portals.

## Acceptance

1. Open from the camera, switch modes with Right, Left and Right within 220 ms, then switch targets with 1, 2 and 3. Verify stable geometry, visible focus and one accessible selected option in each group. Repeat at reduced motion and with dark appearance.
2. Press Print Screen and Return for a screenshot. Try a reversed drag, keyboard resize, Escape, a window that closes and a disconnected display. Expect the intended pixels or no file. No picker or notification preview appears in the result.
3. Use a synthetic microphone and webcam. Change the default during a countdown. Verify that recording cannot start with the replacement. Cancel a second countdown and stop a third run from the other display. A second press during saving must not start new work.
4. Make the save directory unwritable. Reopen from the marked camera and choose another folder. The last successful result survives the failure. Verify that a successful retry clears the error without opening a review window.
5. Edit and copy a crop, then close with edits pending. Check the copied dimensions and original bytes. Paste a completed recording with spaces and Unicode in its path into Files. A failed or interrupted recording must leave the clipboard intact.
6. Sample a known swatch from another window with each shell renderer. Verify the exact RGB value. Cancel a second pick, then apply and undo the first color. No file or clipboard entry appears. Repeat with a keyboard and check that a locked session cannot return a sample.
