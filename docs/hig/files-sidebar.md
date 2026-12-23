# Files sidebar

Apply [Sidebar Favorites](controls.md#sidebar-favorites), [drag and drop](README.md#drag-and-drop) and [collisions and moves](workflows.md#collisions-and-moves) together.

## A Favorite is a shortcut

A person dragging Android over Documents in **Favorites** is choosing where Android should appear in the list. The heading, rows, gaps and space after the last shortcut all use that same rule. Show an insertion line at the nearest boundary and name the action, for example **Add Android to Favorites**. Crossing a row center changes the insertion position. It never changes the gesture into a file transfer.

* Insert folders in drag order. Reposition existing shortcuts without duplicating them. A file or mixed selection is ineligible as a group. Keep files, the current view and transfer history intact.
* Allow reorder by dragging a shortcut, using its context menu or opening it and pressing Ctrl+Shift+Up or Ctrl+Shift+Down. Escape cancels a reorder. Announce the committed result and preserve the open folder.
* To transfer content, drop on a folder in the main view, a tab, a breadcrumb or a separate **Locations** row. Outline that destination and show **Move to Documents** or **Copy to Documents** before release. For the keyboard path use Cut or Copy, open the destination and Paste.
* A source badge can show the item type and count. The destination owns the operation. Revalidate the destination, action and eligibility on release. Cancel if the preview no longer applies.

## An attached volume has its own row

A person who plugs in a USB stick looks for its name. List each attached volume under **Locations** by that name, with a drive symbol and a trailing eject button that is always visible. Keep the row selected while any folder inside the volume is open. A volume is a local filesystem, so it accepts drops and transfers like any other Location.

* Eject from the row button, the row's context menu or **File → Eject** (Ctrl+E) for the volume that holds the open folder. All three do the same thing. The button acts on release over itself.
* Leave the volume before releasing it. Say **Ejecting Name…** while the request runs and dim the button. Say **Name can be removed** only after the system confirms. Remove the row when the volume is gone, in every window.
* If the volume is busy, keep the row and say what to do: **Name is in use. Close its files and try again.** Never force a release.
* A window showing a volume that disappears, by eject or by pulling the plug, returns to Home.

## Selection stays readable

Draw names in ink with a persistent selection mark. Keep keyboard focus and insertion feedback separate. A redraw of the search editor, including the blinking caret, must leave the current folder and selected items intact. Respect the dirty region through every nested graphics state, even when a pane intersects none of it.

## Acceptance

1. Select Android in the list while its parent is active in Favorites. Hover the active row, focus Search, wait for the caret and return to the list. Both names remain readable in light and dark appearances with contrasting and near-background accents.
2. Drag Android to the middle of Documents in Favorites. Release, repeat at another position and cancel a reorder. Verify one shortcut and unchanged source and destination folders. Drag a file and a mixed group to the same Favorite. Neither starts a job.
3. Drag Android onto the Documents folder in the main view on the same writable volume. Verify the named move preview, the moved contents and Undo. A directory URL with a trailing slash must retain its drag-start identity. Changed sources still fail validation.
4. Hold the pointer still over Documents in the main view. Press Ctrl and check that **Move to Documents** changes to **Copy to Documents**. Release Ctrl and check that Move returns. Press Ctrl again and drop. Verify both copies. Ctrl over Favorites must still create only a shortcut.

5. With a sample volume listed, open it from its row and check the row stays selected in a subfolder. Press its eject button while the volume is busy. The view returns to Home, the row stays and the status names the volume and the remedy. Eject again and check the progress message, the confirmation and that the row leaves every window. Repeat with Ctrl+E from inside a second volume. Press the button, drag away and release. Nothing happens.

Run `bash files/volume-ui-test` for the volume walkthrough with a stand-in release command, in both appearances with `LUMEN_TEST_APPEARANCE=dark`.

Run `bash files/run-verify sidebar` against a native desktop image. The [backend probe](../../wayland/clip-test.m) exercises the empty and disjoint drawing regions independently.
