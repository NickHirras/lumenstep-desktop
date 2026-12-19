# Clipboard History

**Super+V** opens a searchable list. You can also use the star menu, **Edit → Paste from History…** (or the right-click menu in a participating text field), or the clipboard button in the top panel while history is enabled. The first time, choose **Enable Clipboard History**. Nothing you copied before then enters the list. Only your settings carry over between personal logins. Preview and demo changes last for that session.

While history is enabled, the top-panel clipboard button opens **Clipboard History** on click, shows inner lines and an accessible count when items are stored, and opens **System Settings → Clipboard** on right-click. Turn off **System Settings → Clipboard → Show in top panel** if you prefer keyboard and menu access only.

Search for any part of the text, including lines beyond the preview. Use ↑ and ↓ to choose a result, then press Return or double-click. **Paste** inserts it once into the original selection. If the app, document or selection changed, the insertion is canceled. **Copy** puts the text on the ordinary clipboard. In other apps, use their usual shortcut to paste. **Escape** cancels. **Delete** forgets one entry. **Clear History** forgets the list and leaves the current clipboard alone.

## Recall a screenshot or photo

With history enabled, copied PNG and JPEG images appear alongside text. Search for **image**, **PNG**, **JPEG** or a dimension such as **1920**. Choose a thumbnail and press **Return** for **Copy Image**, then **Ctrl+V** in an app that accepts images. The original bytes, including any embedded metadata, go back on the clipboard. You can even recall a screenshot after deleting the saved file. Copying a file in Files gives you a file reference and stays out of history.

Turn off **System Settings → Clipboard → Remember Images** to forget the images and keep the text. The usual clipboard stays available. Turning it back on starts with the next copy.

## What stays private

* The list keeps up to 20 different items in memory. Copying the same bytes brings an item back to the top. Plain text is limited to 64 KiB per copy. Images may be up to 16 MiB each, 24 million pixels and 16,384 pixels on either side. Older images drop off first when the combined image data exceeds 48 MiB. Oversized copies, drags and merely selected text stay out. Previews recognize links, six-digit hex colors and line breaks locally. They never open a link.
* **Unmarked secrets can appear.** LumenStep skips offers marked private or sensitive, including password manager hints. Other apps decide which labels to supply. If you often copy passwords, confidential text or sensitive screenshots, leave history off.
* History stays in RAM only—never written to disk—and survives screen locks and abnormal shell restarts during your login. Locking the screen dismisses an open picker and ignores copies made while locked; turn on **System Settings → Clipboard → Clear when screen locks** to empty the list on lock as well. Signing out, stopping the seat helper or turning off history clears the list and search. Apps keep any text you already pasted, just as with ordinary Paste.

## Integration and checks

The [seat helper](../desktop/clipboard-seat.c) observes the explicit selection using Wayland data control v1 on the session’s own seat. It reads eligible offers asynchronously and preserves copy order. Text has a 1.5 second deadline. Up to two image transfers can run at once with five seconds to receive the data and a separate 4.5-second deadline for validation. A [short-lived helper](../desktop/clipboard-preview.c) validates images and builds small thumbnails under memory and CPU limits. Only the dimensions, format and thumbnail go to the picker. Mark private Wayland offers with `application/x-lumen-sensitive` alongside their normal types. Native apps can declare the same private type on the general pasteboard. The [shell](../desktop/clipboard.py) passes only commands, preference state, item counts and compositor identity over a private runtime socket so a restarted shell can reconnect without receiving clipboard bytes. The [picker](../desktop/LumenClipboard.m) receives a snapshot over an inherited socket and acts on entry IDs. Its query never leaves the picker.

[Native destinations](../desktop/LumenMenus.m) keep the original view, selection and revision in the app. Editors that reuse one view for multiple documents can also supply `lumenInsertionIdentity`, as [Editor](../editor/LEViews.m) does. The shell checks the focused compositor view and process again after dismissal. The app verifies keyboard focus and its original insertion point before using its text insertion path. There is no keystroke injection.

Run `bash desktop/clipboard-test` with the desktop image available. It uses rootless Podman, a private headless compositor, fake offers, a disposable profile and both shell renderers. Screenshots go in `build/clipboard/`. See the [acceptance cases](hig/README.md#clipboard-history).
