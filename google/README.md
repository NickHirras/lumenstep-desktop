# Online Accounts for LumenStep

In a full personal LumenStep session the account service starts at login. Open **System Settings → Online Accounts**. You can leave the apps open while connecting. The first discovery of calendars and address books may take a few minutes. The disposable preview and standard demo stay offline.

| Mail | Calendar | Contacts | Files |
| --- | --- | --- | --- |
| ![LumenMail connected view](../docs/screenshots/tour/mail.webp) | ![Calendar connected view](../docs/screenshots/tour/calendar.webp) | ![Contacts connected view](../docs/screenshots/tour/contacts.webp) | ![Files with Google Drive](../docs/screenshots/tour/files.webp) |

## Connect an account

Open **System Settings → Online Accounts**. **Add an account** is directly under the account menu:

- **Google or DAV…** opens the distribution’s account tool. Choose Google or the compatible WebDAV provider and complete sign-in. Google uses your browser. GNOME Online Accounts (GOA) owns these credentials. Check the system provider if a service is missing or disabled. LumenStep uses Evolution Data Server (EDS) to discover the address books and calendars associated with each account.
- **Other Mail…** accepts a TLS mail server and SMTP server with a shared username and password. The incoming login is checked before the password goes into Secret Service. SMTP is checked when sending. Default ports are 993 for IMAP, 995 for POP and 587 for SMTP. Ports 143, 110, 587 and 25 require STARTTLS or STLS. Other ports use TLS on connection. Use Google sign-in for Gmail.

