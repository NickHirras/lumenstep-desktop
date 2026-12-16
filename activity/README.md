# Lumen Activity Monitor (`LumenActivity`)

Modernized GNUstep TimeMon / Activity Monitor for LumenStep Desktop, built in Objective-C with GNUstep AppKit, `LumenKit`, native Wayland (`libgnustep-wayland`), unified header (`LumenHeader`), and global menu export (`LumenMenus`).

## Features

- **Direct `/proc` Live Sampling**: Pure C/Objective-C sampling of `/proc/stat`, `/proc/meminfo`, `/proc/loadavg`, `/proc/uptime`, `/proc/cpuinfo`, and `/proc/[pid]/{stat,status,cmdline,io,fd,exe,cwd}` with zero subprocess spawning per tick.
- **TimeMon-Inspired CPU Ring + Rolling Charts**:
  - Multi-segment CPU donut gauge showing live **User**, **System**, **I/O Wait**, and **Idle** shares.
  - 60-sample rolling area history charts for CPU (stacked User / System / I/O Wait) and Memory / Swap.
  - Per-core logical CPU utilization grid in the **Resources** view.
- **Sortable, Filterable Process Table**:
  - Click any column header (`Process`, `PID`, `User`, `CPU %`, `Memory`, `Thr`, `CPU Time`) to sort ascending/descending.
  - Live search across process name, command line, PID, and user, plus scope pills (`All Processes`, `My Processes`, `Active`).
  - Inline CPU micro-bars and color-coded process state dots (`Running`, `Sleeping`, `Disk Wait`, `Stopped`/`Zombie`).
- **Process Details Inspector & Control**:
  - Live toggleable right-hand inspector showing PID, PPID, User, State, Nice, CPU %, RSS/Virtual/Swap memory, Threads, Open FDs, I/O read/write bytes, context switches, executable path, working directory, full command line, and one-click **Copy Info**.
  - **Quit (`SIGTERM`)** and **Force Quit (`SIGKILL`)** buttons in the inspector and **Process** global menu (`Ctrl+K` / `Ctrl+Shift+K`) with confirmation dialogs, error banners, and guards preventing termination of PID 1, Activity Monitor itself, or processes owned by other users.

## Dependencies

All build and runtime dependencies are already present in `localhost/lumen-desktop`:

- **Build**: `gobjc` (GCC Objective-C), `libgnustep-gui-dev`, `gnustep-config`, `kit/LumenKit.h`
- **Runtime**: `libgnustep-gui`, `libgnustep-base`, `libgnustep-wayland` (native Wayland), Linux `/proc` filesystem, `Lumen.theme`, optional `/opt/LumenHeader.bundle` & `/opt/LumenMenus.bundle` inside LumenStep Desktop.

## Build & Run

```bash
bash activity/build.sh
bash activity/start -GSBackend libgnustep-wayland
```

`activity/start` prefers `/opt/LumenActivity.app/LumenActivity` when installed and falls back to `build/activity/LumenActivity.app/LumenActivity`. Override with `LUMEN_ACTIVITY_APP` or `LUMEN_ACTIVITY_THEME` if needed.

## Verification & Screenshots

```bash
bash activity/test.sh
```

Builds the isolated Podman image `localhost/lumen-activity-test:latest` from `localhost/lumen-desktop:latest` and runs a headless native Wayland test session (`DISPLAY` unset, `Xwayland` masked) outputting logs and screenshots to `build/activity/test-out/`.

## Upstream & Licensing Notes

Upstream Debian `timemon.app` (4.2-3, Scott Hess / GAP, permissive notice) is a 64×64 NeXTSTEP dockapp pie chart with Gorm nibs and no process table, memory charts, sorting, filtering, or unified Wayland window. `LumenActivity` is a clean-room modernized Objective-C implementation under **GPL-2.0-or-later** matching the LumenStep repository license (`LICENSING.md`), paying visual homage to TimeMon via its multi-segment User/System/I/O Wait CPU breakdown ring.

## Desktop Integration Notes (for parent)

- Install bundle: `bash activity/build.sh && cp -r build/activity/LumenActivity.app /opt/`
- Recommended `desktop/config/rc.xml` window rule for unified header:
  ```xml
  <windowRule identifier="LumenActivity" title="Activity Monitor">
    <action name="SetDecorations" decorations="border"/>
  </windowRule>
  ```
- Recommended launcher command: `bash activity/start -GSBackend libgnustep-wayland` (Wayland `app_id`: `LumenActivity`).
- Desktop quick access: **LumenStep → Activity Monitor** or **Ctrl+Shift+Esc** (`/usr/lib/lumenstep/show-activity`, which launches or focuses `LumenActivity` directly via the compositor in installed sessions).
