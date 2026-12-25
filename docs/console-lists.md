# Search actions and mark rows in Lumen

Open [the console](console.md) and type `/windows`. Focus a window and press **→**. Type **move** to narrow its actions, press **→** again and type part of a workspace name. Check the destination before pressing **Enter**. To edit the command first, press **Tab**.

## Find an action

Each menu keeps its own search. Matches are underlined, including on monochrome terminals. Type several words in any order. **Backspace** removes a character and **Ctrl+U** clears the search. **Esc** clears the current action search first, then backs out one menu at a time. Press **←** or click the back arrow to leave a menu directly. The original list filter stays in place.

Use **↑** and **↓** or the wheel to move. Click to select, then press **Enter** or double-click to choose. Right-click a row to see its actions. A scrollbar click moves the cursor. Pasting cannot choose an action or approve a review.

## Work with several apps or windows

In `/apps` or `/windows`, press **Ctrl+Space** to mark the focused row. Use the arrows to move to another row and mark it too. A check mark shows each member of the group. In the windows dashboard, the first mark opens the list.

| To do this | Use |
| --- | --- |
| Toggle one mark | Ctrl+Space or Ctrl+click |
| Extend or shrink a range | Shift+click or Shift+↑/↓ when the terminal sends those keys |
| Mark every matching row | Ctrl+A |
| See actions for the visible marks | → or Enter, or right-click a marked row |
| Return to one row | Esc in the list, or click a row |

Right-clicking outside the group opens actions for that row alone. Filtering can hide marks. The count shows how many visible marks will participate. Clear the filter to see hidden marks again. If a target disappears or the available actions change while a menu is open, select again before continuing.

* **Apps** — Choose **Review launch** to prepare a [desktop plan](console.md#plan-a-desktop-task) with a step for each marked app, up to 32. With more marks, narrow the list first. **Draft one launch** fills the prompt with a single app ID.
* **Windows** — Mark two windows on the current workspace and display. Choose **Review left/right** or **Review top/bottom**. The first window in list order takes the left or top side. The plan checks the live layout before moving either window. Choose **Inspect windows** for any group size to draft a focus or workspace move for a specific window.

A proposal opens in the plan editor. Inspect the targets and continue to review before approving. **Esc** backs out. An editable draft waits at the prompt until you submit it.

For folder browsing and file batches, see [the file explorer](console-explorer.md).
