# LumenStep Desktop

LumenStep Desktop is an experimental Wayland desktop for Linux. Run the shell inside your existing session or try the GNUstep applications individually. The panel, wallpaper and dock use native Wayland surfaces. The desktop runs GNUstep, Qt and GTK apps directly on Wayland, with optional on-demand XWayland compatibility in installed personal sessions.

[![Watch LumenStep in action, with Files open on the Wayland desktop](docs/video/poster.webp)](https://lumenstep.org/video/)

[lumenstep.org](https://lumenstep.org/) · **[Watch the desktop tour](https://lumenstep.org/video/)** · Light and dark modes · Apps and developer tools

[Reinstall, resume development and publish releases](docs/recovery.md) · [Contributing](CONTRIBUTING.md) · [Developer guide](AGENTS.md) · [Report a vulnerability](SECURITY.md)

[Human Interface Guidelines v1.11](docs/hig/README.md) · [Design tokens](docs/hig/tokens.json) · [Build an app with LumenKit](kit/README.md) · Design targets for native apps and the shell.

## Try it in a window

On Linux, start from a Wayland session with Git, Python 3, rootless Podman and slirp4netns installed. The first build downloads Debian 13 packages and sources.

```sh
git clone https://github.com/NickHirras/lumenstep-desktop.git
cd lumenstep-desktop
./lumen personal
```

The personal window has network access. Use your host desktop to manage Wi-Fi, sound and screen locking. **Your work lives in `~/LumenStep/`.** Edit the welcome page in Editor, press **Ctrl+S**, then open Files from the dock. To bring your own files into the session, copy them into `~/LumenStep/Documents/` from Linux. Double-click a plain text or Markdown file to open it in Editor. Files can preview RTF documents. Use an installed rich-text application to edit them. To preview a file, select it and press **Space**. Use **System Settings → Desktop & Dock → Browse** to choose a wallpaper. Save changes before ending the session.

Run `./lumen desktop` for a disposable Wayland demo with local sample data. The [recorded tour](docs/video/README.md) also uses simulated online accounts to demonstrate Mail, Contacts and Calendar. A line below a Dock icon marks an open window. The active app has a longer line. Press **Super** to launch by name—or type math, number-base and unit conversions (`Enter` copies), `define <word>` for an offline dictionary gloss, a search term for on-device **Recall** matches in personal sessions, or **Shift+Enter** to stage a draft in **Assistant**—**Super+F9** to focus the Dock, **Super+F10** for the system menu and **Super+N** for [notifications](docs/notifications.md). Use the window controls to minimize, maximize or close a window.

To try the new [Lumen console](#lumen-console) in the demo, open **Terminal** and run `lumen`.

## Start from a USB drive

`./lumen iso` builds a live ISO for amd64 PCs with UEFI. It starts LumenStep from a USB drive without changing the computer, with Secure Boot left on. **Install LumenStep** in the dock then puts it on a whole drive, or beside the Windows or Linux already there when that is safe: one question per page, nothing written before a confirmation that names the drive, and a system that keeps saved copies of itself before every update. **Restore LumenStep** goes back to one, from the desktop or from the startup menu when the desktop won't start. At the first sign-in on the installed system, **Welcome** offers a picture, online accounts and the assistant, each of which can be skipped and done later in System Settings, asks before sending a report of what the computer is made of, and shows where things are on the desktop. [The installer notes](docs/installer.md) cover the build, the drive layout and the tests, and [the Welcome notes](docs/welcome.md) the first sign-in. Encryption is not built yet. The [amd64 ISO](https://lumenstep.org/iso/) is available to try in Virtual Machines.

## Install the Debian packages

On Debian 13 (amd64 or arm64) with curl, [review the installer](https://lumenstep.org/install.sh) and run

```bash
curl -fsSL https://lumenstep.org/install.sh | bash
```

The script verifies and installs the LumenStep archive key and APT source, refreshes APT and asks you to confirm the desktop installation. Updates arrive through APT. If curl is missing, run `sudo apt install curl ca-certificates` first.

For a minimal Debian installation, leave desktop environments unchecked in the Debian installer. With default recommendations and no existing display manager, the 0.7 packages install Lumen Greeter on Wayland using greetd. Upgrades from 0.5 can keep using SDDM. Reboot after a fresh install, then select **LumenStep**. If you already have a Wayland-capable login manager, log out and select the session there.

The full desktop includes the [LumenStep boot theme](login/README.md#startup-and-shutdown) even with `--no-install-recommends`. It applies the greeter’s Dusk artwork to GRUB and Plymouth system-wide. The minimal session leaves boot settings unchanged.

[Download the latest release](https://github.com/NickHirras/lumenstep-desktop/releases/latest) or build locally. See [release notes](docs/release-0.7.md) for the Debian 13 install commands.

Install on **Debian 13 (Trixie), on amd64 or arm64,** with systemd-logind. Debian Sid is no longer supported. 0.9.0-2 was the last release with Sid packages. Back up your home first. **LumenStep runs directly as your Linux account.** Files, Terminal and other apps have normal access to your actual data and system services. [Read the 0.3 migration notes](login/README.md#upgrading-from-03) before upgrading. [GitHub Releases](https://github.com/NickHirras/lumenstep-desktop/releases) provides checksummed bundles.

1. Build with `./lumen packages`. The packages for Debian 13 are written to `build/packages/`.
2. Copy that directory’s `.deb` files into an empty directory on the target machine. You can also extract the matching `build/lumenstep-trixie-<version>-<arch>.tar.gz` bundle and run `sha256sum -c SHA256SUMS` inside its directory. Open a Bash terminal there and install the full desktop with APT so it can resolve Debian dependencies.

   ```bash
   sudo apt update
   # On a minimal Debian system, include ./lumenstep-greeter_*.deb
   # in the same command below if you need a graphical login.
   sudo apt install ./lumenstep-{desktop,boot,session,accounts,compositor,shell,runtime,theme,calendar,contacts,controls,files,mail,store,editor,preview,reader,recorder,music,tv,camera,fonts,activity,calculator,dictionary,chess,terminal,welcome,inference}_*.deb
   ```

3. Log out. Pick **LumenStep** in the login screen’s session selector and sign in. **LumenStep (Preview)** runs with temporary sample data. The installer leaves your existing default desktop unchanged.
4. To return to your previous desktop, save your work, select **✦ → Log Out** and choose your original session at the login screen.

[![Files browsing the Debian filesystem in a clean LumenStep login](docs/screenshots/files-debian.png)](docs/screenshots/files-debian.png)

Files starts in your home on a fresh installation. Choose [**Go → Recents**](files/README.md#recents) to find a document by name or folder, then press **Alt+Up** to reveal it. Manage file history in **System Settings → Privacy**. Choose **File System** to browse from `/`, select a file and press **Space** to preview it, or open any `.zip`, `.tar.gz`, `.tar.xz`, `.tar.zst` or `.7z` archive directly in place like a folder (with one-click **Compress** on **Ctrl+M** and smart **Extract All**). A USB stick or other drive you plug in appears under **Locations** by name. Press its eject button, or **Ctrl+E** from a folder on the drive, and wait for the confirmation before unplugging. See [Files](files/README.md) and [External drives](files/README.md#external-drives).

In an installed session, double-click an MP4 in Files to play it in [Watch](tv/README.md). Double-click an MP3 for the compact [Listen](music/README.md) player, or select several songs and press **Return** to play them in order. Choose **Add to Library** to keep a track. **Space** still previews the selection in Files. Change the players in **System Settings → Default Apps**.

APT normally recommends services for networking, sound, printing, discovery, storage and power management, plus fonts, wallpapers and media codecs. Review APT’s proposed changes. Add `--no-install-recommends` for a lean install. Some host services still need desktop integration.

The [package guide](login/README.md) covers minimal installs, profile migration, removal and APT signing. Run `./lumen session-test` for automated installation and login tests in a disposable QEMU guest.

## System Settings and panel

Press **Super**, search for **System Settings** or **Preferences**, and press **Enter**. You can also use the dock or **✦ → System Settings**. The [GNUstep settings app](desktop/LumenSettings.m) uses Objective-C and LumenKit. The shell handles system services and the panel’s quick controls. Press **Ctrl+F** to find an individual control. Use **↑** and **↓** to choose a result and **Return** to focus it. **Esc** clears the search. **F6** switches panes and **Alt+Left** goes back. In a narrow window the list and detail share the same space. **Ctrl+Z** and **Ctrl+Shift+Z** undo and redo reversible changes while Settings stays open. In a text field they edit the text.

* **[On-Device Assistance](docs/local-models.md#on-device-assistance)** in **System Settings → Actions & AI** lets you choose Recall sources, search by topic with **Super**, and see filing suggestions. Background updates and notification summaries have separate switches. With a downloaded model, select a paragraph or meeting transcript and press **Super+/** to review a rewrite or summary offline.
* **[On-device models](docs/local-models.md)** (`lumenstep-inference`) are optional and work beside your subscription agents. In **System Settings → Actions & AI → On-Device Models**, compare memory estimates before downloading a pinned, size- and SHA-256-verified GGUF model (**Qwen 3 · 0.6B / 1.7B / 4B**, **Gemma 3 · 1B / 4B** or **SmolVLM · 500M** with its image projector), then choose **On This Device** in Assistant to work offline or set it as the default for writing tools. An air-gapped `bwrap --unshare-all` worker loads weights on demand, prefers the discrete Vulkan GPU (**Optimize** compares your processors locally, **Local Model Performance** adapts placement to power and graphics use by default, and compatible amd64 PCs can test optional experimental [Intel NPU](docs/local-models.md#intel-npu-experimental) and [AMD Ryzen AI](docs/local-models.md#amd-ryzen-ai-experimental) add-ons), falls back to the CPU, and unloads when idle, on battery or under memory pressure—or right away with **Unload Now** in Settings or **Activity Monitor → Resources → Unload Model** (which also shows live model usage). Qualifying Linux arm64 systems can test [Hexagon and Adreno](docs/local-models.md#snapdragon-on-linux-arm64-experimental) with an experimental, locally built add-on. The Assistant driver outside that sandbox gives Qwen and Gemma **Safe Mode Desktop MCP tools** with the same `+ Folder` scopes, inline approvals, `+N / −M` turn checkpoints and outcome chips as a subscription agent; **Full Access** stays off. SmolVLM sees one reviewed image or screenshot per turn (**Vision**), with desktop tools off. Qwen and Gemma use offline OCR and ZBar (**Recognized text**). Attach a short WAV to review a local Whisper transcript before sending. Long PDFs and **Recorder** / **Listen** transcripts fit a 4,096-token context through BM25 passage selection that keeps `[Page N]` and `[MM:SS]` citations, or section-by-section summaries with live progress and **Stop**. Press **`Ctrl+Shift+S`** on a message in **Mail** or an article in **Reader** for a private inline **`Summary · On this device`** card that never uses a cloud agent or a loopback service. **Other Model Services** (Ollama, Gemma 3 and Qwen 3 snaps) are separate, get no tools or folders, and may send data online.
* **Assistant (`Super+A`), Subscription Agents, On-Device Models & Desktop MCP (`lumen-mcp`)** (`System Settings → Actions & AI`, Desktop MCP default **Off**) lets you connect your existing AI subscriptions (**Claude Code**, **OpenAI Codex**, **Google Antigravity**, **Grok**, **GitHub Copilot**, or any **Custom ACP Agent**) through official CLI browser sign-in in **Terminal**—without storing API keys or bundling proprietary agent binaries—or choose **On This Device** to run a downloaded model privately, with Safe Mode desktop tools, in the same conversations. Open **Assistant** (`Super+A`, pinned in the Dock, **✦ → Assistant…**, or via **Ask Assistant…** in **Super** (`Shift+Enter`), **Super+/**, **Super+V**, **Preview**, **Listen**, **Terminal**, **Camera**, and **Print Screen → Inspect**) for multi-thread conversations (`LMTabSidebar`), context-aware zero-token prompt starters, `@` context mentions across privacy-aware **Recent Files**, open windows, **Recorder** transcripts and **Calendar** events, push-to-talk on-device Vulkan Whisper voice prompting (`Ctrl+Shift+D`, lighting the green **Hardware Privacy Pill** with zero cloud audio upload), multimodal drag-and-drop / `Ctrl+O` file & PDF staging plus `Ctrl+V` clipboard screenshot paste (`0600` private copies with zero network transfer before **Send**), `/playbook` slash routines (five built-ins plus user `~/.config/lumenstep/playbooks/*.md` templates), Safe Mode **Branch Conversation** (`Ctrl+Shift+B`) and **Export Markdown…** (`Ctrl+Shift+E`), `Open Beside` tiling, per-thread **`+ Folder`** workspace grants (`Ctrl+Shift+O`, defaulting to isolated `~/LumenStep/Assistant/<thread>` scratch folders with `~/.ssh` / `~/.gnupg` / keyring shielding in Safe Mode), **`0600` pre-turn file checkpoints** surfacing an expandable **`+N / −M · K files changed`** inline unified-diff card with per-file diff inspection, **Open in Editor** (at the first changed line), **Copy Patch** and owner-reviewed **Revert Turn Changes…** (revalidating post-turn external edits and working both inside and outside Git), inline **`ask_question`** clarifying choice cards, 1-click tool-outcome action chips, background execution in **Live Activities**, an **External MCP Servers** hub (register custom `stdio` MCP servers once or **Import Clipboard JSON** to inject them automatically across Claude Code, OpenAI Codex, Antigravity/ACP and `lumen`), and **Desktop MCP (`lumen-mcp`)** orchestration across **On-Device Cross-App Recall (`desktop_search`)**, **Windows**, **Workspaces**, **Screen Inspect OCR** (lighting the green **Hardware Privacy Pill**), **Files** (in-memory `.zip`/`.tar.*`/`.7z` archive inspection & undoable batch rename), **Editor** (1-step `Ctrl+Z` Undo & exact line jumps), **Preview** (PDF page reading with opt-in `ocr_fallback`, offline Tesseract scanned-PDF `preview_ocr_pdf_pages` & `Ctrl+Shift+T` **Recognize Page Text** refusing locked PDFs, search and `Open Beside` page-jump citations), **Reader** (sanitized offline RSS/Atom feed & article reading), **Recorder** (voice memos & dual-channel `[You]` / `[System]` meeting transcripts), **Clip** (offline Whisper recording transcription, `.vtt`/`.srt` subtitle export & phrase-trimmed drafts), **Terminal** (credential-redacted scrollback reading, echo-off password-prompt blocking, and draft-only `terminal_stage_command` typing at an idle prompt without pressing `Return`), **Camera** (offline photo library headers without GPS, offline Tesseract OCR & ZBar QR/barcode extraction, and saved-photo Loupe focus without webcam access), **Dictionary** & **Fonts** (offline WordNet/GCIDE lookups, fontconfig family/specimen inspection, and `-Define` / `-SelectFamily` jumps), **ProjectCenter & Interface Builder** (native LumenKit app scaffolding, declarative JSON-to-`.gorm` visual interface synthesis via `lumen-gorm-compose`, `.gorm` outlet/action mismatch checks, live `org.lumenstep.gorm` inspection and reload, structured compiler diagnostics, isolated 3-cell Light/Dark/`320px` offscreen visual verification contact sheets, `Open in ProjectCenter`, `Open in Interface Builder` and 1-click `.app` launch), **Activity Monitor** (credential-redacted CPU/memory/GPU/thermal snapshots), **Store** (offline APT search/inspection & safe package preview without `pkexec`), **Calendar**, **Contacts** and **Mail** (including exact `-SelectEvent` / `-SelectContact` / `-SelectMessage` record deep-links), **Listen** (MPRIS2, offline library status/playback with server-token redaction, `Ctrl+T` offline Whisper episode/chapter transcripts with click-to-scrub, `listen_transcribe_media`, `listen_seek_seconds` and `Open at MM:SS in Listen` chips), **Focus Sessions**, **Watch** (direct IPTV channel/EPG search, tuning, tracks, PiP and DVR recording), **Desktop Widgets**, and **Settings**. Governed by three consequence tiers (**1 · Read & Inspect**, **2 · Pre-filled Drafts & Window Control**, **3 · Save Records, Settings & Trash** with inline approval), an opt-in **Allow External Terminal & IDE Agents** toggle (**Copy MCP Config JSON**), and an owner-reviewed **Full Access (Unsupervised Mode)** switch with 1-click lock back to Safe Mode. Run `bash desktop/mcp-test` and `bash desktop/assistant-test` to verify security tiers, drivers, live app bridges and native UI headlessly.
* **Desktop Widgets, Home Screen Launchers & Create My Widget (`Super+W`)** render native [LumenKit](docs/hig/widgets.md) widget cards recessed inside milled wallpaper apertures (`Z - 1`) alongside `72 × 72` desktop app launchers and app groups (drag apps from **All Apps** or the **Dock**, drop one onto another to create an unnamed `2 × 2` cluster group whose optional name appears only when set, expand to rename/reorder/extract, drag to the permanent Dock **Trash** to remove or move files to Trash, and move items across displays or virtual desktops via the top-center **Workspace Drop Strip**) with non-overlapping smart reflow powered by analytical springs, 24 built-in templates (including scalloped/chronograph/stacked clocks, multi-city clocks, month calendar, quick note, photo frame, focus timer, battery & devices and day/year progress) and universal **All Apps** search (Settings, local filenames, multi-kind Recall, opt-in live HTTPS web suggestions and **Search in…** app handoffs). Browse curated templates across eight categories (including **Weather** from keyless Open-Meteo for a place you name or for **My place**, a town set once in **System Settings → Desktop & Dock** that only the widgets you allow can use, live **System Telemetry** gauges from the zero-process `system.telemetry` source, interactive **Now Playing** MPRIS2 transport and **Paired Phone** Continuity battery, 1-click Hotspot toggle and file/photo drops), drag folders, notes, `.ics` calendars, `.vcf` contacts or `.lumenwidget` bundles straight from **Files** onto the transient **Drop to Keep on Desktop** zone on any display (or choose **Keep on Desktop** in **Files**, **Calendar**, **Contacts**, **Editor**, **Reader**, **Recorder** and **Mail**) to bind live projections that keep updating after apps close and accept bi-directional drops (**Keep Both** folder filing or unsent **Mail** compose drafts), drag cards with a `24`-unit snap-grid ghost overlay, keep a separate widget bay per monitor that parks when undocked and restores on reconnect, chart readings with `gauge` (`ring`/`arc`) and `sparkline` (`area`/`line`/`bars`) primitives, manage everything from the Lumen console with [`/widgets`](docs/console.md#manage-desktop-widgets) (`lumen widgets`), export and import grant-stripped `.lumenwidget` bundles (or author them in **ProjectCenter → New project… → Desktop widget** with `Ctrl+B` 12-cell line diagnostics and `Ctrl+R` live preview), save one-click **Work Bookmarks** and auto-retiring `until` widgets, or prompt **Create My Widget** (`Super+Shift+W`) / **Assistant (`Super+A`)** (with inline widget preview cards and 1-click outcome chips) to get a ready-made widget at once or have your connected agent write one in the background (checked, run once against its real source and never filled with invented data), then conversationally refine custom declarative or air-gapped Bubblewrap (`bwrap --unshare-all`) Python 3 stdlib widgets backed by broker-mediated `ETag` HTTPS prefetch, `< 100 ms` 12-cell layout/contrast verification, `< 100 ms` `inotify` hot-reload, Private Data XOR Network taint isolation, account keys held in the login keyring and sent to one named host, flip-over provenance and `LMForm` settings, `0.0` wakeups/sec when occluded or locked, and **`Super+W` Quick Peek** keyboard/AT-SPI access. Run `./lumen widgets-test` to verify all invariants headlessly.
* **Notifications** lists apps as they send alerts. Choose **Panel and history**, **History only** or **Off**. Click the bell or press **Super+N** to browse app stacks, snooze an alert or clear Quiet; when a **Focus Session** or **Do Not Disturb** ends with two or more unseen arrivals, a local, zero-token **While You Were Focused** (or **While Quiet**) summary card groups missed updates with an opt-in unsent **Summarize in Assistant…** draft handoff. Optional quiet topics use app-provided labels. See [Notifications](docs/notifications.md) for retention and sound availability.
* **Live Activities** connects `LMActivity` jobs (`$XDG_RUNTIME_DIR/lumen-activities.sock`, authenticated with `SO_PEERCRED`) and active MPRIS2 playback across three synchronized surfaces: a calm tonal **Live Update Pill** in the top panel (clicking opens **Super+N** directly focused on **Activities**), the collapsible **Activities** section between **Needs attention** and **New** with inline playback/cancel controls, and Dock 16-unit activity & progress ring badges that keep windowless apps with live work accessible after the divider. Activity alone never lights the bell dot or plays chimes. Run `bash desktop/activities-test` to exercise the shell headlessly.
* **Dock Folder Stacks, Quick Actions & Recent Files** let you pin local folders to the Dock (from **Files** via **Pin to Dock** or by dragging a folder onto the trailing stack zone before **System Settings**), open a `320`-unit **Folder Stack Popover** with **Recent / Name** sort, **`Space`** Quick Look preview, drag-out and **Open in Files**, and drop files in with safe **`Keep Both`** collision numbering. Right-clicking any Dock app shows parsed Freedesktop `[Desktop Action ...]` quick actions and up to **5 verified Recent Files** from shared LumenStep history and eligible `recently-used.xbel` bookmarks. **Clear Recent** clears the selected app’s history in LumenStep. Run `bash desktop/dock-stacks-test` to exercise the shell headlessly.
* **Theme & Colors** includes **Reduce motion** for native transitions and touchpad momentum. Windows, workspaces and the shell follow it too, and it stays on after you sign out.

* **Date & Clock Popover & Focus Sessions** sit at the trailing end of the top panel. Click the clock for the full local date and timezone, a browsable 6×7 month grid with event dots, up to four read-only upcoming events from your calendars, **Focus 25m / 45m** quick-start pills (publishing a live countdown to the top-panel **Live Update Pill** and **Super+N → Activities** with **`+15m`** and **End**, reversible Quiet Mode, optional `lumen` Scene restoration and MPRIS2 playback), and **Open Calendar**. Right-click the clock to focus or launch **Calendar** directly.
* **Power** opens from the top-panel power/battery indicator on both laptops and desktops (adapting cleanly on AC-only desktops without battery gauges, lid settings or inapplicable backlight sliders). A bolt on the battery means it is charging or full, a plug means it is plugged in but not charging (as at the 80% limit), and a green or amber dot means **Keep Awake** or **Keep Unlocked** is on. Check charge, live Watt draw, estimated time remaining or until full, battery health and cycles, switch **Power mode** (**Saver**, **Balanced** or **Performance** when `power-profiles-daemon` or `tuned-ppd` is active, or view `Managed by TLP`), toggle **Stay awake** (**Normal**, **Keep Awake** to prevent idle sleep during builds/SSH/CLI work, or **Keep Unlocked** to pause idle locking and sleep for `lumen-mcp` GUI agents and presentations, with `30m`, `1h`, `2h`, `While Agents Run` and `Until turned off` durations), adjust display and keyboard backlight brightness, enable the polkit-backed **Limit charge to 80%** battery lifespan cap on supported laptops, or configure separate **On Battery** and **Plugged In** rules for display blanking (`wlopm`), screen lock, automatic sleep and laptop lid close (including automatic clamshell docked mode with external displays). Active **Assistant** turns, **Desktop MCP** sessions, **Live Activities**, local CLI coding agents and AC-powered **SSH** sessions automatically assert **Keep Awake** by default. With **Battery Saver** (manual toggle or automatic at `15%` / `20%` / `30%`, default `20%`), discharging dims the display proportionally (15% floor), turns off keyboard backlight, switches to **Power Saver**, tightens idle timers, posts a **Needs attention** battery warning and plays a descending low-battery tone; reaching **10%** turns the panel battery icon red, clears unattended `Keep Unlocked` and plays a critical warning tone; reaching **5%** locks and suspends cleanly before power loss. Manual brightness or profile adjustments during a discharge cycle are respected, and reconnecting AC power restores your prior settings and clears the alert automatically.
* **Network** shows the active connection, IPv4 address, gateway and NetworkManager’s internet connectivity status. Click the network symbol for the native **Network Popover**—displaying the active Ethernet or Wi-Fi summary, connectivity state, tabular IPv4 address, **Wi-Fi** power switch, nearby and saved Wi-Fi networks with signal bars, lock badges and inline WPA password entry, **VPN** / WireGuard profile switches, and **Network Settings…**. Right-click to go straight to Settings. Use **Scan for Wi-Fi** to choose a wireless network or **Manage connections** to edit profiles.
* **Bluetooth** manages Bluetooth adapters and peripherals through BlueZ (`org.bluez`). When an adapter is present, the panel Bluetooth indicator sits beside Network (right-click to jump straight to **System Settings → Bluetooth**). Click it for the native **Bluetooth Popover** with a master power switch, **Connected** and **Paired** devices (vector device-category glyphs and tabular battery percentages from `org.bluez.Battery1`), 1-click **Connect** / **Disconnect**, and **Bluetooth Settings…**. Open **System Settings → Bluetooth** for adapter discoverability, **My Devices** (`Forget…` confirmation sheet), **Nearby Devices** scanning and pairing, and owner-bound **Confirm Pairing Code** sheets for `Agent1` passkey/PIN requests. Run `bash desktop/connectivity-ui-test` to exercise Bluetooth and Network controls headlessly.
* **Continuity** (`System Settings → Continuity`, default off) provides authenticated, encrypted cross-device continuity with optional `org.kde.kdeconnect` D-Bus integration: visibility scopes (**Hidden**, **Paired Devices**, and **Everyone for 10 Minutes** with a live countdown that auto-reverts at expiry or on lock), mutual 6-digit pairing confirmation and instant per-device **Unpair**, local peer drops (**Send to Device…** in **Files** with explicit **Accept / Decline**, safe **`Keep Both`** saves to `~/Downloads`, traversal rejection, live **Activities** progress, and zero-latency **Recent Drop** intake actions to stage dropped photos/PDFs/notes unsent in **Assistant**, run offline **Extract Text (OCR)**, or transcribe voice memos on-device into **Editor**), **`Continue from <Device>`** Dock handoffs (including transient unpinned apps with a 5-minute TTL), paired phone storage under **Files → Locations**, and a **Phone Hotspot** row (`Pixel 9 · 84% · 5G` + **Connect Hotspot** / **Disconnect**) in the native **Network Popover**. Run `bash desktop/continuity-test` to verify protocol security, Settings, Files hooks, and the shell headlessly.
* **Casting** adds built-in wireless streaming to **Google Cast** (Sony Google TV, Android TV, Chromecast, Nest Audio), **AirPlay 2** (Apple TV, AirPlay 2 TVs, RAOP speakers) and **Miracast** (`[MS-MICE]` over LAN and Wi-Fi Direct P2P via NetworkManager `WifiP2P`). Open the top-panel **Cast** popover to stream **Screen**, **Window** or **Audio**. A screen mirrored to Google Cast uses Cast Streaming, as Chrome and Android do, so the TV stays under half a second behind, and the picture goes from the compositor to the hardware `h264_vaapi` encoder without leaving the GPU. AirPlay mirrors the screen the way an iPhone does, a fraction of a second behind, to televisions with AirPlay built in (checked on a Sony BRAVIA) after their code is typed once, and to receivers of the original kind (UxPlay, RPiPlay), with what plays on the computer in step with the picture. A television takes that sound as AAC-ELD, which needs `libfdk-aac2t64` from Debian's non-free section: the shell recommends it, the ISO installs it, and without it the sound stays on the computer. An Apple TV, or a television that keeps time in a way not spoken here, is played the screen as live video, a few seconds behind. Then configure defaults, scan or add receivers by address and complete AirPlay 4-digit PIN pairing in **System Settings → Casting**, or choose **Cast to Device** in **Watch**, **Listen** and **Files** to send local media or streams over a per-session IP-allowlisted capability-token HTTP server. Screen and window casts light the green **Hardware Privacy Pill** with 1-click **Stop Sharing** and stop automatically on screen lock. Run `./lumen casting-test` to verify crypto, loopback protocols, Settings and the headless Wayland shell, and `bash desktop/airplay-test` to mirror to the real UxPlay and to the doubletake project's stand-in for a television in a container.
* **Printers** (`System Settings → Printers`) manages printers through the local CUPS print service, so everyday printing needs no separate setup tool. Driverless network and USB printers already appear in every print dialog—and pressing **Ctrl+P** (**File → Print…**) in **Preview**, **Editor**, **Mail**, **Reader**, **Calendar**, **Contacts**, **Files**, **Fonts** and **Dictionary** opens LumenKit's two-column owner-bound Print sheet (`LMPrintSheet`) with a live physical-paper preview, first-class **Save as PDF** export, page range validation, and app-specific print options. The recommended packages add a **PDF** printer, which saves documents to `~/PDF`, and Debian's drivers for older printers. Open **System Settings → Printers** to choose the **Default printer**, read each printer's status and supply levels in plain words, **Print Test Page**, **Pause** or **Resume** a printer, **Remove…** one behind a confirmation sheet, watch the **Print Queue** and **Cancel** a job, **Add** a nearby printer, or add one by host name, IP address or `ipp://` address. Changes use your account's print administration rights (the `lpadmin` group) or a system authentication prompt through `cups-pk-helper`. Settings never asks for a password itself. Printers that need a vendor driver, classes and sharing stay in **Advanced…**, which opens `system-config-printer` when installed or the CUPS web interface. Away from the page, each document you print has a row in **Activities** with its state and a **Cancel** button, the panel's Live Update pill names it, and a printer that is out of paper, offline or paused while your document waits gets one **Needs attention** entry that opens the page. A finished document leaves a silent **Printed** line in notification history and a failed one an ordinary notification. The shell learns of changes from the print service's own announcements over the system bus (a CUPS D-Bus subscription), so nothing polls while the queue is idle, and other people's documents never appear. Run `bash desktop/printers-test` for the service against a disposable CUPS with a simulated printer and `bash desktop/printers-ui-test` for the page and the desktop feedback.
* **Sound & Media** lets you select the default output, input (microphone) and webcam devices, adjust output volume (`0–100%`) and microphone input gain (`0–150%`, with a `100%` unity mark and gentle pointer snap) and mute or unmute each independently. Existing apps can keep their own device selection. Click the speaker for [Media Controls](docs/hig/media-controls.md). Selecting a different unmuted output or adjusting output volume plays a short confirmation chime on that output. Select **Test speakers** to run a musical voiceover tour across each active channel (**Left → Right → All speakers** on stereo, or **Front left → Front center → Front right → … → Subwoofer → All speakers** on surround), select **Test microphone** to inspect signal peaks for up to nine seconds without saving, playing sound or altering gain, or select **Auto-level** and speak normally to calibrate microphone input gain automatically above room noise (**Esc** or silent timeout reverts). Scroll the speaker to adjust output volume in five-point steps. Webcam enumeration passively excludes infrared biometric interfaces (including composite UVC sensors), persists the selected webcam in `~/.config/lumenstep-media.json` (forwarding to WirePlumber when available), and shares it with Camera and Screencast picture-in-picture.
* **On-Device Voice Dictation** (`System Settings → Input Devices → Dictation`, default **Off**) provides opt-in real-time streaming dictation (`Alt+D` / `Super+D` or `$XDG_RUNTIME_DIR/lumen-dictation.sock`) strictly on-device with zero cloud requests: `lumenstep-shell` ships privately built Vulkan-accelerated `lumen-whisper-stream` and `whisper-cli` binaries (`whisper.cpp` 1.9.6) keeping the selected quantized GGML model (**Small English**, **Large v3 Turbo**, or **Medium English** under `~/.local/share/lumenstep/whisper/`) warm in discrete Vulkan GPU memory while active, with a CPU `faster-whisper` fallback (`int8`, `8` CPU threads, `vad_filter=True`, `nice -n 15`). While listening, it records into a private `0600` buffer in `$XDG_RUNTIME_DIR` (lighting the top-panel green **Hardware Privacy Pill**), renders a non-focus-stealing floating 7-bar waveform pill above the Dock, and streams words live into the focused text field as you talk—retroactively diff-patching inline and cross-pause self-corrections (`"dog food… I mean cat food"`, `"scratch that"`, `"delete last word"`, `"delete last line"`), formatting document and list commands (**`"enter"` / `"press enter"` / `"new line"` / `"next line"` / `"new paragraph"` / `"bullet point"` / `"action item"` / `"checkbox"` / `"number 1…"` / `"heading colon …"`**, sending native `Return` in document editors and `Shift+Return` in chat inputs), and deleting the audio buffer immediately on commit, cancel (rolling back uncommitted words), focus loss, error or screen lock. Run `bash desktop/dictation-test` to verify live streaming, document commands, self-corrections, backend policy, Settings and the shell headlessly.
* **On-Device Live Captions (`Super+Shift+C`)** (panel speaker **Media Controls → Live Captions**, default **Off**) streams system audio from the active output monitor (rebinding automatically across output changes) or microphone input through the same on-device Vulkan `whisper.cpp` / `int8` CPU Whisper backend into a translucent 2-line **Floating Caption Strip** above the Dock—keeping ephemeral `0600` audio chunks strictly in `$XDG_RUNTIME_DIR/lumen-captions/` with immediate unlink, lighting the green **Hardware Privacy Pill** whenever microphone captioning is active, stopping and wiping buffers on screen lock, and offering 1-click **Copy Transcript** and **Open in Editor** scratch drafts. Run `bash desktop/captions-test` to verify the shell headlessly.
* **Hardware Privacy Indicator** shows a green **Privacy Pill** in the panel whenever an app captures **Microphone**, **Camera** or **Screen** (unifying cleanly with active `LumenCapture` recording controls), with a 5-second tonal **Recently used** linger after streams close. Click or activate it to open the Privacy Popover listing **Active now** and **Recently used** apps with one-click **Mute Microphone** / **Unmute Microphone**, **Stop Sharing** (for controllable sessions) and **Sound & Media Settings…**. Active screen sharing automatically enables sharing privacy / Do Not Disturb in Notifications, suppressing cues, chimes and unredacted previews until sharing stops. Run `bash desktop/privacy-pill-test` to verify the shell headlessly.
* **Lock Screen** lets you choose an idle delay from 1 to 30 minutes or **Never**. Never leaves the desktop unlocked while idle. It still locks before sleep. Press **Super+L** or choose **✦ → Lock Screen**. Type your Linux account password and press Enter to return. The dots stay at a fixed count as you type. Press Esc to clear the field.
* **About** shows an overview of your computer’s hardware, firmware, storage and operating system—including processor, GPUs and VRAM, SMBIOS memory details, visual root-volume storage bar and drives, displays, battery health, model number, SKU, motherboard, BIOS/UEFI version, Secure Boot, firmware and built-in display panel dates, TPM and uptime—with **Copy System Info** for plain-text summaries, administrator-authenticated hardware serial lookup in installed sessions, and custom vector emblems and color accents for recognized brands (Lenovo ThinkPad, Lenovo, Dell, HP, Framework, Apple and more). Where [Welcome](docs/welcome.md#in-system-settings) is installed, **Hardware report** at the end of the page offers **Review…**: the whole report to read, with no names or serial numbers, then **Don’t Send** or **Send**, and the day it was sent afterwards. Run `bash desktop/about-ui-test` to exercise the native page across brands, light/dark modes and compact widths, and the report's row and sheet by keyboard and pointer.
* **Users** shows your login and account type. Save your full name and email separately, or choose a PNG or JPEG profile picture, or take a photo with the computer’s camera. Pictures are cropped to a square and can be visible at sign-in. **Change in Terminal** runs Debian’s password prompt. These changes apply to your local Linux account and require an installed personal session.
* **Search** for a control by name or keyword. Try “dark mode”, “text size”, “dock size”, “24-hour” or “tap to click”. The old names “Appearance” and “Typography” still work.
* **Desktop & Dock** changes the wallpaper, icon size, dock visibility and clock format. **Clock format** follows the formats of your place by default, which the installer sets from your time zone's country. Choose **12-Hour (AM/PM)** or **24-Hour** to change the panel clock, Date & Clock agenda, **Welcome back** recap, widgets and GTK apps at once, without changing your system locale, date order or Terminal. **Time zone** names the zone the clock keeps as people say it, such as Central Time, with the time there. **Change…** lists your country's time zones and finds any town, asks for an administrator's password, and the panel clock, Date & Clock, widgets and open apps follow at once. Each screen fits the same wallpaper to its own dimensions and has its own menu bar and dock. Pinned apps and running indicators stay in sync. The native desktop reserves space for each dock by default. Choose **Dodge windows** to let windows use that space. The dock slides down when a window overlaps it and slides back up when the space clears. Move the pointer to the bottom edge beneath the dock to reveal it, even over fullscreen windows. New personal profiles save open apps automatically and [offer to restore your previous session](login/README.md#reopen-apps-at-login) when you sign back in—presenting a zero-token local **Welcome back** recap with upcoming **Calendar** appointments today, unfinished draft and parked **Terminal** counts, saved `lumen` Scenes, and an optional unsent **Brief Me…** handoff to **Assistant**. Choose **Always restore previous session**, a startup app or an empty desktop under **When I log in**. Session restore also saves the workspace every 30 seconds for crash recovery.
* **Default Apps** sets your default Terminal (`xdg-terminal-exec` / `xdg-terminals.list`), common file and link associations (Web links, Email, Folders, Plain text, Markdown, PDF, Images, Audio, Video & streams, Feeds, Calendar, Contacts, Font files, Archives and Packages), dynamically discovered custom URI **Protocol Handlers** (`x-scheme-handler/*`), and filterable **File Types** for programs that use GIO, with LumenStep-scoped defaults out of the box, **Restore default associations**, and `org.freedesktop.FileManager1` folder/file-reveal integration for external applications. The choices depend on which applications are registered in the session.
* **Displays** shows a numbered map. Choose **Identify** to see each number on its screen. Drag a tile to align neighboring edges, or select a tile and use the arrow keys or direction buttons. Set resolution, refresh rate, scale and rotation per monitor, or turn a monitor off. **Apply Changes** previews the layout and slides a confirmation sheet down from the Settings title bar. Choose **Keep Changes** within 15 seconds. Press **Esc**, choose **Revert**, close Settings or let the timer expire to restore the previous layout. Personal sessions remember confirmed arrangements and per-display settings by monitor identity across logins, hotplug and docks. A high-density panel you have not set a scale for starts at 200%, as it does at the sign-in screen. When you reconnect a monitor, its layout and scale restore automatically and windows return to it unless you moved or resized them while it was away. Mirroring is not supported.
* **Screenshots & Recording** opens with **Print Screen** or the panel camera. Capture an area, window or display in **Screenshot** (`S`), **Record** (`R`) or offline **Inspect** (`I`) mode—including **Scroll full window** screenshots (or press `S` in the window picker and click the scrollable pane, or run `lumen-capture screenshot --window ID --scroll`) that scroll downward automatically, show live frame count in the top panel with instant **Print Screen** early stop, and stitch one tall PNG while keeping stationary window headers and footers once. In **Inspect** mode, select a screen region or window to extract text offline via Tesseract OCR, surface `0 ms` typed smart-action chips (**New Event…**, **Compose Mail…**, **Open Table in Editor**, **Open Link…**, **Explain Error…**), stage cropped `0600` PNGs + OCR context into **Assistant** (`Ask Assistant…`, even on zero-text charts and diagrams), decode QR codes and barcodes via ZBar (with safe HTTP(S) link review), sample the dominant color swatch and hex code, or look up selected words in Dictionary without writing unrequested files (`lumen-capture inspect --json` for scripts). In **Record** mode, include system audio (automatically following your active audio output, even across mid-recording output switches), pick recording-only microphone and webcam overrides (with **Default (…)** first and infrared sensors filtered out), normalize quiet voice input automatically with **Auto mic gain (AGC)** (enabled by default, with rumble filtering, silent-pause noise gating and `-1 dBFS` limiting), check your microphone with the live level meter, and frame yourself in the draggable, corner-resizable rounded webcam card directly on screen. Active recordings inhibit unattended idle screen locking while honoring manual **Lock Screen** and sleep locks. During recording, the top panel lets you pause and resume into the same MP4 file, mute or unmute the microphone, hide or show the webcam card, or press Print Screen to stop. Open the camera again to copy, reveal or edit the last result. Preview crops and marks up screenshots (opening tall scrolling captures at readable width). Clip trims and crops recordings while preserving audio—and can transcribe spoken narration offline with Vulkan Whisper (`Ctrl+T`) to scrub or snap trim handles by phrase, export shifted `.vtt`/`.srt` subtitles, or copy timestamped chapters (`bash desktop/clip/wayland-test`). Both save separate copies. Automatic copy places the PNG image or a reference to the saved MP4 on the clipboard. [Use lumen-capture from Terminal](docs/capture-cli.md) for scripts, timed recordings and JSON output.
* **LumenStep Actions & Quick Insert** bring keyboard-first command search, instant local recall and caret insertion across participating apps. Press **Super+/** (or choose **✦ → Actions…**, **Help → Actions…**, or **Actions…** on a selection's context menu) to search the focused app's live menu commands, desktop actions, instant ~4 ms offline **Look Up** definitions on a selected word (or `define <word>`) opening **Dictionary** directly to the headword, on-device SQLite FTS5 **Recall** matches across notes, unlocked PDFs (with page jump), **Recorder** transcripts (with timestamp scrub), **Reader** articles, **Calendar** events, **Contacts** cards and local **Mail** messages (jumping straight to the selected record), `0 ms` deterministic 1-undo-step text and list/table formatters (**Bullet List**, **Numbered List**, **Format as Markdown Table**, **Join Wrapped Lines**), and opt-in inline **"Help Me Write"** selection transforms (**Proofread**, **Tighten**, **Formal**, **Summarize**, **Translate…**, **Convert to Table**, plus **`Draft at Caret…`** on empty editable carets)—with pre-send online transfer review, tool-airgapped generation, **Proposed / Compare / Original** word-count diff tabs, document-revision revalidation, and 1-step `Ctrl+Z` **Replace Selection** / **Insert Below** (`bash desktop/actions-test`). Press **Super+.** or **Alt+I** (or choose **Edit → Quick Insert…**) to evaluate inline math, unit and base conversions with tabular numerals, or insert curated Unicode symbols, color emoji and recent captures directly at the active caret without overwriting the clipboard (`bash desktop/quick-insert-test`).
* **Window Switcher & Spatial Overview** pair rapid recency switching with cross-workspace arrangement. **Alt+Tab** (**Alt+Shift+Tab** to cycle backward) opens a centered translucent icon platter on the active workspace; navigate with **Tab**, **Arrow** keys, **Home** / **End** or the scroll wheel, click any tile to focus it immediately, press **M** or **H** to toggle minimize, press **Q** to close the highlighted window, or press **Esc** to cancel (`./lumen switcher-test`). Press **Super+Tab** or swipe up with three fingers on a trackpad to open **Spatial Overview**—featuring a top Workspace Strip, type-to-filter window search across every desk, drag-and-drop window migration between workspaces, **Pin Pair** for tiled groups, and 1:1 four-finger horizontal workspace swipes (`bash desktop/overview-gestures-test`).
* **Picture-in-Picture & Shake-to-Locate Cursor** keep floating media mini-windows (**Watch — Picture in Picture** via `Ctrl+Shift+P`, **Now Playing**, and browser PiP windows) pinned to the four screen corners with velocity-projected spring snapping, **Super+Shift+P** corner cycling, and **Super+Shift+T** edge tucking, while rapidly shaking an unconstrained pointer temporarily magnifies the cursor smoothly (`bash desktop/pip-cursor-test`).
* **Unresponsive Windows & Force Quit** detects frozen Wayland and XWayland applications via `xdg-shell` / `_NET_WM_PING` when clicked or closed. Hung windows are dimmed with a rounded veil, show a busy wait cursor and **Not Responding** titlebar suffix, and present a frosted-glass **Wait / Force Quit** overlay card that auto-dismisses if the application recovers. Open **Activity Monitor** from **✦ → Activity Monitor** or with **Ctrl+Shift+Esc** to use **Quit** (`SIGTERM`) and **Force Quit** (`SIGKILL`). Run `./lumen unresponsive-test` to exercise detection, recovery, overlay rendering and forced termination headlessly.
* **Media & Function Keys** handle laptop and keyboard hardware keys directly in the compositor and shell with a click-through frosted-glass OSD pill matching the active Light, Dark, accent and tinted-surface theme. Volume Up/Down (`Shift` for 1% steps), Output Mute and Microphone Mute stay in sync with the top-panel sound indicator and System Settings; Brightness Up/Down (`Shift` for 1% steps) and Keyboard Backlight keys route through the user’s seat service via `systemd-logind`; Play/Pause, Stop, Next and Previous control active MPRIS2 media players over the session bus; Display opens **System Settings → Displays** and Screen Saver locks the session. Run `./lumen media-keys-test` to exercise the compositor keybinds, seat-control bridge, MPRIS2 delivery and OSD rendering headlessly.
* **Tray** icons come from StatusNotifierItem and AppIndicator applications on the session bus. Legacy XEmbed icons require a separate bridge.

### Wallpapers

Open **System Settings → Desktop & Dock → Browse**. Scroll through the collection and choose a thumbnail to apply it immediately. The grid fills the available width and loads previews as you scroll. Eight built-in procedural wallpapers ship out of the box (**Dusk**, **Dawn**, **Aurora**, **Dunes**, **Fjord**, **Canopy**, **Prism** and **Obsidian**). Switch collections to browse installed backgrounds, your pictures or an added source. **Add Files** accepts individual images. **Add Folder** includes subfolders. Use **Refresh** to pick up changes. **Remove source** stops listing that source without deleting your pictures. Keep linked originals available. If the selected file goes missing, the desktop falls back to Dusk.

The gallery looks in the system and user XDG data directories under `backgrounds` and `wallpapers`, Debian’s desktop-base images, and the Wallpapers and Backgrounds folders in Pictures. Static images use installed GdkPixbuf decoders and a centered crop. Personal sessions remember the choice and added paths in `$XDG_CONFIG_HOME/lumenstep-wallpaper.json` (normally under `~/.config`). Preview keeps them only for that session.

### Theme, colors and fonts

**✦ → Switch to Dark Mode** (or **Switch to Light Mode**) sets a manual appearance without changing the wallpaper. Choose **Automatic** again in **Theme & Colors** to resume the saved schedule.

In **System Settings → Theme & Colors**, choose **Light**, **Dark** or **Automatic**. Automatic switches at 07:00 and 19:00 local time by default. Set your own times, including schedules that cross midnight. Choose a preset to apply it immediately. For a custom accent, type a hex value with or without `#`, or select **Choose…** to open the color wheel. **Sample** lets you pick a color anywhere on the desktop. Close the picker and select **Apply color** to use the draft. Enable **Tint window surfaces** to blend the color into the panel, dock and Settings window.

[![Dark settings with a coral accent and tinted surfaces](docs/screenshots/settings-dark.png)](docs/screenshots/settings-dark.png)

[Light mode](docs/screenshots/settings-light.png) · [Automatic schedule](docs/screenshots/settings-auto.png) · [Fonts & Text Size](docs/screenshots/settings-typography.png)

**Fonts & Text Size** sets the shell and Terminal fonts and sizes separately. Restart Terminal to use the new baseline. Zoom stays in Terminal. Personal sessions save these choices in the current account. Preview sessions discard them on exit. Compositor title bars and applications with their own themes may look different. Run `bash desktop/displays-test` after building the desktop image to test scheduling, color contrast, display rollback and shell surfaces across hotplug and rotation on two virtual monitors.

**GNUstep controls** and LumenKit views can change while the app is open. Documents and images keep their content colors. Some apps still draw their own fixed colors. Run `bash theme/tests/run.sh` to exercise the live updates.

| Dark · Cobalt | Light · Rose |
| --- | --- |
| [![Dark GNUstep controls](docs/screenshots/controls-dark.png)](docs/screenshots/controls-dark.png) | [![Light GNUstep controls](docs/screenshots/controls-rose.png)](docs/screenshots/controls-rose.png) |

**Other applications** can follow light and dark mode while running. Select the app’s system theme option. The native desktop publishes changes through GSettings, the XDG Settings portal and the Qt 6 GTK platform theme, including the unified trailing window button layout (`:minimize,maximize,close`) and always-visible symbols for standard GTK header bars. **Network → Manage connections** opens the GTK 3 NetworkManager editor. Apps with a forced theme, custom-drawn frames or sites without dark-mode styles may keep their own colors or button layout. GTK controls use Lumen colors and typography where supported.

Run `bash desktop/toolkit-test` after building the desktop to check GTK 3, GTK 4, libadwaita, Qt 6 and Chromium on a private Wayland display. The optional `bash desktop/toolkit-test chrome` uses a read-only installation from `/opt/google/chrome` and a temporary browser profile. Both tests keep the clients open and check manual and scheduled changes against a local page using `prefers-color-scheme`.

[![Network status in System Settings on Debian 13](docs/screenshots/settings.png)](docs/screenshots/settings.png)

[Displays](docs/screenshots/displays.png) · [Sound controls](docs/screenshots/sound-session.png) · [NetworkManager tray menu](docs/screenshots/tray-session.png)

The [login guide](login/README.md) explains required services, session isolation and limitations.

## Explore the demo

The examples below use `./lumen desktop`. Its sample files and changes disappear on exit.

### Quick Look in Files

Select a file and press **Space**. Quick Look supports images, in-window video and audio playback (MP4, MKV, WebM, MOV, MP3, M4A, FLAC, OGG, WAV and more via GStreamer, with play/pause, scrubbing, volume/mute and embedded cover art), RTF, formatted Markdown, plain text/code, folders and packages. Use **← / →** to browse nearby items or **↑ / ↓** to move by row, **P** to play/pause and **M** to mute during media playback. The preview updates and Files keeps the selected item in view behind it. Press **Space** again or **Esc** to return to that item. Try it on Afterglow.png in the demo, then press **→** to read Field Notes.rtf.

[![Quick Look showing Afterglow.png above the Files window](docs/screenshots/files-quick-look.png)](docs/screenshots/files-quick-look.png)

### Global application menu

The top panel follows the focused window. Try **View → As Grid** in Files, switch to Contacts and use **Person**, then switch back. Menus come from the running apps and invoke their own actions.

[![Files view menu in the top panel](docs/screenshots/global-menu.png)](docs/screenshots/global-menu.png)

### All Apps

Tap **Super** or click the grid in the dock to open **All Apps**. In installed, nested and preview sessions, use **Ctrl+Left** and **Ctrl+Right** to switch categories. If a search finds nothing, **Show all apps** clears the search and category. In a source checkout, run the command below a screenshot to try that app. The first nine commands open a disposable native desktop. Files, Calendar and Contacts also have standalone demos.

| [Preview](preview/README.md) | [Reader](reader/README.md) | [Listen](music/README.md) |
| --- | --- | --- |
| [![Preview · PDF search, markup, image adjustments and export](docs/screenshots/tour/preview.webp)](docs/screenshots/tour/preview.webp) | [![Reader · RSS and Atom subscriptions, saved articles and offline reading](docs/screenshots/tour/reader.webp)](docs/screenshots/tour/reader.webp) | [![Listen · Music, audiobooks, podcasts and internet radio](docs/screenshots/tour/listen.webp)](docs/screenshots/tour/listen.webp) |
| PDF search, markup, image adjustments and export<br>`./lumen preview` | RSS and Atom subscriptions, saved articles and offline reading<br>`./lumen reader` | Music, podcasts and internet radio<br>`./lumen listen` |

| [Camera](camera/README.md) | [Fonts](fonts/README.md) | [Activity Monitor](activity/README.md) |
| --- | --- | --- |
| [![Camera · Browse photos and import selected images](docs/screenshots/tour/camera.webp)](docs/screenshots/tour/camera.webp) | [![Fonts · Specimens, glyphs and font collections](docs/screenshots/tour/fonts.webp)](docs/screenshots/tour/fonts.webp) | [![Activity Monitor · Process search, CPU and memory usage](docs/screenshots/tour/activity.webp)](docs/screenshots/tour/activity.webp) |
| Browse photos and import selected images<br>`./lumen camera` | Specimens, glyphs and font collections<br>`./lumen fonts` | Process search, CPU and memory usage<br>`./lumen activity` |

| [Calculator](calculator/README.md) | [Dictionary](dictionary/README.md) | [Chess](chess/README.md) |
| --- | --- | --- |
| [![Calculator · Scientific functions and calculation history](docs/screenshots/tour/calculator.webp)](docs/screenshots/tour/calculator.webp) | [![Dictionary · Offline WordNet and GCIDE lookup](docs/screenshots/tour/dictionary.webp)](docs/screenshots/tour/dictionary.webp) | [![Chess · Local games, hints and computer opponents](docs/screenshots/tour/chess.webp)](docs/screenshots/tour/chess.webp) |
| Scientific functions and calculation history<br>`./lumen calculator` | Offline WordNet and GCIDE lookup<br>`./lumen dictionary` | Local games, hints and computer opponents<br>`./lumen chess` |

| [Files](files/README.md) | [Calendar](calendar/README.md) | [Contacts](contacts/README.md) |
| --- | --- | --- |
| [![Files · Tabs, columns, favorites, Quick Look and an inspector](docs/screenshots/tour/files.webp)](docs/screenshots/tour/files.webp) | [![Calendar · Day, week and month views with reminders](docs/screenshots/tour/calendar.webp)](docs/screenshots/tour/calendar.webp) | [![Contacts · Favorites, lists, editable cards and vCards](docs/screenshots/tour/contacts.webp)](docs/screenshots/tour/contacts.webp) |
| Tabs, columns, favorites, Quick Look and an inspector<br>`./lumen files` | Day, week and month views with reminders<br>`./lumen calendar` | Favorites, lists, editable cards and vCards<br>`./lumen contacts` |

The demo runs offline with sample feeds, music and photos. Use a personal session for podcast subscriptions, live radio and network feeds. Camera hardware access depends on device permissions and is unavailable in the isolated demo. Press **Ctrl+Shift+Esc** for [Activity Monitor](activity/README.md). Open **Resources** with **Ctrl+3** for GPU utilization and video memory graphs on supported drivers. Use **Ctrl+P** to pause the charts and process list, then **Return** on a process to inspect it. In the demo you can see only processes inside that session.

Try **All Apps → Editor** for [tabbed plain text and Markdown](editor/README.md). Run `./lumen editor` in a disposable desktop, or use `lumen-editor notes.txt draft.md` in an installed session. Run `./lumen editor-test` for the isolated GNUstep tests.

Open **All Apps → Watch** for [live IPTV channels, XMLTV program guides and DVR recordings](tv/README.md) (`./lumen watch` in a disposable desktop with offline demo channels, `lumen-watch channels.m3u` in an installed session, or `./lumen watch-test` for the isolated GStreamer and Wayland walkthrough).

Open **All Apps → Recorder** for [voice memos and dual-channel local meeting transcripts](recorder/README.md) (`./lumen recorder` in a disposable desktop, `lumen-recorder` in an installed session, or `./lumen recorder-test` for the isolated unit and Wayland walkthrough)—capturing microphone, system audio, or `[You]` + `[System]` meeting tracks with on-device Vulkan Whisper transcription, click-to-scrub timestamped segments, Purposeful Lifetime background capture, and `recorder_*` Desktop MCP tools.

Run `./lumen apps-test` to launch the additional apps with XWayland disabled, check their theme, backend and global menus, and build and run Tidewatch in ProjectCenter. Captures go under `build/desktop/`.

### Lumen console

Choose **All Apps → Lumen** or run `lumen` in Terminal. Press **F1** for keyboard shortcuts and **Esc** to return. Try these steps without an AI account.

1. Press **F5** to see system graphs, then **Esc** to go back.
2. Type `/wndws` and press **Tab** to fill in `/windows`. Press **Return**, type part of a window title and use **↑↓** to select it. Press **Return** to focus it or **→** to see its actions. Try the same controls in `/apps`.
3. Type `Switch to dark mode and silence notifications for 30 minutes`. Press **Return** to see the steps and **Return** again to review them. Press **Esc** twice to leave everything as it was.

From the checkout root, `./lumen console` runs the client directly. Try `/doctor storage` even outside LumenStep. To quit, type `/exit` or `/quit`, or press **Ctrl+D** at an empty prompt.

SSH logins open with the Lumen artwork, machine stats and pending repairs. Install `openssh-server` to use it, or create `~/.hushlogin` to [turn it off](docs/console.md#sign-in-over-ssh).

Type [`/examples`](docs/console-natural-language.md) to browse requests like “What’s hogging my RAM?” and edit one before running it.

Use **Ctrl+P** to [search for a command, app, window or file](docs/console-palette.md). Try [“Silence notifications until 4pm”](docs/console-requests.md) to review a change, or [`/doctor audio`](docs/console-troubleshoot.md) to check why your headphones stopped working.

Open [`/layout`](docs/console-layout.md) to arrange windows on a live map. Press **F9** and run `/status` to keep an eye on system activity beside it. [Save the tab layout](docs/console.md#tabs-and-split-panes) with `/tabs save Studio`. Use [`/desk save Studio`](docs/console-desk.md) to reopen those tabs with a project, session and window arrangement.

Try “Find the PDF I downloaded yesterday”. Press **Esc**, then ask [“Open the second one”](docs/console-find.md#ask-about-a-result). Or browse [`/files`](docs/console-explorer.md) and press **Space** to preview a document. [`/activity`](docs/console-activity.md) shows recent changes and which ones you can undo.

Try [`/find type:note`](docs/console-find.md) to find a note and press **Ctrl+O** for [Quick Look](docs/console-quicklook.md). Press **Ctrl+T** at the prompt to [ask Assistant about a result or save a workflow](docs/console-handoff.md). Open [Home](docs/console-home.md) to check agent requests and schedules. [Compare health readings](docs/console-health.md), [work in a Git checkout](docs/console-project.md) or [save an agent team and its tasks](docs/console-boards.md).

[Explore live graphs and processes](docs/console-dashboard.md) · [Assign agent tasks](docs/console-teams.md) · [Check remote computers](docs/console-remote.md) · [Edit and schedule workflows](docs/console-automation.md) · [Themes and code highlighting](docs/console-appearance.md)

[Tour the Lumen console](https://lumenstep.org/apps/lumen/) · [Command guide](docs/console.md) · [Connect an optional chat provider](docs/console.md#connect-a-chat-provider) · [Developer tools](docs/console.md#developer-tools)

### Virtual Machines

[Virtual Machines](virtual-machines/README.md) runs a local ISO or disk image in a window, or downloads and verifies a compatible installer. The app works from a private copy and starts offline. Open several machines side by side, take guest screenshots, or try changes in a sandbox you can keep or discard. On a matching local desktop build, run `sudo apt install ./lumenstep-virtual-machines_*.deb` from the package directory to add it. The desktop and Lumen console leave it optional. Once installed, try `/vm` in Lumen or [use the JSON command API](virtual-machines/cli.md).

### Developer tools

Open **All Apps → Terminal** for your normal login shell and home directory. Nested sessions keep their own home. Use **Ctrl+Shift+T** for another tab and **Ctrl+Shift+F** to search scrollback. Terminal sends pasted text with bracketed paste and blocks unsafe control sequences (enable **Edit → Confirm Multiline Paste** for an optional review prompt on line breaks). Copied images paste into programs that read them from the clipboard, such as Claude Code. Closing the Terminal window or quitting keeps running shells alive and reopens your tabs and split panes automatically next time; closing an individual tab retires it to the background where **Ctrl+Shift+R** resumes it. **Sessions** also offers split panes, saved workspaces and remote shells over SSH. See the [Terminal guide](terminal/README.md).

[![Lumen Terminal showing Debian and the installed apps on Wayland](docs/screenshots/terminal.png)](terminal/README.md)

Open **All Apps → ProjectCenter** or run `./lumen projectcenter` for a disposable session. Choose **New visual app…** for a window you can edit in Interface Builder. Choose **New project… → LumenKit form** for a working reading time calculator in Objective-C. Choose **Collection with reader** to browse a shorebird guide and try compact navigation. Choose **Tidewatch** to build the sample chart app. With **Desktop MCP** enabled, connected coding agents can also use the `projectcenter_*` **Personal Software Studio** tools (`org.lumenstep.projectcenter`) to scaffold `LMForm`, `LMReader` or `Visual` (`.gorm`) projects, inspect `.gorm` outlets and actions against Objective-C headers and implementations, compile with structured line/column diagnostics, verify built `.app`s offscreen across Light, Dark and compact `320px` cells into a `0600` contact sheet, jump to files and lines in ProjectCenter, and launch built `.app`s directly on native Wayland. Use `./lumen personal` to keep projects in `~/LumenStep/Documents/Projects` between sessions. Avoid spaces in project paths.

[![ProjectCenter running Tidewatch on the LumenStep desktop](docs/screenshots/projectcenter.png)](projectcenter/README.md)

**Design a window with [Interface Builder](gorm/README.md)**. For a new visual app, edit the name field in Interface Builder, save with **Ctrl+S**, then return to ProjectCenter and press **Ctrl+R**. Click **Greet** to try the connected action. Use **Design** or **Ctrl+Shift+D** to return to Interface Builder. For a larger example, choose **Fieldnotes** on the welcome screen. Select **Interfaces → MainMenu.gorm**, then **Open in Interface Builder**. Double-click the species field to edit it, press Return, and choose **Document → Save** in the panel. Switch back to ProjectCenter and click **Run**. The Fieldnotes app opens with your change.

| Interface Builder · Edit and save the interface | Fieldnotes · Run the edited app |
| --- | --- |
| [![Fieldnotes open in Interface Builder with the desktop Document menu](docs/screenshots/gorm.png)](docs/screenshots/gorm.png) | [![The edited Fieldnotes app running from ProjectCenter](docs/screenshots/fieldnotes.png)](docs/screenshots/fieldnotes.png) |

Use `./lumen interface-builder` for a blank document or `./lumen interface-builder-test` to test the workflow above (`./lumen gorm` and `./lumen gorm-test` remain aliases). Interface Builder has no undo or automatic backup, so keep important `.gorm` interfaces under version control.

For a Debian desktop already installed from the same build, add the optional developer tools from the directory containing the packages.

```bash
sudo apt install ./lumenstep-{developer,projectcenter,interface-builder,kit-dev}_*.deb
```

Sign back in to refresh Applications. The [ProjectCenter guide](projectcenter/README.md) covers shortcuts, building a new app, compiler errors and limitations.

### Native Wayland applications

The session opens **Editor** with a Markdown field journal. Use **Ctrl+N** to open a second document and **Ctrl+S** to save. The native GNUstep backend maps Control to AppKit’s Command modifier. Edits are temporary and disappear when the session closes.

Open **Files** from the first dock icon. Browse Studio, search for Afterglow, switch between list and grid with **View**, or select Field Notes and press Space to preview the RTF document. Move the window by its toolbar and drag a file into **Controls → Drag & drop** to see the filename.

[![LumenFiles on native Wayland with Afterglow selected in Studio](docs/screenshots/native-files.png)](docs/screenshots/native-files.png)

The offline preview of **Calendar**, **Contacts** and **Mail** runs standalone first-party `LumenCalendar`, `LumenContacts` and `LumenMail` executables with the native GNUstep Wayland backend. Their menus follow the focused window, including the appointment and message editors.

| Calendar | Contacts |
| --- | --- |
| [![Calendar showing the Creative review appointment in December](docs/screenshots/native-calendar.png)](docs/screenshots/native-calendar.png) | [![Contacts with Avery Morgan selected in the sample address book](docs/screenshots/native-contacts.png)](docs/screenshots/native-contacts.png) |
| **Mail** | **Compose** |
| [![Mail with a sample inbox and reading pane](docs/screenshots/native-mail.png)](docs/screenshots/native-mail.png) | [![An unsent message in LumenMail’s Compose window](docs/screenshots/native-compose.png)](docs/screenshots/native-compose.png) |

Select an event and press Return to [edit an appointment](docs/screenshots/native-appointment.png). In Contacts, search for Maya or add a person. In Mail, search for “palette” or compose a draft. Mail uses fictional local folders with sending disabled. The desktop session discards changes when it closes.

### Connected apps on the development branch

In a personal login, open **System Settings → Online Accounts**. Connect Google or a compatible WebDAV account, or enter your incoming and outgoing mail servers. Open apps pick up account changes automatically. These features are awaiting live validation before the next package release. The screenshots use fictional data.

| [Mail](google/README.md) | [Calendar](calendar/README.md) |
| --- | --- |
| [![A message with two attachments open in Mail](docs/screenshots/tour/mail.webp)](docs/screenshots/tour/mail.webp) | [![Multiple calendars in a busy December](docs/screenshots/tour/calendar.webp)](docs/screenshots/tour/calendar.webp) |
| Search an IMAP mailbox while older messages are still off this computer. Read HTML newsletters or choose plain text across accounts. Load remote pictures on your terms, save attachments and return to drafts after restarting. | Show several calendars together. Select a busy day for its agenda or open Week to see overlapping appointments. |
| **[Contacts](contacts/README.md)** | **[Files](files/README.md)** |
| [![Contacts with a personal address book selected](docs/screenshots/tour/contacts.webp)](docs/screenshots/tour/contacts.webp) | [![Files showing two Google Drive locations](docs/screenshots/tour/files.webp)](docs/screenshots/tour/files.webp) |
| Search a whole address book, including entries outside the current page. Check the account on a card before editing. | Enable Drive separately for each account. Pick a location by email address, browse folders and open Google documents in the browser. |

See [account setup and limitations](google/README.md) for POP, SMTP, CalDAV, CardDAV, Drive consent and local storage. The [verification plan](docs/connected-apps.md) covers large accounts, failure recovery and the pre-release walkthrough.

### Reuse copied text and images

Press **Super+V**, choose **✦ → Clipboard History…**, or use **Edit → Paste from History…** (or the right-click menu) in a participating text field. Choose **Enable Clipboard History** to remember the next things you copy or cut. While enabled, a clipboard button also appears in the top panel (right-click it or open **System Settings → Clipboard** to adjust preferences or hide the panel icon).

Type part of a phrase, choose a result with the arrow keys and press **Return**. In Editor and other participating text fields, **Paste** replaces the selection and leaves your usual clipboard alone. When you see **Copy**, press Return and then paste in the app with its usual shortcut. **Escape** goes back without changing anything.

For screenshots and photos, search by words recognized offline inside the image, **image**, a format like **PNG**, or a pixel dimension. Choose **Copy Image** (or **Copy Extracted Text**), then press **Ctrl+V** in an app that accepts pictures—or choose **Ask Assistant…** (`Ctrl+Shift+A`) to stage a non-secret snippet or screenshot unsent in Assistant. Pin up to eight items (`Ctrl+P`) to keep them at the top of the list, or use **Paste Plain** (`Shift+Return`) to strip terminal escapes and format JSON. To keep just text, turn off **Remember Images** in **System Settings → Clipboard**.

History starts off. It keeps up to 20 different text and image copies. In personal logins, history carries over across logins and reboots by default. Turn off **System Settings → Clipboard → Keep history across logins** to keep it in memory only. Turning history off empties the list, and **Clear when screen locks** empties it whenever you lock. **Delete** removes one item. **Clear History** clears unpinned items first and leaves the current clipboard available. Apps can mark sensitive copies as private, and unmarked API tokens, keys and labeled passwords are automatically masked (`Secret · 5m · RAM only`), kept out of disk storage and Assistant staging, and purged after five minutes or on screen lock (though bare unlabeled passwords can still appear). [What’s included and how to check it](docs/clipboard.md)

### More offline demo features

Launch **Controls** from the dock. Try **View → Buttons** in the panel, or edit the display name and copy it into another app. The GNUstep pasteboard server shares UTF-8 text with the nested Wayland session. GNUstep apps can also read images copied in other apps. Rich text, and images copied from GNUstep apps, are outside the clipboard bridge’s scope.

[![GNUstep Controls with the native Wayland View menu](docs/screenshots/native-gallery.png)](docs/screenshots/native-gallery.png)

The desktop also supports native Wayland global menus for user-installed **Qt 6** and **GTK 3** apps. The headless container test suite verifies both paths with FeatherPad and Mousepad.

| FeatherPad · Qt 6 | Mousepad · GTK 3 |
| --- | --- |
| [![FeatherPad with its native Wayland global menu](docs/screenshots/qt-menu.png)](docs/screenshots/qt-menu.png) | [![Mousepad with its native Wayland global menu](docs/screenshots/gtk-menu.png)](docs/screenshots/gtk-menu.png) |

GNUstep uses [KDE AppMenu](https://wayland.app/protocols/kde-appmenu) and DBusMenu. GTK 3 apps such as Mousepad publish a GTK menu model and actions. For Qt clients such as FeatherPad that register a menu without a Wayland surface binding, the shell uses the focused process’s menu only when it can identify a single one. Apps that don't export menus keep their in-window controls.

The nested session uses a labwc build with X11 support disabled, hides the XWayland executable and unsets `DISPLAY`. Installed personal sessions can opt into [XWayland compatibility](login/README.md#launching-applications). Run `./lumen desktop-test` to exercise the native editors, gallery, Files, Calendar, Contacts and Mail headlessly. Run `./lumen drag-test` for the Store handoff.

### Native dialogs

The Lumen GNUstep theme supplies shared Open and Save panels with resizable columns, larger rows and keyboard navigation. Standard alerts keep application icons and use the Lumen mark in place of the generic GNUstep icon. The Fonts panel has larger selection rows and a Characters button. In Colors, paste a six-digit hex color such as `#1766D8` and press Return to apply it while keeping opacity. The theme also adjusts GNUstep’s Print, Page Layout and About panels. Apps with custom pickers and dialogs from other toolkits use their own layouts.

### Unified window headers

Floating windows have rounded corners that square off when tiled or maximized. Every built-in LumenStep app uses the unified 48-unit header: a tonal `26 × 26` leading app chip (`rx = 8` tightening to `5` on press), the document title or integrated tabs, a trailing connected **Minimize | Maximize** capsule, a 12-unit anti-slip safety gap, and an isolated **Close** circle at the far trailing corner. Click a minimized app in the dock to bring it back. The active header has an accent tint and stronger text. Background windows have muted controls and lighter shadows. Native controls, lists, switches, segments and wavy progress indicators animate with analytical springs (`LumenMotion.h`) and settle immediately under **Reduce motion**.

Drag the title or empty header to move a window and double-click to toggle maximization. Right-click a document name for file actions where supported. Right-click the empty header or press **Alt+Space** for window commands. Right-click Maximize for instant layout choices. Switch windows through the Dock, Window menu or Alt+Tab.

Right-click the wallpaper for **Desktop & Dock**, **Appearance**, **Displays** and **System Settings**. A regular click keeps the desktop clear.

Standalone app launches outside a LumenStep desktop session use the host desktop’s window frames.

### Arrange windows

Press **Super+Left**, **Right**, **Up** or **Down** to place the focused window in that half of the screen. Alt+Arrow stays with the app. Drag a header to a side, the bottom, a corner or the top for a preview. The top edge maximizes. Pause at a shared display edge to snap there.

Press **Super+Z** or choose **Alt+Space → Arrange Windows…** to see layouts that fit. You can also pause over a LumenStep Maximize or Restore button or hold a moving window at the top of the display. Use Tab or Shift+Tab to change layouts and the arrow keys to change cells. Press Return or release a dragged header over a cell to place the window. Escape during a move returns it to its starting frame.

The next empty cell may offer other open windows on this display. Click one or press Tab, use the arrows and press Return. Escape dismisses the offer and keeps the placement. You can also just continue working. **Open Beside** pairs its two windows directly.

* Drag a shared edge to resize the group. With **Alt+Space → Resize Divider**, Tab selects a divider and arrows move it in steps of eight. Hold Shift for single steps. Return accepts and Escape cancels.
* **Alt+Tab** brings visible group members forward together. While holding Alt, press Down to enter the group, Left or Right to select one window and Up to return. Use an individual window to minimize or close it.
* **Drag-to-tile from Dock & All Apps.** Drag an app vertically out of the Dock or out of **All Apps** toward a screen edge, `32 × 32` corner, or vacant cell beside an open tiled window to preview and snap directly into place (`Escape` or returning to the Dock cancels without launching). Every Dock and **All Apps** context menu (plus **Alt+Left / Alt+Right** in **All Apps**) also provides **Open Tiled · Left Half**, **Open Tiled · Right Half**, and **Pair Beside Active Window**.
* **Saved Tile Pairs ("App Pairs").** Save any active 2- or 3-window tile group to the Dock with **Pin Tile Pair to Dock** (from a grouped member's Dock menu) or **Pin Pair** (**Ctrl+P**) in **Spatial Overview** (**Super+Tab**). Pinned pairs persist under `"pairs"` in `dock.json`, display a split-cell composite icon reflecting the saved divider ratio, support **Rename Tile Pair…**, **Move Left / Move Right**, and **Remove Tile Pair from Dock**, and relaunch/snap member apps back into the saved group on click or `Return` (raising the live group if already open). Run `bash desktop/tile-pairs-test` to verify the shell headlessly.
* Pull a header away or choose **Alt+Space → Untile** to return to a floating window. **Undo Arrangement** in the same menu reverses the last placement and its companion choices or the last divider adjustment when all affected windows can return safely.

The compositor fits the outer frames between the panel and dock. If a display shrinks, it keeps valid tiles and fits oversized floating windows as far as their minimum sizes allow. After a display reconnects, windows you moved in the meantime stay where you put them. Session restoration skips ambiguous group matches.

The [arrangement guidelines](docs/hig/tiling.md) cover the interaction and geometry rules. With the desktop image and theme built, run `bash desktop/arrange-test`, `bash desktop/arrange-ui-test`, `bash desktop/beside-test` and `bash desktop/maximize-test`. The last one checks Maximize and Restore in native headers at 100%, 150% and 200% scale. The first one also opens a window that draws with two buffers, as Chromium and Electron do, and checks that it keeps drawing when a saved workspace puts it back maximized. Set `LUMEN_TEST_IMAGE` to use a private desktop image. These tests use disposable headless sessions. The UI test writes captures under `build/arrange-*` and checks screen reader focus when Orca and Xvfb are installed.

### Workspaces

Fresh sessions start calmly with one workspace (`Desk 1`) and hide the top-panel indicator until a second workspace exists (up to 8). Create or visit another workspace via **✦ → New Workspace**, **Ctrl+Super+N**, **Ctrl+Super+Right**, or **Alt+Space → Move to Workspace → New Workspace**.

* **Workspace Pill & Popover.** Once 2–8 workspaces exist, the top panel shows a collapsible **Workspace Pill** with indicator dots and the active desk name (collapsing to `2/3` on compact widths). Click it or press **Ctrl+Super+W** to jump between desks, rename a desk inline (`F2`), add a desk (**+ New Workspace**), or remove one (**×**).
* **Zero-data-loss removal.** Removing a workspace never closes open windows. Windows migrate cleanly to the adjacent surviving workspace, keeping non-conflicting tile groups intact and floating conflicting tiles to their natural frames.
* **Keyboard & window movement.** Use **Ctrl+Super+Left/Right** to switch desks, **Ctrl+Super+1..8** to jump directly, **Ctrl+Super+Shift+Left/Right** to move the focused window and follow it, or **Alt+Space → Move to Workspace**. Moving one half of a tiled pair automatically untiles it while keeping remaining siblings valid.
* **PiP & session restore.** Always-on-top Picture-in-Picture windows follow you across workspaces by default unless pinned via **Alt+Space → Pin to This Workspace**. Session restore preserves custom workspace names, active desk and per-window workspace assignments. Run `bash desktop/workspaces-test` to verify the shell, compositor modes, Reduce Motion, AT-SPI labels and session round-trips.

### Session controls

Use **System Settings → Desktop & Dock → Browse** to choose a wallpaper and **✦ → End Nested Session** to quit. All changes inside this disposable desktop are lost on exit. The launcher shares the parent Wayland socket with the trusted container and disables networking. It leaves the host desktop and login configuration alone.

[Wallpaper](docs/screenshots/wallpaper.png) · [Login screen](docs/screenshots/login.png) · [Two applications together](docs/screenshots/windows.png) · [Desktop roadmap](DESKTOP.md)

The [AppKit shell](DESKTOP.md#appkit-shell-migration) runs in login, Preview and `./lumen desktop`. It draws the panel and global menus, dock, All Apps, wallpaper, tray, quick controls, capture overlays, switcher and session prompts. The dock animates pin reordering. The service [restarts the renderer](login/README.md#shell-recovery) after a failure and keeps applications open.

Run `./lumen desktop-test` on a headless Wayland output to exercise the shell. Test output is in `build/desktop/`. Use `./lumen files` or another individual command below for X11 or XWayland.

## Apps in action

[Browse the app gallery](https://lumenstep.org/apps/) or open a screenshot at full size. These are native Wayland sessions with fictional data.

| [Editor](https://lumenstep.org/apps/editor/) | [Screenshot & Recording](https://lumenstep.org/apps/capture/) |
| --- | --- |
| [![Editor highlighting matches in the field journal](docs/screenshots/tour/editor.webp)](docs/screenshots/tour/editor.webp) | [![Recording options over Editor](docs/screenshots/tour/record.webp)](docs/screenshots/tour/record.webp) |
| **Contacts** | **Mail** |
| [![An online address book with 10,000 contacts](docs/screenshots/tour/contacts.webp)](docs/screenshots/tour/contacts.webp) | [![Mail reading a message about the North Shore exhibition](docs/screenshots/tour/mail.webp)](docs/screenshots/tour/mail.webp) |
| **[Watch](https://lumenstep.org/apps/watch/)** | **[Terminal](https://lumenstep.org/apps/terminal/)** |
| [![Watch streaming live IPTV with closed captions and an XMLTV program schedule](docs/screenshots/tour/watch.webp)](docs/screenshots/tour/watch.webp) | [![Terminal split into three panes with resumable background sessions](docs/screenshots/tour/terminal.webp)](docs/screenshots/tour/terminal.webp) |
| **[Assistant & Desktop AI](https://lumenstep.org/apps/assistant/)** | **[Recorder](https://lumenstep.org/apps/recorder/)** |
| [![Assistant building and launching a native LumenKit app on Wayland](docs/screenshots/tour/assistant-studio.webp)](docs/screenshots/tour/assistant-studio.webp) | [![Recorder showing a dual-channel local meeting transcript](docs/screenshots/tour/recorder.webp)](docs/screenshots/tour/recorder.webp) |

## Desktop applications

The Lumen theme styles GNUstep controls, and [LumenKit](kit/LumenKit.h) supplies shared drawing, layout and lifetime components for standalone first-party applications. Demos run without network access. They share the host X display for interactive use, so only run code you trust.

| Command | Application | Individual test |
| --- | --- | --- |
| `./lumen contacts` | Standalone `LumenContacts` three-column address book with vCard support | `./lumen contacts-test` |
| `./lumen calendar` | Standalone `LumenCalendar` with RFC 5545 `.ics` stores, month/week/day/agenda views and reminders | `./lumen calendar-test` |
| `./lumen files` | Standalone `LumenFiles` file browser with tabs, Miller columns, Quick Look, archive browsing/creation/extraction and an inspector | `./lumen files-test` |

- **Contacts** starts with twelve fictional contacts. Select a group, type a name, or use Edit and New contact. Changes last until the container exits.
- **Calendar** starts in the current month. Choose a date to see its agenda, toggle calendars in the sidebar, use + to add an appointment, or select an event and press Return to edit it. Live data stays in `build/calendar/profile`. Tests use an independent profile and a fixed date.
- **Files** browses a private Studio folder, switches between list, grid and columns, searches the current folder or subfolders, and creates, browses in place and extracts archives (`.zip`, `.tar.gz`, `.tar.xz`, `.tar.zst`, `.7z`). Double-click an archive to browse it like a folder, or select a file and press Space to preview it. The demo has no access to your host home directory.

Run `./lumen suite-test` for all three tests in parallel on separate virtual displays. Each writes a screenshot named `main.png` in its own directory under `build/`. The demo profiles and files are for experimentation. Keep personal data outside them. Cleaning the build directory removes any profiles stored there.

### Refresh the screenshots

Run `bash docs/apps/capture-gallery` with ImageMagick and rootless Podman to refresh the website and README app gallery. This uses a private 1360 × 920 Wayland desktop with the global menu and dock. Review the WebP files under `docs/screenshots/tour/` before committing.

Run `./lumen screenshots` with Podman, Python 3, curl, tar and sha256sum installed. It runs the app and Wayland tests on private displays, then refreshes [the gallery](docs/screenshots) with metadata stripped. Review the images before committing. The command never captures your desktop or opens your personal documents.

## GNUstep Wayland backend

The [owned Wayland backend sources](wayland/src) build against checksum-verified GNUstep Back 0.32.0. The backend handles keyboard focus independently of pointer location, translates XKB symbols into AppKit characters, requests compositor decorations and publishes each window’s menu through KDE AppMenu. The [pasteboard integration](wayland/WaylandPasteboard.m) runs in the native session’s own `gpbs` process. Normalized wheel and touchpad scrolling in [WaylandServer+Cursor.m](wayland/src/Source/wayland/WaylandServer+Cursor.m) binds `wl_seat` version 8 where available and turns each pointer frame into one AppKit scroll event: a wheel counts `axis_value120`, then `axis_discrete`, then 15 axis units per detent, once, and a touchpad keeps its fractional deltas. Events keep the source, unrounded detents or surface units and per-axis stop for controls that ask. Windows that opt in with `lumenAcceptsScrollMomentum` also receive the HIG flick decay, cancelled by any new scroll, press, key, focus change or leave, and disabled when the `LumenReducedMotion` default or `LUMEN_REDUCED_MOTION` is enabled. Other windows, `GSMouseScrollMultiplier` and Ctrl+scroll behave as before.

Use `./lumen desktop-test` for the LumenStep integration test. The independent `./lumen wayland-test` first replays wheel, touchpad, flick and cancellation frames through the compiled backend, then runs [the gallery under Weston](docs/screenshots/wayland.png) with `DISPLAY` unset for the client. It also sends real wheel clicks through Weston to a probe window. Weston uses Xvfb for a virtual monitor, pointer and keyboard. No host display socket is mounted for either test.

### Native drag and drop

Run `./lumen desktop`, open **Controls → Drag & drop** and drag the text sample into Editor. Try either sample in the blue target to see what the receiving app gets.

![The Controls gallery highlights the drop target as the North Shore text sample is dragged over it](docs/screenshots/drag-drop.png)

The backend supports copying UTF-8 text and lists of local file paths between apps inside the nested session. The receiving app decides what to do with each path. Controls displays filenames without opening or installing anything. Moves, promised files and drags from the host desktop are outside this first version.

Run `./lumen drag-test` to exercise GTK transfers in both directions, drops within Controls, insertion into Editor, cancellation and rejected offers with XWayland disabled.

This backend is experimental. Complex input methods, fractional scaling and pointerless sessions still need work. The standalone app launchers use the packaged X11 backend.

## Lumen Store

In the nested demo, open **All Apps → Store**, then open **Files → Assets**. Move Files to one side and drag **Fieldwork.deb** into Store. This documentation-only package contains a sample journal. Store shows its metadata, contents and APT dependency preview. Dropping a package never installs it. Open the preview to inspect dependency changes. **Done** returns to the package.

[![Store showing the package received from Files and the APT simulation](docs/screenshots/native-package.png)](docs/screenshots/native-package.png)

The disposable demo uses the cached Debian catalog. Personal sessions can fetch screenshots over HTTPS. Run `./lumen store` from X11 or XWayland for the standalone preview with live images from [Debian Screenshots](https://screenshots.debian.net/). Search for GIMP and select a screenshot to enlarge it.

| Discover | Package details |
| --- | --- |
| [![Discover Debian software](docs/screenshots/store.png)](docs/screenshots/store.png) | [![GIMP with Debian screenshots](docs/screenshots/store-detail.png)](docs/screenshots/store-detail.png) |

In the installed desktop, **Store changes the real Debian system** after confirmation and administrator authentication. Only use packages and repositories you trust. Open **Firmware** (**Ctrl+U**) for optional device firmware updates via Debian’s `fwupd` (LVFS) service, with guided one-click `fwupd` installation when absent and explicit device/version/power/reboot review before applying updates. Nested demos and Preview show simulations. `./lumen store-sandbox` runs transactions in a disposable rootless Podman container. See [Store setup and verification](store/README.md).

## Offline Mail demo

Run `./lumen mail` to open standalone `LumenMail` offline with ten fictional messages in local mbox folders (`Inbox`, `Drafts`, `Sent`, `Trash`, `Archive`, `Projects` and `Receipts`). No credentials or legacy `gnumail.app` packages are needed, and mailbox and preference changes disappear when you quit.

Run `./lumen mail-test` to check selection, reading pane updates, starring, search, folder navigation, Reading Settings and Compose in light and dark mode under Xvfb. Screenshots are saved in `build/mail/results/`.

## PikoPixel with Lumen

Launch `./lumen piko-demo` to edit the original Afterglow landscape, or `./lumen piko` to start the editor normally. Save your work in **/Documents** inside the application to keep it in this workspace. The demo creates Afterglow.png only if it is missing. PikoPixel imports PNGs as editable documents. Use its native format to keep separate layers. Preferences and files elsewhere inside the container are temporary.

The first build uses curl, sha256sum, tar and rootless Podman. The demo and test also use Python 3. [PikoPixel 1.0 BETA10c](https://twilightedge.com/mac/pikopixel/) ships one source tree with Xcode and GNUstep targets. The launcher verifies the [developer’s SHA-256](https://twilightedge.com/mac/pikopixel/history.html) and builds the unmodified GNUstep target. The extracted source and AGPL license remain under `build/piko/source`. Runtime networking is disabled. The editor gets read-only access to the app and theme bundles, X11 access and writable access to the workspace Documents folder.

The launch defaults select Lumen, in-window menus and a grid-free canvas. Use the Canvas and Panel menus to restore the grid and tool tips. Lumen styles standard controls. PikoPixel supplies its own tool icons, canvas and floating palettes.

Run `./lumen piko-test` to open an isolated copy in Xvfb, verify that Lumen is loaded, draw a stroke and compare the full document window before and after Ctrl+Z. Captures and logs go to `build/piko`. GNUstep can log transient text layout warnings during launch and window warnings under Xvfb.

## Vienna experiment

See [Vienna on GNUstep](vienna/README.md) for the pinned upstream build attempt, Swift compiler probes and executable RSS and Atom tests. Run `./vienna/run.sh` to reproduce the experiment.

## Run the gallery

From this directory, run `./lumen` in an X11 or XWayland session. The first launch builds the development image if necessary. The initial 1080 × 716 layout narrows to a single pane. Use **All controls** to return to the list in a narrow window. Close the window to quit.

- `./lumen build` builds the two bundles without opening a window.
- `./lumen kit-test` checks the [LumenKit headers](kit/README.md), icon geometry, layout, form behavior, reader navigation, activity ownership and generated tokens.
- `bash desktop/accessibility-test` checks the AT-SPI bridge with Orca in a disposable Wayland session. It covers Calculator, Editor, Files, progress counts, password privacy and [accessible lists, grids and tables](desktop/accessibility-collections.md).
- `./lumen test` includes the kit checks and runs a separate theme-loading probe and the interactive gallery under Xvfb. Screenshots, logs and a contact sheet named `pages.png` go into `build/`. The headless backend may log window decoration offset warnings because Xvfb has no window manager.
- `./lumen clean` removes generated files in `build/`. Close the app before cleaning.

The launcher mounts this directory read/write. Interactive mode also shares the X socket and reads the session authority file, so run only trusted code. The running container has networking disabled. No GNUstep defaults are installed on the host. The container image remains cached as `localhost/lumen-dev`.

If GNUstep GUI 0.32 with Cairo, gnustep-config, GCC Objective-C, Make, Inter and ImageMagick are installed locally, use `make run`. Testing also needs Xvfb, xauth and xdotool.

## Explore

Use the bottom-left switch to compare stock GNUstep and Lumen. Switching themes, navigating or pressing Reset recreates the current examples. Entered text and selections are temporary. File panels demonstrate choosing a path only. No document is read or written.

| Page | Examples |
| --- | --- |
| Overview | Try both actions, edit the name, drag the volume slider and step the copy count |
| Buttons | Push, toggle, image and disabled buttons, switches, checkboxes, radio matrix |
| Text input | Search, combo, plain, secure, token, read-only, placeholder and disabled fields, scrollable text view |
| Selection | Segments, grouped radios, checkboxes, pop-up and pull-down menus, color wells, date and path controls |
| Indicators | Capacity, rating, activity, progress, steppers and linear, vertical, ticked and circular sliders |
| Data views | Table, expandable outline, scroll views and column browser |
| Containers | Tabs, box, image view and draggable split view |
| Panels | Alert, open, save, color, font and about panels |
| Drag & drop | Local file and plain text samples, live drop target and received data |
| Forms | Calculate reading time, fix a validation error and try compact width or 200% text |
| Reader | Move between a collection and text by pointer or keyboard, then try right-to-left layout |
| Sheets | Edit a sample invitation, start a discard and press Escape to keep your edits |
| Colors | Compare resolved palettes and contrast, then click a swatch to copy its hex value |
| Motion | Replay switch, release, pane and sheet responses. Slow the plot to one fifth speed or drag its time slider |

## Use the theme elsewhere

The theme is a compiled bundle. Build against the destination runtime and keep the entire `build/Lumen.theme` directory together. Launch a compatible GNUstep executable with the additional arguments `-GSTheme "$PWD/build/Lumen.theme"` from this directory. The test probe exercises that path without linking to Gallery. The gallery itself looks for the theme next to `Gallery.app`.

The reusable renderer and system colors live in `theme/Lumen.m`. The theme generates checkbox, radio and pop-up artwork through `theme/images.sh`. The gallery uses LumenKit surfaces, layout, motion and typography. Its examples use standard controls wherever possible. Applications with custom drawing retain their own appearance. Some specialized controls and panels use stock rendering. The date and token examples reflect GNUstep 0.32's limited implementations. Window frames come from the host desktop.

The gallery focuses on common controls. Specialized views such as collection, media, OpenGL, ruler and print views are outside the current gallery. The automated tests cover page navigation, loading and switching themes, basic interaction and reset. Inspect individual panel workflows manually.

## Try independent apps

Run `./lumen edenmath` or `./lumen agenda` to launch the Debian builds of EdenMath and SimpleAgenda with Lumen. The first run builds the optional image from `Containerfile.apps`. These apps run unchanged with a process-local theme argument. Only the theme bundle, X socket and display credentials are mounted for interactive use. **Documents and settings inside these disposable containers disappear on exit.**

Run `./lumen compare` to generate matching stock (left) and Lumen (right) screenshots in `build/apps/`. The script clicks through 7 × 6 and switches to the week tab. It checks for visible changes. Inspect the resulting images to verify values and layout. The script assumes English window titles and Debian's default control positions. Package versions and logs are saved alongside the captures.

SimpleAgenda can show a clipped weekday at its default width with either theme. The isolated image has no desktop D-Bus session or spell server. The comparison covers local UI behavior only.


## Source and licensing

The app builds fetch upstream software separately. Upstream projects retain their respective licenses. The original shell and app integrations use [GPL-2.0-or-later](LICENSES/GPL-2.0-or-later.txt). The reusable theme and LumenKit use [LGPL-2.1-or-later](LICENSES/LGPL-2.1-or-later.txt). See the [license scope](LICENSE) and [upstream inventory](LICENSING.md).
