# Arrange windows

[Human Interface Guidelines](README.md#2-window-controls) · v1.10 · Compositor and shell

**Place one window. Offer the next. Leave everything else alone.** Drag Mail left, pick Files for the right and pull their shared divider until the message reads comfortably. Alt+Tab can now bring the pair back together. Opening a third app leaves both frames alone.

The compositor owns the work area, hit testing during a window move, constraints, placement and group membership. The shell presents choices and announces results. The same rules apply in both compositor modes. Native, GTK, Qt, browser, Electron and managed XWayland windows participate through ordinary move and resize requests. Follow [frame ownership](README.md#frame-and-menu-ownership). Never draw over a client's buttons or intercept a document drag.

**Rejected** — Automatic tiling rearranges the user's workspace on every launch. A permanent layout strip also takes space away from the task it serves.

## Entry and cancellation

| Input | Result |
| --- | --- |
| Super+Left, Right, Up or Down | Place the focused window in the corresponding physical half. Repeating the same command preserves its split. Keep Alt+Arrow for apps. |
| Drag a header to an edge | Within 8 logical units of the left, right or bottom edge, preview that half. At the top, preview maximize. Release to commit. |
| Drag to a corner | The 32 × 32 corner takes priority over either edge. Preview the corresponding quarter. |
| Hold at the top during a move | After 180 ms reveal the palette below the panel. Keep maximize armed until the pointer enters the palette. Drag into a cell and release to place. |
| Secondary-click a LumenStep Maximize or Restore control | Open the palette immediately for that window. Consume the click without resizing. Escape cancels. |
| Press and hold a LumenStep Maximize or Restore control | After 500 ms open the palette next to the button. Releasing leaves it open without resizing. A shorter click toggles maximize. |
| Super+Z or Alt+Space → Arrange Windows… | Open the palette for the focused window. Super+Z again cancels. Provide both routes even for client-decorated windows. |

Use output edges for activation and the usable area for placement. At a shared monitor edge require 250 ms on the same side before arming a snap. Crossing cancels the old preview immediately and starts tracking the new output. Timers run concurrently. A top palette on a seam waits for both thresholds. A free drag away from a target clears it. Releasing away from all targets ends the ordinary move. Releasing over a disabled cell or palette gap cancels placement and restores the starting frame.

Hover alone never opens the palette, changes focus or raises a window. Moving off the control before the hold completes cancels both the click and the hold, even if the pointer returns. Escape before placement cancels the entire move, restoring the original output, frame, group and focus. An outside click dismisses an explicitly opened palette. Drop stale requests on owner destruction, lock or workspace change. Never replay a pending release into another app.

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

* **Resize together.** Center an 8-unit pointer hit band on each shared divider. For a finger use a 44-unit band. Drag to resize or double-tap the same shared divider to exchange the two adjoining windows. Keep the split ratio. Leave both windows in place if either would no longer fit. Verify that Undo Arrangement restores both positions and that dragging or tapping two different dividers never swaps a pair. Expose a directional resize cursor. Move all edges sharing that divider in the same frame. At an intersection move both axes. Clamp each axis to the joint feasible range. Keep the last valid split if a step is impossible. Alt+Space → Resize Divider selects a boundary with Tab, adjusts with arrows in 8-unit steps and Shift+Arrow in single units. Return accepts, Escape restores the starting split. Announce the resulting sizes.
* **Switch together.** Alt+Tab shows one layout miniature per group at its most recent member's position. Releasing Alt raises visible members together and focuses the last active one. While holding Alt, press Down to enter a group, Left or Right to choose a member, Up to return. Close and minimize commands require an individual target. Never close the group through a single member. The dock and window menu still list individual windows.
* **Leave deliberately.** Pull a header away to recover the last floating size under the pointer. Preserve the horizontal grab fraction and vertical header offset, keeping the header reachable. Alt+Space → Untile does the same without a drag. Closing or moving a member out leaves a vacancy. Minimizing, maximizing or entering full screen suspends its slot. Restore returns it to the slot if still valid, otherwise to its floating frame. Never raise a minimized member with its group.
* **Undo placement.** Alt+Space → Undo Arrangement restores the most recent placement or divider gesture on this workspace, including any companion choices made in that gesture. Validate all affected windows first. Disable stale undo rather than recreating closed windows or disturbing later work. Ctrl+Z belongs to the app.

## Motion and feedback

Give feedback on the next frame. Use the [shared tokens](tokens.json). Activation distances are `size.tileEdge` and `size.tileCorner`. Delays are `time.tileHold`, `time.tileTop` and `time.tileSeam`.

1. Reveal the palette from its entry edge with `motion.popover` (140 ms). Draw the target with the accent selection wash (14% light, 22% dark) and a 2-unit accent outline. Include a distinct focus ring and a non-color position cue in the miniature.
2. Retarget the preview edges with the [critically damped spring](README.md#motion-has-a-destination) at 38 s⁻¹, settling by 180 ms. Continue from visible position and velocity. The logical target changes immediately. The grabbed window and live divider track input directly.
3. On release, settle the frame outline into place with `motion.reorder` (180 ms). Commit geometry immediately and reveal correctly sized content as it arrives. Dismiss the preview with `motion.dismiss` (120 ms). Never scale text, queue old animations or delay input for an effect. Reduced motion switches directly between static outlines and final frames. Keep gesture delays.

## Displays and recovery

Keep groups on one output and workspace. Recompute boundaries from fractions when scaling, rotating or changing reservations. Move a pair's divider as far as needed to fit both windows and restore the requested ratio when space returns. Keep side-by-side windows aligned at the top when a bottom reservation leaves them too short, extending behind it only as far as their minimum heights require. If constraints still conflict, preserve valid members and float only the windows that cannot fit, keeping their headers reachable and their frames aligned with their slots wherever the minimum sizes allow. Restore their slots when they fit again. When an output disappears, move the group to the active remaining output and retain the original placement. If every remaining output is asleep, wait and move the windows when one wakes. Waking alone never moves a window. On reconnect, restore only members the user has left untouched. A user move, resize, close or new arrangement wins over replay.

Follow [session restoration](README.md#shell-responsibilities). Persist group geometry only with eligible windows, scoped opaque IDs and restore enabled. Skip ambiguous matches. Never save titles, thumbnails or live handles. A shell restart reads the compositor's live groups without repositioning them.

## Picture-in-Picture and floating mini surfaces

Picture-in-Picture (PiP) windows and compact media mini-surfaces (such as **Watch — Picture in Picture**, **Now Playing**, and browser PiP windows) stay visible beside ongoing work without competing with tiled layouts.

* **Layering, margins and corners.** Float above normal application windows on the `always-on-top` utility layer without stealing keyboard focus on automatic updates. Respect panel, dock and exclusive-zone reservations with a **`16`-unit (`LMSpace4`)** margin from work-area edges, and round all four corners with the **`12`-unit (`LMRadiusWindow`)** window radius. Exclude PiP windows from tiling groups, **Arrange Windows…**, and Maximize.
* **Initial placement.** Place newly mapped PiP windows in the **bottom-trailing** work-area corner (`bottom-right` in LTR, `bottom-left` in RTL) inset by `16` units, falling back to the next free corner (`top-trailing`, `bottom-leading`, `top-leading`) when another untucked PiP window already occupies it.
* **Magnetic 4-corner snap and velocity projection.** Dragging tracks the pointer 1:1 with no tiling overlays. On release, project the window center via **`position + 0.14 × velocity`** (estimated from recent ~80 ms motion samples) to the nearest of the output's 4 work-area corners and glide smoothly to rest using **`spatialDefault`** (`ω = 28 s⁻¹`, `ζ = 0.78`), settling in **`0 ms`** under **Reduce Motion**. Grabbing mid-glide cancels the spring immediately.
* **Edge tuck and peek.** Dragging a PiP window past the left or right outer output edge (or invoking **Tuck to Edge** from `Alt+Space` or keyboard shortcut) tucks the window off-screen leaving a visible **`28`-unit** rounded peek handle strip inside the work area with a directional chevron cue. Clicking the peek strip or invoking **Untuck from Edge** springs the window back to its corner (`0 ms` under **Reduce Motion**).
* **Keyboard and accessibility.** Provide non-drag routes in the `Alt+Space` client menu (**Move to Next Corner**, **Tuck to Edge** / **Untuck from Edge**) and compositor keybinds (`Super+Shift+P` to cycle corner, `Super+Shift+T` to toggle tuck). Participating native PiP apps expose keyboard- and AT-SPI-accessible controls (`Ctrl+Shift+P` in Watch, Play/Pause, Mute, Return to Full Window, and Close) and follow [Purposeful Lifetime](README.md#purposeful-lifetime).
* **Displays and work-area changes.** Recompute pinned corner and tucked edge coordinates cleanly on output resize, scale, rotation, or panel and dock exclusive-zone changes.

## Workspaces (Virtual Desktops)

**Start calm with one desk. Expand when work splits.** A fresh login begins with a single workspace (`Workspace 1`; a workspace is called **Workspace** and its number everywhere, until somebody names it) and zero workspace clutter in the top panel. When two or more workspaces exist (up to 8), a compact collapsible **Workspace Pill** appears in the panel.

### Calm default and dynamic expansion

* Reach a second workspace anytime via **✦ → New Workspace**, **Ctrl+Super+N**, **Ctrl+Super+Right** (which creates a trailing workspace at one desk or when advancing past a non-empty last desk up to 8), **Ctrl+Super+W**, **Ctrl+Super+Shift+Right**, or **Alt+Space → Move to Workspace → New Workspace**.
* Hide the top-panel **Workspace Pill** while only 1 workspace exists. Reveal it automatically at 2–8 workspaces, showing indicator dots (with an elongated active pill gliding on `spatialDefault`, `0 ms` under **Reduce Motion**) plus the active workspace name. On narrow outputs (`≤ 1152` logical units), collapse the label to `2/3`.
* Expose an accessible name following `"Workspaces, 2 of 3"` for default names and `"Workspaces, <Name> (<n> of <total>)"` for custom-named workspaces.

### Workspace popover

Clicking the **Workspace Pill** or pressing **Ctrl+Super+W** opens a compact Temporary-plane popover (`LMRadiusOverlay = 12`, max width `300`, `spatialDefault` reveal, `0 ms` under **Reduce Motion**) anchored below the pill and clamped inside the output:

* Lists every workspace with its ordinal chip, display name (or inline editable name field such as `Code`, `Design` or `Studio`), and window count badge (`2`, `Empty`).
* Offers inline rename (`F2` or the pencil control), **+ New Workspace** (disabled at 8), and a trailing non-destructive remove (`×`) button on workspaces whenever 2 or more exist.
* Supports full keyboard navigation: **Up** / **Down** move selection, **Return** switches/creates/commits rename, **F2** (or **R**) starts inline rename, **Delete** removes the highlighted workspace when 2+ exist, **1**–**8** jump directly, and **Escape** cancels rename first or dismisses the popover.
* Dismiss on outside click, anchor/output loss, or opening another panel popover. Respect Light, Dark and tinted appearances live.

### Zero-data-loss workspace removal

**Removing a workspace never closes or kills open windows.** Every window assigned to a removed workspace migrates cleanly to the adjacent surviving workspace (preferring the previous desk, otherwise the next desk). Intact tile groups stay tiled when the surviving workspace has no conflicting tiles on the same output; any conflicting group floats cleanly to its natural frames with reachable headers.

### Keyboard and window movement

| Input | Result |
| --- | --- |
| Ctrl+Super+Left / Ctrl+Super+Right | Switch to the previous / next workspace (no wrap; `Right` auto-creates a trailing desk at 1 desk or past a non-empty last desk, up to 8) |
| Ctrl+Super+1 .. 8 | Jump directly to workspace 1–8 |
| Ctrl+Super+N | Create a new workspace (up to 8) and switch to it |
| Ctrl+Super+W | Toggle the Workspace Popover |
| Ctrl+Super+Shift+Left / Ctrl+Super+Shift+Right | Move the focused window to the previous / next workspace (creating a trailing desk on `Right` up to 8) and follow it |
| Alt+Space → Move to Workspace | Open submenu with **Previous Workspace**, **Next Workspace** and **New Workspace** |

* **Automatic split unpairing.** Moving one member of a tiled group to another workspace automatically untiles that window to its natural floating frame so it lands cleanly on the destination desk while leaving remaining siblings valid and intact on the source workspace.
* **Alt+Tab and Dock scoping.** **Alt+Tab** lists windows on the active workspace. Dock running indicators and click-to-focus span all workspaces and jump to a window’s workspace when selected.

### Omnipresent Picture-in-Picture and session restore

* Always-on-top Picture-in-Picture surfaces (**Now Playing**, **Watch — Picture in Picture**, browser PiP) follow the user across workspaces by default (`visible_on_all_workspaces`). **Alt+Space → Pin to This Workspace** (or moving the PiP explicitly to another desk) pins it to a single workspace; **Show on All Workspaces** restores omnipresent tracking.
* When session restore is enabled, `desktop/session_restore.py` persists custom workspace names, the active workspace index and per-window workspace assignments across restarts/logins while leaving single-workspace default snapshots unchanged.

## Spatial Overview and trackpad gestures

**See the whole desk. Move work between desks without closing a thing.** **Super+Tab** and a three-finger swipe up open **Spatial Overview** for deliberate arrangement and cross-workspace search; **Alt+Tab** stays the rapid recency platter switcher for the active workspace.

### Spatial Overview

* **Entry and layout.** **Super+Tab** or a three-finger vertical swipe up spreads every non-minimized window (and clearly badged minimized windows) on the active workspace into a clean, non-overlapping spatial grid. Reveal and dismiss on **`spatialSlow`** (`ω = 24 s⁻¹`, `ζ = 0.82`), settling in **`0 ms`** under **Reduce Motion**. Exclude transient dialogs and omnipresent Picture-in-Picture mini-surfaces from the grid.
* **Tile-pair awareness.** Keep members of the same tiled group visually adjacent inside a shared subtle group container (`Tiled Group` / `Paired`) while rendering each window as its own card with app icon, title, and an individual `×` close button on hover or focus.
* **Workspace Strip.** Show a horizontal strip of live workspace pills at the top of Overview (`Workspace 1`, `Studio`, …, **`+ New Workspace`**, disabled at 8). Clicking a pill switches Overview to that desk while keeping Overview open. **Dragging a window card** (after a `6`-unit drag threshold) onto another workspace pill or **`+ New Workspace`** highlights the drop target and migrates that window cleanly, automatically unpairing split-screen siblings while leaving remaining siblings valid on the source workspace.
* **Workflow safeguards.** Never expose a **Close All** or **Clear All** control, and never bind a vertical flick or empty-space drop to close a window. Dropping outside a workspace pill cancels the drag cleanly without closing or moving the window.
* **Type-to-filter and keyboard navigation.** Typing any character immediately filters windows **across all workspaces** by window title or application name, displaying the source workspace badge on cross-desk matches (active-workspace matches appear first). **Arrow** keys, **Tab** and **Shift+Tab** navigate spatially. **Return** activates and focuses the highlighted window, switching workspaces automatically when it lives on another desk. **Delete** or **Ctrl+W** closes only the explicitly highlighted window when the search query is empty. **Escape** clears an active search query first, then cancels Overview and restores prior focus.
* **Maximized vs. full-screen.** Clearly badge full-screen windows (**`Full Screen`**) alongside **`Minimized`** and **`Tiled`** badges so users can identify and switch to or from full-screen apps without leaving Overview.
* **Appearance and accessibility.** Honor Light, Dark and tinted appearances live. Expose **`Spatial Overview`** and descriptive per-card names (title, application, workspace, tile/minimized/full-screen state) through AT-SPI and `LMAccessibleCollection`.

### Multi-finger trackpad gestures

| Input | Result |
| --- | --- |
| Three fingers up | Move one step from Desktop to the previous windows, then to Overview, then to All Apps. |
| Three fingers down | Move one step from All Apps to Overview, then to windows, then to Desktop. |
| Spread your thumb and three fingers | Start close together near the center of the touchpad and spread apart to show the desktop. |
| Pinch your thumb and three fingers together | From Show Desktop, restore the windows and their focus. From windows or Overview, open All Apps. Keep two-finger pinch for content zoom. |
| **Ctrl+Super+D** or secondary-click the Dock grid and choose **Show Desktop** | Reveal the desktop without minimizing windows. Repeat to restore their layout, stacking and focus. **Escape** also restores windows. |
| **Super** or **Super+Tab** | Open All Apps or Overview respectively. Keep **Super+D** for Dictation and **Super+A** for Assistant. |
| **Super+wheel** | Roll down for Desktop or up for All Apps. Reverse to return to windows. Treat consecutive detents in one direction within 400 ms as a single action. Leave touchpad scrolling alone. |
| 4-finger horizontal swipe | Track active and adjacent workspace scene trees **1:1** under the user's fingers (`swipe_update`), applying elastic rubber-band damping (capped at `0.18 × output width`) at the first and last desk boundaries. On `swipe_end`, commit to the adjacent workspace when not cancelled and displacement **`≥ 22%`** of output width OR aligned flick velocity **`≥ 550 units/s`**, settling on **`spatialSlow`** (`ω = 24 s⁻¹`, `ζ = 0.82`) preserving release velocity, or rebounding smoothly if cancelled or sub-threshold (`0 ms` under **Reduce Motion**). |

Track vertical travel after 8 units of slop when it exceeds 1.15 times horizontal travel. Preview the destination while fingers are down. Move the live windows, Overview or app tiles with the gesture. A pause holds the preview and reversing retraces it. Commit one step on release at 48 units, or after 12 units for a flick of at least 550 units per second. A 20% change in four-finger pinch scale counts as 48 units. Pulling back more than 8 units from peak travel cancels. Use the shared spatial spring for the desktop and window return. With **Reduce Motion**, keep the cue still and show the active color at the distance threshold.

Offer independent controls and short demonstrations in **Input Devices → Touchpad → Gestures**. Label pinch and spread **Thumb + 3 fingers**. Show a wider, angled thumb below three fingertips, including when Reduce Motion is on. Keep the directions stable with either scroll preference. Leave locked sessions, active grabs, inhibited shortcuts and ordinary application zoom alone.

**Acceptance.** With a tiled pair, move through all four levels in both directions, stop halfway, then reverse. Confirm the pair and its focus survive. Repeat with Escape, the Dock menu, keyboard and wheel. Disable one direction and verify the others still work. Check a short flick with Reduce Motion. On a compatible touchpad, spread your thumb and three fingers, pinch to restore the pair, then pinch again for All Apps. Run `bash desktop/overview-gestures-test` and `bash desktop/input-devices-ui-test`.

## Drag-to-tile from the Dock and All Apps

Start a split-screen workspace directly from the icon you already want to open without first launching a window and dragging its header.

* **Drag-out.** Drag any application icon away from the display's edge, out of the Dock (beyond the band where pins are reordered), or out of **All Apps** toward the left, right, top or bottom edge, a `32 × 32` output corner (**Quarters**), or an open vacant cell adjacent to an existing tiled window. Keep dragging along the Dock reserved for pinning and reordering. Beside a Dock at the left or right, the edge of the work area stands in for the display's edge.
* **Live snap preview and cancellation.** Preview the exact destination frame on the shared `Arrangements` layer using `spatialFast` (`0 ms` under **Reduce Motion**), labeled with the target position and partner window when joining a tile group. Returning to the Dock goes back to [pinning and reordering](README.md#dock-and-window-list), and dropping an app where it came from, dropping in neutral empty space, or pressing **Escape** cancels cleanly without launching the app.
* **Placement and automatic pairing.** Releasing over a valid snap zone focuses an existing eligible window of that app on the current workspace (or launches the app once if none is free) and places it directly into the target cell, joining complementary tiled windows into a live compositor tile group (`group_id > 0`) so shared-divider resizing and `Alt+Tab` group switching work immediately.
* **Keyboard and menu path.** Gestures are never the only path. Every Dock and **All Apps** context menu (plus **Alt+Left / Alt+Right** in **All Apps**) offers **Open on the Left Half**, **Open on the Right Half**, and **Open Beside (app)** whenever a complementary tiled window is open.

## Saved Tile Pairs ("App Pairs")

When 2 or 3 windows form an active tile group on the current workspace, save the layout and custom divider ratios as a reusable **Tile Pair** pinned to the Dock:

* **Pinning.** Secondary-click any grouped app in the Dock and choose **Pin Tile Pair to Dock: `<A> + <B>`**, or open **Spatial Overview** (**Super+Tab**) and click **Pin Pair** (or press **Ctrl+P**) in the group container header.
* **Persistence and artwork.** Save pairs in `$XDG_CONFIG_HOME/lumenstep/dock.json` under `"pairs"` (`id`, `name`, `layout`, `cuts`, `members`), backward-compatible with legacy lists and `"folders"`. Render each pinned pair in the Dock with the split-cell composite icon (`group_icon()`) reflecting the saved divider ratio, plus an accessible AT-SPI name such as `"Alpha Notes and Beta Canvas tile pair"`.
* **Management.** Secondary-click a pinned Tile Pair to **Open**, **Rename Tile Pair…**, **Move Left / Move Right**, or **Remove Tile Pair from Dock**.
* **One-click restore and minimum-size safety.** Clicking or pressing **Return** on a pinned Tile Pair raises and focuses the existing live group together when already open (`tile_focus`). Otherwise it reuses eligible ungrouped windows or launches missing member apps once, waits non-blockingly with a bounded timeout for their toplevels to map, validates client minimum sizes against the target cells, and snaps them into the exact saved layout and divider ratio as a compositor tile group. If a window's minimum size cannot fit or the display is too narrow for three columns, it opens floating with an accessible notice.

## Acceptance tests

| Exercise | Required result |
| --- | --- |
| Drag an unlaunched or closed app from the Dock and All Apps toward Left/Right/corner/vacant half, cancel one drag with `Escape`, place App A via keyboard `Open on the Left Half`, pair App B via drag-to-tile or `Open Beside (app)`, resize divider to `60/40`, pin the pair from Dock and Spatial Overview (`Pin Pair`), close both windows, re-open from Dock, attempt a too-wide minimum-size app, rename, test Reduce Motion and Light/Dark, and remove the pair | Drag preview tracks exact target frames on `spatialFast` (`0 ms` under Reduce Motion) and `Escape` cancels with zero launch. App A and App B form a live compositor tile group (`group_id > 0`, flush shared edge). Pinned Tile Pair appears with composite split-cell icon and AT-SPI name `"<A> and <B> tile pair"`, persists `60/40` cuts in `dock.json`, and relaunches both apps into the exact `60/40` tile group. Re-clicking raises the existing group without duplicate launches. Too-wide windows float gracefully with an accessible notice, rename and remove persist cleanly, and `dock.json` stays backward-compatible. |
| Open 4 windows across 2 workspaces (a tiled pair on Workspace 1, a full-screen and normal window on Workspace 2); trigger 3-finger swipe up/down, open Spatial Overview with `Super+Tab`, filter cross-workspace with type-to-filter, unwind with `Escape`, activate Workspace 2's full-screen window with `Return`, drag a tiled card onto Workspace 2 and `+ New Workspace`, attempt an upward flick/empty-space drop, and drive sub-threshold, boundary, full, flick and Reduce Motion 4-finger horizontal swipes (`native` and `xwayland`) | 3-finger swipe up opens Overview showing paired tiles grouped together; swipe down closes restoring prior focus. Typing filters across desks with workspace and `Full Screen` badges; first `Escape` clears query and `Return` switches desks to focus the match. Dragging a tiled card migrates and unpairs it cleanly while keeping its sibling tiled. No Close All button exists and upward/empty drops never close windows. 4-finger swipes track 1:1, rubber-band at boundaries, rebound under 22%, commit on ≥ 22% or ≥ 550 units/s flick via `spatialSlow`, and settle in 0 ms under Reduce Motion. |
| Map a PiP window (Watch PiP, Now Playing or browser PiP), perform a slow short drag, a fast fling past midpoint, drag past an outer horizontal edge and click the peek handle, cycle corners and tuck via keyboard, resize the output and repeat under Reduce Motion | Opens at the bottom-trailing corner with a 16-unit work-area margin, `always-on-top` and 12-unit rounding on all four corners. Velocity projection (`position + 0.14 × velocity`) snaps cleanly to the projected corner on `spatialDefault`. Over-drag leaves a 28-unit rounded peek strip and clicking or untucking restores the corner. Keyboard routes work without dragging, resize recomputes margins cleanly, and Reduce Motion settles in 0 ms |
| Start with 1 workspace, create Workspace 2 via `✦ → New Workspace` or `Ctrl+Super+N`, switch with `Ctrl+Super+Left/Right/1/2`, rename to `Studio`, move one half of a tiled pair across desks, switch desks with a PiP window open, remove occupied `Studio`, restore session, and repeat under Reduce Motion with AT-SPI | Pill is hidden at 1 desk and appears at 2–8 desks with `"Workspaces, 2 of 3"` AT-SPI label. Switching and renaming work via pointer and keyboard and survive theme reload. Moving one tiled window untiles it cleanly while leaving siblings valid. PiP follows across desks unless pinned. Removing an occupied desk migrates every window to the neighbor with zero windows closed. Session restore round-trips names, active desk and window assignments. Reduce Motion settles in 0 ms |
| Use a native header, compositor frame and a client-owned GTK or Qt header in both session modes. Repeat with a managed XWayland client in mixed mode | Keyboard and header drags agree. Client chrome stays intact. A single click still maximizes and Alt+Arrow reaches the app. |
| Cross a monitor seam quickly, then dwell. Visit the top, a corner and a disabled target. Cancel before placement, then after placing one member | Rapid crossing is free. Preview and final edges match. The first Escape restores the move and the second scenario keeps the tile. |
| Use 1,001 units, 125% scale, a reserved panel and conflicting minima. Change a minimum while the palette is open | No seams, overlap, clipped controls, silent eviction or stale placement. |
| Pair Mail and Files, fill a third cell in a three-column layout, resize by pointer and keyboard, then undo. Repeat with Open Beside | Shared edges move once per frame. Undo restores the prior split. Open Beside offers no extra chooser. |
| Place Contacts and Files at 60/40 on a 1280 × 800 display. Tap Search in Files, let the compact Dock appear, rotate to portrait and back, then dismiss the keyboard. Run `bash desktop/tile-keyboard-test` | Search keeps focus. The headers stay aligned and the tiles keep their widths when only height runs short. The same pair returns to the requested ratio as room returns. In portrait the divider gives both windows their minimum width when possible. |
| Switch into a group, minimize one member, close another, unplug and reconnect after manually moving a survivor | No mass close, resurrected window or overwritten user move. Only untouched eligible members return. |
| Repeat with keyboard alone, a screen reader, dark appearance, RTL, large text and reduced motion | Each cell has a meaningful name and state. No clipped choices, focus loss, travel under reduced motion or pointer lag. |
