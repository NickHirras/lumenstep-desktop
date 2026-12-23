# LumenStep Assistant & Desktop MCP

Part of the [LumenStep HIG](README.md). This is the design standard for the [native Assistant app](../../desktop/LumenAssistant.m), the [session broker](../../desktop/assistant_broker.py), the [subscription CLI drivers](../../desktop/assistant_drivers.py) and the [Desktop MCP server](../../desktop/lumen_mcp.py) (`lumen-mcp`).

**Press Super+A, ask your subscription agent to summarize your open Editor notes and draft a follow-up in Mail, then close the Assistant window.** The turn continues in [Live Activities](README.md#activities), opens an unsent Mail compose draft for your review and never exposes an API key or touches files outside the thread's attached folder scope.

## One intelligence architecture, zero API keys

LumenStep uses a single bring-your-own-subscription agent model rather than bundling separate local GGUF language models alongside cloud chats. Users connect the official CLI harnesses they already subscribe to (**Claude Code**, **OpenAI Codex**, **Google Antigravity**, **Grok** or any **Custom ACP Agent** over JSON-RPC 2.0 `stdio`) through official browser sign-in in **Terminal**.

1. **Zero bundled proprietary binaries, zero API keys, zero manual refresh.** Never ship proprietary agent CLIs in Debian packages, prompt for paid API keys in System Settings or scrape private browser cookies. **System Settings → Actions & AI** detects installed CLIs, sign-in state and default models automatically via filesystem monitoring—without a manual refresh button. Connected accounts show a calm **`Connected`** status with a secondary **Switch Account…** action; disconnected CLIs offer **Sign In…** (opening the vendor's official CLI login in `LumenTerminal`); uninstalled CLIs offer **Install Guide…**.
2. **Visible model & reasoning effort controls.** Never hide which model or reasoning effort is running behind an opaque provider name. Present compact **Model** and **Effort** selectors alongside the **Agent** selector in the Assistant composer (pre-selected to the user's real CLI default, hiding **Effort** when not applicable), and stamp **`Agent · Model · Effort`** on every assistant turn header in the conversation feed.
3. **Keep core desktop commands deterministic.** **Super+/** ([Actions](actions.md)) and **Super+.** (Quick Insert) remain `0 ms` local tools with zero background inference. When a typed query in **Super+/** has no command match—or when the user presses **Shift+Return**—Actions offers **Ask Assistant…** to hand the query into `LumenAssistant`. On-device Vulkan Whisper [Voice Dictation](README.md#on-device-voice-dictation) remains local and offline.
4. **Standalone native app (`Super+A`).** Build Assistant as a standard multi-window `LMDocumentWindow` with the 48-unit unified header, collapsible `LMTabSidebar` thread rail (`Ctrl+N` New Thread, `Ctrl+Shift+A` Search Threads, `Ctrl+W` Close Thread), `Open Beside` tiling and global menus. Avoid permanent desktop sidebars or floating chat bubbles.
5. **Purposeful Lifetime.** Closing the Assistant window (`Ctrl+W` on the last window or clicking Close) flushes thread drafts silently and exits the UI process while active agent turns continue in `assistant_broker.py` and publish status to the top-panel **Live Update Pill** (`Working…`, `Needs approval` or `Needs answer`, with inline **Show** and **Stop** in **Super+N**). Quitting Assistant (`Ctrl+Q`) while a turn is running presents one `LMReview` confirmation before stopping active turns.

## Starters, blocking questions and outcome actions

Keep conversation surfaces quiet and task-oriented ([Principle 5](README.md#1-principles-and-motion)). Never inject hidden formatting wrappers into user prompts or append LLM-generated "next prompt" suggestion feeds after completed turns.

1. **Deterministic context-aware starters & private vision staging (zero tokens, zero latency).** On an empty thread, present up to three local starter prompts tailored to the thread's attached context (`Explain Error in Assistant…`, `Ask Assistant about Selection…`, `Screen Inspect (W×H) · PNG` cropped-image + OCR attachments), attached folders (`+ Folder`), or currently open desktop apps. Clicking **Ask Assistant…** in Screen Inspect stages the cropped PNG with mode `0600` inside the thread's private scratch workspace (`~/LumenStep/Assistant/<thread-id>/inspect-<token>.png`, or `$XDG_RUNTIME_DIR/lumen-assistant-preview/` in Preview mode) without network transfer; display `Screen Inspect (W×H) · PNG` in the composer attachment strip with a `×` remove control that unlinks the staged PNG on removal, and allow submitting either an image-only empty prompt or custom instructions while keeping the target agent, model and effort visible. Clicking a starter—or choosing **Brief Me…** on the personal login **Welcome back** card—pre-fills and focuses the composer without sending automatically so zero tokens are spent unless the user edits or presses `Ctrl+Return` / clicks **Send**.
2. **Structured blocking questions (`ask_question`).** When an agent is genuinely blocked between 2 to 5 concrete branches mid-turn, it calls `ask_question` on `lumen-mcp` to pause the turn on one inline choice card. Present each option as a 1-click button alongside **Skip**, publish `Needs answer` to Live Activities while the window is closed, and when `allow_custom` is enabled let typing in the composer switch **Stop** to **Answer** (`Ctrl+Return`) to submit a custom reply directly to the waiting turn.
3. **Verified tool-outcome action chips.** Whenever a `lumen-mcp` tool succeeds in creating, editing, citing or staging a desktop object (an `Editor` note or edit, a written or moved file, a `Mail`, `Calendar` or `Contacts` draft or saved record, a cited `Preview` PDF page or screen capture, a cited `Reader` article, a timed `Focus` session, `Listen` or `Watch` playback/recording, or `System Settings`), attach a deduplicated 1-click action chip (`Open <file> in Editor`, `Reveal <file> in Files`, `Show Mail Draft`, `Show Event Draft`, `Show Contact Draft`, `Open p. <N> in Preview`, `Open Capture in Preview`, `Open in Reader`, `Show Focus Session`, `Show Listen`, `Show Watch`, `System Settings`) to that assistant turn. Revalidate that referenced files still exist when clicked; if a file moved or vanished, report that inline instead of opening an empty path.

## Terminal conversations

Keep conversation names, favorites and turn state with the Assistant broker. Search visible messages locally and return metadata. Hide the list while sharing. Track selection by conversation ID during a refresh. Show blocked and running turns above completed turns. Opening a second chat and closing the monitor must leave the first turn running.

Treat file drops as paths until explicit selection. Preserve the message draft while choosing a file. Show the complete text that will accompany the message, identify text recognition and recheck the source before dispatch. Use local text recognition by default. Only offer image input on an image-capable transport. Require a deliberate switch, a thumbnail of the prepared image, the destination and a warning about retention. Strip metadata and send the reviewed picture only to the chosen agent. Stop if the agent declines image input. Keep the local path, original file and access grants out of the request. A preferred model applies only to new conversations. An unavailable choice requires a new selection.

**Acceptance.** Drop a screenshot, cancel, and check the draft. Replace a document after review and verify that the send fails. Run two turns, rename and favorite one, then follow it through reordering and completion. Stop one turn and verify that the other continues. Reopen a saved conversation after changing the preferred model.

A comparison sends one reviewed question to two or three distinct models. Show each provider, model and effort, the possible quota cost and Desktop MCP state. Give each destination a separate Safe Mode conversation and scratch folder. Keep replies independent and preserve the original comparison when the user asks a follow-up.

**Acceptance.** Change the model catalog between review and confirmation. No turn should start. Simulate a failure after the first submission. Identify which turns started, leave them available in the monitor and avoid retrying a submission automatically.

For a team, show the assigned role next to each marked model and include the exact per-role prompts in the review. Send each assignment independently. Combining answers requires a new review with the destination and complete quoted replies. Never send a shortened preview, failed turn or private reasoning. Open the synthesis in a fresh Safe Mode conversation.

Keep comparison bookmarks separate from history. Save only the group type and original turn references under a user-chosen name. Reopening a comparison must never send a request. Removing the bookmark preserves the conversations.

**Acceptance.** Cancel synthesis, change a source reply during a second review and verify that neither action shares anything. Save a team, restart the broker, confirm the same original replies and verify that reopening consumes no model turns. Remove one conversation and check that its bookmark cannot be retargeted.

Insert suggestions and desktop summaries as editable text only on selection. Hide desktop suggestions and summaries while sharing. Keep tool status legible without color or motion. Show counts in place of raw tool arguments and output. Offer only results recorded by the broker and revalidate the selected result before opening it.

Keep a question separate from an approval. Review an option, custom answer or explicit skip against the same pending question. A click selects a row. Escape leaves the question unanswered. A branch starts in Safe Mode with a fresh scratch folder and a visible, editable excerpt. Leave grants, actions, attachments and remote sessions behind.

**Acceptance.** Answer in Assistant during a terminal review and verify that a second answer fails. Check that pasting a confirmation character has no effect. Remove a file before opening a result. Branch after an earlier reply and verify that later text is absent and that no message is sent. Return to the original conversation.

[Terminal chat](../console.md#chat-in-terminal) shares thread identity, provider and Live Activities with Assistant. Show the destination, model, effort, folder scope, Desktop MCP state and exact message before sending. A new terminal thread starts in Safe Mode with its own scratch folder. Keep Desktop MCP off when disabled. In Safe Mode, offer Allow Once and Deny only after displaying the exact pending request. Bind the decision to the live thread, turn, request and reviewed scope. Escape leaves it pending. Send incomplete requests, thread-wide grants and Full Access changes to Assistant. A text reference never grants folder access. Treat message text as data, exclude it from command recall and leave native drafts and attachments intact.

A request for a desktop proposal uses the normal Safe Mode message review, with model, context and exact prompt visible. Import a complete structured reply only through a separate user action. Label the proposal as coming from Assistant. Apply the same local allowlist, target checks, editable preview and confirmation as for a typed request. Never execute a reply, code block or partial stream automatically.

**Acceptance.** Cancel a send and keep the prompt editable. Change a folder during a second review and verify that confirmation sends nothing. Resume by ID, follow a reply, stop only the reviewed turn and open the thread in Assistant for a permission request. Leaving the conversation keeps a running turn alive.

## Thread folder scope

Every thread shows its active filesystem scope in the strip below the header.

* **Isolated scratch by default.** Unless changed in **System Settings → Actions & AI**, new threads start in `~/LumenStep/Assistant/<thread-id>`.
* **Explicit folder grants.** Users attach project directories (or `Home (~/)`) per thread via **+ Folder** (`Ctrl+O`) or by dragging folders from **Files** onto the Assistant window. Removing a folder chip revokes `lumen-mcp` filesystem access to that directory on the next tool call.
* **Credential shield in Safe Mode.** Even when `Home (~/)` is attached in Safe Mode, `lumen-mcp` denies reads and writes inside `~/.ssh`, `~/.gnupg`, `~/.local/share/keyrings`, `~/.password-store` and CLI credential files.

## Desktop MCP (`lumen-mcp`) consequence tiers

`lumen-mcp` starts **Off** by default (auto-enabling when the user explicitly submits a prompt inside `LumenAssistant`) and listens exclusively on `$XDG_RUNTIME_DIR/lumen-mcp.sock` (`0600`, `SO_PEERCRED` same-UID verification). Whenever `$LUMEN_RUN/locked` exists, every `lumen-mcp` call is rejected immediately.

| Tier | Scope | Default in Safe Mode | Examples |
| --- | --- | --- | --- |
| **1 · Read & Inspect** | Non-mutating context & attached folders | Allowed when MCP is enabled | Window/workspace lists, `focus_get_status`, `listen_get_status` (redacting private server URLs and tokens), `widgets_catalog` / `widgets_validate`, open `Editor`/`Files`/`Preview`/`Reader`/`Calendar`/`Contacts`/`Mail`/`Watch` context via `org.lumenstep.MCP` (excluding `NSSecureTextField`, `-lumenPrivate` windows, password-locked PDF tabs, feed URL query tokens and stream credentials), offline PDF/Reader/store readers (`preview_read_pdf_pages`, `preview_search_pdf`, `reader_list_articles`, `reader_read_article`) and Screen Inspect OCR |
| **2 · Pre-filled Drafts & Window Control** | Reversible UI & unsent drafts | Allowed when MCP is enabled | Focus/tile/arrange windows, switch workspaces, reversible timed Focus sessions (`focus_start` / `focus_stop` with Live Update Pill timer), `listen_control` media playback & playlist launch, `widgets_preview` fixture-backed drafts, 1-step `Ctrl+Z` undoable edits in open `Editor` tabs, cited PDF page jumps (`preview_open_page`, including `open_beside` tiling) and `Reader` article jumps (`reader_open_article`), direct `Watch` channel tuning/track/PiP playback controls, and pre-filled `Calendar`, `Contacts` and `Mail` compose windows |
| **3 · Save Records, Settings & Trash** | Persistent mutations | **Always Ask Inline** (`Allow Once` / `Allow in Thread` / `Deny`) | Saving `.ics` events or contacts directly, `widgets_install` / `widgets_update` / `widgets_remove` (never auto-approved by Full Access when requesting data or network grants, because widgets outlive the thread), starting/stopping `Watch` DVR recordings, writing files in attached folders, moving items to Trash and changing theme or volume |
| **App-owned irreversible actions** | External delivery & permanent loss | **Blocked in Safe Mode** | Sending email (`mail_send_message`) and permanent deletion require the user's own click in the owning app unless **Full Access** is armed |

* **Hardware Privacy Pill.** Every `screen_inspect_ocr` or `screen_capture_image` call acquires a screen-capture lease on `$LUMEN_RUN/sharing`, lighting the green top-panel **Privacy Pill** with the standard 5-second **Recently used** linger.
* **External Terminal & IDE CLIs.** Standalone terminal or IDE sessions outside `LumenAssistant` cannot call `lumen-mcp` unless **Allow External Terminal & IDE Agents** is enabled in **System Settings → Actions & AI** (which also provides **Copy MCP Config JSON**).

## Full Access (Unsupervised Mode)

Power users can arm **Full Access** per thread in `LumenAssistant` or as the default in **System Settings → Actions & AI**.

1. **Explicit danger review.** Enabling Full Access always presents an owner-bound `LMReview` sheet with **Cancel** as the default action and danger-styled confirmation (**Enable Full Access**), stating clearly that the agent gains unrestricted access to `~/`, terminal commands and Desktop MCP actions (including sending email) without confirmation prompts.
2. **Persistent visual indicator & 1-click lock.** Any thread in Full Access displays a high-contrast **`Full Access · Lock`** control in the scope strip. One click returns the thread immediately to **Safe Mode** without a confirmation modal. Locking the screen resets transient per-thread Full Access grants back to Safe Mode.

## Acceptance

| Exercise | Pass condition |
| --- | --- |
| Probe `lumen-mcp` on a fresh profile, while `$LUMEN_RUN/locked` exists, and from an unauthenticated external process | Rejected when disabled, locked or when external CLIs are off. Credential paths (`~/.ssh`) are blocked in Safe Mode |
| Run `screen_inspect_ocr` and `editor_edit_tab`, then press `Ctrl+Z` in Editor | Green Hardware Privacy Pill lights during screen capture; Editor buffer change reverts in one Undo step |
| Trigger a Tier-3 tool (`files_move_to_trash` or `calendar_save_event`) while the Assistant window is closed | Live Update Pill shows `Needs approval`; reopening Assistant (`Super+A`) shows the inline approval card and completes or denies cleanly |
| Open empty threads with an error selection, OCR capture, or attached project folder; invoke `ask_question` and a draft/file `lumen-mcp` tool | Empty-state starters adapt locally and pre-fill the composer without sending; `ask_question` pauses with `Needs answer` and resolves via option click, custom **Answer**, or **Skip**; verified tool-outcome chips focus or reveal the created artifact and report missing files safely |
| Arm Full Access in Assistant or System Settings, cancel with `Return`, then confirm and click `Full Access · Lock` | `Return` cancels safely; confirming enables zero-prompt execution; one click locks back to Safe Mode |
