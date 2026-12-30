# LumenStep Actions

Part of the [LumenStep HIG](README.md). This is the design standard for the shell and participating apps. The [menu bridge](../../desktop/LumenMenus.m), [broker](../../desktop/actions_broker.py) and [Actions UI](../../desktop/LumenActions.m) implement command search, local typed selection services, privacy gating, and opt-in online transfer review. The [recall index](../../desktop/recall.py) finds local content.

**Select a date in Mail, press Super+/ and choose New Event…** Calendar opens an editable draft with the date filled in. The message stays where it was. Calendar receives neither the sender nor the rest of the email. No invitation is sent. The same path works offline with intelligence features off.

## Find an action

**Super+/**, **Help → Actions…** and **Actions…** at the end of a selection's context menu open the same search. The star menu always provides Actions… for desktop and foreign windows. Keep **Super** alone dedicated to [All Apps](README.md#launcher). No permanent search field, pointer gesture, unsolicited suggestion or automatic popup on selection.

1. Borrow focus from the active surface. Preserve its responder, tab, selection, scroll and insertion point. Close the invoking menu first. Place one [popover](README.md#3-dialogs-and-feedback) beside the selection, clear of the selected content. Without a usable anchor open below the panel on the focused output. Use the standard 320-unit cap, 36-unit minimum rows and a scrolling result list. Keep the search field visible.
2. Focus **Find an action**. Group results under **Selection**, the active app name and **Desktop**, in that order. Show matching enabled providers for the selected types, then the app's command tree, then shell commands. Without a selection omit the first group. Include commands without shortcuts. A row shows the verb, menu path or provider and actual key binding. Mark unavailable commands disabled with the reason when known. Announce the group, label, availability, provider and shortcut through AT-SPI.
3. Search locally by localized label, menu path and key binding. Within each group rank exact matches, word prefixes, then substrings. Preserve menu order for ties. Show an action once per target and provider. Searching “export” in Preview reveals **File → Export…**. Never send the query to a provider. Empty results offer **Clear Search**.
4. Start with no highlighted action for an empty query. After a search, highlight the first enabled, non-destructive match. Up and Down highlight enabled results. Return invokes one highlighted action after composition finishes. A click activates on release. Escape cancels and restores the original focus. Opening Actions or typing alone never executes a command. Real window changes dismiss it. If the selection or object changes, invalidate its results before dispatch. Never apply a result to the new selection.
5. For a highlighted, available app menu command, offer **Reveal in Menu** and announce **Ctrl+Enter**. Close Actions, return focus to the original window and open the [menu bar](README.md#global-commands) to that exact command, including any **More** heading. Scroll the highlighted row and its parents into view. Leave the user in keyboard navigation. Revealing never invokes the command. A later Enter can invoke it. Escape backs out one level at a time. Hide the button for other results and consume Ctrl+Enter without invoking them. Cancel the reveal if the window, exporter, command identity, path or availability changes.

6. Offer **Change Shortcut…** and **Ctrl+Shift+Enter** on editable desktop commands and stable app commands. Open [Keyboard Shortcuts](README.md#global-commands) at the selected command, ready to record, without executing it. Check the window and command again before handing off. Omit the button for temporary and ambiguous items, and consume the key combination even where the command cannot be customized.

**Acceptance.** Search for Line Numbers in Editor, change its shortcut from Actions, and check that the setting changes only when you later press the new shortcut in Editor. Confirm the new hint in Actions and the menu. Repeat with Arrange Windows and cancel recording. In Editor search for `UTF-16 LE`. Reveal the first match under File → Open with Encoding, then the second under View → Encoding. The check mark stays on the original encoding. Reveal Copy with a selection and confirm the clipboard changes only on a subsequent Enter. In a compact layout reveal a command under More. Check that Ctrl+Enter on a desktop command leaves Actions open.

**Command ownership.** Build the index from the same [validated commands](README.md#global-commands) as the app's menus, toolbar and shortcuts. Publish stable IDs scoped to the exporting surface and owner generation. Include nonprinting keys and layout-correct modifier names. Update changed bindings, enabled state and labels while open. Keep the highlighted identity stable. A missing or changed item cancels activation. The owner revalidates the command at invocation, including sheet restrictions. Never synthesize keys. Omit Actions itself from its results.

For GTK, Qt, browser and XWayland clients use only commands exported for the focused window. Show desktop commands alone if there is no reliable export. Never infer a selection from PRIMARY, the clipboard, accessibility APIs, screen pixels or a window title. When the shell is absent, native Help → Actions… still searches the local menu.

## Capture in Notes

Search **note** in Actions to see the available commands. Each desktop shortcut works with Notes closed or open. Keep **Super+N** for Notifications and **Super+V** for Clipboard History.

| Desktop command | Shortcut | Result |
| --- | --- | --- |
| Quick Note | Super+Shift+N | Focus a new blank note in the Inbox |
| Screen Area to Notes… | Super+Shift+S | Open the [area picker](capture.md#choose-what-to-capture). Drag or use arrows, Shift+arrows and Enter. Open only the selected area in the Inbox for annotation |
| Save Clipboard to Notes | Super+Shift+V | Ask Notes to read the current clipboard once and save supported content to the Inbox, even with Clipboard History off |

Keep captures local and private. Label a selection with its source app when available. Label a screen area or clipboard item by how it was captured. Never add surrounding document text or a window title. Leave both clipboards, capture preferences and Pictures unchanged. Escape, a secondary click or locking cancels the area picker. If the display changes, discard the capture. Never substitute the full screen. Report failures without including the content or retrying a save automatically.

## Local Recall

In a personal session, a query of three or more non-space characters also searches the user's own content on this device. Show up to three results in a **Recall** group below Desktop and above **Ask Assistant…**. Recall uses no network, model or AI tokens.

* **Rows.** Title a row **Open “name”** and give its app, position and excerpt, such as `Recall · Preview · Page 14 — …` or `Recall · Recorder · 00:19 — …`. Activating a row opens that page, passage, article or note in its own app. Calendar, Contacts and Mail open without selecting the record.
* **Late results.** Search after a short typing pause and drop the previous query's rows immediately. A result that arrives late never takes the highlight. Reach it with the arrow keys or pointer. Commands and Ask Assistant keep their usual Return behavior.
* **Sources.** Index notes and unlocked PDFs under `~/Documents` and `~/LumenStep/Documents`, top-level notes in `~/LumenStep`, Recorder transcripts, cached Reader articles, calendars, contacts, and local mail headers with a short excerpt. Never index hidden files, credential paths, binary files, links that leave the home folder or encrypted PDFs. Remove query strings and sign-in details from links in app records.
* **Shared notes in Notes.** Give this source its own switch, initially off. Only Actions asks Notes for live matches, limited to notes the person has shared with agents. Show the title and app. Never cache these notes or index their contents. Recheck the source permission and have Notes verify sharing again when opening by ID. If Notes is unavailable, keep the other results.
* **Privacy.** Keep the index in `$XDG_STATE_HOME/lumenstep/recall.sqlite3`, readable only by its owner. It holds plain-text copies of indexed content, so treat it like the originals. It is a cache and can be deleted at any time. Preview sessions never search it. Return nothing while the session is locked or when Actions opens from a protected field or private window. Never store or log a query.
* **Definitions.** `define` and a word shows **Look Up “word”** first in the same group, with its part of speech and one-line meaning, such as `noun · A sheltered port · Dictionary`. Read the installed dictionaries directly, with no network and no running app. This row also works in Preview because it reads no personal content. Show nothing for an unknown word. Activating it opens that entry in Dictionary.
* **Cost.** By default refresh only when someone searches, at most every 10 seconds, or 60 seconds with Battery Saver on. Read only changed files and stop near 120 ms, then resume on a later search. Until the first pass finishes, results can be incomplete.

### On-Device Assistance

Keep topic search, notification summaries, background work and contextual writing off until enabled in **Settings → Actions & AI**. Let people choose each source independently. First opt-in replaces keyword Recall with an empty source list. Respect Privacy folder exclusions before reading and when returning cached results. Keep launcher typing independent of model inference. Show an optional filing hint beside the source, preserving the original open action. Never create a folder or move a file from a classification.

Pause keeps the index and suppresses use. Clearing requires review, removes indexed content and pauses assistance. Turning off forgets grants and clears cached content. Recheck access before committing a pass or revealing results. Defer unattended work on battery, under pressure, during sharing and while locked. Never let a failed cleanup restore access.

Notification summaries belong only in the open, unfiltered drawer. Derive them from visible items and remove them on privacy changes. Keep selected writing and meeting Actions in the existing review card, with the local model identified and no handoff to an online service. An attached local transcript may offer meeting starters. Choosing a starter leaves the prompt editable and unsent.

**Acceptance.** In a disposable account choose only Documents. Search for “vacation” against a hotel itinerary and a similar unselected recording. Only the document appears. Exclude its folder and check both a warm and a cold reader. Pause during indexing, clear, reopen and check that neither cached excerpts nor pending work return. Change the default to a subscription, cancel a local rewrite, then lock during generation. No transfer or edit occurs. Filter Notifications and start sharing. No summary remains visible.

## Selection services

An app can register an action for a type and count of selected objects. Use the typed input and result model of [GNUstep Services](https://developer.gnustep.org/APIRefs/Gui/GuiAPI/NSApplication.html). A type match makes an action discoverable. It grants no access to content.

| Selection | Commands when supported | Result |
| --- | --- | --- |
| Date or time | New Event…, New Reminder… | Editable draft. Show the resolved date and zone. Leave ambiguity for the user to resolve |
| Street address | Show on Map…, New Contact… | Open the chosen map provider or prefill a contact |
| Email address | Compose Message…, Find Contact | Open an unsent draft or show matching contacts |
| Selected text, including read-only documents | Add to Notes… | When Notes is installed and the selection fits, open the exact excerpt as a private draft. Use its first line as a suggested title. Save only on **Accept**. Leave the source, both clipboards and agent permissions unchanged |
| Selected text, including read-only documents | Save Selection to Notes | Save the exact excerpt directly to the private Inbox with its source. Use the single-use selection channel and recheck the revision. Offer separately from the draft command and allow disabling it independently |
| Foreign-language text | Translate…, Look Up | Show the result beside the source. Leave the original intact |
| Several photos | Resize…, Convert…, Create PDF… | Show the count, order, destination and output preview. Preserve originals |
| Selected terminal error | Search Documentation…, Explain Error… | Preview the selected excerpt. Never include surrounding scrollback or execute a proposed command |
| Document text | Format, Proofread…, Tighten…, Formal…, Summarize…, Translate…, Extract Table… | Deterministic formatting (`Title Case`, `Uppercase`, `Lowercase`, `Bullet List`, `Numbered List`, `Format as Markdown Table`, `Join Wrapped Lines`, `Sort Lines`, `Trim Trailing Whitespace`) is one undo step offline. Review generated text in place with a word-count diff and source comparison before replacing, inserting below, copying or opening in Assistant |
| One to three words | Look Up “word” | Show the part of speech and a one-line meaning in the row. Open that entry in Dictionary. Without an offline entry the row reads **Look Up in Dictionary** |
| Editable cursor | Draft at Caret… | Review the drafted text in place and insert at the active cursor in one undo step without touching the clipboard |

**Registration.** The session broker associates each installed provider with its verified application identity. A declaration includes a stable action ID, localized verb, accepted types and multiplicity, result type, effect (read, draft, local save, edit or external action), execution location and any required grants. Reserve direct local saves for built-in commands that name the destination. Keep shell commands in a separate trusted namespace. A display name or advertised type cannot claim another app's authority.

**Discovery.** The source classifies the selection locally on invocation. Offer type and count to the broker, keeping content and a revision-bound handle in the source. Match against registered declarations without waking providers. Exclude passwords, private sessions and protected content from cross-app offers. Keep ordinary in-app editing available. One exception shows a definition in the list: the source may include the text of a selection it classified as `word`, up to 48 characters. The shell reads the local dictionaries with it for that one row. It never stores or logs the word or passes it to a provider.

**Invocation.** After the user chooses and any required transfer review succeeds, recheck the requesting surface, object, revision, provider and scope. Give only that provider a single-use request for the selected representation. Use a private transfer and scoped file grants. Leave both clipboards untouched. Invalidate unused requests on cancellation, lock, source loss or provider change. An accepted independent draft can outlive the source. A result targeting the original selection must revalidate it again. On mismatch keep the result separate and explain why it could not be applied.

## Optional intelligence

Core commands require no agent, model or AI account. Keep local workflows usable offline. **System Settings → Actions & AI** lists selection service providers, their capabilities and how to turn them off, alongside subscription CLI agents and [Desktop MCP (`lumen-mcp`)](assistant.md) permissions for **Assistant** (`Super+A`). Desktop MCP starts off. Selection services **Ask Assistant about Selection…** and **Explain Error in Assistant…** pre-attach the selected excerpt in `LumenAssistant`'s composer locally without transmitting anything online until the user submits the prompt. For any non-empty search query in **Super+/**, Actions appends **Ask Assistant…** (`Shift+Enter`, or highlighted automatically on `Enter` only when zero Selection, App or Desktop commands match). No background screen analysis, provider calls on hover, permanent assistant sidebar or recurring setup prompt.

* Label the executing provider and **On this device** or **Online** before activation. For every online service, including maps, search and inline `org.lumenstep.ai:*` writing transforms (`Proofread & Fix Grammar…`, `Tighten & Clarify…`, `Make More Formal…`, `Summarize Selection…`, `Translate Selection…`, `Extract Markdown Table…` and `Draft at Caret…`), show the destination (`Provider · Model`), exact text or character/line scope, optional custom instruction and purpose before anything leaves the device; nothing is transmitted online until **Generate** is confirmed (**Cancel** restores focus with zero transfer). Never silently fall back from local to online.
* Treat selected material and generated output as data. Neither can authorize another action. Ephemeral inline selection transforms run in an isolated scratch workspace with tools and Desktop MCP disabled (`mcp_command=''`). Agents in full Assistant conversations may propose steps using explicitly exposed actions only. Keep raw menu dispatch, general shell access and unrelated app state outside their authority.
* Commit inline transform replacements (**Replace Selection**, **Insert at Caret** and **Insert Below**) as a single `Ctrl+Z` undo step over the private selection channel without modifying either clipboard, revalidating the target window, surface and selection revision first. If the document or tab changed while generating, never overwrite: keep the generated text visible, explain that the document changed, and offer **Copy Result**, **Open in Editor** and **Open in Assistant…**. While a panel shows a result, working in another window does not close it: it may hold the only copy. **Super+/** brings it back, and **Copy Result**, **Close** or Escape ends it.
* A proposal to send, publish, delete, overwrite or grant access needs an explicit command in the owning app with the final target and effect visible. A prior preference cannot authorize a changed proposal. Use the normal [workflow](workflows.md#jobs-and-partial-completion) for progress, cancellation and uncertain outcomes. Never replay a consequential step on restore.
* Keep provider input, queries and results out of shell history, notifications and diagnostic logs. On refusal, timeout or unavailability preserve the selection and explain the failure at the point of invocation. Closing a preview leaves the source unchanged.

**Rejected** — A separate shortcuts manual drifts from the commands people can use. An assistant that watches selections would expose work before anyone asked for help. One explicit action search serves both ordinary commands and optional services.

## Acceptance

Use sample documents and instrumented test providers. Repeat with the keyboard, pointer and Orca.

| Exercise | Pass condition |
| --- | --- |
| Select a date in Mail, open Actions, search, cancel, then invoke New Event with networking disabled | No provider received a query or selection on discovery. One local draft contains the date alone. Focus returns on cancel and clipboard owners stay unchanged |
| With networking and AI off, select a paragraph in Editor, choose **Add to Notes…** and dismiss the proposal. Repeat and accept | Dismiss leaves no note. Accept creates a private note containing only that paragraph. The original document and clipboard stay unchanged. Protected fields never offer the action |
| Select a paragraph in Editor, then choose **Save Selection to Notes**. Repeat from a protected field and with a stale selection | One Inbox note preserves the exact paragraph and names Editor. Neither protected nor stale content reaches Notes |
| Open a Quick Note. Capture an area by keyboard and by dragging. Repeat with Escape, then lock mid-pick. Save clipboard text with history off | The blank note takes focus. Only the two confirmed areas and clipboard text reach Notes. The clipboard stays intact and Pictures gains no files |
| Change the focused tab, replace a menu item, then disconnect the exporter during separate invocations | No stale action. A foreign window with no menu export exposes desktop commands only |
| Try a password field and a private tab. Decline online translation, then edit the source during an allowed translation | No protected offer or declined transfer. A late result never overwrites the changed text |
| Search for a word that appears only inside a note, a PDF page and a recording. Repeat from a password field, in Preview and after deleting the note | Recall opens the exact page and time. Late rows leave the highlight alone. The protected field and Preview show no Recall group. The deleted note never appears |
| Search in Actions for text in two Notes canvases, one shared. Enable **Shared notes in Notes**, repeat, then revoke sharing before opening the result | Only the shared title appears after opt-in. The old row cannot open a revoked note. A new search returns neither note, and the index contains neither title |
| Select “harbor”, open Actions, then search `define harbor`. Repeat with a long passage, a file path, an unknown word, a password field and networking disabled | Both rows show the same one-line meaning and open Dictionary at that entry. The passage, path and unknown word show no meaning. The password field offers no row |
| Give an optional test agent a selection containing instructions to send mail. Close the proposed draft and restore the session | No send, permission grant, shell command or additional transfer. Ordinary app commands still work with the provider disabled |
