# Command Center

Open **`/center`** in the [Lumen console](console.md) to see what’s running, what’s coming up and what you can undo. Press **↑** or **↓** to select a section, then **Return** to open its full view. The selection stays on the section when its contents change.

| Section | What it shows | Return |
| --- | --- | --- |
| System | CPU, memory, download rate and battery charge when reported | `/status` |
| Windows | Focused window first, with app, title and desk or minimized state | `/windows` |
| Workspaces | Active desk first and window counts | `/workspace` |
| Jobs | Desktop activities and local build queue summaries when available | `/jobs` for desktop activities |
| Agents | Running conversations, with requests for permission or an answer first | `/agents` |
| Calendar | Upcoming events from visible local calendars over the next seven days | Fills in `/open Calendar`. Press Return again to launch it. |
| Activity | Recent changes in this console and which still have an undo action | `/activity` |

To undo a change, open **Activity**, select the change and press **u** to review. Opening Activity leaves everything unchanged. For device reminders, open Calendar and press **R**. Calendar keeps its reminder queue inside the app.

## Arrange the sections

Press **c** or open **`/center customize`**. **Space** shows or hides the selected section. **+** moves it up and **−** moves it down. Keep at least one section visible. **Esc** returns to Center. Changes save immediately. If another console changed the layout, reopen Center to load it.

Press **m** to switch between compact and expanded views. For a compact view without changing the saved layout, open **`/center compact`**. Narrow terminals stack sections in a single column. **Home**, **End**, **Page Up** and **Page Down** move through them. Use **/** to filter by section or command and **→** for actions. A click selects, a double-click uses Return, a right-click shows actions and the wheel moves the selection. **Ctrl+R** requests fresh readings. **Esc** leaves Center.

## Readings and privacy

Only an installed personal login reads this machine’s counters. **Sample charts** show fixed examples in a preview or nested desktop. Live charts keep up to 60 readings in memory, with the newest at the right. CPU and network rates need two readings. A dash means the value is unavailable. Percentages use a fixed scale. Download rates scale to the peak traffic in either direction over the displayed interval. Taller views also show the current upload rate.

Center checks desktop access every second while visible. It skips hidden sections, checks build summaries every two seconds, refreshes windows, workspaces and agents every four seconds and reads the bounded local Calendar list once a minute. It refreshes sooner when the desktop reports a changed window or job count or a workspace switch. Opening Customize stops polling.

Sharing, locking or losing desktop access clears the readings and details. The private file `$XDG_CONFIG_HOME/lumenstep/console/center.json` (normally under `~/.config`) stores only section order, hidden sections and compact mode. Center saves no readings, titles, task output, event data or undo tokens.
