# Controls and navigation

Part of the [LumenStep HIG](README.md). Use these rules for native apps. Implement common behavior once in [LumenKit](../../kit/LumenKit.h) and the theme. Use [tokens.json](tokens.json) for sizing and color. Keep AppKit target/action, keyboard equivalents and accessible actions on the same command path.

[Controls](#standard-controls) · [Forms](#forms-and-records) · [Selection](#collection-selection) · [Live measurements](#live-measurements) · [Search](#search-and-return) · [Tabs](#tabs-and-navigation) · [Conversations](#live-conversations-and-feeds) · [Playback](#playback-and-precision-editing) · [Workflows](workflows.md)

## Standard controls

Give every control a target at least 32 wide and 32 high. For touch both minima are 44. Expand further for text. Use 8-unit resting corners (`LMRadiusControl`) that tighten toward 5 (`LMRadiusControlPressed`) under press via `spatialFast`, while selected or latched controls open to 12 (`LMRadiusControlSelected`) and tighten toward 8 on press. Keypad keys (`LMRadiusKey`, 16) tighten toward 10 (`LMRadiusKeyPressed`) on press, and circular or pill action buttons soften toward 12–16. Connected button groups share 4-unit inner corners (`LMRadiusGroupInner`). Use 12 horizontal padding for labeled buttons, 8 between icon and text and 8 between adjacent controls. Give fields a 1-unit outline on canvas. Use the [header focus, hover, press and disabled treatments](README.md#one-row-two-ends) throughout. Keep selection visible when focus moves. A focus ring and a check can coexist.

Center the visual mark inside the larger target. Use 20-unit checkbox and radio marks, a 36 × 20 switch track with a 16-unit thumb inset by 2, and a 4-unit slider track with a 16-unit thumb. The entire associated label activates a checkbox, radio or switch. Draw unchecked marks with the outline role. For checked marks use the accent fill with a white check or center dot. Keep off and on positions distinct in monochrome.

| Need | Control and appearance | Interaction |
| --- | --- | --- |
| Commit one action | Verb button. Fill the primary action with accent and use white text. Other buttons use ink on a raised surface with an outline. Reserve danger ink for destructive acts | Space activates on release. In a sheet Return follows the [safe default](README.md#3-dialogs-and-feedback) after the editor has handled it. Elsewhere Return invokes the focused button. Ignore key repeat for submission |
| Change a setting immediately | Switch with a persistent label and visible thumb position | Space toggles. Use the [shared spring](README.md#one-action-one-moving-detail) for the thumb and track. Announce pending changes and revert failures with the reason |
| Select an independent option in a form | Square checkbox. Mixed values use a dash | Space cycles unchecked and checked. First activation from mixed checks the entire selection |
| Choose exactly one form value | Radio group for two to four short, visible options. Otherwise use a [choice menu](../../kit/LumenChoice.h) showing the current value | One Tab stop. Arrows select within a radio group. Space opens a choice menu. Arrows highlight, Return commits and Escape preserves the old value |
| Change the view of the same objects | Joined segments with selected fill and an explicit selected state. Keep all labels on one line or collapse the whole set to a choice menu | Arrow keys switch views. Preserve focus, selection and scroll anchor by identity |
| Reveal additional detail | Labeled disclosure with a turning chevron and expanded state | Space toggles. Before collapsing, return any focus inside to the disclosure |
| Set a bounded value | Slider plus an editable numeric value with unit, range and step | Arrows change one step. Home and End reach bounds. Enter an exact value without dragging |
| Show work in progress | Labeled progress bar in the operation's own row. Use a stationary activity symbol with reduced motion | Show activity after 300 ms. Switch to completed and total units when known. Announce milestones, failure and completion, never every tick |

### Progress that shows what is known

Use [LMProgress](../../kit/LumenProgress.h) with a persistent operation name and a count in the unit being measured. Use a 4-unit rounded track inside a 12-unit frame. Reserve 4 units between the confirmed fill and a small traveling wave, at most 64 units wide. The wave completes one cycle per second. A dot marks the goal. In a dense row, keep the exact count and use a flat track if there is no room for the wave. An enlarged presentation can increase thickness and frame height together.

* **Measured work.** Fill only the confirmed fraction. The leading edge approaches new values with the shared 180 ms critically damped spring. Cap it at the reported value. Snap to a corrected lower count or a new total. Place the wave immediately beyond the fill only while the next unit is being processed. A stalled count stays still even when the wave moves.
* **Unknown total.** Center a single wave on the empty track. Omit the goal dot and percentage. Switch to the measured fraction when the total becomes available. Never move a solid bar back and forth across the whole row.
* **Paused, awaiting a decision or canceling.** Stop the wave and name the state. Inactive windows and reduced motion show a stationary detail and update quantities immediately. Stop requesting frames when hidden.
* **Finished.** Replace the indicator with the outcome. A failure, skip or uncertain result earns no progress. Put unresolved items first, keep the reason and next action available, and remove Cancel. Follow [partial completion](workflows.md#jobs-and-partial-completion). Use `-[LMProgress setWorkingDelayed:]` to gate transient work behind the 300 ms `LMTimeActivityDelay` threshold across default, tracking and modal run-loop modes.

**Acceptance.** Start with an unknown total, confirm two of three items, pause for a collision, then fail the third. The fill never exceeds two thirds, the unresolved item is first and the result stays available. Repeat with reduced motion and verify the same count through AT-SPI.

**Keypads.** For repeated entry, distinguish number, function and operator groups through alignment, face shape and tone. Use 16-unit corners for key faces and fully rounded ends for the operator column. Keep the entire rectangular slot active. Reserve the strongest fill for the commit key. Use a single 52/64 semibold display value where space permits, fitting long results before truncating the leading end. Keep the full value available to Copy and accessibility. A compact bank exchange uses the [working-mode transition](README.md#one-action-one-moving-detail). Only the destination bank accepts commands.

**Continuous edits.** Bind the gesture to its starting document, object, revision and value. Preview live without writing intermediate values to the document. Release or confirm to commit one undo step. Group key repeats until key-up. Escape, loss of the target or canceled capture restores the initial preview. Discard stale preview renders. Expose value, unit, limits and increment actions through AT-SPI.

**Menus.** Publish commands through [Actions](actions.md) with their live availability and shortcuts. Put the frequent command first within each group. Use a rule between groups. Keep temporarily unavailable items in place. Reserve separate columns for checks, labels, shortcuts and submenu arrows. Up and Down move among enabled items, Home and End reach the bounds, typing a prefix finds a label. The arrow toward a submenu opens it. The opposite arrow returns. Return invokes once. Escape closes one level. Mirror horizontal navigation in RTL. Follow the [popover dismissal rules](README.md#3-dialogs-and-feedback) for outside clicks.

**Context targets.** Right-click acts on the item under the pointer. Shift+F10 opens the same commands beside the focused item. Give a flat menu its full column width even at 320 units. Only a menu with children reserves a neighboring column. Bind commands to the item that opened the menu. If it disappears, dismiss or disable the command.

**Cascading context menus.** Keep the parent in place and its row highlighted. Open an adjacent column on click, arrow key or 100 ms of hover. Align the first item with the parent row, slide vertically to fit and flip the column and arrow together at an edge. Leave 8 units inside the host and scroll long columns independently. Allow 300 ms to cross intervening rows when the pointer is headed into an open child. Reset a typed prefix after 750 ms of inactivity.

**Acceptance.** Select text in Editor, right-click, hover Lines and move diagonally into its last command. Lines stays open. Move directly to Markdown and its commands appear alongside the same parent. Press Escape once and choose Copy. The original selection reaches the clipboard. Repeat at the right edge and with Shift+F10 and the arrow keys.

**Rejected** — A different custom toggle for every inspector forces the user to rediscover when a change takes effect. A switch always takes effect immediately.

## Visual interface editing

When dragging a new control from the Library, preview its actual frame, dimensions, aligned edges or centers and spacing. A warning names an overlap and leaves placement under the designer’s control. Shift suppresses snapping. Escape abandons the drag. Preserve the frames of existing objects. Provide a keyboard path through Library search, selection and insertion. If no space is free, keep the design unchanged and explain how to place the control.

**Acceptance.** In [Gorm](../../gorm/README.md#place-a-control), drag a button next to a sibling. Verify the 8-unit gap in the saved archive. Try an overlapping drop and cancel. Insert a different control with Ctrl+F and Return, connect an action and run the saved app. Verify the original controls still respond.

## Forms and records

**Preference panes.** Keep the label and effective value together. In a mixed [preference form](../../kit/README.md#build-a-preference-pane), align switches on the trailing edge and let the label activate the same switch. Stack a long label above its controls when either side would become cramped. Keep text entry and its explicit action together. Give each slider an exact value people can type. Reserve space for feedback so that service updates, errors and retries leave the next target in place.

Search by control name and familiar terms. Show the containing category with each matching setting. Return opens and focuses the control without changing its value. At compact widths keep one pane visible with a labeled way back. Restore the query and selected match when returning, and restore the prior category and scroll position when clearing the search. Keep [Undo](safety.md#undo-and-redo) separate from navigation.

**Acceptance.** In System Settings search for “reduce motion” with Ctrl+F. Press Return and check the focused switch's name and state with a screen reader. Press Space and verify a second native app honors the global preference. At 320 units return to results, then clear the query. While editing an account, refresh the service and resize the window. The draft and focus survive. Reject a change to notification delivery and retry without moving the pointer.

**People.** Show the distinguishing address beside equal names and include the full address and account in the accessible name. Label repeated fields in reading order. Keep source, record ID and revision separate from these labels.

**Acceptance.** Give two people the same name and different addresses. Select the second, refresh in reverse order and open the card. The same address and account remain selected. Repeat without photos and with a combining accent on the first initial.

Use the [shared form behavior](native-apps.md#what-lumenkit-must-provide) in both visually authored and code-built interfaces. Use one column of persistent labels above fields. Place a label 4 units from its field, 16 between fields and 24 between groups. Link the label, help and error to the field. State required fields before submission. Allow pasting and intermediate invalid values. Validate on leaving a changed field and again on submission. Show the remedy at the field and focus the first invalid control on submit. Keep entered values, scroll the error into view and announce it once. Never submit on focus loss.

* **Suggestions and recipients.** Keep keyboard focus in the field. IME composition takes precedence. Up and Down highlight suggestions, Return accepts the highlight or commits a typed value, Escape dismisses suggestions first. Consume that event before the enclosing form can act. Expose the active suggestion and its distinguishing value, such as the full address. At an empty boundary Backspace selects the preceding token, a second removes it. Arrows move among tokens. Return edits a selected token. Keep invalid tokens editable with the reason. Block submission until corrected.
* **Dates and times.** Offer localized typing and a calendar picker. Show and announce the effective time zone for timed events. Keep all-day values as local calendar dates. Never silently normalize a nonexistent wall time. Explain the gap. For a repeated time, offer both instants with distinct UTC offsets and require a choice. Preserve the chosen instant and zone on reopening.
  **Acceptance.** Open the picker on January 31 and page to February. Keep the last valid day. Escape preserves the original input. In Toronto, reject 02:30 on March 8, 2026 and offer UTC−04:00 and UTC−05:00 for 01:30 on November 1. Reopen the second choice. An all-day event on either date remains one day.
* **Editing a record.** Bind a draft to account, collection, object and base revision. Preserve incomplete edits privately on navigation, filtering and compact layout changes. Return to the same field and insertion point. Save validates locally. Permit [offline edits](safety.md#working-through-an-outage). Check the source revision before a remote write. On unresolved divergence keep both versions and show Review Changes. Discard affects only the named draft. Follow [recovery exclusions](README.md#app-responsibilities) for secrets.

**Rejected** — A placeholder disappears as soon as someone needs to check the expected value. Keep the label visible even when a field is full.

## Expressions and result history

Use an editable single line for a formula. Keep the insertion point in view by scrolling horizontally. A pointer drag and Shift+Arrow share the same anchor. Keypad buttons, paste and typing replace the same range. Show the matching pair of parentheses at the caret. Underline the failing span and explain the correction in a reserved line. A missing operand gets an insertion mark. Keep the expression intact.

**Copy** takes selected text first. With no selection it copies the displayed result. Offer **Copy Expression** separately. Follow [copy feedback](README.md#text-selection). Reject a paste as a unit when converting it would drop input or join separate values. Keep the range, previous work and Undo stack intact.

**History** records the original input, its evaluation context and the unrounded value. Continue calculations with that value. Editing a previous expression restores its units. Inserting a result leaves current units alone. Let people copy either part or both, drag a plain-text result, and delete one entry or clear the list with Undo. Bind a drag to the pressed entry and suppress click on release. After deletion select the next row or the previous one at the end. Undo restores the row and selection.

**Acceptance.** In Calculator, evaluate 1 ÷ 3, then multiply by 3. The answer is 1. Evaluate sin(30) in degrees, switch to radians and edit that entry. Degrees and 0.5 return together. Select a digit with the pointer, extend with Shift+Right, paste 12:34 and verify the original selection survives. Drop a result into Editor, delete its source row, then undo. Only the row returns.

**Rejected** — A read-only display forces people to retype a formula to fix a single digit. Rounding the stored value makes later answers depend on display precision.

## Collection selection

Route Delete on a selected object through [Trash and permanent loss](safety.md#trash-and-permanent-loss). Give a batch one [Undo](safety.md#undo-and-redo) entry with the number of successful changes.

Lists, trees, tables and grids have one Tab stop per collection. Track focused ID, selected IDs and range anchor separately. Expose them through AT-SPI with row or cell coordinates, count, expanded state and current sort. Keep ordinary [text selection](README.md#text-selection) inside inline editors.

| Input | Result |
| --- | --- |
| Click or plain arrow | Focus and select one item, resetting the anchor. In a grid move spatially. Home and End reach the collection bounds |
| Shift+click or Shift+arrow | Select the inclusive range from the fixed anchor in displayed reading order. Shrink on reversal |
| Ctrl+click or Ctrl+Space | Toggle one item in a multiple selection and make it the new anchor. Ctrl+arrows move focus alone |
| Ctrl+A | Select all matching items in the named scope. For paged data explicitly offer all matching results after selecting the loaded set. Show the affected count |
| Secondary click | Preserve a selected group when hit inside it. Outside, target only the hit item. Empty space offers background actions only. Shift+F10 applies the same rule at focus |
| Return | Enter the focused item. Open a document, enter a folder or show the items in a calendar cell. Escape leaves the nested control. Back restores the originating collection |
| Tree arrows | Toward children expands a branch, then enters its first child. Toward the parent collapses or goes up |
| Column header | Activate to sort, activate again to reverse. Announce the direction. Preserve equal rows in stable order. Offer resizing from the keyboard |

**Configurable tables.** Pin the identity column at the leading edge. Offer the same chooser on secondary click of a heading and through **View → List Columns…** (`Ctrl+Shift+L`). Include visibility, sort, move, width and Restore Default Columns. Use stable field IDs. Drag a divider directly or use Narrow and Widen on the chosen header. When the list narrows, scroll the remaining columns together with their headers. Keep the pinned name visible. Save the user's order, widths and date detail across windows and launches. Never reset them on a resize. Include enabled fields in accessible row descriptions.

**Acceptance.** In Files, enable permissions and time, sort by permissions, move and resize a column, narrow the window, then reopen. Verify the same fields, order, width and sort, the same keyboard access and a working reset. A field visibility change leaves the selection intact.

Use 36-unit compact rows at default scale, expanding for text and touch. Double-click to open an item in a library. A single click in a list with a reader updates its preview without moving focus. Keep stable identities through sorting, paging, changes from another client and grid reflow. Retain the focused item's viewport offset when possible. On removal choose the next surviving sibling, then previous. Keep other selected siblings. Never retarget an operation already in progress. Enter on a focused cell containing several appointments opens its agenda. Expose the date and count. When the grid cannot fit accessible targets, show the agenda for that date with the same occurrence focused.

**Image collections.** Keep a contact sheet and its loupe on one selection. Enter or double-click opens the focused image. In the filmstrip, plain clicks and arrows browse without changing the batch. Keep Space available to mark a photo. Show the selected count on the batch command and provide a separately named single-photo action. Preserve the full image aspect ratio during inspection.

**Acceptance.** Select three photos, move focus to a fourth with Ctrl+arrow, open it and browse to the last image. Return to the grid at 320 units. The last image is visible and the same three remain selected. Disconnect one selected source file during import. Show the failure and copied count without moving the grid. Retry after reconnection and check that completed copies remain unique.

**Acceptance for drawn collections.** Select two items, move focus to a third with Ctrl+arrow and change from list to grid. A screen reader must report the same selected pair and the third item at its new position. Activate the third item alone. Return, remove it and verify the next surviving sibling receives focus. A request for the removed item must never open its replacement. Keep real controls such as a search field separately reachable. Native custom views use [LumenKit’s collection contract](../../kit/README.md#share-symbols-and-expose-drawn-items).

### Spatial boards

When a task needs a source and destination, arrows move focus in the displayed direction without releasing the source. Space or Return chooses the source, then commits a valid destination. Escape cancels the innermost choice. Rotation keeps the same focused and selected objects. Expose each location, content, available action and selection independently. An inline picker temporarily replaces the covered grid for assistive technology. Commit the new position immediately. A single moving piece may follow the [reorder timing](README.md#motion-has-a-destination). Drag and reduced motion show the final position directly.

**Acceptance.** In Chess, select e2, focus e4, flip the board and verify that the screen reader still identifies the selected pawn and legal destination. Move to e3 with the arrow pointing toward it. Cancel, then play e4. Review the starting position and return to live play without shifting the board or history controls.

## Live measurements

**Put the current value, unit and observation period next to the trace.** A chart answers “what changed?” A [progress indicator](#progress-that-shows-what-is-known) answers “how much is done?” Never use a looping wave to stand in for samples.

* Time runs left to right. Keep the latest sample at the right edge and leave unused history blank. Show one reading as a point. Leave a gap for a missing reading. A measured zero sits on the baseline. Never smooth across a gap or animate a guessed value between readings.
* Use the same time span and scale for comparable traces. Label the denominator for percentages. In Activity Monitor, distinguish the share of the whole CPU from per-process usage where one core is 100%. Keep a fixed baseline for bounded values. Label scale changes for unbounded rates.
* Pause holds both the values and their time reference. Keep **Paused** and **Resume** visible. On resume, show elapsed gaps or start a new series. When the sampling interval changes, start a new series unless actual timestamps allow correct resampling. Resizing never adds samples.
* Keep the numeric equivalent available at compact widths. Expose a concise accessible name, current value and time range. Announce a pause, a sampling failure or a return to live data once. Avoid announcing every refresh. Label series directly so color is never required.
* Keep selection, keyboard focus and the viewport anchored by item identity during resorting. A press and release must resolve to the same item. If a process exits between them, cancel the command. A paused view still needs [a fresh identity check](workflows.md#review-a-changing-target).

**Acceptance.** Feed an empty series, one zero, a gap and a peak, then fill the history and roll it over. Resize halfway through, pause, change the interval and resume. Check that the newest measurement remains aligned with its label and that the gap never reads as zero. Repeat with reduced motion.

**Rejected** — Stretching two readings across the full chart makes a newly opened monitor look as if it already has a minute of history.

## Search and return

**Ctrl+F** searches the current document or collection. Name the scope beside the query and keep filters visible and removable. Preserve location, view, focus, selection, anchor and scroll before the first query. In a collection, only visible results participate in commands. Tag requests with tab, scope, filters and query generation. Drop stale replies. Distinguish searching, partial or offline results, no matches and failure. Preserve usable results on refresh. In documents, Enter and Shift+Enter step through matches and announce position and total.

Escape first unwinds suggestions or composition, then exits search. Clearing collection search restores the original context. Opening a result and going Back restores the results at that item. If the object vanished, restore the nearest survivor. A hidden selection must never receive a destructive command.

**Rejected** — Indexing selection by row number lets a late search response turn Copy or Delete into a command on the wrong object.

## Tabs and navigation

**A resource can appear more than once.** Give each occurrence its own stable ID. Two visits to a page, two clips from a recording and two queue entries for a song share a source. Each can have a different position, history and selection. The [document rule](README.md#documents-and-inspectors) still directs ordinary Open to an existing editable file.

* Use [Open Beside](README.md#open-beside) for simultaneous views and [Move Tab to New Window](README.md#drag-and-drop) to relocate one. Keep tabs in visible order. Ctrl+T creates a tab after the active one. Ctrl+Tab and Ctrl+Shift+Tab wrap in order. Ctrl+W closes the active tab, then selects its next sibling or its previous sibling at the end. Closing the last tab retires it and closes its document window. Use the owner's [dirty document sheet](README.md#app-responsibilities) when explicitly closing a tab (or retiring one of several open document windows) holds the last view of edited work. Closing the app's last window via header Close, Alt+F4 or Ctrl+Shift+W parks open tabs and unfinished drafts silently for the next launch. Apply [Purposeful Lifetime](README.md#purposeful-lifetime) after the close succeeds.
* Use the [shared header](README.md#titles-identify-tabs-select) for horizontal document and workspace tabs, and apply the same `LumenTabStrip` mechanics inside pane-scoped editor strips such as ProjectCenter. Never slice tabs into non-scrolling pages or squeeze tabs below `tabMin`. A document starts with a plain title. A second tab replaces the title without growing the header. A workspace with persistent tab tools such as Terminal keeps its strip with one tab, while an IDE editor pane shows its strip across the editor column whenever files are open. Reserve space for window movement and a separate window Close. Keep stationary window-level utility controls (such as `Split Right`, `Find`, overflow actions, and conditional state pills like zoom when away from 100%) in Row 1 and collapse them strictly by window width—never by tab count—so targets do not shift or oscillate as tabs grow. When `tabCount × tabHeaderMin` (`LMSizeTabHeaderMin`, 136 units at 1× scale) plus pinned trailing controls exceeds the header slot (with an 8-unit hysteresis on demotion), promote the entire strip below the header on `LMDisclosure` (`spatialDefault`, 0 ms on resize or Reduce Motion) and restore the app name in the header.
* Inside the strip, shrink uniform tabs smoothly from `tabMax` (`LMSizeTabMax`, 220) down to `tabMin` (`LMSizeTabMin`, 108, or `2 × target` at ultra-compact widths) using middle truncation (`LMFitTabLabel` on `LMTabItemButton`) that preserves both leading identifiers and trailing context such as file extensions while keeping full titles in tooltips and AT-SPI. Draw a single unified `LMPillMark` capsule across the icon/status dot, label and subordinate `LMTabCloseButton` (smaller muted `×` glyph with a circular danger-tinted hover pill, full hit target, and middle-click close anywhere on the tab) with subtle `1 × 14` dividers between adjacent inactive, unhovered slots. Closing an inactive clean tab leaves the active tab, its scroll offset and editing focus undisturbed. Separate the tab strip from the trailing tonal creation/open (`+`) and `All Tabs` actions by `LMSpace3` (12 units, 3× the inter-tab gap) so strip-level actions read distinctly from the last tab's close control; viewers without blank untitled documents invoke `Open…` from `+` or omit `+` when adjacent file navigation already provides it, while always keeping `All Tabs`. Once tabs reach `tabMin`, clip them inside `LMTabScrollView` with non-interactive `tabFade` (`LMSizeTabFade`, 18) edge fades, horizontal wheel/touchpad scrolling with flick momentum, `spatialDefault` auto-reveal on tab switch or keyboard focus traversal, drag-edge auto-scroll (`LMDragEdgeWidth` / `LMDragEdgeSpeedMax`), and an `All Tabs` button (`LMTabOverflowButton`) that rests on a tonal chip when fitting and morphs into an outlined count + chevron pill (`12 ▾`) offering optional tab search, creation/open and every open tab.
* Keep existing selection and editing focus across promotion, demotion and scrolling.

**Acceptance.** Open enough horizontal tabs to exceed the header slot at 980 units (e.g., 5+ in Terminal, Files, Editor or Preview). The strip promotes cleanly to its own full-width row below the header while the app name returns and Row 1 tools stay anchored. Open 12+ tabs in any horizontal tab host (including ProjectCenter's editor pane) until they shrink to `tabMin` and overflow: vertical wheel, horizontal wheel and touchpad flicks scroll the strip with edge fades and no hidden tabs, `All Tabs` displays the count badge and reaches every tab, selecting or keyboard-focusing the first or last tab reveals it into view, closing an inactive clean tab preserves the active tab, closing back below the threshold demotes cleanly into the header, and Reduce Motion settles every transition in 0 ms.
* Drag along the strip to reorder. For a detachable tab, show **New Window** on the source tab once the pointer moves more than one header height perpendicular to the strip. Return to the strip to disarm detachment. Escape cancels the gesture without moving the tab. Keep the document, unsaved edits and selection together.
* Show titles, a selected underline, modified or playing state and a Close target. Distinguish equal names with context, then a stable ordinal. Announce position and total. With overflow scroll the strip to the active tab and offer a searchable list. Provide Move Tab Left and Move Tab Right commands alongside dragging. Keep keyboard focus in the originating region on switching, falling back to the view when that region is unavailable. A browser keeps its tab strip visible with one tab.
* In a navigation view, Ctrl+L edits location. Outside text editing Alt+Left goes Back and Alt+Right goes Forward. Keep typed, pending and committed locations distinct. Show the committed origin in app-owned chrome independently of the content title. Show the pending destination with loading status. Escape cancels a pending navigation and restores the committed location. A failed read preserves the last usable view, identifies the attempted destination separately and offers Retry after revalidation.
* In embedded content, the host reserves F6 and Shift+F6 to traverse regions, tab switching and window commands. A page cannot trap these shortcuts. Return to the last valid focus inside each region. Ordinary typing stays in the focused editor. Announce the active document when switching tabs.
* Restore per-tab order, navigation position and viewport anchor. Keep private tabs and sensitive form data out of history and recovery. Restore entries requiring submission, live capture or a fresh grant to an inactive return page with an explicit next action. Never replay the original request on startup.

### Vertical tabs

A vertical strip may stand in for the horizontal strip. Leave one short, stable target per occurrence in the collapsed strip. Use site icons in a browser and a document symbol for missing icons. Preserve the accessible title, position and total. Keep New Tab and the pin command reachable without hover. Show each full title, position and Close action when expanded. Use a distinct underline on the selected tab.

Pause over the strip for 180 ms to reveal names over the page. Hold it open while focus or the pointer is inside, then dismiss after 300 ms. Escape dismisses a temporary reveal. Pinning reserves space only when the remaining page meets its minimum. Preserve the preference across compact layouts. Use the shared popover motion and respect reduced motion.

Keep New Tab, Search Tabs and the pin command outside the scrolling rows. Reveal the active row on selection and resize. **Ctrl+Shift+A** opens Search Tabs for this window. Match titles and available context such as addresses. Show a count or a no-match message. Moving through matches leaves the page in place until Enter or a click. Escape restores the unfiltered list and prior scroll position.

**Acceptance.** Open enough tabs to overflow. Scroll from the last to the first, search by address, cancel and verify the original scroll position. Reopen search, filter by title and choose the second match with ↓ and Enter. Open two visits to the same URL. Reveal the strip without moving either page, pin it, resize to compact width and back, and close the inactive visit. The selected page keeps its history and scroll position. Reach titles and close the active tab from the keyboard.

### Sidebar Favorites

Use one **Favorites** list for shortcuts. Seed it once on first use. People can add, remove and reorder every entry, including the defaults. Append a new shortcut once. Distinguish destinations by identity and show enough context to tell equal names apart. Keep system destinations and mounted services under **Locations**. Removing a shortcut leaves the destination, current view and mount intact.

Offer **Add to Favorites** and **Remove from Favorites** on the target. Provide **Move Favorite Up** and **Move Favorite Down** through the same context menu by pointer and Shift+F10. Keep focus on the moved shortcut and announce its new position. The entire Favorites section accepts shortcuts only, including the center of a row. Show an insertion line and name the shortcut action. For a content transfer, outline a separate eligible destination and name both the operation and destination. Escape cancels either gesture. See [Files sidebar](files-sidebar.md).

Save the order across windows and restarts. Treat an empty saved list as intentional. Keep **Restore Default Favorites** available even then. It appends missing defaults in their original order and preserves the existing list. An offline destination keeps its place and shows its unavailable state. On upgrade, append prior custom pins once in saved order, skipping destinations already present. Never repeat migration after someone removes a shortcut.

### Document bars

A document bar is a set of named controls. Give every action its own focus target and expose its enabled and selected states. In compact layouts fold related commands into a labeled menu. Keep the current document and the way back visible. F6 moves between regions. Inside a bar Tab traverses controls. In the document it retains its editing behavior.

Use a single moving underline (`LMBarMark`), horizontal variable-width tonal pill (`LMPillMark`), or vertical traveling tonal pill (`LMVerticalPillMark`) per tab or mode group. Move its leading edge faster than its trailing edge. Reversing direction preserves both positions and velocities. Update selection, command routing and accessible state immediately. Resize and reduced motion place the mark at the destination directly. Use `LMBarButton` icon slots (`setIcon:`, including `LMIconRefresh`, `LMIconUndo`, `LMIconRedo`, `LMIconPlay`, `LMIconStop`, `LMIconMinus`, `LMIconInfo`) with center-anchored 6% press compression, `acknowledgePress` for shortcut feedback, `setOutlined:` for raised secondary controls and `setDestructive:` for danger-ink actions. Use `LMDrawStar` for favorite toggles, `LMDrawLabel` for direct semantic text, `LMRowList -setTracksHoveredRow:YES` for spring hover washes and `LMSpringImpulse` for subtle warning nudges (suppressed under reduced motion).

Find, Replace and Go to Line share one disclosure below the document bars. Use `LMDisclosure`'s velocity-preserving pixel-space spring for the clipping edge and the adjoining viewport. Keep the controls at full size, give focus immediately and retarget from the painted height and velocity. With reduced motion, go straight to the measured height. Preserve the document selection when dismissing the bar.

**Acceptance.** Open Find, switch to Replace mid-reveal, then press Escape. The field accepts typing immediately, the viewport follows one edge without a gap and focus returns to the text. Repeat with reduced motion. Open a second document, switch twice during motion and activate Close by keyboard. Only the selected document enters review. Cancel restores the previous focus and selection. At 320 units reach both hidden and visible tabs, the formatting menu, Find options and Replace by keyboard. With a screen reader, open the close sheet and confirm that underlying document controls leave the active accessibility tree until dismissal.

## Live conversations and feeds

**Follow the live end only while the reader is there.** A selection, scroll away or navigation to an older item suspends following. Anchor the first visible item by ID and offset during arrivals, loading older pages, image reflow and text resizing. On removal use the nearest surviving neighbor. Put **Jump to Latest** with the pending count in an existing toolbar slot. Activating it returns to the end and resumes following. Never scroll a selection away as content arrives.

Give each conversation one Tab stop. Up and Down move among messages, Return enters links and actions and Escape returns to the same message. F6 cycles navigation, conversation, open thread and composer. Expose author, time, text, mention and reply state by ID. When recycling rows keep the accessible focus on the same object and materialize it on request. Coalesce speech during bursts. Keep each message individually reachable.

**Unread belongs to the app.** Track unread items per account, conversation and thread. Direct mentions are a subset. Advance read state for messages actually presented in the active, visible conversation or by an explicit Mark Read. Never infer reading from background loading, jumping over messages or [notification history](README.md#notification-history). Mark All Read stops at the captured set. Newer arrivals stay unread.

Open replies in a trailing pane when it fits the [detail and inspector minima](README.md#documents-and-inspectors), otherwise use a page with Back. Label the destination beside the composer. Keep separate drafts per workspace, conversation and thread root. On access loss, block submission and explain why. Preserve the user's own text where account policy permits. Never redirect it to the main channel. In a multiline chat composer Return inserts a line break and Ctrl+Return sends. Show the shortcut on Send. Composition and suggestions consume their keys first.

**Rejected** — Moving every reader to the newest message interrupts anyone who is still reading an older one.

## Playback and precision editing

**Playing, focused and selected are independent states.** Show a play glyph and accessible Playing state on the active occurrence. Browsing or filtering the library never starts a track. Reordering the queue preserves the active occurrence and position. Play Next inserts directly after it. Expose reorder and removal commands without dragging.

| Focus | Space | Left and Right | Accessible value |
| --- | --- | --- | --- |
| Playback surface or seek bar | Play or pause | Seek 5 seconds, clamped to available media | Elapsed and total time. Nonseekable streams have read-only status |
| Editing timeline | Play or pause | Step one project frame while paused. Pause before stepping | Playhead, frame rate, start, exclusive end and duration |
| Text, button or other control | Local editing or activation | Local navigation | Normal control value |

Use the [continuous edit rule](#standard-controls) for scrubbing and trimming. Bind a seek to the playing occurrence. A track change cancels any pending seek. Release commits the chosen position. Escape cancels. Announce deliberate changes and stops, with no speech on automatic ticks. Keep the playhead visible during following. Suspend following while the user inspects another location.

Use project frame boundaries for precision edits. At 25 frames per second the range `[100,150)` exports frames 100 through 149, exactly 2 seconds. Show the duration and label the end as exclusive. Treat linked audio and video edits as one undo step. If adjacent handles would overlap, preserve accurate geometry. Provide a single accessible target for the cluster which lists the objects in order, with separate named Start and End controls for the chosen object. Apply the same technique to crowded plots and calendars.

**Native acceptance.** Use [LumenKit playback controls](../../kit/README.md#playback-controls) in the player and its compact Activity window. Drag halfway through one occurrence and switch to a second occurrence of the same file before release. The second occurrence keeps its own position. Repeat with Escape. With the playhead focused, verify that AT-SPI reports the time range and a five-second increment, and that one increment invokes one seek.

When playback continues after the last window closes, expose these commands in [Activities](README.md#activities). Pause saves the queue and position before [automatic exit](README.md#purposeful-lifetime).

**Hardware keys.** In automatic mode, route each key once through the [shell](../../desktop/media_keys.py) to the most recently started still-playing controllable session. Otherwise use the last controlled paused session. When recency is unavailable break ties by stable bus name within a state. Respect [MPRIS capabilities](https://specifications.freedesktop.org/mpris/latest/Player_Interface.html). Disable unavailable commands. Never forward a rejected key to a second player. An explicit choice in [Now Playing](media-controls.md#now-playing) overrides automatic routing for the lifetime of the selected session and window. Menus and player controls use the same command state.

Coordinate with the audio service to pause private playback before unexpected headphone loss can route it to speakers. Keep the queue and position. Identify the lost output beside Resume. Reconnection and restart stay silent until explicit playback.

**Rejected** — Letting window focus select the hardware media target can leave music playing while Pause reaches a different app.
