# Activity Monitor

Open **✦ → Activity Monitor** or press **Ctrl+Shift+Esc**. A second activation focuses the monitor. In Preview or a nested session, the process list is limited to processes visible in that session.

## Read the system

* **Overview** (Ctrl+1) combines a CPU ring, CPU and memory history, and the process list. At small sizes the current readings take priority. **Processes** (Ctrl+2) devotes the window to the list.
* **Resources** (Ctrl+3) shows the larger plots, logical CPUs, load averages, uptime, task counts, memory breakdown, processor, kernel and host. Scroll or use Page Up and Page Down.
* **Pause** (Ctrl+P) freezes the displayed sample. **Refresh** (Ctrl+R) takes a new reading even while paused. Choose a 0.5, 1, 2 or 5 second interval in **View → Update Interval**.

History holds 60 readings in fixed slots. The newest sits on the right. Unused slots stay blank. Resuming, changing the interval or recovering from a sampling failure starts a new series. Horizontal steps count samples, including manual refreshes. A longer interval covers more time. The first CPU reading needs two snapshots. The CPU scale expands from 25% to 50% or 100% as needed. Peak and mean cover the displayed readings. The ring separates user, system, I/O wait and idle time. In Resources the CPU plot stacks I/O wait below system and user time. Per-core activity excludes I/O wait. The process CPU share uses the whole machine's capacity.

Memory usage is total minus available memory. The second line shows swap usage as a percentage of swap capacity when swap is configured. Current readings and text summaries remain available independently of the colors and motion.

## Find and inspect a process

Use **Ctrl+F** to search process names, users, command lines and PID fragments. Enter `pid:123` for an exact PID. Use **All processes**, **My processes** or **Active** to narrow the list. Active includes running tasks and processes using at least 0.05% of total CPU. Clear or press Escape in search to return to the unfiltered selection. Only matching rows can receive commands.

Click a heading to sort and click again to reverse. The sort menu and **View → Sort By** include all seven fields even when there is no room for their columns. Up, Down, Home and End move through the list. **Return**, double-click or **Details** (Ctrl+I) opens the inspector. In compact windows use **Back** or Escape to return. The list tracks the process ID and kernel start time across updates and preserves the focused row's position when space permits.

The inspector shows the parent, owner, state, CPU time, memory, thread and open file counts, priority, I/O totals, voluntary and involuntary context switches, executable, working directory and command. A dash means unavailable. **Copy Info** copies a process summary including the command line. Check arguments for private information before sharing it.

## Quit a process

Prefer the app's own Quit command so it can offer to save changes. **Quit Process…** (Ctrl+K) asks the selected process to exit with SIGTERM. It can ignore the request. **Force Quit Process…** (Ctrl+Shift+K) sends SIGKILL and may lose unsaved work. Each requires a separate review. Return, Escape and closing the owner cancel the review. To confirm from the keyboard, Tab to the named action and press Space.

Activity Monitor protects PID 1, itself and processes belonging to other users. It opens a Linux pidfd for the reviewed process, checks the name, owner and start time again on confirmation, and sends only the reviewed signal through that handle. A missing handle, changed identity or failed permission check stops the operation. Refresh and select the intended process again. A successful send confirms signal delivery to the kernel. Refresh to check whether the process exited.

## Build and verify

The desktop build compiles the Objective-C app with GNUstep AppKit and the opt-in LumenKit headers. Sampling reads Linux `/proc` directly on a serial worker. No additional service is required. In the development container run `bash activity/build.sh`. The launcher prefers the installed bundle under `/opt`, with a local build fallback and overrides `LUMEN_ACTIVITY_APP` and `LUMEN_ACTIVITY_THEME`. Launch options include `-View processes`, `-View resources` and `-Interval 0.5` (0.25–10 seconds).

With the desktop development image and theme built, run `bash activity/test.sh` from the checkout. Set `LUMEN_TEST_IMAGE` to use a private desktop image. The test compiles into ignored `build/activity/`, exercises chart geometry and snapshot rollover, then launches a private headless Wayland session with networking disabled and XWayland masked. It checks the AT-SPI tree, keyboard and pointer input, stable focus and viewport, review, stale targets and clean exit. Only disposable container processes are signaled. Screenshots and logs stay in the build directory.

### Using the chart in another view

Import [LumenChart.h](../kit/LumenChart.h) in a flipped view. Keep the sample buffer in the model. Pass the same slot count and ceiling to aligned series. For a sparkline with a 60-sample window and a percentage scale, draw with

```objc
LMChartRange range = LMChartMeasure(values, count);
LMChartDraw(plot, values, count, 60, 100, LMColorAccentText(), YES);
```

Use `range.count` to distinguish no measurements from a measured zero. Include the value, unit, interval or sample count, and relevant range in visible text and the accessible summary. Nonfinite readings leave gaps. Drawing takes the newest samples that fit and leaves unused slots on the left. Measure the same slice when passing more than one window of data. Reserve half a marker on all sides of the plot. The chart uses no timers.

The CPU ring draws inspiration from the GNUstep TimeMon dock app. LumenActivity is an independent GPL-2.0-or-later implementation.
