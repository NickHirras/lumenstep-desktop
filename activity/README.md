# Activity Monitor

Open **✦ → Activity Monitor** or press **Ctrl+Shift+Esc**. A second activation focuses the monitor. In Preview or a nested session, the process list is limited to processes visible in that session.

![Activity Monitor showing process list and resource usage](../docs/screenshots/tour/activity.webp)

Activity Monitor uses the unified 48-unit header, traveling `LMPillMark` view switchers, outlined `LMBarButton` controls (**Quit…** and **Force Quit…** open a review, and only the **Force Quit** confirmation is red), and live-updating Light/Dark semantic palettes.

## Read the system

* **Overview** (Ctrl+1) combines a CPU ring, CPU and memory history, a compact telemetry strip (CPU/GPU temperature, fan speed, power draw, and live disk/network throughput when sensors are present), and the process list. At small sizes the current readings take priority. **Processes** (Ctrl+2) devotes the window to the list.
* **Resources** (Ctrl+3) shows the larger CPU and memory plots, per-core sparklines, GPU utilization, VRAM and hardware telemetry, Thermals & Fans, Disk I/O and Network throughput charts, Power/Battery/Clocks/Throttling and Linux PSI pressure, load averages, uptime, task counts, memory breakdown, processor, kernel and host. Scroll or use Page Up and Page Down.
* When a managed Assistant model is in memory, **Resources** shows the active model, processor, state, sampled worker RAM and VRAM, measured generation speed, completed request count and time since the last completed request. It also shows a fallback reason when available. Missing measurements are marked **Unavailable**, including before a first completed request. Once idle, it shows the time until automatic unloading. **Unload Model** (Ctrl+Shift+M) releases the idle worker and keeps the downloaded model and your conversation. The next request loads it again. This live row stays out of paused samples and exports. External model services manage their own memory.
* **Services** (Ctrl+4) lists systemd user and system units with live cgroup-rolled CPU and memory totals, search, and scope filters (**All services**, **Running**, **User**, **Failed**).
* **Pause** (Ctrl+P) freezes the displayed sample and reveals the **Flight Recorder** scrubber in the footer. Step backward (**Ctrl+[**), step forward (**Ctrl+]**), drag the timeline handle, or choose **View → Flight Recorder → Jump to Live** (**Ctrl+0**) to inspect up to 60 recorded snapshots before resuming. **Refresh** (Ctrl+R) takes a new reading even while paused. The monitor updates every 2 seconds unless you choose 0.5, 1 or 5 in **View → Update Interval**, and switch between Celsius (°C) and Fahrenheit (°F) in **View → Temperature Unit**.
* **View → Copy System Report** (**Ctrl+Shift+C**) copies a plain-text telemetry summary of the displayed snapshot (live or Flight Recorder). **View → Export Snapshot…** (**Ctrl+E**) writes a JSON snapshot (`activity-snapshot-YYYYMMDD-HHMMSS.json`) to `~/Documents` (or `LUMEN_ACTIVITY_EXPORT_DIR`).

History holds 60 readings in fixed slots. The newest sits on the right. Unused slots stay blank. Resuming, changing the interval or recovering from a sampling failure starts a new series. Horizontal steps count samples, including manual refreshes. A longer interval covers more time. The first CPU reading needs two snapshots. The CPU scale expands from 25% to 50% or 100% as needed. Peak and mean cover the displayed readings. The ring separates user, system, I/O wait and idle time. In Resources the CPU plot stacks I/O wait below system and user time. Per-core activity excludes I/O wait. The process CPU share uses the whole machine's capacity.

Memory usage is total minus available memory. The second line shows swap usage as a percentage of swap capacity when swap is configured. Current readings and text summaries remain available independently of the colors and motion.

### GPU graphs

Open **Resources** (Ctrl+3) to compare GPUs. Each GPU number matches the Linux DRM card number. The name can describe a family of cards when the exact model is unknown. **Utilization** shows how busy the whole GPU is, with the mean and peak of the available readings. **VRAM** shows the share of video memory in use and the used and total amounts reported by the driver. On integrated graphics this pool can be smaller than the system memory available to graphics.

Both plots use a 0–100% scale and the same history as CPU and memory. **Suspended** means sampling skips that card’s counters while it sleeps. A dash or a gap means no reading was available. A real 0% reading sits on the baseline.

