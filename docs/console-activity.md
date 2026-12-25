# Activity in the Lumen console

Open **/activity** to see recent changes in this console pane, newest first.
Try **/activity quiet** to find Do Not Disturb changes, or **/activity build failed**
to find failed builds. For work still in progress on the desktop, use **/jobs**.

| Action | How |
| --- | --- |
| Find a change | Type to filter the list. Start with **/** or **Ctrl+F** to type shortcut letters literally. Search by action, outcome, setting value or date such as `2026-12-24`. |
| Inspect | Use the arrows, wheel or a click to select a row. **Enter** or a double-click shows the local date and time, available before and after values, and individual plan outcomes. Scroll long details with **Page Up** and **Page Down**. |
| See available actions | Press **→** or right-click the row. |
| Review undo | Press **u** outside the filter or in details. Read the list of changes to reverse. Only **y** in that review starts undo. **Esc** cancels. |
| Draft again | Press **r** where offered. Edit the new prompt or discard it. Running it still takes **Return** and any usual review, including the checkout review for builds and tests. |
| Go back | **Esc** or **←** closes one level, clears a filter and finally leaves Activity. |

## What undo can restore

Lumen keeps a one-use receipt for a reversible command. This includes changes to
appearance, Do Not Disturb, the default audio output and its volume or mute state,
workspace switches, selected power controls and reviewed scenes. A shell that
was already running during an upgrade may need a new login to issue receipts
for direct commands.

Restoring tabs, a project or a session appears as **Restore desk**. Any desktop
steps have their own entry. Undoing those steps leaves the restored tabs open.
Completed file operations show the action only. To recover a trashed file,
open **Files → Trash**.

A reviewed plan has one row. Undo walks its reversible steps backwards. Opened
apps and documents stay open. A Bluetooth connection or a stand-alone window
arrangement has no receipt. A newer scene replaces the previous scene's receipt.
**/undo** and **/undo plan** use the same underlying checks as Activity.

The desktop checks the receipt and current target before restoring a setting.
It keeps later edits. If a device disappears, the shell reconnects or a receipt
expires, check the current state before making a fresh change. A failed attempt
can consume the receipt. **Esc** during a batch stops after the current step.
The remaining receipts stay available. **Requested** means a service still
needs to confirm the result. Check the device before relying on the new value.

## What stays private

Activity keeps up to 128 entries in memory for the current pane. Switching
console sessions or closing the pane clears the list. Opening a saved session
doesn't restore activity. The list uses fixed descriptions and selected setting
values. It leaves out conversation text, file paths, device and workspace
names, scene names, raw command lines and service output. Build and test entries
show the task and outcome. Inspect the output in the job panel before closing it.

Only selected settings and known build and test tasks can fill a new prompt.
A plan, scene, device selection or private argument is never replayed from the
timeline. The list covers supported console actions, so changes made elsewhere
may only become apparent when undo checks the current state.
