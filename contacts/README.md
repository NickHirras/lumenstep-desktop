# Contacts (LumenContacts)

Run `./lumen desktop-native` and click Contacts to use the native Wayland backend. Run `./contacts/run live` from an X11 or XWayland session, or `./contacts/run test` for local interactions and persistence under Xvfb.

![Contacts with an address book list and editable person card](../docs/screenshots/tour/contacts.webp)

Contacts uses the unified 48-unit header (`LMHeaderLeadingInset()` to `width - 164`), `ContactCollection : LMRowList` with hover washes and traveling leading selection bars, compressed monogram/photo avatars, `LMTransition` card ↔ edit switches, an `LMSegments`-driven **Merge Contacts** workflow, shape-morphing `LMLoadingIndicator` feedback for contact saves/lookups, and wavy `LMProgress` pagination/vCard import progress.

The three panes collapse to a list and card or one page at a time. Each pane scrolls independently, with Save and Cancel kept in reach. F6 moves between panes. Use the arrows to select a contact, Ctrl+Down to move focus without changing selection, and Return to open the focused card. Tab moves through fields and controls. Ctrl+F searches, Ctrl+N creates, Ctrl+E edits and Ctrl+S saves. Escape clears search, returns to the previous page or cancels editing. Closing the window (Ctrl+W, Ctrl+Q or header Close) flushes any unfinished contact edit or new list draft to local recovery and exits immediately with no prompt, restoring it on next launch. Contacts asks to close without saving only if writing the local recovery checkpoint fails while unsaved draft edits exist.

`LumenContacts` (`LumenContacts.app/LumenContacts`) is a standalone GNUstep AppKit + LumenKit application loading the Lumen GNUstep theme. Its first-party local address book (`LMAddresses`) stores records atomically in `~/GNUstep/Library/LumenContacts/AddressBook.plist` and automatically imports existing local contacts and groups from `~/GNUstep/Library/Addresses/` on first launch when `AddressBook.plist` does not yet exist. Demo seeding runs only when `LUMEN_PERSONAL` is unset and the address book is empty.

* **Lists and Favorites** filter the local address book. Create a list in the sidebar footer. Star a contact from its card or editor and use the checkboxes to update list membership.
* **Search** matches local names, companies, job titles, email addresses, phone numbers, notes and addresses regardless of case or diacritics.
* **Contact cards** show names, work details, contact methods, notes, lists and photos. Copy individual values from the card, or press **Ctrl+P** (**File → Print…**) to print either the **Selected Contact** card or a formatted **Contact Directory** for the active list or book. In the editor, choose or clear a local photo. Initials stand in for missing photos.
* **Import, Export and Merge** work with vCards and local duplicates. Import one or more contacts into the local book, export the selected contact from its card or the Person menu, or use **Merge** (`Ctrl+M`) to absorb another local contact into the selected card while keeping a 30-day recovery copy in Trash (`Ctrl+Z` undoes both steps together). Opening a `.vcf` or `.vcard` (`text/vcard`) file from Files or another app forwards to a running Contacts instance over `org.freedesktop.Application` (or launches Contacts), switches cleanly to the local address book if an online book is active, and imports with full Undo support without interrupting an in-progress edit, merge or review. A file that cannot be read, or is larger than 64 MB, is counted in the result. Local exports use `ADVCFConverter` with photo data (and vCard 2.1, 3.0 and 4.0 imports). Online exports use vCard 3.0.
* **Online address books** appear below Favorites, grouped by account. Select a book and type to search it, including records outside the current page. The card shows its owning account, multiple email addresses, phone numbers, job title, organization and notes. A lock indicates a read-only directory. Choose **Create** or **Save** to apply changes directly to the displayed account. Deleting a contact still asks for confirmation. Start with a name, primary email or mobile number. **Add work details** reveals Company and Job title when the book supports both. Existing work details appear automatically in the editor. Imports, photos, lists and favorites stay local. See [Online Accounts](../google/README.md).

Selecting an online book or returning to Contacts asks Evolution Data Server to sync that book in the background. Clicking the same book again also requests a check. A short cooldown combines repeated requests. One follow-up checks for changes made during that cooldown. Contacts then relies on local address-book notifications while idle. The selected card updates in place. An open edit form keeps your input until you save or cancel.

For Google accounts, pausing on a card also checks its individual version on an unmetered connection. This can show an edit from another device before the whole address book catches up. **Edit** includes the existing email addresses shown on the card (up to four). Changing one leaves the others intact.

Use the trash button on a writable online card and confirm once. For a verified Google card, Contacts hides it locally and queues the deletion. If Google has a later edit, the card returns for review. If Contacts cannot confirm delivery, check Google Contacts. The service never automatically repeats an uncertain deletion.

