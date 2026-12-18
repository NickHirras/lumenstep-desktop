# Arrange windows

[Human Interface Guidelines](README.md#2-window-controls) · v1.10 · Compositor and shell

**Place one window. Offer the next. Leave everything else alone.** Drag Mail left, pick Files for the right and pull their shared divider until the message reads comfortably. Alt+Tab can now bring the pair back together. Opening a third app leaves both frames alone.

The compositor owns the work area, hit testing during a window move, constraints, placement and group membership. The shell presents choices and announces results. Both shell renderers and both compositor modes use the same rules. Native, GTK, Qt, browser, Electron and managed XWayland windows participate through ordinary move and resize requests. Follow [frame ownership](README.md#frame-and-menu-ownership). Never draw over a client's buttons or intercept a document drag.

**Rejected** — Automatic tiling rearranges the user's workspace on every launch. A permanent layout strip also takes space away from the task it serves.

## Entry and cancellation

| Input | Result |
| --- | --- |
| Super+Left, Right, Up or Down | Place the focused window in the corresponding physical half. Repeating the same command preserves its split. Keep Alt+Arrow for apps. |
| Drag a header to an edge | Within 8 logical units of the left, right or bottom edge, preview that half. At the top, preview maximize. Release to commit. |
| Drag to a corner | The 32 × 32 corner takes priority over either edge. Preview the corresponding quarter. |
| Hold at the top during a move | After 180 ms reveal the palette below the panel. Keep maximize armed until the pointer enters the palette. Drag into a cell and release to place. |
| Secondary-click a LumenStep Maximize or Restore control | Open the palette immediately for that window. Consume the click without resizing. Escape cancels. |
| Hover over a LumenStep Maximize or Restore control | After 350 ms reveal the palette next to the button. Keep the button clickable throughout. Clicking still toggles maximize. |
| Super+Z or Alt+Space → Arrange Windows… | Open the palette for the focused window. Super+Z again cancels. Provide both routes even for client-decorated windows. |

Use output edges for activation and the usable area for placement. At a shared monitor edge require 250 ms on the same side before arming a snap. Crossing cancels the old preview immediately and starts tracking the new output. Timers run concurrently. A top palette on a seam waits for both thresholds. A free drag away from a target clears it. Releasing away from all targets ends the ordinary move. Releasing over a disabled cell or palette gap cancels placement and restores the starting frame.

Hover never changes focus or raises a window. Keep a continuous pointer path from button to palette. Dismiss passive hover on exit from both and their connecting path. Suppress reopening until the pointer leaves the button. Escape before placement cancels the entire move, restoring the original output, frame, group and focus. An outside click dismisses an explicitly opened palette. Drop stale requests on owner destruction, lock or workspace change. Never replay a pending release into another app.

## One palette

Show a compact row of **miniature layouts** centered below the panel for keyboard and drag entry. Clamp to the destination work area. Wrap whole layouts to a new row on narrow outputs. Each cell is a real target, at least 32 × 32, or 44 × 44 for touch. Use a raised surface, overlay radius and floating shadow. Highlight the exact cell under the pointer and show its full-size outline on the desktop. Keep all previews input-transparent.

Use this order. Fractions describe the usable area from physical left or top.

| Layout | Cells |
| --- | --- |
| Side by side | Two equal columns |
| Stacked | Two equal rows |
| Quarters | Two equal columns crossed by two equal rows |
| Wide and narrow | Two thirds plus one third, then the mirrored layout |
| Three columns | Equal thirds when usable width is at least three times the compact minimum (960 units) |
| Main and two companions | One half at full height and the other split horizontally, then the mirrored layout |
| Maximize | One full work area. No group or follow-up chooser. |

Tab and Shift+Tab cycle layouts. Arrows move spatially between cells within a layout. Start on the current cell if present, otherwise the first available cell in reading order. Return commits and Escape cancels. RTL changes reading order while physical directions stay fixed. Expose the layout name, cell position, availability and reason through accessibility, for example “Quarters, top right, unavailable, window needs 720 units of width.” Skip unavailable cells in navigation. Omit layouts without a usable cell. When none fit, explain why in the window menu.

### Geometry contract

* Use the destination output's logical work area after exclusive panel, dock and other reservations. Partition the **outer frame**, including decorations once. Tiled edges meet flush with square corners. Round cumulative boundaries once and reuse each coordinate on both sides. For 1,001 units divided into thirds the boundaries are 0, 334, 667 and 1,001.
* Validate the actual frame against client minimum, maximum and applicable resize increments. Exclude dialogs, sheets, popups, fixed-size, full-screen and unresponsive windows. An active owner sheet blocks rearranging its owner. Keep impossible targets unavailable. Never stretch a client, hide its controls or move an unrelated tile to make room.
* Preview and commit use one placement calculation. Recheck live participants, constraints, occupancy and work area at release. If the preview is no longer possible, cancel with an accessible reason. Discard stale configure replies. A slow client must never freeze the desktop.
* An existing divider can accept a matching vacancy at its current ratio. An overlapping occupied cell is unavailable. A free-standing window may cover a group normally. [Open Beside](README.md#open-beside) starts a pair with its documented minimum-size adjustment, source order and tab fallback.

## Filling a vacancy

After an explicit snap, offer **one** compact chooser inside the next empty cell in reading order. Show eligible visible floating windows on this workspace and output in most-recent order, excluding the source. Use icons and accessible window names. Skip the chooser entirely when there is no candidate. Never launch apps, unminimize a window, borrow a member from another group or expose private previews.

Keep the placed window active. Click a candidate to fill the cell, or press Tab to enter the chooser, use arrows and Return to choose. Focus the chosen window and offer the next vacancy. **Escape now keeps every committed placement** and dismisses the remaining suggestions. A click elsewhere, typing or starting another task dismisses the offer and delivers that action normally. Never block work to finish a layout. Allow later placement into a vacant cell through Arrange Windows…. Open Beside supplies its own pair and skips suggestions.

## Living with a group

Two or more windows occupying complementary cells in one layout form a group. Store the layout, divider fractions, cell assignments, last focused member and each member's independent floating frame. Retain vacant cells. A lone remaining member keeps its tile and becomes an ordinary switcher entry.

* **Resize together.** Center an 8-unit hit band on each shared divider. Expose a directional resize cursor. Move all edges sharing that divider in the same frame. At an intersection move both axes. Clamp each axis to the joint feasible range. Keep the last valid split if a step is impossible. Alt+Space → Resize Divider selects a boundary with Tab, adjusts with arrows in 8-unit steps and Shift+Arrow in single units. Return accepts, Escape restores the starting split. Announce the resulting sizes.
* **Switch together.** Alt+Tab shows one layout miniature per group at its most recent member's position. Releasing Alt raises visible members together and focuses the last active one. While holding Alt, press Down to enter a group, Left or Right to choose a member, Up to return. Close and minimize commands require an individual target. Never close the group through a single member. The dock and window menu still list individual windows.
* **Leave deliberately.** Pull a header away to recover the last floating size under the pointer. Preserve the horizontal grab fraction and vertical header offset, keeping the header reachable. Alt+Space → Untile does the same without a drag. Closing or moving a member out leaves a vacancy. Minimizing, maximizing or entering full screen suspends its slot. Restore returns it to the slot if still valid, otherwise to its floating frame. Never raise a minimized member with its group.
* **Undo placement.** Alt+Space → Undo Arrangement restores the most recent placement or divider gesture on this workspace, including any companion choices made in that gesture. Validate all affected windows first. Disable stale undo rather than recreating closed windows or disturbing later work. Ctrl+Z belongs to the app.

## Motion and feedback

Give feedback on the next frame. Use the [shared tokens](tokens.json). Activation distances are `size.tileEdge` and `size.tileCorner`. Delays are `time.tileHover`, `time.tileTop` and `time.tileSeam`.

1. Reveal the palette from its entry edge with `motion.popover` (140 ms). Draw the target with the accent selection wash (14% light, 22% dark) and a 2-unit accent outline. Include a distinct focus ring and a non-color position cue in the miniature.
2. Retarget the preview edges with the [critically damped spring](README.md#motion-has-a-destination) at 38 s⁻¹, settling by 180 ms. Continue from visible position and velocity. The logical target changes immediately. The grabbed window and live divider track input directly.
3. On release, settle the frame outline into place with `motion.reorder` (180 ms). Commit geometry immediately and reveal correctly sized content as it arrives. Dismiss the preview with `motion.dismiss` (120 ms). Never scale text, queue old animations or delay input for an effect. Reduced motion switches directly between static outlines and final frames. Keep intentional hover delays.

## Displays and recovery

Keep groups on one output and workspace. Recompute boundaries from fractions when scaling, rotating or changing reservations. If constraints conflict, preserve valid members and float only the windows that cannot fit, with reachable headers. When an output disappears, move the group to the active remaining output and retain the original placement. On reconnect, restore only members the user has left untouched. A user move, resize, close or new arrangement wins over replay.

Follow [session restoration](README.md#shell-responsibilities). Persist group geometry only with eligible windows, scoped opaque IDs and restore enabled. Skip ambiguous matches. Never save titles, thumbnails or live handles. A shell restart reads the compositor's live groups without repositioning them.

## Acceptance tests

| Exercise | Required result |
| --- | --- |
| Use a native header, compositor frame and a client-owned GTK or Qt header in both session modes. Repeat with a managed XWayland client in mixed mode | Keyboard and header drags agree. Client chrome stays intact. A single click still maximizes and Alt+Arrow reaches the app. |
| Cross a monitor seam quickly, then dwell. Visit the top, a corner and a disabled target. Cancel before placement, then after placing one member | Rapid crossing is free. Preview and final edges match. The first Escape restores the move and the second scenario keeps the tile. |
| Use 1,001 units, 125% scale, a reserved panel and conflicting minima. Change a minimum while the palette is open | No seams, overlap, clipped controls, silent eviction or stale placement. |
| Pair Mail and Files, fill a third cell in a three-column layout, resize by pointer and keyboard, then undo. Repeat with Open Beside | Shared edges move once per frame. Undo restores the prior split. Open Beside offers no extra chooser. |
| Switch into a group, minimize one member, close another, unplug and reconnect after manually moving a survivor | No mass close, resurrected window or overwritten user move. Only untouched eligible members return. |
| Repeat with keyboard alone, a screen reader, dark appearance, RTL, large text and reduced motion | Each cell has a meaningful name and state. No clipped choices, focus loss, travel under reduced motion or pointer lag. |
