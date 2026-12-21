# LumenStep Human Interface Guidelines

**Version 1.10 · Native Wayland desktop · Design standard**

Open two drafts in Mail. Minimize one, switch to Editor, then come back tomorrow on a smaller screen. You should recognize the same draft by name, find the insertion point where you left it and know whether anything was sent. A desktop earns trust in that sequence.

This is the target for new and existing native apps, the compositor and both shell renderers. **It describes what to build.** Today's [desktop guide](../../README.md) describes what ships. Adoption is ongoing for the shared window list, clipboard history, app scrolling, desktop power commands and recovery requirements. Version 1.10 defines [window tiling and groups](tiling.md). Version 1.9 specifies [interruptible motion](#motion-has-a-destination) for shared controls. Version 1.8 defines [how apps protect work](safety.md) through mistakes, outages and conflicting edits. The HIG defines the experience that the toolkit and developer tools must support. Current APIs and templates can change. HIG version numbers are independent of package releases.

[Principles and motion](#1-principles-and-motion) · [Window controls](#2-window-controls) · [Window tiling](tiling.md) · [Workspaces](tiling.md#workspaces-virtual-desktops) · [Dialogs](#3-dialogs-and-feedback) · [Shell](#4-shell-and-compatibility) · [Layouts](#5-app-layouts) · [Continuity](#6-save-and-resume) · [Type and symbols](#7-type-icons-and-cursors) · [Input](#8-input-and-accessibility) · [Tokens](#9-design-tokens) · [Acceptance](#acceptance-tests)

**Native app chapters**

* [Native app architecture and quality](native-apps.md) · [LumenKit](native-apps.md#what-lumenkit-must-provide) · [ProjectCenter](native-apps.md#what-projectcenter-must-make-easy) · [Quality tiers](native-apps.md#quality-tiers) · [Performance checks](native-apps.md#performance-checks)
* [LumenStep Actions](actions.md) · [Selection services](actions.md#selection-services) · [Optional intelligence](actions.md#optional-intelligence) · [Open Beside](#open-beside) · [Wide windows](#wide-windows) · [Device continuity](workflows.md#continue-on-another-device)

* [Controls and navigation](controls.md) · [Forms](controls.md#forms-and-records) · [Collection selection](controls.md#collection-selection) · [Tabs](controls.md#tabs-and-navigation) · [Conversations](controls.md#live-conversations-and-feeds) · [Media](controls.md#playback-and-precision-editing)
* [Protect the work](safety.md) · [Undo](safety.md#undo-and-redo) · [Trash](safety.md#trash-and-permanent-loss) · [Version history](safety.md#version-history) · [Offline edits](safety.md#working-through-an-outage) · [Retries](safety.md#respect-the-service)
* [Shared workflows](workflows.md) · [Jobs and retries](workflows.md#jobs-and-partial-completion) · [File commands](workflows.md#open-save-and-export) · [Print](workflows.md#print) · [Permissions](workflows.md#accounts-and-permissions) · [Outbox](workflows.md#outbox-and-delivery)

**Interaction reference** · [Close and Quit](#purposeful-lifetime) · [Activities](#activities) · [Notifications](#desktop-notifications) · [History and grouping](#notification-history) · [Defaults](#defaults-and-remembered-choices) · [Stable feedback](#feedback-must-never-move-the-work) · [Other toolkits](#making-other-apps-feel-at-home) · [System menu](#global-commands) · [Login and power](#sign-in-lock-and-leave) · [Selection and right-click](#text-selection) · [Clipboard](#copy-cut-and-paste) · [Clipboard history](#clipboard-history) · [Voice dictation](#on-device-voice-dictation) · [Drag and drop](#drag-and-drop) · [Scrolling](#scrolling)

## 1. Principles and motion

1. **Make it safe to change your mind, and protect momentum.** Show the document, mailbox or selection in the header. Give every change [a way back](safety.md#a-way-back). Never interrupt the user to confirm an action the system can durably preserve or undo. Where reversal is impossible, show the exact consequence before committing. Preserve work through outages.
2. **Keep a place for every window.** Moving, minimizing, filtering and resizing preserve identity, selection and scroll position. Closing an app's window or quitting preserves unfinished work and brings it back next time; explicitly closing an individual tab retires that document from the workspace. [Keep an app open only while it has a window or work to do](#purposeful-lifetime).
3. **Put authority in one place.** The app owns the command and its enabled state. The shell owns window placement. A menu, shortcut and toolbar button reach the same action.
4. **Show the consequence at the source.** Keep the work stationary when feedback appears or disappears. A pressed control responds immediately. A failed save stays beside the document. A background event earns a notification only when someone needs to know.
5. **Give the work the most space.** Keep surfaces quiet, spend color on decisions and let content keep its own colors. Core views have no unsolicited assistant, generated summary, prompt field or suggestion feed. [Intelligence is optional](actions.md#optional-intelligence) and runs only on explicit request.

### Light, depth and color

Measure in logical units at 1× unless specified. Use a continuous work surface with a single rule between regions. No inset bevels, title gradients, wallpaper blur behind text or cards around every row. Use at most one filled primary action per task. A reading or editing view usually needs none.

| Plane | Material | Separation |
| --- | --- | --- |
| Work | Opaque canvas, window, header and sidebar | 1 unit rule, no inner shadow |
| Window | Opaque, 12 radius floating, square at tiled or maximized edges | Active shadow 0/8/24, inactive 0/2/8 |
| Shell | Header color at 96% over wallpaper, dock radius 16 | One outer rule. Use opaque paint over other windows or with reduced transparency |
| Temporary | Opaque raised surface, radius 12 | Shadow 0/12/32. Only a blocking decision dims its owner |

Shadow numbers are x/y/blur. Paint controls in semantic roles from [tokens.json](tokens.json). Use **ink** for work, **secondary** for metadata, **outline** for necessary boundaries and **rule** only for decorative separation. Pair success, warning and danger with a mark and words. Reserve danger for irreversible consequences and errors. Close is neutral.

Follow System Settings live, including scheduled changes. Default accent is cobalt `#4263EB`. Tint is off by default. With tint enabled, mix the seed into window, sidebar and header once at 6% light or 10% dark. Panel and dock inherit the resulting header. Leave canvas, raised surfaces, media, document paint and status colors alone. Paint selection with 14% light or 22% dark seed over the actual base plus an accent leading stroke. Keep the label in ink. In an inactive window, substitute secondary for the seed and omit the stroke.

Mix encoded sRGB channels as `round(base × (1 − fraction) + source × fraction)`, halves up. Use the base again for each trial. Resolve contrast in this order, without changing the stored seed.

1. Start fill and accentText at the seed for a custom accent. For cobalt start at the listed values. Darken fill toward black in one percentage point steps until white passes 4.5:1. Add an outline if the fill contrasts less than 3:1 with the surrounding surface.
2. Compose the actual background first, including tint and selection. For a selected row, keep the stroke and replace the selection wash with the hover or pressed wash during interaction. Never stack washes.
3. For every foreground that fails, including secondary and status text, mix the original foreground toward black in light mode or white in dark, one percentage point at a time. Stop at the first passing value. Require 4.5:1 for text and accentText (links, focus and selection strokes), 3:1 for necessary outlines. If the endpoint fails, use the opposite endpoint. Use the unrounded ratio. On arbitrary imagery, put controls on an opaque raised plate.

### Motion has a destination

Drive motion with physics rather than fixed durations. **Separate spatial motion from visual effects:**

* **Spatial springs** move position, size, scale and corner radius. They use a controlled underdamped ratio (`ζ ≈ 0.72–0.82`) so controls, panes and surfaces carry real momentum, settle smoothly without jarring stops and reverse seamlessly mid-flight.
* **Effects springs** animate opacity, ink washes, tints and focus rings. They are strictly critically damped (`ζ = 1.0`) so color and alpha never overshoot or flicker.

| Role | Spring token | ω (s⁻¹) | Damping (ζ) | What moves |
| --- | --- | ---: | ---: | --- |
| Micro spatial | `spatialFast` | 38 | 0.72 | Press compression, corner-radius morph, switch thumb, segment mark |
| Standard spatial | `spatialDefault` | 28 | 0.78 | Popover, toast, sheet reveal, pane reorder, value recall |
| Expansive spatial | `spatialSlow` | 24 | 0.82 | Full-view mode exchange, minimize, maximize/restore, window tiling |
| Micro effects | `effectsFast` | 48 | 1.00 | Hover wash (6%), press wash (12%), focus ring, copy pulse |
| Standard effects | `effectsDefault` | 30 | 1.00 | Window focus tint, scrim dim, crossfade |

Draw the first response on the next frame. Update hit testing and command state immediately. Never delay the operation until motion ends. Use monotonic elapsed time. Retain instantaneous position and velocity on interruption instead of snapping or restarting a timer. Drag, scroll, resize, pinch, typing and focus follow input directly. With reduced motion or animations disabled, settle immediately to the destination with zero overshoot and keep the end-state marks.

#### One action, one moving detail

The resting composition must work with all motion turned off. Give the work the largest uninterrupted surface. Group related controls by alignment, whitespace and a short heading. Reserve an enclosing panel for something that can move, overlap, or scroll independently. A grid of identical bordered panels hides which part of the window matters.

* **Press.** Respond where the pointer or keyboard focus already is. Animate the wash and compress a small symbol or key face by 6% around its center. Keep labels, focus rings and hit rectangles fixed. On release settle the symbol, even when the pointer left and the command was canceled. A repeated input replaces the pending destination.
* **Symbols.** Articulate one internal vector detail inside a stationary target without changing its frame, hit rectangle or neighboring spacing. Drive **stateful symbols** along their `spatialFast` (`0 ↔ 1`) state trajectory whenever a menu or popover is latched open, a pane is revealed, a favorite or pin is active, or a window toggles between Maximize and Restore—crossing opposing tuning sliders along their tracks (`LMIconSliders`), blooming an overflow ellipsis into the four-point Lumen star (`LMIconEllipsis`), turning the panel system star (`✦`) by 90°, flipping a disclosure chevron (`LMIconChevronDown`), sliding a pane divider (`LMIconSidebarTrailing`), or inverting Maximize corner brackets into Restore—retaining instantaneous position and velocity on mid-flight reversal. Reserve **momentary symbols** for completed one-shot actions: `LMIconRefresh` completes one spring-settled revolution, `LMIconCopy` morphs briefly into a confirmation check before returning, a newly favorited star snaps through one 72° point pitch, and panel notification, clipboard or capture indicators give a damped impulse on arrival or activation. Under **Reduce motion**, step stateful symbols directly to their `0` or `1` resting geometry on the next paint with zero overshoot and suppress momentary revolutions, pendulum swings and decorative impulses while keeping confirmation marks legible.
* **Switch.** Commit once per activation, including Space and accessibility press. The thumb travels on `spatialFast`, stretches slightly along the track with velocity or press while staying inside the capsule, and interpolates track color clamped to `[0, 1]`. An initially loaded value appears at rest. Reversing a moving switch carries both position and velocity into the new trajectory. Never queue toggles.
* **Navigation.** Set the new row wash, selected state, focus and commands immediately. In `LMRowList`, move a single leading-edge mark with `spatialDefault` while keeping row text stationary. A new destination interrupts the mark with velocity preserved. A newly displayed or reflowed list starts at rest.
* **Working modes.** Keep the subject of the task anchored. Stretch a filled selection mark beneath stationary labels. The edge facing the new mode leads. The other edge catches up as the keys land. Reveal tools at their full type size from the edge they occupy while neighboring controls make room. Move the actual controls on one [LumenKit transition](../../kit/README.md#change-layout-as-one-action). Use the 220 ms mode preset for a change of working tools and 180 ms for a single pane. Apps supply endpoints and edge. Independent timers or staggered entrances make targets arrive at different times.
* **Interruption.** Reversing a mode change halfway returns the hit targets along the same path in 110 ms. The decorative mark keeps its instantaneous velocity and settles within 220 ms of the reversal. Repeating the current destination does nothing. Retire outgoing commands immediately, move focus to the corresponding surviving control, and accept input throughout. First presentation and resize go directly to the current layout. If both sets cannot fit, keep a single usable set at full size.
* **Results.** Commit and announce the exact answer immediately. Let it settle once, without rolling digits, scaling type or animating intermediate values. Direct editing interrupts the travel. A physical key with a visible equivalent briefly presses that same face. Never synthesize another command.
* **Resize.** Keep the grip coupled 1:1 to the pointer during interactive drags and resizes. For discrete maximize, restore, and tiling placements, issue one target configure immediately while animating composited presentation bounds and corner radius (`12 ↔ 0`) with `spatialSlow` and snapshot crossfade with `effectsDefault`. Cancel the animation immediately if a pointer grab starts and settle in 0 ms under Reduce Motion. When a preferred pane folds away, avoid briefly expanding the remaining controls only to collapse them again on the same drag. Preserve the focused command, selection and explicit pane preference.
* **Reduce motion.** Show each destination on the next paint. Keep the mark, thumb position, focus, checked state and changed value legible. Suppress coasting, compression, decorative sweeps and automatic replay. A directly operated slider still tracks the pointer. A developer preview may slow only its own sample.

**Selection mark.** Evaluate the two horizontal edges independently with `LMSpringSpec`: the advancing edge uses `ω = 46 s⁻¹`, `ζ = 0.82` and settles organically while the following edge uses `ω = 30 s⁻¹`, `ζ = 1.0` to catch up without a hard time cutoff. Swap the rates on reversal, retain each edge’s position and velocity, and keep the mark within its track. Labels and actual input bounds never stretch with the mark.

**Spring calculation.** Evaluate `LMSpringSpec` (`omega`, `damping`) analytically from monotonic elapsed seconds `t` against destination `d`, retaining displacement `x₀ − d` and velocity `v₀` across reversals. Clamp only hit-test rectangles so an underdamped visual overshoot never shifts an interactive target. Use the shared [LumenKit implementation](../../kit/LumenMotion.h) and inspect it in Controls → Motion. Never advance by a fixed distance per frame.

**Rejected** — A fully tinted canvas shifts the apparent color of the work. Fixed-duration easing curves stutter when interrupted mid-flight. Excessively bouncy springs (`ζ < 0.65`) make desktop controls feel toy-like; calibrated underdamping (`0.72–0.82`) gives physical weight without losing precision.

## 2. Window controls

**Retire the traffic lights.** Anchor the leading edge with a quiet `26 × 26` tonal monochrome app chip (`rx = 8` tightening to `5` on press) inside a `32 × 32` target, followed by the title or horizontal tabs. Clicking the chip opens the document menu when the window provides one, or the window menu otherwise. Group the two reversible size commands (`Minimize` and `Maximize`) in a quiet tonal capsule at the trailing edge, leave a deliberate 12-unit physical anti-slip safety gap with a subtle vertical tick, and place `Close` alone in its own tonal circle at the far trailing corner. A slip while aiming for Minimize or Maximize lands in the gap or changes size, never closes a draft. Keep glyphs visible without hover, color or motion.

![Measured window headers in light and dark. A tonal monochrome app chip anchors the leading edge before the title, Minimize and Maximize sit in a connected tonal capsule on the right, a 12-unit safety gap separates them, and Close stands alone at the far corner. The same named windows are available from the dock.](windows.svg)

### One row, trailing cluster

Use logical units measured from the top leading corner. Mirror placement for RTL. Keep glyph geometry unchanged. At default scale the header is 48 high. Place the app menu chip target at `[8,40)` (`26×26` tonal squircle at `[11,37)`, `rx = 8` tightening to `5` on press with 6% glyph compression; accent tonal fill and stroke when active, neutral ink fill and secondary stroke when inactive). Built-in LumenStep apps draw their tonal monochrome vector glyph inside the chip; third-party SSD windows prefer an installed `*-symbolic` vector icon tinted to the chip ink (`16×16`), otherwise inset their supplied icon (`18×18`, `rx = 4.5`) in full color when active and softly desaturated (`35%` saturation, `82%` opacity) when inactive, and fall back to a 1-letter tonal monogram (`Inter Bold 13.5px`) when no icon exists. Start the title or tab strip at 48 (`LMSizeHeaderInset + LMSizeTarget + LMSpace2`). When an integrated horizontal tab strip is visible, keep the app chip anchored ahead of the first tab with a subtle `1×14` vertical separator tick at `43` (`width−44` in RTL); clean tabs inset their label by `12` (`LMSpace3`) and dirty tabs reserve `20` (`LMSpace5`) for the dot. At the trailing edge (8 outer inset), place `Close` at `[width−40,width−8)` (`30×30` tonal circle tightening from `15` at rest to `10` on hover and `6` on press with danger wash and glyph). Leave a 12-unit anti-slip safety gap (`[width−52,width−40)`) with a centered `1×12` rule tick. Group `Minimize` (`[width−116,width−84)`) and `Maximize` (`[width−84,width−52)`) in a connected tonal capsule (`31×30` endcaps with a 2-unit inner seam, `15`-unit outer corners and `4`-unit inner corners tightening to `7` on press). Keep a continuous 48-unit drag area before the trailing control cluster (`164` total trailing reservation for integrated strips and tools). When maximized, extend the app chip and all three trailing controls upward to the screen edge and extend `Close` and the app chip horizontally to their outer corners. Disable unavailable actions in place while keeping the capsule visually whole. With larger targets, recompute positions from the same insets and gaps. A sheet has no window controls. Every built-in LumenStep app uses this 48-unit unified header.

| Command | Path in a 20 × 20 box, 1.75 round stroke | Result |
| --- | --- | --- |
| Minimize | `M5 7 L10 12 L15 7 M4 16 H16` | Lower to the line under its app in the dock |
| Maximize | `M4 9 V4 H9 M11 16 H16 V11` | Fill work area, leaving panel and dock reservations intact |
| Restore | `M9 4 V9 H4 M16 11 H11 V16` | Return to last normal frame |
| Close | `M5 5 L15 15 M15 5 L5 15` | Request a normal close of this whole window |

### Titles identify, tabs select

Show the active object as a plain, draggable label. Give it no disclosure arrow, button state, underline or tab stop. Use the app name when no object exists. Mark dirty documents with a solid 6-unit dot and expose “Modified” to assistive technology. Preserve the extension when shortening a filename in the middle. Expose the full name to assistive technology and on hover. A primary click focuses the window and leaves editing focus intact. Drag the name or empty header to move. Double-click either to maximize or restore.

* Secondary-click a document name for commands on that document, such as Save a Copy or Version History. Reuse File commands and their validation. When the app has no document actions, use the ordinary window menu.
* Secondary-click empty header space or press Alt+Space for window management. End with a cooperative Close. Keep Force Quit in the unresponsive-window review and Activity Monitor. Keep sibling windows in the Dock and Window menu. Alt+Tab switches across apps.
* Put horizontal [tabs](controls.md#tabs-and-navigation) in the title's place. Show the selected name once. Keep the window's accessible title current even when the visual caption is hidden. Restore the caption as soon as the strip goes away. Respect a vertical strip and never duplicate it across the top.

Place app tools after the title, leaving a continuous 48-unit drag region. Move low-priority tools to an overflow menu before shortening the title. At the narrowest size move tools to the next row, keeping the drag region. A button acts only on release inside the pressed target. Dragging out cancels. A window control on an inactive window accepts the first click. Never turn a drag into a button click. Hovering over Maximize or Restore reveals [Arrange Windows…](tiling.md). Secondary-click that control for immediate placement choices. Include the same command in the window menu. A click still toggles maximize.

The key window uses strong ink and the active shadow. Mix 7% accent into the native header surface and 24% into its one-unit lower rule. On loss of keyboard focus, return to the neutral surface, secondary ink and lighter shadow. Interpolate from the visible value over 140 ms (`windowFocus`, direct), instantly under Reduce Motion. The compositor owns keyboard focus across processes. Preserve the selected tab in both windows. Keep content fully readable. Keyboard focus adds a distinct 2-unit ring with a 2-unit gap. A hovered Close shows the danger glyph on a soft danger wash. For other controls use the ink wash. For a filled primary button darken the fill with black at the same wash fractions. A disabled control has 46% ink, no hover and no activation. Put any explanation in a separate full-contrast label.

Implement the row once per window. Share measurements between [LumenHeader](../../desktop/LumenHeader.m), [compositor artwork](../../desktop/decorations.py) and [labwc rules](../../desktop/config/rc.xml). Reserve header space in app layouts and route header hit tests around real controls. Keep the caption and drag region out of app drawing. See [frame ownership](#frame-and-menu-ownership).

**Rejected** — A monochrome cluster of three keeps Close one bad click from Minimize. Hover-only traffic lights hide the action at rest. A disclosure arrow and a focus underline made one title look like a selected tab above the actual selected tab.

### The desktop background

A primary or middle click on empty wallpaper opens nothing. Secondary click offers **Desktop & Dock…**, **Appearance…**, **Displays…**, a separator and **System Settings…**. Open the requested page directly in the current session. Escape cancels. Use the compositor's rounded menu treatment on the clicked output. Leave app surfaces, Dock and panel gestures alone. Keep compositor maintenance and session exit out of this menu. Use the system menu for reviewed session actions.

## 3. Dialogs and feedback

Use the smallest scope that can resolve the task. Route non-blocking updates by [what changed](#feedback-must-never-move-the-work). Use the shared [file and print panels](workflows.md#open-save-and-export) and [account handoff](workflows.md#accounts-and-permissions).

| Situation | Required surface | Example |
| --- | --- | --- |
| A reversible choice belongs to one visible control | Popover tied to that control | Zoom level, sort order, filter |
| A task needs prolonged editing or comparison with other windows | Independent, modeless window | Compose, app Settings |
| A single window needs an answer before it can proceed | Sheet attached immediately below its header | Save As, discard changes, review a misleading Mail link |
| No usable parent exists and the entire operation must wait | One detached modal owned by the requesting app or shell | Logout confirmation, startup recovery that cannot continue |

**Sheet.** Center on the owner, flush with the bottom of the header, square at the join. Clip the entrance there. Use an in-window overlay above content without moving the document or changing its scroll offset. Never center a floating alert over the page. Width is the lesser of 440 and owner width minus 32, or 720 capped the same way for file panels. Leave 16 below. Scroll the body if needed, keeping actions reachable. Dim owner content with black at 18% light or 40% dark. Block owner edits, tab changes and conflicting menu actions. Moving or minimizing carries the sheet. Other windows remain live.

**Decision behavior.** Present a blocking surface only at a genuine point of no return—when an action has an irreversible external or destructive consequence (such as discarding edits on an explicitly closed tab, permanent deletion bypassing Trash, overwriting an externally modified file, stopping an unresumable job, or closing when local recovery storage itself fails). Never block window close, app quit or session exit to ask about drafts or resumable sessions that can be preserved safely. One blocking surface per owner. Replace its body for the next step and provide Back. Revalidate queued requests against the original object. Name the object and consequence in the question. Label each action with a verb. Place destructive action at the leading edge, Cancel and the safe primary action at the trailing edge. Stack full-width in reading order if they cannot fit. Return activates the safe default outside multiline text and IME composition. For discard-only or external launch decisions default to Cancel. Never bind a destructive default. Escape and owner Close cancel the pending request. Outside clicks do nothing. Trap Tab inside, announce the title, focus the first required field or safe default, and return focus to the invoker on dismissal. Cancel any pending callback on owner destruction. Display previews revert after 15 seconds, cancellation or owner loss.

**Detached modal.** Center once on the initiating output. Block only the affected operation's scope. Never take a desktop-wide input grab from an app. Authentication and portal pickers belong to their service. Parent them when possible and do not draw a second imitation sheet.

**Popover.** Prefer below the anchor with a 4-unit gap. Flip above, then slide within the work area. Cap width at 320 or available width minus 16, whichever is smaller. Escape, anchor loss and outside press dismiss without committing pending changes. Restore focus on Escape. Outside press must not activate a covered destructive control.

**Rejected** — An app-wide alert for every decision prevents checking another message while deciding what to do with this one.

### Feedback must never move the work

**Opening, updating, dismissing or expiring a notice must cause zero layout shift.** The control under the pointer stays there. Keep the caret, selection, scroll anchor, pane bounds and window size unchanged. This applies from the first frame, including launch, reconnect and session restore. Never insert a temporary row above the content, even with a smooth transition.

Choose the surface by what changed. A change to the work itself can move content. Archiving removes a row. The confirmation that follows must move nothing.

| What happened | Where it belongs | Lifetime |
| --- | --- | --- |
| An existing condition is still true | Count, label or status mark on the affected object | As long as true |
| An operation needs attention while work can continue | Persistent status at its source, with a named action to review or retry | Until resolved |
| A foreground action succeeded and the result needs confirmation | One bottom-center overlay when the change would otherwise be easy to miss | 4 seconds of unpaused time |
| A new background event matters outside this window | One [system notification](#desktop-notifications) | Shell policy |
| A window cannot proceed without a decision | Sheet attached to that window | Until answered |

**Mail is the reference case.** Opening Mail with a saved, unsent draft produces no announcement. Show the count on the existing **Unsent Drafts** row under **On this computer**. At zero, leave the row in place and hide only the number. Reserve the trailing count column, cap the visual value at 99+ and expose the exact count in the accessible name. In compact Mail keep the count beside the same folder in Folders. Opening the row lists the drafts. Never replay “You have 1 unsent draft” on launch or focus, even as a toast.

A **failed send** follows [Outbox and delivery](workflows.md#outbox-and-delivery). Keep the message, mark it “Send failed” in its row and expose Review from the composer. If delivery is uncertain, say so and let the user check Sent before retrying. A sync problem stays on its account with a Retry action. Use an existing status area or a fixed-size indicator with keyboard-accessible details. Provide the full reason in text. Announce a new failure once. Never let a later success hide an unresolved failure. Do not reserve a blank window-wide strip for occasional notices.

**Toast.** Draw in the window overlay layer, outside layout and scroll containers. Center it 16 units above the bottom content edge with 16 side margins and a maximum width of 360. Use the [140 ms entrance and 120 ms dismissal](#motion-has-a-destination). Coalesce related updates. Never stack toasts or replay a backlog. Pause the timer while hovered, while the toast contains focus or while the owner is inactive. Announce politely without taking focus. Never put a new action under a stationary pointer. A press and release must start and end on the same visible action. Never pass a click through an opaque toast to a hidden control. Keep the caret, focus and any sheet unobstructed. If there is no safe space, omit the toast and keep the result available at its source.

For “3 messages archived” offer [Undo](safety.md#undo-and-redo) in the toast and keep Undo in Edit after expiry. A missed toast must cost nothing. Never time out an error, required action or sole recovery path. Suppress duplicate system notifications for foreground actions.

**Rejected** — A timed banner can disappear before someone reads it and move the next click to another target. Extending the timer leaves both problems intact.

## 4. Shell and compatibility

[Screen capture](capture.md) covers Print Screen, area and window selection, recording indicators and recovery.

### Global commands

Keep a **36-unit panel per output**. All panels follow keyboard focus. The leading star is permanent. **Replace the LumenStep label with the focused app's display name.** Show it once, in bold. Use the app identity, never the document title. The name changes on activation, not pointer movement. Keep it stable while a menu, picker or app sheet borrows focus.

| Focus | Leading panel | Hit targets |
| --- | --- | --- |
| Desktop, no app | ✦ **LumenStep** | One system menu button |
| Mail | ✦ **Mail** · File · Edit · Message · Window | Star opens the system menu. Mail opens Reading Settings…, Accounts… and Quit Mail |
| Files | ✦ **Files** · File · Edit · View · Go · Window | Star opens the system menu. Files opens Quit Files |
| App without a usable app menu | ✦ **Example** · File · Edit · View | Star and name form one system menu button. Keep any remaining exports. Drop a disabled name placeholder |
| App without exports | ✦ **Firefox** | Star and name open the system menu. App commands stay in the client |

Apply this rule in [AppKit](../../desktop/native_panel.py) and [GTK](../../desktop/shell.py). Expose “LumenStep system menu” and the separate app menu to assistive technology when both exist. Keep the star reachable with Super+F10. Never accept app-provided power or session commands in the system menu.

Follow the menus with flexible space, tray overflow, device indicators, clock and notification access. On narrow outputs move whole trailing menus into More, then fold status items into one status menu. Keep every command reachable.

Native order is **App · File · Edit · View · domain menus · Window · Help**. Omit empty groups. App holds About, Settings… and Quit. Use the object vocabulary of the app, such as Message and Mailbox. Window includes Minimize, Maximize or Restore, Full Screen and the window list. Put shortcuts in their own column. Show checks for persistent choices, disable unavailable actions in place and use an ellipsis only when more input is required. “Save” stays “Save” even if the first save will need a name.

Build one `NSMenu` command tree with target/action, responder-chain routing and validation. Reuse it for the toolbar and shortcuts. The panel renders the focused surface's commands. A single enabled Quit command is enough for a separate app menu. A panel popup borrows focus without changing its command owner. Starting Alt+Tab closes the popup and its submenus. Releasing Alt updates the panel to the chosen window. Escape keeps the original window and leaves the menu closed. On a real focus change, discard the old menu and cancel outstanding actions. Revalidate at dispatch. A disconnected bridge must never send a command to the previous window.

**Super+/** opens [LumenStep Actions](actions.md). Use the same validated command tree for searchable commands and shortcut discovery. Offer typed selection services only for an explicit invocation. Keep All Apps dedicated to applications.

**Rejected** — A fixed LumenStep wordmark beside every app name repeats the desktop identity. A menu row in every native window consumes a line of the document and duplicates the panel. Keep a local version for loss of service.

### Purposeful Lifetime

**Close the last window and the app exits unless it still has work you asked it to do.** Close Calculator and it’s gone. Close Listen halfway through a song and the music keeps playing. Press Pause in [Activities](#activities) and Listen exits. Never ask “Keep running in the background?”

| Intent | Required result |
| --- | --- |
| Minimize | Keep the window, its state and its place in the window list. A minimized window still counts |
| Close Tab · Ctrl+W or tab Close | Retire the current tab from the workspace (in single-surface utilities without tabs, close the window). Prompt only when closing the last view of an unsaved document that Auto Save has not written |
| Close Window · Ctrl+Shift+W, Alt+F4 or header Close | Put the window away. Closing the app's last window—or any draft composer, record/event editor or non-destructive viewer—flushes unfinished drafts and workspace state silently and closes with no prompt, restoring everything on next open. Prompt only if retiring one of multiple live document windows would drop unique unsaved tabs from the surviving workspace, or if local draft storage fails |
| Quit · Ctrl+Q, app menu or dock Quit | End the entire app session, including its active work. Flush and preserve open windows, tabs and unfinished drafts silently; handle active job interruption below |

**Session shutdown.** Handle an orderly termination request through the normal Quit path on the main thread. Finish dispatching the current action before tearing down its window. Test a shutdown request during Save, then reopen. A confirmed edit must appear exactly once. An interrupted edit must remain recoverable.

**Count independent windows.** Include documents, composers, standalone Settings and a user-opened Activity window. Exclude sheets, attached inspectors, menus and hidden toolkit windows. Finish a tab move or window replacement before counting. First apply the [save and discard rules](#app-responsibilities). Cancel or a failed save keeps the original view and focus. Automatic exit after Close never runs a second Quit review or restores a deliberately closed view.

After closing the focused window, transfer focus and the [global menu](#global-commands) to the most recent eligible window on this workspace. Leave minimized windows down. With none, show **✦ LumenStep**. Closing an inactive window preserves focus. A windowless app never owns the menu or an Alt+Tab entry.

**Work that can continue**

| Case | After the last window closes |
| --- | --- |
| Editor, Preview, Contacts, Calendar, Settings or an idle project | Flush workspace state and unfinished drafts silently, then exit. Restore on next open |
| Resumable terminal session | Keep running local PTY sessions alive quietly in the session server so they can be resumed later. Prompt only when a session cannot be resumed in the background |
| Paused player | Remember the queue and position, then exit. Reopen paused |
| Playback, a file transfer, download, export, build or live debugger | Keep the accepted operation controllable in Activities. Stop or completion of the last operation ends the app if it still has no windows |
| Explicit desktop recording | Keep the recording indicator and Stop reachable throughout. End document-scoped capture when its [grant](workflows.md#accounts-and-permissions) ends |
| Mail or chat with account sync enabled | Exit the UI. The independent account service may receive updates under its existing settings. Preserve [Outbox authorization](workflows.md#outbox-and-delivery) separately |

Only registered, live work counts. Release the app once paused or blocked work has a durable return path. A debugger stopped at a breakpoint still owns a live target. A draft, idle connection, tray item, timer or cached data alone never qualifies. A prewarmed or suspended cache has no app commands, background authority or running indicator and can be reclaimed at any time.

**Quit safely.** Prepare drafts and identify what can [pause at a verified checkpoint](workflows.md#jobs-and-partial-completion). If quitting would lose work or interrupt a consequential operation, show one [sheet](#3-dialogs-and-feedback) listing exactly what will stop and what survives. Attach it to the initiating window. For dock Quit use the most recent window, opening the app's Activity view as owner if none exists. Default to **Cancel**. Name the consequence, for example **Stop Export and Quit**. Cancel leaves the original windows and jobs intact and dismisses any review-only view.

Recheck before acting. Flush drafts, checkpoint resumable work, stop playback and finish safe cleanup silently. Wait for workers to confirm and keep failed saves or stops available for repair. Quit never revokes account settings or recalls an already accepted remote operation. Log Out uses the [session review](#sign-in-lock-and-leave) once.

**Other toolkits.** Send the client's normal close request and honor its response. Use Quit only when the client exposes it. Respect client-owned background behavior and [tray controls](#tray-and-notifications). Never infer a job from a process, force termination on last close or synthesize a keystroke.

**Rejected** — Keeping every idle app open makes users manage processes. Always quitting on last close would cut off a song or abandon an export.

### Sign in, lock and leave

**Restart and Shut Down belong in the desktop.** Nobody should have to log out to reach them. The star always opens the system menu. Put System Settings…, Actions…, Clipboard History…, Activity Monitor and appearance controls above a divider. End the installed personal session menu with **Lock Screen · Suspend · Log Out…**, then a divider, then **Restart… · Shut Down…**. Keep Quit in the app menu. Show unavailable hardware actions disabled with the reason. Preview offers Log Out and nested sessions offer End Nested Session. Neither exposes host power commands.

**Sign in.** Show one focused [greeter](../../login/greeter/LumenGreeter.m) on the primary output and quiet wallpaper elsewhere. Use a single column with account chooser, Other User, session, keyboard layout and Sign In. Show the chosen session before authentication. Label Preview as temporary. Keep Caps Lock and layout visible when typing. Submit each greetd prompt with Return. Disable duplicate submits while waiting. On failure clear secrets, keep account and layout, announce the error and focus the retry field. Escape cancels the conversation. Clear abandoned prompts after 90 seconds. Never offer clipboard history, drag, suggestions or last-session content here.

Show **Restart…** and **Shut Down…** at the greeter before authentication. Keep them separate from Sign In. Use the same policy checks and confirmation as the desktop. Never expose other users' names, window titles or work. Lock is different from logout. Super+L locks immediately on every output. Unlock resumes the existing session without running startup again. Require a successful lock before suspend.

**Leaving the desktop.** The shell owns one detached confirmation centered on the initiating output. Use the requested verb throughout, including the title and final button. “Log out of LumenStep?” ends only this login. “Restart this computer?” and “Shut down this computer?” affect everyone. Cancel has default focus. Return on Cancel and Escape do nothing to the session. No countdown, forced close or automatic retry.

1. Check availability and identify blockers. For machine power, warn about other sessions and inhibitors. Keep this confirmation about the action and its consequences. Warn about unsaved work only when unverified foreign windows are actually open; when every open window participates in session preparation, keep the copy calm instead of instructing the user to save manually. Never include a reopen checkbox or ask about [startup](#shell-responsibilities) during Log Out, Restart or Shut Down.
2. After explicit confirmation, ask native apps to prepare. Flush drafts—including open composers, document tabs, contact edits and appointment drafts—and report readiness against their current revisions. Keep windows open. List failed saves, running jobs and nonresponders with **Review**. Review returns to the affected window, preserving the intended action. Keep the session running until resolved. Warn that uncooperative foreign apps may lose unsaved changes when present. Do not imply their documents have been saved.
3. Recheck for edits, new windows, other logins and blockers before committing. Invalidate stale readiness. Ask again only if risk increased. When restore is enabled, stage the final workspace checkpoint while the windows still exist. A checkpoint failure offers Retry and Cancel. Clear private clipboard state at session end.
4. For Log Out, commit any staged checkpoint and end the session normally. For Restart and Shut Down, keep the current session alive through authorization. Route the exact action through the installed [seat service](../../login/seat.py) to [logind](https://www.freedesktop.org/software/systemd/man/latest/org.freedesktop.login1.html). Check `CanReboot` or `CanPowerOff`. Allow a policy challenge through the system agent. Respect inhibitors. Commit any staged checkpoint before requesting the power action. Never force, bypass authorization or log out as a fallback. On denial, cancellation or service failure resume normal checkpointing and show the reason in the still-running desktop. No exit path writes the startup preference.

**Acceptance.** Open Log Out with a modified document. Return and Escape each cancel without writing the startup preference. Confirm, inject a draft-write failure, then verify Review returns to the open document. Change the document between preparation and commit and verify stale readiness cannot end the session. Deny Restart after confirmation and verify the workspace is usable, periodic recovery resumes and no second request is made. See [native participation](../../kit/README.md#preparing-for-session-exit).

**Rejected** — Requiring logout first closes the very apps needed to resolve a blocked shutdown. A power menu in the greeter alone also makes restarting unnecessarily disruptive.

### Dock and window list

Keep the bottom dock. **Give every window a name in one shared list.** A Mail inbox and two composers occupy one app slot. Clicking Mail opens three named rows, even when two windows are minimized. Selecting “Revised proof” restores that composer directly. The inbox stays behind it. Window shows the same rows. The dock menu also offers application actions.

* Use the compositor's live toplevel identity for each row. Group by desktop ID. Include minimized windows, omit child dialogs and attach their state to the parent. Tabs belong inside windows. Preserve creation order while open. Use the title, then a short distinguishing context for duplicates, then a stable ordinal. Persist native ordinals with window IDs so identical draft names remain distinguishable after restart. Never use titles as keys.
* Mark the active row with a check and minimized rows with the Minimize glyph and accessible state. Keep an open list stable as titles and focus change. Remove closed rows and disable stale targets. Arrow keys move, Return selects and Escape cancels. Opening the list does not activate another window. Restore on its own output. If activation is denied, show attention without stealing focus.
* Build the list in the shell from live window groups. Native Window menus request it for their own group through the desktop bridge. Supply local AppKit windows when disconnected. Never pass other apps' titles to a client. A foreign client needs no plug-in to participate through the dock.
* In order show All Apps, pins, a divider, unpinned apps with windows, live activities, or pending [device continuity](workflows.md#continue-on-another-device) handoffs, and System Settings. Never duplicate a fixed slot. Use 40-unit icons in 56-unit slots, 4 padding around the row and 8 bottom margin. Reserve 72 units by default. In Dodge mode reserve zero and reveal at the bottom edge or keyboard focus. Overflow goes into a final list before Settings. Keep pins synchronized across outputs.
* A closed pin has no mark. A 16 × 2 line below an icon means at least one window, including minimized windows. Widen to 24 for the active app. Add a number for multiple windows. With one window focus or restore it, with several show the list.
* With only [live work](#activities), replace the line with a static 16-unit activity badge at the lower leading corner of the icon. Use a play triangle for playback and a gear for other work. For one measurable job show a progress ring around the glyph, also when windows exist. Never average unrelated jobs. Expose the window count, activity and known progress in the accessible name. Remove the badge immediately when work ends and remove an unpinned slot when neither windows nor work remain. When an unlocked Continuity handoff offer targets an app, show a calm 16-unit continuity badge at the upper leading corner and expose **`Continue from <Device>`** (plus **Dismiss Handoff**) in its Dock menu, retiring an unpinned slot cleanly once accepted, dismissed, revoked, or expired.
* Activate a closed pin normally. With only live work, return to the player or the app’s Activity view without restarting the operation. Secondary click offers the window list, New Window when supported, Pin or Unpin and normal Quit when available. Never force quit on ordinary activation.
* Reorder pins by dragging across slot centers. Animate neighbors from their current positions. Commit on drop, Escape cancels. Provide the same operation from All Apps. Keep existing [desktop ID and pin storage](../app-launcher.md).
* Keep a dock visible for the lifetime of its context menu on that display. In Dodge mode, maximize a window, reveal the dock and right-click a running app. Move into the menu and scroll. The dock stays in place without resizing the window. After selection, Escape or an outside click, resume normal edge and overlap behavior.

#### Dock folder stacks, quick actions and recent files

Let users keep everyday folders one click away and act directly on apps from the Dock.

* **Pinned folder stacks.** Store pinned folders in `$XDG_CONFIG_HOME/lumenstep/dock.json` alongside application pins (backward-compatible with ordered string arrays of desktop file IDs, accepting both `"folders": [{"path": "/abs/path", "sort": "recent"|"name"}]` and legacy `"folder:///abs/path"` entries). Watch `dock.json` live so pinning from **Files** (**Pin to Dock** / **Remove from Dock** on a folder) updates every running Dock immediately. Place pinned folder stacks after the divider, between running unpinned apps and **System Settings** (overflowing cleanly into **More Apps** on narrow outputs). Render a layered folder-stack icon showing subtle preview sheets tinted for the top item's file type, and expose an AT-SPI name such as `"Downloads folder stack, 4 items"`.
* **Folder Stack Popover.** Primary click or `Return` toggles a compact `320`-unit Temporary-plane popover anchored above the dock slot (`spatialDefault`, `0 ms` under **Reduce motion**). Show up to 12 visible (non-hidden) entries with vector file-type glyphs, relative date/size metadata, a segmented **Recent / Name** sort toggle (persisted per folder), `Up`/`Down`/`Home`/`End` selection, **`Space` to toggle a sibling Quick Look preview**, `Return` or click to open the item in its default handler, drag-out of an item (`text/uri-list` / `NSFilenamesPboardType`) into open apps, and an **`Open in Files`** footer action. Escape dismisses Quick Look first, then the popover.
* **Drop-in and pinning.** Dragging a local folder onto the Dock's trailing stack zone before **System Settings** pins it. Dropping files onto a pinned folder stack copies or moves them into that folder using LumenStep's safe **`Keep Both`** collision numbering (`stem (2).ext`, atomic no-overwrite creation) — never silently overwrite existing files. Secondary-clicking a folder stack offers **Open in Files**, **Sort by Recent**, **Sort by Name** and **Remove from Dock**.
* **Desktop Actions and Recent Files in app menus.** Secondary-clicking an app in the Dock includes its parsed Freedesktop `[Desktop Action <id>]` quick actions (`Name` localized, `Exec` field-code sanitized, `OnlyShowIn`/`NotShowIn`/`Hidden`/`NoDisplay`/`TryExec` respected, deduplicated cleanly against built-in **Open** / **New Window** actions) plus up to **5 verified local Recent Files** for that application (read safely with size and entity guards from `~/.local/share/recently-used.xbel`, excluding private, Trash, hidden and temp entries) with **Clear Recent** or clean omission when empty.

**Acceptance.** Pin a `Downloads` folder containing PDF, PNG, Markdown and text files (plus a hidden dotfile) from **Files** or atomic `dock.json` edit and verify it appears live after the divider and before **System Settings** in both GTK and AppKit docks with AT-SPI label `"Downloads folder stack, 4 items"`. Open the Folder Stack Popover, toggle **Recent / Name** sort, press **Space** to open Quick Look preview, press **Return** to open an item in its default handler, and trigger **Open in Files**. Drop a file with a duplicate name onto the `Downloads` stack and verify a numbered `Keep Both` copy is created without overwriting the original and the stack count updates live to `5 items`. Secondary-click an app with `[Desktop Action ...]` entries (including `OnlyShowIn=KDE;` and a duplicate `New Window`) and `recently-used.xbel` entries (including private, hidden, missing and `/tmp` paths): verify only allowed deduplicated Quick Actions and up to 5 valid Recent Files appear, dispatch cleanly, and clear cleanly via **Clear Recent**. Repeat with `LUMEN_REDUCED_MOTION=YES` (`0 ms` settle) across Light and Dark modes.

**Rejected** — Live thumbnail strips expose private content and make similar drafts hard to tell apart. Named rows let a keyboard user choose the same target in one selection.

### Launcher

Tap Super on release without a chord to toggle **All Apps** on the active output. Focus local search. Start with an alphabetical app grid and categories. Use the XDG menu and visible GIO desktop entries. Rank exact name, prefix, word starts, then keyword and description matches, resolving ties by localized name. Keep category filters visible. An empty result offers **Show all apps**, clearing both query and category. Arrows navigate, Return launches or activates, Escape closes and returns focus. Ctrl+Left/Right changes category, Ctrl+P toggles a pin, Ctrl+Shift+Left/Right moves a pin. Launch through desktop entry activation with the initiating event's activation token where supported.

**Rejected** — A universal search field mixes apps with private files, shell commands and network results. A typed app name has one predictable destination.

### Tray and notifications

The shell hosts [StatusNotifierItem](https://specifications.freedesktop.org/status-notifier-item/latest/status-notifier-item.html) and AppIndicator via the session watcher in [tray.py](../../desktop/tray.py). Hide Passive, put Active in overflow, promote NeedsAttention to the panel with a static badge until cleared. System indicators keep fixed locations. Deduplicate by bus owner and object path, remove vanished owners and display a named fallback if artwork fails. Primary invokes Activate unless ItemIsMenu requests its menu. Secondary opens exported DBusMenu or ContextMenu. Middle invokes SecondaryActivate. Forward supported scroll. Give each item a keyboard name, Return and Shift+F10. Never require a tray to reopen an app. Legacy XEmbed needs an external bridge.

[Media Controls](media-controls.md) covers the speaker, gain sliders, inline device choices and opt-in microphone test.

#### Desktop notifications

**An incoming notification gets zero pixels of the workspace.** Use the empty space in the existing panel for a brief cue. Keep a fixed indicator beside the clock. Only a deliberate action opens the list. This applies to critical events too. Never raise a window, take focus, move a menu, reveal a hidden panel or cover the control someone is reaching for.

**The reference case.** While you edit a gallery plan, Maya emails a proof. The panel reads **Mail · New message**. Eleven more replies arrive. The words fade once, the indicator stays marked and the paragraph under your pointer never moves. Open Notifications later and find one **Mail** stack with a count of **12** and the North Shore subject. A delivery update in a different Mail conversation gets the second preview, even if another proof arrives. A failed backup from an hour ago still sits above that conversation. Fix it and the failure disappears.

| Event | What appears by default |
| --- | --- |
| Foreground save, existing draft, routine sync or progress tick | Keep it [at the source](#feedback-must-never-move-the-work). No new notification |
| Low urgency, such as a completed background command | History only, silent |
| New background message | One silent panel cue and a new activity dot. Keep names and message text in the list |
| A job is blocked, such as a failed backup | One cue if eligible. Keep a static exclamation mark and a **Needs attention** entry with the next step |
| A reminder the user set comes due, or the system detects imminent loss of work | Brief panel cue and one soft chime. Keep the condition visible in **Needs attention** while current |

**Panel.** Reserve one 32-unit Notifications button beside the clock on every panel. It opens history in every state. Keep it visible even when other indicators fold into the status menu. **Cooldown never delays the indicator.** Update the button on the next frame, including during Do Not Disturb. Keep each mark until its own condition clears.

| State | Button beside the clock |
| --- | --- |
| Caught up | Outline bell |
| New groups | Filled bell with a 6-unit accent dot at the upper trailing corner |
| Needs attention | Warning triangle with an exclamation mark |
| Both | Warning triangle **and** the dot. Reviewing new groups removes only the dot |

Use a contrasting gap around the dot, preserve the shapes in high contrast and expose both counts in the accessible name, such as “Notifications, 2 need attention, 3 new groups”. No bouncing, pulsing or badge counter.

**Brief cue.** In the existing flexible gap on the keyboard-focused output, align a single line to the trailing edge with 8 units clear on each side. Use a 20-unit source icon, action text and a light accent wash. Fit 160–320 units, shortening to the app name as needed. If less space is available, use only the indicator. Never collapse other commands to fit a cue.

Fade in for 140 ms, hold for 6 seconds, fade out for 120 ms. Use the enter and exit curves without travel. Reduced motion switches instantly. The text is passive. Never add a temporary hit target. Announce the cue once through a polite live region, with an assertive announcement reserved for imminent system danger. A visible cue stays on its original output. Remove it if space disappears.

**Cooldown.** Use monotonic time across all outputs. Give ordinary events at most one cue start every **30 seconds across the desktop**. After one cue from a source, require **2 minutes of silence from that source** before it earns another. While that interval is active each new ordinary event from the source restarts it, even when suppressed. A source without an active interval starts one only when shown. Key by application identity across accounts and windows. Use one shared fallback for unidentified senders. Replacements, progress and low urgency never start a cue or extend either timer. Never queue suppressed cues, extend the visible line or read out a burst. Update history immediately.

Only shell-verified system hazards and scheduled reminders explicitly requested by the user can bypass the ordinary cooldown. Match the source, occurrence and due time to a trusted scheduling record, consume eligibility once and revoke it on cancellation or rescheduling. Without verification use ordinary delivery. Give them one shared 30-second interval, one cue per incident and no repeats. Replace an ordinary cue in place. Hold back ordinary cues until the next global interval after a priority cue. Never infer this privilege from an app name, icon, message text or critical urgency hint. An app reporting critical urgency still gets a persistent entry and the indicator. A chime follows the same limits even on a narrow panel. Respect mute and requests for silence.

**Do Not Disturb and privacy.** Suppress cues, sounds and live announcements while locked, presenting, sharing a screen, using a full-screen app, interacting with a panel menu or reading Notifications—except that shell-verified imminent-power-loss chimes (low and critical battery) still play over a full-screen app when the panel is hidden, provided sound is unmuted, **Play a chime** is enabled, Do Not Disturb is off, and the session is neither locked nor sharing or recording. Active screen-share and screencast streams detected by the [hardware privacy indicator](#hardware-privacy-indicator) automatically assert sharing privacy alongside explicit runtime markers. Hide the list and its previews on lock or when sharing begins. Never show private content on the lock screen. Do Not Disturb uses the same quiet behavior. Keep the static indicator on visible unlocked panels. While sharing, redact the list on captured outputs. Ending a quiet period never plays a backlog. Provide Do Not Disturb in the list. In **System Settings → Notifications** remember per-app **Panel and history** (default), **History only** or **Off**, plus a global chime switch. History only suppresses cues and sound while preserving marks. Off drops events from that app. Never ask on first delivery.

#### Activities

**Super+N or the bell opens one list for live work and alerts.** Order sections **Needs attention · Activities · New · Later · Quiet · Earlier**. Show the collapsible Activities section and live count only while it has rows. Expand Activities initially. Use the same navigation and privacy rules as [history](#notification-history). Leave space to reach every section by scrolling. Expose the live count alongside the bell’s accessible alert counts. Activity alone never lights the bell, starts a cue or marks anything unread.

* **Top-Panel "Live Update" Status Pill.** While at least one live background operation (`LMActivity` job or active MPRIS2 playback) is active, display one compact tonal **Live Update Pill** in the top panel status cluster across both GTK and AppKit panels. Show a leading circular progress arc (for measurable jobs), vector gear (for indeterminate jobs), or play triangle (for playback) paired with a concise app/task summary and tabular percentage (such as `Exporting Summer Trip · 42%` or `Listen · Midnight City`), capped cleanly (`216` units wide, `116` compact `≤ 1152` keeping percentages legible) so it never crowds application menus. Animate entrance and dismissal with `spatialFast` (`0 ms` immediate settle under **Reduce motion**). Clicking or keyboard-activating the pill opens `Super+N` directly with the **Activities** section expanded and focused. Expose an AT-SPI summary naming the app, task and percentage (such as `"Live activity: Files copying 42 percent"`). Activity alone never lights the bell unread dot or plays chimes.
* Show one row per [operation](workflows.md#jobs-and-partial-completion), in start order. Name the app and task, show status and known progress, and expose only supported controls. For example, **Listen · Midnight City** offers Previous, Pause and Next. **Video Editor · Exporting Summer Trip · 42%** offers Cancel. Tab reaches controls. Return on the row opens the corresponding view, reusing the running operation.
* Update values in place. Announce state changes once. Keep focus stable on arrivals and move it to the next surviving row or section header on removal. Move a blocked job and its controls to Needs attention with Review when alerts are enabled. Return live controls to Activities if its alert is dismissed or suppressed. Completion retires the live row. Apply [notification policy](#desktop-notifications) to the result.
* Delete, Mark all seen and Clear earlier never affect live work. Notification preferences and alternative notification servers leave Activities usable. Keep controls in the app and dock if the panel is unavailable. **Activity Monitor** remains the separate system diagnostic tool.

**Acceptance.** Launch a real `LMLifetime` / `LMActivity` worker reporting `42 / 100` (`"Exporting Summer Trip"`) with its window closed alongside an active MPRIS2 player (`Listen · Midnight City`). Verify the bell remains unlit, the Top-Panel **Live Update Pill** displays the live progress summary with an AT-SPI label in both GTK and AppKit shells, and the Dock keeps both unpinned apps visible after the divider with 16-unit badges and the `42%` progress ring. Click the Live Update Pill and confirm `Super+N` opens with **Activities** expanded and focused directly between **Needs attention** and **New**. Trigger `Mark all seen` and `Clear earlier` to verify isolation, then trigger `Pause` and `Cancel` and confirm the windowless worker exits cleanly on `finish` while all three surfaces clear automatically (`0 ms` under **Reduce motion**).

#### Notification history

**Click the indicator beside the clock or press Super+N.** Open one content-hugging 400-unit list below the panel on the invoking output, capped to the work area with 8-unit margins. Escape, outside click or the same shortcut closes it and restores focus. The notification center is the only surface for reading incoming messages. Arrival, replacement, snooze return and leaving Do Not Disturb must never open it.

**One stack per app in each section.** Start grouping with the second notification: show an accent unread dot on a single unseen item and a retained-item count pill plus layered stack silhouette from two items up, alongside the installed app icon and name, local time, turning disclosure chevron (`spatialFast`) and a trailing one-click stack **Dismiss** (`×`) on non-critical groups. The bell counts affected apps, so thirteen new messages from Mail earn one dot and one new group in the accessible name. Separate unidentified connections and keep internal actions isolated from apps claiming the same desktop ID. Only the originating sender may replace, withdraw or receive a notification’s actions.

**Give each conversation a turn.** Preview the latest subject and one from a different conversation when available. Expand in place with analytical `spatialDefault` disclosure motion and connected inner message cards (`groupInner` 4-unit inner corners, 12-unit outer corners), settling in `0 ms` with reduced motion. Show the newest message in each conversation before its older replies. An earlier-messages control reveals five at a time. Keep each message’s own timestamp, text, actions, snooze and dismissal. Use account and stable conversation, job or reminder keys within the app. Fold updates to the same job in place. Without explicit identity show separate children. Never infer relationships from similar text. The shell derives the summary from the retained children. Avoid a duplicate summary alert.

1. **Needs attention** holds unresolved problems and due reminders with a warning tint and label. Put imminent system hazards first, then soonest deadlines, then most recently changed. Opening the list never clears this section. Quiet topics and snoozing cannot hide a critical condition.
2. **New** holds unseen ordinary events, newest stack first. Mark the visible stack seen on expansion while keeping **Mark all seen** active so seen **New** stacks can settle into **Earlier** (preserving open disclosures) without closing the popover. Move seen entries to Earlier on refresh. Reading a notification never marks mail read.
3. **Later** holds snoozed entries, soonest return first. Offer **Snooze** on individual retained, noncritical alerts with **15 min**, **1 hour** and **4 hours** inline. Display the return time and allow **Bring back**. At return put the item in New, update the dot and stay silent. Keep the original message date. Honor expiry and withdrawal. A replacement keeps its deadline unless the alert becomes ineligible. Never extend a sender’s lifetime or resurrect a removed item.
4. **Quiet** holds low urgency, progress, chosen quiet topics and ordinary **History only** deliveries. History only preserves the new dot for ordinary unseen items. Low urgency, progress and quiet topics arrive without a dot. **Clear quiet** dismisses this section in one step. A suppressed ordinary cue from cooldown or Do Not Disturb still belongs in New.
5. **Earlier** holds seen ordinary items, newest first. Include the date outside today. **Clear earlier** leaves all other sections intact.

**Quiet topics** in System Settings → Notifications offers Promotions, News, Social and Suggested. All four start off. Apply enabled rules locally to future alerts explicitly tagged by participating apps. Allow exceptions per app. The normal delivery preference still applies. Never scan message bodies for intent, upload content or silently classify an untagged message. See [application delivery](../notifications.md#application-delivery).

**Keep a stable reading position.** Freeze the order while open. Incoming items and returning snoozes update the bell and enable **Show new activity**. Include them on explicit refresh or next open. Remove expired or withdrawn entries and disable stale actions immediately. Scope search, the app filter, Mark all seen and both Clear commands to matching entries in the displayed snapshot. A later arrival or replacement survives every bulk action. Dismissal never cancels work or deletes a message in its app.

**Keyboard.** Up and Down browse app stacks, Right expands, Left collapses, Space toggles the focused disclosure and Tab reaches individual controls. Return on a multi-item stack toggles it. On a single item Return may perform its live default action. Delete on a multi-item header reveals its children. Delete on an individual item dismisses only that item. Escape closes the snooze choices first. Ctrl+F searches retained text locally.

Keep history only in session memory. Drop it at logout. Retain the latest 200 ordinary entries, evicting the oldest seen first. Never evict live persistent requests to meet the history limit. Bound outstanding requests separately per sender and reject excess requests before accepting them. Honor transient requests without archival. Keep the underlying task and recovery path in the app. Dismissal removes the entry. A sender withdrawal removes it everywhere. Resolution clears the condition even if the user never opened the list.

#### Linux delivery

Use one [freedesktop notification server](https://specifications.freedesktop.org/notification/latest/protocol.html) per session. Ship the LumenStep host by default. Respect an existing owner such as [Mako](../../login/README.md). When another host owns delivery, its presentation and history rules apply. Never mirror or intercept its traffic. Native, GTK, Qt and browser clients use Notify or the [Notification portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.Notification.html) for sandboxed delivery. Check capabilities, reconnect on owner changes and keep recovery available in the app even without a server.

The cue timer controls presentation only. Replace a live notification atomically by ID. Honor [expiry and closure](https://specifications.freedesktop.org/notification/latest/protocol.html), including zero for no expiry. Use session retention for normal default-timeout messages and keep [critical](https://specifications.freedesktop.org/notification/latest/urgency-levels.html) requests live until dismissed or withdrawn by default. Respect [resident, transient and suppress-sound hints](https://specifications.freedesktop.org/notification/latest/hints.html). After explicit expiry retain at most an inert history entry. Never invoke an invalid ID. Only explicit activation may open the referenced object. Never duplicate an app toast.

**Rejected** — Even one corner banner can cover the next click. Stacking them makes the busiest hour the least usable. A chronological feed alone lets twelve replies bury the one problem that still needs a decision. Permanent tray icons compete with device indicators and a private delivery bus excludes ordinary Linux clients.

#### Date and clock popover

**Make the panel Date and Clock a calm interactive control.** Primary click or keyboard activation toggles a compact 360-unit Temporary-plane card anchored top-right below the 36-unit panel on the invoking output (`16`-unit radius, `1`-unit rule, `Escape` or outside click to dismiss, keeping Notifications owned by the adjacent bell). Display:

1. Full local date and timezone with UTC offset using a true minus sign (`Saturday, December 19, 2026` · `CST · UTC−06:00`).
2. A steady 6×7 Sunday-first browsable month grid (`‹`, `Today`, `›`) with event indicator dots, today accent outline, selected-day tonal pill, and spring hover/press washes (`0 ms` under Reduce Motion).
3. Up to four read-only upcoming events for the selected day (or `"No events scheduled"`), read safely without mutating Calendar stores and without blocking the shell loop.
4. A single outlined **`Open Calendar`** footer action.

Secondary-clicking the panel clock focuses or launches **Calendar** directly, matching the quick-launch pattern on Power, Sound and Network.

#### Battery and proactive power saving

**Warn clearly and save power reversibly before a battery runs out.** While discharging, tint the battery indicator amber at **20%** (`power.lowPercent`) and danger red at **10%** (`power.criticalPercent`) in both panel renderers and gauge bars; while charging or full, use charging iconography and success green on gauges. When a stable discharge or charge estimate is available (from UPower or smoothed hardware draw, rounded to 5-minute steps at an hour or above and omitted above 24 hours or while unsettled), place it directly in the summary line (such as `79% · 1 hr 15 min left` or `79% · 45 min until full`); otherwise show the state name without `0 min` or placeholder copy. Suppress the panel indicator's hover tooltip while its popover is open so tooltips never overlap the card.

With **Automatic Battery Saver** enabled (default on in **System Settings → Power**), crossing **20%** while discharging records the pre-saver state once, scales display brightness to **60%** (`power.saverBrightnessPercent`) down to a **15%** readable floor (`power.saverBrightnessFloor`) without ever brightening a darker screen, turns off an active keyboard backlight, switches `power-profiles-daemon` to **Power Saver** when available, posts a **Needs attention** system hazard and plays a gentle descending two-note low-battery tone. Crossing **10%** clamps non-overridden display brightness to **15%** (`power.criticalBrightnessCap`), updates the **Needs attention** entry in place and plays a three-note descending critical tone. Do not re-trigger across jitter until AC power connects or charge recovers to **25%** (`power.recoverPercent`).

Expose **Power mode** (`Saver`, `Balanced`, `Performance`) in the panel Power popover and **System Settings → Power** whenever `power-profiles-daemon` is active. Any manual brightness or power-mode adjustment while Battery Saver is active overrides that automatic setting for the remainder of the discharge cycle. Reconnecting AC power (or disabling **Automatic Battery Saver**) restores non-overridden display brightness, keyboard backlight and power mode and withdraws the **Needs attention** battery alert automatically.

**Acceptance.** Discharge a simulated battery from 55% to 20% at 80% brightness in `balanced`: brightness drops once to 48%, keyboard backlight turns off, power mode switches to `power-saver`, **Needs attention** records low battery and the descending tone plays even over a fullscreen window (unless muted, locked, sharing or in Do Not Disturb). Raise brightness manually to 75%, discharge to 9% and verify the critical tone fires without re-dimming. Reconnect AC power and verify manual overrides stay intact while non-overridden sessions restore 80% brightness, keyboard backlight and `balanced` and clear **Needs attention**.

#### Hardware privacy indicator

**Make live microphone, camera and screen capture unmistakable in the top panel.** Whenever any application in the session actively captures **Microphone** audio, a **Camera** video device, or **Screen** contents, display a compact **Privacy Pill** in the trailing status cluster across both GTK and AppKit panels. When `LumenCapture` already displays its active-recording controls in the panel, unify cleanly without duplicating icons for `LumenCapture`'s own streams.

* **Semantic color, shape and motion.** Render active capture with the semantic `success` green fill and tint (`palette.light.success` `#126944` / `palette.dark.success` `#73DEAD`) paired with crisp monochrome vector symbols (microphone with a slash when muted, camera, and screen) and concise text labels on wide panels so state is always communicated by shape and words, never color alone. Collapse to icons on compact panels (`≤ 1152`). Drive pill entrance, transition and dismissal with `spatialFast` (`0 ms` immediate settle under **Reduce motion**).
* **Recent-access linger (5 seconds).** When an app closes a microphone, camera or screen stream and no other app holds that capability, transition the pill into a subtle tonal, `success`-outlined **Recently used** state for **5 seconds** before hiding (`spatialFast`, `0 ms` under **Reduce motion**) so brief snapshot captures cannot flash past unnoticed. Re-acquiring access cancels the linger immediately.
* **Privacy Popover.** Clicking or keyboard-activating the Privacy Pill opens a Temporary-plane popover (`320` max width, `12–16` radius, `1`-unit rule, floating shadow, `Escape` or outside click to dismiss, `Up`/`Down`/`Tab`/`Return` keyboard navigation) listing **Active now** and **Recently used** apps resolved via `.desktop` display name or friendly process name (never raw PIDs alone when an app name is available) alongside the capability each app is using (`Microphone`, `Camera`, `Screen`). Provide immediate controls: **Mute Microphone** / **Unmute Microphone** (synced with system input mute), **Stop Sharing** (when any active screen-sharing session is controllable), and **Sound & Media Settings…**.
* **Automatic screen-sharing privacy and DND.** Detecting an active screen-share or screencast stream automatically asserts sharing privacy in the notification host—suppressing incoming notification cues and chimes, hiding an open unredacted notification list, and redacting notification previews on captured outputs—without requiring third-party clients to write runtime marker files. Clearing occurs automatically once every active screen-sharing stream ends (never held during the 5-second recent linger).
* **Accessibility.** Expose live AT-SPI names naming each app and capability on the panel pill, such as `"Privacy: Browser using Microphone and Camera"` while active and `"Privacy: Camera used recently by Camera"` during the linger window.

**Acceptance.** Start a live PulseAudio microphone recording stream and verify the green Privacy Pill appears in both GTK and AppKit panels with an AT-SPI label naming the app and `Microphone`. Open the Privacy Popover, trigger **Mute Microphone** and confirm system input mute toggles immediately. Activate simultaneous Camera and controllable Screen sharing alongside the microphone stream: verify the multi-icon pill (`Microphone`, `Camera`, `Screen`), verify an incoming notification cue is automatically suppressed while sharing is active, trigger **Stop Sharing** and verify sharing privacy clears. Stop the remaining streams and verify the pill holds its tonal **Recently used** state for 5 seconds before disappearing cleanly, and verify **Reduce motion** settles instantaneously (`0 ms`).

#### Bluetooth and Network quick controls

**Keep everyday connectivity one click away in calm Temporary-plane cards.** Both the **GTK** and **AppKit** shells host matching `320`-unit (`LMSizePopover`) Temporary-plane popovers anchored directly below the trailing status cluster (`12–16` radius, `1`-unit rule, floating shadow `0/12/32`, live Light/Dark/Tinted palette, `Escape` or outside click to dismiss, and mutual dismissal across all other panel popovers). Hover tooltips stay suppressed while an indicator's own popover is open.

* **Bluetooth indicator and popover.** Sit the Bluetooth indicator immediately beside Network in the trailing status cluster across both panels. Hide it cleanly when no Bluetooth adapter exists in personal or hardware sessions; render it in disabled/off styling when the adapter is powered off. Secondary-clicking opens **System Settings → Bluetooth** directly. Primary-clicking toggles the **Bluetooth Popover**: a master **Bluetooth** power switch driven by `spatialFast` (`0 ms` under **Reduce motion**), **Connected** and **Paired** device sections with crisp vector category glyphs (Headphones, Speaker, Keyboard, Mouse, Phone, Computer, or generic Bluetooth), tabular battery percentage pills (such as `85%`) whenever `org.bluez.Battery1` is present, an inline `LMLoadingIndicator` (stationary clover under **Reduce motion**) while connecting or disconnecting, 1-click **Connect** / **Disconnect** buttons, and an outlined **Bluetooth Settings…** footer button.
* **System Settings → Bluetooth.** Place **Bluetooth** under **Hardware** right after **Network**, searchable via `Ctrl+F` keywords `"bluetooth headphones earbuds mouse keyboard pair connect battery"`. Provide an undoable master power switch, adapter name and discoverability status while the page is open, **My Devices** (`Connect` / `Disconnect` / `Forget…` behind an owner-bound `LMReview` confirmation sheet), and **Nearby Devices** discovery with **Scan for Devices** / `LMLoadingIndicator` (`setWorkingDelayed:YES`) and **Pair**. When a BlueZ `Agent1` `RequestConfirmation`, `DisplayPasskey`, or `RequestPinCode` arrives, present an owner-bound **Confirm Pairing Code** sheet displaying the 6-digit passkey in tabular numerals with **Cancel** as the safe default against **Pair** (or a masked PIN field for `RequestPinCode`). Never log PINs or passkeys.
* **Native Network popover.** Primary-clicking the panel Network indicator opens the native `320`-unit Temporary-plane **Network Popover** in both GTK and AppKit shells rather than falling through to a foreign GTK 3 `nm-applet` dropdown. Secondary-clicking continues to open **System Settings → Network** directly. Show the active connection summary (Ethernet or Wi-Fi SSID, NetworkManager connectivity state `Internet access` / `Limited connectivity` / `Sign-in required` / `No internet access`, and tabular IPv4 address), a **Wi-Fi** power switch when wireless hardware is present, active and saved/nearby Wi-Fi networks with vector signal-bars icons, lock badges for secured networks, and 1-click switching (expanding an inline masked passphrase field for new WPA networks without ever logging secrets, and routing 802.1X/enterprise security to **System Settings → Network**), a calm **Phone Hotspot** row (`<Phone Name> · <Battery>% · <Network Type>` plus **Connect Hotspot** / **Disconnect**) when a paired [Continuity](workflows.md#continue-on-another-device) phone offers tethering, active and configured **VPN** / WireGuard profile switches (`nmcli` `vpn` and `wireguard` connections), and an outlined **Network Settings…** footer button.

**Acceptance.** With a Bluetooth adapter and paired headphones (`85%` battery) alongside active Wi-Fi (`192.168.1.42`), nearby networks, and WireGuard/VPN profiles, verify both panels display Network and Bluetooth indicators with descriptive AT-SPI labels. Open the **Bluetooth Popover** in both GTK and AppKit shells, verify the vector headphones glyph and tabular `85%` battery pill, disconnect and reconnect in one click, toggle adapter power, and navigate controls with `Tab`/`Up`/`Down`/`Return`/`Escape`. Open **System Settings → Bluetooth**, search `"headphones"` with `Ctrl+F`, scan nearby devices, exercise the 6-digit passkey confirmation sheet (`Cancel` default and `Escape` reject, `Tab` + `Return` accepts) and the `Forget…` sheet across Light, Dark, and compact `320px` widths. Open the **Network Popover** in both shells (verifying the native card rather than `nm-applet`), confirm active Wi-Fi, tabular IPv4, nearby networks, and 1-click VPN profile toggling with zero secrets logged or leaked into snapshots, verify mutual popover dismissal, and repeat with `LUMEN_REDUCED_MOTION=YES` confirming `0 ms` immediate settle.

### Frame and menu ownership

**One visible frame, one authoritative command source.** SSD means server-side decorations. CSD means the client draws its own frame. Follow the [decoration configure](https://wayland.app/protocols/xdg-decoration-unstable-v1), including changes after initial map. The toolkit name alone cannot decide which frame to paint.

| Client | Frame | Menu route and fallback |
| --- | --- | --- |
| Native AppKit, unified | LumenHeader owns the row with a border-only compositor rule. Keep this private agreement inside LumenStep | Per-surface KDE AppMenu and DBusMenu via [LumenMenus](../../desktop/LumenMenus.m). Restore local NSMenu if no host |
| Native AppKit, standard or secondary | Request SSD. On a CSD configure or absent negotiation supply the toolkit frame. Never draw a second title | Same export and fallback. Scope commands to the key window |
| GTK Wayland | Respect client header bars. Request the unified trailing layout via `:minimize,maximize,close` where supported. Use SSD when negotiated | Bind an exported GTK menu model and actions to its surface. Otherwise retain header, hamburger and local menus |
| Qt Wayland | Honor SSD negotiation and custom client frames. Publish palette and font hints through platform integration | Prefer bound AppMenu. Accept a process match only for one unambiguous menu. Otherwise keep the local menu |
| XWayland, optional compatibility | Respect managed window hints, CSD and undecorated popups. Apply compositor frame only to windows that need it | Match active XID through registrar or GTK X11 properties. With no reliable match show only app identity and system commands in the panel |

Prefer a surface binding over process inference. Never scrape pixels, rewrite third-party actions, forcibly hide a foreign menu or inject buttons into a client frame. Track native export availability through focus changes and shell restarts. Restore the local menu immediately on host loss, removing it only after a new host can present commands. Honor user theme overrides. Publish light/dark through existing GTK settings, Qt integration and the XDG Settings portal. Restore session-owned overrides on logout. Accept differences in client-owned controls after applying the supported system preferences.

Use [XDG portals](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.FileChooser.html) for sandboxed file access, opening external resources and brokered capture or sharing. Use native Open/Save sheets for ordinary unsandboxed document access. Pass an exported [parent identifier](https://flatpak.github.io/xdg-desktop-portal/docs/window-identifiers.html) when available, keep it alive through the asynchronous response and revoke it afterward. Handle cancellation quietly. On denial or missing backend, explain the unavailable operation inline and preserve work. Never bypass a denied grant. A portal backend's presence does not guarantee every interface.

**Rejected** — Forcing a desktop skin onto CSD clients creates duplicate controls and can hide the only route to commands.

### Making other apps feel at home

**Ship matching GTK and Qt styles, one shared icon theme and one cursor family with the desktop.** A freshly installed application using system defaults should pick them up on first launch without a setup wizard. Preserve explicit user and application choices. Keep the shell, window behavior and system dialogs familiar even when a client paints every pixel itself.

#### One appearance source

Resolve [the design tokens](tokens.json) against the user's current font, text scale, accent, tint, light/dark schedule, contrast and motion preferences once. Supply those roles to AppKit, compositor artwork, both shells and toolkit adapters. Generate toolkit resources from those roles. Keep the token names stable across releases. Keep foreground/background pairs together, including selected, inactive and disabled states.

| Surface | LumenStep implementation | Boundary |
| --- | --- | --- |
| [GTK 3](https://docs.gtk.org/gtk3/class.CssProvider.html) and [GTK 4](https://docs.gtk.org/gtk4/class.CssProvider.html) | Generate separate named GTK 3 and 4 themes from the same roles. Style standard headers, entries, buttons, lists, menus, dialogs, scrollbars, selection and focus. Supply 1× and 2× window glyphs | Respect the app's own CSS and negotiated frame. Preserve visible focus, hit areas and legible controls even when assets fail |
| [Libadwaita](https://gnome.pages.gitlab.gnome.org/libadwaita/doc/1-latest/styles-and-appearance.html) | Publish scheme, high contrast and accent preferences where supported. Accept the toolkit's closest supported accent | Keep its own widget geometry, adaptive navigation and header bars. Never force GTK CSS over them |
| Qt 6 Widgets | Keep the GTK platform theme for platform settings. Ship a Lumen [QStyle plugin](https://doc.qt.io/qt-6/qstyleplugin.html) based on [QProxyStyle](https://doc.qt.io/qt-6/qproxystyle.html) over Fusion for standard widget metrics and painting. Use the current QPalette for live colors | Select the style only for compatible system Qt 6 installations. Fall back to the platform palette when unavailable. Never load a plugin into an incompatible bundled Qt |
| Qt 5 Widgets and [Qt Quick Controls](https://doc.qt.io/qt-6/qtquickcontrols-styles.html) | Supply system palette, fonts, icons, cursors and dialog preferences through available platform integration | Keep the runtime's own style. A Widgets plugin cannot guarantee the appearance of QML controls |
| [Electron](https://www.electronjs.org/docs/latest/api/native-theme) | Publish system appearance. Test a client with `nativeTheme.themeSource = 'system'` and a renderer listening for `prefers-color-scheme` changes | The app owns its HTML, custom title bar, embedded editor and theme switch |
| [Chrome and Chromium](https://support.google.com/chrome/answer/9275525?hl=en&co=GENIE.Platform%3DDesktop) | Support device appearance and the browser's GTK integration where available. Test window controls, browser UI and a local page independently | Respect custom browser themes. Never recolor page content |
| [Firefox](https://support.mozilla.org/en-US/kb/use-themes-change-look-of-firefox) | Target the System theme. Verify browser chrome separately from [website appearance](https://support.mozilla.org/en-US/kb/change-website-appearance-settings-firefox) | Leave profile preferences, extensions and custom themes untouched |

Map `window` and `ink` to GTK window colors and Qt Window/WindowText. Use `canvas` and `ink` for editable Base/Text, `raised` and `ink` for Button/ButtonText. Derive Highlight/HighlightedText together from the selection wash and ink. Keep text selection visible in toolkits without a leading stroke. Keep accent fills for primary actions distinct from selection. Preserve the user's content fonts, artwork and syntax highlighting.

**Icons and cursors.** Install a single [freedesktop icon theme](https://specifications.freedesktop.org/icon-theme/latest/) named LumenStep. Share standard action, place, device, MIME and status names across GTK and Qt. Include symbolic variants for recolorable UI and full-color variants for other consumers. Start with Open, Save, Copy, Paste, Undo, Search, Back, Forward, Home, Folder, Trash and common device states. Inherit Adwaita, then hicolor for missing assets. Keep third-party app branding. Match the launcher, dock and switcher by desktop ID. Publish the same [cursor family and size](#7-type-icons-and-cursors) to the compositor, Wayland clients and XWayland, including common Xcursor aliases. If an action icon still cannot be found, show its text label.

#### Delivery and fallback

1. **Publish before launching apps.** Use [the session environment](../../desktop/toolkit-env) and [toolkit publisher](../../desktop/toolkit.py). Write complete theme assets before switching names. Propagate the same settings to menu launches, file associations and D-Bus activated clients. Republish on change. Keep open windows, selection and scroll position intact. A client that only reads settings at startup picks them up on its next launch. Never restart it to apply a theme.
2. **Use the [Settings portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.Settings.html).** Publish `org.freedesktop.appearance` preferences supported by the backend. Use `color-scheme` 1 for dark and 2 for light, `accent-color` as normalized sRGB, and the supported contrast and reduced-motion keys. Keep the effective scheme in sync with GSettings. A missing key means the app uses its fallback. Never misrepresent a preference as enforced styling.
3. **Respect isolation.** Use supported runtime theme extensions for [Flatpak](https://docs.flatpak.org/en/latest/desktop-integration.html). When assets are unavailable, retain portal preferences and the runtime theme. Never grant extra filesystem access for appearance. Preview and nested sessions publish only within their own environments. Keep shared settings changes reversible. On logout restore only values the session still owns, preserving intervening user changes.
4. **Integrate the workflow.** Apply [frame and menu ownership](#frame-and-menu-ownership), window switching, launcher identity, notifications, file choosers and open-with behavior consistently. Test clipboard text, drag offers, scaling and keyboard focus across toolkit boundaries. Never add a second toast, scroll multiplier or animation to a foreign client's own feedback.

**Rejected** — Shipping a stylesheet per popular app ties desktop updates to private UI structures. Never rewrite `gtk.css` in the user's profile, inject Electron CSS, modify Firefox `userChrome.css`, force browser flags or install an extension behind the user's back. For apps with an official theme import format, offer user-installed color presets generated from the same tokens. Keep those presets outside the default integration path.

## 5. App layouts

Use [standard controls](controls.md#standard-controls) and [collection navigation](controls.md#collection-selection). Choose by the object the user returns to. Use the inner window width before pane padding, excluding the frame. Dividers draw inside preceding panes. At default scale these are the breakpoints.

| Work | Structure | Rule |
| --- | --- | --- |
| Repeated browsing across collections | Navigation → list → detail | Mail, Notes and Contacts. The middle list must make sense on its own |
| Editing a named object | Document window with tabs | Editor (the TextEdit role), Preview. No empty navigation rail. A Mail composer is a separate document window |
| Modifying properties of the current selection | Trailing inspector inside its owner | Files Info, Preview properties. One inspector per owner. Follow selection, clear stale values |
| Browsing a library or folder | Locations → collection | Files and Photos. Use the navigation widths below. Collapse to a Locations button when the collection would have less than 400 units. Open the item in its natural viewer |
| Following a live discussion | Channels → [conversation](controls.md#live-conversations-and-feeds) → optional thread | Keep the composer tied to its destination. Use Back to leave a compact thread |
| Editing time-based media | Canvas above a [timeline](controls.md#playback-and-precision-editing) with optional inspector | Preserve the selected occurrence across zoom, scrubbing and pane changes |
| One focused operation | Single work surface | Calculator, capture controls. No placeholder columns |

### Wide windows

**Spend extra width and height on the task.** Measure the current window's usable interior after chrome and any docked inspector. Choose panes by available space, independent of display identity or device category. Reflow in place, even mid-edit. Keep the active object, viewport anchor and preferred pane sizes when crossing breakpoints.

| Content | Rule for extra space |
| --- | --- |
| Prose, notes and reflowable mail | Center the reading or composing column in its pane. Target **72 characters per line** (`~820` units max for a structured message composer with headers and actions). Keep text aligned to the leading edge inside the column and keep the scroll view full-width so the scrollbar stays at the pane edge |
| Settings, forms and stage controls | Center a form up to **720 logical units** wide inside the content pane after insets, aligning its committing footer actions (`Cancel`, `Save`) to the same column. In mixed specimen or dashboard stages (such as Fonts or Terminal Sessions), cap filter popups, text inputs and sliders to a readable form measure (`≤ 760` units) while letting the specimen, chart or table use the full stage. In integrated headers, cap search fields (`≤ 420` units) so a generous draggable header strip remains |
| Single-surface utilities | Center a bounded task console (such as Calculator's keypad or Screenshots & Recording's options) **both horizontally and vertically** (using ~44% top / 56% bottom vertical optical balance) instead of pinning controls flush to the top with an empty void below. Frame a centered form console on a subtle raised card (`12–16` radius, `1`-unit rule) when surrounded by extra `window` margin |
| Lists and libraries | Keep list-detail columns within their existing maxima. For a stand-alone collection add useful metadata or grid columns before stretching rows. Cap a simple one-column text list at the form maximum |
| Photos, diagrams, boards and video | Give the canvas, spatial board and timeline the remaining room while preserving aspect ratio. Respect manual zoom and recompute only an active Fit |
| Source, Terminal, spreadsheets and fixed-layout documents | Preserve column alignment, user wrapping choices and authored page geometry. Use horizontal scrolling within the content when needed |

For proportional prose use the measured mean advance of a representative localized sample in the effective font at the current text scale and zoom. Multiply by `layout.readingColumns` and cap at the available width. Keep the sample stable during reading. For scripts with different line-breaking conventions use an appropriate localized measure. Never insert line breaks into the source or expand the window to reach the target.

**Rejected** — Enlarging every row or dropdown across an ultrawide display leaves labels, values and buttons thousands of units apart and makes readers lose their place between lines. Pinning a compact utility to the top-left or top-center of a maximized window leaves half the screen looking unfinished.

### Minimum bounds and small windows

**Enforce a real minimum window size first; scroll content panes, never window chrome.** Nobody benefits from dragging a window down to an unusable sliver or a single pixel.

* **Resizable windows.** Publish an explicit minimum size through `xdg_toplevel_set_min_size` (`setContentMinSize:`). Adaptive apps target **320 logical units** of width (`layout.compactMin`, scaled with enlarged text) and a task-appropriate minimum height (`320–480` units) where panes collapse cleanly (`Navigation → List → Detail` with `Back`, and secondary toolbar items folding to row 2 or an overflow menu) with zero horizontal window scrolling and zero clipped controls. Specialized surfaces (Calculator keypads, capture consoles, multi-pane IDE designers) set their measured usable floor so controls never overlap.
* **Fixed-size utilities and dialogs.** Transient pickers, floating mini-controllers and fixed panels created without `NSResizableWindowMask` (such as Clipboard History, Now Playing and modal/utility prompts) must publish matching `min_size == max_size` on Wayland (`xdg_toplevel_set_min_size` and `xdg_toplevel_set_max_size`). The compositor disables interactive edge resizing, Maximize and tiling on fixed-size windows. Even so, lay out subviews relative to live bounds so forced compositor geometry cannot clip primary actions.
* **Keep window chrome stationary.** When content exceeds the available height—or when a small display or forced tile configures a window below its preferred height—scroll the **content body** inside its pane below the stationary 48-unit header. Never wrap `LumenHeader` or window controls inside a scrolling viewport, and Ensure custom root views overriding `resizeSubviewsWithOldSize:` invoke `super` so the header tracks the window width.

**Rejected** — Allowing arbitrary shrink-to-1px with outer horizontal and vertical scrollbars around the entire window hides Close and Maximize and turns accidental corner drags into broken postage-stamp windows.

### Open Beside

**Window → Open Beside** compares the selected item with the current view. Expose it in item and tab context menus and [Actions](actions.md). Open one new view on the trailing side and retain the source on the leading side. Request keyboard focus for the new view using the initiating action. If activation is denied, keep focus in the source. Examples include comparing two messages, keeping two folders open and editing opposite ends of the same report.

* **Choose the target.** Use the invoked item or a single selection in a collection. In a document, open another view of the current document. Disable the command for ambiguous selections and single-instance utilities. Ordinary Open still focuses an existing editable file. New Window starts an independent task.
* **Place the pair.** Use the same [tile group and divider](tiling.md#living-with-a-group) as manual placement. Skip the window chooser because the app has supplied both views. The compositor splits the available area on the source output equally, honoring each window's measured minimum. Mirror the pair in RTL. If the split needs adjustment, give the constrained window its minimum and the other the balance. Never displace unrelated tiled windows. When the pair cannot fit or placement is unavailable, use a new tab in the source with an accessible explanation. If tabs are unavailable, request normal window placement. Clients never set absolute Wayland coordinates.
* **Share content.** One editable document has one model, revision sequence, undo history, dirty state, writer and recovery record. Each view has a stable ID, window and tab position, caret, selection, scroll, zoom, navigation and inspector state. Transform inactive anchors through edits. Never scroll the other view to the active caret. Undo in either view acts on the latest document edit.
* **Close and recover.** Closing one view preserves work in the others. Ask about unsaved changes only when explicitly closing a tab (or retiring one of several open document windows) holds the last view of a dirty document. Closing the app's last window parks the workspace silently. Closing several views together lists each affected document once. Restore one model with its saved views and [let the shell place them](#shell-responsibilities). A deliberate tab or secondary-window close removes only the closed view from replay.

Use [LumenKit linked views](../../kit/README.md#linked-views-and-local-versions) for native implementations. **Acceptance.** In Editor, open the same Markdown file beside itself. Show Source in one view and Formatted in the other. Edit a heading in Source, undo it from Formatted and change zoom in just one view. Quit and reopen. Both views recover from one draft. Repeat without compositor placement support and verify a linked tab opens with a spoken explanation.

**Rejected** — Creating a second editable copy just to compare pages invites conflicting saves. Relying on tabs alone makes simultaneous comparison impossible.

### Mail and Notes

At **872 and above** show three panes. Start with 224 navigation and 320 list. Give all remaining space to detail. Shrink navigation to 192 first, then list to 280 to preserve detail at 400. Clamp saved widths to those minima and maxima of 320 and 480.

At **680–871** hide navigation behind a labeled Folders button opening a popover. Shrink list as necessary.

**Below 680** show one page at a time, Folders → Inbox → Message, with a visible Back command named for the previous page. Reopen at the current depth. Never select the first row merely because the width changed.

Use [persistent folder counts](#feedback-must-never-move-the-work) for unread mail and saved drafts. Use 36-unit single-line rows and 72-unit message rows. In Mail show sender and time, subject, then one preview line. Use a dot plus semibold sender for unread. On selection update the reader in place. Keep focus in the list for arrow navigation. Return enters detail. Escape from detail returns to that row after transient UI closes. When deleting a row select its next sibling, then previous, then show an empty state. Retain scroll and selection per folder. Discard late responses for a previous selection.

### Documents and inspectors

Open related documents as tabs in the last active document window. Hide the tab row when only one document view remains in the window. Follow [tab and navigation rules](controls.md#tabs-and-navigation) for browsing. Ctrl+N creates an untitled document, Ctrl+Shift+N creates a window. Opening an already open file selects its most recently active view. Use [Open Beside](#open-beside) for an additional view. Present **Find** inline above the canvas without covering the match. Show zoom and encoding in a quiet status row only when useful. Never encode a dirty flag in the filename.

**View → Show Inspector** toggles a 280-unit trailing pane. Reserve its width only if all current panes still fit their minima. Otherwise overlay from the trailing edge with a visible close button and Escape, capped at width minus 16. Leave the main view usable. Below 560 units, replace the overlay with a properties page with Back. At 320 units all core tasks must remain reachable without horizontal window scrolling. Keep an 8-unit hit region over a 1-unit splitter, allow keyboard adjustment by 8 and double-click to reset.

### Defaults and remembered choices

**A routine task should work the first time without a preference question.** Choose a useful, reversible default. Put the setting where someone would look for it later. Use System Settings for desktop-wide behavior and App → Settings… for one app. Show the effective value, apply changes immediately and remember them across launches, reboots and updates.

* **Use the default silently.** Skip first-run questionnaires, recurring checkboxes and “Don’t ask again” for routine behavior. For example, open web links in the browser chosen in **System Settings → Default Apps** without showing an app picker each time.
* **Ask once when there is no safe default.** Ask at the first action that needs the choice. Explain what will be remembered, for whom and where to change it. Save an explicit answer in the same setting that controls future use. Cancel and Escape leave it unset. After cancellation, ask again only when the user retries that action.
* **Keep exceptions local.** Opening one file with another app leaves the file association alone. A one-time override expires with that use. Never infer a new default from repetition.
* **Keep consent specific.** Leave optional collection such as [clipboard history](#clipboard-history) off until enabled. A past confirmation cannot authorize a new destructive action, grant a new permission or bypass authentication.

**Rejected** — A prechecked box still asks everyone to read it and decide whether it applies this time. Move the decision to Settings and keep it there.

### App Settings

Use **App → Settings…** and Ctrl+Comma to open one modeless window per app. Bring it forward on repeat. Use a 640-unit initial width, 24-unit margins and labeled rows with help below. Up to three groups share one scrolling page. From four groups use a 192-unit category list with search above it, collapsing to category → page below 640. Keep search and the last page while the window is open. Respect the [wide-window form limit](#wide-windows) and apply reversible changes immediately. Show pending state for asynchronous writes, revert failed values with a reason and provide per-group Restore Defaults. Use a sheet for a risky change. No global Apply button. System-wide choices link to [System Settings](../../desktop/LumenSettings.m) through its existing [service bridge](../../desktop/settings.py).

Use sentence case for labels and explicit verbs for actions. Include one useful next action in an empty view. Distinguish empty, loading, no matches, offline and error. During refresh keep readable results on screen with an “Updating…” status. For unknown work beyond 300 ms show activity, then progress with units when known. Offer Cancel when cancellation is safe.

**Rejected** — A three-pane template for every app makes an empty folder column the first thing someone sees when opening a text file. Floating inspectors can detach visibly from the selection they edit. Modal preferences prevent checking a change against the document.

## 6. Save and resume

**Automatic draft recovery is mandatory. Changing a named file on disk is a separate permission.** Never say “Saved” for a private checkpoint. Use “Draft saved locally”, “Saved”, “Sync pending” and “Couldn’t save” only for the state each describes.

Use [Version History](safety.md#version-history) to recover earlier content after a successful save. Apply the [offline and reconciliation rules](safety.md#working-through-an-outage) to account data. A local save and a confirmed remote write are separate events.

### App responsibilities

1. On the first edit assign an opaque stable document ID. Keep the display name independent. For untitled text, derive a temporary name from the first meaningful line, preserving “Untitled” when blank. Use a sanitized version as a Save As suggestion only.
2. Increment a revision on each committed edit. Ordinary typing commits as entered. A [provisional gesture](controls.md#standard-controls) never enters a checkpoint, even if held beyond the deadline. Continue saving earlier committed edits during the gesture. Start a private checkpoint within **750 ms of the first uncheckpointed edit**, even during continuous typing. Serialize a consistent revision off the input path. Queue the newest revision behind a busy writer. On focus loss, tab switch, close, quit, logout and suspend request, flush pending work immediately. A crash can lose edits since the last completed write.
3. Keep one writer per profile. Use private app state directories (0700) and files (0600). Write a new draft, sync it and its directory, then write and sync a new versioned manifest referencing completed drafts. Atomically replace the live manifest and sync its directory before collecting obsolete data. Retain the previous valid generation until commit. Record document ID, revision, source identity and version, content or recovery reference, encoding and line endings once. Store a list of [view records](#open-beside) for that document, including selection, scroll anchor, zoom, tab order and window ID. Do not serialize passwords, access tokens or private-mode contents. Disclose that local recovery is unencrypted.
4. For user-owned files, **Auto Save to File defaults off**. [Export](workflows.md#open-save-and-export) creates a separate derivative. Check [project inputs](workflows.md#project-inputs) before rendering. Ctrl+S writes now. First save asks for a destination. Opt-in Auto Save writes eligible named files after 2 seconds idle. Verify the original is unchanged, preserve metadata and encoding, reject unsafe link replacement and lossy conversion. Use atomic local replacement. A changed, missing or inaccessible source stops automatic writes. Keep both versions and offer **Review Changes** and **Save a Copy…**. Never recreate a missing original silently.
5. For app-owned notes and mail drafts, save locally without a switch. Sync only under the account's policy. Local success survives offline use. Reconcile by stable ID and revision. Keep conflicting copies for unresolved changes. Never send, publish, print, run a command or resubmit a transaction during restore.
6. Mark only the revision actually saved as clean. On disk full or permission failure keep the dirty mark, a persistent error and a retry or alternate destination. Apply [partial completion and retry](workflows.md#jobs-and-partial-completion) per item. A failed flush blocks voluntary quit and close until the user saves elsewhere or explicitly discards. Tell the session manager about unsaved work when possible. Never claim a forced shutdown was safe.

| Intent | Result |
| --- | --- |
| Explicitly close a dirty tab (`Ctrl+W` / tab Close), or retire one of multiple open document windows holding the last view of a dirty document | List each affected document once in the same sheet when Auto Save has not written it, including non-empty untitled scratch tabs so drafts are never deleted by mistake. Offer Save, Cancel and Discard Changes. On canceled Save As keep the tab open. Close only after each item is resolved |
| Close a composer, record or appointment editor, or non-destructive viewer | Flush the local draft and close the window immediately with no prompt. Discard Draft or Revert to Original is a separate explicit command |
| Close the app's window (`×`, `Alt+F4`, `Ctrl+Shift+W`), Quit or log out | Flush and retain open tabs, active form drafts and unfinished work, including untitled tabs, and exit immediately with no prompt. Show `"Close without saving?"` (`Cancel` default, `Close Without Saving` destructive) only if flushing recovery storage fails |
| Relaunch | Read the newest valid generation, reattach unchanged sources, restore open tabs and unfinished drafts marked modified, and open any newly requested files alongside them (deduplicating by identity). Present orphaned drafts under Recovered with Save As |

Clear crash recovery data only after durable save of the matching revision or explicit discard. Commit removal from the recovery manifest before acknowledging discard. Empty untouched tabs need no recovery. See [Editor recovery](../../editor/README.md#saving-and-recovery) and [Mail's composer](../../mail/LumenMail.m).

### Shell responsibilities

**New personal profiles default to Ask to restore previous session.** Change it in **System Settings → Desktop & Dock → When I log in**. Offer **Always restore previous session**, **Start with an empty desktop**, **Automatic** and a specific startup app there. On upgrade migrate the earlier `Restore my previous session` setting to **Ask to restore previous session** and preserve explicit choices including **Automatic**, an empty desktop and a chosen app. Never promote a one-time choice to a preference, and never ask about startup during Log Out, Restart or Shut Down.

With either restore choice enabled, checkpoint changed workspaces every 30 seconds and on orderly exit. After authentication, **Always restore previous session** consumes the snapshot and reopens eligible windows from the last complete checkpoint immediately, including after a crash. **Ask to restore previous session** presents a centered **Welcome back** card on the desktop when the last complete checkpoint has at least one eligible window, previewing the apps to reopen with **Restore** focused as the primary action (`Return`) and **Start Fresh** as the secondary action (`Escape`). Hold periodic checkpointing while the card is waiting so an empty desktop never overwrites the pending snapshot. Launching an app or opening **All Apps** or **System Settings** dismisses the card as **Start Fresh**. With no valid or restorable checkpoint, start empty with no question, countdown or toast.

Changing away from restore clears the shell checkpoint. Choosing **Start Fresh** or disabling restore must never delete app drafts. Recover unfinished work on the next deliberate app launch. Preview and disposable demos use private temporary data only.

Keep [device continuity](workflows.md#continue-on-another-device) separate from login. The shell owns placement. Store an ordered list of desktop IDs and opaque window IDs, output identity, last unmaximized frame as fractions of the usable work area, maximized/minimized state and last key window. Native apps persist the same opaque IDs with their own tab state and associate them with returning toplevels through the session bridge. Scope each ID to its desktop ID. Keep titles, contents, selections and credentials out of the shell snapshot. Do not persist live surface handles. This requires extending [today's app-level matching](../../desktop/session_restore.py). Never match by title. For clients without IDs, match in app creation order, leave ambiguous windows to normal placement and let the client restore its own content.

Consume the private snapshot before replay to avoid a crash loop. Launch each eligible app once. Do not resurrect dialogs, authentication, capture, camera, hung apps or background jobs. Restore normal geometry first, then [tile groups](tiling.md#displays-and-recovery), then maximize, then minimize. Apply final focus once unless the user has already acted. A panel restart rebuilds from live surfaces and never launches the workspace again.

For a new work area compute `x′ = newLeft + (x − oldLeft) × newWidth / oldWidth`, scale width by the same ratio and use heights for y and height. Round once and clamp the entire frame inside the work area. Reflow oversized content. If the display is missing, use the active output. Remember the intended display and return on reconnect unless the user moved or resized the displaced window. Wayland clients request size and acknowledge configure. They do not set global coordinates.

**Rejected** — Writing every keystroke to the source can trigger builds and synchronize half-written work. A shell snapshot alone cannot recover a paragraph typed since login.

## 7. Type, icons and cursors

Use **Inter** for UI and **DejaVu Sans Mono** for code and Terminal. The [Debian theme dependencies](../../login/dependencies) already supply both. Use Noto Sans, then DejaVu Sans, then system sans for missing UI glyphs. Mono falls back to Liberation Mono, then system monospace. Resolve missing scripts through fontconfig and emoji through Noto Color Emoji. Respect the user's chosen family and baseline. Use real faces, natural tracking, tabular figures for changing numbers and sentence case for prose. Do not substitute the UI font into authored content.

| Role | Size / line height | Weight | Use |
| --- | --- | ---: | --- |
| Caption | 12 / 16 | 400 | Dates, secondary counts |
| Label | 14 / 20 | 400 | Menus, rows, fields, buttons |
| Action | 14 / 20 | 600 | Window title, primary button, unread sender |
| Body | 16 / 24 | 400 | Reading and prose editing defaults |
| Code | 14 / 22 | 400 | Source, terminal, aligned identifiers |
| Heading | 18 / 24 | 600 | Sheet title, section heading |
| Title | 24 / 32 | 600 | Document or page title, once per view |

**UI icons** use a 20 × 20 grid with a 16 × 16 live area, 1.75 stroke, round joins and caps. Optically center asymmetric shapes. Snap straight edges after scaling. Use current text color. Fill denotes a selected state only with a second signal such as a check. Mirror directional navigation in RTL, keep media transport, clocks, logos and window glyphs fixed. Pair unfamiliar symbols with text. Give every icon-only action an accessible verb and a tooltip with its shortcut.

**App icons** use a 128 × 128 master with 12-unit safe margins. Give the object a recognizable silhouette and one identifying detail. No common enclosing tile, embedded app name or fake desktop shadow. Redraw 16 and 24 pixel variants, check at the 40-unit dock size and install under the desktop ID in hicolor.

**Cursors** use one high-contrast Xcursor family with a dark core, white keyline and transparent surround. Default 24 logical units, user-scalable with 24/32/48/64/96 raster sizes and standard aliases. Match compositor and client scale. Keep the arrow hotspot on its tip, I-beam on its center, hand on its fingertip and resize cursor on the boundary. Use pointer hand for links, arrow for buttons, I-beam for selectable text, open/closed hand for panning and directional resize on splitters. Use progress only while input still works, wait only over a blocked surface. Never hide the pointer during a wait.

**Shake to locate cursor.** Rapidly shaking the pointer back and forth (**≥ 3 direction reversals within 450 ms** covering at least 220 logical units total with strokes ≥ 24 logical units) temporarily magnifies the compositor cursor smoothly up to **`2.5×–3.0×`** (default **`2.75×`**) driven by **`spatialFast`** spring physics (`ω = 38 s⁻¹`, `ζ = 0.72`). Keep **hotspot alignment exact** throughout magnification and decay by scaling the hotspot proportionally to the rendered cursor buffer and selecting high-resolution Xcursor rasters. Once shaking stops (after a brief ~200 ms hold), decay smoothly back to **`1.0×`** within **~600 ms** without shrinking below `1.0×`. **Never trigger**—and immediately cancel back to `1.0×` if active—while any mouse button is pressed, during drag-and-drop, during active interactive window move or resize, under active pointer constraints or a locked pointer (games and 3D viewports), while the cursor is hidden or the session is locked, or when **Reduce Motion** is active. Never hijack a cursor shake to open an assistant, search field, or popup.

**Rejected** — A display face, multicolor toolbar icons and animated cursors each compete with document hierarchy. Save illustration for app identity.

## 8. Input and accessibility

### Command ownership

The compositor reserves shell accelerators. In AppKit use the backend's Control-to-Command mapping once. Display **Ctrl**, never a Command symbol. Respect layout, Compose, AltGr and input-method preedit. Do not dispatch a shortcut twice through both the panel and the focused app. A terminal passes ordinary Ctrl sequences to the PTY and uses Ctrl+Shift for its own editing commands.

| Scope | Binding | Contract |
| --- | --- | --- |
| Shell | Super, Super+Space, Super+L | All Apps on unchorded release, next input layout, lock |
| Shell | Alt+Tab / Alt+Shift+Tab | Cycle windows and [tile groups](tiling.md#living-with-a-group) by recency, release Alt to commit, Escape to cancel |
| Shell | Super+F10, Super+F9 | Focus panel, focus dock. Arrows move, Return opens, Escape returns |
| Shell | Super+/ | Find [Actions](actions.md) for this selection, app and desktop |
| Shell | Super+N | Toggle Notifications and [Activities](#activities) |
| Shell | Super+V | Open Clipboard History |
| Shell | Alt+D / Super+D | Toggle opt-in [On-Device Voice Dictation](#on-device-voice-dictation) when enabled in Settings |
| Shell | Print, Ctrl+Shift+Esc | Capture controls, Activity Monitor |
| Window | Alt+Space, Alt+F4, F11 | Window menu, request whole-window close, toggle full screen |
| Window | Super+Z | Toggle [Arrange Windows…](tiling.md) for the focused window |
| Window | Super+Arrow | Tile the focused window against the corresponding edge. Leave Alt+Arrow available to applications |
| App | F10, Shift+F10 | Focus app menu, open selection context menu |
| App | Ctrl+N / Ctrl+Shift+N, Ctrl+O | New object / window, Open |
| App | Ctrl+P | Print… in apps with printable content |
| Navigation | Ctrl+L, Alt+Left / Alt+Right, Alt+Up | Edit location, go Back / Forward, go to the parent in a hierarchy outside text editing |
| App | Ctrl+S / Ctrl+Shift+S, Ctrl+Comma | Save / Save As, Settings |
| App | Ctrl+W, Ctrl+Shift+W, Ctrl+Q | [Close tab or window, Close Window, Quit](#purposeful-lifetime) |
| Selection | Ctrl+Z / Ctrl+Shift+Z, Ctrl+X/C/V/A | Undo / Redo, Cut, Copy, Paste, Select All |
| Editing | Ctrl+Shift+V | Paste as Plain Text in editors, Paste in Terminal |
| Navigation | Ctrl+F, F3 / Shift+F3 | Find, next / previous match in the [active scope](controls.md#search-and-return) |
| Navigation | Ctrl+T, Ctrl+Tab / Ctrl+Shift+Tab, F6 / Shift+F6 | New tab, next / previous tab, next / previous region |
| View | Ctrl++ (also Ctrl+=), Ctrl+-, Ctrl+0, Ctrl+9 | Zoom in, out, actual size, fit whole object |

The focused [compound control](controls.md#forms-and-records) handles composition and suggestions before a form default. Route [hardware playback keys](controls.md#playback-and-precision-editing) through the shell. Tab and Shift+Tab move in reading order. Arrows move within a compound control, Space toggles, Return activates and Escape unwinds one layer. Use F6 to leave a text editor that consumes Tab. Keep Back distinct from Undo. Provide menu access to all commands and a non-drag route to reorder, resize and move. Never make a gesture the only path.

### Text selection

**A mouse selection is a keyboard selection.** Press at the start, drag to the end, release and press Shift+Left to trim the last character of a forward selection in left-to-right text. Keep holding Shift and move past the starting point to select in reverse. No mode switch or extra click.

Store an anchor and a moving end in document coordinates. Derive the ordered half-open range for drawing and editing. A sorted `NSRange` alone loses direction. Preserve both ends across soft wrapping, page loads, zoom and temporary focus changes. When they meet, keep the anchor through the next extension. Expose selection changes to assistive technology.

| Input | Result |
| --- | --- |
| Single press outside the selection and drag | Set the anchor at the nearest insertion boundary. Extend immediately by grapheme. Release keeps the moving end active |
| Double click, triple click | Select a word, then a logical paragraph. Extend a drag by the same unit. For fixed-layout text without paragraphs use a rendered line |
| Shift+click | Move the active end to that point, keeping the anchor |
| Shift+Left/Right, Ctrl+Shift+Left/Right | Extend by one visual grapheme or one word using the text layout engine. Never split combining marks, emoji sequences or surrogate pairs |
| Shift+Up/Down, Shift+Home/End | Extend by a visual line at the remembered horizontal position, or to the start/end of this visual line |
| Ctrl+Shift+Home/End | Extend to the start/end of the entire document, including unloaded pages |
| Plain Left/Right | Collapse to the corresponding visual edge without moving another character |
| Ctrl+A | Select all of the focused field, document or list. In a message body select the message text, never the mailbox |

Use the system multi-click interval. A drag over a link selects text. Follow the link only on a click released on the same link without extending a selection. Preserve the highlight when a menu opens. Show inactive selection when focus leaves and restore its active end on return. Keep selection paint separate from search matches and authored formatting.

**Context menu.** Offer [Actions…](actions.md) after the standard groups for an eligible selection. Secondary click inside the range keeps it. Outside it, place the caret at the hit point and clear the old range. Secondary click alone never pastes or opens a link. Shift+F10 and the Menu key open at the active end without moving it. Escape returns focus to the same control.

* Editable text uses **Undo · Redo** / **Cut · Copy · Paste · Paste as Plain Text · Paste from History…** / **Select All**. Separate groups with rules. Disable invalid actions in place. Append document actions after these groups.
* Read-only selectable text uses **Copy · Select All**. Add Copy Link Address on links. Password fields allow Paste and Select All, suppress export, history, drag and previews.
* Terminal uses Ctrl+Shift+C/V for its local clipboard. Preserve the PTY's Ctrl+C and Ctrl+V. Extend an existing local selection with Shift+arrows in normal scrollback. Respect application mouse reporting and alternate-screen keys. Shift+drag overrides mouse reporting for local selection.

**Rejected** — Resetting the anchor when switching devices forces people to repeat a long selection just to correct one character.

### Copy, cut and paste

**Copy keeps the selection.** Once the pasteboard accepts the data, strengthen the existing selection wash by 12 percentage points, then ease back to its resting value over **250 ms** with the direct curve. Use the original base, preserve text contrast and never invert the glyphs. Repeated copies restart one pulse. Never clear the range, scroll, play a sound or show a toast. Announce “Copied” once without reading the contents. With reduced motion show a stationary check beside the active end for 750 ms. Use that same check at the invoker for Copy Link Address when no range is visible. Clear the cue when its target changes.

* **Copy** publishes an immutable snapshot. Empty range disables Copy and Cut. A failed write leaves the selection and document intact, with a local error and no success cue.
* **Text Cut** deletes only after successful publication. Place the caret at the former start. **Paste** replaces exactly the current selection or inserts at the caret. End just after the insertion. Each action is one undo step. Undo restores the prior selection and leaves the clipboard alone.
* **Ctrl+Shift+V** inserts plain text in editors. Normal Paste chooses the richest safe representation the destination supports. Text sources always offer UTF-8 plain text. Never execute embedded content or fetch remote resources on paste. Preserve meaningful whitespace. A plain field never imports markup styling. Terminal sends plain text with bracketed paste and control-byte filtering, following [command-session paste rules](workflows.md#review-a-changing-target).
* Validate advertised types without reading clipboard contents when building menus. Retrieve asynchronously on demand. Bind the request to the originating document, revision and selection. Abort on target change, stale offer, timeout or unsupported data. Keep existing content on failure. Do not delete the selection while waiting.

**File Cut** follows the [pending move contract](workflows.md#collisions-and-moves). Clipboard publication alone never removes a file.

**Linux selections.** Keep the explicit clipboard and [PRIMARY](https://wayland.app/protocols/primary-selection-unstable-v1) independent. On a supporting seat, completing a nonempty ordinary text selection updates PRIMARY only. Middle click in editable text inserts PRIMARY at the pointer without replacing a different selection. A missing PRIMARY is a no-op. Never substitute the regular clipboard. No pulse or history entry for merely selecting text. Preserve middle-click commands on tabs and links. Secure fields never participate in PRIMARY. Treat a password paste as private even when the clipboard source did not flag it.

**Rejected** — A toast on every copy obscures work. Clearing the highlight breaks correction and repeat copying. Automatically replacing Ctrl+V's contents on selection makes it impossible to select a paste target safely.

### Clipboard history

**Super+V** opens the shell's searchable history for this seat. The star menu, **Edit → Paste from History…** (showing **Super+V** in both global and editable-text context menus while keeping the accelerator owned by the compositor) and an optional top-panel indicator reach the same picker. History starts **off**. While off, show **Enable Clipboard History** in the empty picker and explain that copied text and images, including unmarked secrets from other apps, may be retained. Never prompt during Copy or Paste. The picker and **System Settings → Clipboard → Clipboard History** share one switch. Remember the switch across logins. Start each session with an empty list. Record only future eligible copies and cuts. Never backfill the current clipboard.

* Keep at most **20** distinct entries across text and images, newest first. Allow **64 KiB** of UTF-8 per text item. Skip oversized entries whole. Deduplicate by exact contents. Retain in session memory only. Exclude PRIMARY, drags, secure and private sources, sensitive-marked offers and history's own republished offers. Never sync, serialize, index for All Apps or log contents. No clipboard bridge across the host, personal, Preview and demo boundaries.
* **Show in top panel** defaults on while history is enabled and can be turned off in **System Settings → Clipboard**. Tie panel visibility to the setting rather than clipboard non-emptiness so status targets never shift on Copy. Draw an empty clipboard outline at zero entries and inner text lines when entries exist, exposing the item count in the accessible name without passing clipboard bytes or types into the shell. Primary activation opens the picker; secondary click opens **System Settings → Clipboard**.
* **Remember Images** defaults on when history is enabled. Turning it off stops image reads and removes stored images, preserving text and the regular clipboard. Never read a private or file offer, including a mixed one. Prefer PNG over JPEG. Never collect a fallback string from an image offer. Skip malformed images and images over 16 MiB, 24 million pixels or 16,384 pixels on either axis. Cap original image data at 48 MiB by evicting the oldest images first.
* Show a thumbnail with format and pixel dimensions. Expose those details to search and assistive technology. **Copy Image** restores the original format and bytes. Return performs that action even in a native text field. Let the user paste into an image-capable destination.
* Open beside the invoking caret when known, otherwise centered on the active output. Give focus to local search. Show two lines of preview per text entry. Arrows navigate. Delete removes the selected entry. Offer Clear History and Turn Off. Clear History preserves the independent current clipboard. Screen lock immediately dismisses an open picker, cancels in-flight reads and pending insertions, and suspends collection while locked, retaining committed session entries across unlock unless **Clear when screen locks** (default off) is enabled. Abnormal shell restarts reconnect to the surviving seat helper without touching disk; logout, disabling history and seat-helper termination purge the list and query. Escape restores focus without changing the clipboard.
* For text in a participating native destination, **Return pastes once** through its normal plain-text action at the captured insertion range. Revalidate the original target after focus returns. Cancel if it changed. Keep the current clipboard intact. For a foreign or unknown destination, label the action **Copy** and show “Paste in the app with its usual shortcut.” Return copies that entry to the regular clipboard. Never simulate keystrokes. Offer Copy explicitly in the native picker too.
* One trusted session service observes eligible offers. Only the shell renders the list. Apps receive the selected item only on explicit user action. Do not enable history for a seat without the required clipboard access.

**Rejected** — Persistent automatic collection on disk would make copying a password an invisible storage decision. Showing or hiding a panel icon on clipboard non-emptiness shifts neighboring targets on the first copy while failing to help before history is enabled.

### On-Device Voice Dictation

Inspired by Googlebook OS's *Rambler*, **On-Device Voice Dictation** turns explicit push-to-talk speech into clean punctuated prose strictly locally with zero cloud requests, no background wake-word listening and zero retention of spoken audio or text.

* **Opt-in only.** Dictation starts **Off** in **System Settings → Input Devices → Dictation** (searchable via `Ctrl+F` with keywords `"dictation voice speech whisper microphone rambler typing"`). No microphone stream is ever opened until dictation is enabled and explicitly triggered with **Alt+D** / **Super+D** or the user-authenticated `$XDG_RUNTIME_DIR/lumen-dictation.sock` (`$LUMEN_OUT/toggle-dictation`) control path.
* **Hardware privacy integration.** While listening, dictation records from the default PulseAudio/PipeWire input source into a private `0600` WAV buffer inside `$XDG_RUNTIME_DIR/lumen-dictation/`—automatically lighting up the top-panel green **Hardware Privacy Pill** (`Voice Dictation using Microphone`). The microphone stream closes and the temporary audio buffer is unlinked immediately on commit (**Done** / **Return**), cancel (**Escape**), focus loss, error or screen lock. Spoken audio and dictated text are never logged, persisted to disk or passed through command-line arguments.
* **Hardware-conscious local engines.** Prefer Vulkan GPU `whisper-cli` (`whisper.cpp`) with quantized GGML models (`ggml-large-v3-turbo-q5_0.bin`, `ggml-medium.en-q8_0.bin` or `ggml-small.en-q8_0.bin` under `~/.local/share/lumenstep/whisper/`). Otherwise use `faster-whisper` strictly on physical cores with `cpu_threads=8`, `compute_type="int8"`, `vad_filter=True` and `nice -n 15`. Model downloads are explicit user actions in personal online sessions, reported in [Activities](#activities), verified by SHA-256 and blocked offline or in Preview/demo sessions.
* **On-device prose cleanup (`Clean up speech`).** Enabled by default (turn off to commit raw unedited transcripts). Before commit, the local prose refiner:
  * Strips conversational fillers and vocal hesitations (`"um"`, `"uh"`, `"er"`, `"like, you know"`, `"sort of"`) and repeated word stutters (`"the the"` → `"the"`).
  * Resolves natural mid-sentence self-corrections (`"meet on Tuesday, no wait, Wednesday"` → `"Meet on Wednesday."`, `"at 3 PM, actually 4 PM"` → `"At 4 PM."`, and `"scratch that"` clause removal).
  * Formats spoken structural cues (`"new line"`, `"new paragraph"`, `"bullet point …"` → `- `, `"action item …"` → `- [ ] `) and applies sentence capitalization and smart punctuation without requiring users to speak `"period"` or `"comma"` for every pause, while still honoring explicit `"comma"`, `"period"`, `"colon"`, `"semicolon"`, `"question mark"` and `"exclamation point"`.
* **Floating dictation pill.** Centered above the Dock in both GTK and AppKit shells as a compact, non-focus-stealing raised overlay (`440 × 84` inside its shadow frame, `ON_DEMAND` keyboard mode so focused text fields keep their caret until **Return** or **Escape** acts on the pill). It renders a 7-bar live audio waveform driven by real microphone RMS peaks (`0 ms` stationary level indicator under Reduce Motion), tabular elapsed seconds (`0:08`), a status indicator and label (`Listening…`, `Refining…` or `Microphone muted`), a live partial/cleaned preview line, **`Done` (`Return`)** and **`Cancel` (`Escape`)**, and AT-SPI accessible status. Committed text is delivered via direct Wayland text input (`wtype -` over stdin) or safe clipboard fallback (`wl-copy` over stdin) when direct typing is unavailable.

**Acceptance.** Triggering **Alt+D** / **Super+D** while disabled opens no microphone stream. Enabling dictation in **System Settings → Input Devices → Dictation** and triggering it opens a private `0600` buffer, shows the floating waveform pill and lights the top-panel green **Hardware Privacy Pill**. Speaking `"um uh meet on Tuesday, no wait, Wednesday"` with **Clean up speech** on commits `"Meet on Wednesday."`, closes the mic stream, unlinks the WAV immediately and transitions the Privacy Pill cleanly to **Recently used**. **Escape**, focus loss, error and screen lock each stop capture and unlink the buffer without committing text; muting the microphone shows **Microphone muted**; **Reduce Motion** settles waveform bars in `0 ms`.

**Rejected** — Always-on wake words or cloud speech APIs violate LumenStep's explicit-invocation and zero-cloud privacy contracts. Logging transcripts or passing dictated text via process `argv` exposes private speech to process lists and session logs.

### Drag and drop

Pressing inside selected text defers collapsing the range. Release without moving places the caret. Move **6 logical units** from the press to lift the selection. The same threshold starts a row or file drag. Press outside selected text starts ordinary selection immediately. Shift+drag always extends text. Use a small noninteractive drag image with item type and count. The destination names the operation. A file badge must never predict Copy before the destination is known. Avoid text snippets and private thumbnails.

| Destination | Default action |
| --- | --- |
| Same editable document or reorderable list | Move in one undo step. Dropping inside the original span is a no-op. Ctrl requests Copy where supported |
| Different document or app | Copy. A source never loses data on an ordinary cross-app drop |
| [Files sidebar Favorites](files-sidebar.md), including the center of a shortcut | Add or reorder shortcuts only. Reject files and mixed selections. No modifier turns a shortcut drop into a transfer |
| Within Files, to a folder in the main view, a tab, breadcrumb or Locations row | Move on the same volume, copy across volumes. Ctrl requests Copy. Shift explicitly requests Move across volumes with verified copy before removal |
| Empty desktop, app tab | Detach into a new window. Preserve the view ID and document state. Remove the old tab only after the new window accepts it |
| Empty desktop, accessible files | Show the proposed Open destination before release. Open the group with its common registered handler. For mixed handlers offer Open With… and keep the originals |
| Mail dock icon, accessible files | Preview **New Message with Attachments**. Create one unsent draft with the group in drag order. Keep recipients empty |
| Read-only or unsupported destination | Reject. A named import target such as Mail attachments may explicitly accept a copy |

Treat a batch as one offer. Before accepting it, validate types, count and grants. On partial failure identify missing items, keep successful attachments and block Send until the user resolves or removes the failures. Never send on drop. Offer **Window → Move Tab to New Window** and **Compose with Attachments…** in Actions for the keyboard path. An app can detach its own tab using the explicit New Window gesture. Detachment by dropping onto the desktop needs a participating source and a shell drop target. When unsupported, reject the drop and retain the original tab.

Show a text insertion caret, row insertion line or outlined destination, plus a copy badge or forbidden pointer as appropriate. Update when modifiers change. Never silently substitute Move for Copy. During selection or drag, within 24 units of a scroll edge ramp linearly from zero to 720 units/s at the edge. Use elapsed time, stop on exit or release and never coast. Escape or target loss cancels with the original selection intact.

Use a separate drag pasteboard. Negotiate UTF-8 text and `text/uri-list` for accessible files. Reject unsupported schemes, unavailable grants and unsafe targets. Dropping a file never executes or installs it. Commit only after accepted data arrives. For a negotiated [Wayland move](https://wayland.app/protocols/wayland), the source waits for final Move and successful completion before removal. When completion cannot be guaranteed, advertise Copy only. Never change either clipboard on drag. Provide Cut/Copy/Paste and keyboard reorder commands for the same tasks.

**Rejected** — Moving by default between apps makes a mistaken drop destructive. A destination preview must tell the truth before release.

### Scrolling

**One wheel notch moves 72 logical units** at the default text scale. That is three body lines, two compact rows or one Mail message. Use the same logical distance across native panes. Multiply by the system text scale once, independent of document zoom and display pixel density. Cap one step at 75% of a short viewport. A terminal accumulates fractional rows until a whole row can move. Do not round each small event up.

| Source | Native behavior |
| --- | --- |
| Wheel | Apply distance on the next frame. Four quick notches travel exactly as far as four slow ones. More events per second give faster travel. No velocity multiplier, synthetic inertia or delayed queue |
| High-resolution wheel | Sum signed fractions. Four +30 value120 events equal one +120. A reversal takes effect immediately. Keep fractional offsets through painting |
| Touchpad | Follow both axes under the fingers 1:1 in logical surface units. On a flick, coast along the super-linear deceleration spline and ease continuously to rest. Consecutive same-direction flicks boost velocity like a flywheel; touching and pausing catches the page immediately |
| Continuous or unknown source | Apply the delivered continuous deltas once. Never infer a wheel from magnitude or invent a fling without a reliable finger stop |
| Keyboard and scrollbar | Page Up/Down moves 90% of the viewport with overlap. Dragging the thumb tracks the pointer directly. Text editing keys retain their selection semantics |

Show a scrollbar in the moving pane during mouse and touchpad scrolling. Keep the thumb reachable by pointer and expose its position to assistive technology. Showing the indicator must never change content width or rewrap text.

Route a gesture to the deepest scrollable view under the pointer without moving keyboard focus. Keep that destination for the sequence. Clamp at boundaries. Never transfer momentum to an adjacent pane, bounce a document or scroll behind a sheet. Shift+vertical wheel pans horizontally when supported. Ctrl+scroll over zoomable content belongs exclusively to [zoom](#zoom-without-losing-the-point).

**Normalize once in the backend.** Combine both axes per [Wayland pointer frame](https://wayland.app/protocols/wayland). For a wheel prefer `axis_value120 / 120`, then `axis_discrete`, then the backend's calibrated wheel fallback (15 axis units per detent for the current wlroots path). Never add the companion axis value a second time. Preserve source, timestamp, unrounded delta and per-axis stop. Apply direction settings once. Respect the toolkit's delivered momentum on foreign clients. The compositor must never accelerate them again.

**Flick physics and flywheel boosting.** Per axis, estimate release velocity from signed displacement in the last 80 ms (`scroll.sampleMs`) divided by elapsed seconds, including any pause before finger lift. Use the available gesture span if shorter. Require two distinct sample times. On finger `axis_stop` ignore speeds below 120 units/s (`scroll.launchMin`) and clamp a single flick to ±8,000 units/s (`scroll.launchMax`). Evaluate the closed-form Android/Chromium deceleration spline ([LumenFling.h](../../kit/LumenFling.h)) in 96 PPI logical surface units (`scroll.logicalPpi = 96`, `scroll.flingFriction = 0.015`, `F = 0.015 × 9.80665 × 39.37 × 96 × 0.84 ≈ 467.0127`, `k = ln(0.78) / ln(0.9) ≈ 2.3582`, `scroll.inflexion = 0.35`):

* Let `l = ln(0.35 × |v₀| / F)`. Total coast distance is `D(v₀) = sign(v₀) × F × exp(k / (k − 1) × l)` (`∝ |v₀|^1.736`, so doubling flick speed multiplies travel by `3.33×`) and duration is `T(v₀) = exp(l / (k − 1))` (`∝ |v₀|^0.736`).
* Map normalized monotonic time `τ = min(t / T, 1)` onto the cubic Bézier spline with time control points `(0.175, 0.35)` (`startTension = 0.5`, `endTension = 1.0`) and displacement control points `(0.35, 1.0)`, advancing `Δs(t) = D(v₀) × y(τ)` to exact rest (`v(T) = 0`) at `t = T` or the scroll boundary. Refresh rate never changes total travel.
* **Flywheel.** When a new finger gesture interrupts an active coast on the same window whose instantaneous velocity `|v_rem|` is at least 240 units/s (`scroll.flywheelMin`), stop the coast immediately so content locks 1:1 to the fingers and record `v_rem`. If the finger continues in the same direction and lifts into another flick within 350 ms (`scroll.flywheelWindowMs`), add `v_rem` to the new release velocity clamped to ±14,000 units/s (`scroll.boostMax`). Holding the fingers still before lifting, dragging longer than 350 ms, or moving the opposite way clears `v_rem` and leaves the view stationary.

A wheel event, pointer press, navigation key, new drag, zoom, pointer leave, keyboard focus loss or view replacement cancels momentum and clears any stored flywheel carry immediately. Reduced motion keeps direct scrolling and disables coasting. Never fling a volume control, slider, stepper, popup choice, menu choice, zoom level or mouse-reporting terminal program.

**Rejected** — Per-app multipliers mean the same notch skips several messages in one view and barely moves the next. Frame-by-frame friction changes the stopping point on a faster monitor.

### Zoom without losing the point

Two-finger scroll pans the surface under the pointer. Respect the system's scroll direction once. **Pinch and Ctrl+scroll zoom the content under the pointer.** Claim a sequence once, only over a zoomable view. Leave shell gestures to the compositor. Ignore momentum after Ctrl release. When the backend cannot deliver pinch, keep wheel, menu and key equivalents.

* Let `p` be pointer position relative to viewport, `s` the scroll offset in scaled units and `z` the current scale. Capture object coordinate `a = (s + p) / z`. For a [Wayland pinch](https://wayland.app/protocols/pointer-gestures-unstable-v1) use the start scale times the cumulative magnification. Restore the initial scale and anchor on cancellation. For wheel and keyboard use `z′ = z × 1.1^steps`, positive for zoom in. One wheel detent is one step, 120 units on a value120 axis. For continuous Ctrl+scroll without detents use 100 logical units per step. Keep fractions and consume only one representation per event.
* **Fit** on a canvas uses `fit = min(usableWidth / contentWidth, usableHeight / contentHeight, 8)` for positive dimensions. Recompute and center when the usable viewport or content bounds change. Fit may go below 25%. Disable Fit for empty bounds.
* Manual zoom starts at the displayed scale and leaves Fit. Normally clamp canvases to 25–800% and text to 50–400%. When starting below the canvas minimum, use the starting scale as a temporary floor until reaching 25%. Apply `s′ = a × z′ − p` then clamp to scroll limits. For example, an offset of 300, pointer 100 and scale 1 give offset 340 at 1.1. The same point remains at 100.
* For reflowing text capture the character and its viewport displacement, relayout, then scroll that anchor back into place. Keyboard zoom anchors on a visible caret, otherwise viewport center. Reset means 100% of the user's baseline. Preserve per-document zoom. Never scale the application chrome as document content.

### Shared implementation

Keep one selection and edit-command implementation in LumenKit for custom views. Adapt standard AppKit controls in [the theme](../../theme/Lumen.m) to the same behavior. Bind mouse, keys, menus and accessibility actions to those commands. Share one scroll controller across native views. App adapters supply document coordinates, text boundaries, viewport limits and edit capabilities. They must not introduce their own wheel gains, decay timers or Copy animations.

Start from [Terminal's selection and flash](../../terminal/LTTerminalView.m), [Editor's document ranges](../../editor/LEViews.m) and [Mail's reader](../../mail/LMDocumentView.m). The [Wayland scroll bridge](../../wayland/src/Source/wayland/WaylandServer+Cursor.m) collapses each pointer frame into one event that carries the source, unrounded wheel detents or surface units and per-axis stop. For a finger flick it estimates the release velocity, applies flywheel carry across rapid consecutive flicks and, for a window whose `lumenAcceptsScrollMomentum` returns YES, synthesizes the [LumenFling](../../kit/LumenFling.h) spline as flagged `lumenIsMomentum` events at the output's refresh rate, ending on any wheel scroll, press, key, enter, leave or focus loss and disabled by `LumenReducedMotion` or `LUMEN_REDUCED_MOTION`. [Lumen.theme](../../theme/Lumen.m), [LMWindow](../../kit/LumenUtility.inc) and [LMScrollView](../../kit/LumenScroll.inc) route normalized wheel steps, 1:1 touchpad deltas, subpixel remainders and momentum across both `LMScrollView` and standard `NSScrollView` panes (including hovered inactive windows) as well as custom scrollable surfaces that implement `lumenCanScrollMomentumAtPoint:`, revalidating the receiving pane on each tick and blocking discrete controls and sheets. Extend the [pasteboard](../../wayland/WaylandPasteboard.m) and [drag transport](../../wayland/WaylandDrag.inc) separately. GTK, Qt and XWayland clients retain toolkit selection, menus and scrolling. Test interchange and focus handoff without injecting native feedback into those clients.

### Access is part of the control

Expose roles, accessible names, descriptions, values, checked/expanded/disabled states, actions, parent relations and focus changes through the Linux AT-SPI bridge. A hand-painted view must expose its individual controls. Announce errors immediately, routine progress politely and only when it changes meaningfully. Verify with Orca. Never communicate a state with color, motion, hover or sound alone.

Require **4.5:1** for text and **3:1** for essential non-text indicators, boundaries and focus against adjacent surfaces using [WCAG relative luminance](https://www.w3.org/TR/WCAG22/#dfn-relative-luminance). In high contrast remove translucency and shadows, strengthen boundaries and retain focus and selection marks. Respect reduced motion and text size independently.

Use 32 × 32 minimum pointer targets and 44 × 44 for touch controls. For coarse input retain the 8-unit header inset, yielding a 60-unit header. Grow rows and bars to contain the tallest target or text plus padding. Never overlap neighboring hits. Splitter hit strips extend along the divider and also provide keyboard adjustment. Test at 1×, 1.25×, 1.5× and 2× output scales and 200% text. Recalculate minima from measured text, wrap labels and collapse panes earlier as necessary. Keep focus visible through resize, translation and RTL. Convert logical edges to buffer coordinates once at paint time. Match hit testing to those edges and redraw on output change.

**Rejected** — A Super-based app shortcut scheme conflicts with the compositor. Zooming about the center makes the reader find the same word again after every step.

## 9. Design tokens

**[tokens.json](tokens.json) is the normative numeric source.** Consume it as data in LumenKit, the theme, compositor artwork and shell renderers. The [token generator](../../kit/tokens.py) compiles spacing, size, layout, stroke, radius, type, palette, accent, opacity, motion, spring, time, scrolling and drag metrics into [LumenTokens.h](../../kit/LumenTokens.h). Run `python3 kit/tokens.py` after edits. Other token families and legacy renderers still need adoption. Map roles into [LMPalette](../../kit/LumenKit.h), [the GNUstep theme](../../theme/Lumen.m) and [shell appearance](../../desktop/appearance.py). Resolve once per appearance change. Keep instance-specific state in the view. Do not fork palettes per app.

| JSON key | Interpretation |
| --- | --- |
| `space` | 4-unit grid. 4 icon to label, 8 siblings, 12 row inset, 16 groups, 24 page inset, 32 major sections. Use 16 page inset below 680 |
| `size`, `layout`, `stroke`, `radius` | Logical units at default size except `layout.readingColumns`, a character count. Control radius 8, selection 6, window and overlay 12, dock 16, flush joins 0 |
| `font`, `type` | Ordered family lists, then [logical size, minimum line height, numeric weight]. Match rendered size across toolkits, avoiding double DPI conversion |
| `palette`, `accent`, `opacity` | sRGB #RRGGBB and fractions from 0 to 1. Use source-over on the named base. Apply shell opacity only to its background |
| `shadow` | [x, y, blur radius, spread, black alpha] with positive y downward |
| `motion`, `time` | [milliseconds, curve key], cubic Bézier control points and integer millisecond deadlines. Reduced motion changes transitions only |
| `spring` | Switch and selection-edge frequencies in inverse seconds, switch deadline in milliseconds and glyph compression as a fraction. The selection deadline uses `motion.mode` |
| `notification` | Cue and list widths in logical units, cooldowns in milliseconds, ordinary history capacity in entries and stack page size in items. `time.notification` is the visible hold |
| `clipboard`, `drag`, `scroll` | UTF-8 byte limits, logical distances, speeds in units/s and timing in ms. Convert ms to seconds before integrating motion |
| `recovery` | [App-managed Trash](safety.md#trash-and-permanent-loss) retention in days, prior versions per object and automatic milestone interval in minutes |
| `retry` | [Service retry defaults](safety.md#respect-the-service) after the initial attempt, base and cap in milliseconds, lower jitter bound as a fraction |
| `quality` | [Performance targets](native-apps.md#performance-checks) in milliseconds, percent and MiB. These are test thresholds, independent of animation durations |
| `media` | Playback seek step in milliseconds. Precision edits use project frames |
| `zoom` | Unitless scale factors. 1 is actual size. The canvas minimum governs manual zoom with the [Fit exception](#zoom-without-losing-the-point) |

For example, `type.action` maps to a 14-unit Inter Semibold face on a 20-unit line. `motion.sheet` maps to `220ms cubic-bezier(0.16, 1, 0.3, 1)`. For a property list, preserve dictionaries, arrays, real numbers, integers and booleans. Use semantic keys in Objective-C, including for custom drawing.

**Rejected** — Copying hex literals and timers into each toolkit makes a theme change require several independent corrections.

## Acceptance tests

Use fictional data on private displays. Apply the [quality tiers](native-apps.md#quality-tiers) to the affected workflows. These are adoption criteria. Existing tests provide fixtures and partial coverage. Passing today's suite alone does not establish HIG compliance.

| Exercise | Pass condition |
| --- | --- |
| [Arrange windows](tiling.md#acceptance-tests) with pointer and keyboard, resize a shared divider, unplug and reconnect an output | Preview matches placement, limits hold, untouched groups return, unrelated windows and app focus survive cancellation |
| Toggle a switch and reverse at 50 ms, then repeat with reduced motion | Approximately 0.566 travel before reversal at every refresh rate. No jump, queued toggles or movement after 180 ms from the last command. With reduced motion the thumb is already at the destination |
| [Edit and recover a calculation](controls.md#expressions-and-result-history). Leave an unfinished expression in a maximized window, allow a checkpoint, then terminate the test process and relaunch. Repeat with an unwritable destination | Preserve expression, caret, keypad mode, preferred History visibility, maximized state and normal size. Failed saves keep a visible retry action. Closing after failure defaults to Cancel. |
| Toggle Calculator between Scientific and Standard midway through a calculation. Reverse at 110 ms, type, resize and repeat with reduced motion | Display, answer and History stay fixed through the switch. The same digit buttons expand. The selector reverses in place. No stale function can fire. Resizing resolves immediately. Reduced motion shows the final layout without travel. |
| Drag a utility continuously from 1,600 to 320 units, expand again, maximize, then restore during a pane transition | Each bank collapses once per narrowing drag. Focus, answer, History and the original window size survive. Neither overshoot nor a delayed animation follows the pointer. |
| Move between three sidebar rows rapidly, then open and cancel an owner sheet during its entrance | Only the final row is selected. The leading mark and sheet reverse from the visible position. No moved hit targets, lost focus, delayed command or idle animation |
| Close one of two Editor windows with the other minimized. Restore it, cancel a dirty Close, then save and close. Repeat with a pinned and unpinned app | Minimized window survives. Cancel retains edits and focus. Last close exits, clears the line and returns the menu to the next window or LumenStep. No replay on login |
| Close Listen during playback and a project during two builds. Open Super+N, clear history, pause Listen and finish one build. Reopen the project as the second finishes | Work stays controllable without windows or new alerts. Listen exits with position saved. The remaining build keeps its badge. The reopened project survives completion with no duplicate job |
| Quit a windowless, nonresumable export from the dock. Cancel, then repeat and confirm. Repeat with a failed stop and a restarted panel | One review names the loss. Cancel preserves progress. Exit waits for confirmation. Failure stays actionable. Reconnection restores each live control once |
| Close Mail with sync enabled, then close a foreign client that stays in the tray | Neither owns keyboard focus or an active header. Mail UI exits. Sync continues without sending recovered drafts. The foreign client retains its own controls |
| Run the [recovery and offline scenarios](safety.md#acceptance) | Recover after notice expiry and restart. Preserve newer edits. Observe request counts and deadlines. No silent loss or duplicate effect |
| Run the [Actions scenarios](actions.md#acceptance), [device handoff checks](workflows.md#continue-on-another-device) and [native authoring exercise](native-apps.md#what-projectcenter-must-make-easy) | Scope, authorization and keyboard paths hold across both shells. Unavailable optional services never block local tasks |
| Resize Mail and Settings from 320 to 3440 units at 100% and 200% text. Repeat with RTL. Compare Terminal | The reading column follows the measured 72-character target. Settings fields stay within 720 units. Terminal preserves its own columns. No lost caret or selection |
| Maximize Screenshots & Recording, Mail Compose, Fonts, Watch and Store at 1920 × 1200, then shrink each resizable app to its minimum and attempt to resize or maximize a fixed-size picker (Clipboard History, Now Playing) | Resizable windows clamp cleanly at their published `min_size` with stationary headers and no outer chrome scrollbars. Single-surface utilities center horizontally and vertically; composers and stage controls cap to readable measures; fixed-size pickers lock `min_size == max_size` and refuse maximize |
| Open a report beside itself. Edit the end, undo from the beginning, then edit again. Restart, close one view, then the last. Repeat on a too-narrow output | Two independent anchors, one writer, one recovery record and a single dirty decision on final close. The narrow pair becomes tabs |
| Detach a tab, cancel mid-drag, then repeat successfully. Drop three files on Mail and revoke one grant during import. Repeat by keyboard | Exactly one owner for the detached view. One draft lists two attachments and the failure. Send stays blocked. No source is removed |
| Launch [Mail](../../mail/LumenMail.m) with one saved draft. Park the pointer over a row. Wait 12 seconds, reconnect, switch away and back, then clear the last draft | No startup notice. The count follows the draft. The Drafts row remains. With fixture messages held constant, the same point hits the same message throughout |
| Edit a paragraph and deliver 12 messages from one thread over 20 seconds. Keep Mail busy every minute for an hour | One cue, one thread, no sound or workspace overlap. Menu and caret coordinates stay fixed. No replay when traffic stops |
| Send normal events from A at 0 and 20 seconds, B at 29 and 30, A at 139 and 259 | Only A at 0, B at 30 and A at 259 get cues. Replacements never retrigger a cue |
| Deliver a blocked backup, then a flood of messages during screen sharing. Stop sharing and open Notifications | No previews, speech, sound or replay. The backup stays first. The button shows both marks. Mark all seen removes the dot. Clear earlier preserves the warning. Resolution restores the outline bell |
| Open a group by keyboard. Inject an arrival, a replacement and a withdrawal. Test transient, explicit expiry, zero timeout and a second host | Focus stays put. No stale action, duplicate presentation or archived transient. Expiring the cue alone leaves a live item usable |
| Receive twelve replies in one Mail conversation and one message in another. Expand, reveal older replies and snooze one item | One Mail stack, count 13, both subjects visible. The other twelve stay available. No launch on disclosure. The snoozed item returns silently or disappears on withdrawal |
| Enable News, exempt a work app and send tagged and untagged updates. While filtering, clear Quiet as a new update arrives | Only opted-in tagged updates go quiet. Filtered-out and newly arrived entries survive. The workspace pixels, keyboard focus and original app data stay unchanged |
| Archive a message, then compare layout immediately after removal, during confirmation and after expiry. Repeat with a failed send and an unrelated success | Zero change to pane frames, scroll offset, active selection or hit targets from feedback. Undo remains in Edit. The failed send stays discoverable |
| Drag forward and backward across a soft wrap in Editor, Mail and Terminal scrollback. Extend with Shift, then right-click inside and copy twice | Only the moving end changes. No broken graphemes. The range survives both pulses. A failed Cut leaves the source intact |
| Copy A, select B, paste over B, then Undo. Repeat with a changed target while waiting for data | Ctrl+V inserts A. Undo restores B selected. The stale request inserts nothing. Middle click uses PRIMARY independently |
| Open [Clipboard History](../clipboard.md) before enabling it, then enable it with an existing clipboard. Copy a file, a marked secret and an oversized string. Select some text without copying it | The list stays empty. No private or file payload is requested. Ordinary Paste still works |
| Copy a screenshot, delete its file, copy text and a JPEG, then search by image width. Choose Copy Image and paste into an image editor. Turn off Remember Images | The original screenshot pastes at full resolution. Both image entries disappear. Text and the current clipboard survive. Future image offers go unread |
| Press Super+V in a foreign app, search and choose Copy. Reopen and clear history | The picker explains how to paste in that app. Republishing doesn’t move the item. Clear leaves the clipboard available |
| Opt into history, verify Super+V in Edit and text context menus and the top-panel count indicator, copy 21 unique short strings and a sensitive offer, recall an older entry, lock and unlock, enable Clear when screen locks and lock again, then simulate a shell restart | Only the newest 20 eligible entries appear. Native recall inserts once without replacing the current clipboard. Default lock ignores copies made while locked and preserves pre-lock items; Clear when screen locks purges on lock. A shell restart retains RAM entries while logout purges them |
| Drag text within a document, then to another app. Cancel and simulate a failed move | Internal move undoes in one step. External copy leaves the source. No failed drop removes data or changes the clipboard |
| Replay four +30 wheel samples, then four full clicks at two cadences. Flick at 1000 and 2000 units/s at 60 and 120 Hz, then re-flick mid-coast and catch to stop | 72 units, then 288 units at either cadence in a large default viewport. Flicks coast 283.04 and 943.00 units at either refresh rate; a rapid same-direction re-flick compounds velocity while pausing before release stops immediately. Reduced motion adds zero. The scrollbar appears without reflow |
| Switch from desktop to Mail to a client without exports in both shells | One bold name throughout. Star opens system actions every time. No stale command or duplicated name |
| Start a new personal profile, open two eligible windows, log out and sign in. Repeat after restart and shutdown, and with Always restore previous session | No preference questions or timed prompts at exit. Default login shows Welcome back with both apps and Restore focused (`Return`); Always restore replays immediately. Both windows return once |
| Choose an empty desktop in Settings, reboot twice and upgrade. Repeat with a chosen startup app | The saved choice takes effect every time. No window replay, no repeat question. Unfinished drafts recover on app launch |
| With Ask to restore previous session enabled, sign in to a saved workspace and choose Start Fresh (`Escape`) or launch another app directly, then open a different window and log in again | The Welcome back card dismisses and retires the old snapshot without changing Settings or app drafts. Only the new window is offered on the next login |
| Cancel a required first-use choice, then complete it on the next attempt. Relaunch, change it in Settings and repeat | Cancellation saves nothing. The explicit choice persists. The changed setting takes effect without another prompt |
| With mock greetd and logind, cancel login, block logout on a failed flush, introduce a second session and deny restart | Secrets clear. The blocker can be reviewed. New risk requires reconfirmation. Denial keeps the desktop and startup setting intact |
| Click and drag a document name, double-click to maximize, then right-click the name and the empty header | Only the right clicks show menus. File commands address the document. Window commands address the window. Escape preserves selection |
| Open two Editor tabs, switch focus to Terminal, shrink both windows and close a tab | Only one header has the active tint. Tab selection survives. Drag space, tab Close and window Close remain distinct. No duplicate title in the integrated row |
| Click wallpaper with all three buttons. Open Desktop & Dock by keyboard from the context menu | Only secondary click opens a menu. The first command reaches wallpaper settings. No compositor exit or reconfigure command |
| Open Editor and two Mail drafts with the same subject. Minimize the second. Use only the keyboard to restore it from the dock | The same row is identifiable from Window and the dock. Only the second draft comes forward. No send or close |
| Pin a `Downloads` folder with 4 visible files and a hidden dotfile, open the Folder Stack Popover, toggle Recent/Name, press Space for Quick Look, drop a duplicate filename onto the stack, and right-click an app with `[Desktop Action ...]` and `recently-used.xbel` entries in both GTK and AppKit shells | Stack appears live before System Settings with `"Downloads folder stack, 4 items"`. Sort persists, Quick Look opens on Space, duplicate drops create `Keep Both` copies with zero overwrite, and app menus show deduplicated Quick Actions plus up to 5 verified Recent Files with `0 ms` Reduce Motion settle |
| Open a Mail link whose displayed host differs from its target, switch to Editor, cancel back in Mail | Editor works, no browser opens, the message stays put and focus returns to the link |
| Resize Mail through 872, 871, 680, 679 and 320, then back. Repeat at double text size | Three, two, two, one, one panes at default size. Larger type collapses before clipping. Same message and scroll anchor throughout |
| Interrupt Editor after a completed checkpoint. Modify the source externally. Restart with workspace restore off | Latest committed untitled text and dirty version recover on app launch, external bytes unchanged. A failed subsequent write remains visible |
| Log out with two windows, unplug a monitor, restore, move one displaced window and reconnect | Only the untouched window returns. Restarting the panel produces no duplicate windows |
| Install a stock GTK 3, GTK 4 and Qt 6 Widgets app into a fresh test session. Launch from All Apps and Files. Switch scheme, accent, contrast and scale while open | No app setup required. Check controls, focus, selection, dialogs and icons against the same token roles. No double scaling or missing glyphs |
| Test libadwaita, Qt Quick, Qt 5, Electron, Chromium, Chrome and Firefox with system defaults, then with explicit overrides | Check the frame, app controls and embedded or web content separately. Supported preferences reach clients. Explicit themes survive. Never infer a matching frame from a web media query |
| Remove the custom theme from a sandbox fixture, then end the session after changing one shared preference externally | Portal changes still arrive. No added permissions. Generic icons resolve. Logout preserves the external change and removes session overrides |
| Alternate GNUstep, GTK, Qt and XWayland windows. Kill the exporter during a menu operation | Exactly one frame each. No action reaches a stale owner. Native commands remain reachable. A missing tray or portal never strands work |
| Zoom a marked point ten steps in and out at 1.25×. Repeat on a wrapped paragraph | Within one logical unit before boundary clamping on canvas. Same character remains under the pointer after reflow |
| Check light, dark, black/white custom seeds, reduced motion, high contrast, RTL and Orca | Contrast floors hold. No moving transitions in reduced motion. Every action is named, reachable, visibly focused and cancellable where applicable |
| Shake the pointer back and forth (≥ 3 reversals in 450 ms), then repeat during a button drag, interactive window move, pointer lock and under Reduce Motion | Cursor magnifies smoothly to 2.5×–3.0× via `spatialFast` with exact proportional hotspot alignment and returns smoothly to 1.0× within ~600 ms after stopping. All suppressed states stay at 1.0× and never open an assistant or popup |
| Trigger **On-Device Voice Dictation** while disabled, enable it in **System Settings → Input Devices → Dictation**, capture speech containing fillers, a self-correction and bullet cues, then test **Escape**, muted mic, focus loss, screen lock and Reduce Motion across GTK and AppKit shells | Disabled state opens no mic stream. Active capture lights the green **Hardware Privacy Pill**, shows the floating 7-bar waveform pill with tabular timer, delivers cleaned prose over stdin, stops the mic and unlinks the `0600` WAV immediately on every exit path, shows **Microphone muted** when muted, and renders stationary `0 ms` bars under Reduce Motion |

### App walkthroughs

Use each row as an end-to-end check. Run it by keyboard with Orca and repeat with a pointer. Include compact layout, delayed callbacks and restart where indicated.

| Native app and exercise | Pass condition |
| --- | --- |
| **Terminal.** Select across a wrap, extend by keyboard, copy twice and switch panes. Start a multiline [paste](workflows.md#review-a-changing-target), change the clipboard and cancel. Repeat with the destination session gone. Detach a job and reopen Terminal | Copy preserves the range. Both canceled and stale pastes send zero bytes. Ordinary Ctrl+C still interrupts the foreground command. Returning to a surviving session never reruns its command or persists its output in a layout file |
| **Activity Monitor.** Sort by CPU usage, select a process during a refresh, pause and request Quit. Simulate another instance taking its PID before confirming. Resume and inspect the [history](controls.md#live-measurements) | Selection tracks the original process. The replacement receives no signal. The stale inspector explains what happened. Pausing and resuming neither fabricate samples nor steal keyboard focus |
| **Store.** Drop a local package, inspect the plan and cancel. Change a dependency from upgrade to removal before approval. Simulate losing the worker after dispatch and reopen the app | Inspection and cancellation install nothing. The changed removal requires fresh review. An unconfirmed operation offers a state check and never repeats automatically. No false success or permanent activity animation |
| **Files.** Select A, C and E by keyboard. Switch to a grid, right-click C and Cut. Replace the clipboard. Repeat the move and disconnect after two items. Change the last destination before retrying | First Cut leaves all three sources. In Activity two moves are complete and one failed. Retry touches only the third, rechecks the collision and requires fresh consent for replacement |
| **Files [sidebar drops](files-sidebar.md).** Focus Search while a row is selected. Drag Android to the center of Documents in Favorites, then try a file. Repeat in both appearances | Both selected names stay legible. Only a shortcut is added. No files move, no copy job starts. In the main view, a transfer names its destination before release |
| **Files [Favorites](controls.md#sidebar-favorites).** Upgrade with a duplicate pin and two folders with the same name. Reorder one by keyboard, remove a default and restart. Remove all, restart again and restore defaults | One ordered list contains both distinct folders and no duplicate. The saved order and removals survive. An intentionally empty list stays empty until restored. Locations, open folders and contents stay intact |
| **Calendar.** Edit the third occurrence of five. Try a missing local time and a repeated time. Send an update to two guests. Only the second fails. Reschedule a reminder during cooldown | The nonexistent time stays editable. The repeated time offers both offsets. Only one occurrence changes. Retry targets only the second guest. Only the new verified reminder can bypass cooldown, once |
| **Photos.** Fit a 6000 × 4000 image in 900 × 600, resize the viewport to 600 × 400, zoom in one step. Adjust exposure in 100 increments during one drag. Interrupt a replacement export. Lose a print acknowledgement | 15%, 10%, 11%. One Undo reverts the drag. The previous export and editable original survive. Check Queue is available and reopening submits nothing |
| **Mail and Contacts.** Edit a contact while the source changes. Choose between two identical recipient names. Cancel reauthentication. Queue a message offline and relaunch online. Lose the acknowledgement after explicit resume | Both contact revisions survive. The chosen address and account persist. No automatic send on launch, sign-in or reconnect after the uncertain result. Check Sent stays available |
| **Browser.** Visit one URL twice with different histories. Trap Tab in content. Request microphone access, switch tabs and navigate the requester elsewhere. Crash with a private tab and form result | F6 reaches chrome. Late permission grants nothing. Both ordinary histories return separately. No private tab, repeated submission or capture |
| **Video editor.** Trim three adjacent two-unit clips by targeting the middle edge. Cancel after 750 ms. Render range `[100,150)` at 25 fps. Disconnect a source and remount a different file at the same path | The original boundaries recover. Missing media blocks completion until verified. Restored output contains exactly frames 100–149 |
| **Listen.** Open an empty library. Subscribe by RSS, save an episode and favorite a station. Cancel a slow lookup. Disconnect the server, restart and play the download | Podcasts and radio are reachable without local songs. Progress and favorites survive. Failed streams pause. A live station exposes no seek control |
| **Listen.** Add a chaptered M4B and a folder of numbered MP3 files. Set book speed, name a bookmark while playback continues, sleep at chapter end and reopen. Move the file away and back | Each book has a single timeline. Search and selection leave playback alone. Time left reflects speed. Sleep stops at the boundary, even with another item queued. Restart and missing files stay paused. A bookmark jumps to the original position. Restoring the file requires explicit play |
| **Listen.** Connect to fixture Navidrome, Jellyfin and Audiobookshelf servers. Reject a bad credential, search, play, seek, disconnect and reopen | Server errors are recoverable and the private library contains no passwords or tokens. A saved server queue requires explicit reconnection and play. Book chapters share one timeline |
| **Listen.** Queue A, B, A. Move the second A before B. Seek during a track switch. Press hardware Pause while a paused video has focus. Disconnect headphones during playback | The correct occurrence continues. The stale seek has no effect. Pause goes to Listen once. No speaker leak or automatic resume |
| **Team chat.** Start with 500 messages, three mentions and six unread threads. Clear notifications. Read one thread with one mention. Anchor message 240, append 100 and prepend 200. Revoke access during a reply | Two mentions and five unread threads remain. Message 240 keeps its viewport offset and selection. The reply cannot reach another destination |

### Verification fixtures

**Current implementation checks.** See the [toolkit map and examples](../../kit/README.md). For new forms and pane geometry, run `./lumen kit-test`. Use [the native starters](../../projectcenter/README.md) to verify changes in a generated project. Edit a field to an invalid value and Tab away. The remedy must fit without shifting the next field or button. Submit, correct the focused field and retry. In the visual starter, change Sam to Robin in Gorm, save, build and click Greet. Verify “Hello, Robin!” and that Design returns to the open designer.

Start with `./lumen editor-test` and `./lumen mail-test`. Exercise actual native Mail with the [connected app fixtures](../connected-apps.md). Use `./lumen desktop-native-test` for menu routing. After building the appropriate images and packages use `bash desktop/restore-test`, `bash desktop/toolkit-test`, `bash login/test-layout` and `bash login/test-xwayland`. Repeat shell interactions with `LUMEN_SHELL_UI=appkit`. Run `./lumen wayland-test` and `./lumen drag-test` for transport fixtures, then `bash login/greeter/test` after packaging for mock login. Use a disposable VM for session transitions. Verify physical touchpad and assistive technology separately.

**Toolkit coverage today.** [The existing probe](../../desktop/interop/run.py) exercises the current GTK 3/4 themes and controls, libadwaita scheme, Qt 6 palette, portal and Chromium page preference. Run `bash desktop/toolkit-test chrome` for Chrome with a temporary profile. The GTK checks cover the split layout, minimum Close target and the rendered GTK 3 Close glyph. Extend the fixtures to cover the remaining rows above. Record each client version and compare the same sample window in light, dark and high contrast on Trixie and Sid.

## Design lineage

* [Googlebook adaptive guidance](https://developer.android.com/develop/adaptive-apps/guides/googlebook/overview), [desktop quality checks](https://developer.android.com/develop/adaptive-apps/quality-guidelines/adaptive-app-quality/experiences/desktop) and [ChromeOS reading guidance](https://chromeos.dev/en/android/design) inform the independent views, desktop drop targets, reading measure and workflow tests. The widths, tiers and performance budgets are LumenStep decisions.
* [Keyboard Shortcuts Helper](https://developer.android.com/develop/ui/compose/touch-input/keyboard-input/keyboard-shortcuts-helper) and [AppFunctions](https://developer.android.com/ai/appfunctions) inform command discovery and explicit capabilities. LumenStep Actions builds on the AppKit command and Services model.
* [OpenStep User Interface Guidelines](https://www.gnustep.org/resources/documentation/OpenStepUserInterfaceGuidelines.pdf) inform the distinction between a document, an inspector and a command. The responder chain remains the foundation.
* [Apple HIG on sheets](https://developer.apple.com/design/human-interface-guidelines/sheets) and [modality](https://developer.apple.com/design/human-interface-guidelines/modality) inform ownership, cancellation and the single decision per window.
* [Material 3 Expressive](https://m3.material.io/blog/building-with-m3-expressive) and [Google's design research](https://design.google/library/expressive-material-design-google-research) inform selective emphasis and tactile feedback. The curves and dimensions here are LumenStep decisions.
* [GNOME HIG on keyboard input](https://developer.gnome.org/hig/guidelines/keyboard.html), [adaptive layout](https://developer.gnome.org/hig/guidelines/adaptive.html) and [utility panes](https://developer.gnome.org/hig/patterns/containers/utility-panes.html) inform Linux access conventions and the way panes collapse.
