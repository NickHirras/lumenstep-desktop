# Online Accounts for LumenStep

The full Debian desktop includes **lumenstep-accounts**. It uses GNOME Online Accounts (GOA) and Evolution Data Server (EDS) without installing the GNOME desktop shell. No LumenStep Google Cloud registration or user-created API key is required. Google and the distribution's provider can still impose access policies and quotas. The demo and preview stay offline.

## Connect in an installed session

1. Sign in to **LumenStep**. You need a working default web browser, user D-Bus and an unlocked Secret Service keyring. Open **System Settings → Online Accounts → Open Online Accounts** or select **Online Accounts** from the LumenStep menu.
2. In the GNUstep panel choose **Manage Accounts**, add Google in the system provider dialog and complete consent. Return and choose **Reload**. Pick the account, enable only the services you want and reload when Evolution has populated its sources. These switches affect every app that uses the same GOA account.
3. Select the calendar and address book. Choose **Start sync** and open or restart Mail, Contacts and Calendar. Use each app's **Google** menu. Existing windows stay tied to their original account. Use **Sync now** to request a refresh and **Reload** to see status. The worker refreshes every five minutes. Closing the panel leaves it running. Start it explicitly each login.
4. For Drive, enable **Google Drive** and select **Mount in Files**. Mounted Google volumes appear in the Files sidebar. This works independently of starting sync. Debian 13's GVfs package includes the Google backend. Sid's tested gvfs-backends 1.62.0 lacks it. **Backend missing** means local Drive browsing is unavailable. Check the GVfs FUSE mount under `$XDG_RUNTIME_DIR/gvfs` and the user session if mounting fails.

| Service | What you can do |
| --- | --- |
| Mail | View up to 25 recent Inbox and 10 Sent messages, send plain text to one recipient, mark read or unread and toggle stars. Camel uses Gmail IMAP and SMTP over TLS with GOA OAuth. Messages above 12 MiB are skipped. No attachment editor or full mailbox mirror. |
| Contacts | View the chosen Evolution book. Create, edit or delete a contact. Edits cover names, first email and mobile phone. |
| Calendar | See the next 30 days, create events and edit or delete supported personal events. Recurrences and meetings with attendees or organizers are protected. Use ISO dates with an exclusive end or timestamps with timezone offsets. |
| Drive | Browse the mounted filesystem and copy files subject to GVfs permissions. This is online access. There is no offline mirror. Native Google document formats and some filesystem operations may be unsupported. Files operations can change remote data immediately, outside the sync approval queue. |

## Data and recovery

One account and source selection syncs at a time. Stop sync before switching. LumenStep asks you to review each queued mail, contact or calendar change. Check the account, target and values. Evolution can accept changes into its local cache before Google's server confirms them. If a result is unknown, check Google before re-entering it. Attempted changes are never blindly replayed by LumenStep. Evolution manages its own synchronization.

GOA owns the login and keyring. LumenStep stores plaintext snapshots, Camel data and queues under `~/.local/share/lumenstep/online-accounts/goa/`, separated by account and selection. Protect your user account and disk. The private session directory contains a socket, snapshots and mount metadata. Other processes running as you can access those files. EDS and GVfs can maintain their own caches.

