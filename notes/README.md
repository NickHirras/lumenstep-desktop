# Notes

Open **All Apps → Office → Notes**, run `lumen-notes` in an installed session or try `./lumen notes` in a disposable desktop. Notes starts with a blank sheet and needs no account. The window and canvas are Objective-C GNUstep AppKit. The pen path runs from the Wayland tablet protocol through [LumenKit](../kit/README.md) to the canvas.

## From paper to a collection

* Write with the pen. The color dot opens **Pen**, **Fountain Pen**, **Fineliner**, **Brush**, **Pencil**, **Highlighter**, four widths and the ink colors. Automatic ink follows light and dark appearance. Fixed pigments keep their color. Pressure changes pen width. Tilt shades a pencil and turns the fountain nib. Pick **Raw**, **Balanced** or **Steady** under **Smoothing**. Each stroke keeps its own setting.
* Hover to aim. A fine pen shows a dot in your ink color. Broad tips show their width, the fountain nib turns with tilt and the highlighter previews its tint. Touch down to replace the preview with ink. The eraser ring stays visible while you erase whole strokes. Hovering over the toolbar brings back the arrow.
* Pan with a finger and pinch with two. For a finger stroke, choose **Tools → Draw with Finger**. The eraser end and pen side buttons temporarily erase or select on supported hardware. A mouse also works. On a touchpad, pinch the canvas or hold **Ctrl** while scrolling to zoom around the pointer. **Ctrl+9** fits the page and **Ctrl+0** returns to actual size (**Ctrl+1** also works). **Ctrl+2** zooms to your selection. Each note remembers its view while Notes is open.
* Add text and checklist items anywhere, paste a PNG screenshot or plain text, and draw shapes on the same paper. Pick **Select** to draw around several items, Shift-click to add or remove one, or drag a corner to resize. Double-click a label to edit it.
* Name the page at the top. Add it to as many collections as you like. Use the folder control to change membership. **Ctrl+F** searches titles and typed content. **Note → Move to Trash** keeps the note locally. **Restore from Trash** brings back the last discarded note with agent access off.
* In landscape, use the list button by the title or **Ctrl+B** for the sidebar. Drag either divider to change width or pull it past the minimum to fold. Tap the small grip at the edge or drag it inward to reopen. **View → Reset Sidebar** restores defaults. **Ctrl+.** toggles Focus.
* In portrait, the paper gets the full width. Tap **Notes** to change pages and **Collections** to go up another level. Tap the sliders beside Focus for collection, paper and agent settings. Turning back restores the landscape widths and visibility you chose. Temporary folds never rewrite those choices.

## Set up a writing surface

**Note → New Notebook** starts a ruled page. Use the paper menu to switch between an infinite canvas and a stack of US Letter sheets. Choose plain, dots, lines, grid, Cornell, engineering, music or storyboard paper. Existing marks keep their coordinates. The next blank sheet joins the book when you write on it. **Add Page** keeps a blank sheet even without marks. Bookmark a page in the paper menu and use **Next Bookmark** to cycle. **Ctrl+3** fits the current page. Notebook PDF export keeps each page and its guides.

* Hold the selection button while hovering for half a second, or press **Ctrl+6**, to open the pen menu. Touch down sooner to select. Use the arrow keys and Return, or Escape to close. Save up to four favorites with their tip, pigment, width and fountain nib. The two most recent appear in the wheel.
* Under **Drawing aids**, choose **Left-Handed Layout**, **Fountain Nib** or **Straightedge**. The straightedge constrains the next strokes through their starting points until turned off. It and writing zoom are mutually exclusive.
* **Ctrl+5** opens **Writing Zoom**. Tap the page to position the box, then write large in the strip. The ink belongs to the page. Writing near the right edge advances along the line. Use the down arrow for another line.
* With the pen away, tap with two fingers to undo or three to redo. Moving two fingers still pans and zooms. The palette and menu commands work without gestures.

## Read beside a note

**Note → Import Document…** (**Ctrl+O**) makes a private Inbox copy. For a file already sent from Files, use **Annotate Captured File** (**Ctrl+7**). Source pages sit below the editable marks. Try a highlight, then **Ctrl+4** to compare with the original. Show annotations again to resume. The source file stays untouched. **Capture Details…** shows provenance.

