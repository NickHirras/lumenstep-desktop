# Home in the Lumen console

Open [Lumen](console.md) for a snapshot beneath the landscape. Click a shortcut to fill the prompt or type **/home** and press **Return** to browse live details. In a small terminal the prompt can show a shorter command list instead. The snapshot stays still while you type and uses no idle timer.

In Home, use **↑↓**, **Page Up**, **Page Down** or the mouse wheel to move. Click a row to select it. The command appears below the gradient line. Press **Return** or double-click to open a dashboard, chat or schedule, or to review an SSH connection. Changes such as pausing notifications fill the prompt for editing. Press **→** for actions on a row, or **/** to filter by name or section. **Esc** goes back without choosing a command. If an item disappears during a refresh, select another row before continuing.

| Section | What you can do |
| --- | --- |
| System | Open the [status dashboard](console-dashboard.md). On a personal login, Home shows CPU, memory and disk usage and battery charge where available. A dash means a measurement is missing. CPU needs two samples. Preview shows window and activity counts. |
| Notifications | Open notification history, pause notifications for 30 minutes or resume delivery. Counts refer to groups. Home never displays notification text. |
| Recent chats | Resume a conversation. Home lists up to three inactive threads in the [conversation browser](console.md#find-conversations-and-monitor-agents) order, with favorites first. Choose **Browse chats** to search all threads. |
| Agent tasks | Check up to three active turns. Questions and permission requests come first. Choose **All tasks** to open the monitor. Leaving Home keeps the agents running. |
| Schedules | Inspect [scheduled workflows](console-automation.md) in order of their next local time, followed by event rules and stopped schedules. A time is a planned slot. A locked or shared session can skip it. |
| Pinned commands | Open a named session with `/session Studio` and use `/pin /status` or `/pin /run Focus` for a saved workflow. Home uses only the current session’s pins. Return to private history with `/session off`. |
| SSH machines | Save a bookmark with `/remote add Studio studio.example.org`. Select its short name and press **f** to move it into or out of favorites. Browsing never connects. Submitting `/remote connect Studio` opens a separate destination review. |

## Make it yours

Press **c** in Home or enter `/home customize`. Select a section and press **Space** to hide or show it. Move a shown section up with **+** or down with **−** (the minus key). Keep at least one section visible. Each change saves immediately. **Esc** returns to Home.

The section order and favorite SSH aliases live in `$XDG_CONFIG_HOME/lumenstep/console/home.json`, normally under `~/.config`. This owner-only file contains no destinations, conversation titles, notification contents or command history. If another console saves a change, reopen Home before editing again.

## Refresh and privacy

The live panel updates every two seconds. Press **Ctrl+R** to refresh sooner. The idle prompt keeps only summary labels such as counts, utilization and the next planned time, plus generic commands. Use `/clear` to clear the transcript and refresh that snapshot. Before sharing your screen, close any private draft or transcript.

If the desktop reports screen sharing, a lock or unavailable status, Home hides details. Home checks again before filling a selected command. Personal system counters are never sampled in Preview. A failed lookup can leave a single section unavailable. Try **Ctrl+R** after the service recovers.