The switches under **Use this account for** control access in LumenStep for the account chosen in the menu. Where LumenStep has [a registration with Google for Drive](#drive-and-large-folders), a Google account also has **Drive**: turn it on to let Google ask once more in the browser, for the files. Choose the same Google identity shown in the menu. You can connect more than one Drive.

A working browser, session D-Bus and unlocked keyring are required for Google sign-in. The package depends on the keyring and on the module that unlocks it with the sign-in password, and makes it usable in an account's first session too (see [What APT installs](../login/README.md#what-apt-installs)). The normal desktop needs no Google Cloud project or API keys. Google or a Workspace administrator can restrict available services.

## Work with connected data

| App | Behavior |
| --- | --- |
| Mail | Browse IMAP folders, including Gmail’s All Mail when exposed by IMAP. Newest headers arrive first. Scroll for older pages or search the selected mailbox on the server. Bodies and attachments load on demand. Reading leaves flags unchanged. Use Mark Read or Mark Unread and Star to change them. Compose, reply and forward send plain text to up to 20 people in To, Cc and Bcc. Forward takes the attachments along. Drafts stay local. Choose HTML or Plain Text in **Reading**. Attach up to 20 files (5 MiB total) as local draft copies. [Mail](../mail/README.md) can wait for SMTP connectivity while a composer stays open. The personal shell checks inbox headers for new mail and groups alerts in memory. Individual downloads are limited to 25 MB. After sending, Mail looks for the message in **Sent** and puts a copy there when the server keeps none of its own, as Gmail does. If that fails, the message is still sent and Mail says that no copy was saved. |
| POP | Browse by page with a local header cache. Search covers the latest 200 messages. Read and star state stay on this computer. LumenStep does not delete mail from the server. |
| Contacts | Select an address book under its account. Search across that book and export a card. Use **Create** or **Save** directly in Contacts. Edit names, up to four existing email addresses and the mobile number, plus company and job title in books that support both. Lists, favorites, photos and importing vCards remain local features. |
| Calendar | See online and local events in the same month, week and day views. Show or hide individual calendars. Create or change personal events on writable calendars. Recurrences, meetings with attendees or organizers and protected events are read-only here. Local reminders remain available. |
| Files | Choose a Google Drive by its account address. Folder search stays in the open directory. Open a file or press Space to fetch it. Supported Google document shortcuts open in the browser. |

### Calendar updates

Calendar reads the visible dates from Evolution and reloads them when Evolution reports changes. Returning to the window requests a refresh for the selected event’s calendar or the last calendar used for creation if it is online and visible. There is one follow-up after 80 seconds to catch delayed edits. The service throttles requests per calendar and backs off on errors. Other calendars use Evolution’s normal schedule. Loading a cached month is no guarantee of a completed server sync.

### Address book updates

Contacts listens for address-book revisions from Evolution Data Server (EDS). A change invalidates the affected book’s search index and cached pages. The two-minute library notification lets open apps reread data. It does not request a provider sync for every address book.

Selecting an online book or returning to Contacts requests an EDS refresh for that book, with one follow-up after 80 seconds while the window is visible. Repeated requests share a per-book cooldown of 60–70 seconds. Reported failures increase it exponentially up to about 15 minutes. Search, paging and incoming revisions do not refresh the whole book. EDS also manages its own background sync schedule.

Google can report an unchanged collection while an individual card has changed. After a selection settles for 1.2 seconds, and on the foreground checks above, Contacts can revalidate just that Google card. It uses the existing GOA account and a conditional HTTPS read. Repeated reads of the same card have a 30-second cooldown. Metered connections skip this extra check. There is no repeating per-card timer.

The service looks up the card’s resource path and version in the matching EDS cache in read-only mode. This optional check depends on the EDS cache format. If the mapping is unavailable, has pending local changes or does not match the account, regular EDS sync continues. Up to 32 corrected cards per book stay in memory and are used only while their original EDS version matches. Edits go through EDS with the newer card and its server version.

After host confirmation, a Google contact with a verified CardDAV mapping can be deleted even while EDS holds an older version. A private per-account SQLite queue records the source, local ID, revision tags and a digest of the resource path. Contacts hides matching revisions before search and paging. The service rechecks the account, source, mapping and remote revision, then sends a conditional DELETE for the reviewed version. Unsent requests survive restart and resume on foreground book sync. A newer edit stops deletion and returns the card for review. A durable claim precedes dispatch so a crash or lost response cannot cause automatic replay. Successful deletions stay hidden until EDS drops the old record. Books without a verified mapping continue to use the normal EDS writer.

### Reading messages

Mail uses HTML by default when a message has it. Choose **Reading** in the toolbar or **Mail → Reading Settings** to set a preference for all accounts. **Plain Text** uses the sender’s text version when available. Mail remembers both choices across restarts.

Pictures included in the message can appear immediately in HTML. Enable **Always show remote pictures** in Reading Settings to load them automatically in HTML. Leave it off to keep them hidden. Plain Text skips all pictures and remembers your setting for the next time you choose HTML. Loading a picture contacts its host directly and can reveal your IP address and when you opened the message. The option applies to every sender, including senders you don’t know.

When you click a web link, Mail shows the destination before opening it in your browser. Choose **Open Once** for this click or **Always Open** to skip the prompt for future clicks across all accounts. **Cancel** or Escape leaves the link unopened. Change the choice anytime under **Reading → Links you click in Mail → Ask First** or **Open Directly**. This preference is independent of automatic picture loading.

Mail lays out a selectable, static copy in an offline worker. Scripts, interactive forms, external stylesheets and remote fonts are disabled. The picture downloader accepts public HTTPS sources for PNG, JPEG, GIF and WebP, with limits of 32 pictures, 2 MiB each and 8 MiB in total. If pictures take a while, Mail shows the HTML first and fills in pictures automatically as a group, keeping your scroll position. Downloads have an eight-second budget including one retry for temporary failures. Unavailable pictures fall back to their descriptions. Animations show a single frame. Complex layouts can differ from a browser. If Mail can’t render a message, it quietly shows the available text and leaves your preference unchanged.

### Drive and large folders

Turning **Drive** on asks Google once more in the browser, apart from the account's own sign-in. That sign-in is LumenStep's own, and needs a Desktop registration of LumenStep's with Google: the file `~/.config/lumenstep/google-client.json` (a regular file owned by you, mode 600), then the packaged registration if that file is absent. Enable the Drive API for that project first. See [registration setup](RELEASE.md).

**A computer with neither does not offer Drive.** A Google account has no **Drive** switch there, not a disabled one, and nothing says why: there is nothing the person could do about it. Welcome's last page does not mention Drive then either. The account service decides this in one place: `files` is among an account's `available` services only with a registration (`profiles.accounts`), Settings draws a Drive row only for an account that has it, and the service refuses to turn on what it does not offer. Nothing else signs in instead: LumenStep used to let rclone sign in with [the registration it shares with everyone](https://rclone.org/drive/#making-your-own-client-id), which rclone is retiring and Google refuses at the last step, and no longer does.

**A Drive that is already on stays.** It keeps what was saved when it was turned on, also when rclone signed in to it by itself back then, and nobody is asked to sign in to Google again. On a computer without a registration its row is still there, says how Drive is and turns it off. Once off, the row is gone like any other account's, and keyboard focus goes on to **Disconnect…**.

**The sign-in** is in `sign_in.py`. The browser is started with an address on this computer, `127.0.0.1` on a port chosen for this one sign-in and a path nobody can guess, which sends it on to Google, once: with a challenge (PKCE, S256), a state value, the Drive scope, offline access and the account's address as a hint, so Google's page opens on the account the person already chose. Google sends the browser back to the same port. One answer is taken, then nothing listens. The page that ends it in the browser is ours: "Drive is on. You can close this page.", or "Drive wasn't turned on." when the person pressed Cancel on Google's page, which Settings says at once and not as an error. The page is plain, follows the browser's light or dark, loads nothing and is not cached. The code is exchanged for the token over TLS with certificates checked, the account is checked against the one in Settings, and what rclone needs goes to the keyring in the form rclone writes itself. The token is never in a command line, in another process's environment, in a file outside the mount's private folder or in the log. While the browser has the sign-in, the Drive switch stays usable: turning it off stops the wait. When the limit passes or the wait is stopped, the address goes on answering for half an hour with "Drive wasn't turned on. Turn on Drive in Settings to try again.", so a person who finishes Google's page late reads a page of ours and not the browser's "unable to connect". A late answer turns nothing on, since Settings has already said it did not happen. Closing Settings does not stop a sign-in: the shell keeps it, and a person who finishes in the browser finds Drive on. Turning Drive off, or disconnecting the account, forgets the saved token whether or not that Drive was on record, and Settings turns Drive off again after a sign-in that was cut off or ran out of time without saying how it ended, so a token is never kept for a Drive that is shown as off.

Anything on this computer can connect to that port, so the sign-in is written for what else may arrive there:

- **Other accounts on this computer.** Every account can read a command line. The browser's has only the first address, which says nothing of the sign-in and works once: opened again it is a page of ours, "This page only opens once. To start again, go to Settings and turn Drive off, then on." What Google is asked, which has the state and the account's address in it, is told to the browser alone. Each request is also answered only when the kernel says (`sock_diag`) that a program of the same account holds the other end and is still there. Another account's program is refused at every address, the first included, which it therefore cannot use up, and it cannot answer in Google's place, not even with a no. Where the kernel does not say who holds a connection, that check is left out. Another account that reads the first address from the command line and asks for it before the browser does then learns what Google is asked, and the person's browser gets the page above. It still cannot turn anything on, for the reason two points down.
- **Pages in the person's own browser.** A page would need the path or the state to be answered with anything but a refusal, the name asked for must be `127.0.0.1` with the port, and no answer lets another site read it.
- **A code for another Google account.** It is exchanged, the token is asked whose it is, and it is refused before anything is saved.
- **Requests that are slow, many or not requests at all.** Everything that connects is read side by side. A request has five seconds from connecting to its last byte, 16 are read at a time, and nothing that is sent ends the wait or moves its limit: only Google's answer, the limit or the person does.
- **The half hour afterwards.** The port is held for all of it, whatever arrives and however much, so nobody else can take it and show the person's browser a page of theirs.

From the switch to the files in Files, the row says what is happening and what to do in plain words, [under the Drive switch](../docs/hig/controls.md#what-a-row-says): Google asks once more in the browser, for permission to show Drive in Files, and the person chooses the same account. How Drive is afterwards, and why it stopped, is said in the same place and is not the account's own status: an account whose Drive stopped still has its mail, calendar and contacts. The account service reports it apart, as `drive` beside the account's `status`. Nothing a person reads there names rclone, a mount or the keyring. Those sentences are at the top of `drive_mount.py`, with `DRIVE_SIGN_IN` in `desktop/online_accounts.py`. Why a sign-in or a Drive failed goes to the session log instead, as a line that begins `Online Accounts drive` and carries no address, reply or token. See [Logs and crashes](../login/README.md#logs-and-crashes). The sign-in may take five minutes (`SIGN_IN_LIMIT`). Nobody on this computer learns of a closed browser or of a refusal on Google's own page, because Google sends the browser back only with an answer. Both look like a page nobody finished, and the row waits out the limit before it says so.

`bash google/sign-in-test` turns Drive on with a made-up registration against a stand-in for Google, in a container with no network in which Google's names lead to the container itself: the hub, the Settings model, the sign-in and rclone are the real ones. It covers a sign-in that works, Cancel, a wrong state, a second answer, a different account and that it is checked before anything is saved, a refused exchange, a certificate the system does not trust, the limit and the late page, the first address opened twice, someone who takes longer at each step than a request has to arrive in, what nobody should send thrown at the sign-in and at the late page, slow and silent connections against both, another account's program, the switch turned off during the wait and flipped quickly, the account service ended in the moment after it saved the token, Settings closed during the wait, a Drive that was on before the upgrade, and a computer without a registration: Drive is not offered and nothing signs in, a Drive that is on stays and is gone once it is off, and one that rclone signed in to by itself still opens. It covers [the end of a session](#when-a-session-ends) with two Drives: each way it ends, an rclone that does not, a service that is killed, what an earlier version left running, and a login that is still open. It also mounts the stand-in's Drive with the real rclone as a session does, which is why its container is given `/dev/fuse`: see [what shows when](#what-shows-when). Never point it at a real account.

`bash google/sign-in-browser-test` follows the same sign-in with GNOME Web, the browser a LumenStep installed from the ISO comes with, Mozilla's Firefox ESR and Google's Chrome, each as a made-up person's browser with a new profile, in a Wayland session of the test's own in a container with no network. The browser is started the way the session starts it: the session's `xdg-open`, `gio`, the person's default browser. It covers a browser that is not running yet and one that is open with another page, a page of Google's that the person reads for longer than a request has to arrive in before pressing Continue, the first address opened a second time, a reload of our last page and a reload of Google's page. For each it checks that the first address was asked for once and by a program of the person's own, that the browser came back once and read "Drive is on.", and that nobody who connected was hung up on unheard: a browser that is hung up on shows the person its own page for a site that cannot be reached. What each browser sent, and pictures of what the person saw, go to `build/sign-in-browsers`. Ubuntu carries Firefox and Chromium only as snaps, which a container cannot run, so the image takes those two from their publishers' own signed archives (`desktop/browser-source`); GNOME Web is Ubuntu's package. The Firefox snap that a stock Ubuntu desktop has is not covered here or anywhere else yet: that needs a virtual machine. It takes about two minutes and its image needs the network to build, so it is run by hand after a change to `sign_in.py` and not on every build.

The desktop manages one [rclone mount](https://rclone.org/commands/rclone_mount/) per enabled Google account. It uses separate keyring items, private runtime configurations, FUSE mount points and persistent write caches. Existing personal rclone remotes are untouched. Existing GVfs Google mounts can also appear in Files. The installed packages include rclone and FUSE on Debian 13 and Sid.

<a id="what-shows-when"></a>**What shows when.** What changes through Files shows at once and reaches Drive a few seconds later. For the rest, rclone keeps each folder's listing for an hour (`--dir-cache-time 1h`), so a folder that was opened before opens at once, and asks Drive every 30 seconds what has changed (`--poll-interval 30s`). What changes on the Drive's side, on a phone or in Google's own pages, shows within those 30 seconds: a new file or folder, a file written over, renamed or put in the trash. Two changes the poll does not see, because Google says what a file is now and never where it was, and rclone remembers that only for folders: a file **moved to another folder** on the Drive's side shows in its new folder and stays listed in the old one too, and a file **deleted for good** there, not through the trash, stays listed and cannot be opened. Both are put right when anything else changes in that folder, and at the latest when its listing is asked for again, after the hour. That is the reason the listings are kept for an hour and not for a day: the hour is how long such a leftover can last, and someone who removes the leftover of a moved file puts the real file in Drive's trash. It is the same in rclone's current source as in Debian 13's 1.60, so a newer rclone does not change it. The mount starts with each sign-in to the session, so a changed option takes effect at the next sign-in to the session, or when Drive is turned off and on, and nobody is asked to sign in to Google again: what was saved for the Drive is not touched. `Mounted` in `test_sign_in.py` checks the listings that are kept, the poll and the changes through Files with the real rclone on the stand-in's Drive.

<a id="when-a-session-ends"></a>**When a session ends**, its Drives end with it, so the next login can open them. `hub.py` hears the hangup, the end of the session's folder and a request to stop, ends every rclone at once and gives them ten seconds together, however many accounts there are. One that has not ended by then is stopped and its folder let go. What was not uploaded yet stays in the write cache and goes up at the next login. The kernel ends rclone when `hub.py` itself is gone for any reason (`setpriv --pdeathsig`). rclone takes a hangup for a wish to read the folders again, so without this it would live on, hold `owner.lock` and keep the next login out of Drive.

A login also clears what earlier ones left in the runtime folder, `lumen-drive-lumenstep.*`: only for a session whose own folder is gone, and by name, never recursively. Until an earlier session's rclone has ended, the row says "Drive is still finishing from your last login. It opens here in a moment." A login that is still open keeps its Drives and the other one says so, and opens them soon after that login ends. Two logins never share one write cache.

This is online filesystem access. Saves upload in the background and can change remote content without a separate approval window. Check important transfers online before signing out, disabling Drive or removing the account. Avoid editing the same file concurrently on two devices. Pending writes can resume when the same account reconnects. Do not erase the transfer cache while changes may be pending.

[Drive allows duplicate names](https://rclone.org/drive/#limitations) that a path-based filesystem cannot reliably distinguish within a folder. Resolve these in the Google web interface before changing either item. Use the web interface for sharing, version history, full-Drive search and native Google document editing. Large transfers or uncached previews can take time.

## Confirmation, storage and recovery

In the installed Mail composer, check **From**, **To** and the message, then click **Send** once. While the button reads **Sending…**, the draft stays on this computer. Mail removes it when the outgoing server accepts the message. If the server cannot be reached, the message waits in Outbox and is sent when you’re back online. If sending fails, the draft stays available.

**Confirm Change** still appears for Mail flag changes, contact and event deletions, and saves or sends outside the recognized Contacts, Calendar and Mail editors. Closing that window cancels the request. EDS may accept a change locally before the server confirms it. Check uncertain results against the provider, especially Sent. The library records attempted changes before submission and blocks duplicate unconfirmed requests. It does not automatically replay them.

Recent pages and identifiers for unconfirmed changes are plaintext under the private directory `~/.local/share/lumenstep/library/`. Mail drafts are under `$XDG_STATE_HOME/lumenstep/mail/drafts/` (normally `~/.local/state/lumenstep/mail/drafts/`). EDS, GOA and GVfs manage additional state. Other programs running as you can read local data, including temporary Drive credentials while mounted. Protect the Linux account and disk. The account service and local snapshots used by older builds are separate. Check old pending changes before retiring that data.

**Disconnect** disables GOA services in LumenStep. The underlying GOA account remains available to other applications. Disconnecting an independent mail account removes its configuration and password. Disabling Drive removes its dedicated keyring entry. Cached pages, drafts and transfer data may remain. Disconnecting does not delete provider data. Manage system accounts through the provider tool and review or revoke grants separately in [Google Account connections](https://myaccount.google.com/connections).

## Optional direct Google API client

The remaining setup and CLI commands are for developers who explicitly choose the standalone SDK integration or [read-only mode](#read-only-mode). Skip them for GOA. The separate `lumenstep-google` package supplies `lumenstep-accounts` as the installed equivalent of `./lumen accounts`. It uses a different login, profile and queue, and only a registration of your own in `~/.config/lumenstep/google-client.json`, never the one a release carries for Drive. Stop other sync sessions first. See [the optional registration checklist](RELEASE.md).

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

Select the account in your browser and approve the requested services within three minutes. The browser part is the one Drive uses (`sign_in.py`), with pages that send you back to the terminal. Return to the desktop, open the corresponding app from the dock and choose **Google** in the global menu. Select a row to read its details or type to filter the snapshot. The window title shows the fetch time in UTC. Close the session and relaunch to refresh or switch accounts.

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

After `./lumen packages`, run `bash google/check` and `LUMEN_TEST_IMAGE=localhost/lumen-goa-test bash google/build-test`. These exercise the packaged bridge, disposable Evolution sources, loopback IMAP, POP and SMTP servers, GOA routing, Drive fixtures and native windows. Run `bash google/connected-test` for packaged Wayland windows with synthetic accounts. Run `bash google/review-test` to exercise approval and cancellation. The individual app scripts are `bash mail/online-test`, `bash calendar/online-test`, `bash contacts/online-test`, `bash files/drive-ui-test` and `bash desktop/accounts-ui-test`. Real Google sign-in, delivery and Drive access require the maintainer walkthrough.

Use synthetic fixtures only. No personal account or live Google API requests are involved. The last two commands require a local `localhost/lumen-desktop` image and the built theme.

```sh
python3 -B google/test_launch.py -v
build/google-env/bin/python -B google/test_accounts.py -v
build/google-env/bin/python -B google/bridge-test.py
bash google/build-test
```

The tests cover OAuth and keyring mocks, SDK request construction, stale writes, host denial, crash recovery, cached reads, the real rootless Podman socket boundary, native forms in Xvfb and menu activation on headless Wayland with XWayland masked. Live Google sign-in, system keyring interaction, host confirmation dialogs and real account changes still require manual verification.

## Timing the HTML reader

Pipe a decoded UTF-8 HTML body into `mail/diagnose-layout.py` to measure layout independently of mailbox retrieval. It uses the checkout’s Mail helper, without opening Mail or accessing any account. It reports only elapsed time and picture counts. It does not include separate MIME attachments. Remote pictures stay off by default. Passing `--load-pictures` sends requests over the current connection to the message’s image hosts and can reveal that you opened the message. Use synthetic input for automated tests.
