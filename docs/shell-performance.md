# Shell service performance

Keep the service in Python and the renderer in Objective-C. The service owns the session bus, hardware and app state, private sockets and recovery. Its [AppKit peer](../desktop/LumenShell.m) already owns the high-frequency work of layout, drawing, pointer handling and animation. The two processes exchange state changes and a one-second heartbeat. Either language can spawn expensive commands or run unnecessary timers. Measure the remaining work on a physical seat before porting a specific component.

## Reproduce the measurements

Run `bash desktop/profile-shell` from the repository root. It prepares the desktop image and writes JSON, an idle screenshot and session logs to `build/shell-profile/`. Save the JSON before running it again. Set `LUMEN_PROFILE_BYTECODE=0` to measure imports from source. To compare with an older revision, use the same [driver](../desktop/profile-shell) and [workload](../desktop/profile_shell.py) with that revision's desktop sources and theme, and match its package's bytecode policy.

The benchmark starts a fresh Podman container with a private home, runtime directory, D-Bus session, null PulseAudio source and sink, and one headless native Wayland output. It runs the personal service with restart mode suppressing the startup app, fake power data and no network. It lets startup settle for five seconds, samples 30 seconds of idle time, then opens and dismisses All Apps five times to warm caches and 20 more times to check retained memory. Open and closed states each last 300 ms. Both launcher samples follow a one-second settling period.

- CPU is process time across all threads. Python uses the process clock, the renderer uses user and system ticks from procfs and completed child commands use `RUSAGE_CHILDREN`. Total each run before aggregating. This excludes the compositor, audio server, session bus, resident clipboard helper and resident audio subscriber.
- PSS is the proportional share of resident memory. Other processes mapping the same libraries can move this number. The anonymous part of PSS helps isolate changes in retained allocations. The memory fields under each interval in the JSON are changes from its start. The top-level memory values are absolute samples.
- An audit hook counts direct launches of `pactl` during each interval. It runs only in the benchmark. A recording, hotplug or a server reconnect should cause more queries.

## Results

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
- Settings and the privacy monitor share five read-only PulseAudio queries after the subscriber receives its first event. Device changes and explicit actions invalidate replies. They expire after 15 seconds even without an event. Live recording lists and failures are never cached. Losing the subscriber restores direct queries. Camera and screen checks still run every second, with less allocation per descriptor and fewer reads of unrelated processes' arguments.
- Shortcut files use their existing file monitors. The short polling timers remain available if watch setup fails. Notification visibility checks run at their fast cadence while history or a cue is open. An idle player list waits for D-Bus name changes. The shell itself skips the application menu exporter and its 25 Hz timer. The accessibility bridge remains active.
- AppKit sessions keep one shared set of indicators. They no longer build a GTK wallpaper, panel and dock per display. GTK All Apps and Media Controls are built only when opened. Scrolling the sound indicator uses the selected device directly.

## GTK retirement and next measurements

The [recovery renderer](../DESKTOP.md#appkit-shell-migration) is part of this service. Removing it outright would also remove the in-place desktop after an unrecoverable renderer crash. First move notification history and its activity cards to AppKit and replace the remaining tray, Settings and icon adapters with service data. Exercise accessibility, input, lock redaction and mixed-scale displays. Provide bounded native recovery that keeps applications and session state alive even after a failed restart. Then retire the renderer switch, associated tests and dependencies together. Keep application GTK menu interoperability and portal integration independent.

On an isolated physical seat, measure camera descriptor scans with many open files, `pw-dump` with a real graph and NetworkManager status commands. Compare wall power or battery discharge at fixed brightness, refresh rate and power mode. Prioritize event-driven device updates if these probes dominate. Revisit a native worker only for a measured CPU or memory cost that persists after removing unnecessary work.
