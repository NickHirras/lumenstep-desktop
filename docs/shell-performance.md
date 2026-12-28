# Shell service performance

Keep the service in Python and the renderer in Objective-C. The service owns the session bus, hardware and app state, private sockets and recovery. Its [AppKit peer](../desktop/LumenShell.m) already owns the high-frequency work of layout, drawing, pointer handling and animation. The two processes exchange state changes and a heartbeat every four seconds. Either language can spawn expensive commands or run unnecessary timers. Measure the remaining work on a physical seat before porting a specific component.

## Reproduce the measurements

Run `bash desktop/profile-shell` from the repository root. It prepares the desktop image and writes JSON, an idle screenshot and session logs to `build/shell-profile/`. Save the JSON before running it again. Set `LUMEN_PROFILE_BYTECODE=0` to measure imports from source. To compare with an older revision, use the same [driver](../desktop/profile-shell) and [workload](../desktop/profile_shell.py) with that revision's desktop sources and theme, and match its package's bytecode policy.

The benchmark starts a fresh Podman container with a private home, runtime directory, D-Bus session, null PulseAudio source and sink, and one headless native Wayland output. It runs the personal service with restart mode suppressing the startup app, fake power data and no network. It lets startup settle for five seconds, samples 30 seconds of idle time, then opens and dismisses All Apps five times to warm caches and 20 more times to check retained memory. Open and closed states each last 300 ms. Both launcher samples follow a one-second settling period.

- CPU is process time across all threads. Python uses the process clock, the renderer uses user and system ticks from procfs and completed child commands use `RUSAGE_CHILDREN`. Total each run before aggregating. This excludes the compositor, audio server, session bus, resident clipboard helper and resident audio subscriber.
- PSS is the proportional share of resident memory. Other processes mapping the same libraries can move this number. The anonymous part of PSS helps isolate changes in retained allocations. The memory fields under each interval in the JSON are changes from its start. The top-level memory values are absolute samples.
- An audit hook counts direct launches of `pactl` during each interval. It runs only in the benchmark. A recording, hotplug or a server reconnect should cause more queries.

## Initial service audit

These measurements predate removal of the GTK fallback. The updated column covers the service improvements in `a39d9b6`.

The figures below are medians of three fresh sessions per build on a Ryzen 9 PRO 6950H laptop in balanced mode, using Debian 13 amd64, Python 3.13.5 and a four-CPU container quota. Both used the same labwc and Pixman image, 23 catalog entries and a 1600 × 1000 virtual output at 1×. The virtual output reported no refresh rate. The baseline was `474d31b` with source imports. The updated build used precompiled modules. The rows have independent medians.

| Workload | Baseline | Updated |
| --- | ---: | ---: |
| Idle CPU, Python service, 30 s | 539 ms | 246 ms |
| Idle CPU, AppKit renderer, 30 s | 580 ms | 210 ms |
| Idle CPU, completed commands, 30 s | 650 ms | 43 ms |
| **Idle CPU, total, 30 s** | **1,739 ms** | **503 ms** |
| Idle `pactl` launches, 30 s | 118 | 8 |
| Python anonymous PSS at idle | 57.9 MiB | 41.1 MiB |
| Combined anonymous PSS at idle | 90.7 MiB | 73.6 MiB |
| Combined PSS at idle | 115.1 MiB | 93.0 MiB |
| Combined PSS after five warm-up cycles | 117.0 MiB | 99.0 MiB |
| CPU for 20 further All Apps cycles, including the final settle | 1,335 ms | 817 ms |

The updated shell used 71% less CPU time at idle, equivalent to a drop from 5.8% to 1.7% of one CPU. All three updated runs used less CPU than any baseline run, at idle and during the launcher test. After warm-up, combined PSS stayed within 2.5 MiB of its starting value across all three updated runs. The anonymous portion grew by less than 0.2 MiB each time.

In a separate control run of the baseline with only bytecode compilation enabled, Python used 43.2 MiB of anonymous PSS, down 14.7 MiB from the baseline median. The 118 audio commands and 1,756 ms of total idle CPU time were in line with the original workload. That makes compilation the largest measured source of memory savings. The comparison does not isolate the cost of every remaining GTK dependency.

These are workload measurements. No input latency, electrical power, package sleep states or hours of battery life were measured. Physical cameras, a busy process table, PipeWire, NetworkManager, online accounts and multi-display rendering can change the balance of costs.

## What changed

