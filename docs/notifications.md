# Notifications

Click the bell next to the clock or press **Super+N**. Press **Escape**, **Super+N** again, or click outside the card to return to your work. An incoming alert never opens this list. A warning triangle means something needs attention. A dot means there are new groups.

## Read a busy day

The popover hugs its contents below the top panel and caps its height to the display's work area. Each app gets one stack per section: a single unseen alert shows an accent dot, while two or more alerts form a layered stack with an item count pill. Twelve replies about a proof and a separate delivery update appear as **Mail** with a count of **13**. Both subjects appear on the stack. Expand it to read the newest message from each conversation as connected cards, or use the trailing **Dismiss** (`×`) button on any non-critical card or stack to dismiss it in one click. Choose **11 earlier messages** for the previous replies.

- **Needs attention** keeps unresolved warnings ahead of ordinary news with a warning tint and badge; bulk actions and stack headers never dismiss it accidentally.
- **Activities** sits directly between **Needs attention** and **New** whenever live background jobs (`LMActivity`) or active MPRIS2 media playback exist, expanded initially. Each row shows the app icon, task or track title, optional linear progress bar with tabular percentage, and inline controls (**Previous**, **Pause**/**Play**, **Next** for playback; **Cancel** / **Stopping…** for cancellable jobs). **Return** raises the owning app view. **Delete**, **Mark all seen** and **Clear earlier** never touch live **Activities**.
- **New** holds unseen updates. Opening a stack marks those alerts seen in place without jumping your reading position; **Mark all seen** remains active with a live count badge to settle **New** stacks into **Earlier** (preserving any open disclosures). Your inbox stays unchanged.
- **Later** shows when snoozed alerts return. Expand an individual alert, choose **Snooze**, then **15 min**, **1 hour** or **4 hours**. Choose **Bring back** to return early. A return updates the bell silently. Expired and withdrawn alerts stay gone. Transient and critical alerts have no Snooze command, and neither has a reminder that brings its own, such as Calendar’s **Snooze 5 Minutes**.
- **Quiet** collects background activity, chosen topics and ordinary History only alerts. **Clear quiet** clears just this section.
- **Earlier** keeps seen alerts. **Clear earlier** shows the eligible count and leaves the other sections alone. When every alert is cleared, the footer hides behind **All caught up**.

Press **Ctrl+F** to search or select an app. Marking and clearing apply to matching items already in the list. New arrivals wait behind **Show new activity** until you refresh or reopen the list. Use **Up** and **Down** to browse stacks, **Right** and **Left** to expand and collapse, and **Tab** to reach the actions. **Return** on a single item can open it. On a stack, Return toggles expansion and Delete reveals the individual entries. **Delete** on an item dismisses it.

## Choose what reaches you

Turn on **Do Not Disturb** at the bell to suppress cues. In **System Settings → Notifications**, choose **Panel and history**, **History only** or **Off** per app. History only keeps the dot for new messages in Quiet. Off drops future deliveries. Cooldown and Do Not Disturb keep ordinary alerts in New.

For a summary whenever you open the unfiltered drawer, turn on **Summarize visible notifications** under [On-Device Assistance](local-models.md#on-device-assistance). The summary uses live app counts and selected subject lines locally. It never sends a prompt. Senders can set the boolean hint `x-lumenstep-sensitive` to exclude a notification from this summary.

When a timed **Focus** session or **Do Not Disturb** ends with two or more unseen arrivals still waiting, the history drawer presents a calm, zero-token **While You Were Focused** (or **While Quiet**) summary card above the sections with grouped app counts and up to three single-line highlights. **Dismiss** clears the card without discarding the underlying notifications; **Summarize in Assistant…** (when Assistant is available in an unlocked session) opens an unsent draft in `LumenAssistant` so notification text never leaves the device unless you press **Send**. Locking the screen or clearing history hides the card immediately.

**Quiet topics** is optional. Choose Promotions, News, Social or Suggested, then turn off individual apps under **Apply quiet topics to** to exempt them. Only participating apps supply these labels. Enabled topics skip the cue and dot. Rules apply locally to future arrivals. The desktop never infers a category from the words in a message.

Preferences are saved in personal sessions. History and snoozes live only in shell memory and disappear when the shell exits. After suspend, a due item may take up to one minute to return. Signing in to Mail establishes a starting point so old unread mail stays quiet. Removing an account clears its alerts.

## Application delivery

Use [freedesktop notifications](https://specifications.freedesktop.org/notification/latest/protocol.html). Check capabilities and keep the task and recovery path available in your app. If another server already owns delivery, its own presentation and history apply. LumenStep does not observe its messages.

Send plain text. Supply an installed desktop file ID in the standard `desktop-entry` hint. Unidentified clients share a single preference and cue cooldown. Display names and IDs never authorize an action. Keep the same bus connection open for actions, replacement and withdrawal. The shell ignores paths, arbitrary artwork and markup from the request.

Use the returned ID to replace a live notification. Optional string hints provide stable grouping. Send `x-lumenstep-account` with `x-lumenstep-conversation` and a distinct `x-lumenstep-message` per message, or provide `x-lumenstep-job` or `x-lumenstep-reminder`. The latest update from a sender for the same stable item replaces its previous entry. Without a stable key the app’s notifications remain separate children. Low urgency and progress updates stay quiet. Critical urgency requests attention and grants no cooldown exemption.

For optional topic routing set the string hint `x-lumenstep-topic` to `promotions`, `news`, `social` or `suggested`. Use it only when you know the content type. Leave personal mail, security messages and unknown content untagged. The shell builds the app summary from individual events, so send one event per item. Unsupported hints preserve ordinary delivery.

The server retains at most 200 ordinary entries, evicting the oldest seen first. It limits outstanding deliveries to 256 per bus sender and persistent requests to 512 overall. A positive timeout expires the entry. Zero keeps it live until dismissed or withdrawn. Default ordinary notifications last for the session subject to retention. Default transient requests expire after six seconds unless critical or resident.

## Integration and verification

The AppKit panel uses the [notification host](../desktop/notifications.py) and [accessible history layer](../desktop/notification_ui.py). Capture suppresses previews by default. A confirmed local [Demo Mode recording](hig/capture.md#demo-mode) can show the history list and incoming panel cues independently, and [**Private** in the panel](hig/capture.md#show-private-content-now) shows both while the screen is shared, cast or recorded. Per-app rules and Do Not Disturb still apply. The [hardware privacy monitor](../desktop/privacy.py) automatically detects active PipeWire/portal screencast streams and external screen-capture clients, asserting sharing privacy (suppressing cues and chimes and redacting previews) for the duration of active sharing and clearing it once sharing ends. The shell also watches `locked`, `presenting` and `sharing` markers under `$LUMEN_RUN` (falling back to `$XDG_RUNTIME_DIR`) as explicit signals, and Do Not Disturb remains available as a manual fallback.

Shell-verified low-battery (20%) and critical-battery (10%) hazards use priority delivery: they appear in **Needs attention**, show a brief panel cue, play a distinct descending low- or critical-battery tone when **Play a chime** is enabled (including during fullscreen applications so hidden panels cannot mask power loss, while still respecting output mute, Do Not Disturb, screen lock and sharing/recording), and withdraw automatically when AC power returns.

A wireless device that runs low gets an ordinary **Power** entry under **New**, with the device's icon and a button to its settings, once when it is low and once when it is very low. It is silent, Do Not Disturb holds it, and it leaves when the device charges or disconnects. See [Device batteries](hig/README.md#device-batteries).

Live background work and playback use the shared [Activities broker](../desktop/activities.py): native apps publish `LMActivity` progress and cancellation state over `$XDG_RUNTIME_DIR/lumen-activities.sock` (authenticated via kernel `SO_PEERCRED` with automatic republishing on panel reconnect), while session-bus MPRIS2 players supply active playback metadata and transport controls. Live operations appear simultaneously in the top-panel **Live Update Pill** (clicking opens `Super+N` directly focused on **Activities**), the collapsible **Activities** section inside `Super+N`, and Dock 16-unit activity & progress ring badges (unpinned apps stay after the divider until both windows and live work end, and unrelated jobs are never averaged). Activity alone never lights the bell dot or triggers chimes. No reminder scheduler is currently connected. External deliveries are silent even when the chime preference is enabled and never qualify for priority delivery.

After building the theme and desktop image, run `bash desktop/notification-test` and `bash desktop/activities-test` from the project root. Set `LUMEN_TEST_IMAGE` for a private image. The tests use rootless Podman with a private headless compositor and bus. Captures go under `build/notifications/` and `build/activities/`.
