# Desktop Widgets & Create My Widget

Part of the [LumenStep HIG](README.md). This is the design standard for the [native widget host and studio](../../desktop/LumenWidgets.m), the [widget session broker and validator](../../desktop/widgets.py), the [zero-compile Python helper](../../desktop/lumen_widget.py) and the [Desktop MCP widget tools](assistant.md#desktop-mcp-lumen-mcp-consequence-tiers).

**Right-click empty wallpaper, choose Browse Widgets…, select Create, and describe a custom widget in plain English—or drag a folder, meeting or task straight onto the desktop.** The widget renders natively through LumenKit with zero WebViews and zero compiler dependencies, sleeps at zero wakeups while covered by windows, and flips over to explain its exact data provenance and capabilities.

## 1. Documents the desktop paints, not mini-apps that draw

Widgets are validated declarative documents painted by one standalone Objective-C/LumenKit host (`LumenWidgets`) rather than embedded browser views or independent toolkit processes.

1. **Zero WebViews, zero JS runtimes, zero build step.** Never embed WebKit, Chromium or custom CSS inside desktop widgets. Every placed widget renders from a closed semantic vocabulary using [tokens.json](tokens.json), live Light/Dark/Automatic appearance and accent tint, tabular numerals (`LMDrawTabularString`), [analytical springs](README.md#motion-has-a-destination) (`0 ms` under **Reduce motion**), RTL mirroring (`LMLogicalRect`) and native [AT-SPI accessibility](../../desktop/LumenAccessibility.m).
2. **Per-widget `BOTTOM` surfaces, untouched wallpaper.** Keep the wallpaper on `ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND`. Place each visible desktop widget on its own `ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM` surface sized to its exact card bounds (`168 × 168` **Small**, `360 × 168` **Wide**, or `360 × 360` **Large**, snapping to a `24`-unit grid where `2 × LMSizeWidgetSmall + LMSizeWidgetGap == LMSizeWidgetWide`). Empty wallpaper keeps zero widget surface above it so primary clicks do nothing and secondary clicks always reach the compositor's desktop menu.
3. **Quick Peek (`Super+W`).** Pressing **`Super+W`** raises placed widgets to `ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY` with on-demand keyboard interactivity and a top-center Quick Peek bar (**`✦ Widgets · Browse… · + Create · Esc`**) without minimizing or moving open windows. Keyboard and screen-reader users traverse widgets and controls with `Tab` and arrows, activate controls with `Space` or `Return`, flip provenance with `I`, open the editor with `E` and return focus to their work with `Escape`. When zero widgets are placed, `Super+W` opens **Browse Widgets** directly.
4. **Purposeful Lifetime.** When no widgets are placed on the desktop and the **Widgets** studio window is closed, `LumenWidgets` exits completely (`0` processes, `0 MB` RAM). Declarative widgets bound to desktop sources run with **zero persistent provider subprocesses**. Even a `SIGKILL` of `LumenWidgets` or a crashing scripted provider must leave `LumenShell`, the panel, the dock and open applications unaffected while retaining the last valid widget snapshot.

## 2. Closed primitive vocabulary & 12-cell verification

Widgets compose ~14 semantic primitives—never pixel coordinates, raw fonts or hex colors:

| Category | Primitives | Behavior |
| --- | --- | --- |
| Layout | `column`, `row`, `grid`, `stack`, `spacer` | Adaptive token spacing and priority-ordered `keep` collapse (`keep: 1` dropped last) |
| Readouts | `text`, `number`, `countdown`, `symbol`, `progress`, `sparkline`, `list` | Optical `Inter` / `Inter Display` sizing, uniform tabular digits (`LMDrawTabularString`), vector symbols (`LumenIcons.h`), `LMProgress` bars/rings and `LMChart` traces |
| Controls | `button`, `switch`, `dropTarget` | `32 × 32` minimum targets, `spatialFast` press feedback, typed action IDs and reversible file/text drop intents |

**12-cell matrix gate (`< 100 ms`).** Before a widget from **Create My Widget**, `lumen-mcp` or a hot-reloaded bundle is accepted, the validator checks every size (`small`, `wide`, `large`) across Light and Dark palettes, `1×` and `2×` scale, long-string stress (`3×` text expansion and wide tabular numbers) and the `empty` state. Any proposal with `> 0.0 px` overlap, out-of-bounds clipping, `< 4.5:1` text contrast or `< 3.0:1` outline contrast fails with machine-readable JSON-path remedies and a rendered 12-cell contact sheet.

## 3. Zero-wakeup idle, occlusion and lock behavior

Widgets exist for the moments the desktop is visible and go completely quiet while you work.

* **Event-driven first.** Clocks share one minute-boundary timer (showing seconds only in the final minute of an active countdown). Folder, Calendar, Contacts, Continuity and Live Activity widgets wake on filesystem or service events rather than polling loops.
* **Occlusion freeze.** When a widget on an output is covered by a maximized, fullscreen or overlapping window on the active workspace—or sits on an inactive workspace, an inactive [Scene](../console.md#try-a-scene), an unsatisfied moment condition (`external_display`, `continuity_paired`), or under `$LUMEN_RUN/locked`—the broker suspends its visual timers and discretionary refreshes (**`0.0` wakeups/sec** and **`0` surface commits**). Revealing the desktop or pressing `Super+W` refreshes stale sources once.
* **Screen lock.** Whenever `$LUMEN_RUN/locked` exists, private widgets hide immediately, scripted providers freeze and every widget MCP or studio mutation request is rejected.

## 4. Browse Widgets & Create My Widget Studio

Open **Widgets** from the desktop background menu (**Browse Widgets…**), **`✦ → Widgets…`**, **All Apps → Widgets**, **`Super+/` Actions**, or **`Super+W`**. Build the studio as a standard `LMDocumentWindow` (`920 × 640` initial, `48`-unit unified header) with three modes:

1. **Browse Widgets.** Searchable catalog of ready-to-place widgets and **Create My Widget** prompt cards across **Productivity & Focus**, **Daily Habits**, **Important Dates & Travel**, **World Clock & Sky**, **Weather & Sports**, **Finance**, and **Tools & System**, with a prominent **`+ Create`** action in the header.
2. **Create My Widget.** Combines curated starter prompt cards, a live interactive native widget preview stage (switchable across **Small**, **Wide** and **Large**, **Front** vs **Back / Settings**, and the **12-cell verification badge**), conversational follow-up history with `Ctrl+Z` / `Ctrl+Shift+Z` revision undo/redo, and a bottom **Describe your widget…** prompt field. Uses the user's signed-in subscription CLI in [Assistant](assistant.md) when connected (stamping `Agent · Model`) and falls back seamlessly to local deterministic synthesis offline or in Preview—with zero API keys required.
3. **On My Desktop.** Lists placed widgets with size, scene/moment visibility, capability grants, **Edit**, **Flip** and **Remove**.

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
4. **Broker-mediated HTTPS prefetch (standard; not yet shipped).** Host-granted widgets fetch through the broker, never from inside the worker. Responses are cached by `ETag` (a `304` refreshes the last-good snapshot without re-downloading), and redirects are pinned to the granted host set and re-checked at every hop. The worker keeps `bwrap --unshare-all`, so it stays air-gapped even while its data arrives over the network.

## 7. Keep on Desktop, Assistant cards & Desktop settings

* **Keep on Desktop (standard; not yet shipped).** Native **Files**, **Calendar**, **Contacts** and **Editor** offer **Keep on Desktop** on the object in front of the user (a folder, a day, a contact, a note). The app hands the broker a typed object reference and a grant; the app owns the data and the widget only repaints from it. The desktop never receives a raw path or database handle it did not already have.
* **Assistant (`Super+A`) previews (standard; not yet shipped).** When Assistant proposes a widget, it renders an inline preview card using the same native host and the 12-cell validator. Its outcome chips are one-click actions (**Add to Desktop**, **Edit in Create My Widget**, **Discard**). Chips never bypass the Tier-3 review in section 6.
* **System Settings → Desktop & Dock → Desktop Widgets.** The section has a **Show widgets on desktop** switch, a **Placed widgets** summary, and **Browse Widgets…** and **Create My Widget…** buttons that open the studio in the matching mode. It appears only in a personal session because widgets belong to a user. The switch's broker half (`set_desktop_enabled`, which hides and restores placed widgets without removing them) is pending in the broker; until it lands, the switch stores the preference and changes nothing on screen.
* **24-unit snap ghost.** Shipped. While a card is dragged, a click-through `BOTTOM` ghost (a 10% accent wash with a 1.5-unit dashed accent outline) appears on the output at the grid cell the card will land on. The grid is 24 units (`LMSizeWidgetGap`) and matches `WidgetBroker.snap_position`. The ghost disappears on release, and the card moves onto that cell as the pointer lets go, so a release between cells never leaves the card off the grid.
* **Shareable `.lumenwidget` bundles.** **Export Widget…** in a card's context menu and **Import Widget Bundle…** in the Widget menu are in the host UI; the broker handlers for `widget_export` and `widget_import_preview` are pending. A bundle never carries grants, so every imported widget opens as a zero-grant preview in **Create My Widget** and needs explicit approval before any private or network grant is added.

## Acceptance

| Exercise | Pass condition |
| --- | --- |
| Right-click empty wallpaper with placed widgets active | Compositor desktop menu opens with **Browse Widgets…** first; widget surfaces do not intercept empty wallpaper clicks |
| Open **Browse Widgets → Create**, generate a custom widget from a plain-English prompt, refine it conversationally, undo/redo, resize **Small → Wide → Large**, and **Add to Desktop** | Passes 12-cell layout/contrast validation in `< 100 ms` (`0.0 px` overlap/clipping, `≥ 4.5:1` text contrast), hot-reloads file edits in `< 100 ms`, flips to show provenance + `LMForm` settings |
| Bind a folder and calendar widget, quit **Files** and **Calendar**, add a file externally, and drop a PDF onto a Contact widget | Folder widget updates via filesystem events with `0` provider subprocesses; Contact drop prepares one unsent draft without sending |
| Save a **Work Bookmark** and an `until`-predicate widget, rearrange windows, click the bookmark, and satisfy `until` | Bookmark restores the saved layout; finished widget transitions to completed state and retires cleanly |
| Probe `bwrap` provider with `~/.ssh` read, undeclared host fetch, private+network taint mix, infinite loop, malformed JSON, `SIGKILL` of `LumenWidgets`, `Full Access` grant bypass, and `$LUMEN_RUN/locked` | Every exploit/fault fails closed; last-good widget snapshot survives crashes; `LumenShell` stays uninterrupted; occluded/locked widgets record `0` wakeups over 10 s; `Super+W` Quick Peek exposes full AT-SPI tree and keyboard actions |
| Open **System Settings → Desktop & Dock**, toggle **Show widgets on desktop** off and on, then press **Browse Widgets…** and **Create My Widget…** | Section shows the placed-widget count; the switch hides and restores widgets without removing them; each button opens the studio in the matching mode |
| Drag a Small widget across the desktop with the pointer, pause over several cells, and release | Ghost stays on the 24-unit cell nearest the pointer, is click-through and keyboard-inert, and disappears on release; the card lands on that exact cell |
| Choose **Export Widget…**, save a `.lumenwidget` with a name containing `/`, then **Import Widget Bundle…** it on another profile | File name is sanitized; the import opens in Create My Widget with zero grants and no widget placed until the user adds it |
