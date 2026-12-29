# Writing and drawing with a pen

Part of the [LumenStep HIG](README.md). Use this pattern for a canvas that
accepts ink. Keep the usual [touch gestures](README.md#touchscreen-on-screen-keyboard-and-auto-rotation)
in lists, toolbars and text fields.

## The tip writes, fingers move the paper

* Show the selected tool and keep it selected across strokes. Begin at the
  first contact, even for a dot. Hover alone leaves nothing behind. Follow
  pressure where available and keep a useful width on a pen without that axis.
  Smooth noise without straightening deliberate corners or replacing someone's
  writing on lift. Shape cleanup is an explicit choice.
* One finger pans. Two moving fingers pan and pinch around their midpoint,
  following [canvas zoom](README.md#zoom-without-losing-the-point). Offer
  **Draw with Finger** as an explicit choice. If a second finger lands during
  that stroke, abandon the preview before navigating. Keep the mouse, zoom
  commands and keyboard paths available.
* While the pen is near the canvas, ignore new palm and finger contacts there
  and retire unfinished finger gestures. A hand already resting on the glass
  must stay inert when the pen leaves. Resume touch navigation on fresh contact.
  On devices without proximity events, leave finger drawing off by default.
* The back of the pen temporarily erases. Where available, hold the first
  side button for selection and the second for erasing. Latch the operation
  at tip-down so a button released in mid-stroke cannot change the mark.
  Offer both tools visibly, including on hardware without buttons.
* Keep the stroke with the surface where it started, even when the tip crosses
  a control. On a normal lift, commit the edit as one Undo step. On cancellation,
  disconnection or a disappearing canvas, clear the in-progress mark and any
  held button state. Tapping a regular control with the pen activates it once.
* Keep input independent of saving, image loading, recognition and agent work.
  Drawing and selection alone never send anything to a service. Use
  [Actions](actions.md#selection-services) for deliberate requests. Keep the
  selection and the original ink intact on cancellation or a stale result.

## Correct ink without losing it

Use the canvas renderer for tip and width samples. Keep the chosen pigment,
width and tip visible, with spoken names for every choice. On narrow paper,
wrap swatches before reducing touch targets. Escape closes the chooser and
returns focus to the tool. Stabilization applies to new marks. Preserve each
stroke’s raw samples, pressure, tilt and rendering choice across zoom and export.

A deliberate hold can preview a recognized shape after `LMTimeInkHold`
within the screen-space drag threshold. Commit on lift. Moving beyond the
threshold resumes the untouched stroke. Provide a visible switch, an explicit
command for existing strokes and a way to restore the ink after reopening.
Leave uncertain marks and highlights alone. Keep scratch erasing and circle
selection off until enabled. An unmatched gesture stays ink.

## Move objects on an open canvas

Reserve space for floating controls when fitting content. Offer Fit, Actual
Size and Zoom to Selection. Restore the view when returning to a note.
Show one boundary for a multi-selection and handles at the ends of a
connector. A moved shape takes attached ends with it. Allow dragging an
end onto a new target or into free space. Keep alignment guides temporary,
with a screen-space tolerance at every scale, a switch and a modifier to
bypass them. Give alignment and spacing commands keyboard access.
Keep previews out of storage and publish one undoable change per gesture.

## Read selected handwriting

Keep selection, local recognition and sending material to an assistant separate actions. Read only selected ink on the device, away from the input loop. Let the writer correct or clear the search words and retain the original strokes. Discard a late reading if the selection, revision or session changes. Never make a private reading searchable by agents. For an assistant request, show the selected material and model in the composer and wait for Send.

## Review additions on paper

Keep a user's marks intact when importing a selection or reviewing a suggestion. Show each addition at its proposed position, at a readable scale, with one dashed boundary around the group. Reserve room for review actions before fitting the preview. Keep proposed items out of the saved document, accessibility selection, exports and agent reads until **Accept**. Name the destination and explain the consequence. A new draft must say that it creates a separate note.

Offer **Dismiss** and **Accept** in the canvas and from the keyboard. Dismiss restores the previous view. Accept makes a single undoable edit and selects the additions. Recheck the target revision and access before committing. If either changes, discard the preview and explain how to obtain a fresh one. Undoing artwork must never grant access.

## Acceptance

Select a handwritten word on top of a picture. Correct the suggested reading, find it locally and verify an agent search cannot match it. Delete one of its strokes and undo. Repeat while changing selections during recognition. Open a diagram request from the selection and cancel before sending. Review a sample generated diagram in portrait and landscape, move a node and check its labels and attached connectors in the export.

Write a small dot, a loop, a sharp corner and a long diagonal across the edge
of the canvas. Repeat with light and heavy pressure, the eraser, a button held
and a mouse. Check that a toolbar under the moving tip never activates. Tap
that control directly and expect one action. Verify Undo once per edit.
Rest a hand before and during writing, then lift the pen and the hand. Expect
no stray marks or unexpected panning. Pan and pinch on fresh contact, then
rotate and repeat. Disconnect the pen during contact and try a new stroke.

Run `./lumen wayland-test` for [tablet and touch delivery](../../wayland/README.md#pens-and-touch-canvases)
against a stand-in compositor and `./lumen touch-test` for ordinary controls,
dragging, menus and the keyboard. With Notes and the desktop built, run
`bash notes/pen-test` to check ink width on screen, saved pressure, resting
touch, tool changes and Undo in headless labwc. Check palm behavior, display
alignment and visible ink latency separately on a real digitizer.

Hold at the end of a line, then move again and check the entire stroke.
Repeat, lift, move the correction, reopen and restore the original samples.
Circle two marks and move them together. Scratch across both and undo once.
Try the same gestures with the aids off. Resize a group, reattach a connector
and check the exported positions. In portrait, open the chooser with large
text and reach every control. Confirm that ink and controls respond during
a long stroke. Measure input-to-buffer time separately from visible latency.

Review a proposed diagram over a page of real marks. Rotate into portrait,
dismiss it, and verify the original data and view. Repeat, accept and undo
once. Revoke access and redo the artwork. The note must stay private.
