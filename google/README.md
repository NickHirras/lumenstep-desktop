# Google views in the native desktop

The normal desktop runs the offline demo. Use the separate launcher below for a one-time, read-only snapshot from one Google account. It works with the nested native Wayland desktop. Standalone app demos and the system login session have no Google launcher.

## Set up once

1. Run `./lumen desktop-native` from a Wayland session first to check the [desktop prerequisites](../README.md) and build the images. Close the nested desktop. The helper uses host Python 3.10+ with its standard library, trusted HTTPS roots and a graphical system browser on the same machine.
2. In a [Google Cloud project](https://console.cloud.google.com/), enable the Gmail API, People API and Google Calendar API as needed. Configure Google Auth Platform branding, audience and data access. For a personal external testing project, add your own account as a test user. Select only the scopes you plan to use from the table below.
3. Create a [Desktop app OAuth client](https://developers.google.com/identity/protocols/oauth2/native-app) under Clients and download its JSON. Keep it outside this checkout and all build contexts. Copy it locally, substituting the download path below. Remove the extra downloaded copy when done. Never paste credentials into chat or commit them.

```sh
install -d -m 700 "$HOME/.config/lumenstep"
install -m 600 /path/to/download.json "$HOME/.config/lumenstep/google-client.json"
```

Google may require verification before wider distribution. Review [Gmail scope restrictions](https://developers.google.com/workspace/gmail/api/auth/scopes) and your organization's OAuth rules. The desktop client is public. Its bundled client secret cannot establish the identity of the application.

## Launch and view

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

## Privacy and troubleshooting

- Only the host helper contacts Google. It uses a random loopback port, a per-login state value and PKCE S256. The code exchange goes to Google's token endpoint. All data requests are HTTPS GETs to fixed Google hosts. Redirects fail closed. The helper saves no access or refresh tokens and passes no credentials to Podman.
- Snapshots are plaintext files with mode 0600 in a private 0700 directory under `/tmp/lumen-google-*`. The network-disabled container mounts that directory read-only. **Every process in that desktop can read the selected snapshots.** Run only trusted software. Other processes running as your host user can also read these files.
- Normal exit and Python exceptions remove the directory. A crash, forced termination or power loss may leave files behind. Inspect your own stale directories after the session stops and remove them. Deletion does not guarantee secure erasure. To withdraw the Google grant, use [Google Account connections](https://myaccount.google.com/connections). Removing the client file alone does not revoke access.
- Denied or partial consent, API errors and responses over 8 MiB abort the entire import. Retry with fewer services, especially for large mail. For HTTP 403 check enabled APIs, test users and admin restrictions. For callback failures check that the browser can reach the helper on 127.0.0.1. The ordinary desktop remains available without credentials.

## Offline checks

Run `python3 -B google/test_launch.py -v` for fake OAuth, loopback state validation, API fixtures, permission checks and failure cleanup. With the local `localhost/lumen-desktop` image and built theme available, run `bash google/build-test`. It compiles all three bundles with networking disabled, exercises search and reopening under Xvfb, then activates the real exported menus on headless Wayland with XWayland masked. These tests use synthetic data only. A real Google sign-in and live responses remain unverified.
