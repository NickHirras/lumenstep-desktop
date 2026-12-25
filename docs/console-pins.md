# Pinned context in Lumen

Keep a selection while moving between [Console](console.md) commands. Press **Ctrl+G** in one of these views, then **Esc** to return to the prompt. The prompt shows a count and `/context`. Names stay inside the panel.

| View | What gets pinned |
| --- | --- |
| [Find](console-find.md) | The selected file, app or window. After leaving Find, “Pin it”, “Pin the second one” and `/context pin` also work while the results are current. |
| [Files](console-explorer.md) | The current regular file or the marked files in display order. Press **x** to mark and advance. |
| `/apps`, `/windows` | The selected item or the visible marked group. Clear filters hiding marked items first. |
| [Layout](console-layout.md) | The selected window on the map. |
| [Transcript](console-handoff.md) | One result with an **Ask** action. Inspect shows the filtered excerpt. The pin expires when the result leaves scrollback. |

Open **`/context`** to filter the list, press **Return** to inspect a pin, or press **→** for **Remove pin**, document actions and **Ask Assistant…**. Right-click opens the same menu. **`/context clear`** forgets all pins. The console holds up to 12 pins in this pane's memory. It leaves the desktop items untouched.

## Compare documents locally

Try these requests, returning to the prompt with **Esc** between them.

1. **Find the three largest PDFs in Downloads** ranks visible regular PDFs directly in `~/Downloads` by file size. It pins and numbers up to three matches. Earlier pins stay available. Only numbered documents enter this comparison. The search reads directory information. It stops if the folder exceeds the Files listing limit of 4,096 entries.
2. **Compare their contents** reads those documents one at a time. Press **Esc** to cancel while reading. The report lists shared terms, terms found in only one sample and a short passage from each document. The numbers refer to the source list above the report.
3. **Summarize the differences** shows a shorter extract. Check quotations and numbers against the originals. Two reports can use the same words and still reach different conclusions.
4. **Save that summary to my Documents folder** shows the destination and the complete text. Scroll with the arrows or Page Up and Page Down. Press **y** to create a private UTF-8 file, or **Esc** to cancel. The proposed name starts at `Document differences.txt` and gains a number when needed. The review tells you if Documents must be created. A file that arrives during review stays untouched.

The matching commands are `/context compare`, `/context summarize` and `/context save`. For a different set, clear the pins and select two to six files in Files or Find. Manually adding a file includes all pinned files in the next comparison.

Comparison uses the first 16,000 characters per document. Plain text, Markdown and reStructuredText must be UTF-8 and fit in 128 KiB. PDFs must fit in 16 MiB. The offline decoder samples the text layer of up to eight pages, with a 128 KiB output limit and a four-second timeout per file. PDF text can contain hidden words and omit images. Scanned documents may need text recognition in Preview first. A failed read stops the comparison. Hidden paths, credential locations, links and files with recognized secrets are blocked.

## Optional Assistant draft

**`/context ask`** previews the message locally. It can include the comparison summary, numbered file sizes, known built-in app names and [redacted result excerpts](console-handoff.md). It omits source paths, filenames, window titles and file attachments. Review the quotations for personal details. Press **Return** to open an editable draft in a new [Assistant conversation](console.md#chat-in-terminal). Return in chat opens the normal review showing the destination and message. Only **y** at that review sends the message. A provider may retain messages you send.

Finding, comparing, summarizing and saving work without a model or AI account. The console requires a private desktop session. It checks source identities again before use, saving and sending. If an item changes, remove the pin and select the item again. Locking, sharing the screen or losing the privacy signal clears the pins, comparison and any associated unsent draft. Reopening a saved session does not restore pins.

## Offline checks

Run `PYTHONPATH=desktop python3 -B -m unittest desktop/test_console_pins.py` with Bubblewrap and the desktop's Poppler dependencies. The tests use a temporary home, generated PDFs, a simulated desktop and a mock chat broker.