* Import PDF pages as pictures, or PNG and JPEG photos. Draw a line within a photo or captured screenshot, select it and choose **Label Length in Pixels**. This adds an editable label at the original image resolution. It records the measurement once, so measure again after moving an endpoint.
* PPTX and ODP imports keep slide text in order. Use a PDF for slide graphics and layout. Saved HTML becomes readable text. **Clip Article from Clipboard…** pairs copied text with a web address without visiting it. Code and plain text wrap onto pages. For source files, Notes records the local Git HEAD when available. That identifies the checkout, which may contain uncommitted changes.
* Imports accept up to 32 MiB and 64 pages. Decoded pictures, markup and expanded slide archives have additional limits. Escape cancels an in-progress load.
* In the note you want to write in, press **Ctrl+J** and find a source by title or collection. Select and drag a mark, or use **Crop** on a picture and **Add Excerpt**. A live card points back to the original. The reading pane can be folded, resized and closed. It becomes a top drawer in portrait. The library folds temporarily while reading side by side.

## Capture without leaving your work

* **Super+Shift+N** opens a private Quick Note with the pen ready. **Super+Shift+S** lets you pick a screen area and write over it. Escape cancels the picker. **Super+Shift+V** saves clipboard text or a PNG. The clipboard stays intact.
* With text selected, **Super+/ → Save Selection to Notes** saves the excerpt with its source. Choose **Add to Notes…** instead to review the draft first. Drop text or up to 16 files on the canvas to create Inbox notes. Dropping files links to them without copying their contents.
* Choose **Send to Notes** in Files or Mail. In Recorder, **Add to Notes** works during a meeting or afterwards. **Add Link and Transcript** includes a copy of the timestamped words. Audio stays in Recorder.
* Tap **Inbox** under Collections to find captures. Open the folder menu beside the collection field or choose **Note → Capture Details…** (**Ctrl+I**) for the source and time. Open the linked file, message or recording from there. Moved or deleted originals can make a link unavailable. Remove the Inbox membership when filing a capture. This leaves the note and its other collections intact.

In a Recorder capture, choose **Note → Recording → Play or Resume**. New strokes link to playback time while Recorder confirms playback. Select them and choose **Play from Selection** to hear that moment again. You can pause, skip ten seconds either way, or link an existing selection to the current moment. Times are private to the capture. Recorder owns the sound and microphone. Notes works with saved recordings.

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

## Build a project dashboard

