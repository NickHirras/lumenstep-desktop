# Shared workflows

Part of the [LumenStep HIG](README.md). Use the same rules for an ordinary file copy, a long render and a queued invitation. Keep [controls](controls.md) consistent across apps. Apply [sheets and feedback](README.md#3-dialogs-and-feedback) at the smallest scope that can handle the decision.

[Jobs](#jobs-and-partial-completion) · [Review](#review-a-changing-target) · [File commands](#open-save-and-export) · [Conflicts](#collisions-and-moves) · [Archives](#archives) · [Print](#print) · [Accounts](#accounts-and-permissions) · [Delivery](#outbox-and-delivery) · [Project inputs](#project-inputs) · [Setup flows](#setup-flows) · [Device continuity](#continue-on-another-device)

Follow [Protect the work](safety.md) for Undo, Trash, version history and offline changes. A notification can offer a shortcut to recovery. The owning app keeps the recovery command available.

## Jobs and partial completion

**Always tell the user which part succeeded.** Save, transfer, delivery and cleanup have separate outcomes. “Event saved. One of two invitations sent.” is a useful result. “Something went wrong” is insufficient.

* Capture the authorized scope, source revision, destination, recipients and a stable operation ID before starting. Use one ID per item or delivery within the job. Record transitions durably for recoverable work. Keep secrets out of the record. A repeated click or late callback cannot submit another copy.
* Provide **Window → Activity** for apps with background work. Open one modeless list per app. Group by operation with active and blocked work above completed work. Put progress and the next action at the source too. Show completed, skipped, failed, pending and unknown counts. Use the [shared loading and progress indicators](controls.md#loading-and-progress-indicators): `LMLoadingIndicator` for short unquantified lookups and `LMProgress` (linear or circular) for measurable or sustained jobs. Show running items within pending. Each item belongs to one count. Expose totals, states and item reasons to assistive technology.
* **Cancel** stops pending work and requests cancellation of running items. Keep the row at Canceling until the worker responds. Report canceled items under skipped with the reason. Retain completed results. If the outcome cannot be established, record it as unknown. Closing Activity only closes the view.
* Apply the shared [retry budget and service limits](safety.md#respect-the-service) before dispatch. **Retry Failed** operates only on confirmed failures with unchanged inputs. Check the target again. Reconcile uncertain outcomes with the provider or local evidence before offering a separate explicit retry that names the duplication risk. Never include unknowns in bulk retry. If the operation left a partial result, show which step remains. Never repeat a completed step.
* Closing the source view leaves accepted background work in Activity and [desktop Activities](README.md#activities). Apply [Purposeful Lifetime](README.md#purposeful-lifetime) after every close and job transition. Before exit pause recoverable local jobs at a verified checkpoint. Review potential loss once through the app for Quit or the [session blocker review](README.md#sign-in-lock-and-leave) for logout. Restore the status and offer Resume. A restored desktop never starts a job on its own.

**Registration and recovery.** Register through LumenKit when the user starts work that can outlive its window. Bind the operation ID to the session, verified app and live owner. Supply a safe label, state, optional completed and total units, supported commands and a return target. The worker owns the result. The source, Activity, dock and shell use the same state. Revalidate owner, operation and command before dispatch. Accept cancellation once.

On panel restart republish the live set by ID without restarting work. On worker loss withdraw stale controls and reconcile uncertain outcomes before retry. If no control path survives closing the last window, retain a modeless Activity window for the work. Keep Stop reachable for recording. Never leave a capture running invisibly.

**Scope.** Default to the selected objects. When a command can extend to a series, new recipients or a larger set, show scope and consequence together before committing. For a repeating appointment default to **This occurrence** each time. Expanding to the series requires an explicit action. Name the outward step **Send Update**. Do not ask again when the initiating control already showed this exact scope and effect.

**Rejected** — A single success flag for a batch loses the evidence needed to retry safely.

## Review a changing target

**The user approves the specific action they saw.** Freeze the target, input and consequences when opening the [review sheet](README.md#3-dialogs-and-feedback). Keep the owning view visible. Cancel and Escape leave the target untouched. A new row under the pointer, a clipboard update or a late callback cannot change what the primary button does.

**A read-only preview has one exit.** When a user asks to inspect a simulation and the session cannot apply it, label the scope **Preview only** and offer **Done**. Return, Escape and closing the owner dismiss the sheet. In the Store walkthrough, verify that each path returns to the same package with no authentication prompt or queued operation.

Recheck identity, permissions and effects at dispatch, including after authentication. Do this where the action is applied. A cosmetic change or a new CPU sample needs no question. If the target vanished, stop and explain. If the effects changed, show the differences and require a fresh decision. Never reinterpret an approval as permission to act on a replacement.

| Situation | Required behavior |
| --- | --- |
| Paste into a command session | Reject embedded escape and unsafe control bytes that could execute hidden sequences or escape paste mode. Send plain single-line, tab and multiline text directly by default using bracketed paste, without appending Return or logging the payload. Offer an optional **Confirm Multiline Paste** preference (off by default); when enabled, review pastes with line breaks (including a trailing return, never plain tabs alone) in a non-destructive sheet with **Paste** as the safe default (**Return**), **Always Paste** to turn the prompt off, and **Cancel** (**Escape**), naming only present tab or split context, spotlighting the destination split pane, freezing the reviewed payload and revalidating the live target at dispatch. |
| End a process | Show the process name, owner and PID. Bind the action to that process instance, including its start time. **Quit** requests orderly exit. Offer **Force Quit** separately with an explicit loss warning. Never escalate on a timeout. Recheck the instance even when sampling is paused. |
| Apply software changes | Inspection, search and dropping a package have no installation side effects. Review the destination system, package origin, versions and added or removed dependencies. Surface removals before approval. Distinguish an offline preview from a change to the installed system. Request system authorization only for the approved plan. A canceled prompt makes no changes. |

After dispatch, distinguish an accepted request from a verified result. If contact with a worker is lost, reconcile actual state before offering another attempt. Keep the next safe action in the owning view. Only offer Undo when the app can really reverse the change.

**Rejected** — A permanent “Don’t ask again” for an irreversible operation grants future actions a scope the user has never seen. Remember ordinary preferences separately.

## Open, save and export

Use one [file sheet](README.md#3-dialogs-and-feedback) for native file commands. A [portal-owned picker](README.md#frame-and-menu-ownership) replaces the sheet when required. Respect its grants and cancellation. Never layer two pickers. Keep the owner and draft intact until the command succeeds.

| File command | Contract |
| --- | --- |
| Open… · Ctrl+O | Show places, current path, contents, type filter and Open. Ctrl+L edits location. Return enters a folder or accepts a supported file. Make multiple selection explicit. Name the number of files on Open |
| Save · Ctrl+S | Write the current editable revision to its destination. First save opens Save As. Mark only that revision clean |
| Save As… · Ctrl+Shift+S | Start in the current folder or the last usable folder for this command. Select the suggested stem, leave the extension visible. Show name, destination and compatible formats. Successful completion rebinds the document to the new file |
| Save a Copy… | Write a separately editable copy. Keep the original path, undo history, dirty state and recovery draft |
| Export… | Create a derivative. Show format, destination, relevant options and what will be lost, such as layers or audio tracks. Preview the result and estimated size when known. Leave the original in exactly the same state as Save a Copy |

Keep the format and filename extension consistent. Ask for correction inline if the typed extension conflicts. Keep settings, selection and destination on failure. Stage output and verify it before atomic local replacement. If the destination cannot support safe replacement, offer a new name. Before replacing existing content, follow [version history](safety.md#version-history) and [irreversible replacement](safety.md#trash-and-permanent-loss) rules. Never damage a previous export to make room for a new one. Converting an untitled document into a derivative leaves it untitled.

## Collisions and moves

**File Cut marks a pending move.** Show a pending state on the source. Escape before Paste, clipboard replacement or ownership loss clears unused marks. Keep every source intact until its own move succeeds. When a destination cannot confirm a move, offer an explicitly labeled copy and leave the source alone. For a cross-volume move, verify and commit the destination, then remove only the unchanged source. If removal fails, say “Copied. Original remains.” Offer to retry removal after revalidation. Never recopy it.

For an unrelated existing destination, keep the current sheet and replace its body with the comparison. Show both paths, types, sizes and modification times. Default to **Keep Both**, preview the available numbered name and reserve it safely. Offer **Replace** only for compatible replaceable targets. Where replacement is irreversible, show the loss in this sheet and require explicit confirmation before proceeding. **Skip** omits one batch item. **Cancel** stops remaining work. Never replace a folder tree implicitly. A batch action must name the counted matching conflicts it covers. Never extend it to later conflicts or remember it for another job. A changed target invalidates the approval. Use the [separate source conflict rule](README.md#app-responsibilities) for an externally edited original.

## Archives

**Browse an archive like a folder, compress in one click and extract without cluttering the destination.** Non-technical users should never have to launch a separate archive utility or guess whether extracting an archive will scatter loose files across their folder.

* **Browse in place.** Opening a supported archive (`.zip`, `.tar`, `.tar.gz` / `.tgz`, `.tar.xz` / `.txz`, `.tar.bz2` / `.tbz2`, `.tar.zst` / `.tzst`, `.7z`, `.rar` and single-file `.gz` / `.xz` / `.bz2` / `.zst` streams) enters it directly in **Files** as a read-only container across List, Icons and Columns views, tabs, breadcrumbs, Back/Forward history, search, Inspector and **`Space` Quick Look** without writing unrequested files into user folders or executing anything. Synthesize implicit intermediate directories when an archive stores only nested file paths. Show the archive symbol in the location pill, mark the footer **Read-only archive**, disable mutating folder commands in place, and present a primary **`Extract All`** [split button](controls.md#split-buttons-and-connected-button-groups) (`LMSplitButton`) in the toolbar offering **Extract All Here**, **Extract to Folder…** and **Extract Selected**. Allow copying (`Ctrl+C`) and dragging individual files or folders directly out of a browsed archive into any writable folder.
* **Smart, atomic extraction.** Never scatter loose files ("tarbomb") or create redundant double-nested folders:
  * If an archive contains **a single top-level item** (one file or one folder, ignoring `__MACOSX` AppleDouble wrapper metadata when real payload entries exist), publish that item directly into the destination folder.
  * If an archive is empty or contains **multiple top-level items**, publish them together inside one clean folder named for the archive stem (stripping compound extensions such as `.tar.gz` as a unit).
  * Stage extraction in a private `0700` temporary directory on the destination filesystem. Reject path traversal (`..`, leading `/`, NUL bytes), symbolic links, hardlinks outside the staging root, device nodes, FIFOs and sockets; strip setuid/setgid/sticky bits while ensuring owner read/write access (`u+rw` on files, `u+rwx` on folders) so extracted trees remain manageable and trashable; enforce free-space (`statvfs`) and entry-count safety checks; clean up the staging directory completely on cancellation, corruption, password protection or failure; publish atomically with `RENAME_NOREPLACE` using the standard **Keep Both** collision review; and record one [Undo](safety.md#undo-and-redo) step (`Undo Extract`). When **`Extract All`** is invoked from inside a browsed archive whose parent folder is read-only, open **Extract to Folder…** pre-selected to a writable user folder rather than failing.
* **One-click Compress and Create Archive…** Offer **`Compress`** (creating a universally compatible `.zip` archive in one click next to the selection with safe unique naming and one `Undo Compress` step) alongside **`Create Archive…`** (an owner-bound [form sheet](controls.md#forms-and-records) with the archive stem pre-selected, plain-language format choices — **ZIP (`.zip`) — Compatible everywhere**, **TAR.GZ (`.tar.gz`) — Linux & macOS archive**, **TAR.XZ (`.tar.xz`) — Smaller size, slower**, **TAR.ZST (`.tar.zst`) — Fast high compression** and **7-Zip (`.7z`) — High compression** — synchronized filename extensions, and a destination folder choice). Report measurable progress and cancellation through **Window → Activity** and desktop [Activities](README.md#activities).

**Acceptance.** Select a folder and two files in **Files**, run one-click **Compress** (`Archive.zip`), undo and redo with `Ctrl+Z` / `Ctrl+Shift+Z`, then create `.tar.gz` and `.7z` archives via **Create Archive…** verifying extension synchronization and `Escape` cancellation. Double-click the archive to browse its hierarchy across List, Icons and Columns, preview an inner Markdown document and PNG image with `Space` Quick Look without writing into the parent folder, copy and drag one inner file out into another folder, then trigger **Extract All**: verify a multi-root archive extracts into `<Stem>/`, a single-folder archive extracts without `<Stem>/<Folder>/` double nesting, a name collision presents **Keep Both** without overwriting, and zip-slip (`../escape`), symlink-escape, password-protected and truncated archives fail cleanly with plain-language reasons and zero leftover files.

**Rejected** — Opening a separate utility window to inspect a `.zip` breaks spatial continuity, and dumping dozens of loose root entries directly into `~/Downloads` forces tedious manual cleanup.

## Print

**File → Print… · Ctrl+P** opens one owner-bound print sheet (`size.printSheet`, `760` max width, capped to owner width minus `32`) combining settings and a live paginated sheet preview—never a separate **Page Setup…** dialog or an app-wide modal blocking other windows. Use the [Print portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.Print.html) (`PreparePrint` and `Print`) when running inside a sandbox; never layer two print dialogs.

* **Two-column layout with live sheet preview.** At `560` units and wider (`size.printSplitMin`), place the settings column on the leading side and a live physical-sheet preview stage on the trailing side; below `560` down to `320` (`layout.compactMin`), stack preview and settings in a single scrollable body while keeping the footer actions (**Printers…** at the leading edge, **Cancel** and the safe primary action at the trailing edge) reachable.
* **First-class Save as PDF destination.** Always include **Save as PDF** in the **Destination** choice menu alongside discovered and saved CUPS printers (preferring the account's `~/.cups/lpoptions` default, then the system default, then ready printers, and defaulting to **Save as PDF** when no printer is available). Display plain-word printer states (**Default**, **Ready**, **Printing**, **Paused**, **Offline**, **Out of paper**) rather than raw IPP keywords. When **Save as PDF** is selected, change the primary verb from **Print** to **Save PDF…** and hide paper-only controls (**Copies**, **Collate**, **Two-sided**) instead of impersonating a hardware queue. When a chosen printer reports a warning or fault, show an inline status sentence beside a **Printers…** action opening [System Settings → Printers](README.md#printers).
* **Everyday controls first, progressive disclosure for paper details.** Keep high-frequency choices visible at rest:
  1. **Consequence & textual page summary** in tabular numerals (`"3 sheets · Pages 1–6 of 6 · US Letter · Portrait"` when duplex, `"4 sheets"` for 2 pages × 2 copies, or `"4 pages · PDF · A4"`), exposed directly as accessible text without depending on the visual preview.
  2. **Destination** (`LMChoice`).
  3. **Pages** (`LMSegments`: **All**, **Current** when viewing a specific page, and **Range** with an inline field such as `1–3, 5`). Validate ranges live on every edit; keep typed input intact, explain out-of-range or malformed syntax inline, and disable submission until valid.
  4. **Copies** (`1–999` stepper and editable field with tabular numerals, plus **Collate** when printing multiple copies of multiple pages).
  5. **Layout** (`LMSegments`: **Portrait** and **Landscape**), live-reflowing text, mail, article, schedule and contact documents and rotating/fitting fixed pages immediately.
  6. **More Options** disclosure (`LMIconChevronDown` turning 180° on `spatialFast`, `0 ms` under **Reduce motion**): **Paper size** (locale-aware **US Letter** or **A4** default, plus **US Legal**, **Tabloid**, **A5** and **4 × 6 in**), **Two-sided** (**Off**, **Long-edge**, **Short-edge**, enabled only when supported by the selected printer), **Color** (**Color** vs **Black & White**, reflected live in grayscale in the preview), **Scale** (**Fit to Page**, **Actual Size (100%)**, or custom `25%–200%`), and at most one concise domain option supplied by the app (such as **Formatted Markdown** vs **Source** in Editor, **Include annotations** in Preview, or **Selected Card** vs **Contact List** in Contacts).
* **Paper-accurate preview.** Render the live sheet preview on an opaque white paper surface at the exact target paper aspect ratio—never inheriting dark-mode window backgrounds onto printed paper—with **`‹` / `Page X of Y` / `›`** stepping through the **selected output pages** so range changes are immediately verifiable.
* **Frozen revision, spooler handshake and uncertain acknowledgement.** Capture an immutable snapshot of the printable revision so subsequent edits, tab switches or closing views cannot mutate queued output. Register spooling through `LMActivity` (preserving [Purposeful Lifetime](README.md#purposeful-lifetime) if the window closes during submission) and retain the queue reference in Activity. Acknowledge **Queued** (calm non-shifting toast `"Queued on <Printer>"`) once the spooler returns a job ID; reserve **Printed** for confirmed completion. The desktop follows the queued job from CUPS announcements in [Activities](README.md#activities) and [Needs attention](README.md#printers), so an app never posts its own system print notification. If contact with the print service is lost *after* transmitting job data so acceptance is uncertain, transition the sheet in place to an explicit review state offering **Check Queue** (opening [System Settings → Printers](README.md#printers)) as the safe default before permitting an explicit **Print Again** resubmission.

**Acceptance.** Open **File → Print…** (`Ctrl+P`) on a multi-page document in Light, Dark, `200%` text, RTL and `320`-unit compact layout while a second window stays interactive. Verify **Destination** lists fixture printers with plain-word status alongside **Save as PDF**, and that the textual summary reports exact tabular sheet and page counts through AT-SPI. Switch **Portrait** to **Landscape** and **Color** to **Black & White**, enter an invalid page range (`99`) verifying **Print** disables with an inline remedy while preserving input, then enter `1–2, 4` with `2` copies and **Long-edge** duplex verifying `"4 sheets"` (`2` sheets per copy × `2` copies) and preview navigation across the 3 selected pages. Save via **Save as PDF** and verify a multi-page vector `%PDF-` file is written atomically while leaving the original document clean/dirty state and undo history untouched. Submit to a printer and verify `"Queued on …"` feedback plus CUPS/fixture job options; inject a post-transmission lost acknowledgement and verify **Check Queue** is focused by default (`Return`), **Escape** or reopening submits nothing, and only an explicit **Print Again** resubmits (`0 ms` under **Reduce motion**).

**Rejected** — Separating **Page Setup…** from **Print…** forces two dialogs just to try Landscape. Hiding PDF export behind a corner **PDF** dropdown or a fake hardware driver obscures offline saving. Auto-retrying an unacknowledged spooler request can print duplicate copies silently.

## Accounts and permissions

Open **System Settings → Online Accounts** for shared account setup and repair. Keep authentication in its service. Carry the initiating app, account, object, revision, focus and pending operation across the handoff. On cancellation return to the work with its draft intact. On success recheck identity, permissions and source version. Refresh reads. Never switch accounts, send a message or commit a pending edit on the strength of sign-in alone. Follow [connected app isolation](../connected-apps.md).

**External links.** Open ordinary web links in the default browser without a chooser. For untrusted content that displays one destination but targets another, or invokes an unexpected external handler, use an owner-bound review sheet. Show the actual destination as selectable text, name the handler and default to Cancel. Escape restores the source link. Block unsupported or unsafe actions. Apply the same review to outbound links in messages and embedded documents.

**Site access.** Present a request in trusted app controls only for the active requesting document. Name the requesting origin, embedding site when different, and capability. Default to no grant. **Allow Once** ends with that document's use. Only an explicit remembered permission survives, scoped to site, embedding context, capability and profile, revocable in Settings. Private sessions never persist grants. Discard pending decisions on navigation, tab closure or loss of active context. Verify the same document again when an asynchronous result arrives. A service-owned picker remains authoritative. Show ongoing use and a keyboard-accessible Stop even after switching tabs.

## Outbox and delivery

| State | What may happen next |
| --- | --- |
| Draft | Local recovery only. Send applies to the visible revision, sending identity, attachments and recipients |
| Queued | Offline **Send When Online** authorizes one attempt for that frozen revision on reconnect during this session. Show Cancel in Outbox. Editing revokes the queued authorization |
| Sending | Prevent duplicate submission. Record which recipients have confirmed results. If interrupted after dispatch, treat unconfirmed results as unknown |
| Sent | Show success only for confirmed acceptance. Do not imply that a recipient read it |
| Failed | Keep the reason, Review and Retry Failed at the source. Leave successful recipients untouched |
| Delivery unknown | Offer Check Sent or the equivalent provider status. Never automatically repeat the operation |

After relaunch, keep unsent authorized work visibly paused in Outbox until **Resume Sending**. Never promote recovered drafts to the queue. Never resume an in-flight submission with an unknown outcome. If the provider cannot distinguish per-recipient results, report uncertainty for the unresolved set. Apply the same rules to invitation updates and chat posts.

**Rejected** — Treating reconnect as blanket permission to submit drafts makes a network change capable of sending work the user was still editing.

## Project inputs

Track each referenced asset by identity and version independently of its path. Preserve timing, placement and edits with an offline placeholder if a drive disappears. **Locate Original** verifies the expected source. **Replace Source…** names the affected occurrences and requires an explicit choice. Never silently substitute a same-named file or cached preview. Block final output while required inputs are missing. Keep the previous export intact and return to the saved range and settings when the source is available.

## Setup flows

Use a setup flow when someone who may never have seen LumenStep has to answer a short series of questions before the computer can do something for them, such as installing the system. It should feel like setting up a new phone. Use a [form](controls.md) for settings people return to, and a [sheet](README.md#3-dialogs-and-feedback) for a single decision inside other work.

**One decision per page.** Every page keeps three places stable: what the page is about (a symbol, a title and one or two sentences), the one decision, and the way forward and back. A page with nothing to ask is a statement with actions only.

* Arrive with a default most people can accept by pressing Return. Skip a page that has nothing to ask: no network page when the computer is online, no language page while there is one language.
* Write for someone who has never installed an operating system. Name a drive by its maker, its size and what is on it. Keep storage and startup terms out of the main flow. They belong in the saved details.
* Offer choices as an option list: one Tab stop, arrows select, and a mark that shows the choice without relying on color. A long title or detail wraps. A choice that is unavailable stays visible, disabled, with its reason as the detail. A long list gets a search field. Typing highlights the best match and Return chooses it before the page can continue.
* Validate on Continue, next to the field or list, and clear the message as soon as the answer changes. Keep what was typed when going back.

**Nothing irreversible before the consequence page.** Every earlier page only collects answers. The last page before the change names the target, says exactly what will be lost and what will be left alone, and repeats the answers that matter. Forward and back keep their places. The act is the trailing button, labeled with what it does, such as **Erase and Install**. The way back is the leading button. After the change starts, show honest progress, say what must stay connected and what the person may do meanwhile, and disable actions that could interrupt it.

**A lasting change that loses nothing is committed, not warned about.** When the last page starts something that cannot be stopped part way but erases nothing, such as making room for LumenStep beside another system, it is a commit page. Like a consequence page it names the target, says exactly what will change and what stays as it is, and is guarded the same way. Its act is the accent button, labeled with what it does, such as **Make Room and Install**. It never borrows red to look serious.

**One colored button, and red only for a loss.** Each page has at most one filled button. It is accent for the way forward. On a page that confirms a permanent loss it is danger with white text, the way back beside it is plain, and no other page uses danger on a button. A change the flow can undo, such as going back to a saved copy after saving the present one, is an ordinary primary action.

**The safe action keeps the keyboard.** On a consequence or commit page the way back holds focus when the page arrives, and Return and Escape both take it. The act answers a click, or Space or Return once Tab has reached it. Because it sits where **Continue** sat a moment earlier, it stays disabled for 1000 ms (`confirmArm`) after the page appears, with or without reduced motion, so a double click on the page before cannot reach it.

**When it isn't safe, stop.** Explain why in one plain sentence, give one next step and stop. Never guess, and never offer a workaround the flow cannot verify. Every stopped or failed page offers **Save Details…** with a log that carries no password, and a way to check again once the cause is fixed. When only one answer was unsafe and the target can still be used another way, the page also leads back to that question.

| Input | Result |
| --- | --- |
| Return | The primary action. On a consequence or commit page, the way back. A focused button answers for itself |
| Escape | Back |
| Tab, Shift+Tab | The decision, then the actions. Focus starts in the decision, and on a consequence or commit page on the way back |
| Arrows, typing | Move within an option list or filter a searchable one |

While a short check runs, actions stay in place and stop responding. They never move or disappear under the pointer.

**Layout.** The window opens at 960 × 640 and narrows to 320 × 520. From 760 units of content the page uses two panes: a 340-unit lead with the symbol, title and explanation, and the decision beside it at no more than 560 units. Below that it is one column with a smaller symbol, which gives way when the decision needs the room. Text wraps instead of truncating. A title that wraps keeps its last two words together, so no line holds one stray word. The way back carries the same mark on every page that has one. A narrow option list drops its icon tiles so words keep their room. A list scrolls only when it cannot fit.

**Motion.** A page change is one [interruptible](README.md#motion-has-a-destination) movement in the direction of travel: the outgoing decision leaves over 32 units as the next arrives, and the symbol's shape and glyph morph into the next page's. A chosen item may carry into the following page as its subject, such as the selected drive becoming the drive named on the confirmation. Animate nothing else, use no blur, and keep the page usable during the movement so the flow stays smooth with software rendering. With reduced motion the next page appears complete, with focus placed.

Use LumenKit's [setup flow](../../kit/README.md#build-a-setup-flow) for native implementations. The values are the `setup…` and `optionRow…` [tokens](tokens.json).

**Acceptance.** In Install LumenStep with a sample drive list, complete the flow with the keyboard alone. Go back from the confirmation, change the drive and return: every earlier answer is kept and the confirmation names the new drive. Press Return and Escape on the confirmation: neither starts the install. Repeat at 360 × 640, in dark appearance and with reduced motion: nothing truncates, the symbol and actions stay in place and no page animates under reduced motion. Offer no usable drive, then a failing backend: each stops with a reason, a next step and Save Details…, and the saved file contains no password.

**Rejected** — A single long form shows every question at once and makes the destructive step look like one more field. A wizard that writes as it goes cannot be abandoned safely.

## Continue on another device

**Move the place in the work, with the user's permission.** Someone reading a document on a phone can open it at the same paragraph on the desktop. This is an optional capability. [Local recovery](README.md#6-save-and-resume) works independently.

1. **Pair.** Start in **System Settings → Continuity**. Default off. Require confirmation of the mutual 6-digit verification code on both unlocked devices (`Cancel` default). Remember approved devices and participating apps until revoked. Pairing alone starts no transfers. Keep Preview, demos and nested sessions isolated.
2. **Offer.** Use **File → Continue on Another Device…**, [Actions](actions.md), or **Send to Device → `<Peer Name>`** in **Files**. Show the eligible object, destination, receiving app and data to be shared. Choosing the named device with the scope visible authorizes that offer once. With no paired device, provide a direct path to setup only on invocation.
3. **Receive.** Show **Continue from `<Device Name>`** using the actual device name (and explicit **Dismiss Handoff**) in the destination app's dock menu and in Actions on the unlocked desktop. Use a single pending offer per source and object. Make unpinned receiving apps reachable transiently after the Dock divider with a calm continuity indicator badge. Never open a window, play sound or show an unsolicited banner. Accept or dismiss explicitly. Expire after 5 minutes from issue. Suppress private details while locked or sharing.
4. **Resume.** The receiving app resolves the item with its own signed-in account and current permissions. Focus the matching view if already open. Restore the semantic anchor, such as a paragraph, thread or playback position. A video opens paused. If the local view has unsaved edits, keep it intact and offer [Open Beside](README.md#open-beside). Never overwrite or merge silently.
5. **Recover.** If the revision changed, resolve a stable anchor against the new version. If it cannot be located, explain and offer Open from Start. On missing content, mismatched accounts or access loss, offer Review Access. When the receiving app is absent, offer an explicit browser fallback only for a validated public or account-authorized web destination. Cancel leaves the source untouched.

### Daily cross-device workflows

1. **Visibility & Pairing (`System Settings → Continuity`).** Default **Off / Hidden**. When enabled, choose among three explicit visibility scopes:
   * **Hidden** — outbound only; reject incoming drops.
   * **Paired Devices** — accept authenticated offers from paired peers only.
   * **Everyone for 10 Minutes** — accept nearby drop offers for 600 seconds with a live tabular countdown (`MM:SS`). Auto-revert to **Paired Devices** (or **Hidden** when no devices are paired) at `0:00`, on screen lock, or on logout.
   Per-device **Unpair** immediately revokes active handoff offers, cancels in-flight file transfers, disconnects phone hotspot, and unmounts phone folders. Preview, demos and nested sessions stay isolated.
2. **Local Peer Drop ("Send to Device…").** Secondary-clicking selected files in **Files** offers **Send to Device → `<Peer Name>`** and **Send to Nearby Device…**. Incoming drops never overwrite or auto-open files: present an explicit **Accept / Decline** offer (`Needs attention` notification plus **System Settings → Continuity** review), reject unsafe or traversal filenames and verify declared byte sizes, stage and commit atomically into `~/Downloads` using safe **`Keep Both`** collision naming (`Photo.jpg`, `Photo (2).jpg`, …), and publish live cancellable progress into desktop **Activities** (top-panel Live Update Pill and `Super+N` **Activities**).
3. **Task Handoff (`Continue from <Device>`).** Follow the Transfer contract below. Surface **`Continue from <Phone Name>`** and **Dismiss Handoff** in the receiving app's Dock menu, keeping unpinned receiving apps visible transiently after the Dock divider with a calm continuity badge until accepted, dismissed, revoked, or expired at 5 minutes.
4. **Paired Phone Storage (`Files → Locations`) & Phone Hotspot (`Network Popover`).**
   * When a paired peer exposes shared storage (via KDE Connect `sftp` or the Continuity local bridge under `$XDG_RUNTIME_DIR/lumenstep-continuity/mounts/<device>`), **Files** lists **`<Phone Name>`** under **Locations** so photos and downloads can be browsed and previewed with `Space` Quick Look. Unpairing or disconnecting removes the location immediately.
   * When a paired phone reports battery and cellular hotspot availability (via KDE Connect `org.kde.kdeconnect` D-Bus `battery` / `connectivity_report` or Continuity peer telemetry), the native **Network Popover** shows a calm **Phone Hotspot** row (`<Phone Name> · <Battery>% · <Network Type>`, such as `Pixel 9 · 84% · 5G`, plus **Connect Hotspot** / **Disconnect**).

**Transfer contract.** Use an authenticated, encrypted channel bound to the paired devices. Send a versioned offer ID, source and destination identities, app ID, opaque resource reference, revision, typed anchor and expiry. Reject wrong recipients, expired offers and replay. Recheck pairing and access on acceptance. Unpairing cancels outstanding offers. Delete pending state after use, dismissal, expiry, revocation or logout. A failed send never queues a later background transfer.

Exclude passwords, bearer links, credentials, private tabs, clipboard data, unsaved drafts and local paths. Never ship raw session snapshots, file contents or authority to send, execute or resume a transaction. For local-only files, offer a separate explicit file transfer. Evaluate [KDE Connect](https://kdeconnect.kde.org/) first as a transport. Require the full contract before adoption. Google's [Continue On](https://developer.android.com/develop/better-together/continue-on) illustrates the experience on Android. LumenStep requires its own interoperable adapter.

**Acceptance.** With disposable paired peers, resume a paragraph after reflow and a video at its timestamp. Test an unpinned receiving app, missing app, stale revision and a locally modified document. Revoke the pairing mid-transfer, accept a duplicate offer and advance the test clock to expiry. Test **Everyone for 10 Minutes** auto-revert back to **Paired Devices** (and on lock), incoming local peer drops (**Accept** with **`Keep Both`** collision naming, **Decline** leaving `~/Downloads` untouched, path-traversal filename rejection such as `../../etc/passwd`, and live **Activities** progress with cancellation), mounted phone storage appearing and disappearing under **Files → Locations**, and **Phone Hotspot** (`Pixel 9 · 84% · 5G`) toggling inside the native **Network Popover**. No stale access, auto-play, duplicate window or overwritten work. With continuity disabled, local recovery still passes.

**Rejected** — Mirroring the last active window would reveal private activity on another screen and tie continuation to the sender's window size.