**Stop sync** ends the LumenStep worker. Close app windows to clear displayed data. Drive mounts and other apps using GOA are independent. **Remove account** in the panel disconnects that GOA account system-wide and erases its LumenStep cache and pending queue. Removing an account externally may leave caches. Neither removes the originals at Google. Review access separately in [Google Account connections](https://myaccount.google.com/connections).

## Optional direct Google API client

The remaining setup and CLI commands are for developers who explicitly choose the standalone SDK integration or [read-only mode](#read-only-mode). Skip them for GOA. The separate `lumenstep-google` package supplies `lumenstep-accounts` as the installed equivalent of `./lumen accounts`. It uses a different login, profile and queue. Stop other sync sessions first. See [the optional registration checklist](RELEASE.md).

## Set up a development client

1. Run `./lumen desktop-native` from a Wayland session first to check the [desktop prerequisites](../README.md) and build the images. Close the nested desktop. The helper uses host Python 3.11+, trusted HTTPS roots and a graphical system browser on the same machine.
2. In a [Google Cloud project](https://console.cloud.google.com/), enable the Gmail API, People API and Google Calendar API as needed. Configure Google Auth Platform branding, audience and data access. For a personal external testing project, add your own account as a test user. Select only the scopes you plan to use for your chosen mode below.
3. Create a [Desktop app OAuth client](https://developers.google.com/identity/protocols/oauth2/native-app) under Clients and download its JSON. Keep it outside this checkout and all build contexts. Copy it locally, substituting the download path below. Remove the extra downloaded copy when done. Never paste credentials into chat or commit them.

```sh
install -d -m 700 "$HOME/.config/lumenstep"
install -m 600 /path/to/download.json "$HOME/.config/lumenstep/google-client.json"
```

Google may require verification before wider distribution. Review [Gmail scope restrictions](https://developers.google.com/workspace/gmail/api/auth/scopes) and your organization's OAuth rules. The desktop client is public. Its bundled client secret cannot establish the identity of the application.

## Two-way sync

The host needs a working Secret Service keyring on its user D-Bus, Zenity with text-info checkbox support and a browser. Install dependencies into the ignored project environment. Recreate it after cleaning the build directory.

```sh
python3 -m venv build/google-env
build/google-env/bin/python -m pip install -r google/requirements.txt
./lumen accounts
```

Select the services to connect in the host dialog, sign in and choose **Start Google sync**. You can also use the following commands from the repository root. Omit services you don't want.

```sh
./lumen accounts connect mail contacts calendar
./lumen accounts run
```

Choose **Google** in the focused app's global menu. The title shows the account, sync status and last successful fetch in UTC. The host refreshes at startup, every five minutes after the last cycle, on **Sync now** and after changes. It replaces a service's cache only after a successful pull. Changes outside the visible range disappear from that view. This is periodic polling without push notifications or incremental history tokens.

| App and Google scope suffix | Incoming data | Outgoing changes |
|---|---|---|
| Mail · `gmail.modify` | Up to 25 Inbox and 10 Sent messages, with read and star state. Sent-only rows follow the inbox. Plain text or snippet, no HTML rendering. | [Send](https://developers.google.com/workspace/gmail/api/guides/sending) a plain-text message to one address and [toggle labels](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/modify) for read and star state. No attachments, threaded replies, drafts or full mailbox mirror. |
| Contacts · `contacts` | All pages of saved contacts, names, email addresses and phone numbers. | Create, [edit](https://developers.google.com/people/api/rest/v1/people/updateContact) or delete. Editing affects the given and family names, first email and first phone. Additional addresses and numbers are preserved. |
| Calendar · `calendar.events` | Primary calendar, 30 days ahead, all result pages with recurring occurrences expanded. | Create, edit and delete personal events. An edit affects the selected occurrence. Events with guests, locked events, special event types and those organized by others are read-only. |

Use `YYYY-MM-DD` for both all-day dates with an exclusive end, or timestamps with offsets such as `2027-01-15T14:00:00-06:00` for both times. Enter a later end. Gmail expects one simple ASCII recipient address, a single-line subject and a nonempty body. Text details are capped at 32,768 characters, messages at 32,000 characters and socket requests at 64 KiB. A response above 12 MiB fails that service's refresh.

The helper requests `openid`, `https://www.googleapis.com/auth/userinfo.email` and each selected suffix prefixed by `https://www.googleapis.com/auth/`. These grants cover more data and actions than the app exposes. Google may require verification, particularly for Gmail. Enable only what you need.

### Review, offline use and recovery

**Queue save**, **Queue send**, delete and label actions go to the host outbox. Review the account, action, target and submitted values in the separate host window. Tick the confirmation box and select **Apply to Google** to authorize that change. Discard cancels the queued action. A queued action has no effect on Google until approved. The UI shows the last fetched state until the next successful refresh. People API results can lag after a write.

- `./lumen accounts run --offline` skips Google access and keyring lookup. It displays cached data and queues work for host review at the next online run. Prepare desktop images before going offline. The standard Podman build may need network access if layers are missing.
- `./lumen accounts status` lists the connected account, last refreshes and queued IDs without message contents. `./lumen accounts inspect ID` prints private details for recovery. Run it only in a trusted terminal.
- The queue accepts up to 50 entries. Failed requests stay local. A conflict or rejection requires checking the current data. An **unknown** result means a write might have succeeded. Check Google, including Sent, before recreating it. The service never automatically retries an attempted mutation. Close the session and use `./lumen accounts discard ID` to remove a local entry. Re-enter revised changes against fresh data.
- Calendar uses [conditional writes](https://developers.google.com/workspace/calendar/api/guides/version-resources) and contacts use source version checks. People delete has a small race between the preflight read and deletion. Gmail changes only the selected label. The local queue survives a restart. Unsaved editor text does not.
- Renew consent for the same account and service set with `connect`. To switch accounts or services, first close the desktop and use `./lumen accounts disconnect --erase-local-data`. This deletes the keyring item, cached data and queued work. It never deletes remote content. Revoke the grant separately in [Google Account connections](https://myaccount.google.com/connections).

### Architecture and privacy

The Python host uses Google's OAuth and API libraries with PKCE and a loopback redirect. It verifies the ID token and stores the refresh token in the host Secret Service. There is no plaintext credential fallback. The profile, SQLite cache and outbox are **plaintext** under the owner-only `~/.local/share/lumenstep/online-accounts/`. Protect the host account and disk.

The Objective-C apps read atomically replaced files and send limited commands through a Unix socket. The desktop receives only a read-only mount of the temporary `/tmp/lumen-accounts-*` directory. A socket works across this isolated container boundary without exposing the host session bus. **Every program in the nested session can read the shared data and submit requests for review.** Approve only changes you initiated. Credentials and the host database stay outside the desktop. Temporary files normally disappear on exit. A forced stop may leave them behind.

The [upstream Objective-C client](https://github.com/google/google-api-objectivec-client-for-rest/blob/60bda93280950831abfa8829ac65ee491b0033ea/Sources/Core/GTLRService.m#L16) failed a syntax-only build with the desktop image's GNUstep GCC flags at `TargetConditionals.h`. Its [network dependency](https://github.com/google/gtm-session-fetcher/blob/cf8a037b318923a97e56919c3c769b1f90e07428/Sources/Core/GTMSessionFetcher.m#L17) requires ARC, uses Objective-C blocks and calls Apple's `SecTrustEvaluateWithError`. This rules out an unchanged build on the tested toolchain. A port with a different runtime and transport is a separate project.

## Read-only mode

From the repository root, choose one or more services. For example, run either command below.

```sh
python3 google/launch.py calendar contacts
python3 google/launch.py mail contacts calendar
```

Select the account in your browser and approve the requested services within three minutes. Return to the desktop, open the corresponding app from the dock and choose **Google** in the global menu. Select a row to read its details or type to filter the snapshot. The window title shows the fetch time in UTC. Close the session and relaunch to refresh or switch accounts.

All scope names below have the prefix `https://www.googleapis.com/auth/`. Google grants access more broadly than the subset the helper reads.

| Argument and app | Scope | Data shown |
| --- | --- | --- |
| `mail` in Mail | `gmail.readonly` | Up to 25 [Inbox messages](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/list). [Message details](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/get) show subject, sender, date and the first inline plain-text body decoded as UTF-8, or a snippet. |
| `contacts` in Contacts | `contacts.readonly` | Up to ten pages of 100 [saved contacts](https://developers.google.com/people/api/rest/v1/people.connections/list), with names, email addresses and phone numbers. No directory or Other Contacts. |
| `calendar` in Calendar | `calendar.events.readonly` | First page of up to 250 [primary calendar events](https://developers.google.com/workspace/calendar/api/v3/reference/events/list) overlapping the next 30 days. Recurrences are expanded. Timed events keep API offsets. All-day end dates are exclusive. |

Results can be incomplete at these limits. Details are capped at 32,768 characters. HTML is never rendered and remote images are never loaded. Gmail full responses may contain inline attachment data in memory. The helper makes no attachment requests. No sending, marking as read, editing, synchronization or background polling is supported. The main app windows and editors still operate on fictional local data.

### Read-only privacy and troubleshooting

- Only the host helper contacts Google. It uses a random loopback port, a per-login state value and PKCE S256. The code exchange goes to Google's token endpoint. All data requests are HTTPS GETs to fixed Google hosts. Redirects fail closed. The helper saves no access or refresh tokens and passes no credentials to Podman.
- Snapshots are plaintext files with mode 0600 in a private 0700 directory under `/tmp/lumen-google-*`. The network-disabled container mounts that directory read-only. **Every process in that desktop can read the selected snapshots.** Run only trusted software. Other processes running as your host user can also read these files.
- Normal exit and Python exceptions remove the directory. A crash, forced termination or power loss may leave files behind. Inspect your own stale directories after the session stops and remove them. Deletion does not guarantee secure erasure. To withdraw the Google grant, use [Google Account connections](https://myaccount.google.com/connections). Removing the client file alone does not revoke access.
- Denied or partial consent, API errors and responses over 8 MiB abort the entire import. Retry with fewer services, especially for large mail. For HTTP 403 check enabled APIs, test users and admin restrictions. For callback failures check that the browser can reach the helper on 127.0.0.1. The ordinary desktop remains available without credentials.

## Offline checks

After `./lumen packages both`, run `bash google/check` and `LUMEN_TEST_IMAGE=localhost/lumen-goa-test bash google/build-test`. These exercise the packaged bridge, disposable Evolution sources, fake Camel credentials, GOA routing, Drive fixtures and native windows. Real Google sign-in and a live Drive mount need separate verification.

Use synthetic fixtures only. No personal account or live Google API requests are involved. The last two commands require a local `localhost/lumen-desktop` image and the built theme.

```sh
python3 -B google/test_launch.py -v
build/google-env/bin/python -B google/test_accounts.py -v
build/google-env/bin/python -B google/bridge-test.py
bash google/build-test
```

The tests cover OAuth and keyring mocks, SDK request construction, stale writes, host denial, crash recovery, cached reads, the real rootless Podman socket boundary, native forms in Xvfb and menu activation on headless Wayland with XWayland masked. Live Google sign-in, system keyring interaction, host confirmation dialogs and real account changes still require manual verification.
