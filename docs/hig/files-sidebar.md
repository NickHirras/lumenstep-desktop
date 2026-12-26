# Files sidebar

Apply [Sidebar Favorites](controls.md#sidebar-favorites), [drag and drop](README.md#drag-and-drop) and [collisions and moves](workflows.md#collisions-and-moves) together.

## A Favorite is a shortcut

A person dragging Android over Documents in **Favorites** is choosing where Android should appear in the list. The heading, rows, gaps and space after the last shortcut all use that same rule. Show an insertion line at the nearest boundary and name the action, for example **Add Android to Favorites**. Crossing a row center changes the insertion position. It never changes the gesture into a file transfer.

* Insert folders in drag order. Reposition existing shortcuts without duplicating them. A file or mixed selection is ineligible as a group. Keep files, the current view and transfer history intact.
* Allow reorder by dragging a shortcut, using its context menu or opening it and pressing Ctrl+Shift+Up or Ctrl+Shift+Down. Escape cancels a reorder. Announce the committed result and preserve the open folder.
* To transfer content, drop on a folder in the main view, a tab, a breadcrumb or a separate **Locations** row. Outline that destination and show **Move to Documents** or **Copy to Documents** before release. Without a drag, use Cut or Copy and then **Paste Into Folder** from the destination's context menu in the sidebar or the list, or open the destination and Paste.
* A drag that rests on the middle of a shortcut, or anywhere on a Locations row, [opens it](README.md#drag-and-drop) after `time.springOpen`. That is navigation, never a transfer.
* A source badge can show the item type and count. The destination owns the operation. Revalidate the destination, action and eligibility on release. Cancel if the preview no longer applies.

## A sidebar entry takes folder commands

A person who has copied files should not have to open a place just to paste into it. The context menu of a Favorite or Location offers **Open**, **Open in New Tab**, **Open Beside**, **Copy**, **Paste Into Folder** and **Copy Path**, the same commands a folder has in the list, followed by the entry's own shortcut, Dock and eject commands. Paste Into Folder is disabled when the clipboard holds no files or the place cannot be written. Trash offers **Empty Trash…** with the usual review. Recents offers only the Open commands. The view stays where it is.

## Recents

Help people return to a document even when they have forgotten its name or location. Put a removable clock shortcut above Home in new personal profiles. Preserve saved Favorites, including an empty list. **Go → Recents** always works. Opening Files still starts at Home unless the person asked to restore tabs or open another location.

* Count successful, intentional opens, saves and exports. Opening an archive counts once. A selection, Quick Look, session restoration, background edit, extraction or bulk transfer must never push documents down the list. Never scan folders to infer usage from modification times.
* Group by local calendar day and order by last use. Show enough of the containing path to distinguish equal names, including in compact layouts and accessible labels. Search names and paths together. Keep rows steady after Open. Refresh or revisit to adopt a new order.
* Identify Recents as the current location. **Reveal in Folder** (Alt+Up) selects the real file. Back restores search, selection and scroll. Support Quick Look, copying and Open Beside. Do not offer a paste destination or destructive file commands here. **Remove from Recents** only forgets history.
* Keep history local and bounded. Respect private bookmarks, excluded folders and the history switch in every consumer. Never wake a network mount or mount a device to populate history. **System Settings → Privacy** explains retention, exclusions and clearing. Clearing or disabling history must not edit documents or another desktop's bookmarks. Unpinning Recents only changes the sidebar.

**Acceptance.** Open two same-named documents under different projects, then build a project and extract an archive. Only deliberate interactions appear. Search by project and filename, preview a match, reveal it and go Back. Try Delete, then remove the entry and verify the file remains. Unpin, reopen through Go and restore the shortcut. Exclude a folder, clear history, disable recording, open a file and enable recording again. Old and disabled-period entries stay absent in Files and the Dock. Repeat with keyboard navigation, compact layout, both appearances and reduced motion.

## An attached volume has its own row

A person who plugs in a USB stick looks for its name. List each attached volume under **Locations** by that name, with a drive symbol and a trailing eject button that is always visible. An opened [disk image](workflows.md#disk-images) is a volume too, with the archive symbol. Keep the row selected while any folder inside the volume is open. A volume is a local filesystem, so it accepts drops and transfers like any other Location.

* Eject from the row button, the row's context menu or **File → Eject** (Ctrl+E) for the volume that holds the open folder. All three do the same thing. The button acts on release over itself.
* Leave the volume before releasing it. Say **Ejecting Name…** while the request runs and dim the button. Say **Name can be removed** only after the system confirms, or **Name is closed** for an image, which has nothing to unplug. Remove the row when the volume is gone, in every window.
* If the volume is busy, keep the row and say what to do: **Name is in use. Close its files and try again.** Never force a release.
* A window showing a volume that disappears, by eject or by pulling the plug, returns to Home.

## A network folder is a Location

Offer **Connect to Server…** in Locations, the compact Places menu and Go (Ctrl+K). Accept pasted addresses in the location field too. For Windows shares, let someone start with just a computer name and choose a folder. Keep sign-in separate from the address. Warn before an unencrypted connection and let the person cancel while a server answers.

Give each connection one named row with its protocol, a persistent disconnect button and the usual folder commands. Keep the row selected down the folder tree. Disconnect works like Eject, with wording that says what happened to the connection. Saving an address, saving a password and keeping a folder in Favorites are independent choices.

**Acceptance.** Run `bash files/network-ui-test`. Open a shared subfolder, copy in a file, disconnect and find the saved address. Start again from a computer name. Cancel an SFTP sign-in and reconnect. Decline an unencrypted connection, then connect as a guest using the keyboard. Open FTPS and both plain and secure WebDAV folders. Check a narrow window and repeat in dark appearance.

## Selection stays readable

Draw names in ink with a persistent selection mark. Keep keyboard focus and insertion feedback separate. A redraw of the search editor, including the blinking caret, must leave the current folder and selected items intact. Respect the dirty region through every nested graphics state, even when a pane intersects none of it.

## Acceptance

1. Select Android in the list while its parent is active in Favorites. Hover the active row, focus Search, wait for the caret and return to the list. Both names remain readable in light and dark appearances with contrasting and near-background accents.
2. Drag Android to the middle of Documents in Favorites. Release, repeat at another position and cancel a reorder. Verify one shortcut and unchanged source and destination folders. Drag a file and a mixed group to the same Favorite. Neither starts a job.
3. Drag Android onto the Documents folder in the main view on the same writable volume. Verify the named move preview, the moved contents and Undo. A directory URL with a trailing slash must retain its drag-start identity. Changed sources still fail validation.
4. Hold the pointer still over Documents in the main view. Press Ctrl and check that **Move to Documents** changes to **Copy to Documents**. Release Ctrl and check that Move returns. Press Ctrl again and drop. Verify both copies. Ctrl over Favorites must still create only a shortcut.

5. With a sample volume listed, open it from its row and check the row stays selected in a subfolder. Press its eject button while the volume is busy. The view returns to Home, the row stays and the status names the volume and the remedy. Eject again and check the progress message, the confirmation and that the row leaves every window. Repeat with Ctrl+E from inside a second volume. Press the button, drag away and release. Nothing happens.

6. Copy files, then open the context menu of a Favorite other than the open folder and choose **Paste Into Folder**. The files arrive there and the view stays put. With nothing copied the command is disabled. Choose **Copy** on the same entry and paste it into another folder.
7. Drag a file from the list and rest it on a Favorite, then on a folder in the list. Each opens after a moment, and dropping on the empty area moves the file there. Drag a folder across Favorites without resting: the insertion line follows and nothing opens.

Run `bash files/run-verify workflow` for cases 6 and 7.

Run `bash files/volume-ui-test` for the volume walkthrough with a stand-in release command, in both appearances with `LUMEN_TEST_APPEARANCE=dark`.

Run `bash files/run-verify sidebar` against a native desktop image. The [backend probe](../../wayland/clip-test.m) exercises the empty and disjoint drawing regions independently.
