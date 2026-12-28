# Desktop Widgets & Create My Widget

Part of the [LumenStep HIG](README.md). This is the design standard for the [native widget host and studio](../../desktop/LumenWidgets.m), the [widget session broker and validator](../../desktop/widgets.py), the [zero-compile Python helper](../../desktop/lumen_widget.py), the [weather source](../../desktop/widget_weather.py), the [brief the assistant writes widgets from](../../desktop/widget_author.py) and the [Desktop MCP widget tools](assistant.md#desktop-mcp-lumen-mcp-consequence-tiers).

**Right-click empty wallpaper, choose Browse Widgets…, select Create, and describe the widget you want in plain English—or drag a folder, meeting or task straight onto the desktop.** The widget renders natively through LumenKit with zero WebViews and zero compiler dependencies, sleeps at zero wakeups while covered by windows, and flips over to explain its exact data provenance and capabilities.

## 1. Documents the desktop paints, not mini-apps that draw

Widgets are validated declarative documents painted by one standalone Objective-C/LumenKit host (`LumenWidgets`) rather than embedded browser views or independent toolkit processes.

1. **Zero WebViews, zero JS runtimes, zero build step.** Never embed WebKit, Chromium or custom CSS inside desktop widgets. Every placed widget renders from a closed semantic vocabulary using [tokens.json](tokens.json), live Light/Dark/Automatic appearance and accent tint, tabular numerals (`LMDrawTabularString`), [analytical springs](README.md#motion-has-a-destination) (`0 ms` under **Reduce motion**), RTL mirroring (`LMLogicalRect`) and native [AT-SPI accessibility](../../desktop/LumenAccessibility.m).
2. **Per-widget `BOTTOM` surfaces, milled wallpaper apertures (`Z - 1`).** Keep the wallpaper on `ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND` (`Z = 0`). Place each visible desktop widget on its own `ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM` surface sized to its exact card bounds (`168 × 168` **Small** `1×1`, `360 × 168` **Medium** `2×1`, `360 × 360` **Large** `2×2`, or `552 × 168` **Wide** `3×1`, snapping to a `24`-unit grid where `N × LMSizeWidgetSmall + (N − 1) × LMSizeWidgetGap` defines each span). Resting desktop widgets sit optically *behind* the wallpaper inside a **Milled Wallpaper Aperture** (`Z - 1`): a `4.5%` cooler matte recessed substrate (`palette.light.widgetWell` `#EAEEF6` Light / `palette.dark.widgetWell` `#161C29` Dark, blended subtly with `windowBg`), a directional overhead inset shadow cast from the top cut edge over the widget face, and a `1px` rim that is shaded at the top and catches the light at the bottom, each fading out down the sides—establishing an unmistakable three-plane depth hierarchy (**Floating App Windows `Z + 1` > Wallpaper `Z = 0` > Recessed Desktop Widgets `Z - 1`**). Actively dragging a widget or entering **Quick Peek (`Super+W`)** temporarily lifts the card onto a raised `controlBg` surface (`Z + 1`). Empty wallpaper keeps zero widget surface above it so primary clicks do nothing and secondary clicks always reach the compositor's desktop menu.
3. **Quick Peek (`Super+W`).** Pressing **`Super+W`** raises placed widgets to `ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY` with on-demand keyboard interactivity and a top-center Quick Peek bar (**`✦ Widgets · Browse… · + Create · Esc`**) without minimizing or moving open windows. Keyboard and screen-reader users traverse widgets and controls with `Tab` and arrows, activate controls with `Space` or `Return`, flip provenance with `I`, open the editor with `E` and return focus to their work with `Escape`. When zero widgets are placed, `Super+W` opens **Browse Widgets** directly.
4. **Purposeful Lifetime.** When no widgets are placed on the desktop and the **Widgets** studio window is closed, `LumenWidgets` exits completely (`0` processes, `0 MB` RAM). Declarative widgets bound to desktop sources run with **zero persistent provider subprocesses**. Even a `SIGKILL` of `LumenWidgets` or a crashing scripted provider must leave `LumenShell`, the panel, the dock and open applications unaffected while retaining the last valid widget snapshot.

## 2. Closed primitive vocabulary & 16-cell verification

Widgets compose a small set of semantic primitives—never pixel coordinates, raw fonts or hex colors:

| Category | Primitives | Behavior |
| --- | --- | --- |
| Layout | `column`, `row`, `grid`, `stack`, `spacer` | Adaptive token spacing and priority-ordered `keep` collapse (`keep: 1` dropped last) |
| Readouts | `text`, `number`, `countdown`, `symbol`, `image`, `progress`, `gauge`, `sparkline`, `list`, `clockFace`, `calendarGrid` | Optical `Google Sans Flex` / `Google Sans Flex Display` sizing, uniform tabular digits (`LMDrawTabularString`), vector symbols (`LumenIcons.h`), `LMProgress` bars/rings, `gauge` dials, `LMChart` traces, scalloped/chronograph/stacked clock faces and 7-column month calendars |
| Controls | `button`, `switch`, `toggle`, `textInput`, `carousel`, `dropTarget` | `32 × 32` minimum targets, `38 × 22` HIG v1.11 switches (`toggle`/`switch`), on-demand keyboard `textInput` fields, multi-page `carousel` containers with automatic `tabs`→`arrows` step-down, `spatialFast` press/slide feedback, typed action IDs and reversible file/text drop intents |

* **One view, four sizes.** Any node may carry `"sizes": ["medium", "large", "wide"]`. It is laid out only at those card sizes, so one view can show a single reading when Small and a multi-column layout when Medium, Large, or Wide without a second bundle.
* **Visibility scopes.** Every widget declares `"visibility": "desktop" | "lock_screen" | "both"` and optional `"allowed_visibilities"`. Widgets with private local data or `secret` API keys are restricted to `"desktop"` and excluded from the read-only Lock Screen snapshot (`$LUMEN_RUN/lumen-lock-widgets.json`).
* **Drop-in bundle registration.** Bundled widgets live under `desktop/widget_bundles/<slug>/` (`widget.json`, optional trusted `plugin.py`, optional sandboxed `source.py`, optional `test_widget.py`) and register automatically through `desktop/widget_registry.py` without editing core engine files. Run `bash desktop/check-widget-bundle <slug>` to validate.
* **Symbols follow the data.** A `symbol` takes a fixed `name` or a `$binding`, and a `list` row may carry an `icon`. A name the desktop does not know draws the neutral fallback symbol and is refused by validation when it is fixed in the view.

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

### `weather.forecast`

Current conditions and a five-day outlook for one place, from [Open-Meteo](https://open-meteo.com/). It needs no account or key and runs no script.

* The bundle declares a text setting `location` and a choice setting `units` (`auto`, `fahrenheit`, `celsius`), and grants exactly `geocoding-api.open-meteo.com` and `api.open-meteo.com`. Validation refuses any other host for this source.
* The place is looked up once and kept with the widget. Later refreshes read only the forecast. Changing **Place** on the back looks it up again. A place can be `Springfield, IL` or `Lisbon, Portugal`: the region or country after the comma picks between towns that share a name.
* With **Place** empty the widget shows [My place](#my-place) when the owner has set one. That needs no lookup, so only the forecast host is contacted, and the field reads **My place · *town***. Changing or removing My place refreshes the card at once.
* `auto` follows the measurement units of the owner's region.
* Bind `$location`, `$region`, `$temp`, `$condition`, `$icon`, `$feels`, `$high`, `$low`, `$high_low`, `$humidity`, `$wind` and `$rain`, and the lists `$days` (today first) and `$later`. Each list row has `title`, `detail`, `icon` and `summary`.
* With no place on the widget and no My place, the card reads **Right-click and choose Flip to set a place**. A place that cannot be found reads **Couldn’t find “*name*”. Check the spelling on the back.** Without a connection it reads **Waiting for a connection**. None of these shows sample weather.
* The back names both hosts and carries the attribution **Weather data by Open-Meteo.com**.
* **Browse Widgets → Weather → Weather** places the ready-made card. **Create My Widget** uses this source for a request about weather or a forecast. When the request names no place it shows My place and says so, or asks for a town when none is set. An answer such as *use my location* gets the same treatment, with one sentence naming **System Settings → Desktop & Dock** when My place is not set.

**16-cell matrix gate (`< 100 ms`).** Before a widget from **Create My Widget**, `lumen-mcp` or a hot-reloaded bundle is accepted, the validator checks every size (`small`, `medium`, `large`, `wide`) across Light and Dark palettes, `1×` and `2×` scale, long-string stress (`3×` text expansion and wide tabular numbers) and the `empty` state (plus every extra `carousel` page at every declared size). Any proposal with `> 0.0 px` overlap, out-of-bounds clipping, `< 4.5:1` text contrast or `< 3.0:1` outline contrast fails with machine-readable JSON-path remedies and a rendered 16-cell contact sheet.

## 3. Zero-wakeup idle, occlusion and lock behavior

Widgets exist for the moments the desktop is visible and go completely quiet while you work.

* **Adaptive refresh policies.** Bundles declare `"refresh": {"mode": "event" | "minute" | "second" | "adaptive" | "polled", ...}`. Prefer `event` first; clocks share one minute-boundary timer and escalate to `second` only under active `adaptive` conditions (such as an opted-in seconds hand or ringing alarm). `polled` refreshes (`≥ 15 s` local, `≥ 60 s` network) coalesce overlapping due times into one wakeup. Folder, Calendar, Contacts, Continuity and Live Activity widgets wake on filesystem or service events rather than polling loops.
* **Occlusion freeze.** When a widget is covered by a maximized, fullscreen or overlapping window on the same display and the active workspace—or sits on an inactive workspace, an inactive [Scene](../console.md#try-a-scene), an unsatisfied moment condition (`external_display`, `continuity_paired`), or under `$LUMEN_RUN/locked`—the broker suspends its visual timers and discretionary refreshes (**`0.0` wakeups/sec** and **`0` surface commits**). Revealing the desktop or pressing `Super+W` refreshes stale sources once.
* **Screen lock.** Whenever `$LUMEN_RUN/locked` exists, private widgets hide immediately, scripted providers freeze and every widget MCP or studio mutation request is rejected.
* **Sample data stays in previews.** A placed widget shows its bundle's `sample` only until its source first answers. After that, a source with nothing to show renders the `empty` message, never the sample. A widget that reads the network never shows its sample on the desktop: before its first answer it reads as loading, and after a failure it says so.
* **Network sources refresh on an interval, only while visible.** `source.refresh_seconds` (`60` to `86400`) says how often a scripted or network source is read again. Without it, a widget that reaches a host refreshes every `30` minutes and one that does not refreshes only when asked. The shared minute tick starts a due refresh; nothing else wakes for it. A failed read is tried again after `5` minutes. Reads happen off the main loop, so a slow host never stalls the desktop, and a covered, parked or locked card is not refreshed until it is seen again.
* **Up Next.** `calendar.next` merges calendars on this computer with Online Accounts and refreshes when either changes. Within a day, an appointment with a time leads an all-day event. An all-day event under way reads **Today · All day**, with no countdown.

## 4. Browse Widgets & Create My Widget Studio

Open **Widgets** from the desktop background menu (**Browse Widgets…**), **`✦ → Widgets…`**, **All Apps → Widgets**, **`Super+/` Actions**, or **`Super+W`**. Build the studio as a standard `LMDocumentWindow` (`920 × 640` initial, `48`-unit unified header) with three modes:

1. **Browse Widgets.** Searchable master–detail catalog of ready-to-place widgets across **All**, **Time & Weather**, **Productivity**, **System & Media**, and **Utilities & AI**, with instant search filtering (keeping field focus intact), live interactive size-variant previews (**Small**, **Medium**, **Large**, **Wide**), one plain sentence that says what each widget shows, whether it can also be on the lock screen, and a prominent **`+ Create`** action in the header. With two or more displays, **Place on** beside it picks where new widgets go, here and in **Create My Widget**. It starts on the display in use and forgets the choice when the studio closes. A window too narrow for the caption shows only the pop-up.
2. **Create My Widget.** A conversation beside the widget it produces. See [Create My Widget](#create-my-widget) below.
3. **On My Desktop.** Lists placed widgets with size, display, scene/moment visibility, capability grants, **Edit**, **Flip**, **Move** and **Remove**. Undo after **Remove** restores the widget's state, display, position, scene and moment.

### Create My Widget

The person describes what they want, sees that the request was taken, and gets a widget they can try before it reaches the desktop. Nothing on this screen is invented to fill space.

* **It starts empty.** The stage reads **Your widget appears here**. The conversation asks **What would you like on your desktop?** and offers a few ideas. Choosing an idea fills the field and sends nothing, so it can be edited first. No draft exists until the person asks for one.
* **One field, one button.** The field reads **Describe your widget…** and the default button **Create**. Once a draft exists they read **Describe a change…** and **Update**, and every request changes that draft. **Start Over** forgets the draft and its conversation. There is no separate command for a new draft or for refining one.
* **The request shows at once.** It joins the conversation the moment it is sent, before any answer, and the conversation follows its newest line. An answer never arrives out of view.
* **Ready-made first.** A request the desktop can meet by itself (weather, clocks, countdowns, calendar, folders, habits, this computer) is answered at once and stamped **Ready-made**. Anything else is written by the agent connected in [Assistant](assistant.md), stamped `Agent · Model`. The line under the field always says which of the two will answer. The desktop adds no API key and no model of its own.
* **Work in progress is visible and can be stopped.** While the agent works, the line under the field names the step in a verb phrase (**Asking *agent*…**, **Checking the widget…**, **Trying it with *host*…**, **Fixing a problem…**) beside an indeterminate `LMProgress` and **Stop**. The bar appears after `300 ms` and shows no percentage. The work runs in the background: the rest of the studio and the desktop stay responsive, closing the window does not cancel it, and the draft is there on return. An agent that has not answered in four minutes is stopped with a message.
* **Checked before it is shown.** A written widget passes the 16-cell gate and one real run of its source before it becomes the draft. A widget that fails either is sent back to the agent once with the problems. A second failure leaves the current draft untouched and says, in the conversation, that nothing was changed, with the problems listed under it.
* **Never a stand-in.** With no agent connected, a request the ready-made set cannot meet is refused in one sentence that names **System Settings → Actions & AI**. An agent may answer that a request cannot be met and say why, for example because the data needs an account. The desktop never substitutes a different widget or example numbers presented as real.
* **About this widget.** Under the conversation, a short list states in plain words where the draft gets its data, how often it checks and what runs in the sandbox. When the preview could not use real data, the list says **This preview shows example values**.
* **The stage.** **Small**, **Medium**, **Large** and **Wide**, **Settings** / **Front**, **Undo** and **Redo** (`Ctrl+Z`, `Ctrl+Shift+Z`) for whole revisions, and **Add to Desktop** (**Update Widget** when editing a placed one). A change to a setting on the back reads the source again. Adding the widget empties the screen for the next one.
* **View Code.** Shows the draft's `widget.json` and `source.py` read-only in place of the preview. **Preview** returns. This is the same text **Show Widget Files** opens once the widget is placed.
* **Keyboard.** `Tab` follows reading order and comes back round: the request field, **Create** / **Update**, **Start Over**, the sizes, **Settings**, the fields on the back when it is showing, **Undo**, **Redo**, **View Code**, **Add to Desktop**, then the three modes and the title bar. Dimmed and hidden controls are passed. A caption is never a stop.
* **Smallest window.** At `760 × 520` both the conversation and the draft stay on screen. The conversation scrolls, a card taller than the stage scrolls inside it, **View Code** shortens to **Code**, and nothing gains a horizontal scroller. Resizing never loses the draft or what is being typed.
* **Reduce motion.** The progress bar holds still while the agent works. The named step and **Stop** carry the meaning.
* **Drafts from elsewhere are shown, not run.** A bundle that was imported, opened from a file or drafted over `lumen-mcp` is laid out with its sample data. Its hosts are not contacted until the owner adds it. Only a widget written in this conversation is tried out first, and the host it reads is named while that happens.

### Working on a widget by hand

* **Show Widget Files** in a placed card's menu opens its folder (`~/.local/share/lumenstep/widgets/<id>/`) in **Files**. Saving `widget.json` or `source.py` there reloads the card in under `100 ms`. A save that fails validation leaves the last good card in place.
* `lumen widgets validate PATH` checks a folder or bundle with no desktop running. **Export Widget…** and **Import Widget Bundle…** move one between machines. **ProjectCenter → Desktop Widget** is the project form of the same files.
* An agent in a terminal or editor works on widgets through the [`widgets_*` Desktop MCP tools](assistant.md#desktop-mcp-lumen-mcp-consequence-tiers) and writes the same two files. Its drafts open here for review.

### Every widget has a back

Secondary-clicking a widget (or choosing **Flip** / pressing `I` in Quick Peek) flips the card to reveal:
* **Plain-language provenance:** what data it reads, whether it contacts any network host, what wakes it, and when it last updated.
* **Auto-generated `LMForm` inspector:** declared `settings` fields (labels, stops, cities, dates, folders, thresholds) become immediate native controls so non-programmers customize widgets without editing JSON or Python.
* **Edit in Studio…:** opens the widget in **Create My Widget** with its settings and current data, ready for a described change (*"show days instead of hours"*, *"add a reset button"*). **Update Widget** applies it to the placed card.
* A settings form on a card's back keeps what is being typed while the card's data refreshes.
* **Typing on a card on the desktop.** The front of a card at rest never has the keyboard, and turning a card over does not take it, so typing stays in the window being used. The back is a small form: clicking it gives that card the keyboard, as clicking any window does (`on_demand` keyboard interactivity while the back shows, none otherwise). When the card turns to its front the window that had the keyboard has it again without a click. Leaving a field by `Return`, `Tab`, **Done** or the keyboard going elsewhere saves what was typed, and an unchanged value does not read the source again.
* **A key is typed once and never shown again.** A `secret` setting is a secure field. Empty, it carries the widget's own hint about where to get a key. Once a key is saved it reads **Saved. Type to replace**, and leaving it empty keeps the saved key. Key fields come first, so the one a card asks for is there at every size. See [Keys](#keys).
* **Changes reach assistive tools at once.** A card that flips, refreshes or changes its form while nothing is being pressed is announced to the accessibility tree then, not at the next key or pointer event.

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
5. **Addresses may use settings and saved values.** A `source.urls` entry may contain `{settings.key}` and `{state.key}`. An address whose saved value is still missing is skipped, and `ctx.fetched(url)` tells the script which were read. When a run saves a value that completes another address, the source runs again in the same refresh, up to three passes, so a widget can look something up first (a station, a place, an identifier) and then read data for it. Values are percent-encoded and can never supply or change the host: every resolved address is still checked against `grants.hosts`.

### My place

A widget often needs to know roughly where its owner is: local weather, tides, sunrise, the nearest station. The owner says where once, and decides widget by widget who may use it.

* **Set once in System Settings → Desktop & Dock → My Place.** The owner types a town, such as `Springfield, IL`, and presses **Set**. The row then reads the town, region and country that were found, with **Change** and **Remove My Place**. A town that cannot be found, or no connection, says so [under the field](controls.md#what-a-row-says) and changes nothing.
* **A town, never an address.** Coordinates are kept to two decimal places, about a kilometre, with the town's name, region, country and time zone, in `~/.config/lumenstep/place.json` readable only by the owner. Nothing detects the location: it changes only when the owner changes it. Looking up a name sends that name to Open-Meteo and nothing else. Preview and other sessions that are not a personal login keep it in memory only. While [Demo Mode](capture.md#demo-mode) covers personal widgets, weather and scripted cards are hidden, so the town is not shown.
* **Only a widget granted it.** `"grants": {"place": true}` lets a widget use `{place.latitude}`, `{place.longitude}`, `{place.name}`, `{place.region}`, `{place.country}`, `{place.country_code}` and `{place.timezone}` in `source.urls`, and gives its script a read-only `ctx.place`. Without the grant, validation refuses the fields and the script sees `None`. The ready-made Weather widget is the one exception and uses My place only while its own **Place** is empty.
* **Said before it is sent.** A draft's **About this widget** list and a card's back say **Sends My place, *town*, to *host*** for a widget that puts it in an address, and **Uses My place on this computer. Contacts nobody.** for one that only computes with it. `widgets_install` and `widgets_update` with this grant are always reviewed, as for data and network grants.
* **Not set is a state, not an error.** An address that needs My place is skipped while none is set, and the card reads **Set My place in System Settings → Desktop & Dock to use this widget.** It never falls back to a guessed or sample place.

### Keys

Some services need an account. A widget may ask its owner for a key, and the desktop keeps that key away from the widget's files, its script and every host but one.

* **Declared as a setting.** `{"type": "secret", "label": "API key", "host": "api.example.com", "help": "Free at example.com/account"}` under `settings`, up to four per widget. `host` must be one of `grants.hosts` and may be left out when there is only one. A `secret` has no default and no sample value.
* **Kept in the keyring.** The value goes to the login keyring (Secret Service) with the widget, the setting and the host it was entered for. It is never written to `widget.json`, the widget registry, an exported bundle, a log or an error message, and the studio and the card are told only whether one is saved. Sessions that are not a personal login keep keys in memory until they end. Signing in with a password opens that keyring, so saving a key asks for nothing more. Before any keyring exists a card reads as having no key, and only saving one may ask the owner to choose a keyring password. To the owner all of this is “your saved passwords”: no sentence a person reads says “keyring”, in a widget, in System Settings or anywhere else (`desktop/test_saved_passwords.py`).
* **One host.** `{secret.key}` may appear in an address for that host, or in `source.headers` (`{"api.example.com": {"Authorization": "Bearer {secret.key}"}}`). Validation refuses it anywhere else, and the broker releases a saved key only for the host it was entered for, so editing the widget to name another host leaves the key behind. A request that carries a key follows a redirect only to its own host, and its response is cached without the key in the cache's name.
* **Never in the sandbox.** The script receives the fetched data, never the key or the filled address.
* **Missing or refused.** Without a key the address is skipped and the card reads **Flip this card and add your API key.** A host that answers `401` or `403` reads ***host* did not accept the key. Check it on the back of the card.** Other failures of a keyed request are described, never quoted.
* **Follows the widget.** Removing a widget removes its keys from the keyring. **Undo** puts them back. **Duplicate** copies them. A key typed into a draft is held in memory and saved when the widget is added to the desktop.
* **What an agent may ask for.** An agent prefers a service that needs no key. When one is needed it declares a `secret` setting and says where to get the key. It never asks for a password, and never asks the owner to paste a key into the conversation.

## 7. Keep on Desktop, Assistant cards & Desktop settings

* **Keep on Desktop.** Native **Files**, **Calendar**, **Contacts**, **Editor**, **Reader**, **Recorder** and **Mail** offer **Keep on Desktop** on the active object (a local folder, `.md`/`.txt`/`.ics`/`.vcf` file, selected Calendar event, selected Contact, saved/unsaved Editor note, Reader feed, recording or message), sending a typed `drop_bind` or `pin_object` request over `lumen-widgets.sock` (or queuing cleanly when the host has not yet started). Every app sends through the shared [`LumenWidgetPin.h`](../../kit/LumenWidgetPin.h) and shows its result.
* **Reader, Recorder and Mail cards.** `widget_producers.py` resolves `reader.feed`, `recorder.memo` and `mail.thread` from the app's own local store with no network or provider process. All three are private sources: hidden while locked, never combined with network hosts by default, and invalid unless `grants.local_sources` names them. A missing, damaged or protected store leaves the pinned fields in place. Pins hold bounded plain text, never markup, credentials or a feed address. Pinned fields live in the placed widget's settings, so an exported bundle carries none of them.
* **Card actions.** **New Memo** is the one action that turns on the microphone. It works only on a `recorder.memo` card and shows Recorder. **Reply Draft** opens an unsent message. Files dropped anywhere on a Mail card are copied into Mail's **Unsent Drafts** within the composer's limits. Protected files, links and folders are refused. The Mail card offers Wide and Large, where both button labels fit.
* **Assistant (`Super+A`) previews & outcome chips.** When Assistant validates, previews or installs a widget via `lumen-mcp`, it renders an inline single-card preview PNG above 1-click outcome chips (**Open in Create My Widget**, **Peek Widgets (`Super+W`)**, **Edit in Studio**). Chips never bypass the Tier-3 persistent-grant review in section 6.
* **System Settings → Desktop & Dock → Desktop Widgets.** Provides a **Show widgets on desktop** switch (`set_desktop_enabled`, hiding and freezing placed widgets without uninstalling them), a live **Placed widgets** count, and **Browse Widgets…** and **Create My Widget…** buttons. **My Place** follows it on the same page (see [My place](#my-place)).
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
* **Card context menu.** Secondary click anywhere on a card, including over its buttons, or `Menu` / `Shift+F10` on a focused card in Quick Peek, opens the menu, with **Edit Widget…** and **Remove from Desktop**, on a transparent `OVERLAY` surface covering that display, so it is never clipped to the card. It widens to fit its longest command, up to `menuMax`, and follows the shared menu keyboard behavior. The menu names the `I` and `E` shortcuts only in Quick Peek, where the card has the keyboard and they work. `Escape` or a click elsewhere closes only the menu and leaves Quick Peek open. A secondary click on another card opens that card's menu instead.
* **Event-driven inventory.** The broker caches the display list. It refreshes at startup, on display topology events, and on an explicit `outputs_changed` or `hello`, never on a timer.

## Acceptance

## 5. Home Screen launchers, app groups & smart reflow

Alongside widgets, the Home Screen holds `72 × 72` app launchers and app groups (`LMSizeDesktopCell`, `LMSizeDesktopIcon = 44`, `LMSizeDesktopGroupWell = 48`, `LMSizeDesktopGroupMini = 17`) with no milled aperture well:

* **Adding & removing.** Drag an app out of **All Apps (`Super`)** or the **Dock** onto interior wallpaper (or choose **Add to Desktop** in its context menu). Drag a desktop launcher onto the Dock to pin it. Remove apps, groups or widgets via their right-click menu or by dragging them onto the permanent **Trash** icon at the end of the Dock (`:trash`), which also moves dragged files to Trash with `Keep Both` naming and opens Trash in **Files**.
* **App groups.** Dropping one desktop app onto another creates an unnamed group displaying a `2 × 2` cluster of member mini-icons. Optional group names appear underneath only when set inside the expanded popover; unnamed groups show nothing below. Dragging apps out returns them to the desktop ungrouped (collapsing back to a standalone app at one item and removing at zero).
* **Non-overlapping smart reflow & virtual desktops.** Home Screen items never overlap or partially cover one another; moving or resizing pushes colliding neighbors along the grid with velocity-preserving analytical springs (`LMSpringSpatialDefault` / `LMSpringSpatialFast`, instant under **Reduce motion**). Items belong to the workspace where they are placed (or **Show on All Workspaces**), and dragging across displays or onto the transient top-center **Workspace Drop Strip** moves them across monitors and virtual desktops (`450 ms` hover switch, `500 ms` outer-edge dwell).
* **Additional built-in widgets.** Ten new ready-made cards cover aesthetic clocks (`scallop-clock`, `studio-analog-clock`, `stacked-digital-clock`), multi-city clocks (`world-clocks-multi`), `month-calendar`, `quick-note`, `photo-frame`, `focus-timer`, `battery-devices` and `day-year-progress`.

| Exercise | Pass condition |
| --- | --- |
| Right-click empty wallpaper with placed widgets active | Compositor desktop menu opens with **Browse Widgets…** first; widget surfaces do not intercept empty wallpaper clicks |
| Open **Browse Widgets → Create** with an agent connected. Ask for something no ready-made widget covers, watch it being written, describe a change, undo/redo, resize **Small → Wide → Large**, **View Code**, and **Add to Desktop** | The screen starts empty. The request appears at once and the conversation stays at its newest line. A named step, a progress bar and **Stop** show within `300 ms` and the window stays responsive. The draft shows real values from its host, passes 12-cell validation in `< 100 ms` (`0.0 px` overlap/clipping, `≥ 4.5:1` text contrast), and its code can be read. After adding, the screen is empty again |
| In **Create**, ask for *a weather widget* without naming a place, then answer with a town and region. Repeat offline, and with a place that does not exist | A **Ready-made** weather draft asks which place. The answer turns the preview live with that town's conditions and outlook at every size. Offline says the preview shows example values. An unknown place says so. Placed, the card never shows sample weather |
| In **Create** with no agent connected, ask for something no ready-made widget covers. With an agent, make it answer with an invalid widget twice, press **Stop** during a request, and let a request time out | Each ends in one plain sentence in the conversation. No draft appears where there was none, an existing draft is unchanged, and nothing is presented as real data |
| In **System Settings**, search for *My place*, type a town and region and press `Return`. Then ask **Create** for *a weather widget*. Change My place, then choose **Remove My Place**. Repeat the lookup offline and with a town that does not exist | Search lands in the field. The row reads the town, region and country found. The weather draft is live for that town without asking, says it is showing My place, and its **Place** field reads **My place · *town***. Only the forecast host is contacted. Placed weather cards with no place of their own follow each change at once and return to **Right-click and choose Flip to set a place** after removal. A failed lookup says why and changes nothing |
| Place a widget granted `place` whose address uses `{place.latitude}`, and one that only reads `ctx.place`; try the fields without the grant; remove My place | The first sends rounded coordinates to its own host and says so on its back. The second contacts nobody. Without the grant validation refuses the widget. With no My place both read **Set My place in System Settings → Desktop & Dock to use this widget.** |
| Ask **Create** for something that needs an account. Open **Settings** on the draft, type the key and press `Return`. Add it to the desktop, flip it, duplicate it, remove it and undo. Edit `widget.json` to name another host. Make the host answer `401`, and redirect to another host | The key field is hidden as typed, then reads **Saved. Type to replace**. The draft turns live. The key is in the keyring and in no file, snapshot, export, log or sandbox input. The duplicate works and the restored widget still has its key. The other host never receives it, and neither does a redirect target. A refused key reads ***host* did not accept the key** without quoting the answer |
| With a window in use, flip a card on the desktop and type. Click the field on its back, type and press `Return`. Type again and press **Done** instead, then type. Flip it, type in the field once more and click the window. Open the card's menu at rest and in Quick Peek | Until the field is clicked the typing stays in the window. After the click it goes to the field, and each of the three ways of leaving saves it. After **Done** the typing is in the window again with no click. The menu names `Ctrl+I` and `Ctrl+E` only in Quick Peek |
| In **Create** with a draft showing its back, press `Tab` through one full cycle. Resize the window to `760 × 520` and back. Turn on **Reduce motion** and send a request | Focus visits every enabled control once in reading order and returns to the request field. At the smallest size every control is on screen with no horizontal scroller, and the studio keeps running through both resizes. The progress bar does not move |
| Import a `.lumenwidget` that declares a host, and draft one over `lumen-mcp` | The draft is laid out with its sample data and its host is not contacted until **Add to Desktop** |
| Place a widget whose script looks up a value on one address and uses it in a second (`{state.key}`); try a saved value that names another host | The first refresh reads both addresses and shows data. The other host is refused |
| Choose **Show Widget Files** on a placed card, edit `widget.json`, save, then save a broken edit | The folder opens in **Files**. The card changes in `< 100 ms`. The broken edit leaves the last good card in place |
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
