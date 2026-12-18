# Contacts (AddressManager)

Run `./lumen desktop-native` and click Contacts to use the native Wayland backend. Run `./contacts/run live` from an X11 or XWayland session, or `./contacts/run test` to exercise all features and persistence under Xvfb.

The contact list, detail card and edit form scroll independently in short windows. Scroll the right pane to reach list membership and the Done button. After building the desktop image, run `bash desktop/compact-test` for a disposable Wayland check of the Contacts and Calendar panes and the Camera and Activity Monitor inspectors. Before and after screenshots go to `build/compact/`.

Close the main window with the header button or Ctrl+W. Contacts quits through AddressManager so it can finish saving. If you have an unfinished contact or list, save or cancel it first. The native `google/connected-test` checks the header button, and `contacts/online-test` checks keyboard close, unsaved fields and reopening.

Debian's AddressManager executable runs with the Lumen GNUstep theme and the `ContactsDemo.bundle` AppKit bundle (`contacts/ContactsDemo.m`), backed by `libAddresses` (`ADAddressBook`, `ADPerson`, `ADGroup`, `ADVCFConverter`). Demo seeding (`contacts/Seed.m`) runs only when `LUMEN_PERSONAL` is unset and the address book is empty:

- **Group sidebar & list management**: Filter by `All Contacts`, sorted `ADGroup` lists (`Family`, `Friends`, `Studio`, plus custom lists), or `Favorites`. Create new lists inline via `+ New list` in the sidebar footer.
- **Quick search**: Live case- and diacritic-insensitive filtering across name, company, job title, email, phone, notes, and address (`/` focuses search, `Escape` clears).
- **Avatars**: Renders circular aspect-fill contact photos stored in `ADImageProperty` across the list, detail card, and edit header, falling back to pastel initials avatars when no photo is set. Choose or clear a photo in edit mode (`Photo…`).
- **Card editing**: Edit or create contacts (name, job title, company, email, phone, notes), toggle favorite status, assign/unassign list memberships via clickable chips, attach or remove a photo, or delete an existing contact. Changes persist via `[ADAddressBook save]`.
- **Favorites**: Star contacts directly from the detail card or edit form (persisted via `LumenFavorite` on `ADPerson`), with star indicators in the contact list and a dedicated `Favorites` sidebar filter.
- **vCard import & export**: Export the selected contact to `.vcf` (including embedded photo data via `ADVCFConverter`, or RFC 2426 vCard 3.0 for online contacts) using the toolbar/card export button or `Person → Export…`, and import single- or multi-contact `.vcf` files into the local book via `Import` or `Person → Import…`.
- **Online address books** appear below Favorites, grouped by account. Select a book and type to search it, including records outside the current page. The card shows its owning account, multiple email addresses, phone numbers, job title, organization and notes. A lock indicates a read-only directory. Choose **Create** or **Save** to apply changes directly to the displayed account. Deleting a contact still asks for confirmation. Start with a name, primary email or mobile number. **Add work details** reveals Company and Job title when the book supports both. Existing work details appear automatically in the editor. Imports, photos, lists and favorites stay local. See [Online Accounts](../google/README.md).

Selecting an online book or returning to Contacts asks Evolution Data Server to sync that book in the background. Clicking the same book again also requests a check. A short cooldown combines repeated requests. One follow-up checks for changes made during that cooldown. Contacts then relies on local address-book notifications while idle. The selected card updates in place. An open edit form keeps your input until you save or cancel.

For Google accounts, pausing on a card also checks its individual version on an unmetered connection. This can show an edit from another device before the whole address book catches up. **Edit** includes the existing email addresses shown on the card (up to four). Changing one leaves the others intact.

Use the trash button on a writable online card and confirm once. For a verified Google card, Contacts hides it locally and queues the deletion. If Google has a later edit, the card returns for review. If Contacts cannot confirm delivery, check Google Contacts. The service never automatically repeats an uncertain deletion.

Use **×** to clear a search and type another name immediately. Contacts fetches the next 100 online results when about 50 rows remain below the visible list.

Local test screenshots and vCards go to `build/contacts/`. Run `bash contacts/online-test` and `LUMEN_TEST_APPEARANCE=dark bash contacts/online-test` for the 10,000-contact fixture. These tests delay the next page by one second and check that clearing a search restores the full book. Captures go to `build/contacts-online/` and `build/contacts-online-dark/`.
