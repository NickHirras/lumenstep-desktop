# Mail

[The launcher](start) opens LumenMail for connected accounts in a personal LumenStep login and for local mbox mailboxes in preview or local-mail mode. [LumenMail.m](LumenMail.m) contains the reader, composer and mailbox views. [LMailCore.m](LMailCore.m) handles addresses, local drafts and mbox parsing with sidecar flag persistence. The app talks to the [account service](../google/README.md) through [AccountClient](../kit/AccountClient.h).

![LumenMail displaying a message with attachments and the global menu](../docs/screenshots/tour/mail.webp)

`LumenMail` uses the unified 48-unit header, `LMControlMotion` action pills, `LMSegments` Reading Settings popover, `LMDrawStar` pop animation, dark-mode-safe `LMConfigureTextViewLinks`, delayed `LMLoadingIndicator` body/send feedback and wavy `LMProgress` mailbox sync seams, and owner-bound `LMReview` confirmations.

Click **Mail** beside the system star for **Reading Settings…**, **Accounts…** and **Quit Mail**. Use **File** for New Message, Get New Mail and Open Local Mail.

## Read and navigate

Drag either divider to resize the folders or messages. Click its arrow or drag past the minimum to fold that pane. Use the edge arrow to reopen it. **View → Toggle Sidebar** (**Ctrl+B**) makes room for the message, and **View → Reset Sidebar** restores the original widths.

