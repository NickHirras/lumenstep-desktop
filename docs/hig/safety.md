# Protect the work

Part of the [LumenStep HIG](README.md). **People should feel safe experimenting.** Make an ordinary mistake cheap to reverse, keep working through an outage and tell the truth about what survived. Ask for a decision only when the next step puts something at risk.

Imagine correcting a phone number on a train. The tunnel cuts the connection. The new number stays on screen, marked **Sync pending**. You can copy it, edit it again or undo it. At the next station, a colleague's change to the street address arrives. Both changes survive. If you both changed the number, Contacts shows the two numbers and lets you decide.

## A way back

| What happened | Where to go |
| --- | --- |
| I just moved twelve files | **Edit → Undo Move 12 Files** reverses the successful moves together |
| I deleted something yesterday | Open **Trash** in the source app, select the item and choose **Restore** |
| I saved over the right paragraph | Open **File → Version History**, preview yesterday's text and copy just that paragraph |
| I deleted a file days ago or need an older folder | Open that folder in **Files**, press **Ctrl+Y** for [File History](backups.md#file-history-in-files), and click **Restore** |
| I closed a window or quit before saving | [Draft recovery](README.md#app-responsibilities) flushes open tabs, scratch notes and active form edits silently on window close, quit and logout, restoring them on reopen |
| The app crashed before I saved | [Draft recovery](README.md#app-responsibilities) restores the last durable edit, including untitled work |
| I lost the connection while sending | [Outbox](workflows.md#outbox-and-delivery) shows what is known and offers **Check Sent** when delivery is uncertain |

Keep the same commands in menus, [Actions](actions.md) and relevant context menus. Use the name people search for, including **Undo**, **Restore** and **Version History**. Every recovery path works by keyboard and reports its result to assistive technology. Never require catching a [toast](README.md#feedback-must-never-move-the-work) or finding an old notification.

### Undo and redo

* **Ctrl+Z** reverses one user intention. **Ctrl+Shift+Z** reapplies it. Name the next action in Edit, including the count for a batch. Give a field's editing session first claim, then the focused document or collection. Never fall through an empty field history into another scope. [Independent views](README.md#open-beside) share the model's history.
* Group contiguous typing until a caret move, selection change or distinct command. Treat a paste, a committed gesture, Replace All or a batch as one step. Restore the affected selection and reveal it in the invoking view. A new edit clears redo in that scope. Save, autosave, refresh and a view change preserve history. Remote changes never become the user's undo steps.
* Reverse only the parts that succeeded. Recheck identities, permissions and revisions first. If a destination has changed, preserve both and use [collision review](workflows.md#collisions-and-moves). Show skipped and unresolved items. Never roll back another person's later edit. Apply the same checks to Redo.
* Before dispatch, Undo updates the local value and queued intent in one durable commit. Remove a canceled change entirely. If several edits were combined, keep the earlier edits queued. If already dispatched, record the reversal request, check the outcome and apply a guarded inverse only to a confirmed change. Keep the reversal pending until confirmed. If no safe inverse exists, show Review. Never label an attempted recall of delivered mail **Undo**.

**Settings.** Make reversible changes immediately and keep the previous value available through Edit → Undo. Group a preset or a reset into one step. Show **Restore Defaults** for the affected group and name its scope. Preserve the [automatic display revert](README.md#3-dialogs-and-feedback) when a change can make controls unreachable. Restoring a preference never grants a revoked permission.

### Trash and permanent loss

**Delete moves selected objects to Trash without a confirmation.** Inside an editor Delete edits text. Removing an item from a playlist or album removes only membership. Name a command that affects the underlying file separately. If sharing changes the scope, state who loses access before committing.

Use the [freedesktop Trash](https://specifications.freedesktop.org/trash/latest/) for local files and the source account's Trash for remote items. Give app-owned collections a **Trash** destination in navigation and **View → Trash**. Retain app-managed deletions for **30 days** by default. Show the original location, deletion time and actual expiry when known. Respect system and provider retention. Never promise a local retention period for a remote service.

**Restore** returns the selection to its original location, including after relaunch. If the parent vanished, offer **Restore To…** within the authorized scope. For a name collision default to **Keep Both**. Keep the recoverable entry until restoration succeeds. Report partial results per item. Restore a calendar entry without sending invitations.

When Trash is unavailable, leave the source intact. Explain why and offer **Delete Permanently…** separately. Permanent deletion, Empty Trash and irreversible replacement require one [owner sheet](README.md#3-dialogs-and-feedback) with the target, count, account, actual scope and loss of recovery stated. Default to Cancel for deletion and Keep Both for a [name collision](workflows.md#collisions-and-moves). Recheck the reviewed set before committing. Never include later arrivals, remember approval or queue irreversible deletion offline. If the retention policy is unknown, say so.

**Rejected** — Repeating “Are you sure?” for routine deletes trains people to approve the one decision that matters.

### Version history

Give editable documents, projects and app-owned records a history that survives Save, close and restart. Use **File → Version History** for the active object and **Version History** on a record's context menu. Keep [crash checkpoints](README.md#app-responsibilities) separate. Cleaning up a saved draft never clears the object's history.

1. Preserve the previous durable version before a changed explicit save, bulk transformation, merge or restore. For continuous automatic saves retain a milestone at the first changed save in each **15-minute** interval. Coalesce identical content. Keep the latest **20** prior versions per object in local history. Prune only after the next version commits. Never prune a pending edit, conflict copy or required sync base.
2. Open a read-only comparison with **Current** and a newest-first list showing date, time, author when known and reason. Start on the latest earlier version. Arrows preview, Escape returns to the original selection. At compact widths use a labelled switch between the two views. Preserve the working copy throughout. Offer **Copy**, **Save a Copy…** and **Restore This Version**. Identify unavailable project assets before restoring.
3. Capture the current work, including unsaved edits, then restore as a **new revision** with one Undo step. Apply normal save and sync rules. Never silently write through to a named file, send invitations or republish content. If the object changed during preview, refresh the comparison before applying.
4. Scope history to the [private profile](README.md#app-responsibilities), account and object. Respect access revocation, private mode, provider retention and storage restrictions. Show the available range and whether history is local or provider-owned. Offer **Clear History…** for local versions with the permanent loss review. Purging an object also purges its app-managed history. Keep secrets out. History on one device cannot recover a lost drive.
5. If a required version cannot be stored, keep the original and the working copy. Offer **Retry** and **Save a Copy…**. If the source forbids retaining history, disclose that limit before a destructive replacement. Never silently shorten the promised recovery window under storage pressure.

Use [LumenKit local versions and comparison](../../kit/README.md#linked-views-and-local-versions) for native text documents. On installed LumenStep systems, `LMVersions` combines app-captured milestones with deduplicated local [File History](backups.md#document-version-history) snapshots so edits made outside the app appear in the same timeline, and [Backup Drives](backups.md#backups-and-restore-settings) carry encrypted copies off this computer. A restore holds automatic publication until explicit Save, including after relaunch. If another view changes the object during preview, tell the user what changed and require a new Restore action. A failed history binding after successful file replacement must report that the file was saved and offer to retry the binding.

## Working through an outage

**Show usable local content immediately.** Refresh in the background. Keep the current selection, scroll anchor and unsent edits. Distinguish an empty result from a partial cache. For example, show “Searching downloaded messages” with the last successful sync time. Disable only commands that require missing data or live authority. Give the reason at the command. An unavailable preview, calendar or search index must leave unrelated work usable.

| State at the object or account | Evidence and next action |
| --- | --- |
| **Draft saved locally** | The exact revision is durable on this device. No remote claim |
| **Sync pending** | A durable change awaits reconciliation. Show pending count and details, including the next attempt when scheduled |
| **Synced** | The service confirmed this revision and no later local change is pending. Return to quiet status |
| **Review changes** | Competing versions or changed access need a decision. Keep both versions where permitted |
| **Couldn’t save** | Local persistence failed. Keep edits visible and dirty. Offer Retry or Save a Copy… and [protect close](README.md#app-responsibilities) |

Use an existing status slot. Announce meaningful transitions once. Never show a toast for every attempt or erase a failure because a different request succeeded. Pending changes remain discoverable in the app after restart. A sleeping queue alone never keeps a windowless app alive under [Purposeful Lifetime](README.md#purposeful-lifetime).

### Reconciliation

* Allow cached reads, drafting and reversible edits under existing account policy. Commit the local revision and pending operation together before acknowledging durability. Bind each operation to its account, object ID, base revision, intended change and stable operation ID. Keep delete markers until reconciled so stale pages cannot resurrect removed items.
* Serialize writes per object. Keep independent objects moving. Coalesce only undispatched changes with the same final effect and preserve Undo. Overlay pending changes on refresh. An older reply cannot replace newer work or clear its pending mark. A stale read after an acknowledged write cannot roll the view back. Revalidate against a known revision.
* On reconnect, recheck account, authority and source version. Use a provider revision or strong [If-Match](https://www.rfc-editor.org/rfc/rfc9110.html#section-13.1.1) precondition for replacement. Merge disjoint, independent fields against a common base. For overlapping edits, edit versus delete, or missing conflict protection, stop automatic replacement. **Review Changes** shows the base, **Yours** and **On server**. Choose values per conflict, preview the result and revalidate on Apply. Keep a local copy where allowed. Never choose by device clock.
* Reconcile ordinary edits under enabled account sync. Session replay alone authorizes no writes. Never turn an offline draft into a send, purchase, publication, permission change or command. Follow [Outbox](workflows.md#outbox-and-delivery) for a Send that waits for the server. A changed identity or revoked grant stops affected requests immediately. Never redirect them to a different account.

### Respect the service

One scheduler owns retries across views, workers and client libraries. Coalesce duplicate reads. Bound concurrency by the provider's limits, set finite request deadlines and cancel obsolete reads. Use incremental refresh when available. A failed endpoint cannot stall the UI or unrelated accounts.

| Result | Required response |
| --- | --- |
| Offline | Pause without spending attempts. On reconnect resume eligible work with jitter, preserving server deadlines |
| Temporary connection failure, timeout, 408, [429](https://www.rfc-editor.org/rfc/rfc6585.html#section-4), 500, 502, 503 or 504 | Retry only eligible operations below. Apply throttling across the affected quota scope |
| Expired credentials or denied access | Share one authorized credential refresh for an expired session. On failure stop and offer account repair. Respect denial. Classify provider-specific quota errors by documented reason |
| Conflict, failed precondition or validation error | Stop retries. Reconcile 409 or 412. Keep invalid input editable with its remedy |
| Lost acknowledgement for a mutation | Mark the outcome unknown. Check the operation ID or authoritative state before another attempt. Never automatically repeat an uncertain mutation |

**Retry budget.** Honor stricter provider limits and documented retry eligibility. For eligible reads and confirmed unapplied, safely repeatable writes, use [exponential backoff with jitter](https://docs.cloud.google.com/storage/docs/retry-strategy). The LumenStep default allows **5 retries** after the initial request. For retry index `i` starting at zero, draw uniformly from half to all of `min(32000, 2000 × 2^i)` milliseconds. Use the later of that deadline and any valid [Retry-After](https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.3) date, delay in seconds or provider reset deadline. The local cap never shortens a server delay. Spread wakeups after a shared deadline. Preserve budget and throttling across reconnect and relaunch.

Use the [retry tokens](tokens.json) in the shared scheduler. Keep the original payload and provider-supported idempotency key for the same logical write. Respect [HTTP retry semantics](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.2.2). Never stack retry loops or let repeated clicks bypass limits. On exhaustion stop, retain the change and show **Retry** with the reason at its source. An explicit retry starts one fresh budget after revalidation. Cancel withdraws scheduled attempts. An in-flight cancellation still needs a confirmed outcome.

**Rejected** — Blocking every edit on a fresh read makes a tunnel a data-entry failure. Blind retries and last-write-wins can turn that same interruption into a duplicate send or a lost edit.

## Acceptance

Use disposable data, a fake service, a controlled clock and seeded jitter. Repeat recovery by keyboard with a screen reader. Verify the resulting objects and request log as well as the visible state.

| Exercise | Pass condition |
| --- | --- |
| Trash three items, miss the toast, restart, recreate one original name and restore all three | All four objects survive. Keep Both protects the new occupant. With Trash unavailable, Delete removes nothing |
| Save over a paragraph, edit again, preview yesterday, restore and undo. Repeat with a full disk | Preview changes nothing. Undo returns the unsaved edit. Failed preservation leaves the original and working copy intact |
| Apply a settings preset, undo it, then let a display change expire | The entire preset reverses in one step. An unreadable display recovers without input |
| Edit a phone number offline. Undo before dispatch. Repeat with a remote address change, then a competing phone edit | First run issues no write. Second keeps both independent edits. Third requires review. A stale reply never clears a newer pending revision |
| Receive 429 with Retry-After of 90 seconds. Reopen two views and reconnect. Then keep returning 503 | No early request, one shared retry sequence, at most six attempts total. Other accounts work. Exhaustion leaves a visible remedy |
| Accept a send and drop its reply. Restart, switch accounts and reconnect | One submission. Unknown remains until checked. No cross-account replay, duplicate delivery or false success |
| Disconnect search and previews, then revoke access during sync | Cached scope is clear. Editing unrelated local work still works. No later write uses the revoked grant |