Use **×** to clear a search and type another name immediately. Contacts fetches the next 100 online results when about 50 rows remain below the visible list.

**File → Keep on Desktop** places the selected contact on the desktop with their name, email, phone and city. Online contacts do not include a city.

## Opening one contact

`contacts/start -SelectContact <id, email or name>` opens that card in a new or already running Contacts. It clears a search or list that hides the contact. An online contact opens once its address book answers. A large book is searched for the name. If an edit is open, Contacts keeps it and asks you to finish first.

Activities, the Assistant and `lumen-mcp` use the same route through `open_contact` on `org.lumenstep.MCP`, with `contact_id` and `query`. `GetContext` reports the selected card’s `contact_id`.

## Recovery

Use Ctrl+Z and Ctrl+Shift+Z to undo and redo local contact changes while the window is open. The Trash button and View → Trash show deleted local contacts, including their expiry. Deleting, merging, redoing a delete and undoing a restore first save a recovery copy. Trash and unfinished edits share 32 MB. When a copy does not fit, Contacts names the oldest entries that would have to go and asks before deleting them for good. A contact too large for Trash can be deleted without a copy, after a warning. Restore recreates the contact in the local book and restores memberships in surviving lists (`ADAddressBook` assigns a fresh ID). Entries expire after 30 days. Contacts checks expiry at launch and when using Trash. It does not run a background cleanup service. The account provider controls online retention.

Contacts stores unfinished contact edits, in-progress new list drafts and local Trash together in a private, unencrypted checkpoint at `~/.local/state/lumenstep/contacts/recovery.plist`. The file can contain personal information and photos. Closing Contacts mid-edit or while naming a new list preserves the draft silently and restores it on relaunch; if flushing the recovery file fails while unsaved draft edits exist, Contacts offers Cancel or Close Without Saving. If the file is unreadable or its format is unsupported, Contacts explains how to reopen it and allows browsing and export without replacing the file.

If the address book itself cannot be read, Contacts says so and shows an empty list. Its file is renamed to `AddressBook.unreadable-….plist` in the same folder before the first save, never written over.

A draft that comes back opens in the editor with the caret where it was. Under the form it says **Draft kept on this computer. Not in your account yet.**, or **Not saved yet.** in the local address book. Nothing reaches the account until you choose **Create** or **Save**, and **Cancel** discards the draft. If the account is not available when Contacts opens, no editor can open for it. The status line says the draft is kept, **Review** shows what was typed and offers **Discard Draft** and **Accounts…**, and the draft opens again once the account is back.

An online draft stays with its original account and address book. Save checks access, record identity and revision. If the server changed another field, review the merged draft. When both versions changed the same field, choose which value to keep. Save again after review. If a book loses support for work details, Company and Job title remain available to copy. Save stays disabled. You can close and reopen with the draft intact.

When the service refuses a save, nothing was saved. The draft stays open and **Save** works again. An unconfirmed save or deletion needs an independent check of the original account. Use Review to inspect the local copy or open Online Accounts. Discard Copy removes only that local recovery record. Opening Contacts, signing in or receiving a refresh does not repeat a write.

## Disposable checks

* `./contacts/run test` covers local actions and relaunch. A test-only bundle rejects saves. The recovery fixture also verifies Undo and Redo across Trash operations, 29- and 31-day samples, frictionless close and relaunch recovery for mid-edit contacts and new list drafts, checkpoint-failure close review, unreadable files, malformed names, addresses and lists, and newer formats. Screenshots and vCards go to `build/contacts/`.
* `bash calendar/test-deep-links` opens exact contacts, local and online, on native Wayland.
* `bash contacts/online-test` and `LUMEN_TEST_APPEARANCE=dark bash contacts/online-test` exercise 10,000 synthetic contacts, then leave an unsaved online contact by Close, Quit, the session ending and the window's Close button, and open Contacts with its account away and with the accounts service stopped. The stand-in for the accounts must receive no write from any of it. Captures go to `build/contacts-online/` and `build/contacts-online-dark/`.
* `CONTACTS_RECOVERY_ONLY=1 bash contacts/online-test` checks duplicate names, reverse ordering, a fourth page search round trip, access changes, conflicting fields and a dropped acknowledgement followed by a stale cache and relaunch. The fixture asserts the complete outgoing values and exactly one mutation.
* Set `LUMEN_TEST_IMAGE` to a private desktop image with the accessibility test dependencies and run `bash contacts/native-test` for native Wayland pointer and keyboard checks, AT-SPI and Orca focus, compact editing and a dark, scaled, reduced-motion relaunch. Captures go to `build/contacts-native/`.
