# Personal Apps (`~/Apps/`), `LumenAppHost` & App Builder

Part of the [LumenStep HIG](README.md). This is the design standard for live personal applications stored directly as folders inside `~/Apps/<Name>/`, the native Objective-C / LumenKit host ([LumenAppHost.m](../../desktop/LumenAppHost.m)), the zero-`pip` Python 3 SDK ([lumen_app_sdk.py](../../desktop/lumen_app_sdk.py)), the Bubblewrap worker ([lumen_app_worker.py](../../desktop/lumen_app_worker.py)), and the visual + conversational studio ([LumenAppBuilder.m](../../desktop/LumenAppBuilder.m)).

**Describe an app, tweak a control, or edit a handler—hit Run, and use a real native Wayland app in milliseconds.** There is no packaging step, no separate install directory, no virtualenv, and no permission-dialog maze.

## 1. Plain folders in `~/Apps/`

Each personal app is a self-contained directory inside `~/Apps/`:

```text
~/Apps/MiniCRM/
  app.json      # Window kind, menus, initial state and keyed LumenKit view tree
  app.py        # Event handlers & logic (Python 3 stdlib + built-in `lumen` SDK)
  assets/       # Optional images/templates included when sharing
  data/         # Private runtime state & WAL SQLite database (`app.sqlite3`)
```

* **Zero-polling discovery.** `desktop/catalog.py` watches `~/Apps/` with `Gio.FileMonitor` (`inotify`). Adding, editing or deleting a folder updates **Super** / **All Apps** immediately with zero periodic timers and zero extra background processes at rest.
* **True per-app Wayland identity.** `LumenAppHost` sets `NSProcessInfo`'s process name to `userapp-<slug>` before initializing AppKit, so every personal app gets its own Wayland `app_id`, Dock icon, running line, Live Activity ring badge, Global Menu, and **`Super+/` Actions** commands.
* **Drag-to-Trash uninstall.** Because `Catalog` synthesizes desktop entries in memory and writable app state stays in `~/Apps/<Name>/data/`, moving the folder to Trash removes the app completely.

## 2. Capabilities (built for real apps, not toys)

* **Native LumenKit UI vocabulary:** `split` (adaptive collapse with Back at `< 680` / `320` units), `tabs`, `tab_sidebar`, `stack`, `group`, `scroll`, `toolbar`, `form` (`LMForm` with inline `text`, `secret`, `choice`, `switch`, and `date` (`LMDatePicker`) fields plus side-by-side `pairs`), `table` (`NSTableView` + `LMTableColumns`), `list` (`LMRowList`, supporting both single-select and multi-select checkboxes `checked: "$keys"` in `"rows"` or wrap-flowing `"chips"` styles), `card_grid` (responsive visual card grid and single-card flip deck with cover photos, Noto Color Emoji, status badges, and spring flip reveals), `reader` (`LMReader`), `chart` (`LMChartDraw` area/line/bars), `stat` (tabular numerals), `progress`, `image` (`contain` or edge-to-edge `cover`, optional full-viewport `fill`, and high-contrast caption plates), `audio` (inline Play/Pause/Scrub voice player with `size: "normal"|"large"`), `editor` (`NSTextView`), `markdown`, styled printable `html_preview` (offline sandboxed WeasyPrint → Poppler rendering with CSS Flexbox/Grid, inline SVG, and local app images), and expressive 2D `canvas` (`rect`, `circle`, `wedge`, `pill`, `text`, `emoji`, `image`, custom hex fills, click-only or draggable mode, and display-paced `rotation` easing).
* **Per-app mood, typography & distraction-free chrome (`window`):** Personal apps may opt into per-app `appearance` (`"system"`, `"light"`, `"dark"`, or a live `$state` binding such as calm dark bedtime mode), `accent` (curated moods `cobalt`, `botanical`, `rose`, `violet`, `amber`, `ocean`, `coral`, `mint`, or `#RRGGBB`), `tinted`, `text_scale` (`1.0..2.0`, honoring `max(system_scale, app_scale)`), and `chrome` (`"standard"`, `"minimal"`, or fullscreen `"kiosk"` with an Escape/button exit pill). Every custom accent still runs through `LMPaletteForAppearance` and `LMEnsureContrast` so WCAG `≥ 4.5:1` text contrast is guaranteed in both Light and Dark appearances. System apps and desktop widgets continue to follow the system palette strictly.
* **Zero-`pip` `lumen` Python SDK (`from lumen import App`):**
  * `ctx.db` — pre-opened WAL-mode SQLite (`query`, `exec`, `script`) stored at `data/app.sqlite3`.
  * `ctx.open_file()` / `ctx.save_file()` — native `LMOpenPanel` / `LMSavePanel` Powerbox passing open file descriptors over `SCM_RIGHTS` with zero copies and atomic save commits.
  * `ctx.print()` — native owner-bound `LMPrintSheet` Powerbox for CUPS printing and vector `%PDF-1.7` Save-as-PDF (also available universally via `Ctrl+P` / `Actions → Print…`).
  * `ctx.record_audio()` / `ctx.play_audio()` / `ctx.stop_audio()` — host-owned Microphone Powerbox sheet (`LMAppRecordSheet`, `parec` 16 kHz mono WAV attributed to `userapp.<slug>` in the top-panel Privacy Pill) plus single-slot inline audio playback.
  * `ctx.schedule_reminder()` / `ctx.cancel_reminder()` / `ctx.list_reminders()` — persistent reminders delivered while the app is closed via a lazy `doors.Door` (`desktop/personal_reminders.py`, zero processes/wakeups at rest, zero background code execution, drag-to-Trash auto-pruning, explicit opt-in consent for imported `.lumenapp` bundles).
  * `ctx.confirm()` — native confirmation dialog.
  * `ctx.progress()` — drives `LMProgress` / `LMLoadingIndicator` + Live Activities and honors **Stop** cancellation.
  * `ctx.celebrate("confetti"|"stars"|"sparkles")` — bounded 1.6 s display-paced native particle overlay (`0.0` wakeups/s at rest; settles to a calm toast under **Reduce motion**).
  * `ctx.print_html(html, title)` — offline `bwrap --unshare-all` WeasyPrint PDF layout opening LumenStep's native `LMPrint` sheet (and **Actions → Print…** `Ctrl+P` whenever an app includes `html_preview`).
  * `ctx.http_text()` / `ctx.http_json()` — direct for local apps; brokered HTTPS host-allowlisted for imported apps.
  * `ctx.serve_static_preview()` — ephemeral `127.0.0.1` HTTP server for Website Builders and interactive HTML tools.
  * `ctx.ocr()` / `ctx.transcribe()` / `ctx.ask_ai()` / `ctx.send_to_notes()` / `ctx.notify()`.
