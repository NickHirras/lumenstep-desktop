# Investigate a hot or slow computer

Ask **Why is my laptop running hot today?** at the Lumen prompt. The same question works after `/diagnose`. Lumen takes a short local reading and suggests what to check. You can do this without an AI account.

## Compare two readings

1. While the desktop is idle, enter `/health save Idle`. Review the readings and press **y** to keep them. In a short window, press **Page Down** to reach the end of the review.
2. Start the work that seems to cause the problem. Enter `/health` to see the current readings and up to three of your busiest processes. Press **r** to take a fresh reading or **Esc** to leave.
3. Enter `/health compare Idle` for a fresh reading alongside the saved one. Look for changes in CPU use, CPU temperature and power mode. A change from 10% to 30% is 20 percentage points, shown as **+20 pp**.
4. To keep the second reading too, use `/health save Busy`. Revisit both with `/health compare Idle Busy`. Each save takes a new reading.

Use **l** or `/health list` to browse snapshots. Choose one with the arrow keys or a click. **Return** compares it with a fresh reading. **d** or `/health remove Idle` opens a removal review. Press **y** to remove it or **Esc** to cancel.

### Reading the numbers

CPU usage covers all cores. Each process uses a scale of 100% per core, so one process can exceed 100%. The busiest process can change between readings. Use [the live dashboard](console-dashboard.md#find-a-process) to watch it over time.

Battery rate is the power reported by the battery while charging or discharging. A dash means no reading was available. CPU temperature depends on sensor support. Shell exits and launch failures are counts in the last 128 KiB of the latest desktop session log. The counts can fall when older entries leave that range or a new session begins.

On a personal desktop login, Lumen reads local counters. The nested desktop shows labeled samples. You cannot compare samples with measured readings. Locking or sharing the desktop hides the panel. Reopen it after unlocking or ending the share.

## Review a change

When Performance mode is active and the computer supports Balanced, press **b** in the health view to inspect the proposed switch. Press **Return** to review it and **y** to apply. The console checks the power mode again afterward. To see whether the temperature changed, compare another reading under the same workload. A confirmed setting change alone cannot establish the cause of the heat.

## Share a report

* Press **e** to start an export command, or enter `/health export ~/Desktop/Report.txt`. Review the new file path and the full report before pressing **y**. Use an existing folder and a new filename. Lumen never overwrites files or follows links during export.
* Press **a** on a reading or comparison to put the summary in a new chat draft. Edit it before reviewing the destination and approving the send. Escape backs out of the send review.

The report, chat draft and saved snapshots include the UTC time, aggregate readings and log counts. Process names, IDs, command arguments and log text stay out. Snapshots stay in the private `$XDG_STATE_HOME/lumenstep/health` folder, normally `~/.local/state/lumenstep/health`. Keep up to 32. Names can contain up to 32 letters, digits, dashes and underscores, starting with a letter or digit.

From a shell, `lumen health --json` and `lumen health compare Idle --json` return readings. Save, remove and export commands only preview changes there. All checks require an unlocked LumenStep desktop.

[Back to the console guide](console.md#troubleshoot-a-problem)
