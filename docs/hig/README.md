# LumenStep Human Interface Guidelines

**Version 1.0 · Native Wayland desktop · Design standard**

Open two drafts in Mail. Minimize one, switch to Editor, then come back tomorrow on a smaller screen. You should recognize the same draft by name, find the insertion point where you left it and know whether anything was sent. A desktop earns trust in that sequence.

This is the target for new and existing native apps, the compositor and both shell renderers. **It describes what to build.** Today's [desktop guide](../../README.md) describes what ships. In particular, the split window controls, shared window list, recovery deadlines and accessibility requirements below are adoption work. HIG version numbers are independent of package releases.

[Principles and motion](#1-principles-and-motion) · [Window controls](#2-window-controls) · [Dialogs](#3-dialogs-and-feedback) · [Shell](#4-shell-and-compatibility) · [Layouts](#5-app-layouts) · [Continuity](#6-save-and-resume) · [Type and symbols](#7-type-icons-and-cursors) · [Input](#8-input-and-accessibility) · [Tokens](#9-design-tokens) · [Acceptance](#acceptance-tests)

## 1. Principles and motion

1. **Name the thing being acted on.** Show the document, mailbox or selection in the header. “Delete 3 drafts” survives an interruption better than “Are you sure?”
2. **Keep a place for every window.** Moving, minimizing, filtering and resizing preserve identity, selection and scroll position. Close ends a window's place. Quit preserves unfinished work.
3. **Put authority in one place.** The app owns the command and its enabled state. The shell owns window placement. A menu, shortcut and toolbar button reach the same action.
4. **Show the consequence at the source.** A pressed control responds immediately. A failed save stays beside the document. A background event earns a notification only when someone needs to know.
5. **Give the work the most space.** Keep surfaces quiet, spend color on decisions and let content keep its own colors. Core views have no unsolicited assistant, generated summary, prompt field or suggestion feed.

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

| Event | Duration | Cubic Bézier (x1, y1, x2, y2) | What moves |
| --- | ---: | --- | --- |
| Hover | 100 ms | .2, 0, 0, 1 | Ink wash to 6% |
| Press | 80 ms | .2, 0, 0, 1 | Wash to 12%, glyph to 94% size |
| Release | 160 ms | .2, 1.35, .35, 1 | Glyph settles at 100%. No bounce on text |
| Popover or toast | 140 ms | .16, 1, .3, 1 | Fade in and move 4 units from anchor |
| Reorder or change pane | 180 ms | .4, 0, .2, 1 | Neighbors slide to their new slots |
| Present sheet | 220 ms | .16, 1, .3, 1 | Reveal from header, last 16 units of travel |
| Minimize or restore | 200 ms | .4, 0, .2, 1 | Window outline contracts toward its dock mark, reverse on restore |
| Dismiss temporary surface | 120 ms | .4, 0, 1, 1 | Fade and reverse travel |

Draw the first response on the next frame. Update hit testing and command state immediately. Never delay the operation until motion ends. Use monotonic elapsed time. Reverse from the presented value on interruption. Drag, scroll, resize, pinch, typing and focus follow input directly. With reduced motion or animations disabled, set all durations to zero and keep the end-state marks.

**Rejected** — A fully tinted canvas shifts the apparent color of the work. Spring motion on every transition makes the end of a resize uncertain. The only overshoot belongs to the small glyph under the finger.

## 2. Window controls

**Retire the traffic lights.** Put the two reversible size commands at the leading edge and Close alone at the trailing edge. A slip while aiming for Minimize can change size, never close a draft. The title between them opens the window list. Keep glyphs visible without hover, color or motion.

![Measured window headers in light and dark. Minimize and Maximize start the row, a titled window selector follows, and Close stands alone at the far end. The same named windows are available from the dock.](windows.svg)

### One row, two ends

Use logical units measured from the top leading corner. Mirror placement for RTL. Keep glyph geometry unchanged. At default scale the header is 48 high. Start at 8, center each 20 glyph in a 32 square hit target at y=8. Minimize occupies x=[8,40), Maximize [40,72). Start the title button at 80. Close occupies [width−40,width−8). Keep 16 clear before Close. Extend the outer buttons' hits to their adjacent screen edges when maximized. Disable unavailable actions in place. With larger targets, recompute positions from the same insets and gaps. A sheet has no window controls.

| Command | Path in a 20 × 20 box, 1.75 round stroke | Result |
| --- | --- | --- |
| Minimize | `M5 7 L10 12 L15 7 M4 16 H16` | Lower to the line under its app in the dock |
| Maximize | `M4 9 V4 H9 M11 16 H16 V11` | Fill work area, leaving panel and dock reservations intact |
| Restore | `M9 4 V9 H4 M16 11 H11 V16` | Return to last normal frame |
| Close | `M5 5 L15 15 M15 5 L5 15` | Request a normal close of this whole window |

The title shows the active object and a down chevron. Use the app name when no object exists. Mark dirty documents with a solid 6-unit dot and expose “Modified” to assistive technology. Preserve the extension when shortening a filename in the middle. Reveal the full name on focus and hover. The title opens the same list as the dock, with window commands below it. Secondary click on empty header and Alt+Space open that menu too.

Place app tools after the title, leaving a continuous 48-unit drag region. Move low-priority tools to an overflow menu before shortening the title. At the narrowest size move all app tools to the next row, keep the title selector and preserve the drag region. Empty space drags, double-click toggles maximize. A button acts only on release inside the pressed target. Dragging out cancels. A window control on an inactive window accepts the first click. Never turn a drag into a button click.

The key window uses ink, active shadow and a 2-unit accent underline under the title label. Inactive windows use secondary, lighter shadow and no underline. Keep content fully readable. Keyboard focus adds a distinct 2-unit ring with a 2-unit gap. A hovered Close shows the danger glyph on a soft danger wash. For other controls use the ink wash. For a filled primary button darken the fill with black at the same wash fractions. A disabled control has 46% ink, no hover and no activation. Put any explanation in a separate full-contrast label.

Implement the row once per window. Share measurements between [LumenHeader](../../desktop/LumenHeader.m), [compositor artwork](../../desktop/decorations.py) and [labwc rules](../../desktop/config/rc.xml). Reserve header space in app layouts and route header hit tests around real controls. Keep the title selector and drag region out of app drawing. See [frame ownership](#frame-and-menu-ownership).

**Rejected** — A monochrome cluster of three keeps Close one bad click from Minimize. Hover-only traffic lights also hide the action at rest.

## 3. Dialogs and feedback

Use the smallest scope that can resolve the task. Apply these rules in order.

| Situation | Required surface | Example |
| --- | --- | --- |
| The person can keep working, including while correcting a problem | Inline field message or persistent banner in the affected pane | “Draft is on this computer. Reconnect to sync.” |
| A reversible choice belongs to one visible control | Popover tied to that control | Zoom level, sort order, filter |
| A task needs prolonged editing or comparison with other windows | Independent, modeless window | Compose, app Settings |
| A single window needs an answer before it can proceed | Sheet attached immediately below its header | Save As, discard changes, review Mail link destination |
| No usable parent exists and the entire operation must wait | One detached modal owned by the requesting app or shell | Logout confirmation, startup recovery that cannot continue |
| An action finished and the result is otherwise invisible | Non-blocking window toast | “3 messages archived” with Undo |

**Sheet.** Center on the owner, flush with the bottom of the header, square at the join. Clip the entrance there. Use an in-window overlay above content without moving the document or changing its scroll offset. Never center a floating alert over the page. Width is the lesser of 440 and owner width minus 32, or 720 capped the same way for file panels. Leave 16 below. Scroll the body if needed, keeping actions reachable. Dim owner content with black at 18% light or 40% dark. Block owner edits, tab changes and conflicting menu actions. Moving or minimizing carries the sheet. Other windows remain live.

**Decision behavior.** One blocking surface per owner. Replace its body for the next step and provide Back. Revalidate queued requests against the original object. Name the object and consequence in the question. Label each action with a verb. Place destructive action at the leading edge, Cancel and the safe primary action at the trailing edge. Stack full-width in reading order if they cannot fit. Return activates the safe default outside multiline text and IME composition. For discard-only or external launch decisions default to Cancel. Never bind a destructive default. Escape and owner Close cancel the pending request. Outside clicks do nothing. Trap Tab inside, announce the title, focus the first required field or safe default, and return focus to the invoker on dismissal. Cancel any pending callback on owner destruction. Display previews revert after 15 seconds, cancellation or owner loss.

**Detached modal.** Center once on the initiating output. Block only the affected operation's scope. Never take a desktop-wide input grab from an app. Authentication and portal pickers belong to their service. Parent them when possible and do not draw a second imitation sheet.

**Popover.** Prefer below the anchor with a 4-unit gap. Flip above, then slide within the work area. Cap width at 320 or available width minus 16, whichever is smaller. Escape, anchor loss and outside press dismiss without committing pending changes. Restore focus on Escape. Outside press must not activate a covered destructive control.

**Toast.** One per window, bottom center, 16 from the content edge, width up to 360 with 16 side margins. Coalesce repeats. Dismiss after 4 seconds of unpaused time, pause on hover, focus or inactive owner. Announce politely without taking focus. Undo must also remain in Edit. Never put an error, mandatory action or unique recovery path on a timer.

**Rejected** — An app-wide alert for every decision prevents checking another message while deciding what to do with this one.

## 4. Shell and compatibility

### Global commands

Keep a **36-unit panel per output**. From leading to trailing place the LumenStep system menu, focused application name, exported menus, flexible space, tray overflow, device indicators, clock and notification access. All panels follow the same keyboard focus. Show the focused app name even when it exports nothing. With no focused window keep only the system and status groups. On narrow outputs move whole trailing menus into More, then fold status items into one status menu. Keep every command reachable.

Native order is **App · File · Edit · View · domain menus · Window · Help**. Omit empty groups. App holds About, Settings… and Quit. Use the object vocabulary of the app, such as Message and Mailbox. Window includes Minimize, Maximize or Restore, Full Screen and the window list. Put shortcuts in their own column. Show checks for persistent choices, disable unavailable actions in place and use an ellipsis only when more input is required. “Save” stays “Save” even if the first save will need a name.

Build one `NSMenu` command tree with target/action, responder-chain routing and validation. Reuse it for the toolbar and shortcuts. The panel renders the focused surface's commands. A panel popup borrows focus without changing its command owner. On a real focus change, discard the old menu and cancel outstanding actions. Revalidate at dispatch. A disconnected bridge must never send a command to the previous window.

**Rejected** — A menu row in every native window consumes a line of the document and duplicates the panel. Keep a local version for loss of service.

### Dock and window list

Keep the bottom dock. **Give every window a name in one shared list.** A Mail inbox and two composers occupy one app slot. Clicking Mail opens three named rows, even when two windows are minimized. Selecting “Revised proof” restores that composer directly. The inbox stays behind it. The same rows appear under the window title and in Window. The title menu then offers commands for its owner, the dock menu offers application actions.

* Use the compositor's live toplevel identity for each row. Group by desktop ID. Include minimized windows, omit child dialogs and attach their state to the parent. Tabs belong inside windows. Preserve creation order while open. Use the title, then a short distinguishing context for duplicates, then a stable ordinal. Persist native ordinals with window IDs so identical draft names remain distinguishable after restart. Never use titles as keys.
* Mark the active row with a check and minimized rows with the Minimize glyph and accessible state. Keep an open list stable as titles and focus change. Remove closed rows and disable stale targets. Arrow keys move, Return selects and Escape cancels. Opening the list does not activate another window. Restore on its own output. If activation is denied, show attention without stealing focus.
* Build the list in the shell from live window groups. The native title and Window menu request it for their own group through the desktop bridge. Supply local AppKit windows when disconnected. Never pass other apps' titles to a client. A foreign client needs no plug-in to participate through the dock.
* In order show All Apps, pins, a divider, unpinned running apps and System Settings. Never duplicate a fixed slot. Use 40-unit icons in 56-unit slots, 4 padding around the row and 8 bottom margin. Reserve 72 units by default. In Dodge mode reserve zero and reveal at the bottom edge or keyboard focus. Overflow goes into a final list before Settings. Keep pins synchronized across outputs.
* A 16 × 2 line below an icon means open. Widen to 24 for the active app. Add a number for multiple windows. With zero windows activate the app, with one focus or restore it, with several show the list. Secondary click always exposes the list plus New Window when supported, Pin or Unpin, and normal Quit when available. Never force quit on ordinary activation.
* Reorder pins by dragging across slot centers. Animate neighbors from their current positions. Commit on drop, Escape cancels. Provide the same operation from All Apps. Keep existing [desktop ID and pin storage](../app-launcher.md).

**Rejected** — Live thumbnail strips expose private content and make similar drafts hard to tell apart. Named rows let a keyboard user choose the same target in one selection.

### Launcher

Tap Super on release without a chord to toggle **All Apps** on the active output. Focus local search. Start with an alphabetical app grid and categories. Use the XDG menu and visible GIO desktop entries. Rank exact name, prefix, word starts, then keyword and description matches, resolving ties by localized name. Keep category filters visible. An empty result offers **Show all apps**, clearing both query and category. Arrows navigate, Return launches or activates, Escape closes and returns focus. Ctrl+Left/Right changes category, Ctrl+P toggles a pin, Ctrl+Shift+Left/Right moves a pin. Launch through desktop entry activation with the initiating event's activation token where supported.

**Rejected** — A universal search field mixes apps with private files, shell commands and network results. A typed app name has one predictable destination.

### Tray and notifications

The shell hosts [StatusNotifierItem](https://specifications.freedesktop.org/status-notifier-item/latest/status-notifier-item.html) and AppIndicator via the session watcher in [tray.py](../../desktop/tray.py). Hide Passive, put Active in overflow, promote NeedsAttention to the panel with a static badge until cleared. System indicators keep fixed locations. Deduplicate by bus owner and object path, remove vanished owners and display a named fallback if artwork fails. Primary invokes Activate unless ItemIsMenu requests its menu. Secondary opens exported DBusMenu or ContextMenu. Middle invokes SecondaryActivate. Forward supported scroll. Give each item a keyboard name, Return and Shift+F10. Never require a tray to reopen an app. Legacy XEmbed needs an external bridge.

Use one session notification server implementing [org.freedesktop.Notifications](https://specifications.freedesktop.org/notification/latest/protocol.html). Respect an existing owner such as Mako. Apps send background events through Notify, or the Notification portal when sandboxed. Check capabilities before relying on actions, update a single job with the returned replacement ID and clear it on completion. Reconnect on daemon changes. Only explicit activation opens the referenced object. Missing service or action support leaves the event in the app's activity view.

For a LumenStep host, group by app under the clock, newest first. Low urgency goes to history silently, normal shows one 6-second banner at the top trailing edge, critical remains until resolved or dismissed. Honor explicit expiry, including zero for persistent. Do Not Disturb suppresses banners and sound except critical system failures. Hide bodies on the lock screen. Keep history in memory for the session, respect transient hints and offer Clear. Never repeat a foreground toast as a notification.

**Rejected** — A permanent icon per background app competes with network, audio and battery. A private notification bus would exclude ordinary Linux apps. Notifications report events. Tray items expose ongoing controls.

### Frame and menu ownership

**One visible frame, one authoritative command source.** SSD means server-side decorations. CSD means the client draws its own frame. Follow the [decoration configure](https://wayland.app/protocols/xdg-decoration-unstable-v1), including changes after initial map. The toolkit name alone cannot decide which frame to paint.

| Client | Frame | Menu route and fallback |
| --- | --- | --- |
| Native AppKit, unified | LumenHeader owns the row with a border-only compositor rule. Keep this private agreement inside LumenStep | Per-surface KDE AppMenu and DBusMenu via [LumenMenus](../../desktop/LumenMenus.m). Restore local NSMenu if no host |
| Native AppKit, standard or secondary | Request SSD. On a CSD configure or absent negotiation supply the toolkit frame. Never draw a second title | Same export and fallback. Scope commands to the key window |
| GTK Wayland | Respect client header bars. Request the split layout via `minimize,maximize:close` where supported. Use SSD when negotiated | Bind an exported GTK menu model and actions to its surface. Otherwise retain header, hamburger and local menus |
| Qt Wayland | Honor SSD negotiation and custom client frames. Publish palette and font hints through platform integration | Prefer bound AppMenu. Accept a process match only for one unambiguous menu. Otherwise keep the local menu |
| XWayland, optional mixed session | Respect managed window hints, CSD and undecorated popups. Apply compositor frame only to windows that need it | Match active XID through registrar or GTK X11 properties. With no reliable match show only app identity and system commands in the panel |

Prefer a surface binding over process inference. Never scrape pixels, rewrite third-party actions, forcibly hide a foreign menu or inject buttons into a client frame. Track native export availability through focus changes and shell restarts. Restore the local menu immediately on host loss, removing it only after a new host can present commands. Honor user theme overrides. Publish light/dark through existing GTK settings, Qt integration and the XDG Settings portal. Restore session-owned overrides on logout. Foreign font, scale, icon and control differences are acceptable.

Use [XDG portals](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.FileChooser.html) for sandboxed file access, opening external resources and brokered capture or sharing. Use native Open/Save sheets for ordinary unsandboxed document access. Pass an exported [parent identifier](https://flatpak.github.io/xdg-desktop-portal/docs/window-identifiers.html) when available, keep it alive through the asynchronous response and revoke it afterward. Handle cancellation quietly. On denial or missing backend, explain the unavailable operation inline and preserve work. Never bypass a denied grant. A portal backend's presence does not guarantee every interface.

**Rejected** — Forcing a desktop skin onto CSD clients creates duplicate controls and can hide the only route to commands.

## 5. App layouts

Choose by the object the user returns to. Use the inner window width before pane padding, excluding the frame. Dividers draw inside preceding panes. At default scale these are the breakpoints.

| Work | Structure | Rule |
| --- | --- | --- |
| Repeated browsing across collections | Navigation → list → detail | Mail, Notes and Contacts. The middle list must make sense on its own |
| Editing a named object | Document window with tabs | Editor (the TextEdit role), Preview. No empty navigation rail. A Mail composer is a separate document window |
| Modifying properties of the current selection | Trailing inspector inside its owner | Files Info, Preview properties. One inspector per owner. Follow selection, clear stale values |
| One focused operation | Single work surface | Calculator, capture controls. No placeholder columns |

### Mail and Notes

At **872 and above** show three panes. Start with 224 navigation and 320 list. Give all remaining space to detail. Shrink navigation to 192 first, then list to 280 to preserve detail at 400. Clamp saved widths to those minima and maxima of 320 and 480.

At **680–871** hide navigation behind a labeled Folders button opening a popover. Shrink list as necessary.

**Below 680** show one page at a time, Folders → Inbox → Message, with a visible Back command named for the previous page. Reopen at the current depth. Never select the first row merely because the width changed.

Use 36-unit single-line rows and 72-unit message rows. In Mail show sender and time, subject, then one preview line. Use a dot plus semibold sender for unread. On selection update the reader in place. Keep focus in the list for arrow navigation. Return enters detail. Escape from detail returns to that row after transient UI closes. When deleting a row select its next sibling, then previous, then show an empty state. Retain scroll and selection per folder. Discard late responses for a previous selection.

### Documents and inspectors

Open related documents as tabs in the last active document window. Hide the tab row for one tab. Ctrl+N creates an untitled document, Ctrl+Shift+N creates a window. Opening an already open file selects its tab. Present **Find** inline above the canvas without covering the match. Show zoom and encoding in a quiet status row only when useful. Never encode a dirty flag in the filename.

**View → Show Inspector** toggles a 280-unit trailing pane. Reserve its width only if all current panes still fit their minima. Otherwise overlay from the trailing edge with a visible close button and Escape, capped at width minus 16. Leave the main view usable. Below 560 units, replace the overlay with a properties page with Back. At 320 units all core tasks must remain reachable without horizontal window scrolling. Keep an 8-unit hit region over a 1-unit splitter, allow keyboard adjustment by 8 and double-click to reset.

### App Settings

Use **App → Settings…** and Ctrl+Comma to open one modeless window per app. Bring it forward on repeat. Use a 640-unit initial width, 24-unit margins and labeled rows with help below. Up to three groups share one scrolling page. From four groups use a 192-unit category list with search above it, collapsing to category → page below 640. Keep search and the last page while the window is open. Apply reversible changes immediately. Show pending state for asynchronous writes, revert failed values with a reason and provide per-group Restore Defaults. Use a sheet for a risky change. No global Apply button. System-wide choices link to [System Settings](../../desktop/LumenSettings.m) through its existing [service bridge](../../desktop/settings.py).

Use sentence case for labels and explicit verbs for actions. Include one useful next action in an empty view. Distinguish empty, loading, no matches, offline and error. During refresh keep readable results on screen with an “Updating…” status. For unknown work beyond 300 ms show activity, then progress with units when known. Offer Cancel when cancellation is safe.

**Rejected** — A three-pane template for every app makes an empty folder column the first thing someone sees when opening a text file. Floating inspectors can detach visibly from the selection they edit. Modal preferences prevent checking a change against the document.

## 6. Save and resume

**Automatic draft recovery is mandatory. Changing a named file on disk is a separate permission.** Never say “Saved” for a private checkpoint. Use “Draft saved locally”, “Saved”, “Sync pending” and “Couldn’t save” only for the state each describes.

### App responsibilities

1. On the first edit assign an opaque stable document ID. Keep the display name independent. For untitled text, derive a temporary name from the first meaningful line, preserving “Untitled” when blank. Use a sanitized version as a Save As suggestion only.
2. Increment a revision on each edit. Start a private checkpoint within **750 ms of the first uncheckpointed edit**, even during continuous typing. Serialize a consistent revision off the input path. Queue the newest revision behind a busy writer. On focus loss, tab switch, close, quit, logout and suspend request, flush pending work immediately. A crash can lose edits since the last completed write.
3. Keep one writer per profile. Use private app state directories (0700) and files (0600). Write a new draft, sync it and its directory, then write and sync a new versioned manifest referencing completed drafts. Atomically replace the live manifest and sync its directory before collecting obsolete data. Retain the previous valid generation until commit. Record document ID, revision, source identity and version, content or recovery reference, encoding, line endings, selection, scroll anchor, zoom, tab order and window ID. Do not serialize passwords, access tokens or private-mode contents. Disclose that local recovery is unencrypted.
4. For user-owned files, **Auto Save to File defaults off**. Ctrl+S writes now. First save asks for a destination. Opt-in Auto Save writes eligible named files after 2 seconds idle. Verify the original is unchanged, preserve metadata and encoding, reject unsafe link replacement and lossy conversion. Use atomic local replacement. A changed, missing or inaccessible source stops automatic writes. Keep both versions and offer **Review Changes** and **Save a Copy…**. Never recreate a missing original silently.
5. For app-owned notes and mail drafts, save locally without a switch. Sync only under the account's policy. Local success survives offline use. Reconcile by stable ID and revision. Keep conflicting copies. Never send, publish, print, run a command or resubmit a transaction during restore.
6. Mark only the revision actually saved as clean. On disk full or permission failure keep the dirty mark, a persistent error and a retry or alternate destination. A failed flush blocks voluntary quit and close until the user saves elsewhere or explicitly discards. Tell the session manager about unsaved work when possible. Never claim a forced shutdown was safe.

| Intent | Result |
| --- | --- |
| Close a dirty file tab or window | Name affected items in one sheet. Offer Save, Cancel and Discard Changes. On canceled Save As keep the tab open. Close only after each item is resolved |
| Close a composer | Retain the local draft and remove the window. Discard Draft is a separate explicit command |
| Quit or log out | Flush and retain unfinished drafts, including untitled work. Remove clean closed windows from the restore set |
| Relaunch after interruption | Read the newest valid generation, reattach unchanged sources and open newer drafts marked modified. Present orphaned drafts under Recovered with Save As. Deduplicate explicit open requests by identity |

Clear recovery data only after durable save of the matching revision or explicit discard. Commit removal from the recovery manifest before acknowledging discard. Empty untouched tabs need no recovery. See [Editor recovery](../../editor/README.md#saving-and-recovery) and [Mail's composer](../../gnumail/LumenMail.m).

### Shell responsibilities

Keep **Restore my previous session** an explicit personal-login preference. The logout checkbox overrides it once. With restore enabled, checkpoint changed workspaces every 30 seconds and on orderly logout. Offer **Start fresh** and Escape for 3 seconds before replay. Skipping or disabling replay must never delete app drafts. With replay off, recover unfinished work on the next deliberate app launch. Preview and disposable demos use private temporary data only.

The shell owns placement. Store an ordered list of desktop IDs and opaque window IDs, output identity, last unmaximized frame as fractions of the usable work area, maximized/minimized state and last key window. Native apps persist the same opaque IDs with their own tab state and associate them with returning toplevels through the session bridge. Scope each ID to its desktop ID. Keep titles, contents, selections and credentials out of the shell snapshot. Do not persist live surface handles. This requires extending [today's app-level matching](../../desktop/session_restore.py). Never match by title. For clients without IDs, match in app creation order, leave ambiguous windows to normal placement and let the client restore its own content.

Consume the private snapshot before replay to avoid a crash loop. Launch each eligible app once. Do not resurrect dialogs, authentication, capture, camera, hung apps or background jobs. Restore normal geometry first, then maximize, then minimize. Apply final focus once unless the user has already acted. A panel restart rebuilds from live surfaces and never launches the workspace again.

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

**Rejected** — A display face, multicolor toolbar icons and animated cursors each compete with document hierarchy. Save illustration for app identity.

## 8. Input and accessibility

### Command ownership

The compositor reserves shell accelerators. In AppKit use the backend's Control-to-Command mapping once. Display **Ctrl**, never a Command symbol. Respect layout, Compose, AltGr and input-method preedit. Do not dispatch a shortcut twice through both the panel and the focused app. A terminal passes ordinary Ctrl sequences to the PTY and uses Ctrl+Shift for its own editing commands.

| Scope | Binding | Contract |
| --- | --- | --- |
| Shell | Super, Super+Space, Super+L | All Apps on unchorded release, next input layout, lock |
| Shell | Alt+Tab / Alt+Shift+Tab | Cycle windows by recency, release Alt to commit, Escape to cancel |
| Shell | Super+F10, Super+F9 | Focus panel, focus dock. Arrows move, Return opens, Escape returns |
| Shell | Print, Ctrl+Shift+Esc | Capture controls, Activity Monitor |
| Window | Alt+Space, Alt+F4, F11 | Window menu, request whole-window close, toggle full screen |
| App | F10, Shift+F10 | Focus app menu, open selection context menu |
| App | Ctrl+N / Ctrl+Shift+N, Ctrl+O | New object / window, Open |
| App | Ctrl+S / Ctrl+Shift+S, Ctrl+W, Ctrl+Q, Ctrl+Comma | Save / Save As, close tab or window, Quit, Settings |
| Selection | Ctrl+Z / Ctrl+Shift+Z, Ctrl+X/C/V/A | Undo / Redo, Cut, Copy, Paste, Select All |
| Navigation | Ctrl+F, F3 / Shift+F3, Alt+Left/Right | Find, next / previous match, Back / Forward outside text editing |
| Navigation | Ctrl+T, Ctrl+Tab / Ctrl+Shift+Tab, F6 / Shift+F6 | New tab, next / previous tab, next / previous region |
| View | Ctrl++ (also Ctrl+=), Ctrl+-, Ctrl+0, Ctrl+9 | Zoom in, out, actual size, fit whole object |

Tab and Shift+Tab move in reading order. Arrows move within a compound control, Space toggles, Return activates and Escape unwinds one layer. Use F6 to leave a text editor that consumes Tab. Keep Back distinct from Undo. Provide menu access to all commands and a non-drag route to reorder, resize and move. Never make a gesture the only path.

### Zoom without losing the point

Two-finger scroll pans the surface under the pointer. Respect the system's scroll direction once. **Pinch and Ctrl+scroll zoom the content under the pointer.** Claim a sequence once, only over a zoomable view. Leave shell gestures to the compositor. Ignore momentum after Ctrl release. When the backend cannot deliver pinch, keep wheel, menu and key equivalents.

* Let `p` be pointer position relative to viewport, `s` the scroll offset in scaled units and `z` the current scale. Capture object coordinate `a = (s + p) / z`. For a [Wayland pinch](https://wayland.app/protocols/pointer-gestures-unstable-v1) use the start scale times the cumulative magnification. Restore the initial scale and anchor on cancellation. For wheel and keyboard use `z′ = z × 1.1^steps`, positive for zoom in. One wheel detent is one step, 120 units on a value120 axis. For continuous Ctrl+scroll without detents use 100 logical units per step. Keep fractions and consume only one representation per event.
* Clamp to 25–800% for canvases and 50–400% for text. Apply `s′ = a × z′ − p` then clamp to scroll limits. For example, an offset of 300, pointer 100 and scale 1 give offset 340 at 1.1. The same point remains at 100.
* For reflowing text capture the character and its viewport displacement, relayout, then scroll that anchor back into place. Keyboard zoom anchors on a visible caret, otherwise viewport center. Reset means 100% of the user's baseline. Preserve per-document zoom. Never scale the application chrome as document content.

### Access is part of the control

Expose roles, accessible names, descriptions, values, checked/expanded/disabled states, actions, parent relations and focus changes through the Linux AT-SPI bridge. A hand-painted view must expose its individual controls. Announce errors immediately, routine progress politely and only when it changes meaningfully. Verify with Orca. Never communicate a state with color, motion, hover or sound alone.

Require **4.5:1** for text and **3:1** for essential non-text indicators, boundaries and focus against adjacent surfaces using [WCAG relative luminance](https://www.w3.org/TR/WCAG22/#dfn-relative-luminance). In high contrast remove translucency and shadows, strengthen boundaries and retain focus and selection marks. Respect reduced motion and text size independently.

Use 32 × 32 minimum pointer targets and 44 × 44 for touch controls. For coarse input retain the 8-unit header inset, yielding a 60-unit header. Grow rows and bars to contain the tallest target or text plus padding. Never overlap neighboring hits. Splitter hit strips extend along the divider and also provide keyboard adjustment. Test at 1×, 1.25×, 1.5× and 2× output scales and 200% text. Recalculate minima from measured text, wrap labels and collapse panes earlier as necessary. Keep focus visible through resize, translation and RTL. Convert logical edges to buffer coordinates once at paint time. Match hit testing to those edges and redraw on output change.

**Rejected** — A Super-based app shortcut scheme conflicts with the compositor. Zooming about the center makes the reader find the same word again after every step.

## 9. Design tokens

**[tokens.json](tokens.json) is the normative numeric source.** Consume it as data in LumenKit, the theme, compositor artwork and shell renderers. The file is a handoff for implementation and is not loaded by existing builds. Map roles into [LMPalette](../../kit/LumenKit.h), [the GNUstep theme](../../theme/Lumen.m) and [shell appearance](../../desktop/appearance.py). Resolve once per appearance change. Keep instance-specific state in the view. Do not fork palettes per app.

| JSON key | Interpretation |
| --- | --- |
| `space` | 4-unit grid. 4 icon to label, 8 siblings, 12 row inset, 16 groups, 24 page inset, 32 major sections. Use 16 page inset below 680 |
| `size`, `layout`, `stroke`, `radius` | Logical units at default size. Control radius 8, selection 6, window and overlay 12, dock 16, flush joins 0 |
| `font`, `type` | Ordered family lists, then [logical size, minimum line height, numeric weight]. Match rendered size across toolkits, avoiding double DPI conversion |
| `palette`, `accent`, `opacity` | sRGB #RRGGBB and fractions from 0 to 1. Use source-over on the named base. Apply shell opacity only to its background |
| `shadow` | [x, y, blur radius, spread, black alpha] with positive y downward |
| `motion`, `time` | [milliseconds, curve key], cubic Bézier control points and integer millisecond deadlines. Reduced motion changes transitions only |
| `zoom` | Unitless scale factors. 1 is actual size |

For example, `type.action` maps to a 14-unit Inter Semibold face on a 20-unit line. `motion.sheet` maps to `220ms cubic-bezier(0.16, 1, 0.3, 1)`. For a property list, preserve dictionaries, arrays, real numbers, integers and booleans. Use semantic keys in Objective-C, including for custom drawing.

**Rejected** — Copying hex literals and timers into each toolkit makes a theme change require several independent corrections.

## Acceptance tests

Use fictional data on private displays. These are adoption criteria. Existing tests provide fixtures and partial coverage. Passing today's suite alone does not establish HIG compliance.

| Exercise | Pass condition |
| --- | --- |
| Open Editor and two Mail drafts with the same subject. Minimize the second. Use only the keyboard to restore it from the dock | The same row is identifiable from title, Window and dock. Only the second draft comes forward. No send or close |
| Open a Mail link sheet, switch to Editor, cancel back in Mail | Editor works, no browser opens, the message stays put and focus returns to the link |
| Resize Mail through 872, 871, 680, 679 and 320, then back. Repeat at double text size | Three, two, two, one, one panes at default size. Larger type collapses before clipping. Same message and scroll anchor throughout |
| Interrupt Editor after a completed checkpoint. Modify the source externally. Restart with workspace restore off | Latest committed untitled text and dirty version recover on app launch, external bytes unchanged. A failed subsequent write remains visible |
| Log out with two windows, unplug a monitor, restore, move one displaced window and reconnect | Only the untouched window returns. Restarting the panel produces no duplicate windows |
| Alternate GNUstep, GTK, Qt and XWayland windows. Kill the exporter during a menu operation | Exactly one frame each. No action reaches a stale owner. Native commands remain reachable. A missing tray or portal never strands work |
| Zoom a marked point ten steps in and out at 1.25×. Repeat on a wrapped paragraph | Within one logical unit before boundary clamping on canvas. Same character remains under the pointer after reflow |
| Check light, dark, black/white custom seeds, reduced motion, high contrast, RTL and Orca | Contrast floors hold. No moving transitions in reduced motion. Every action is named, reachable, visibly focused and cancellable where applicable |

Start with `./lumen editor-test` and `./lumen mail-test`. Exercise actual native Mail with the [connected app fixtures](../connected-apps.md). Use `./lumen desktop-native-test` and `./lumen desktop-mixed-test` for menu routing. After building the appropriate images and packages use `bash desktop/restore-test`, `bash desktop/toolkit-test`, `bash login/test-layout` and `bash login/test-xwayland`. Repeat shell interactions with `LUMEN_SHELL_UI=appkit`. Verify physical touchpad and assistive technology separately.

## Design lineage

* [OpenStep User Interface Guidelines](https://www.gnustep.org/resources/documentation/OpenStepUserInterfaceGuidelines.pdf) inform the distinction between a document, an inspector and a command. The responder chain remains the foundation.
* [Apple HIG on sheets](https://developer.apple.com/design/human-interface-guidelines/sheets) and [modality](https://developer.apple.com/design/human-interface-guidelines/modality) inform ownership, cancellation and the single decision per window.
* [Material 3 Expressive](https://m3.material.io/blog/building-with-m3-expressive) and [Google's design research](https://design.google/library/expressive-material-design-google-research) inform selective emphasis and tactile feedback. The curves and dimensions here are LumenStep decisions.
* [GNOME HIG on keyboard input](https://developer.gnome.org/hig/guidelines/keyboard.html), [adaptive layout](https://developer.gnome.org/hig/guidelines/adaptive.html) and [utility panes](https://developer.gnome.org/hig/patterns/containers/utility-panes.html) inform Linux access conventions and the way panes collapse.
