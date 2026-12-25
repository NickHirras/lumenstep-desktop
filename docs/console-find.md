# Find on the desktop

Try this in the [Lumen console](console.md#search-the-desktop) with a few matching documents on your desktop.

1. Ask `Find everything related to the December release`. Lumen searches for “December release” locally. Use **↑↓** to browse groups and **Ctrl+O** to inspect a match. Press **Esc** to leave the preview, then **Esc** to return to the prompt.
2. Ask `Just show me the documents`. The list narrows to documents in those results. You can type to filter again. **Ctrl+U** clears the extra filter. Press **Esc** to keep the visible subset.
3. Ask `Open the two most recent ones side by side`. Check both paths and modification dates. Press **y** to open the two read-only Quick Look panes in Lumen or **Esc** to cancel. The newest document appears on the left. Ties follow the order you saw. A new arrival cannot replace either file.

**Tab** switches documents. Use **↑↓** or the wheel to scroll, **PgUp/PgDn** to move through pages and **+** or **−** to zoom a PDF. Below 56 columns the focused document fills the view. **Esc** closes both. If either document changed or Quick Look cannot read it, Lumen stops. It never substitutes an older file.

You can also ask `Only PDFs`, `Show me just the notes`, `Narrow to files`, `Only apps` or `Only windows`. These follow-ups use the visible results from Find. To search another group while Find is open, select a result and choose **Only this group** from the **→** menu.

## Search by name, topic or type

Type `/find` and start typing, or submit a search such as `/find type:pdf annual report`, `Find calendar events about the release` or `Find settings for dark mode`. Spaces separate words. Try `/find dsgn` for names like “Design”. Use **Ctrl+U** to clear the search and **Esc** to go back.

| Search | What it includes |
| --- | --- |
| `type:pdf budget` | PDF filenames and matching indexed pages |
| `type:note trip` | Markdown, plain text, Org and reStructuredText notes |
| `type:calendar studio`, `type:contact studio`, `type:mail studio` | Matching local Calendar, Contacts or Mail records in Recall |
| `type:document` | Notes, PDFs, office documents, spreadsheets, presentations and EPUBs. Quick Look supports a subset of these formats |
| `type:conversation release` | Conversation titles and metadata, plus local message matches on submission in a personal session |
| `type:settings time zone` | Pages and control keywords such as “time zone” in Desktop & Dock |
| `type:file`, `type:jpg` | All files or a filename extension |
| `type:window`, `type:app`, `type:settings`, `type:chat`, `type:workflow` | One group of desktop results |

Use **↑↓** or the wheel to move and **→** to see actions. **Enter** or a double-click opens the selected record, reveals a file in Files, focuses a window or starts the indicated action. Workflows still open for review. **Tab** puts an editable command at the prompt when one is available. Calendar, Contacts and Mail records open directly in their apps and have no editable command.

Select a text, source, PDF, PNG or JPEG file and press **Ctrl+O** or choose **Quick Look** in its actions. For other items, **Ctrl+O** shows scrollable details, such as a sender and matching excerpt, a meeting time or a conversation’s provider and state. Viewing details does not open the app or mark a message read. **Space** always types a space in the search field. At 92 columns or wider, **Ctrl+P** hides or shows details, including the file path or an excerpt when available.

## What gets searched

- Filenames come from the project folder (or working directory), home, Documents and Downloads. Find walks up to four levels below each starting folder. Each pass checks up to 64 folders and 2,048 entries overall, with a maximum of 256 entries per folder. Hidden names, symbolic links, credential paths and private application stores are skipped. Use the file picker from the prompt to browse beyond those limits.
- Within each group, exact names come first, followed by prefixes, substrings, details and ordered-letter matches. Recent selections break ties. The console keeps up to 32 identifiers in memory and writes no Find history.
- After three non-space characters, a personal desktop can also search its existing [local Recall index](hig/actions.md#local-recall) for up to 24 matches. Indexed text uses word prefixes. Find never creates, refreshes or repairs the index, enables a service, or contacts an account. Missing or changed sources stay out of content results until Recall updates them. Preview sessions only search names and metadata.
- Submit a query with at least three non-space characters in a personal session to include matching conversation text. After editing inside Find, press **Ctrl+R** to search messages again. The local conversation library searches the phrase in user and assistant messages and returns metadata only. This excludes drafts, tool output and reasoning. Editing drops message matches immediately. No query goes to a model or a search provider.
- Find hides results while sharing, while a protected field is active or when it cannot verify the desktop session. It checks the selected item again before acting. If the item disappeared or changed, select a result again.

## Ask about a result

Try `Find the PDF I downloaded yesterday`. Press **Esc** to return to the prompt. The **Find** hint shows the selected position and number of matches. You can now ask a follow-up.

* `Open the second one` shows the exact match. Press **y** to open it in its usual application or **Esc** to cancel.
* `Show me the folder it's in` reveals the selected document in Files after review. `Preview it` opens Quick Look in Lumen for supported formats.
* `What else did I download that day?` lists other files in Downloads with the same local modification date. It skips the selected file. The date comes from the original search, even after midnight.
* After `/find type:window` or `/find type:app`, try `Focus the second window` or `Launch the first app`. A numbered reference counts from the top of the search. Naming a type counts only that type.

You can also select an app in `/apps` or a single document in [`/files`](console-explorer.md), press **Esc** to return to the prompt and ask `Launch it` or `Preview it`.

## Arrange open windows

1. Ask `Show me my open windows`. Check the order of the windows, then press **Esc**. You can also start with a selection in [`/layout`](console-layout.md).
2. Ask `Move the second one to the left`. Check the app and window ID. **Return** opens the review and **y** applies the plan. Press **Esc** to return to the prompt. The second window is now selected. Canceling leaves the earlier selection in place.
3. Ask `Put Terminal beside it`. Check both windows in the plan, then review and confirm again. Both windows must already be open on the same display in the current workspace. If several Terminal windows are open, use the ID shown in `/layout`, as in `Put @12 beside it`.
4. Ask `Save this arrangement as Development`. Review the current workspace, included windows, appearance and Do Not Disturb preference. Press **y** to save a new scene or **Esc** to cancel. An existing scene keeps its name and contents. Use `/scene` to find the saved arrangement later.

## Ask about a process

Ask `What's using all my memory?` and press **Esc**. The largest listed process is selected. Ask `Tell me more about that process` or `Tell me about the second process` to see its current state, thread count and resident memory. Press **Esc**, then ask `Is it safe to close?` for local guidance. To choose a process yourself, open [`/status`](console-dashboard.md), press **p**, select a row and return to the prompt with **Esc**.

Lumen checks the process ID and start time on each follow-up. A personal login uses only your own processes. Other sessions show labeled examples. Process details stay out of the transcript and saved history. These questions never stop a process or send information to an agent.

## How long a selection lasts

Each pane remembers one set of file, app and window references in memory for five minutes. Narrowing does not restart the clock. Other matches keep their positions as gaps. The follow-up list omits Recall excerpts, private record identifiers and conversation titles. The prompt shows the selected position. Lumen keeps the order you saw and checks the target again before acting. If the file changed, the window disappeared or the process exited, select a result again. An unrelated command, clearing the prompt with **Esc**, or losing private desktop access clears the reference. Follow-ups stay local and leave search terms out of saved sessions.