- Debian compiles the shell modules once during package configuration and cleans them before upgrade or removal. The login still uses `-B -E -s` and reads the system cache. Preview also sees the read-only cache.
- Settings and the privacy monitor share five read-only PulseAudio queries after the subscriber receives its first event. Device changes and explicit actions invalidate replies. They expire after 15 seconds even without an event. Live recording lists and failures are never cached. Losing the subscriber restores direct queries. Camera and screen checks followed later, see [Waiting for events](#waiting-for-events).
- Shortcut files use their existing file monitors. The short polling timers remain available if watch setup fails. Notification visibility checks run at their fast cadence while history or a cue is open. An idle player list waits for D-Bus name changes. The shell itself skips the application menu exporter. The accessibility bridge remains active.
- At the time of the benchmark, AppKit sessions shared one set of indicators and stopped constructing an unused GTK desktop on each output. Scrolling the sound indicator uses the selected device directly.

## Removing the GTK fallback

Three alternating pairs compared the Python sources at `d4be36a` with the service after removing the fallback. Both used the same LumenShell binary, theme, container image and compiled bytecode policy. The earlier service ran in AppKit mode with its required DBusMenu GTK bindings mounted. Values below are medians.

| Workload | Before removal | After removal |
| --- | ---: | ---: |
| Python anonymous PSS at idle | 41.36 MiB | 39.83 MiB |
| Combined anonymous PSS at idle | 73.98 MiB | 72.45 MiB |
| Idle CPU, total, 30 s | 495 ms | 520 ms |
| Idle `pactl` launches, 30 s | 8 | 8 |
| CPU for 20 All Apps cycles | 876 ms | 830 ms |

Python used about 1.5 MiB less anonymous memory in every pair. Total PSS varied from 101 to 127 MiB across these six runs as other processes shared libraries. The CPU ranges overlapped for both workloads. The measurements show a small memory saving and do not establish a battery-life improvement.

## Waiting for events

A second pass counted how often an idle session wakes up, from the voluntary context switches of every thread, in a headless container with PipeWire and WirePlumber. These are single runs of 10 to 30 seconds, so read them as orders of magnitude.

| Idle | Before | After |
| --- | ---: | ---: |
| Python service, wakeups per second | 63–88 | 9 |
| Commands started in 20 s | 23 | 0 |
| Editor in front, wakeups per second | 33.5 | 8.7 |
| Editor in front, share of one CPU | 2.1% | 0.4% |

- The privacy indicators keep one `pw-dump --monitor` open and watch the camera devices with inotify. They look again when either says something, when a new process has appeared, and each second only while something is in use or a watch could not be set up.
- Each app used to turn GLib's loop 25 times a second for its global menu and to read the whole menu five times a second. It now waits for GLib's own file descriptors, and reads the menu after an event, after a menu item changes, before a menu opens and once a second while it has the keyboard.
- The widget service, Now Playing and the menus of X11 programs wait for their sockets and signals. Pinned folders and the Trash are read on a thread when they change.

To measure again, start a session as above, wait 20 seconds, then compare the `voluntary_ctxt_switches` of `/proc/PID/task/*/status` over 20 seconds.

## Drawing

A third pass looked at what a native app sends the compositor for a frame, after the backend learned to send only what changed, once for each frame shown, at the display's scale, and to hand a film's pictures over as they are. [Drawing](../wayland/README.md#drawing) describes the mechanisms. The numbers come from `WAYLAND_DEBUG=client` traces of single runs in a headless container, where the compositor renders in software and the host was busy with other builds. Read them as orders of magnitude, and the frame rates as what that machine managed.

| Editor, one pixel to a unit | Before | After |
| --- | ---: | ---: |
| Typing a sentence, pixels reported for a commit | 643,200 | 5,800 |
| Idle with a blinking caret, pixels for a commit | 643,200 | 20 |

Before, every commit reported the whole 960 × 670 window. A redraw that changes nothing now sends no commit. At two pixels to a unit the window's buffer is 1920 × 1340 for the same 960 × 670 units, where the compositor used to enlarge a 960 × 670 one. The same typing and the same caret then report four times the pixels, 80 for the caret.

| Watch, 8 s of a 1280 × 720 film at 30 pictures a second | Before | Drawn by Watch | Shown by the compositor |
| --- | ---: | ---: | ---: |
| Full screen: Watch's main thread for a picture | 28 ms | 32 ms | 2 ms |
| Full screen: Watch, all threads | 6.3 s | 7.2 s | 2.9 s |
| Full screen: compositor | 0.6 s | 0.2 s | 1.1 s |
| Full screen: pictures a second | 16 | 18 | 30 |
| Main window: Watch, all threads | 6.7 s | 7.3 s | 2.6 s |
| Main window: compositor | 0.7 s | 0.1 s | 0.2 s |
| Main window: commits of the window a second | 20 | 27 | 1 |
| Main window: pixels of the window reported for a commit | 873,200 | 166,000 | 240 |
| Minimized: Watch, all threads | 7.0 s | 3.0 s | 2.6 s |
| Minimized: buffers a second | 21 | 2 | 4 |

- The times are processor time in the 8 seconds. Watch's includes decoding, which is the same in every column. The three runs were minutes apart on a machine whose other work came and went, which shows in the pictures a second of the first two columns: drawing a picture cost the main thread the same before and after, and the machine had less to give those runs.
- Comparing what the compositor has with what was drawn, copying it and reading it for holes takes under 1 ms for a 1440 × 900 window.
- Before, a minimized Watch drew and sent every picture it could.
- A film in a window, where the picture reaches the rounded corners, and Picture in Picture are still drawn by Watch, once for each frame shown. Full screen, maximized and the main window's stage are shown by the compositor.
- The compositor's 1.1 s is the software renderer scaling each picture to the screen. With a graphics card it uploads the picture and scales it there.

To measure again, run an app with `WAYLAND_DEBUG=client` in a headless session, and count the `attach` requests and add up the `damage_buffer` rectangles of each surface between two moments. Processor time for a thread is in `/proc/PID/task/TID/schedstat`, with the time it waited for a processor beside it: on a busy machine a frame rate says more about the machine than the app.

None of this was measured on a graphics card, on a display that refreshes faster than 60 times a second or on battery. The film's pictures still cross to the compositor as shared memory, so a decoder that works on the graphics card copies each one back first.

## Renderer recovery and next measurements

The service now [restarts LumenShell](../DESKTOP.md#appkit-shell-migration) with rate limiting. It no longer constructs a second set of shell surfaces or hidden indicator widgets. Tray menus use DBusMenu GLib. GTK remains in the process for notification history, activity cards and other shared integrations. Moving history to AppKit would require separate checks for accessibility, input, lock redaction and mixed scales.

On an isolated physical seat, measure `pw-dump --monitor` with a real graph, and NetworkManager status commands. Compare wall power or battery discharge at fixed brightness, refresh rate and power mode. Prioritize event-driven device updates if these probes dominate. Revisit a native worker only for a measured CPU or memory cost that persists after removing unnecessary work.
