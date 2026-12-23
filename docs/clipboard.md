# Clipboard History

**Super+V** opens a searchable list. You can also use the star menu, **Edit → Paste from History…** (or the right-click menu in a participating text field), or the clipboard button in the top panel while history is enabled. The first time, choose **Enable Clipboard History**. Nothing you copied before then enters the list. In personal logins, both your settings and your history carry over across logins, crashes and reboots by default; turn off **System Settings → Clipboard → Keep history across logins** to keep history in memory only. Preview and demo changes stay in memory for that session.

While history is enabled, the top-panel clipboard button opens **Clipboard History** on click, shows inner lines and an accessible count when items are stored, and opens **System Settings → Clipboard** on right-click. Turn off **System Settings → Clipboard → Show in top panel** if you prefer keyboard and menu access only.

Search for any part of the text, including lines beyond the preview, or for words inside a copied screenshot. Use ↑ and ↓ to choose a result, then press Return or double-click. **Paste** inserts it once into the original selection. If the app, document or selection changed, the insertion is canceled. **Copy** puts the text on the ordinary clipboard. In other apps, use their usual shortcut to paste. **Escape** cancels. **Delete** forgets one entry. **Clear History** forgets everything that isn’t pinned and leaves the current clipboard alone. Choose it again to clear the pins too.

| Press | To |
|---|---|
| **Return** | Paste, or copy when the app can’t take a direct paste |
| **Shift+Return** | Paste or copy clean text |
| **Ctrl+P** | Pin or unpin |
| **Ctrl+Shift+C** | Copy the text in an image |
| **Ctrl+Shift+A** | Ask Assistant about the item |
| **Ctrl+R** | Reveal or hide a secret |
| **Delete** | Forget the item |

**Pin** keeps up to eight items above the list, across newer copies and logins. Pins count toward the 20 items. Return still starts on your newest copy.

**Paste Plain** removes terminal colors and other control codes, and blank lines at either end. For JSON on a single line the button reads **Format JSON** and lays it out over several lines, keeping the order of keys and every digit. The entry itself keeps the original.

**Ask Assistant…** opens a new conversation in Assistant with the item attached. Nothing is sent until you choose Send. An image is attached as a fresh PNG, up to 2048 pixels on its long side, without its location or camera metadata.

## Recall a screenshot or photo

With history enabled, copied PNG and JPEG images appear alongside text. Search for **image**, **PNG**, **JPEG** or a dimension such as **1920**. Choose a thumbnail and press **Return** for **Copy Image**, then **Ctrl+V** in an app that accepts images. The original bytes, including any embedded metadata, go back on the clipboard. You can even recall a screenshot after deleting the saved file. Copying a file in Files gives you a file reference and stays out of history.

LumenStep reads English text in copied images on this computer, a moment after the image appears in the list. Search for any word you remember from the screenshot. The row shows the line that matched, and **Copy Extracted Text** puts all of it on the clipboard. Up to 4 KiB of text is kept per image, saved and deleted together with the image.

Turn off **System Settings → Clipboard → Remember Images** to forget the images and keep the text. The usual clipboard stays available. Turning it back on starts with the next copy.

## What stays private