Activity Monitor reads [GPU load](https://docs.kernel.org/gpu/amdgpu/thermal.html) and [VRAM counters](https://docs.kernel.org/gpu/amdgpu/driver-misc.html) from `/sys/class/drm/card*/device` on drivers such as AMDGPU, along with suspend-safe GPU temperature (edge, hotspot and memory), fan RPM, power draw, and core/memory clocks from the card's hwmon and clock interfaces. It needs `gpu_busy_percent` for utilization and `mem_info_vram_used` and `mem_info_vram_total` for memory. Support for each is independent. If the driver or session exposes neither, Resources shows **GPU metrics unavailable**.

### Thermals, I/O, power and pressure

* **Thermals & Fans** reads Linux `hwmon` and `thermal_zone` channels, groups sensors by subsystem, shows hardware high/critical thresholds when exposed, and follows **View → Temperature Unit** (°C/°F). Sleeping GPUs are skipped to avoid waking suspended devices.
* **Disk I/O & Network** plots live aggregate read/write and receive/transmit throughput from `/proc/diskstats` and `/proc/net/dev` alongside active block devices and network interfaces.
* **Power & Pressure** shows AC/battery status, draw and remaining time, CPU package power, current CPU clock range and governor, active power profile, thermal throttle counts, and Linux PSI (Pressure Stall Information) for CPU, memory and I/O.

## Find and inspect a process

**Overview** and **Processes** focus the search field automatically when opened so you can start typing right away. Use **Ctrl+F** to return to the search field from anywhere and search process names, users, command lines and PID fragments. Enter `pid:123` for an exact PID. Use **All processes**, **My processes** or **Active** to narrow the list. Active includes running tasks and processes using at least 0.05% of total CPU or 0.5% GPU engine time. Clear or press Escape in search to return to the unfiltered selection. Only matching rows can receive commands.

Click a heading to sort and click again to reverse. The sort menu and **View → Sort By** include all nine fields—including **Power** and **Disk I/O**—even when there is no room for their columns (**Power** appears alongside CPU and Memory on standard widths and whenever sorted by Power; **Disk I/O** appears when sorted by Disk I/O or on wider windows). **Power** estimates each process’s energy impact from its CPU use, per-process GPU engine activity (from `/proc/<pid>/fdinfo`, deduplicated by DRM client), wakeups per second (context switches from `/proc/<pid>/status`) and Disk I/O throughput. While discharging on battery with a live wattage sensor, **Power** shows estimated watts (`~W`) scaled proportionally against live battery draw with an idle/platform baseline; on AC or without a discharging battery sensor, it shows the unitless Energy Impact score. Use **View → Process Tree** (**Ctrl+T**) for hierarchical parent-child view, **View → Group by App** (**Ctrl+G**) to roll multi-process applications into one row with combined CPU, Power, memory, threads and Disk I/O, and **Process → Select Parent Process** (**Ctrl+U**) to jump to the selected process's parent (clearing active filters when needed). While the pointer moves over the list, rows keep their places and only the numbers change. The list sorts itself again once the pointer has rested for four seconds. Up, Down, Home and End move through the list. **Return**, double-click or **Details** (Ctrl+I) opens the inspector. In narrow or portrait windows use **Back** or Escape to return. The list tracks the process ID and kernel start time across updates and preserves the focused row's position when space permits. When the selected process ends, nothing is selected, so no command moves on to the process beside it.

Drag the divider to resize Details, or drag toward the window edge to fold it. Click the edge grip or drag inward to restore it. Escape cancels a drag. The docked width and visibility survive temporary compact layouts. Choose **View → Reset Details Pane** to restore automatic sizing.

The inspector shows the parent, owner, state, CPU time, estimated Power and Power mix (CPU, GPU, Wakeups and I/O share), wakeup rate, GPU activity, memory, thread and open file counts, priority, live Disk I/O rate and I/O totals, per-process GPU VRAM and engine time (via `/proc/<pid>/fdinfo`), voluntary and involuntary context switches, executable, working directory and command. A dash means unavailable. **Copy Info** copies a process summary including active Disk I/O, Power and the command line. Check arguments for private information before sharing it.

## Control or quit a process

Prefer the app's own Quit command so it can offer to save changes. **Process → Suspend Process** sends `SIGSTOP` to pause a runaway process without terminating it, and toggles to **Resume Process** (`SIGCONT`) when stopped. What this session runs in, such as the window manager, is never suspended, since nothing would be left to resume it. **Process → Priority** offers **High**, **Normal**, **Low** and **Lowest** (nice −5, 0, 10 and 19) and applies to every thread of the process. Linux lets anyone lower a priority and only an administrator raise it again, so the levels this account can't reach are dimmed. **Quit Process…** (Ctrl+K) asks the selected process to exit with SIGTERM. It can ignore the request. **Force Quit Process…** (Ctrl+Shift+K) sends SIGKILL and may lose unsaved work. Each termination requires a separate review, which keeps the process number, owner, start time and signal behind **Show Details**. Return, Escape and closing the owner cancel the review. To confirm from the keyboard, Tab to the named action and press Space. Live process controls are disabled while inspecting older Flight Recorder snapshots.

Activity Monitor protects PID 1, itself and processes belonging to other users. It opens a Linux pidfd for the reviewed process, checks the name, owner and start time again on confirmation, and sends only the reviewed signal through that handle. A missing handle, changed identity or failed permission check stops the operation. Refresh and select the intended process again. A successful send confirms signal delivery to the kernel. Refresh to check whether the process exited.

## Build and verify

The desktop build compiles the Objective-C app with GNUstep AppKit and the opt-in LumenKit headers. Sampling reads Linux `/proc`, DRM sysfs, `hwmon`, `thermal_zone` and power-supply interfaces directly on a serial worker. What seldom changes about a process (its command line, service and app group) is read when the process first appears or takes another name, then every eighth sample. No additional service is required. In the development container run `bash activity/build.sh`. The launcher prefers the installed bundle under `/opt`, with a local build fallback and overrides `LUMEN_ACTIVITY_APP` and `LUMEN_ACTIVITY_THEME`. Launch options include `-View processes`, `-View resources`, `-View services`, `-Search <query>`, `-Interval 0.5` (0.25–10 seconds), `-TreeView YES`, `-GroupByApp YES` and `-TemperatureUnit F`.

With the desktop development image and theme built, run `bash activity/test.sh` from the checkout. Set `LUMEN_TEST_IMAGE` to use a private desktop image. The test compiles into ignored `build/activity/`, uses simulated DRM cards to exercise suspension, missing counters, device replacement and history rollover, then launches a private headless Wayland session with networking disabled and XWayland masked, where the window reads the made-up computer of `activity/fixtures.sh`. It checks the AT-SPI tree, live model measurements and unavailable readings, paused-sample privacy, keyboard and pointer input, stable focus and viewport, review, stale targets and clean exit. The model and compact-model captures use a synthetic worker. Only disposable container processes are signaled. Screenshots and logs stay in the build directory.

### Measure what it costs

`bash activity/bench` builds the monitor and measures it in a disposable container with no network. It gives it 300 and then 3,000 made-up processes ([bench-procs.c](bench-procs.c)) and the made-up computer of [fixtures.sh](fixtures.sh), which the test reads too. It needs the desktop image and the theme, and takes about half an hour. Name parts to run only those.

* **sampler** takes readings with no window ([bench.m](bench.m)). It reports processor time, files opened and memory asked for per reading, what sixty kept snapshots hold, each part of a reading by itself, and what the kernel takes to hand over each file of every process. Nothing the sampler does can cost less than that last figure.
* **app** opens the real window, maximized at 1920×1200 in a headless session, once for each view and once minimized, covered and paused. It reports processor time per reading for the main thread and for the rest, wakeups and memory.
* **explain** opens each again with [bench-shim.c](bench-shim.c) preloaded, because the image has neither `strace` nor `perf`. It reports the files opened by kind, where the processor time goes by feature, what the window sends the compositor, and the longest stall of the main loop while someone searches, sorts and walks the longer list.
* **floor** measures a window with only the header in it ([bench-floor.m](bench-floor.m)). No app that wears the theme costs less, so what the monitor costs above it is its own.
* **soak** runs the window at four readings a second for five minutes while processes come and go, then the sampler for 10,000 readings, and reports growth, open files and how the window closed.
* **sanitize** runs the sampler under the address and undefined-behaviour sanitizers.

`BENCH_SECONDS`, `BENCH_PROCESSES` and `BENCH_SOAK` change how long and how many. The result is `build/activity/bench/result.json`, beside the logs and profiles. `bash activity/bench compare` puts the last run next to [bench-baseline.json](bench-baseline.json), which [bench-baseline.md](bench-baseline.md) shows as tables. Run it after changing the sampler, what a view draws or when the monitor reads, and compare only runs from the same computer.

What it cannot tell: a headless session draws in software, so the compositor's figure says nothing about a graphics card or a battery. The made-up sensors answer at once, so `real_sensors` times this computer's own, read-only. A process number that is used again and a `/proc` that answers with nonsense are not made up yet.

### Using the chart in another view

Import [LumenChart.h](../kit/LumenChart.h) in a flipped view. Keep the sample buffer in the model. Pass the same slot count and ceiling to aligned series. For a sparkline with a 60-sample window and a percentage scale, draw with

```objc
LMChartRange range = LMChartMeasure(values, count);
LMChartDraw(plot, values, count, 60, 100, LMColorAccentText(), YES);
```

Use `range.count` to distinguish no measurements from a measured zero. Include the value, unit, interval or sample count, and relevant range in visible text and the accessible summary. Nonfinite readings leave gaps. Drawing takes the newest samples that fit and leaves unused slots on the left. Measure the same slice when passing more than one window of data. Reserve half a marker on all sides of the plot. The chart uses no timers.

The CPU ring draws inspiration from the GNUstep TimeMon dock app. LumenActivity is an independent GPL-2.0-or-later implementation.
