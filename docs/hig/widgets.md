# Desktop Widgets & Create My Widget

Part of the [LumenStep HIG](README.md). This is the design standard for the [native widget host and studio](../../desktop/LumenWidgets.m), the [widget session broker and validator](../../desktop/widgets.py), the [zero-compile Python helper](../../desktop/lumen_widget.py) and the [Desktop MCP widget tools](assistant.md#desktop-mcp-lumen-mcp-consequence-tiers).

**Right-click empty wallpaper, choose Browse Widgets…, select Create, and describe a custom widget in plain English—or drag a folder, meeting or task straight onto the desktop.** The widget renders natively through LumenKit with zero WebViews and zero compiler dependencies, sleeps at zero wakeups while covered by windows, and flips over to explain its exact data provenance and capabilities.

## 1. Documents the desktop paints, not mini-apps that draw

Widgets are validated declarative documents painted by one standalone Objective-C/LumenKit host (`LumenWidgets`) rather than embedded browser views or independent toolkit processes.

1. **Zero WebViews, zero JS runtimes, zero build step.** Never embed WebKit, Chromium or custom CSS inside desktop widgets. Every placed widget renders from a closed semantic vocabulary using [tokens.json](tokens.json), live Light/Dark/Automatic appearance and accent tint, tabular numerals (`LMDrawTabularString`), [analytical springs](README.md#motion-has-a-destination) (`0 ms` under **Reduce motion**), RTL mirroring (`LMLogicalRect`) and native [AT-SPI accessibility](../../desktop/LumenAccessibility.m).
2. **Per-widget `BOTTOM` surfaces, milled wallpaper apertures (`Z - 1`).** Keep the wallpaper on `ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND` (`Z = 0`). Place each visible desktop widget on its own `ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM` surface sized to its exact card bounds (`168 × 168` **Small**, `360 × 168` **Wide**, or `360 × 360` **Large**, snapping to a `24`-unit grid where `2 × LMSizeWidgetSmall + LMSizeWidgetGap == LMSizeWidgetWide`). Resting desktop widgets sit optically *behind* the wallpaper inside a **Milled Wallpaper Aperture** (`Z - 1`): a `4.5%` cooler matte recessed substrate (`#EAEEF6` Light / `#161C29` Dark, blended subtly with `windowBg`), a directional overhead inset shadow cast from the top cut edge over the widget face, and a `1px` lower-lip grazing catchlight outside the bottom rim—establishing an unmistakable three-plane depth hierarchy (**Floating App Windows `Z + 1` > Wallpaper `Z = 0` > Recessed Desktop Widgets `Z - 1`**). Actively dragging a widget or entering **Quick Peek (`Super+W`)** temporarily lifts the card onto a raised `controlBg` surface (`Z + 1`). Empty wallpaper keeps zero widget surface above it so primary clicks do nothing and secondary clicks always reach the compositor's desktop menu.
3. **Quick Peek (`Super+W`).** Pressing **`Super+W`** raises placed widgets to `ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY` with on-demand keyboard interactivity and a top-center Quick Peek bar (**`✦ Widgets · Browse… · + Create · Esc`**) without minimizing or moving open windows. Keyboard and screen-reader users traverse widgets and controls with `Tab` and arrows, activate controls with `Space` or `Return`, flip provenance with `I`, open the editor with `E` and return focus to their work with `Escape`. When zero widgets are placed, `Super+W` opens **Browse Widgets** directly.
4. **Purposeful Lifetime.** When no widgets are placed on the desktop and the **Widgets** studio window is closed, `LumenWidgets` exits completely (`0` processes, `0 MB` RAM). Declarative widgets bound to desktop sources run with **zero persistent provider subprocesses**. Even a `SIGKILL` of `LumenWidgets` or a crashing scripted provider must leave `LumenShell`, the panel, the dock and open applications unaffected while retaining the last valid widget snapshot.

## 2. Closed primitive vocabulary & 12-cell verification

Widgets compose a small set of semantic primitives—never pixel coordinates, raw fonts or hex colors:

| Category | Primitives | Behavior |
| --- | --- | --- |
| Layout | `column`, `row`, `grid`, `stack`, `spacer` | Adaptive token spacing and priority-ordered `keep` collapse (`keep: 1` dropped last) |
| Readouts | `text`, `number`, `countdown`, `symbol`, `image`, `progress`, `gauge`, `sparkline`, `list` | Optical `Inter` / `Inter Display` sizing, uniform tabular digits (`LMDrawTabularString`), vector symbols (`LumenIcons.h`), `LMProgress` bars/rings, `gauge` dials and `LMChart` traces |
| Controls | `button`, `switch`, `dropTarget` | `32 × 32` minimum targets, `spatialFast` press feedback, typed action IDs and reversible file/text drop intents |

### Wall times

Never hard-code a 12-hour or 24-hour time. **System Settings → Desktop & Dock → Clock format** decides, and placed widgets follow a change at once.

* **In a view,** set `"format": "time"` on a `text` or `number` node and bind an ISO 8601 date-time or an `"HH:MM"` reading. It shows `5:15 PM` or `17:15`. A value with a UTC offset becomes local time; `"HH:MM"` keeps its reading, which suits another city. Text that holds no time passes through unchanged.
* **Override.** `"timeFormat": "12h"` or `"24h"`, or a `$binding` to a `choice` setting, fixes one card. **Someone's Sky** offers this as **Time format** on its back.
* **In `source.py`,** call `ctx.format_time(value)` with a `datetime`, epoch seconds, ISO string or `"HH:MM"`. `ctx.time_format` is `12h` or `24h`, and `ctx.use_24h` is a boolean.
* **Large clocks keep their digits.** Where a `number` such as `12:45 PM` is wider than its card, the digits stay at full size and `AM` or `PM` moves to `12` units on the same baseline. Accessible text always reads the whole time.

### `gauge`

A dial for one bounded reading. The solver computes the fraction, tone and all geometry, and the Cairo and AppKit renderers paint the same result.

| Key | Value |
| --- | --- |
| `style` | `ring` (default): a full circle from 12 o'clock. `arc`: a 270° instrument dial open at the bottom |
| `fraction` | `0.0..1.0` or a `$binding`. Takes precedence over `current` |
| `current` (or `valueNumeric`), `min`, `max` | Computes the fraction. Numbers or `$bindings`; `min` defaults to `0` and `max` to `100` |
| `value` | Center text. Defaults to the rounded percentage |
| `label`, `unit`, `sublabel` | Caption above the dial, short line below the value, and caption below the dial. On a dial smaller than `64` units, `unit` joins the caption below |
| `target` | `0.0..1.0` or a `$binding`. Draws an ink tick across the band |
| `tone`, `thresholds` | Semantic tone (default `accent`). `{"warning": 0.75, "danger": 0.90}` raises the tone once the fraction reaches a limit |

* Out-of-range readings clamp to the ends of the dial. A missing or unusable reading shows `—` on an empty track, never `0%`, and is announced as **No reading**.
* Use `thresholds` only where a high reading is bad. For a battery or a goal, set `tone` instead.
* The empty part of a dial or progress bar stays visible in both appearances: the `rule` color in Dark and a `40%` `outline` blend in Light. Never draw a track in the card's own color.
* The center text shrinks to fit. A dial under `44` units, such as one in a four-column grid, hides a value that cannot fit; assistive technology still announces it.
* In a column, dials grow into the free height of a larger card and shrink to `44` units before the layout overflows. Beside other content in a row, a gauge takes at most `96` units.

```json
{"type": "gauge", "style": "arc", "current": "$used_pct", "unit": "used", "sublabel": "$free_detail",
 "thresholds": {"warning": 0.80, "danger": 0.92}}
```

### `sparkline`

A trace of the latest `32` samples under one header row.

| Key | Value |
| --- | --- |
| `values` | Numbers, oldest first. `null` is a gap: lines and areas break and a bar slot stays empty |
| `style` | `area` (default), `line`, or `bars` (the latest bar at full tone, earlier bars at `48%`) |
| `label`, `current`, `unit` | Header text. `current` defaults to the latest sample |
| `delta`, `deltaTone` | Change shown beside `current`, such as `+12%`. The tone defaults to `secondary`: a rise is not always good, so set `success` or `danger` only when the direction has a meaning |
| `min`, `max` | Scale bounds, as numbers or `$bindings`. The automatic scale includes zero and leaves `8%` headroom |

```json
{"type": "sparkline", "style": "bars", "values": "$week", "label": "Spending", "current": "$total", "delta": "-8%"}
```

### `system.telemetry`

A live source for this device's processor, memory and battery. It reads `/proc` and `/sys/class/power_supply` directly, so it starts no process, needs no grant and contacts no host.

* Bind `$cpu_pct`, `$memory_pct` and `$battery_pct` to a `gauge`, and `$cpu_detail`, `$memory_used`, `$memory_detail`, `$battery_detail` or `$battery_line` to text.
* It refreshes on the shared minute tick while its card is visible, and never while covered, parked or locked. Processor load is the average since the last reading. The first reading uses the one-minute load average.
* A device without a battery shows **No battery** and **AC power**. A reading the system does not provide shows `—`.
* **Browse Widgets → System, Tools & Tips → System Telemetry** places the ready-made card. **Create My Widget** uses this source for prompts about processor, memory or battery levels on this device.

**12-cell matrix gate (`< 100 ms`).** Before a widget from **Create My Widget**, `lumen-mcp` or a hot-reloaded bundle is accepted, the validator checks every size (`small`, `wide`, `large`) across Light and Dark palettes, `1×` and `2×` scale, long-string stress (`3×` text expansion and wide tabular numbers) and the `empty` state. Any proposal with `> 0.0 px` overlap, out-of-bounds clipping, `< 4.5:1` text contrast or `< 3.0:1` outline contrast fails with machine-readable JSON-path remedies and a rendered 12-cell contact sheet.

## 3. Zero-wakeup idle, occlusion and lock behavior

Widgets exist for the moments the desktop is visible and go completely quiet while you work.

* **Event-driven first.** Clocks share one minute-boundary timer (showing seconds only in the final minute of an active countdown). Folder, Calendar, Contacts, Continuity and Live Activity widgets wake on filesystem or service events rather than polling loops.
* **Occlusion freeze.** When a widget is covered by a maximized, fullscreen or overlapping window on the same display and the active workspace—or sits on an inactive workspace, an inactive [Scene](../console.md#try-a-scene), an unsatisfied moment condition (`external_display`, `continuity_paired`), or under `$LUMEN_RUN/locked`—the broker suspends its visual timers and discretionary refreshes (**`0.0` wakeups/sec** and **`0` surface commits**). Revealing the desktop or pressing `Super+W` refreshes stale sources once.
* **Screen lock.** Whenever `$LUMEN_RUN/locked` exists, private widgets hide immediately, scripted providers freeze and every widget MCP or studio mutation request is rejected.
* **Sample data stays in previews.** A placed widget shows its bundle's `sample` only until its source first answers. After that, a source with nothing to show renders the `empty` message, never the sample.
* **Up Next.** `calendar.next` merges calendars on this computer with Online Accounts and refreshes when either changes. Within a day, an appointment with a time leads an all-day event. An all-day event under way reads **Today · All day**, with no countdown.

## 4. Browse Widgets & Create My Widget Studio

Open **Widgets** from the desktop background menu (**Browse Widgets…**), **`✦ → Widgets…`**, **All Apps → Widgets**, **`Super+/` Actions**, or **`Super+W`**. Build the studio as a standard `LMDocumentWindow` (`920 × 640` initial, `48`-unit unified header) with three modes:

1. **Browse Widgets.** Searchable catalog of ready-to-place widgets and **Create My Widget** prompt cards across **Productivity & Focus**, **Daily Habits**, **Important Dates & Travel**, **World Clock & Sky**, **Weather & Sports**, **Finance**, and **System, Tools & Tips**, with a prominent **`+ Create`** action in the header. With two or more displays, **Place on** beside it picks where new widgets go, here and in **Create My Widget**. It starts on the display in use and forgets the choice when the studio closes. A window too narrow for the caption shows only the pop-up.
2. **Create My Widget.** Combines curated starter prompt cards, a live interactive native widget preview stage (switchable across **Small**, **Wide** and **Large**, **Front** vs **Back / Settings**, and the **12-cell verification badge**), conversational follow-up history with `Ctrl+Z` / `Ctrl+Shift+Z` revision undo/redo, and a bottom **Describe your widget…** prompt field. Uses the user's signed-in subscription CLI in [Assistant](assistant.md) when connected (stamping `Agent · Model`) and falls back seamlessly to local deterministic synthesis offline or in Preview—with zero API keys required.
3. **On My Desktop.** Lists placed widgets with size, display, scene/moment visibility, capability grants, **Edit**, **Flip**, **Move** and **Remove**. Undo after **Remove** restores the widget's state, display, position, scene and moment.

### Every widget has a back

Secondary-clicking a widget (or choosing **Flip** / pressing `I` in Quick Peek) flips the card to reveal:
* **Plain-language provenance:** what data it reads, whether it contacts any network host, what wakes it, and when it last updated.
* **Auto-generated `LMForm` inspector:** declared `settings` fields (labels, stops, cities, dates, folders, thresholds) become immediate native controls so non-programmers customize widgets without editing JSON or Python.
* **Edit in Studio…:** jumps into **Create My Widget** to refine the widget conversationally (*"show days instead of hours"*, *"add a reset button"*).

## 5. Tear-off objects, Work Bookmarks and retiring widgets

* **Drop-to-bind & bi-directional drops.** Dropping a folder, `.ics` calendar file, `.vcf` contact or Markdown note onto **Widgets** (or tearing off a desktop object) creates a live widget bound to that resource that keeps updating after the owning app exits. Dropping files onto a Folder widget copies them in using **`Keep Both`** collision safety; dropping a file or text onto a Contact or Meeting widget opens an **unsent pre-filled Mail compose draft** (never sending automatically).
* **Work Bookmarks.** Captures a one-line note (*"reconciling March totals"*) alongside the live [Scene](../console.md#try-a-scene) window layout and open file paths; activating the card restores the workspace arrangement and files in one click.
* **Widgets that finish (`until`).** Any widget may declare a completion condition (such as a countdown reaching zero or a watched Live Activity finishing). Upon completion, it highlights the outcome with one next action and retires cleanly on acknowledgement rather than becoming permanent clutter.

## 6. Zero-compile Python sandboxing & taint isolation

Custom widgets that compute beyond built-in sources include an optional Python 3 standard-library `source.py` (`def load(ctx): -> dict`) executed as a **one-shot ephemeral worker under Bubblewrap (`bwrap`)** with `< 100 ms` `inotify` hot-reload on save.

1. **Private Data XOR Network by default.** A widget may hold private local data grants (Calendar, Contacts, Mail summaries, local folders) **or** broker-fetched `https://` host grants (`hosts`), **never both** without an explicit owner cross-grant review.
2. **Hermetic `bwrap` worker.** Scripted workers run with `--unshare-net`, no `$HOME`, no Wayland socket, no D-Bus session bus, no `lumen-mcp.sock`, private tmpfs `/tmp`, bounded CPU/memory limits and full `_PROTECTED_REL_PREFIXES` (`~/.ssh`, `~/.gnupg`, keyrings, CLI auth) shielding. The broker performs allowlisted HTTPS GET fetches itself and passes bounded JSON into worker `stdin`.
3. **Widgets never inherit Assistant `Full Access`.** Because a placed widget outlives the conversation that created it, installing a widget or widening its grants (`widgets_install`, `widgets_update`) is always a Tier-3 reviewed action requiring explicit user approval.
4. **Broker-mediated HTTPS prefetch.** Host-granted widgets fetch declared `source.urls` through `WidgetHttpFetcher` in the broker, never from inside the worker. Responses are cached conditionally via `ETag` / `If-Modified-Since` (`304 Not Modified` reuses the cached body without re-parsing), capped at `256 KiB`, pinned to approved `grants.hosts` across redirects, and fall back to the last good snapshot with an `Offline` age stamp when unreachable. The worker keeps `bwrap --unshare-all`, remaining air-gapped even while its data arrives over HTTPS.

## 7. Keep on Desktop, Assistant cards & Desktop settings

* **Keep on Desktop.** Native **Files**, **Calendar**, **Contacts**, **Editor**, **Reader**, **Recorder** and **Mail** offer **Keep on Desktop** on the active object (a local folder, `.md`/`.txt`/`.ics`/`.vcf` file, selected Calendar event, selected Contact, saved/unsaved Editor note, Reader feed, recording or message), sending a typed `drop_bind` or `pin_object` request over `lumen-widgets.sock` (or queuing cleanly when the host has not yet started). Every app sends through the shared [`LumenWidgetPin.h`](../../kit/LumenWidgetPin.h) and shows its result.
* **Reader, Recorder and Mail cards.** `widget_producers.py` resolves `reader.feed`, `recorder.memo` and `mail.thread` from the app's own local store with no network or provider process. All three are private sources: hidden while locked, never combined with network hosts by default, and invalid unless `grants.local_sources` names them. A missing, damaged or protected store leaves the pinned fields in place. Pins hold bounded plain text, never markup, credentials or a feed address. Pinned fields live in the placed widget's settings, so an exported bundle carries none of them.
* **Card actions.** **New Memo** is the one action that turns on the microphone. It works only on a `recorder.memo` card and shows Recorder. **Reply Draft** opens an unsent message. Files dropped anywhere on a Mail card are copied into Mail's **Unsent Drafts** within the composer's limits. Protected files, links and folders are refused. The Mail card offers Wide and Large, where both button labels fit.
* **Assistant (`Super+A`) previews & outcome chips.** When Assistant validates, previews or installs a widget via `lumen-mcp`, it renders an inline single-card preview PNG above 1-click outcome chips (**Open in Create My Widget**, **Peek Widgets (`Super+W`)**, **Edit in Studio**). Chips never bypass the Tier-3 persistent-grant review in section 6.
* **System Settings → Desktop & Dock → Desktop Widgets.** Provides a **Show widgets on desktop** switch (`set_desktop_enabled`, hiding and freezing placed widgets without uninstalling them), a live **Placed widgets** count, and **Browse Widgets…** and **Create My Widget…** buttons.
* **24-unit snap ghost.** While dragging a card across the desktop, a click-through ghost on the card's own layer (`10%` accent wash with a `1.5`-unit dashed accent outline) marks the nearest `24`-unit (`LMSizeWidgetGap`) snap cell matching `WidgetBroker.snap_position`, disappearing on release as the card lands on that cell.
* **Shareable `.lumenwidget` bundles.** **Export Widget…** in a card's context menu writes a `.lumenwidget` bundle with personal settings, local paths, history and grant approvals stripped; **Import Widget Bundle…** (or double-clicking a `.lumenwidget` in **Files**) stages the bundle as a zero-grant `12/12`-checked preview in **Create My Widget** without auto-installing.

## 8. Direct Wallpaper Drag-to-Pin, Now Playing & Paired Phone

* **Direct Wallpaper Drag-to-Pin.** Dragging a local, non-Trash folder or a `.md`, `.txt`, `.ics`, `.vcf` or `.lumenwidget` file out of **Files** sends `wallpaper_drop_wake` with `active: true`; the end of the drag (drop, `Escape` or release) sends `active: false`. Only in between does a `360 × 64` **Drop to Keep on Desktop** target float on the `TOP` layer, centered below the panel of every connected display: a dashed accent outline at rest, a solid focus outline with a soft accent wash on hover. Dropping binds a widget and places it on the display that received the drop; a `.lumenwidget` opens as a zero-grant preview instead. Empty wallpaper never carries a standing drop surface, so right-click always reaches the desktop menu. The target takes no keyboard focus and is hidden while locked; keyboard users have **Keep on Desktop** (section 7).
* **`image` primitive.** A readable local file is drawn aspect-fill inside a rounded frame; a missing or unreadable one shows a bordered placeholder plate with an optional `fallbackIcon`. It never fetches from the network.
* **Now Playing** and **Paired Phone.** First-party cards that use the `image` primitive for album art and recent phone photo thumbnails. They stay legible with no player or no paired phone.
* **Desktop Widget starter.** **ProjectCenter** offers a **Desktop Widget** template as the starting point for a custom widget project; the result passes the same validation and grant review as any other widget.

* **Lumen console.** `/widgets`, or `lumen widgets` in a terminal, lists each widget with its display and state, and can hide, peek, draft, validate, import, move to another display, pin to a scene, remove and undo. It uses the same broker and grant review as the desktop. See [Manage desktop widgets](../console.md#manage-desktop-widgets).

## 9. Multi-Monitor Widget Bays

Each connected display is its own widget bay. A widget belongs to the monitor the user put it on, not to a port or to whichever display is primary.

* **Independent bays.** Every display has its own `24`-unit grid, bounded by that display's panel and dock. Snapping, free-cell search, collision and occlusion consider only that display, so a maximized window on the laptop never freezes a widget on the desk monitor.
* **New widgets go where you are working.** Without a chosen display, a new widget goes to the focused window's display, then the studio's, then the primary one. An explicit choice in the studio, a drop target or a caller always wins.
* **Drag across displays.** A card follows the pointer onto any connected display in one hold. A click-through copy of the card moves with the pointer on the `TOP` layer (`OVERLAY` in Quick Peek), the snap ghost marks the cell on the display under the pointer, and a faint placeholder stays in the old cell. In a gap between displays of different sizes, the nearest display is used. The surface that took the press stays mapped and still until release, because it holds the pointer grab and all motion is reported relative to it. Nothing is saved before the release.
* **Identity follows the monitor.** Placement stores the connector (`output`) and the monitor's EDID identity (`display_id`). A monitor that returns on another port gets its widgets back. When the EDID is missing or unreadable, match by connector and keep the saved identity. Identical monitors that share an identity keep separate bays. Older placements without `display_id` gain one the first time their display is seen.
* **Park, never migrate.** When a display disconnects, its widgets are parked: no surface, no timers, no refreshes and no change to their saved position. They never move onto another display by themselves. Reconnecting restores each one to its exact cell, clamped into bounds only if the display came back smaller. Turning every display off parks nothing. With only parked widgets left, `LumenWidgets` exits until a display returns (see [Purposeful Lifetime](README.md#purposeful-lifetime)).
* **Bring Here.** **On My Desktop** names each widget's display. A parked widget reads **Parked · Display disconnected** and offers **Bring Here**, which places it on the display showing the studio. That is a deliberate move, so the widget stays there when its old display returns.
* **Move to Display.** With two or more displays, a card's context menu lists each one: the current display is checked as **Display: *name***, the others read **Move to *name***. Moving takes the next free cell on that display. Displays that share a label add their connector name. **On My Desktop** offers the same with **Move to *name***, or a **Move to…** menu when there are several other displays.
* **Card context menu.** Secondary click anywhere on a card, including over its buttons, or `Menu` / `Shift+F10` on a focused card in Quick Peek, opens the menu, with **Edit Widget…** and **Remove from Desktop**, on a transparent `OVERLAY` surface covering that display, so it is never clipped to the card. It widens to fit its longest command, up to `menuMax`, and follows the shared menu keyboard behavior. `Escape` or a click elsewhere closes only the menu and leaves Quick Peek open. A secondary click on another card opens that card's menu instead.
* **Event-driven inventory.** The broker caches the display list. It refreshes at startup, on display topology events, and on an explicit `outputs_changed` or `hello`, never on a timer.

## Acceptance

| Exercise | Pass condition |
| --- | --- |
| Right-click empty wallpaper with placed widgets active | Compositor desktop menu opens with **Browse Widgets…** first; widget surfaces do not intercept empty wallpaper clicks |
| Open **Browse Widgets → Create**, generate a custom widget from a plain-English prompt, refine it conversationally, undo/redo, resize **Small → Wide → Large**, and **Add to Desktop** | Passes 12-cell layout/contrast validation in `< 100 ms` (`0.0 px` overlap/clipping, `≥ 4.5:1` text contrast), hot-reloads file edits in `< 100 ms`, flips to show provenance + `LMForm` settings |
| Place a `gauge` in `ring` and `arc` styles and a `sparkline` in `area`, `line` and `bars` styles at every size, in Light and Dark, with sample, stress, gap and missing data | Dials, captions and header text stay inside their frames without overlap; crossing a threshold changes the tone; gaps stay open; a missing reading shows `—`; the desktop and the contact sheet match; the card's accessible name includes the label, reading and delta |
| Place **System Telemetry**, watch it for two minutes, cover it, then lock the screen; repeat on a device without a battery | Readings match the device and change on the minute tick with `0` provider processes; a covered or locked card records `0` wakeups; the header reads **AC power** without a battery |
| Place **Up Next** and a small **Someone's Sky**, then switch **Clock format** between 12-hour and 24-hour | Both cards change at once and show every digit with AM or PM; a card whose **Time format** is set keeps it |
| Place **Up Next** with an all-day event and an online appointment on the same day, then with no events; place **Folder Watch** on an empty folder and **Live Jobs** with no jobs | The countdown targets the appointment and the list shows both; with nothing to show, each card reads its `empty` message and no sample text appears |
| Secondary-click a button on a card, then choose **Edit Widget…**; repeat and choose **Remove from Desktop** | The card's menu opens without pressing the button; both commands work without opening the Widgets app first |
| Bind a folder and calendar widget, quit **Files** and **Calendar**, add a file externally, and drop a PDF onto a Contact widget | Folder widget updates via filesystem events with `0` provider subprocesses; Contact drop prepares one unsent draft without sending |
| Choose **Keep on Desktop** in **Reader**, **Recorder** (with and without a recording) and **Mail**, then refresh the feed, record a memo, receive a local reply, and drop a file and a protected file onto the Mail card | Each card passes 12-cell validation in `< 100 ms` and follows its store; the empty Recorder selection places **Quick Voice Memo**; the file lands in one unsent draft, the protected file is refused, and nothing is sent |
| Save a **Work Bookmark** and an `until`-predicate widget, rearrange windows, click the bookmark, and satisfy `until` | Bookmark restores the saved layout; finished widget transitions to completed state and retires cleanly |
| Probe `bwrap` provider with `~/.ssh` read, undeclared host fetch, private+network taint mix, infinite loop, malformed JSON, `SIGKILL` of `LumenWidgets`, `Full Access` grant bypass, and `$LUMEN_RUN/locked` | Every exploit/fault fails closed; last-good widget snapshot survives crashes; `LumenShell` stays uninterrupted; occluded/locked widgets record `0` wakeups over 10 s; `Super+W` Quick Peek exposes full AT-SPI tree and keyboard actions |
| Open **System Settings → Desktop & Dock**, toggle **Show widgets on desktop** off and on, then press **Browse Widgets…** and **Create My Widget…** | Section shows the placed-widget count; the switch hides and restores widgets without removing them; each button opens the studio in the matching mode |
| Drag a Small widget across the desktop with the pointer, pause over several cells, and release | Ghost stays on the 24-unit cell nearest the pointer, is click-through and keyboard-inert, and disappears on release; the card lands on that exact cell |
| With displays of different sizes side by side, drag a card onto the other display, back and forth in one hold, through the gap beside the shorter display, into a far corner, and with fast flicks | The card and ghost stay under the pointer on every display without a jump or a blank frame; the card lands on the cell under the pointer; nothing is saved before release; `LumenWidgets` keeps the same process |
| With two displays, focus a window on the second one and add a widget from the console, then from the studio with **Place on** at its default and at the other display; press **Move to *name*** in **On My Desktop** | Each widget lands on the focused, studio or chosen display; the move takes a free cell on the named display |
| Choose **Export Widget…**, save a `.lumenwidget` with a name containing `/`, then **Import Widget Bundle…** it on another profile | File name is sanitized; the import opens in Create My Widget with zero grants and no widget placed until the user adds it |
| Drag a folder from **Files** over the wallpaper, drop it on the target, then repeat and cancel with `Escape`; right-click empty wallpaper before and after | The target appears only during the drag; the drop places one bound widget; cancel places nothing and `LumenWidgets` exits if it has no other work; right-click always opens the desktop menu |
| Show **Now Playing** and **Paired Phone** with art present, missing and replaced at the same path | Art is aspect-filled within its rounded frame, a missing file shows the placeholder, and a replaced file is redrawn |
| Create a **Desktop Widget** project in **ProjectCenter** from the template and preview it | The unmodified starter passes 12-cell validation and requests no grants until the user approves them |
| With widgets on two displays, disconnect one, wait, then reconnect it on another port | Its widgets park with `0` wakeups and `0` surfaces; the other display's widgets do not move; each returns to its exact cell |
| Reconnect a display at a lower resolution | Its widgets are clamped inside the new bounds and stay on that display |
| While a display is disconnected, open **On My Desktop** and press **Bring Here** on a parked widget, then reconnect the display | The row reads **Parked · Display disconnected**; the widget lands in a free cell on the studio's display and stays there after the reconnect |
| Secondary-click a card near the display edge, choose **Move to *name*** with the pointer, then again by typing its first letters and pressing `Return`; open the menu with `Shift+F10` in Quick Peek and press `Escape` | The full menu is visible; the widget moves to a free cell on the named display both ways; `Escape` closes the menu and Quick Peek stays open |
| Maximize a window on one display | Only that display's widgets freeze |
| Pin a widget to a display, scene and moment, remove it and undo, from the desktop and with `/widgets undo` | It returns to the same cell and display with its state, scene and moment |
| Drag a folder from **Files** to the drop target on the second display | A target appears on every display; the widget is placed on the display that received the drop |
