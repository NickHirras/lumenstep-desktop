# Activity Monitor

Open **✦ → Activity Monitor** or press **Ctrl+Shift+Esc**. A second activation focuses the monitor. In Preview or a nested session, the process list is limited to processes visible in that session.

![Activity Monitor showing process list and resource usage](../docs/screenshots/tour/activity.webp)

## Find it with one action

| What you want to know or do | Keyboard | Pointer |
| --- | --- | --- |
| What drains the battery, the processor or the memory | **Ctrl+Shift+B**, **Ctrl+Shift+U** or **Ctrl+Shift+R** | Click **Power**, **CPU** or **Memory** |
| Quit an app that hangs | **Ctrl+K**, or **Ctrl+Shift+K** to force it: the app is the first row and already selected | Click **Quit…** or **Force Quit…** |
| Is it hot, or slowed by heat | In the summary at launch. **Ctrl+2** for every sensor | In the summary at launch. Click **System** |
| What is this process | **Up** or **Down** to it | Click it |
| Which service failed | **Ctrl+3**: it is the first row | Click **Services** |

`bash activity/ux-test` holds the window to this table. The review before an app is quit is a question of its own.

## Read the system

* **Processes** (Ctrl+1) is the list, with a **Summary** of the computer above it: a CPU ring, CPU and memory history, and a strip with CPU and GPU temperature, fan speed, power draw and disk and network throughput where there are sensors. It says **Slowed by heat** when heat held the processor back in the last minute. Click **Summary** or choose **View → Show Summary** to fold it to one line with CPU and memory. That is remembered, and a folded summary reads no sensors. It folds by itself where the list would have fewer than five rows, and is not shown in the smallest window.
* **System** (Ctrl+2) has a section each for **Processor** (per-core sparklines, load averages, uptime, task counts, pressure, kernel and host), **Memory**, **Graphics**, **Temperatures & Fans**, **Disk**, **Network** and **Power**. The index beside them shows the current figure of each and goes to it. In a narrow window it is the **Go To** menu, and **View → Section** always has it. Click a heading, or press Left and Right in the index, to fold and open a section. That is remembered. A folded section is not read, and one that opens is read at once. Scroll or use Page Up and Page Down.
* When a managed Assistant model is in memory, **System** shows the active model, processor, state, sampled worker RAM and VRAM, measured generation speed, completed request count and time since the last completed request. It also shows a fallback reason when available. Missing measurements are marked **Unavailable**, including before a first completed request. Once idle, it shows the time until automatic unloading. **Unload Model** (Ctrl+Shift+M) releases the idle worker and keeps the downloaded model and your conversation. The next request loads it again. This live row stays out of paused samples and exports. External model services manage their own memory.
* **Services** (Ctrl+3) lists systemd user and system units with live cgroup-rolled CPU and memory totals, search, and scope filters (**All services**, **Running**, **User**, **Failed**). Failed ones come first, and the status line counts them. The totals follow every reading. The list of units and their states is asked from systemd over D-Bus when the view opens, on **Refresh Now**, when the window comes back into sight, and otherwise every 30 seconds while the view is in front, never in another view or out of sight. A unit that fails shows as failed within 30 seconds, and the status line says when the list was read (**Read 9:31:07 AM**). Paused, it says **Reading from** and one time for the list and its figures, the older of the two, and the list is not read again until you resume, refresh or open the view.
* **Pause** (Ctrl+P) freezes the displayed sample and reveals the **Flight Recorder** scrubber in the footer. Step backward (**Ctrl+[**), step forward (**Ctrl+]**), drag the timeline handle, or choose **View → Flight Recorder → Jump to Live** (**Ctrl+0**) to inspect up to 60 recorded snapshots before resuming. **View → Refresh Now** (Ctrl+R) takes a new reading even while paused. Figures that stand still say so: the status line has **Reading from** and the time while the window is paused, and after it was out of sight until new ones arrive. The monitor updates every 2 seconds unless you choose 0.5, 1 or 5 in **View → Update Interval**, and switch between Celsius (°C) and Fahrenheit (°F) in **View → Temperature Unit**.
* **View → Copy System Report** (**Ctrl+Shift+C**) copies a plain-text telemetry summary. Live, it takes a full reading of the computer for it, half a second long, whichever view is in front. Paused, it writes the displayed snapshot. **View → Export Snapshot…** (**Ctrl+E**) writes a JSON snapshot (`activity-snapshot-YYYYMMDD-HHMMSS.json`) to `~/Documents` (or `LUMEN_ACTIVITY_EXPORT_DIR`) in the same way. A held snapshot can lack what the view it was taken for does not show. The summary then says **Not read in this snapshot**, and the JSON names the parts in `notRead` and gives them as `null`.

