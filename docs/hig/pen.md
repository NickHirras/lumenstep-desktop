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
* The back of the pen temporarily erases. Respect the system mappings for
  selection and erasing. By default the first side button selects and the
  second erases. Latch the operation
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

## Show the tip over the paper

Show one preview where the mark will start. Center it on the tip as soon as
the pen enters range. Use the selected pigment and a contrasting edge that
stays visible over ink, pictures and light or dark paper. Use the nominal
width at the current zoom, including in a magnified writing area. Hover
pressure may be zero. Never use it to size the preview.

* Give fine pens a solid dot at least `LMSizeInkCursorMin` points across.
  At `LMSizeInkCursorRing` switch to an outline so the target remains visible.
  Show the fountain nib at its chosen angle or tilt, the pencil's spread and
  the highlighter's translucent footprint.
* Use a hollow ring for the eraser's reach. Keep it visible during erasing.
  For whole-stroke erasing the ring shows what the tip can touch.
* Use a crosshair for shape placement, an arrow for selection, an open
  hand for panning and an I-beam for text. Reflect temporary button modes
  before contact.

On contact let the ink replace its preview immediately. Restore the tip on
lift. Clear it on cancellation, loss of proximity or departure from the
canvas. Show the regular pointer over controls. Keep the mouse independent.
Never record the preview in a note, its undo history or an export.
Use [LumenKit's ink cursors](../../kit/README.md#ink-on-a-canvas).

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

Keep selection, local recognition and sending material to an assistant separate actions. Read only selected ink on the device, away from the input loop. A separate, explicit library indexing action may read unindexed ink in the background. Explain its scope, preserve corrections, skip changed revisions and let the person stop or undo the batch. Let the writer correct or clear the search words and retain the original strokes. Discard a late reading if the selection, revision or session changes. Never make a private reading searchable by agents. For an assistant request, show the selected material and model in the composer and wait for Send.

A handwriting conversion makes a second, editable object. Show the reading in a multiline editor before arranging words, tables or formulas. Keep line breaks meaningful. Support Return to add a line, Ctrl+Return to preview and Escape to cancel. Keep corrections to private search words separate from conversions into ordinary shared content.

## Review changes on paper

Keep a user's marks intact when importing a selection or reviewing a suggestion. Show each addition at its proposed position, at a readable scale, with one dashed boundary around the group. Reserve room for review actions before fitting the preview. Keep proposed items out of the saved document, accessibility selection, exports and agent reads until **Accept**. Name the destination and explain the consequence. A new draft must say that it creates a separate note.

For replacements, render the result in place. Name the source of the change and show the old and new labels in the chooser. Keep a finding and its subject visible together, connected by a temporary guide. Keep the guide out of the document. Offer a way to choose individual changes before acceptance. Rebuild that preview from the original each time. Exclude connectors that would lose an endpoint and explain the omission.

Offer **Dismiss** and **Accept** in the canvas and from the keyboard. Dismiss restores the previous view. Accept makes a single undoable edit and selects the additions. Recheck the target revision and access before committing. If either changes, discard the preview and explain how to obtain a fresh one. Undoing artwork must never grant access.

## Write with one hand free

Keep pen controls near the hand, with a mirrored layout available. Leave the
page and writing direction alone when changing hands. Holding the selection
button in hover for the ink hold interval may offer a radial menu. Tip-down
before the menu appears still selects. Cancel the pending menu on departure,
release or disconnection. Give every stop a spoken name, a keyboard path and
an ordinary visible control. Escape dismisses the menu without a mark.

A magnified writing area shows where its ink lands on the page. Tapping the
page repositions the area without a dot. Offer visible next-line and close
controls. Constrain a straightedge stroke from its starting point and preserve
its pressure. Leave other marks alone. Two- and three-finger taps may undo
and redo only after every finger lifts. Movement, a resting hand, pen proximity
or interrupted contact cancels the shortcut. Keep Undo and Redo visible.

## Read alongside writing

Prefer one read-only source and one writable surface. Temporarily fold
navigation to give them room. In portrait, move the source into a collapsible
drawer above the paper. Keep its page, selection and scroll position. Provide
a named placement action equivalent to dragging an excerpt. Preserve the
source identity, show its title and make the route back clear. Keep annotations
editable separately. Hiding them must also hide their accessibility targets.
Never infer a physical length from a photograph without a known scale.

## Revisit and present artwork

Keep source status close to the work it describes. Check approved files off the input thread on return or on request. A change is a reason to review the affected objects. Do not replace them, advance the comparison point or send the source to an assistant automatically. Distinguish a missing file from an unchanged one. If the source changes again during review, acknowledge only the version shown.

Give the pen a reachable layer switcher and name the active layer when space permits. Hide removes a layer from picking, reading and presentation. Lock leaves it visible and protects it against direct and suggested changes. Draw a live stroke at the same depth and opacity it will have on pen lift. A grouped selection moves as one unit. Undo each grouping, precise transform or layer edit in one step.

Presentation has its own read-only view. Keep an exit control in reach and return focus to the editing view without moving the page. Preview history in the same visual language as the canvas. Recovery creates an independent private copy. Distinguish a finished export from an editable copy that includes hidden content, and disclose what travels with the latter before saving.

## Try the pen where it is set

Put a test area on the page that sets how a pen feels, between the settings
it shows and the ones for the barrel buttons. A person changes a setting and
writes again without leaving the page. Nothing written there is kept.

* Make the paper `LMSizeInkTrial` points high and as wide as the page's
  cards: room for a signature. Draw with the same ink, tip preview and
  pressure response as a canvas, at a nominal width of `LMSizeInkTrialNib`.
  A mouse writes at full pressure.
* Let each part of a line last `LMTimeInkTrial` and then thin away over
  `LMTimeInkTrialFade`, so that a line leaves in the direction and at the
  speed it was drawn. There is no Clear button and no Undo. With Reduce
  Motion a whole stroke stays until its last part is due and then goes at
  once.
* Rest when the paper is empty: ask for frames only while ink is thinning
  and use one timer for the next part that is due.
* Under the paper, name each barrel button and what it is set to, and light
  its row while the button is held. Never show this with color alone: say
  “pressed” to assistive technology. A button changes the tool on the paper
  as it does in a canvas. The eraser end and a button set to erase show the
  ring and take away whole strokes. One set to select shows the arrow and
  draws a dashed outline that goes when the tip lifts.
* A compositor reports what a button does, not which one was pressed. Two
  buttons set to the same click light together. Say so in neither row.
* Say what the area is for in its empty paper, in the text style for a
  placeholder, and give the view one spoken name and a value with the
  buttons' settings and how long ink stays.

## Acceptance

Open **Input Devices → Stylus** and run `bash desktop/pen-trial-test`, light
and with `LUMEN_TEST_APPEARANCE=dark`. Write lightly and heavily under each
**Tip feel**, and expect the heavy line to be wider and the widths to differ
between Soft and Firm. Draw a slow line and expect it to shorten from its
start after `LMTimeInkTrial` and the empty paper's words to come back.
Expect no commits from the window once the paper is empty. Hold each barrel
button under every setting and read its row, the tip and the spoken value.
Turn the pen over and erase a line. Repeat the fade with Reduce Motion.
Check the page at 200% text and in the smallest window. Check how the
settings feel under a hand on a real digitizer.


Run `bash notes/studio-test` with a changed local source. Jump to its ink, change the layer opacity, enter and exit presentation, then recover the earlier version. Check both saved notes. The original keeps its layer edit and the copy has independent object identities, no source grants and the old appearance. Repeat in dark appearance.

Run `bash notes/intelligence-test` in light and dark appearance. Select a handwritten list, check the unsent question and cancel it. Correct the second line, preview a checklist and undo the conversion. Verify that the ink survives. Confirm that a private selection cannot be read through agent tools. In a shared diagram, include only one of two changes, check the preview against the saved revision and undo. Reject a stale edit. Dismiss a finding and check its target is unchanged.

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

Move a mouse over a resize edge, then hover the pen over paper. Check for
one centered tip and no leftover arrow. Change width, zoom and tilt, flip
the pen to erase, then cross a floating toolbar and return. Touch down,
lift, move out of range and use the mouse again. Check each transition on
light and dark paper. Hover alone must leave no mark or Undo step.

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

Run `bash notes/notebook-test` with sample data. Compare the original PDF with
its annotated view. Crop a figure, place it in a note, rotate into portrait,
fold the drawer and return to landscape. Check the previous navigation widths.
Write in the magnified strip, advance a line, and compare the saved mark at
normal size. Try the pen menu with either hand, enlarged text and keyboard
alone. Repeat with dark appearance and check contrast on white source pages.
