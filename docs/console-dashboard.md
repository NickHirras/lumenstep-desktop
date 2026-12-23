# Explore system activity in Lumen

Press **F5** at an empty prompt or type `/status`. Use **↑** and **↓**, the mouse wheel or a click to choose a reading. A wide terminal shows a larger graph beside the list. **Return** expands the selected graph to fill the view. Use **↑** and **↓** to compare readings without closing the graph.

Each column represents one second, up to a minute. The newest reading is on the right. A gap means there was no sample. CPU usage covers all cores. Disk usage covers the volume containing your home folder. Download and upload rates share a scale that adjusts to the visible traffic. Expand a graph to see the scale, peak and average.

Press **Space** to pause readings and **Space** again to start a new series. **Esc** returns from a detail view to the overview. Another **Esc** returns to the prompt.

## Find a process

From the live overview, press **p** to list your own processes. Press **s** to switch between sorting by CPU usage and resident memory (RSS). One fully occupied core counts as 100%, so a multithreaded process can exceed 100%. CPU rates need two readings.

Type to filter by name or PID, or press **Ctrl+F** first to include a shortcut letter, then **Return** to keep the filter while browsing. **Esc** clears it and returns to the original process if still running. Selection follows the process across updates using both PID and start time. This list is read-only. Use Activity Monitor if you need to quit a process.

## Check free space

Press **d** from the overview to see capacity, used space, space available to apps and reserved space on the home volume. These are filesystem counters. Lumen does not walk your folders or read your files.

## Choose the panels

Press **c** from the overview. Use **↑** and **↓** to choose a panel, **Space** to show or hide it and **−** or **+** to move it up or down. Press **→** for the same options in a menu. Keep at least one visible. Press **r** to reset the draft to the default order, **s** to save or **Esc** to discard.

Lumen stores the visible panel names in order in `$XDG_CONFIG_HOME/lumenstep/console/dashboard.json` (normally `~/.config/lumenstep/console/dashboard.json`). Readings, process names and search terms stay in memory. A nested desktop shows labeled sample data. Only a personal login reads local counters. Screen sharing clears the readings and hides details, even when you pause the dashboard.

[Back to the console guide](console.md#live-dashboards)
