# Today in Lumen

Open **/today** in the [Lumen console](console.md) for a local agenda, tasks, reminders, Focus, unread mail and a shortcut to **/inbox** for notifications. Use ↑ and ↓ or the wheel to move. Return or a double-click opens a row. Press → or right-click for actions, / to filter, Ctrl+R to refresh and Escape to go back.

| What you need | Type in Lumen |
| --- | --- |
| Today's appointments | `/today today` or “What's on my calendar today?” |
| Tomorrow's agenda | `/today tomorrow` or “What's on my schedule tomorrow?” |
| Time, place, guests, notes and related titles | `/today prep` or “Prepare me for my next meeting” |
| Outstanding work | `/today tasks` or “Show my outstanding tasks” |
| Add a local task | `/today task Pick up the proofs` |
| Pending and past-due reminders | `/today reminders` |
| Set a reminder | “Remind me to review the release at 4pm” or `/today remind Check the oven in 15 minutes` |
| Check or stop a timer | `/today focus` |
| Start a timer | `/today focus 25` or “Focus for 25 minutes” |
| Unread messages | `/today unread` or `/today unread project` |
| Search read and unread messages | “Find the email from Sarah about the project” or `/today mail from Sarah about project` |

## Review a change

Read the review, scroll to the end if needed and type **y** to confirm. Escape cancels. Return, double-click and paste cannot approve. If a task list or timer changed during review, check the refreshed list before trying again.

* A task stays on this device until you mark it done. Select it and press Return to review removal. Unsubmitted [board tasks](console-boards.md) are read-only here.
* Give a reminder a local clock time such as `4pm`, `tomorrow at 16:00` or a delay such as `in 2 hours`. An unqualified time that has passed means tomorrow. The review shows the actual date. Lumen stores the instant you confirmed. To cancel, mark the reminder done.
* The desktop checks reminders even after the console closes. On the next check with the desktop unlocked and private, Lumen groups due reminders into one generic alert. The notification omits task text and follows normal notification and quiet settings. If an alert is missed, check **/today reminders**. A due item stays there until marked done. Calendar alarms remain separate.
* Focus uses the desktop timer for 1–240 minutes with Do Not Disturb. It continues after you leave the console. Use the desktop clock to manage a session that includes music or a scene.

## What's included

**Calendar** reads visible local LumenCalendar stores for the two days. Events spanning midnight appear on both days. The panel uses the desktop clock's recurrence rules and reads local and UTC times. It skips stores with named time zones it cannot interpret. Meeting prep lists up to 32 ongoing or upcoming timed events. It suggests up to five local mail subjects and task titles sharing words with the event title. These are keyword matches.

**Mail** reads Local Mail mboxes and their read flags. Search covers sender, subject and the plain-text preview. Use `from NAME about WORDS` to require a sender match. Drafts, Trash, Sent, Junk and Spam are skipped. Previewing a message leaves its flags unchanged. The console does not fetch images, open links, send mail, sync accounts or search online mailboxes.

Scans are bounded. Calendar reads up to 1 MiB and Mail reads up to 4 MiB, starting with the Inbox and favoring recent messages. A partial result can omit large messages, older records and files that cannot be read safely. Use the owning app for the full collection. The panel distinguishes an unavailable source from an empty list.

Today requires a private desktop session. It checks for screen sharing and lock, rejects agent sessions and keeps queries and previews out of model requests. Tasks and reminders use a private file at `$XDG_STATE_HOME/lumenstep/today/items.json` (normally `~/.local/state/lumenstep/today/items.json`). A disposable preview uses its own data.
