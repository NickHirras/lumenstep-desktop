# File History, Backup Drives and System Restore

Part of the [LumenStep HIG](README.md). **Every installed LumenStep computer keeps your files and your system easy to turn back.** Put time travel inside the folder and document you already have open. Keep saved copies of the system separate from your own files, and say plainly what survives a mistake versus a broken drive.

Imagine editing a spreadsheet all week, deleting an old folder on Tuesday, and noticing on Friday that you need one page back. Open that folder in Files, press **Ctrl+Y**, jump straight to the last time the folder changed, preview Tuesday's copy with **Space**, and click **Restore**. Your spreadsheet returns immediately without downgrading your apps or touching anything else in the folder.

The Live ISO is the only installation path for LumenStep, so every installed computer uses this drive layout from day one. When an app runs in a preview session, a nested workspace, or a folder without local history, it says so in one plain sentence and leaves document history and external backups intact.

[Two timelines, two places](#two-timelines-two-places) · [File History in Files](#file-history-in-files) · [Document Version History](#document-version-history) · [Backups & Restore settings](#backups-and-restore-settings) · [System Restore, apps and Live ISO](#system-restore-apps-and-live-iso) · [Acceptance](#acceptance)

## Two timelines, two places

Keep personal files and system files on separate timelines, and keep copies on this computer distinct from copies on another drive.

| Safety net | What it covers | What it protects against | Where you reach it |
| --- | --- | --- | --- |
| **File History** (*On this computer*) | Your personal files and folders in Home | Accidental edits, overwrites, and deletions past Trash | **Files** (`Ctrl+Y`), **File → Version History** in apps, **System Settings → Backups & Restore** |
| **Backup Drive** (*Off this computer*) | Incremental encrypted copies of your File History on a removable drive | Drive failure, loss, theft, or moving to a replacement computer | **System Settings → Backups & Restore**, **Files** History bar when plugged in, **Install LumenStep** |
| **Cloud Backup** (*Optional, off-site*) | Opt-in encrypted, chunked copies of selected personal folders in Google Drive | Fire, theft, or losing both the computer and backup drive | **System Settings → Backups & Restore** (where Google Drive is available) |
| **Saved Copies of the System** (*On this computer*) | Apps, updates, drivers, and system-wide settings | Bad updates, broken settings, or a desktop that will not start | **Restore LumenStep**, **Store → Updates**, and the startup menu |

* **Never mix timelines.** Restoring Tuesday's document never rolls back an app update or kernel. Rolling back the system in **Restore LumenStep** never overwrites anyone's Home folder.
* **Tell the truth about what local copies cover.** Local **File History** protects against mistakes, not a broken or lost computer. Whenever no **Backup Drive** is paired, **Backups & Restore** says so plainly in one sentence beside **Set Up Backup Drive…**.
* **Exclude temporary weight by structure.** Keep caches, Trash, container images, downloaded local AI models, and virtual machine disk images outside local File History snapshots automatically so hourly history stays instant and never pins deleted temporary gigabytes.
* **Keep local history private and prompt-free.** Store each account's local File History inside that account's own private area (`0700`). Apps read earlier versions with normal file permissions and no administrator password prompt. One account can never browse another account's history.
* **Retention and free-space floor.** Keep **hourly** copies for **24 hours** (`recovery.localHourlyHours`), **daily** copies for **30 days** (`recovery.localDailyDays`), and named manual milestones until removed. When free space drops below **20%** (`recovery.freeSpaceFloor`), thin the oldest automatic copies first before touching manual milestones. Never silently drop a manual milestone.

### Plain-language vocabulary

People recognize what a copy protects and when it was taken. **Never show storage-engine, tool, or package names in user-facing screens.** Log technical details to the session log instead.

| Use this phrase | Never show in the UI |
| --- | --- |
| **File History** / **earlier versions** | Btrfs, snapper, subvolume, `@home`, `@snapshots` |
| **Saved copies of the system** / **Restore LumenStep** | `@rootfs`, rollback target, grub-btrfs, Btrfs Assistant |
| **Backup drive** / **Lock backup drive with a password** | LUKS, LUKS2, cryptsetup, `btrfs send`, `btrfs receive` |
| **Instant copy** | reflink, `FICLONE`, copy-on-write clone |
| **Saved history (reclaimable)** | qgroup, exclusive bytes, extent share |
| **Cloud backup** | rclone, FUSE mount, chunk store |
| **Drive health check** | `btrfs scrub`, csum errors |

**Rejected** — A standalone sysadmin spreadsheet of numbered snapshot rows (`@snapshots/42`) forces people to guess which number holds their document and leaves personal files exposed when a bad update is rolled back.

## File History in Files

**Open time travel inside the folder you are already looking at.** Do not open a separate dashboard window, replace the screen with a decorative animation, or clear the user's tab, view mode, sort order, or search query.

* **Entry points.** Provide a toolbar **History** toggle (`LMIconHistory`), **View → Browse File History** (**Ctrl+Y**), a folder context-menu item **Browse Earlier Versions…**, and `lumen-files --history [PATH]` (which also backs a searchable **File History** launcher entry). Opening History from a folder keeps List, Grid, and Miller Columns usable immediately.
* **The History bar (`size.historyBar` = `44`).** Reveal a single quiet `44`-unit bar directly beneath the toolbar using `spatialDefault` (`0 ms` under Reduce Motion). Keep the folder list stationary after reveal where space allows, and never shift selection or scroll position when scrubbing milestones. Show:
  * **Now** plus newest-first milestone pills (`20m ago`, `Today, 9:00 AM`, `Yesterday`, `Tue Dec 23`, `Before Assistant edit`), rendered with tabular numerals (`LMDrawTabularString`) so switching milestones causes **0.0** width jitter.
  * **← Earlier** and **Later →** step buttons that stay bound to the keyboard and screen readers.
  * **Changed Here** toggle (enabled by default when stepping): dim milestones where the open folder's contents did not change and step directly to milestones that actually edited, added, renamed, or removed an item here.
  * **Show Removed** toggle: show items that existed in earlier versions of this folder and are missing in **Now**, labelled inline with `Removed <when>` metadata so people never have to hunt tick by tick for a deleted file.
  * **Source label** in the footer: `Read-only · <When> · On this computer` for local history, or `Read-only · <When> · On “<Drive>”` when browsing a connected Backup Drive.
* **Non-blocking reads.** Follow [Never wait for a disk](workflows.md#never-wait-for-a-disk). Discover snapshots, check folder changes, and read historical previews off the main thread via `LMDisk`. Even a spun-down USB backup drive never stalls the run loop, and `Escape` exits History or returns immediately.
* **Read-only browsing and preview.** Disable mutating commands in place (New Folder, Rename, Move to Trash, Cut, Paste into the snapshot). Keep **Space** Quick Look, **Copy** (**Ctrl+C**), drag-out into another tab or folder, Search, Inspector, and **Compare with Current…** (opening `LMComparison` for text, Markdown, and source files) active.
* **Restore (`LMSplitButton`).** Offer one primary **Restore** (or **Restore Selected**) split button in the toolbar, with menu choices **Restore to Current Folder**, **Restore a Copy**, and **Restore to Folder…**.
  * When the destination name is free, clone the historical file or folder immediately using an instant copy where the volume supports it (falling back cleanly to atomic staged copy), return to **Now** with the restored items selected, show one 4-second zero-shift toast, and arm **Edit → Undo Restore** (**Ctrl+Z**).
  * When a file or folder already occupies that name, follow [Collisions and moves](workflows.md#collisions-and-moves): open an `LMReview` sheet defaulting to **Keep Both** (e.g., `Budget (Dec 27).ods`), with **Replace** capturing the displaced item first so **Edit → Undo Replace** recovers it too.
* **Instant Duplicate in normal browsing.** Outside History mode, **Duplicate** (**Ctrl+Shift+D**) and same-volume copies attempt instant file cloning before reading and rewriting bytes, keeping the same atomic staging, symlink safety, and Undo contract.

**Acceptance.** Open a folder in **Files** containing a live file, a modified text document, and a file deleted in an earlier milestone. Press **Ctrl+Y**: the `44`-unit History bar appears in Light and Dark modes and at `320` logical units wide without overlap or clipped controls. Toggle **Changed Here** and step with **← Earlier**: unchanged milestones are skipped. Toggle **Show Removed**: the deleted file appears with its removal time. Press **Space** for Quick Look, open **Compare with Current…** on the modified text file, then **Restore** the deleted file (verifying return to **Now**, selection, toast, and **Ctrl+Z** undo). Restore the modified file over its live name and verify the collision sheet defaults to **Keep Both**, then repeat with **Replace** and undo with **Ctrl+Z**. Repeat under Reduce Motion verifying `0 ms` bar settlement.

**Rejected** — Opening a full-screen 3D animation disorients keyboard users and breaks side-by-side comparison. Making Restore silently overwrite a newer document violates [Protect the work](safety.md).

## Document Version History

Extend [Version history](safety.md#version-history) so **File → Version History** shows one continuous timeline whether edits happened inside the app, in Terminal, in another editor, or through Assistant.

* **Unified timeline (`LMVersions`).** Combine app-captured 15-minute save milestones with local File History snapshots of the same canonical path. Skip missing files and symlinks (`O_NOFOLLOW`). Coalesce consecutive entries with identical byte size and content digest so unchanged hourly snapshots never clutter the list. Label each origin plainly (`Before Save`, `Before Auto Save`, `File History · Saved automatically`, `Before Assistant edit`).
* **Secondary-click the window title.** In native document windows, secondary-clicking the document name in the header opens a document menu containing **Version History…**, **Save a Copy…**, and **Reveal in Files**, reusing the same File commands and validation.
* **Editor (`LumenEditor`).** Reads the unified timeline for the open document so edits made outside Editor appear automatically beside in-app saves, opening `LMComparison` with **Copy**, **Save a Copy…**, and **Restore This Version** (one Undo step, never overwriting silently).
* **Preview (`LumenPreview`).** Preserves previous durable bytes before markup or annotation saves and opens **File → Version History** (**Ctrl+Alt+H**) as an in-window read-only visual comparison: **Current** beside the selected historical PDF or image with synchronized page and zoom (stepping down to a labeled segmented switch below `680` units), **Save a Copy…**, and **Restore This Version** as a new undoable revision (**Ctrl+Z**).
* **Notes (`LumenNotes`).** Continues using `LMVersions` under the same contract; local File History complements note checkpoints when notes live in Home.

**Acceptance.** Edit a text file in **Editor**, save once, modify it externally while creating a File History snapshot, and leave a third unchanged hourly snapshot. Open **File → Version History** (and again by secondary-clicking the header title): the unchanged snapshot is deduplicated, the external snapshot appears with its File History label, previewing changes nothing on disk, and restoring captures the working copy with **Ctrl+Z** undo. In **Preview**, save an annotated copy of a PDF or image, add a File History snapshot, open **File → Version History**, verify synchronized page/zoom comparison in wide and `< 680` compact views, restore, and undo with **Ctrl+Z**.

**Rejected** — Showing 24 identical hourly entries for an untouched note buries the single edit someone wants to recover.

## Backups and Restore settings

Place all backup and history controls in **System Settings → Backups & Restore** (under **System**, searchable by *backup*, *restore*, *history*, *Time Machine*, *recovery*, and *snapshots*). Use four grouped `LMPreferences` plates following [What a row says](controls.md#what-a-row-says):

1. **File History** (*On this computer*):
   * **Keep file history on this computer** switch (on by default on supported drives), with a quiet zero-shift note directly beneath the row reporting cadence, oldest/latest times, snapshot count, and space used (e.g., `Hourly for 24 hours, daily for 30 days · 18 snapshots · Using 2.8 GB`).
   * **Browse File History…** opens **Files** directly in History mode on Home.
   * **Save Milestone…** opens an `LMFormSheet` to label a manual milestone (kept until explicitly deleted or freed).
   * On volumes without local snapshot support (such as previews or unsupported setups), state so in one calm sentence beneath the switch without naming storage engines or offering broken buttons.
2. **Backup Drive** (*Off this computer*):
   * When unpaired, explain plainly that local history protects against mistakes, not a broken or lost computer, and offer **Set Up Backup Drive…**.
   * **Two-step removable-only setup:** Follow [Format a drive](workflows.md#format-a-drive). Offer only removable drives (never an internal drive or the drive LumenStep runs from). Step 1 (`LMFormSheet`) chooses the drive, backup name, and **Lock backup drive with a password** (checked by default, explaining that the password is kept with the saved passwords for automatic plug-in backups). Step 2 (`LMReview`) names the drive, volumes lost, and encryption choice, with **Cancel** holding initial focus and Return, and trailing red **Erase and Set Up Backup**. Revalidate drive identity after confirmation and before writing.
   * When paired, render one card (`noteInside`) showing drive name, lock/encryption badge, tabular space bar, last successful backup time (and automatic plug-in backup status), and actions **Back Up Now**, **Browse Backup…** (opens **Files** History on that drive), and **Forget Drive…** (unpairs without erasing the drive).
   * **Plug-and-forget automatic backups:** Listen on the system device manager for the paired drive’s outer volume identifier so plugging it in runs an incremental backup automatically after a brief debounce, keep an hourly connected-only sync while it remains attached (plus `backup-run --if-connected` on the hourly system timer for unencrypted or unlocked drives), unlock encrypted drives silently from the Login keyring (`org.lumenstep.Backups`, never prompting on background reads), and unmount/lock cleanly when finished. If a saved keyring password is rejected, drop it and post one calm **Unlock backup drive** notice instead of retrying. During setup or **Back Up Now**, publish measurable progress and **Cancel** to [Activities](README.md#activities) and the top-panel **Live Update Pill** (`LMActivity`). Pause automatic backups automatically while **Battery Saver** is active and resume automatically when Battery Saver turns off while still plugged in. If a paired Backup Drive is already unplugged at login and has gone unconnected for **14 days** (`recovery.backupReminderDays`), check `history.json` asynchronously after sign-in and post one calm notification-history reminder without requiring System Settings to be opened or repeating daily chimes.
   * On volumes without local snapshot support (such as previews or unsupported setups), state so in one calm sentence beneath the switch without naming storage engines or offering broken buttons.
3. **Space and Excluded Folders**:
   * Editable list of user-excluded folders inside Home (**Add Folder…**, **Remove**), plus a muted caption naming automatic exclusions (**Caches**, **Trash**, **Containers**, **Downloaded AI models**, **Virtual machines**).
   * **Free Up Space…** opens an `LMReview` sheet showing exact reclaimable space for **Keep Past 24 Hours** and **Keep Past 7 Days** while preserving manual milestones, defaulting to **Cancel**.
4. **System Restore and Drive Health**:
   * **Open Restore LumenStep…** opens **Restore LumenStep** to roll back apps and system-wide settings.
   * Quiet drive health line showing the latest monthly integrity verification when healthy (e.g., `Drive integrity verified Dec 28`), staying silent when clean and posting one **Needs attention** notification only if unreadable or damaged blocks are detected.

**Storage visibility in System Settings → About.** When local File History uses measurable space (`> 0`), include a distinct **Saved history** segment labelled reclaimable in the **About** storage bar so people immediately know where space went and that it can be freed in **Backups & Restore**.

**Deleted files still open.** A file that was deleted while an app has it open keeps its room on the disk until the app quits, and no folder shows it. When this account's apps hold 100 MB or more that way, the same bar gets a muted segment and one line under it, however many apps there are: **Deleted files still open · 4.1 GB, freed when Google Chrome quits**. Name the app as its launcher does, or the process where no installed app is known for it, when quitting it alone frees more than half, and say **freed when apps quit** otherwise. With more than one holder the line is a [disclosure](controls.md#standard-controls) (`LMDisclosureRow`) that opens in place, never a link or a sheet: there is nothing to answer. From the leading edge it has the dot of its part of the bar, the chevron, **Deleted files still open**, the quiet words about when the room comes back and, at the far edge, the amount. Where they do not all fit, the quiet words give way and the tooltip keeps the sentence. Opened, it lists each app with what quitting it alone would free, largest first, names under the label and amounts in a column of tabular numerals at the far edge. Apps under a hundredth of the whole are one quiet row, **Other apps**, and what more than one app holds is the last, **Held by more than one app**, so the rows add up to the figure in the line and no row promises room that quitting one app does not return. It stays open or folded as the person left it while Settings is open. Say nothing below 100 MB, never count a file in memory, and offer no button that quits: quitting is the person's choice, and **Details** in Activity Monitor says what each process holds. *Acceptance:* with five made-up holders of 18 GB and saved history present, the bar shows both segments and both lines in light, dark and at 200% text, and **Copy** includes the line and its rows. A click on the line opens the list under it and another folds it, Space and Return do the same with the keyboard on the line, and the card grows and shrinks with it. At 200% text the line keeps its label and its amount whole. With one holder the line is plain words, and with 5 MB held nothing is added.

**Zero idle wakeups.** Load the Backups settings backend lazily when opened (never eagerly at shell startup). Drive health checks and hourly local history run via system timers outside the shell process so the shell remains at `0.0` extra idle wakeups.

### Optional Encrypted Cloud Backup (Google Drive)

Treat Google Drive as an **optional, later off-site enhancement** that supplements—and never replaces—a physical encrypted Backup Drive:

* **Why not raw disk streams.** Free Google Drive tiers share **15 GB** across Gmail, Photos, and Drive. Raw whole-home or full-system snapshot streams would fill the account, bounce incoming mail, and require uploading gigabytes over metered links.
* **Availability rule.** Offer **Cloud Backup** only when Google Drive is enabled and available in **Online Accounts** (never show a disabled row on builds without Drive registration, matching [What a row says](controls.md#what-a-row-says)).
* **Contract when enabled.**
  * Client-side encrypted and chunked before upload so Google stores opaque encrypted blocks only, with a user-held recovery passphrase/key (never trusting plaintext remote folders).
  * Scoped to selected personal document folders (`~/Documents` by default) rather than system snapshots, caches, AI models, or VM disks.
  * Strict **2 GB Gmail quota safety reserve**: pause uploads and post one plain notice if free Drive space drops to or below `2 GB` so email never stops arriving.
  * Pause automatically on metered connections and **Battery Saver**. Show the same honest split (`On this computer` vs `Backup drive` vs `Cloud backup`) inside **Backups & Restore** without altering the local File History or USB Backup Drive data format.

**Acceptance.** Open **System Settings → Backups & Restore** in Light, Dark, `200%` text, and `320`-unit compact width: all four plates wrap cleanly with zero horizontal overflow, zero service/package names in any string, zero layout shift when toggling File History or refreshing status. Run **Set Up Backup Drive…** against a disposable removable drive fixture: internal drives never appear, **Lock backup drive with a password** starts checked, **Cancel** holds initial focus and Return on the destructive review, and completing setup displays the paired card and **Back Up Now** progress. Check **System Settings → About**: **Saved history** appears with reclaimable size. Confirm `desktop/shell-budget-test` passes with zero extra startup imports or wakeups.

**Rejected** — Showing cron schedules, retention math sliders, or raw UUIDs in **Backups & Restore** intimidates everyday users. Treating Google Drive as a drop-in replacement for a whole-computer backup drive risks silently filling Gmail's quota and leaving system settings unrecoverable.

## System Restore, apps and Live ISO

* **Restore LumenStep (`LumenRestore`).** Replace generic `"Before an update"` rows with plain-language package summaries recorded before package operations (for example, `Before updating Firefox and 4 packages` or `Before removing Chess`). Keep the existing fallback label when no summary is available. On the confirmation page, provide an expandable `LMDisclosureRow` labelled **Apps and packages changed since this copy** listing added, updated, and removed items before the user approves **Restore**.
* **Store (`LumenStore`).** After completing an update run on a computer with saved copies turned on, show a calm inline receipt (`Saved copy created before update`) beside an **Open Restore LumenStep…** button so recovering from a bad update is one click away.
* **Assistant (`LumenAssistant`).** Before agent turns modify files in an attached folder, prefer instant file cloning (`FICLONE`) on copy-on-write storage so large files checkpoint in milliseconds at zero extra disk cost while keeping every existing symlink (`O_NOFOLLOW`), permission (`0600`), credential-shield, and revert-conflict safety check intact. Surface Assistant milestones in File History with the label `Before Assistant edit`.
* **Virtual Machines.** Keep live guest disk images in an excluded folder/subvolume so continuous guest writes do not bloat hourly File History, while continuing to use instant file cloning for restore points and computer clones.
* **Install LumenStep (Live ISO).** Detect an attached LumenStep Backup Drive during setup probe and surface its name and last backup time safely (without mounting or writing anything before confirmation) so a fresh computer can restore personal files from a Backup Drive as part of setup.
* **Lumen console (`lumen backups`).** Expose `lumen backups [status|list [PATH]|save [LABEL]|open]` using the same helper and plain-language labels as **Files** and **System Settings**. (`/history` stays reserved for session command history inside the interactive console.)

**Acceptance.** Record an update summary before a synthetic package change and open **Restore LumenStep**: the row shows the plain package summary and the confirmation page expands **Apps and packages changed since this copy** cleanly by pointer and keyboard. Complete an update in **Store**: verify the receipt and **Open Restore LumenStep…** action appear only when system copies are available. Run an Assistant turn checkpoint on copy-on-write storage (and fallback storage): verify pre-turn files stay owner-only (`0600`), shielded credentials are never copied, and reverting restores modified files cleanly. Run `lumen backups status` and `lumen backups save "Before migration"` in a fixture environment and verify the milestone appears in **Files** History.

**Rejected** — Requiring root prompts to browse your own hourly files, exposing raw package manager logs directly in **Restore LumenStep**, or letting VM disk writes blow through local File History space every hour.

## Acceptance

| Exercise | Pass condition |
| --- | --- |
| Scrub a folder in **Files** (`Ctrl+Y`) with unchanged milestones and deleted items | `Changed Here` skips unchanged milestones; `Show Removed` reveals deleted files; Quick Look and `LMComparison` work without stalls; footer marks read-only source |
| Restore a missing file, then restore a modified file over **Now** | Free name restores in one click with selection, toast, and `Ctrl+Z` undo; collision defaults to **Keep Both**, and **Replace** preserves the displaced file for `Ctrl+Z` undo |
| Edit a file in **Editor** and **Preview**, add an external File History snapshot and an identical hourly snapshot | `File → Version History` deduplicates the identical snapshot, shows the external edit, works from the header title menu, and restores with `Ctrl+Z` undo (including `< 680` compact view in Preview) |
| Inspect **System Settings → Backups & Restore** and **About** | Four grouped plates render at Light, Dark, `200%` text, and `320` units; zero service/package names; `Set Up Backup Drive…` excludes internal drives and defaults review to **Cancel**; **About** shows **Saved history** reclaimable space |
| Open **Restore LumenStep** after an update and check **Store** | Human package summary appears in the list; `LMDisclosureRow` expands changed packages; **Store** shows the pre-update copy receipt when available |
| Run idle shell budget and static guards | `shell-budget-test`, `test_service_names.py`, `test_program_names.py`, `test_packaged_modules.py`, `test_selector_compare.py`, and `test_launcher_help.py` all pass |