In the JSON, `cpuPercent` is a share of all cores and `cpuCorePercent` counts one core in full use as 100, as `processUnits` says. A process whose power is too small to measure has `powerWatts: null` and `powerWattsBelow: 0.10`. `timeRemainingUntil` says whether `timeRemainingSeconds` runs until the battery is `"empty"` or `"full"`. The Assistant reads the same two scales as `cpu_percent` and `cpu_core_percent`.

While nobody can see the window, Activity Monitor reads nothing at all: minimized, covered whole by another window, on another workspace or with the screen off. On return it reads at once and starts a new series, so no chart or rate spans the time away. Until that reading arrives, the figures from before stay in place with their selection, details and any open review. A paused monitor stays paused on its held reading. The Wayland backend's [screen notices](../wayland/README.md#components) say when a window leaves and returns. Under a compositor that never sends them, only the app's own **Window → Minimize** stops the reading.

The monitor reads what the view in front shows. Choosing another view reads at once for that view, and once more half a second later where a rate needs two readings. Charts in **System** and the summary have a gap for disks, network, power, temperatures and GPUs where another view was in front or the section was folded. A snapshot in the Flight Recorder that lacks something the view shows says **Not read in this snapshot** in the status line. Choosing another view while paused on the latest snapshot takes one full reading and holds that one instead. Older snapshots stay as they were taken.

History holds 60 readings in fixed slots. The newest sits on the right. Unused slots stay blank. Resuming, coming back into sight, changing the interval or recovering from a sampling failure starts a new series. Horizontal steps count samples, including manual refreshes. A longer interval covers more time. The first CPU reading needs two snapshots, and the second comes half a second after the window opens on **Processes**. The CPU scale expands from 25% to 50% or 100% as needed. Peak and mean cover the displayed readings. The ring separates user, system, I/O wait and idle time. In System the CPU plot stacks I/O wait below system and user time. Per-core activity excludes I/O wait. The computer's CPU figures are shares of all its cores, from 0 to 100%. A process, an app's row and a service count one core in full use as 100%, so theirs can go above 100%. The column is headed **% of core**, and the details show both **CPU of one core** and **CPU of all cores**. The figure of an app's row is the sum of its processes'.

Durations and battery figures say what they are: **Uptime 3d 4h**, **Battery 74% · 8.1 W**, **74% charged · Discharging · 2h 05m left** or **0h 40m to full**. A battery that gives no status shows **Battery power**, not that it is charging. A fan shows its speed and what it is set to, **3,320 RPM · Set to 66%**.

Memory usage is total minus available memory. The second line shows swap usage as a percentage of swap capacity when swap is configured. Current readings and text summaries remain available independently of the colors and motion.

### GPU graphs

Open **System** (Ctrl+2) to compare GPUs. Each GPU number matches the Linux DRM card number. The name can describe a family of cards when the exact model is unknown. **Utilization** shows how busy the whole GPU is, with the mean and peak of the available readings. **VRAM** shows the share of video memory in use and the used and total amounts reported by the driver. On integrated graphics this pool can be smaller than the system memory available to graphics.

Both plots use a 0–100% scale and the same history as CPU and memory. **Suspended** means sampling skips that card’s counters while it sleeps. A dash or a gap means no reading was available. A real 0% reading sits on the baseline.