* The list keeps up to 20 different items. Copying the same bytes brings an item back to the top. Plain text is limited to 64 KiB per copy. Images may be up to 16 MiB each, 24 million pixels and 16,384 pixels on either side. Older images drop off first when the combined image data exceeds 48 MiB. Oversized copies, drags and merely selected text stay out. Previews recognize links, six-digit hex colors and line breaks locally. They never open a link.
* **Recognized secrets are never saved.** Private keys, common API keys and access tokens, signed JSON Web Tokens, `Authorization: Bearer` headers, assignments such as `PASSWORD=…`, and links with a password in them show a masked label and **Secret · 5m · RAM only**. They are forgotten after five minutes, and always when the screen locks. Paste and Copy still give you the real text. Secrets can’t be pinned or sent to Assistant. A secret you already pasted, or that is still on the clipboard, stays there.
* **Other unmarked secrets can appear.** Recognition goes by shape, so an ordinary password on its own looks like any other word. LumenStep also skips offers marked private or sensitive, including password manager hints. Other apps decide which labels to supply. A screenshot that shows a recognized key keeps no extracted text and can’t go to Assistant, but the image itself stays in the list. If you often copy passwords, confidential text or sensitive screenshots, leave history off or turn off **Keep history across logins**.
* With **System Settings → Clipboard → Keep history across logins** enabled (the default in personal sessions), the seat helper saves committed items atomically in a user-private (`0700` / `0600`) directory under `$XDG_STATE_HOME/lumenstep/clipboard-history/` so they survive logout, crashes and reboot. Turn **Keep history across logins** off to keep history in RAM only and erase any saved copy immediately. Locking the screen dismisses an open picker and ignores copies made while locked; turn on **System Settings → Clipboard → Clear when screen locks** to empty both memory and saved history on lock, pins included. Turning off Clipboard History, clearing history, deleting an item or turning off **Remember Images** updates or erases the saved store immediately. Apps keep any text you already pasted, just as with ordinary Paste.

## Integration and checks

The [seat helper](../desktop/clipboard-seat.c) observes the explicit selection using Wayland data control v1 on the session’s own seat. It reads eligible offers asynchronously and preserves copy order. Text has a 1.5 second deadline. Up to two image transfers can run at once with five seconds to receive the data and a separate 4.5-second deadline for validation. A [short-lived helper](../desktop/clipboard-preview.c) validates images and builds small thumbnails under memory and CPU limits. The dimensions, format, thumbnail and recognized text go to the picker. Mark private Wayland offers with `application/x-lumen-sensitive` alongside their normal types. Native apps can declare the same private type on the general pasteboard. The [shell](../desktop/clipboard.py) passes only commands, preference state, item counts and compositor identity over a private runtime socket so a restarted shell can reconnect without receiving clipboard bytes. The [picker](../desktop/LumenClipboard.m) receives a snapshot over an inherited socket and acts on entry IDs. Its query never leaves the picker.

The seat helper classifies each text copy before it enters the list. A recognized secret lives in one entry with its own five-minute timer. The store skips that entry, and loading a store drops secrets that an earlier version saved. The picker receives only the masked label until you choose **Reveal**. The helper, not the picker, refuses to pin or stage it.

Text recognition runs one image at a time at low priority, with four seconds of processor and wall time. The same short-lived helper decodes the image, then hands Tesseract plain gray pixels. A lock stops it, and it resumes after unlock. An image that runs out of time stays usable and is tried again at the next login. Pin state and recognized text use spare bytes in the saved index, so the store keeps its format.

**Ask Assistant…** writes one `stage_attachment` request to `$LUMEN_ASSISTANT_SOCKET`, or to `lumen-assistant.sock` in the session’s runtime directory, after checking that the same user owns the other end. A staged image is a `0600` file in its own `0700` folder, where Assistant removes it if you discard the draft.

[Native destinations](../desktop/LumenMenus.m) keep the original view, selection and revision in the app. Editors that reuse one view for multiple documents can also supply `lumenInsertionIdentity`, as [Editor](../editor/LEViews.m) does. The shell checks the focused compositor view and process again after dismissal. The app verifies keyboard focus and its original insertion point before using its text insertion path. There is no keystroke injection.

Run `bash desktop/clipboard-test` with the desktop image available. It uses rootless Podman, a private headless compositor, fake offers, a disposable profile and the shell. The two scenarios run side by side on two cores, and `bash desktop/clipboard-test SmartClipboard` runs one alone. Screenshots go in `build/clipboard/Clipboard/` and `build/clipboard/SmartClipboard/`. See the [acceptance cases](hig/README.md#clipboard-history).
