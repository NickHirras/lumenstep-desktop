# Notes

Open **All Apps → Office → Notes**, run `lumen-notes` in an installed session or try `./lumen notes` in a disposable desktop. Notes starts with a blank sheet and needs no account. The window and canvas are Objective-C GNUstep AppKit. The pen path runs from the Wayland tablet protocol through [LumenKit](../kit/README.md) to the canvas.

## From paper to a collection

* Write with the pen. The color dot opens **Pen**, **Fountain Pen**, **Fineliner**, **Pencil**, **Highlighter**, four widths and the ink colors. Automatic ink follows light and dark appearance. Fixed pigments keep their color. Pressure changes pen width. Tilt shades a pencil and turns the fountain nib. Pick **Raw**, **Balanced** or **Steady** under **Smoothing**. Each stroke keeps its own setting.
* Pan with a finger and pinch with two. For a finger stroke, choose **Tools → Draw with Finger**. The eraser end and pen side buttons temporarily erase or select on supported hardware. A mouse also works. **Ctrl+0** fits the page and **Ctrl+1** returns to actual size. **Ctrl+2** zooms to your selection. Each note remembers its view while Notes is open.
* Add text and checklist items anywhere, paste a PNG screenshot or plain text, and draw shapes on the same paper. Pick **Select** to draw around several items, Shift-click to add or remove one, or drag a corner to resize. Double-click a label to edit it.
* Name the page at the top. Add it to as many collections as you like. Use the folder control to change membership. **Ctrl+F** searches titles and typed content. **Note → Move to Trash** keeps the note locally. **Restore from Trash** brings back the last discarded note with agent access off.
* In landscape, use the list button by the title or **Ctrl+B** for the sidebar. Drag either divider to change width or pull it past the minimum to fold. Tap the small grip at the edge or drag it inward to reopen. **View → Reset Sidebar** restores defaults. **Ctrl+.** toggles Focus.
* In portrait, the paper gets the full width. Tap **Notes** to change pages and **Collections** to go up another level. Tap the sliders beside Focus for collection, paper and agent settings. Turning back restores the landscape widths and visibility you chose. Temporary folds never rewrite those choices.

## From handwriting to a diagram

Draw a line, arrow, rectangle, ellipse or diamond. Hold the tip still for half a second to preview the shape. Lift to keep it or keep drawing to resume the original stroke. For an existing sketch, select the strokes and choose **Refine Selection**. Use **Restore Original Ink** on the corrected object even after moving it or reopening Notes. The native note retains the original samples. Exports contain only the visible version of a corrected object.

Underline a handwritten heading and hold to straighten the line. **View → Next Underlined Heading** and **Previous Underlined Heading** jump between these sections in page order. The lettering and rule are selected together, so you can move them as a unit. This works offline without interpreting the words.

Open the color dot and choose **Drawing aids**. Draw and Hold and Snap to Objects start on. The other gestures start off. These choices persist across launches.

* **Circle to Select** selects the items inside a loop. Drag inside to move them, drag the corner to resize, or start writing outside. A circle around empty paper stays ink.
* **Scratch to Erase** removes crossed ink with repeated side-to-side passes. It leaves labels, pictures and shapes intact. One Undo restores the entire edit.
* **Snap to Objects** shows guides as edges, centers and gaps line up. Hold Alt to move freely. Use **Arrange** to align objects, space three or more evenly, change stacking order or duplicate the selection. Alt+arrows nudge, Ctrl+Alt+arrows resize, and Shift increases the step.

Choose **Shapes** for straight lines, arrows and elbow connectors. Draw from one shape to another to attach the ends. Move a shape to reroute its connectors. Select a connector and drag a round endpoint onto another shape or release it on blank paper to detach it.

Choose **Phone**, **Browser**, **Button**, **Text Field**, **Card** or **Flowchart** from the same menu. Every part is editable. Insert another while the first is selected to put them side by side, or one above the other on tall paper. The new selection moves together. Clear the selection to work on one part.

## Keep part of a canvas alive

Select part of a sketch and press **Ctrl+K**. Name the new linked note, put it in another collection, then choose **Note → Show Original**. Both views reference the same selected objects. Moving, deleting or editing them changes both. Adding an object in the linked note adds it to the original. Trashing the linked note leaves the original intact. Copy and paste for independent objects.

Sharing is per note. A new linked note starts private, **but edits to linked objects remain visible in every shared view that contains them**. Check **Agent Access** in the library before linking sensitive work.

## Optional Assistant and automation

* Select text in another app and choose **Super+/ → Add to Notes…**. Review and accept the private draft. This action needs no model or clipboard change.
* In Notes, select just the material you want and choose **Ask Assistant About Selection…**. Text and checklists go to the composer as text. Mixed selections go as a rendered PNG. You can request transcription or a summary there. **Design in ProjectCenter with Assistant…** prepares a wireframe and asks for a plan before implementation. Review the attachment, model and destination before sending. Model and image support depend on your configured local or cloud provider. Nothing runs while you draw. There is no continuous handwriting recognition or handwriting index.
* **Allow Agent Access** lets the desktop agent tools read the note's title, collections, text, checklist state and object geometry. They receive neither image bytes nor raw pen samples. To include live shared-note matches in Actions, separately turn on **Shared notes in Notes** under **Actions & Recall**. Revoking access removes the note from subsequent queries. An earlier disclosure cannot be recalled.
* [Desktop MCP](../docs/hig/assistant.md) provides `notes_list`, `notes_search`, `notes_read`, `notes_open`, `notes_create_draft` and `notes_propose_edits`. Proposals require the current revision and contain up to 64 additions. A single dashed boundary shows the preview. **Dismiss** leaves the note alone. **Accept** applies the whole group in one undoable step. Editing the target invalidates the preview.
* Use [`lumen notes` or the console's `/notes` browser](../docs/console.md#notes) for your own library. The local JSON interface accepts one dictionary on standard input. For example, `printf '%s\n' '{"action":"list","agent":true}' | lumen-notes --json` lists the shared subset. Use `read` with an `id`, then `propose` with the same `id`, its `revision` and an `objects` array. Each object has a `type` (`text`, `check`, `rect`, `ellipse`, `arrow`) and numeric `x`, `y`, `w`, `h` in points, increasing right and down. Place a separate text object over a shape for its label. Only checks take `checked`. A successful proposal response means the review opened.
* Agent access limits the desktop's agent tools. The user's own programs with filesystem access can read the local library. The same-user API and private session socket do not sandbox arbitrary programs running as that user.

## Storage and verification

The app saves in `$XDG_DATA_HOME/lumenstep/notes/library.sqlite3` (by default `~/.local/share/lumenstep/notes/library.sqlite3`). An asynchronous writer commits changed objects and the revision manifest in one SQLite transaction. The current library resides in memory. Back up the database with Notes closed. **Note → Export** writes PNG, PDF, SVG, Markdown or JSON. Markdown is a text representation. JSON preserves editable objects, including brush settings, routed connectors and their included endpoints. Notes does not yet import those exports as a library.

Run `./lumen notes-test` for storage, input, export, automation and review in isolated sessions. Set `LUMEN_NOTES_PROFILE=1` for the 10,000-stroke drawing probe. With this build, run `bash notes/panes-test` for landscape, drag, fold, portrait and return, and `bash notes/pen-test` for a virtual tablet and touchscreen under labwc. The latter writes `build/notes-pen/latency.json` with motion-to-commit samples and frame gaps. This is a software regression check. It excludes digitizer, compositor presentation and screen latency. See [the pen acceptance cases](../docs/hig/pen.md) for checks that need physical hardware.
