# Mail

[The launcher](start) opens LumenMail in a personal LumenStep login. [LumenMail.m](LumenMail.m) contains the reader, composer and mailbox views. [LMailCore.m](LMailCore.m) handles addresses and local drafts. The app talks to the [account service](../google/README.md) through [AccountClient](../kit/AccountClient.h).

Click **Mail** beside the system star for **Reading Settings…**, **Accounts…** and **Quit Mail**. Use **File** for New Message, Get New Mail and Open Local Mail.

## Read and navigate

At the default text size Mail shows three panes from 872 units, two from 680 and one below 680. Open **Folders** to change mailbox in a narrower window. Use the arrows to select a message, Return to enter the reader and Escape to return. Ctrl+F searches the mailbox. Clear the query to return to the previous selection and scroll position. In HTML, Tab and Shift+Tab move between links and Return opens the selected link under your Reading Settings.

Choose an attachment to save it to Downloads, or use **Message → Save Attachments**. Duplicate names get a number. An active save finishes even if you close the last window. Mail’s status area shows the current account, sync information and results without moving the message.

## Drafts and delivery

Start with **File → New Message**. The composer supports one recipient and a plain-text body. **On this computer → Unsent Drafts** holds local drafts, including recovered work. The folder stays in place when empty. Use **Edit → Undo Discard Draft** during the same session to restore a discarded message.

**Outbox** in the composer parks a prepared message for later. Open **On this computer → Outbox**, choose the message and select **Review**. **Resume Sending** submits it once. **Cancel** or editing returns it to drafts. A restart, sign-in or account refresh never sends mail. The account service does not currently expose an authoritative SMTP reconnect event, so even in the same session queued messages require manual resumption.

Mail records the pending attempt before asking the account service to send. A definite rejection offers **Retry Failed**. For an interrupted or unconfirmed attempt, **Check Sent** opens the original account’s Sent folder when available. Confirm the outcome with the provider before composing another copy. A missing Sent copy alone cannot establish that delivery failed.

Existing private draft JSON files remain readable. New entries store the body caret, delivery state and any failure reason. Mail refuses an oversized checkpoint above 8 MiB instead of truncating it. A failed save blocks Send and Close until the draft can be preserved or explicitly discarded.

**Local Mail** opens existing local mailboxes in GNUMail. The offline preview also uses GNUMail with fictional messages. [MailDemo.m](MailDemo.m) is the plug-in for those windows.

## Testing

Run these commands from the repository root.

- `./lumen mail-test` builds and exercises the offline preview.
- After [building the account test image](../docs/connected-apps.md#repeat-the-isolated-checks), run `bash mail/online-test` for LumenMail with synthetic accounts. Use `LUMEN_TEST_APPEARANCE=dark bash mail/online-test` for dark mode.
- `bash google/connected-test` exercises the packaged apps on a private Wayland desktop.
- For native keyboard, live appearance, AT-SPI and clean exit, build the theme and run `bash mail/native-test` with `LUMEN_TEST_IMAGE` set to the image described in [desktop/accessibility-test](../desktop/accessibility-test). The test runs a private labwc seat and a fake account service with external networking disabled.
