# Notifications

Click the bell next to the clock or press **Super+N**. Press **Escape** or **Super+N** again to return to your work. An incoming alert never opens this list. A warning triangle means something needs attention. A dot means there are new groups.

- Browse groups with **Up** and **Down**. Click a heading or press **Right** to expand it. **Left** collapses it. Expanding a group marks its notifications seen. It leaves your mail and messages alone.
- Press **Return** on a group to invoke the newest notification’s default action if available. Tab reaches individual actions. **Delete** on a group dismisses its latest notification. Each expanded entry has its own Dismiss button.
- Press **Ctrl+F** to search retained text. Filter by application or choose **Show new activity** to include arrivals since opening the list. **Mark all seen** applies to the open snapshot. **Clear earlier** leaves unresolved warnings and new arrivals alone.
- **Do Not Disturb** silences cues. In **System Settings → Notifications**, choose **Panel and history**, **History only** or **Off** for each source. Off drops future deliveries. Preferences are saved in personal sessions. History lives only in shell memory and is lost when the shell exits.

Mail groups new unread arrivals by inbox and conversation. **Open in Mail** takes you to the newest message in a group. Expand the group to open an older message. Signing in establishes a starting point so old unread mail stays quiet. Removing an account clears its alerts.

## Application delivery

Use [freedesktop notifications](https://specifications.freedesktop.org/notification/latest/protocol.html). Check capabilities and keep the task and recovery path available in your app. If another server already owns delivery, its own presentation and history apply. LumenStep does not observe its messages.

Send plain text. Supply an installed desktop file ID in the standard `desktop-entry` hint. Unidentified clients share a single preference and cue cooldown. Display names and IDs never authorize an action. Keep the same bus connection open for actions, replacement and withdrawal. The shell ignores paths, arbitrary artwork and markup from the request.

Use the returned ID to replace a live notification. Optional string hints provide stable grouping. Send `x-lumenstep-account` with `x-lumenstep-conversation` and a distinct `x-lumenstep-message` per message, or provide `x-lumenstep-job` or `x-lumenstep-reminder`. The latest update from a sender for the same stable item replaces its previous entry. Without a stable key the app’s notifications remain separate children. Low urgency and progress updates stay quiet. Critical urgency requests attention and grants no cooldown exemption.

The server retains at most 200 ordinary entries, evicting the oldest seen first. It limits outstanding deliveries to 256 per bus sender and persistent requests to 512 overall. A positive timeout expires the entry. Zero keeps it live until dismissed or withdrawn. Default ordinary notifications last for the session subject to retention. Default transient requests expire after six seconds unless critical or resident.

## Integration and verification

Both panel renderers use the [same host](../desktop/notifications.py) and [accessible history layer](../desktop/notification_ui.py). Capture suppresses previews directly. The shell watches `locked`, `presenting` and `sharing` markers under `$LUMEN_RUN` (falling back to `$XDG_RUNTIME_DIR`). A sharing integration should create its marker before capture and remove it after the last captured frame. Third-party screen sharing without such a signal cannot be detected reliably. Use Do Not Disturb and close the list before sharing in those clients.

No trusted reminder scheduler, system hazard source or live Activities transport is currently connected. External deliveries are silent even when the chime preference is enabled. They never qualify for priority delivery.

After building the theme and desktop image, run `bash desktop/notification-test` from the project root. Set `LUMEN_TEST_IMAGE` for a private image. The test uses rootless Podman with a private headless compositor and bus. Captures go under `build/notifications/`.