With both panes enabled at the default text size, Mail shows three panes from 872 units, two from 680 and one below 680. Portrait windows show one page at a time. Returning to a wide window restores your chosen widths and folds. Open **Folders** to change mailbox when the folders are hidden. Use the arrows to select a message, Return to enter the reader and Escape to return. Ctrl+F searches the mailbox. Focusing the search bar opens inline quick filters (**From…**, **Subject…**, **Date ▾**, **Unread**, **Starred**, **Attachment**) and, when available, an **Inbox / All Mail** scope toggle. You can also type operators directly (`from:`, `to:`, `subject:`, `is:unread`, `is:starred`, `has:attachment`, `after:`, `before:`, `on:`) or date phrases (`3/19/2026`, `March`, `last month`, `today`), turn suggestions into removable chips (click a chip's prefix to cycle **From/Subject/To** or **On/After/Before**), and press Backspace on an empty input to remove the last chip. Press Escape or clear the search to return to the previous folder, selection and scroll position. In HTML, Tab and Shift+Tab move between links and Return opens the selected link under your Reading Settings.

Use **View → Zoom In** (**Ctrl++** or **Ctrl+=**), **Zoom Out** (**Ctrl+−**), or pinch or Ctrl+scroll over the message body. Plain text wraps at the new size. Formatted messages keep their layout and inline pictures. Pan wide content with the horizontal scrollbar, two-finger scroll or Shift+scroll. Mail remembers your reading zoom across messages and launches. Choose the percentage in the header or press **Ctrl+0** to return to 100% of your usual reading size. Zoom uses the message already on screen and applies only to reading.

Choose an attachment to save it to Downloads, or use **Message → Save Attachments**. Duplicate names get a number. The banner that confirms the save has **Open**, and choosing a saved attachment again opens that copy instead of saving another. Opening goes through the [shared opener](../open/README.md): if no app on the computer opens that kind of file, a sheet says so and leads to the Store. An active save finishes even if you close the last window. Press **Ctrl+P** (**File → Print…** or **Message → Print Message…**) to print the selected message—with paginated **Formatted HTML** or **Plain Text** layout and envelope headers—or the active composer draft. Mail’s status area shows the current account, sync information and results without moving the message.

**File → Keep on Desktop** places a [desktop widget](../docs/hig/widgets.md) with the selected message's sender, subject and a plain-text excerpt. It is unavailable for drafts and restricted messages. In Local Mail the widget follows replies in the same mailbox. A message from an online account keeps the text it had when pinned. **Reply Draft** opens an unsent message. Drop files on the widget to copy them into a new entry in **Unsent Drafts**, with the same limits as **Attach**. Nothing is sent from the desktop.

### Drawing a formatted message

Mail’s layout helper produces a static PDF with the pictures allowed by Reading Settings. A later layout can fill in pictures that arrived while the message was open. Scrolling and zooming never request a picture. A worker opens its own copy of the PDF for drawing so the main thread can still use the original for selection, links and accessible text.

The reader keeps a page preview for movement and one sharper area around the viewport. Their budgets are six and ten megapixels respectively, about 48 MiB combined in RGB. Only one render can be in flight per reader. The sharper pass waits for the pinch to end and the viewport to hold still for a scroll sample. Replacing or clearing the layout and closing the window drop the rasters. If Poppler is already drawing, its result is discarded when it returns.

## Summarize on this device

Press **Ctrl+Shift+S**, choose **Message → Summarize** or use **Summarize** beside Mark Read. A card above the message shows three or four points and names the model that wrote them. **Copy Summary** copies plain text. **Dismiss** or Escape removes the card. In a narrow window that has no room for the button, use the menu or the shortcut.

* **Private.** Only an installed **On This Device** model runs, in a sandbox without network access. Mail never uses a cloud model, a subscription command or a local model server for this. Message text goes to [local_summarize.py](../desktop/local_summarize.py) through a pipe, never as an argument or a file.
* **Short-lived.** The summary stays in memory. It goes away, and any work stops, when you choose another message or folder, lock the screen, close the window or quit.
* **Without a model.** The card offers **Set Up On-Device Models…** and **Ask Assistant…**, which puts the message in an unsent Assistant draft. Nothing is sent until you review and send it there.
* **Unavailable** for unsent drafts, restricted messages, encrypted text, messages that have not loaded and while the screen is locked. A long message is summarized in parts, and very long text is cut off first.

[LMSummary.h](LMSummary.h) is the card. Reader uses the same one.

## Send to Notes

Choose **Message → Send to Notes** to save the subject and a link to the message in the private Notes Inbox. Mail leaves out the body, recipients and attachments. This command requires Notes and a message with a stable ID. Drafts and restricted messages are excluded. To save an excerpt instead, select the text, press **Super+/** and choose **Add to Notes…**. Review the selection and choose **Accept** or **Dismiss**.

In Notes, choose **Note → Capture Details… → Open in Mail**. A local link follows the Message-ID across mailbox files. An online link identifies both the folder and the message. Moving or deleting online mail can break its link. Mail never substitutes a subject match for a missing linked message.

## Opening one message

`mail/start -SelectMessage <id or subject>` opens that message in a new or already running Mail. An id is one of:

- `mbox:<file>:<position>` for a message in a mailbox file on this computer
- a Message-ID, for local mailboxes
- the account service’s own id, for an online message

A position changes when mail is deleted or filed. If the subject is also known, Mail follows the subject to the message’s new place. Mail searches the named folder first, then the inboxes and the other folders. While Mail shows online accounts, an `mbox:` id opens in a separate Local Mail window.

Activities, the Assistant and `lumen-mcp` use the same route through `open_message` on `org.lumenstep.MCP`, with `message_id`, `folder` and `query`.

## New mail

In a personal login, press **Super+N** or click the bell beside the clock. New replies with the same conversation reference share one row per inbox. Choose a row and press Right to see the participants, Left to collapse, Return to open the newest message or Delete to dismiss the newest notification. None of these actions marks messages read or deletes them. **Show new activity** refreshes the open list. **Do Not Disturb** silences the panel cue while keeping history.

The shell checks the newest 50 headers in each enabled inbox about once a minute and after account updates, even with Mail closed. The first page establishes a baseline. A burst larger than a page or a mailbox reset can leave no matching message, in which case the next page becomes the new baseline without an alert. Only the app name and a generic cue appear on the panel. The shared [notification center](../docs/notifications.md) keeps up to 200 ordinary entries in session memory and resets when the shell restarts. Change Mail delivery under **System Settings → Notifications**.

## Drafts and delivery

Start with **File → New Message** or open a `mailto:` link from another app. External `mailto:` URIs forward to an already running LumenMail instance over `org.freedesktop.Application` (or launch Mail when closed), prefilling a new composer window with `to`, `cc`, `bcc`, `subject` and `body` while stripping header control characters and ignoring unsafe parameters such as `attach`; Mail never auto-sends. The composer sends plain text to up to 20 people across **To**, **Cc** and **Bcc**, separated by commas. Choose **Cc/Bcc** beside **To** to show both rows. **Reply All** fills **Cc** with everybody else who received the message and leaves out your own addresses. **Forward** copies the message’s attachments into the draft and names any that do not fit in 5 MB. With no mail account the draft still saves, and **Accounts…** takes the place of **Send** until there is one. **On this computer → Unsent Drafts** holds local drafts, including recovered work. The folder stays in place when empty. **Discard** acts at once. **Undo** in the main window or **Edit → Undo Discard Draft** brings the message back. Discarded drafts stay on this computer for 30 days, so Undo also works after Mail was closed.

Use **Attach** (Ctrl+U) or drop files on the composer to add up to 20 regular files, 5 MiB combined. The private draft holds copies. Changing or deleting a source file does not change what will be sent. Choose a file in the attachment list and use **Remove** to take it out. Remove unavailable items before sending. To replace one, attach it again after fixing access.

**Send** (Ctrl+Return) sends the message with its attachments. When the mail server cannot be reached, nothing is sent and the message waits in Outbox. Mail checks SMTP sign-in every 30 seconds without submitting message data and sends this exact message once when the server answers. Closing the message or every Mail window does not stop that: Mail stays running and Activities shows **Waiting to send mail**, with Show and Cancel. **Cancel** or editing returns the message to drafts, including during a check. A rejected sign-in or certificate error ends the wait and brings the message back for review. Quitting Mail leaves it paused in Outbox.

**Outbox** in the composer parks a prepared message for later. Open **On this computer → Outbox**, choose the message and select **Review**. **Resume Sending** submits it once. **Cancel** or editing returns it to drafts. A restart, sign-in or account refresh never submits parked messages.

Mail records the pending attempt before asking the account service to send. A definite rejection offers **Retry Failed**. For an interrupted or unconfirmed attempt, **Check Sent** opens the original account’s Sent folder when available. Confirm the outcome with the provider before composing another copy. A missing Sent copy alone cannot establish that delivery failed.

Existing private draft JSON files remain readable. New entries store the body caret, delivery state and any failure reason. Mail refuses an oversized checkpoint above 8 MiB instead of truncating it. A failed save blocks Send and Close until the draft can be preserved or explicitly discarded.

**Local Mail** opens local mbox mailboxes in `LumenMail` (`--local-mail`, `-LOCALMAILDIR <dir>`, or `LUMEN_MAIL_LOCAL_DIR`). The offline preview also runs `LumenMail` natively against seeded fictional mbox files.

## Testing

Run these commands from the repository root.

- `bash calendar/test-deep-links` opens exact messages, local and online, on native Wayland.
- `bash mail/paint-bench` runs a synthetic HTML newsletter with ten large inline pictures through the offline layout helper and the real document view. It uses a local `localhost/lumen-desktop` image and Xvfb, with networking disabled. Set `LUMEN_TEST_IMAGE` to the same image ID for comparisons. It writes timings and screenshots to a new folder in `build/`. Compare the 95th percentile and worst synchronous update for scrolling at 100%, pinching from 50% to 350% and scrolling at 350%. Check that every update follows the gesture, the final text is sharp in the same position and the following scroll reaches another picture. The time to finish the sharp image is reported separately. These timings measure software rendering through the window flush. Actual display presentation depends on the compositor and hardware.
- `./lumen mail-test` builds and exercises the offline preview, including reading zoom, reflow and reset.
- `bash mail/summary-test` drives summaries by keyboard and AT-SPI with a stand-in for the model: every state, privacy, locking, cancellation, text size, right to left, narrow windows and dark appearance. It uses `localhost/lumen-desktop`, builds no image and writes screenshots to `build/mail-summary/`. `/usr/bin/python3 -m unittest desktop/test_local_summarize.py` with `PYTHONPATH=desktop` covers the helper.
- After [building the account test image](../docs/connected-apps.md#repeat-the-isolated-checks), run `bash mail/online-test` for LumenMail with synthetic accounts. Its local PDF fixture covers formatted zoom, pan, gesture cancellation, selection and links. Use `LUMEN_TEST_APPEARANCE=dark bash mail/online-test` for dark mode.
- `bash google/connected-test` exercises the packaged apps on a private Wayland desktop. Run `LUMEN_MAIL_NOTIFICATIONS_TEST=1 bash google/connected-test` to verify grouping and activation with a synthetic burst.
- For native keyboard, live appearance, AT-SPI, Orca focus and clean exit, build the theme and run `bash mail/native-test` with `LUMEN_TEST_IMAGE` set to the image described in [desktop/accessibility-test](../desktop/accessibility-test). The test runs a private labwc seat and a fake account service with external networking disabled.
