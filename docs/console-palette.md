# Lumen command palette

Press **Ctrl+P** at the [main prompt](console.md) and type a few letters.
Try `hlth` to find `/health`, or `editor` to see commands, applications,
open windows and local filenames together. A leading slash limits the search
to commands. Use `type:app`, `type:window`, `type:file` or a file type such
as `type:pdf` to narrow the list.

Exact names come first. Among comparable command matches, the palette favors
commands used often in this prompt’s history. The **Active** line names the
focused application. With Editor active, look for Files, Find and Project
near the top. A terminal running Lumen may itself have focus.

| Key | Action |
| --- | --- |
| **↑** **↓**, wheel or click | Select a result. Home, End and Page Up or Down also work. |
| **Return** or double-click | Open a view, launch an app or focus a window from an empty prompt. Files, incomplete commands and choices made over an existing draft fill the prompt for editing. |
| **Tab** | Fill the prompt without running anything. |
| **→** | See actions for this result. You can also right-click the row. |
| **Ctrl+E** | Insert the selected command’s example when available. |
| **Ctrl+O** on text, source, PDF, PNG or JPEG files | Open [Quick Look](console-quicklook.md). Escape returns to the results. |
| **Ctrl+B** or **Ctrl+F** | Move the divider in a wide terminal. |
| **Ctrl+U** | Clear the search. |
| **Esc** or **←** | Close actions or return to the original draft and caret. |

## Try an argument

Type `quiet 3`. The palette suggests `/quiet 30m`. Press **Tab**, edit the
duration, then press **Return** at the main prompt when ready. Try
`settings set appearance.mode d` or `windows tile` followed by a space and
part of a window title. Selecting a window fills its ID. Continue in the main
prompt to choose the position. To try an example, search for `health` and
press **Ctrl+E** to edit `/health save Morning`.

## Search scope and privacy

Search text stays in the console. The palette uses [Find](console-find.md)’s bounded
filename scan of the project or current directory, Home, Documents and
Downloads. It skips hidden entries, symbolic links and protected paths.
Reopen the palette to pick up new files. Searching reads names and metadata.
Opening Quick Look is a separate choice. For indexed content, use `/find`.

The palette checks desktop access before and after loading results, while
open and before using a live target. If a target changes or disappears, select
again. Sharing, locking or losing desktop access clears private results,
the search and open actions. Built-in commands stay available. Reopen
**Ctrl+P** after access returns. The palette writes no search history or
ranking data. Submitted commands use the console’s usual recall rules.

In chat, **Ctrl+P** keeps its existing role for pending questions and permission
requests.