Activity Monitor reads [GPU load](https://docs.kernel.org/gpu/amdgpu/thermal.html) and [VRAM counters](https://docs.kernel.org/gpu/amdgpu/driver-misc.html) from `/sys/class/drm/card*/device` on drivers such as AMDGPU, along with suspend-safe GPU temperature (edge, hotspot and memory), fan RPM, power draw, and core/memory clocks from the card's hwmon and clock interfaces. It needs `gpu_busy_percent` for utilization and `mem_info_vram_used` and `mem_info_vram_total` for memory. Support for each is independent. If the driver or session exposes neither, System shows **GPU metrics unavailable**.

### Thermals, I/O, power and pressure

* **Thermals & Fans** reads Linux `hwmon` and `thermal_zone` channels, groups sensors by subsystem, shows hardware high/critical thresholds when exposed, and follows **View → Temperature Unit** (°C/°F). Sleeping GPUs are skipped to avoid waking suspended devices.
* **Disk** and **Network** plot live aggregate read/write and receive/transmit throughput from `/proc/diskstats` and `/proc/net/dev` alongside active block devices and network interfaces.
* **Power** shows AC/battery status, draw and remaining time, CPU package power, current CPU clock range and governor, active power profile and how often heat slowed the processor since startup.
* **Processor** shows Linux PSI (Pressure Stall Information) for CPU, memory and I/O.

## Find and inspect a process

The list starts with apps. An app and the helpers it started are one row with their figures added up, and a process with a window of its own is an app of its own. Then come background processes, and the kernel's own threads in one row. Click the arrow, or press Right and Left, to open and close a row. When one process takes most of what the list is sorted by, its row says **Mostly** and names it. The desktop tells which processes have windows. Where it can't be asked, an app is what the session started as one.

Sorting by a column puts the busiest first, app or not. **View → Sort By → Apps First** (Ctrl+Shift+A) goes back. **View → Flat List** has a row for every process, **View → Process Tree** (**Ctrl+T**) shows who started whom, and **View → Group by App** (**Ctrl+G**) returns to apps. The choice is remembered.

The keyboard starts in the list, and what you type goes to the search. **Ctrl+F** goes there from anywhere. Search process names, users, command lines and PID fragments, or enter `pid:123` for an exact PID. Use **All processes**, **My processes** or **Active** to narrow the list. Active includes running tasks and processes using at least 0.05% of all cores or 0.5% GPU engine time. Clear or press Escape in search to return to the unfiltered selection. Only matching rows can receive commands.

**Not Responding.** An app that hangs is marked in its row and comes first while apps are first. The mark is the desktop's: it asks a window for a sign of life when someone clicks it or asks it to close, and marks it when nothing comes back. So an app nobody has clicked since it hung is not marked, and one that answers again loses the mark. Programs without a window have no such sign and are never marked. If the desktop can't be asked, no app is marked.

Click a heading to sort and click again to reverse. The sort menu and **View → Sort By** include all nine fields—including **Power** and **Disk I/O**—even when there is no room for their columns (**Power** appears alongside CPU and Memory on standard widths and whenever sorted by Power; **Disk I/O** appears when sorted by Disk I/O or on wider windows). **Power** estimates each process’s energy impact from its CPU use, per-process GPU engine activity (from `/proc/<pid>/fdinfo`, deduplicated by DRM client), wakeups per second (context switches from `/proc/<pid>/status`) and Disk I/O throughput. While discharging on battery with a live wattage sensor, **Power** shows estimated watts (`~W`) scaled proportionally against live battery draw with an idle/platform baseline; on AC or without a discharging battery sensor, it shows the unitless Energy Impact score. The column is headed **Est. power**. The watts are a share of the battery's draw, not a measurement of the process, so anything below 0.1 W shows as **<0.1 W**. Use **Process → Select Parent Process** (**Ctrl+U**) to jump to the selected process's parent (clearing active filters when needed). While the pointer moves over the list, rows keep their places and only the numbers change. The list sorts itself again once the pointer has rested for four seconds. Up, Down, Home and End move through the list. The bar under it names the selected row, its PID, user and command, or says why it can't be quit. **Return**, double-click or **Details** (Ctrl+I) opens the inspector. In narrow or portrait windows use **Back** or Escape to return. The list tracks the process ID and kernel start time across updates and preserves the focused row's position when space permits. When the selected process ends, nothing is selected, so no command moves on to the process beside it.

Drag the divider to resize Details, or drag toward the window edge to fold it. Click the edge grip or drag inward to restore it. Escape cancels a drag. The docked width and visibility survive temporary compact layouts. Choose **View → Reset Details Pane** to restore automatic sizing.

The inspector shows the parent, owner, state, CPU time, CPU of one core and of all cores, estimated power and power mix (CPU, GPU, Wakeups and I/O share), wakeup rate, GPU activity, memory, thread and open file counts, priority, live Disk I/O rate and I/O totals, per-process GPU VRAM and engine time (via `/proc/<pid>/fdinfo`), voluntary and involuntary context switches, executable, working directory and command. A dash means unavailable. **Copy Info** copies a process summary including active Disk I/O, Power and the command line. Check arguments for private information before sharing it.

## Control or quit a process

Prefer the app's own Quit command so it can offer to save changes. **Process → Suspend Process** sends `SIGSTOP` to pause a runaway process without terminating it, and toggles to **Resume Process** (`SIGCONT`) when stopped. What this session runs in, such as the window manager, is never suspended, since nothing would be left to resume it. **Process → Priority** offers **High**, **Normal**, **Low** and **Lowest** (nice −5, 0, 10 and 19) and applies to every thread of the process. Linux lets anyone lower a priority and only an administrator raise it again, so the levels this account can't reach are dimmed. **Quit…** and **Force Quit…** are beside the selected row under the list, in the menu of a row (secondary click or Shift+F10) and in the **Process** menu, and work whenever they can act. For an app of several processes they reach its main process. Programs that only share a name have none, so open the row and choose one. **Quit Process…** (Ctrl+K) asks the selected process to exit with SIGTERM. It can ignore the request. **Force Quit Process…** (Ctrl+Shift+K) sends SIGKILL and may lose unsaved work. Each termination requires a separate review, which keeps the process number, owner, start time and signal behind **Show Details**. Return, Escape and closing the owner cancel the review. To confirm from the keyboard, Tab to the named action and press Space. Live process controls are disabled while inspecting older Flight Recorder snapshots.

Activity Monitor protects PID 1, itself and processes belonging to other users. It opens a Linux pidfd for the reviewed process, checks the name, owner and start time again on confirmation, and sends only the reviewed signal through that handle. A missing handle, changed identity or failed permission check stops the operation. Refresh and select the intended process again. A successful send confirms signal delivery to the kernel. Refresh to check whether the process exited.

## Build and verify

The desktop build compiles the Objective-C app with GNUstep AppKit and the opt-in LumenKit headers. Sampling reads Linux `/proc`, DRM sysfs, `hwmon`, `thermal_zone` and power-supply interfaces directly on a serial worker. What seldom changes about a process (its command line, service and app group) is read when the process first appears or takes another name, then every eighth sample. See [How a reading is taken](#how-a-reading-is-taken). No additional service is required. In the development container run `bash activity/build.sh`. The launcher prefers the installed bundle under `/opt`, with a local build fallback and overrides `LUMEN_ACTIVITY_APP` and `LUMEN_ACTIVITY_THEME`. Launch options include `-View processes`, `-View system`, `-View services`, `-Search <query>`, `-Interval 0.5` (0.25–10 seconds), `-ProcessList apps`, `-ProcessList flat`, `-ProcessList tree`, `-SummaryFolded YES` and `-TemperatureUnit F`. The names from before, `-View overview`, `-View resources` and `-TreeView YES`, still work.

With the desktop development image and theme built, run `bash activity/test.sh` from the checkout. Set `LUMEN_TEST_IMAGE` to use a private desktop image. The test compiles into ignored `build/activity/`, uses simulated DRM cards to exercise suspension, missing counters, device replacement and history rollover, then launches a private headless Wayland session with networking disabled and XWayland masked, where the window reads the made-up computer of `activity/fixtures.sh`. It checks the AT-SPI tree, live model measurements and unavailable readings, paused-sample privacy, keyboard and pointer input, stable focus and viewport, review, stale targets and clean exit. It minimizes and covers the window and counts the files the monitor opens meanwhile, with the bench's [bench-shim.c](bench-shim.c). It counts them for each view too, and checks that another view is read for at once, that a report is full and that a held snapshot says what it lacks. [shell-fixture.py](shell-fixture.py) stands in for the desktop's end of the socket, with a synthetic model worker and the real compositor's windows. Services are read over a private bus from [systemd-stand-in.py](systemd-stand-in.py), in which one unit fails after the list was first read. Only disposable container processes are signaled. Screenshots and logs stay in the build directory.

`bash activity/ux-test` checks [what one action finds](#find-it-with-one-action): for each row of that table it opens the monitor anew, does the one thing by keyboard, then by pointer, and reads the answer. A window really hangs in it and is really marked by the compositor. It also checks that the summary, a folded section and the kind of list are remembered, that what is folded is not read, and that the old names of the views still work. It takes about two minutes. Run it after changing what a view shows first, a shortcut, the order of the list or where the commands are.

### How a reading is taken

[ProcessReader.inc](ProcessReader.inc) reads the processes, [ProcessStore.inc](ProcessStore.inc) keeps what was read, and `figuresOf` in [ProcSampler.m](ProcSampler.m) works out what is shown. [SystemSensors.m](SystemSensors.m) does the same for the sensors, the battery, disks and the network. Both read through [KeptFiles.h](KeptFiles.h).

* **Files stay open.** `stat` of up to 320 processes, up to 100 files of the system and 30 folders stay open and are read again from their start. The kernel keeps about 4.5 KB for each, which no program is charged for, so the limits hold that under 2 MiB however many processes there are. The rest are opened, read and closed. Where a program may open few files fewer stay open, and none when no file is free. `+[LAProcSampler stopReading]` closes them all and gives back the room the readings used. Start again with `initWithPrevious:needs:afterGap:YES`, which leaves a gap in the charts and gives no rate for the time between.
* **What cannot have changed is not read.** The kernel says how long a process has run without opening a file. While that stands still the process did nothing, so its status, reads and writes, open files and command line are what they were. `stat` is read at every reading, and so is what a graphics card did for a process. Others can swap out a sleeping process, so while any swap is used its swap is read every eighth reading. A sensor's name and limits are read every thirtieth.
* **Snapshots share what stayed the same.** A snapshot points at one record for each process, and a new one is written only for a process that changed. A snapshot never changes once it is made, so any thread may read it. The objects a list shows are made when it asks for them.
* **A reading can leave parts out.** `LANeeds` in [SystemSensors.h](SystemSensors.h) names the parts. What was left out reads as unavailable, not as zero, and the rest is what a full reading shows. `listNeeds`, `serviceNeeds` and `sectionNeeds` in [ActivityViews.m](ActivityViews.m) say what each view and section asks for:

  | View | Reads | Leaves out |
  | --- | --- | --- |
  | Processes | processes with owner, Power, Disk I/O and command | every sensor |
  | Processes, with the summary open | the same, temperatures and fans, battery and clocks, disks, network | GPUs, pressure |
  | System | the count and state of processes and pressure (Processor), and the sensors of each open section | owner, Power, Disk I/O, open files and command of a process, and each folded section |
  | Services | processes with command and service | owner, Power, Disk I/O, every sensor |

  CPU, memory and load are always read. In front of a list of processes the monitor also asks the desktop which processes have windows, over the socket the shell gives it: one short question to a reading. A view that shows something new needs its part here, or it says “not read in this snapshot”.
* **A rate needs two readings that have the part.** After one that left it out there is no rate, rather than one over an unknown time. `LANeedsWithRates` names those parts, and the window takes the next reading after half a second instead of a whole interval.

### Measure what it costs

`bash activity/bench` builds the monitor and the [menu bridge](../desktop/LumenMenus.m), and measures them in a disposable container with no network. It gives it 300 and then 3,000 made-up processes ([bench-procs.c](bench-procs.c)) and the made-up computer of [fixtures.sh](fixtures.sh), which the test reads too. It needs the desktop image and the theme, and takes about half an hour. Name parts to run only those.

* **sampler** takes readings with no window ([bench.m](bench.m)). It reports processor time, files opened and memory asked for per reading, what sixty kept snapshots hold, each part of a reading by itself, and what the kernel takes to hand over each file of every process. It also takes readings half a second apart, by when every program that wakes at all has run and the processor has slowed down, counts the files kept open and the memory the kernel holds for them, and checks that a process whose clock stood still has the files it had.
* **app** opens the real window, maximized at 1920×1200 in a headless session, once for each view and for the list with its summary, once minimized (by the compositor and by the app), covered and paused, and twice with the pointer over the list, at rest and moving. It reports processor time per reading for the main thread and for the rest, wakeups and memory.
* **explain** opens each again with [bench-shim.c](bench-shim.c) preloaded, because the image has neither `strace` nor `perf`. It reports the files opened by kind, where the processor time goes by feature, what the window sends the compositor, and the longest stall of the main loop while someone searches, sorts and walks the longer list.
* **floor** measures a window with only the header in it ([bench-floor.m](bench-floor.m)), in front, minimized and covered, and in front with a menu as long as the monitor's. No app that wears the theme costs less, so what the monitor costs above it is its own.
* **soak** runs the window at four readings a second for five minutes while processes come and go, then the sampler for 10,000 readings, and reports growth, open files and how the window closed.
* **sanitize** runs the sampler under the address and undefined-behaviour sanitizers.

`BENCH_SECONDS`, `BENCH_PROCESSES` and `BENCH_SOAK` change how long and how many, and `BENCH_STATES` which states of the window. The result is `build/activity/bench/result.json`, beside the logs and profiles. `bash activity/bench compare` puts the last run next to [bench-baseline.json](bench-baseline.json), which [bench-baseline.md](bench-baseline.md) shows as tables. Run it after changing the sampler, what a view draws or when the monitor reads, and compare only runs from the same computer.

What it cannot tell: a headless session draws in software, so the compositor's figure says nothing about a graphics card or a battery. The made-up sensors answer at once, so `real_sensors` times this computer's own, read-only. The computer that ran the baseline had no swap in use. With swap in use a reading also opens the status of one process in eight. `same-test` below covers a process number used again and a `/proc` that answers with nonsense, but not what they cost.

`bash activity/bench gate N` holds the last result to the limits in [bench-gates.json](bench-gates.json) for stairs 1 to N of the work on what the monitor costs. It prints each figure, its limit and `PASS` or `FAIL`, and fails on any `FAIL` and on a figure the result does not have.

### Drawing

A reading redraws only what it changed on the screen. The lists, the charts and the inspector describe what they show to a LumenKit scene ([LumenScene.h](../kit/LumenScene.h)), which compares the description with the one before and redraws the places that differ. A view that is not showing is left alone and catches up when it is shown. Add a drawn thing through the scene, and put all it depends on into its description. A size, theme or text scale that changes asks for the whole view with `setNeedsDisplay:`.

`bash activity/picture-test` shows that nothing stale is left behind. It plays readings of made-up processes into the real window in a disposable headless session, in Processes with its summary and with that folded, and in System, light, dark and at 200% text, the last two with Reduce Motion. Rows change, trade places, end and appear, while it moves the pointer, scrolls, selects, searches, sorts, opens rows, sections and the details, folds the summary, resizes, changes the appearance and goes to another tab and back. After each step it takes a picture, floods the window with one color, has everything drawn afresh and takes another. Any pixel that differs fails, and both pictures are kept in `build/activity/pictures/`. [picture-shim.m](picture-shim.m), preloaded, takes the readings and forces the drawing, so the program has no switch for it. The shim turns off the timer and the search field's blinking caret. It takes about a quarter of an hour. `bash activity/picture-test system` runs one view and `PICTURE_LOOKS=dark` one look.

It cannot tell a wrong figure from a right one: `same-test` does that.

### Figures that stay the same

`bash activity/same-test` shows that a change to the sampler has not changed a figure anyone sees. It plays recorded and hand-written readings to the live sampler and to the frozen one in [reference](reference), and compares every figure both show. See [same](same/README.md), which also says how to run the monitor on a made-up process tree. Run it after changing `ProcSampler.m`, `SystemSensors.m`, the `.inc` files beside them or `Figures.m`.

### Hard to knock over

`bash activity/sturdy-test` tries to break the sampler, under the address and undefined-behaviour sanitizers and the leak check, each part in a disposable container of its own with no network. It needs the desktop image and takes about a minute. After every reading it checks each number and each line of text a person can see: nothing infinite, negative or above what the computer has, valid JSON, and no file open that the sampler does not count as kept. After trouble a reading must again say what is true.

* **cut**, **numbers**, **words** give it each file cut at every byte, empty, enormous or binary, numbers that are negative or too large, odd names and missing lines.
* **gone**, **during** take files and folders away, forbid them, or put a folder, a link or a pipe in their place, before a reading and at any call in the middle of one.
* **reused**, **clocks** use process numbers again, also with the same start time, and turn clocks and counters back.
* **sizes**, **limits**, **needs** go from no process to 10,000, replace 5,000 at each reading, allow 24 to 1,024 open files, and ask for every combination of parts.
* **threads**, **slow** stop reading and look at snapshots from other threads, and wait for a sensor that does not answer.
* **random** does anything after anything for `STURDY_SECONDS` (30).
* **commands** runs real processes of the test's own. It gives the number of one to another between the list and the command, and turns one into another account's process, and checks that Quit, Force Quit, Suspend, Resume and the priority are refused and the process is untouched. `test.sh` runs it too, without a number used again: that needs a container that lets the test choose one.

It prints its seed. `STURDY_SEED=N` repeats a run, naming parts runs only those, and `STURDY_LONG=1` tries more of each. The logs go to `build/activity/sturdy/`. The computer it makes up is [World.inc](sturdy/World.inc), and what must hold is [Check.inc](sturdy/Check.inc).

`bash activity/sturdy-test soak` opens the real window for ten minutes (`STURDY_SOAK`) beside made-up processes that come and go and files that break, in a headless session. It changes the view as it goes, and reports memory, open files and what the log says. Then a sensor stops answering: the window must still change its view and close. It needs the theme as well.

A sensor, disk or process file that does not answer holds the worker, not the window. The figures stand still until it answers.

### Using the chart in another view

Import [LumenChart.h](../kit/LumenChart.h) in a flipped view. Keep the sample buffer in the model. Pass the same slot count and ceiling to aligned series. For a sparkline with a 60-sample window and a percentage scale, draw with

```objc
LMChartRange range = LMChartMeasure(values, count);
LMChartDraw(plot, values, count, 60, 100, LMColorAccentText(), YES);
```

Use `range.count` to distinguish no measurements from a measured zero. Include the value, unit, interval or sample count, and relevant range in visible text and the accessible summary. Nonfinite readings leave gaps. Drawing takes the newest samples that fit and leaves unused slots on the left. Measure the same slice when passing more than one window of data. Reserve half a marker on all sides of the plot. The chart uses no timers.

The CPU ring draws inspiration from the GNUstep TimeMon dock app. LumenActivity is an independent GPL-2.0-or-later implementation.
