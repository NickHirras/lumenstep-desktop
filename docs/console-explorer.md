# Browse files in Lumen

Type `/files` in the [console](console.md) to start in your project or home folder. Use `/files browse ~/Downloads` to start somewhere else. Quote a path that contains spaces, as in `/files browse "~/Design reviews"`. The shorter `/files PATH` still opens a folder or reveals a file in the desktop Files app.

## Find and inspect a file

| To do this | Use |
| --- | --- |
| Focus an item | Click its name or use ↑ and ↓. Home, End, Page Up and Page Down work too. |
| Expand a folder in place | Click its triangle or press →. Press → again to reach its first child. ← collapses a branch or returns to its parent. |
| Enter a folder or open a document in its default app | Double-click its name or press Enter. Use Files to inspect launchers and executable files. |
| Go up one folder | Backspace or **u** |
| Jump to a folder | **g** or Ctrl+L, then enter a path. Use **~** for home. |
| Filter names in the current folder | **/**, type part of the name and press Enter. Esc clears the filter. |
| Inspect a file | Space for [Quick Look](console-quicklook.md). Space again returns to the same row. |
| See size, modification time and permissions | **i**. On a folder, **i** or Space measures its contents. Wider terminals also show details beside the tree. |
| Show the focused item in Files | **r** |
| See actions | Right-click a row or press Tab. Double-click a command or press Enter to choose it. |
| Refresh the folder | **f** or F5 |

The tree reads at most 4,096 entries per listing. A **+** after the count means the list was limited. Size checks inspect up to 512 entries without reading file contents. A **partial** result counts only the files measured. This can happen when a folder contains hidden or unreadable items, links, another volume or more entries than the limit.

## Change files

For one file, focus its row. For several, click the checkboxes or use Ctrl+click. **x** toggles a mark and advances to the next row. **j** and **k** move down and up without losing marks. Shift+click selects a range. Ctrl+A selects the listed files. Esc clears marks.

1. Choose **Copy** (**c**), **Move** (**m**), **Rename** (**n** or F2) or **Move to Trash** (**t** or Delete).
2. For a copy or move, click a visible destination folder or type an existing folder path. A relative path starts in the selected files’ folder. For a rename, edit the filename. Ctrl+U clears the field. Press Enter for review.
3. Check the source, destination and names. Scroll with ↑ and ↓ if needed. **Enter and Esc cancel** at review. To continue, click the named action or press **Tab**, then **Space**. Restore a trashed file from **Files → Trash**.

A batch can contain up to 64 regular files from one folder. Rename works on one file. Copies hold up to 64 MiB total and create private files readable and writable by you. Move and Trash require the same filesystem. Use Files for folders, larger transfers, cross-drive moves and destinations that do not support atomic publication.

The explorer checks for changed files and destinations before applying a review. It never replaces an existing file or offers permanent deletion. A batch stops on the first failure and reports how many items completed. Check the destination before trying the remaining files again.

The explorer skips hidden entries, credential names, special files and links. It clears the list and cancels pending reviews if it loses private desktop access. Browsing and marking files do not send them to an assistant.