* **Five built-in starters:** **MiniCRM** (SQLite CRM + pipeline chart + CSV export), **PageStudio** (2D canvas Website Builder + HTML preview + browser preview), **FillUp** (SQLite fuel & MPG chart tracker), **CleanCSV** (batch Open/Save CSV deduplicator & filter), and **FieldSlips** (offline OCR & Whisper voice memo reader with Send to Notes).

## 3. Unfreezable host, smart isolation & `.lumenapp` sharing

* **Split-process supervision.** `LumenAppHost` runs `app.py` out-of-process over an anonymous `AF_UNIX` `socketpair()`. Actions taking longer than `300 ms` (`LMTimeActivityDelay`) reveal `LMLoadingIndicator` + **Stop**; a wedged handler ignoring cancel for `500 ms` is terminated and restarted cleanly with the last committed state. Unhandled Python exceptions show an inline banner with **Details…** and **Fix in App Builder** instead of crashing.
* **Keyed hot-reload (`< 100 ms`).** Saving `app.json` or `app.py` (including AI **Update** turns) automatically reloads the running window via `inotify` or IPC with a brief non-blocking **Updated live** toast, keeping the active field's text, caret range, selection, and window placement intact.
* **Actions menu.** `Actions` exposes universal app commands (**Reload App**, **Edit in App Builder**, **Share on Wi-Fi…**, **Export App File…**, plus **Print…** when `html_preview` is present) and, when an app declares no custom `menus`, automatically surfaces up to 8 distinct labeled button actions from the view tree.
* **Auto-revealed focus & optional tab binding.** Calling `ctx.focus(id)` reveals any enclosing `tabs`, `tab_sidebar`, or compact `split` pane before scrolling and focusing the target control. `tabs` and `tab_sidebar` nodes may also bind `"selected"` or `"value"` to a `$state_key` for two-way synchronization with Python handlers.
* **Studio model selection, on-device room meter & live synthesis stage.** App Builder mirrors Assistant with a three-tier **Agent → Model (family-grouped when multiple families exist) → Thinking** selector bar that updates immediately and saves preferences off the main thread without re-probing CLIs. Cloud models stay unconstrained with zero extra chrome. When an on-device `4K`-context model (`On This Device`) is selected, the composer dock reveals a zero-shift `LMMeter` room bar estimating `COMPACT_GUIDE + current app + prompt` against usable context; if the request gets ambitious or tight, it nudges the user to keep edits focused or offers a one-click **Switch to \<Cloud Agent\>** pill. During builds, the feed replaces static waits with a live synthesis stage (5-stage stepper, wavy `LMProgress`, assembling mini-window wireframe, live anatomy & code ticker, tabular clock/token counter, and bounded completion starburst) honoring `LMReducedMotion()` and stopping all animation timers completely at rest.
* **Trust & Bubblewrap isolation.** Apps created on this device are recorded in a private HMAC-salted trust store (`~/.local/state/lumenstep/personal-apps-trust.json`, `0600`) and get normal networking while `bwrap` keeps real `$HOME`, `_PROTECTED_REL_PREFIXES` and Assistant records unmounted. External `.lumenapp` bundles default to `origin="imported"` (`bwrap --unshare-net`) until reviewed.
* **1-click sharing (`.lumenapp`).** **Export App File…** exports `app.json`, `app.py`, and `assets/` as `application/x-lumenstep-app` while strictly stripping `data/`, SQLite databases, and local trust metadata. Double-clicking a `.lumenapp` opens a capability review card in **App Builder** before unpacking into `~/Apps/` with an empty `data/` folder.

