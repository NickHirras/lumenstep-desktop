# Find on the desktop

Type `/find` in the [Lumen console](console.md#search-the-desktop) and start typing. Spaces separate words. Try `/find type:pdf annual report` for PDFs or `/find dsgn` for names like “Design”. Use **Ctrl+U** to clear the search and **Esc** to go back.

| Search | What it includes |
| --- | --- |
| `type:pdf budget` | PDF filenames and matching indexed pages |
| `type:note trip` | Markdown, plain text, Org and reStructuredText notes |
| `type:calendar studio`, `type:contact studio`, `type:mail studio` | Matching local Calendar, Contacts or Mail records in Recall |
| `type:file`, `type:jpg` | All files or a filename extension |
| `type:window`, `type:app`, `type:settings`, `type:chat`, `type:workflow` | One group of desktop results |

Use **↑↓** or the wheel to move and **→** to see actions. **Enter** or a double-click opens the selected record, reveals a file in Files, focuses a window or starts the indicated action. Workflows still open for review. **Tab** puts an editable command at the prompt when one is available. Calendar, Contacts and Mail records open directly in their apps and have no editable command.

Select a text, source, PDF, PNG or JPEG file and press **Ctrl+O** or choose **Quick Look** in its actions. **Space** always types a space in the search field. At 92 columns or wider, **Ctrl+P** hides or shows details, including the file path or an excerpt when available.

## What gets searched

- Filenames come from the project folder (or working directory), home, Documents and Downloads. Find walks up to four levels below each starting folder. Each pass checks up to 64 folders and 2,048 entries overall, with a maximum of 256 entries per folder. Hidden names, symbolic links, credential paths and private application stores are skipped. Use the file picker from the prompt to browse beyond those limits.
- Within each group, name prefixes come first, followed by substring and ordered-letter matches. Recent selections break ties. The console keeps up to 32 identifiers in memory and writes no Find history.
- After three non-space characters, a personal desktop can also search its existing [local Recall index](hig/actions.md#local-recall) for up to 24 matches. Indexed text uses word prefixes. Find never creates, refreshes or repairs the index, enables a service, or contacts an account. Missing or changed sources stay out of content results until Recall updates them. Preview sessions only search names and metadata.
- Find hides results while sharing or when it cannot verify the desktop session. It checks the selected item again before acting. If the item disappeared or changed, select a result again.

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

Each pane remembers one set of results in memory for five minutes. The prompt shows the selected position. Lumen keeps the order you saw and checks the target again before acting. If the file changed, the window disappeared or the process exited, select a result again. An unrelated command, clearing the prompt with **Esc**, or losing private desktop access clears the reference. Follow-ups stay local and leave search terms out of saved sessions.