1. Give your working notes names. In a planning note, type `[[North ridge]]` to link to that title. Notes binds a unique match, keeps your spelling and follows the same page through a rename. Unmatched and ambiguous titles appear under **Unresolved links**. **Note → Place Link…** (**Ctrl+L**) lets you pick a specific page or create a new one.
2. Open the sketch. With **Select**, lasso the objects you want to see together. Choose **Place Live Excerpt…** in the selection menu or press **Ctrl+E**. Type part of the planning note’s name, check **Place in** and choose **Place**. You can also create a page here. Repeat for a checklist or diagram.
3. A card shows the original objects at their latest positions and sizes. Moving, resizing or deleting the card affects only the card. Use **Select** to tap the card and edit the originals. A finger tap also follows a link when finger drawing is off. **Ctrl+[** or the return arrow takes you back. An excerpt follows the selected object IDs, so later additions outside the selection stay out. Cards cannot contain other cards.
4. Open **Connections** beside the title or press **Ctrl+G**. Follow a backlink to the objects that mention this note. Use the arrow keys and Return to open a connection, or Escape to go back. Notes suggests up to six other pages from local tags and words, including handwriting you confirmed. The reason appears on each suggestion.

A card keeps a local reference. It grants no access to its source. Agent reads omit the target and selected IDs. External clipboard images and exports use generic placeholders. Text you wrote, including literal `[[links]]` and tags, remains part of the note. A page in Trash stops supplying previews. Restoring it reconnects the card.

## Keep a project notebook current

Open **Notebook Tools** beside the note title or use **Note → Project**. For instance, select the validation branch of a deposit diagram and choose **Link File or Folder…**. Pick its implementation. Repeat with its tests. With no selection, a link covers the whole note. These links stay local.

Notes checks the sources in the background when you open the note or return to Notes. Tap **Sources changed** or **Source missing** for a report. **Show Affected Items** selects the surviving editable objects in context. **Show Tasks** selects open checkboxes on visible layers. Use those for unanswered decisions. The report also lists linked notes and unresolved references. **Check Sources** requests a fresh check. **Mark Changes Reviewed…** moves the baseline to the versions you saw. Missing or inaccessible sources stay flagged. **Unlink Source…** leaves the file alone.

**Review Project with Assistant…** prepares a question and a picture of your selection, or the visible note when nothing is selected. Inspect the draft, attach the project folder in Assistant, then choose whether to send it. Local links grant no file access. An agent with access to the shared note can suggest changes for review. Keep a named version before a large revision.

A check compares filesystem metadata, including identity and modification times. It can flag a change that has no effect on the diagram, or miss an edit that preserves the metadata. It does not interpret code. A note can track 16 sources. Folder scans skip hidden entries, symlinks and nested mounts and stop at 16,384 entries or 24 levels. Link the most relevant files or a smaller folder if a source is unavailable.

## Work with layers and reusable artwork

* **Tools → New Layer…** creates a transparent layer. **Layers…** (**Ctrl+Shift+L**) chooses, names, shows, locks, reorders or changes the opacity of a layer. Select objects first to move them to another layer. Use **Notebook Tools → Draw on Layer** to switch quickly. Layers follow linked artwork. Each view has its own drawing layer.
* Hidden artwork stays in the notebook. It is excluded from presentation, agent reads and ordinary exports. Locking a visible layer protects edits and keeps its contents visible. Anyone with a complete editable notebook can reveal its hidden layers.
* Select artwork on the same layer and choose **Arrange → Group**. Combine groups with other items to nest them. **Ungroup** releases one level. **Position and Size…** uses points from the canvas origin. Text and checkboxes keep their measured size. Alignment and distribution treat a group as one unit.
* **Tools → Symbols and Templates** saves selected artwork as a symbol or a notebook page as a template. Open the saved note in **Symbols** or **Templates** to refine it. Insertions and new notebooks are independent copies. Save uses visible, editable artwork and leaves linked cards and locked originals behind. Marks crossing a page boundary belong to the page containing their center.

## Present, recover and exchange work

**View → Present** (**Ctrl+P**) gives the window to the drawing. A notebook opens on its current page. A freeform board starts with an overview, followed by outer groups or separated bands of work. Use the buttons, arrow keys or Space. Escape returns to editing with the previous view and selection intact.

**Note → Versions → Name Version…** keeps a local checkpoint. Notes also keeps the previous state on the first changed save after a 15-minute interval. **Version History…** (**Ctrl+H**) previews the latest 20 named and automatic versions combined. **Recover Copy** creates a separate private Inbox note with all pages, layers and groups. The original stays intact. Access grants, project bindings and recording links stay behind. **Clear History…** requires confirmation and permanently removes that note’s saved versions.

**Note → Export → Editable Notebook…** writes a versioned `.lumenbook` file for one note or one of its collections. It carries editable objects, embedded pictures, page backgrounds, layers, groups and links within the export. References outside the bundle become placeholders. Hidden layers and words on the page travel with it. Private search readings, recording links, source paths in metadata, grants and version history stay local. **Import Notebook…** validates the file and previews the note list. Accept to add private copies to Inbox and the exported collection. Undo removes the batch together. Choose **Note → Sample Notebooks** (or **Notebook Tools → Sample Notebooks**) to preview and import the bundled showcase collections (**Cedar Street Kitchen Remodel** and **TrailMap App Studio**), which demonstrate handwriting brushes, layers, live excerpts, embedded artwork, tables, wireframes, flowcharts and storyboards. Files are limited to 64 MiB, 128 notes, 20,000 objects and 240,000 ink samples in total, with separate image and page limits.

For a finished document use PDF or SVG. Shapes and strokes remain vector artwork. SVG lays out the notebook sheets vertically and preserves labels as glyphs. Use the editable notebook for further editing in Notes.

## Find work across collections

Enter a path such as `Travel/Walks` in **Add to collection**. Opening Travel includes Walks. Type `#outdoors` in a title or text object to add a tag. **Open Tasks** shows pages with unchecked items.

**Ctrl+F** searches within the current scope. Combine words, quoted phrases, tags, `in:"Field notes"`, `is:open`, `is:done`, `has:ink` and `has:image`. For example, from All Notes try `#outdoors is:open`. Choose **Search options → Save Search**. The new smart collection remembers the scope and updates as notes change. **Remove Saved Search** leaves all the notes intact. Saved searches live in local preferences.

## Turn handwriting into editable objects

Lasso ink and open **Tools → Convert Ink** or the selection menu. The pen wheel opens **Convert Ink** as editable text. Review the reading first. Press Return for another line, then **Preview** or **Ctrl+Return** to see the result on paper.

| Conversion | What to try |
| --- | --- |
| Editable Text (Ctrl+8) | Correct words and line breaks. |
| Checklist (Ctrl+9) | Write one task per line. Start a finished task with `[x]`. |
| Table | Put column headings on the first line. Leave wide gaps between columns, or separate cells with commas, tabs or vertical bars. The result is a grid of editable shapes. |
| Diagram | Sketch each outline in a single stroke. Leave the field empty to fit the shapes, give them one label per line in drawing order, or type `Received -> Verified -> Posted`. |
| Math | Check the transcription, then use forms like `x^2`, `a_1`, `pi` or `sqrt(x)`. The result uses editable Unicode symbols. It does no algebra. |

**Accept** adds a copy beside the original ink. **Undo** removes the copy. Dismiss a preview to return to the original view. Conversions work offline. For handwriting that is difficult to read, you can supply the words yourself. Converting a selection leaves its private search words alone. Accepted text becomes ordinary note content, visible to agents if you share that note.

**Tools → Index Library Handwriting…** reads previously unindexed strokes locally, one note at a time. Use **Ctrl+F** to find the words. Notes skips Trash, existing readings, unreadable ink and revisions changed during the scan. Stop or lock the session to discard the unfinished batch. Undo reverses the batch in one step. A batch reading groups the new strokes in each note. Select that same group to correct it.

## Optional Assistant and automation

Select handwriting and choose **Make Handwriting Searchable…** from the selection menu or press **Ctrl+R**. Notes runs Tesseract locally on just the selected pen strokes. It works best on printed English. Check the words, correct them or supply your own, then save. Find them with **Ctrl+F**. Select the same strokes again to change or clear those words. The index stays private, even on a shared note. Deleting an indexed stroke removes the corresponding entry. Undo restores it.

For a question about a branch, write it beside the diagram and select the question and the relevant shapes together. Choose **Ask Assistant** on the pen wheel or **Tools → Ask with Selection…** (**Ctrl+U**). Check the wording and choose **Open Assistant**. The picture and question are an unsent draft. You can attach a project folder and choose a compatible model before sending. Sharing a selection this way is a one-time disclosure. Enabling agent access separately allows a proposal against the shared original.

For a project diagram, choose **Note → Create with Assistant…** and use **File → Attach Folder…** in Assistant to supply the project. An example request is “Read the Deposit Funds implementation and its tests. Draw its validation, success and failure paths in Notes. Tell me which files support each branch and flag gaps.” The agent needs permission to read those files. A new diagram needs no access to your existing notes.

To work from paper, enable **Circle to Select** or use **Select**, then open **Selection → Assistant**. Choose **Make Diagram…**, **Make Checklist…**, **Summarize…**, **Transcribe…**, **Design in ProjectCenter…** or ask your own question. Text and checks arrive as text, mixed selections as a picture. Check the attachment and local or cloud model before pressing **Send**. Model, image and tool support depend on the configured provider. A transformation of a private selection requests a separate private draft. A shared selection can receive a proposal at its current revision.

A dashed outline shows the proposed result. Use **Choose Changes…** (**Ctrl+Y**) to include just the edits you want, then **Preview Changes**. An arrow that needs an omitted new shape is left out. Accept saves the preview as one undoable edit. A finding becomes a checklist item. Select it to see a dotted line to its subject and choose **Show Related Object** to jump there. The selection menu identifies individual converted and Assistant objects.

* **Allow Agent Access** lets the desktop agent tools read the note's title, collections, text, checklist state and object geometry. Original images and raw pen samples stay private. Agents can request a new PNG of selected editable text, checks, shapes and connectors. To include live shared-note matches in Actions, separately turn on **Shared notes in Notes** under **Actions & AI → Actions**. Revoking access removes the note from subsequent queries. An earlier disclosure cannot be recalled.
* [Desktop MCP](../docs/hig/assistant.md) supports browsing and drafting with `notes_list`, `notes_search`, `notes_read`, `notes_open`, `notes_create_draft`, `notes_create_diagram`, `notes_create_canvas` and `notes_propose_edits`. An agent supplies a graph of up to 24 nodes and 40 edges. Notes lays it out, including decision labels and return paths. A freeform canvas or proposal can contain up to 64 objects. **Dismiss** leaves the library alone. **Accept** applies one undoable edit. Double-click a shape or arrow to edit its label. Move shapes to reroute attached arrows.
* [CLI and console examples](../docs/console.md#notes) cover `lumen notes diagram`, `lumen notes canvas` and `/notes`. The native Objective-C API takes one JSON dictionary on standard input with `lumen-notes --json`. Use actions `list`, `search`, `read`, `open`, `draft`, `diagram`, `compose` or `propose` with the corresponding MCP arguments. For a shared target, pass the exact `id` and `revision` from `read` to `diagram` or `propose`. An accepted graph is placed beside existing work. New drafts are private. An OK response means the review opened.
* [Selection and review examples](../docs/console.md#inspect-a-selection-and-review-changes) cover the additional native actions. In `lumen-notes --json`, pair `selection`, `inspect`, `render` and `compare` with the arguments of `notes_get_selection`, `notes_inspect_diagram`, `notes_render_region` and `notes_compare_source` respectively. These operations require a shared note. Only Notes supplies the current selection. The render returns a base64 PNG. The comparison checks a supplied full Git commit ID against the recorded revision without opening the source.
* Use `wireframe` or `table` with the arguments of `notes_create_wireframe` or `notes_create_table` to preview a new private note. For a shared note, `patch`, `annotate` and `review` take the arguments of `notes_propose_patch`, `notes_annotate` and `notes_create_review`. Send the current note ID and revision. A patch can update existing objects and add others. Comments and actionable findings refer to objects by ID. Each command waits for review in Notes before saving.
* In `compose` and `propose`, each object has a `type` (`text`, `check`, `rect`, `ellipse`, `diamond`, `line`, `arrow`) and numeric `x`, `y`, `w`, `h` in points increasing right and down. Shapes can have `text` and a request-local `key`. Connectors can bind `from` and `to` to shape keys and carry a short `text` label. Use up to 80 characters on shapes and 32 on connectors. Arrows support `route` set to `elbow`. Only checks take `checked`.
* Direct local capture uses action `capture` and kind `quick`, `text`, `image`, `clipboard` or `reference`. Only a user action may invoke it. It is unavailable to agent sessions. See [the native validation](LNCapture.m) and [handoff](../kit/LumenNotesCapture.h). Private source links, capture time and search corrections stay out of exports and agent responses. Text you place on the page, including copied transcript lines, becomes readable if you share it.
* Agent access limits the desktop's agent tools. The user's own programs with filesystem access can read the local library. The same-user API and private session socket do not sandbox arbitrary programs running as that user.

## Storage and verification

The app saves in `$XDG_DATA_HOME/lumenstep/notes/library.sqlite3` (by default `~/.local/share/lumenstep/notes/library.sqlite3`). An asynchronous writer commits changed objects and the revision manifest in one SQLite transaction. The current library resides in memory. Back up the database with Notes closed. **Note → Export** writes PNG, PDF, SVG, Markdown or JSON. Markdown is a text representation. JSON preserves editable objects, including brush settings, routed connectors and their included endpoints. Notes does not yet import those exports as a library.

Run `./lumen notes-test` for storage, input, export, automation and review in isolated sessions. Run `bash notes/studio-test` to follow a changed source to its ink, edit layer opacity, present the artwork and verify the saved recovery copy. Run `bash notes/intelligence-test` for a handwritten list, unsent question, agent access, selective edit, anchored review, table and wireframe. Set `LUMEN_NOTES_PROFILE=1` for the 10,000-stroke drawing probe. Run `bash notes/notebook-test` to follow a sample PDF through annotation, a cropped reference, rotation and magnified writing. With this build, run `bash notes/panes-test` for landscape, drag, fold, portrait, live excerpts, wiki links, Connections and return, and `bash notes/pen-test` for a virtual tablet and touchscreen under labwc. The pen test compares hover footprints and checks the handoff between paper, toolbar and mouse. Repeat with `LUMEN_TEST_APPEARANCE=dark bash notes/pen-test`. It writes `build/notes-pen/latency.json` with motion-to-commit samples and frame gaps. This is a software regression check. It excludes digitizer, compositor presentation and screen latency. See [the pen acceptance cases](../docs/hig/pen.md) for checks that need physical hardware.
