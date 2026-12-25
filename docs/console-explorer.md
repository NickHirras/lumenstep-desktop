# Browse files in Lumen

Type `/files` in the [console](console.md) to start in your project or home folder. Use `/files browse ~/Downloads` to start somewhere else. Quote a path that contains spaces, as in `/files browse "~/Design reviews"`. The shorter `/files PATH` still opens a folder or reveals a file in the desktop Files app.

## Find and inspect a file

| To do this | Use |
| --- | --- |
| Focus an item | Click its name or use ↑ and ↓. Home, End, Page Up and Page Down work too. |
| Expand a folder in place | Click its triangle or press →. Press → again to reach its first child. ← collapses a branch or returns to its parent. |
| Enter a folder or open a document in its default app | Double-click its name or press Enter. Use Files to inspect launchers and executable files. |
| Go up one folder | Backspace or **u**. Click a folder in the path above the list, or press **b** and choose a parent folder. |
| Jump to a folder | **g** or Ctrl+L, then enter a path. Use **~** for home. |
| Filter names in the current folder | **/**, type part of the name and press Enter. Esc clears the filter. |
| Inspect a file | Space for [Quick Look](console-quicklook.md). Space again returns to the same row. |
| See size, modification time and permissions | **i**. On a folder, **i** or Space measures its contents. Wider terminals also show details beside the tree. |
| Show the focused item in Files | **r** |
| See actions | Right-click a row or press Tab. Double-click a command or press Enter to choose it. |
| Refresh the folder | **f** or F5 |

The tree reads at most 4,096 entries per listing. A **+** after the count means the list was limited. Size checks inspect up to 512 entries without reading file contents. A **partial** result counts only the files measured. This can happen when a folder contains hidden or unreadable items, links, another volume or more entries than the limit.

## Work in two folders

Focus a folder and press **p** to open it on the right. On a file, **p** opens another view of the current folder. Navigate each side independently. Click a row or a path, press **F6** or press **]** to switch. The solid bar marks the active row. Below 64 columns you see one side at a time. Press **p** again to keep just the active pane.

Mark files in the source pane, then press uppercase **C** to copy or **M** to move them to the other pane’s current folder. Check the full destination path at review. The highlighted row in the other pane can be a file or subfolder and does not change the destination.

## Compare and find duplicates

* Mark two files and press **=**, or focus a file in each pane and press **=**. Lumen compares up to 64 MiB in total. Small, readable text files show a line comparison with **−** for the first file and **+** for the second. Larger files, binary files and text that fails the preview checks show checksums when they differ.
* Press **d** to group files with matching contents in the active list. Expand branches or filter names first to change the scope. The check considers up to 512 listed files, reads only files with matching sizes and hashes at most 64 MiB. A partial result means a limit was reached or a file could not be checked.

Use ↑ and ↓ or the wheel to read results. Esc returns to the list with your selection intact. Both checks run locally and leave the files untouched.

## Change files

For one file, focus its row. For several, click the checkboxes or use Ctrl+click. **x** toggles a mark and advances to the next row. **j** and **k** move down and up without losing marks. Shift+click selects a range. Ctrl+A selects the listed files. Esc clears marks.

1. Choose **Copy** (**c**), **Move** (**m**), **Rename** (**n** or F2) or **Move to Trash** (**t** or Delete).
2. For a copy or move, click a visible destination folder or type an existing folder path. A relative path starts in the selected files’ folder. For a rename, edit the filename or the batch pattern. Ctrl+U clears the field. Press Enter for review.
3. Check the source, destination and each before-and-after name. Scroll with ↑ and ↓ if needed. **Enter and Esc cancel** at review. To continue, click the named action or press **Tab**, then **Space**.

For a batch rename, use `{n}` for a two-digit number in list order, `{name}` for the original name without its last extension, and `{ext}` for that extension including the dot. For example, `Trip {n}{ext}` gives `Trip 01.jpg` and `Trip 02.png`. Include `{n}` or `{name}` and check that every new name is unique.

When a name is in use, compare the paths, dates and sizes. **k Keep Both** proposes a numbered name. **s Skip** leaves the source in place. For several conflicts, **e Each** lets you decide individually and ← goes back. Enter chooses Keep Both unless the existing file has the same size and modification time, in which case it skips. These choices lead to a new review. If you skip every file, nothing changes.

To browse an archive, focus it and press **a**. Use uppercase **A** to compress the selection.

## Undo and restore

Press **z** or **Ctrl+Z** to review undo, or **Z** to review redo. Tab shows the action name and file count. Undoing a copy moves the copy to Trash. Undoing a move or rename returns files to their previous location and names. Lumen keeps up to 32 steps while this explorer stays open. A new change clears redo. On partial completion only verified results enter history. If a file changed, Lumen stops so you can inspect it.

Press uppercase **T** to browse the home Trash, including files from earlier sessions. Press **i** to see the original path and deletion time. Mark files from one original folder and press **R** or Enter to review restoring them. If the folder is gone, or you want a different destination, use **m Restore To** and enter an existing folder. A name collision offers the same choices as a move. Press **T** to return to your panes. Desktop **Files → Trash** also handles folders and other drives.

## Limits and privacy

A batch can contain up to 64 regular files from one folder. Copies hold up to 64 MiB total and create private files readable and writable by you. Move and Trash require the same filesystem. Use Files for folders, larger transfers, cross-drive moves and destinations that do not support atomic publication.

The explorer checks for changed files and destinations before applying a review. It never replaces an existing file or offers permanent deletion. A batch stops on the first failure and reports how many items completed. Check the destination before trying the remaining files again.

The explorer skips hidden entries, credential names, special files and links. It clears both panes, comparisons and undo history and cancels pending reviews if it loses private desktop access. Browsing and marking files do not send them to an assistant.
