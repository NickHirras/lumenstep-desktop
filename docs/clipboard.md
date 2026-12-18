# Clipboard History

**Super+V** opens a searchable list. You can also use the star menu or **Edit → Paste from History…** in a participating text field. The first time, choose **Enable Clipboard History**. Nothing you copied before then enters the list. Only the on/off choice carries over between personal logins. Preview and demo changes last for that session.

Search for any part of the text, including lines beyond the preview. Use ↑ and ↓ to choose a result, then press Return or double-click. **Paste** inserts it once into the original selection. If the app, document or selection changed, the insertion is canceled. **Copy** puts the text on the ordinary clipboard. In other apps, use their usual shortcut to paste. **Escape** cancels. **Delete** forgets one entry. **Clear History** forgets the list and leaves the current clipboard alone.

## What stays private

* The list keeps the 20 most recent different pieces of plain text up to 64 KiB each. Copying exactly the same text brings it back to the top. Larger copies, images, file lists, drags and merely selected text stay out. Previews recognize links, six-digit hex colors and line breaks locally. They never open a link.
* **Unmarked secrets can appear.** LumenStep skips offers marked private or sensitive, including password manager hints. Other apps decide which labels to supply. If you often copy passwords or confidential text, leave history off.
* Locking the screen, ending the session, stopping the service or turning off history clears the list and search. Copies made while locked stay out. Apps keep any text you already pasted, just as with ordinary Paste.

## Integration and checks

The [seat helper](../desktop/clipboard-seat.c) observes the explicit selection using Wayland data control v1 on the session’s own seat. It reads eligible UTF-8 offers asynchronously with a 1.5 second deadline, in copy order. Mark private Wayland offers with `application/x-lumen-sensitive` alongside their normal types. Native apps can declare the same private type on the general pasteboard. The [shell](../desktop/clipboard.py) passes only commands, preference state and compositor identity. The [picker](../desktop/LumenClipboard.m) receives a snapshot over an inherited socket and acts on entry IDs. Its query never leaves the picker.

[Native destinations](../desktop/LumenMenus.m) keep the original view, selection and revision in the app. Editors that reuse one view for multiple documents can also supply `lumenInsertionIdentity`, as [Editor](../editor/LEViews.m) does. The shell checks the focused compositor view and process again after dismissal. The app verifies keyboard focus and its original insertion point before using its text insertion path. There is no keystroke injection.

Run `bash desktop/clipboard-test` with the desktop image available. It uses rootless Podman, a private headless compositor, fake offers, a disposable profile and both shell renderers. Screenshots go in `build/clipboard/`. See the [acceptance cases](hig/README.md#clipboard-history).
