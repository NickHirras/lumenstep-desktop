# Home in the Lumen console

Open [Lumen](console.md) for a snapshot beneath the landscape. Click a shortcut to fill the prompt or type **/home** and press **Return** for live details. The prompt keeps the first shortcuts that fit, in your chosen order. A narrow terminal uses one column. The smallest terminals show a shorter command list.

In Home, use **↑↓**, **Page Up**, **Page Down** or the mouse wheel to move. Click a row to select it. The command appears below the gradient line. **Return** or a double-click performs the action shown in the footer. **Open** takes you to a view or review. **Fill prompt** leaves the command ready to edit or submit. Press **→** for actions on a row, **/** to filter by name or section and **Esc** to go back. If an item disappears or its action changes during a refresh, select another row before continuing.

## Make it yours

Press **c** in Home or enter `/home customize`. Select a section and press **Space** to hide or show it. Move a shown section up with **+** or down with **−** (the minus key). Keep at least one section visible. Each change saves immediately. **Esc** returns to Home. If you customized Home before, your selection stays intact. Turn on any new sections here.

For example, move **Recent projects**, **Saved layouts** and **Pinned commands** to the top. Choose a project with `/project ~/Studio`, arrange your tabs and use `/tabs save Work`. Then start a named session with `/session Studio` and enter `/pin /status`. Open `/home` to see your shortcuts. Use `/clear` to clear the transcript and refresh the prompt snapshot.

| Section | What you can do |
| --- | --- |
| System | Open the [status dashboard](console-dashboard.md). A personal login shows CPU, memory, disk and available battery readings. A dash means a missing measurement. CPU needs two samples. Preview shows window and activity counts. |
| Notifications | Open history, pause notifications for 30 minutes or resume delivery. Counts refer to groups. Home leaves out notification text. |
| System issues | Check a home disk or memory at 90% use or higher, or a battery at 15% charge or lower. Each row opens the relevant check or dashboard. These readings require a personal login. |
| Assistant tasks | Check up to three active turns. Questions and permission requests come first. Choose **All tasks** for the agent monitor. Leaving Home keeps the agents running. |
| Upcoming events | See up to three local Calendar events over seven days, including today’s all-day events. Times are local. Select an event to fill in `/open Calendar`. This opens the app without passing an event title. |
| Recent projects | Return to one of the last five [project folders](console-project.md) chosen with `/project` in this console across its tabs. Select a folder to fill in its quoted path. Hidden folders, credential paths and replaced or missing folders are omitted. |
| Saved layouts | See the first three saved tab layouts by name. Select one to fill in `/tabs open NAME` or use `/tabs list` to see every name. |
| Live activities | Check up to three active jobs and their progress where available. Open a job when its app supports it, or choose **All activities** for the Jobs dashboard. |
| Pinned commands | Use `/pin /status` or `/pin /run Focus` for a saved workflow. Home uses only the current named session’s pins. Settings changes and workflows fill the prompt. Return to private history with `/session off`. |
| Recent chats | Resume a conversation. Home lists up to three inactive threads in [conversation browser](console.md#find-conversations-and-monitor-agents) order, with favorites first. Choose **Browse chats** to search all threads. |
| Schedules | Inspect [scheduled workflows](console-automation.md) in order of their next local time, followed by event rules and stopped schedules. A locked or shared session can skip a planned slot. |
| SSH machines | Save a bookmark with `/remote add Studio studio.example.org`. Select its short name and press **f** to toggle its favorite status. Browsing never connects. Submitting `/remote connect Studio` opens a separate destination review. |

## Refresh and privacy

The prompt keeps only aggregate labels, generic shortcuts and the next planned schedule time. It stays still while you type and uses no idle timer. Home refreshes every two seconds while open. Press **Ctrl+R** to refresh sooner. Home hides details if the desktop is locked, shared or unavailable. It checks again before filling a selected command. Before sharing your screen, close any private draft or transcript.

Home skips empty or unavailable sources where possible. Calendar checks up to 64 directory entries and 512 KiB of local `.ics` files per snapshot, respects hidden calendars and skips links. Its count covers this short list, with **3+** when more events are available. It never contacts online accounts. Open Calendar for the full agenda.

Recent project paths stay in memory until you quit the console. Saved layouts and named-session pins use their existing private stores. Home saves only section order and favorite SSH aliases in `$XDG_CONFIG_HOME/lumenstep/console/home.json`, normally under `~/.config`. If another console saves a change, reopen Home before editing again.