## 4. Local-LAN Companion Web View (`Share on Wi-Fi…`)

Any running Personal App can be shared live with phones and tablets on the **same Wi-Fi network** without accounts, cloud servers, or app installs.

* **Explicit per-session opt-in.** Sharing is always off on launch, never persisted across restarts, and cannot be started programmatically by `app.py`. Only the user choosing **Actions → Share on Wi-Fi…** in `LumenAppHost` starts the host-brokered companion server (`desktop/lumen_app_lan.py`).
* **Host-brokered outside `bwrap`.** `LumenAppHost` supervises the companion HTTP + SSE server over an anonymous `AF_UNIX` `socketpair()`, serializing desktop and phone events through the single worker while keeping `bwrap` isolation (and `--unshare-net` on imported apps) unchanged.
* **Auto-generated responsive mobile UI.** The companion server renders every `app.json` view node into a zero-CDN, token-styled mobile web view (Light/Dark via `prefers-color-scheme`, WCAG ≥ 4.5:1 contrast, `44 px` touch targets, tabular stats, inline SVG charts, local per-phone `split`/`tabs` navigation, and live SSE updates including hot-reloads). Nodes marked `"host_only": true` are stripped before leaving the host. Phone actions include `args["_client"] = {"id", "name", "via": "lan"}`.
* **Privacy & safety boundaries.**
  * Binds only to the active private LAN IPv4 address on an ephemeral port and rejects non-private peers.
  * Generates a fresh 128-bit QR join token (upgraded immediately to an `HttpOnly; SameSite=Strict` cookie + `X-Lumen-CSRF` + `Origin`/`Host` verification) and a rate-limited 6-digit manual code.
  * While active, `LumenAppHost` displays both a persistent **Shared on Wi-Fi** bar and a desktop **`LMActivity`** with one-click **Show QR…** and **Stop**. Closing the app window immediately shuts down the server and ends all phone sessions.
  * LAN-originated actions can never open host file panels (`open_file`, `save_file`, `open_folder`) or desktop bridges (`open_url`, `open_attachment`, `send_to_notes`, `copy_text`). `ctx.confirm()` is presented cleanly inside the originating phone's browser.
  * Imported `.lumenapp` bundles always start in **View only** mode and require an explicit `LMReview` confirmation before enabling **Interactive** Wi-Fi control.

## 5. Verification

Run `./lumen personal-apps-test` to check:
* 4-cell Light/Dark/`320px`/`200%` validation across all five starters (`< 100 ms` each).
* Compact authoring guide + largest starter fitting inside the 4,096-token on-device model budget.
* Automatic 1-turn validation repair during AI authoring.
* `.lumenapp` export stripping personal databases and enforcing imported-app isolation.
* Bubblewrap isolation (`0` credential bytes readable, `--unshare-net` on imported apps), `SCM_RIGHTS` FD Powerbox, wedged-worker recovery, and live Wayland `userapp-*` identity + hot-reload captures.
* Local-LAN Companion Web View: pure-Python QR matrix generation, private-IP / CSRF / Origin / PIN-lockout enforcement, `host_only` stripping, View-only `403`, imported-app View-only default, host-only RPC blocking from LAN, mobile `ctx.confirm()`, live SSE state + hot-reload push, auto-shutdown on stop/close, and Light/Dark QR sheet captures.
