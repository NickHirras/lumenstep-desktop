# Archives and screenshot requests in Lumen

Open `/files` in the [Lumen console](console.md). Focus a ZIP, TAR, TAR.GZ or TGZ file and press **a** to browse it read-only. Browsing creates no files. Use **↑** and **↓** or the wheel to move and type to filter the current folder. **Enter** or a double-click opens a folder or reviews extraction of a file. **→** or a right-click shows actions, including extraction of a whole folder. **Ctrl+E** reviews **Extract All**, including entries outside a filter. **Esc** backs out one level and returns to a refreshed explorer.

A single top-level item comes out beside the archive. Multiple top-level items go into one folder named after the archive, as does an empty archive. Extracting a specific file or folder places just that item beside the archive. If a name is taken, review shows the proposed numbered name. A conflict that appears after review stops the operation.

Press **A** on a folder, a file or several selected files in one folder to review compression. Use **f** to cycle between ZIP, TAR and TAR.GZ. The archive goes beside the selection. A single item keeps its name with the archive extension added. Multiple items use `Archive.zip` or the chosen format.

**Review the full paths and item list** with the arrow keys or Page Up and Page Down. Cancel is selected first. **Enter** or **Esc** cancels. To approve once, press **Tab** then **Space**, or click the named action. The console keeps the originals when creating or extracting an archive. To remove an unwanted result, review it in Files and move it to Trash.

## Organize last week's screenshots

At the command prompt, try these requests in order.

1. **Find screenshots from last week** searches the default screenshot Pictures folder for visible PNG, JPEG and WebP files whose names start with “Screenshot” or “Screen shot”. Last week means the previous Monday through Sunday by local modification date. All matches start selected. **Enter** toggles a row. Filtering leaves the selection intact. Press **Esc** to clear a filter and again to return to the prompt.
2. **Move them into a new folder called Website** shows the chosen files and new folder under Pictures. Review and approve the move. An existing folder with that name blocks it. If a move stops partway through, check the completed count and inspect both folders before starting a new search. To reverse a move, select the moved files and move them back in Files.
3. **Compress that folder** reviews just the new folder and the files that were moved. Approve to create `Website.zip` beside it. To archive a search selection directly, use **Compress them** after step 1.

These requests run locally. The selection lasts five minutes and stays separate from ordinary Find results. A completed move starts a fresh five-minute window. The console checks desktop privacy, file identities and destinations again before acting. A replacement, a new file in the moved folder, loss of private desktop access or an expired selection requires a fresh review. Failed actions never retry automatically.

## Limits

- The screenshot search checks the Pictures folder itself, up to 4,096 directory entries and 64 matches. It stops if a limit would leave the results incomplete.
- Select up to 64 items in one folder. An archive can contain up to 512 entries including folders, 16 levels deep. The archive, its expanded file data and the uncompressed TAR stream must each fit in 32 MiB. ZIP supports stored and Deflate entries.
- Hidden or credential-related names, private locations, links, special files, encrypted entries, ambiguous paths and parent traversal are refused. The name checks cannot identify sensitive content inside an ordinary document. Review what you include.
- Archive results are staged privately on the destination drive and published together without replacement. Extracted files and folders receive private permissions. Lumen never runs archive contents. Use Files for larger jobs, additional formats or another extraction destination.
