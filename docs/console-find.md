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

Select a text, source, PNG or JPEG file and press **Ctrl+O** or choose **Quick Look** in its actions. **Space** always types a space in the search field. At 92 columns or wider, **Ctrl+P** hides or shows details, including the file path or an excerpt when available.

## What gets searched

- Filenames come from the project folder (or working directory), home, Documents and Downloads. Find walks up to four levels below each starting folder. Each pass checks up to 64 folders and 2,048 entries overall, with a maximum of 256 entries per folder. Hidden names, symbolic links, credential paths and private application stores are skipped. Use the file picker from the prompt to browse beyond those limits.
- Within each group, name prefixes come first, followed by substring and ordered-letter matches. Recent selections break ties. The console keeps up to 32 identifiers in memory and writes no Find history.
- After three non-space characters, a personal desktop can also search its existing [local Recall index](hig/actions.md#local-recall) for up to 24 matches. Indexed text uses word prefixes. Find never creates, refreshes or repairs the index, enables a service, or contacts an account. Missing or changed sources stay out of content results until Recall updates them. Preview sessions only search names and metadata.
- Find hides results while sharing or when it cannot verify the desktop session. It checks the selected item again before acting. If the item disappeared or changed, select a result again.
