# Desks in the Lumen console

A desk links the pieces of a workspace you want to use together. For example, keep a development desk with a project, two console tabs, a window arrangement and a session with pinned commands. Add a two-hour quiet timer for the days you need it.

## Save a desk

1. In the [interactive console](console.md), open a named session with `/session Work` and pin a command with `/pin /status`. To include an Assistant conversation, open it in that session and press Esc to return.
2. Choose a checkout with `/project PATH`. Save the console tabs and panes you want with `/tabs save Development`. Arrange your desktop windows and use `/scene save Development`. You can skip any of these steps.
3. Use `/desk save Development`. The current session, its last chat, the selected project and matching layout and scene names start checked when available. Move with ↑ and ↓. Press **Space** to include or omit a row. **Tab** and **Shift+Tab** cycle through saved layouts, scenes, workflows and timer lengths on their respective rows. Changing a choice includes it.
4. Press **Enter** to review the references and desktop effects. Press **y** to save, or **Esc** to change the selection. Saving runs no actions. Quote names with spaces, as in `/desk save "Morning work"`.

## Restore what you need

Use `/desk list` or `/desk` to browse. Type to filter and press Enter to choose a desk. Or go straight to `/desk Development`. Use **Space** to change the selection for this visit. **Workflow and quiet timer start unchecked on every restore.** A scene can also have its own notification preference. A selected timer overrides that preference.

Press **Enter** to review. Scroll with ↑, ↓ or Page Up and Page Down. Only a typed **y** approves. Escape backs out. If a target is unavailable, deselect that row or fix the source and review again. A changed target needs a fresh review.

* Console tabs open beside your existing tabs. Press **F8** to switch. The eight-tab limit includes the current tab. Private views reopen as empty prompts. No terminal command or draft is replayed.
* The project becomes the selected checkout in the current pane. Use `/project` to inspect it. No build or test starts.
* The named session restores its current pins, bookmarks and safe history. Use `/pin` to see pins and `/session off` to stop saving history. A desk never runs a pin.
* Desktop changes use the same target checks as a [desktop plan](console-natural-language.md). The review expands a workflow into its supported steps. Remove conflicting or unsupported actions from the source or leave that row off. Press **Esc** during a run to stop remaining steps.
* A selected chat opens last. No message is sent. Press Esc to see the desk results.

The results show completed, requested, failed, partial, unknown and skipped steps separately. A request can still be pending at its service. Check the desktop after a lost connection before trying again. Earlier changes remain in place. Use `/undo plan` when offered to review reversible desktop changes. Close extra tabs with **F12**.

## Privacy and removal

Desks require an unlocked desktop with screen sharing off. Up to 32 desks live in the private, unencrypted folder `$XDG_STATE_HOME/lumenstep/console-desks` (normally `~/.local/state/lumenstep/console-desks`). A desk keeps only selected references, including the checkout path and identity, session name and identity, chat ID, saved names and timer duration. Hidden and credential paths are excluded. The desk file contains no message text, command history, pins, workflow bodies, window titles or terminal output.

Layouts, scenes and workflows are read again when you review a desk. Replacing a named session or checkout requires saving a new desk. To forget a desk, use `/desk remove Development`, read the removal review and press **y**. This leaves all linked items and open views intact.
