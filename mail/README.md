# Mail

[The launcher](start) opens LumenMail in a personal LumenStep login. [LumenMail.m](LumenMail.m) contains the reader, composer and mailbox views. [LMailCore.m](LMailCore.m) handles addresses and local drafts. The app talks to the [account service](../google/README.md) through [AccountClient](../kit/AccountClient.h).

Click **Mail** beside the system star for **Reading Settings…**, **Accounts…** and **Quit Mail**. Use **File** for New Message, Get New Mail and Open Local Mail.

**Send** submits the plain-text message once. The installed composer keeps the draft until the outgoing server accepts it. If Mail cannot confirm delivery, check Sent before trying again.

**Local Mail** opens existing local mailboxes in GNUMail. The offline preview also uses GNUMail with fictional messages. [MailDemo.m](MailDemo.m) is the plug-in for those windows.

## Testing

Run these commands from the repository root.

- `./lumen mail-test` builds and exercises the offline preview.
- After [building the account test image](../docs/connected-apps.md#repeat-the-isolated-checks), run `bash mail/online-test` for LumenMail with synthetic accounts. Use `LUMEN_TEST_APPEARANCE=dark bash mail/online-test` for dark mode.
- `bash google/connected-test` exercises the packaged apps on a private Wayland desktop.
