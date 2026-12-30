# The same figures

```bash
bash activity/same-test
```

Every figure a person can see in Activity Monitor must stay what it was when the sampler or the drawing changes underneath. This test takes the readings with the live sampler and with the frozen one in [../reference](../reference), and fails with the first lines that differ. It needs the desktop image and takes about a minute.

Two figures may be older than the reading, and nothing else: a process's swap may be the reference's for that process from any of the previous 8 readings, and a sensor's name or limits the reference's for that sensor from any of the previous 30. The test says how often that was so. An app group's swap must be the sum of its processes'.

In a disposable container with no network it:

1. starts 300 made-up processes ([bench-procs.c](../bench-procs.c)), of which five a second end and start,
2. records 60 readings of them, a quarter of a second apart ([record.py](record.py)), to `build/activity/same/churn.jsonl`,
3. plays that and the hand-written hard cases ([corners.py](corners.py)) back as a tree in place of `/proc` ([player.py](player.py)), with the made-up computer of [fixtures.sh](../fixtures.sh), whose sensors change at each reading,
4. has [SameFigures.m](SameFigures.m), built against each sampler, print every figure, and compares them ([drive.py](drive.py)).

Each recording is also played, for 16 readings, to a live program that may open 256 files, that finds nearly all of them taken at the fifth reading, and that closes all it kept open before the seventh. Then programs that ask for some parts of a reading (`LANeeds`) run beside one that takes everything. What they ask for must be the same to the last digit, and what they leave out must read as unavailable.

The live program runs with [bench-shim.c](../bench-shim.c) preloaded, and the test fails if it reads anything of the real `/proc` that the tree stands in for. A difference leaves both readings in `build/activity/same/`. `SAME_READINGS`, `SAME_PROCESSES` and `SAME_CHURN` change the recording.

The figures are those of every process (each column, the details pane, the spoken name, Copy Info), of the list flat, as a tree and grouped, sorted nine ways in both directions, filtered and searched, of the services, the system and its histories, and the text and JSON reports. They go through [Figures.m](../Figures.m), as the views do. `SameFigures.m` may change when the sampler's API does. The words it prints must not.

## Approved changes of wording

Where the live program is meant to say something else than the reference, [wording.py](wording.py) turns the reference's line into exactly the line the live program has to print. Nothing is skipped and nothing is matched within a tolerance. [Exact.m](Exact.m), linked into the reference program only, hands over the reference's own unrounded values, and a rule first checks that the reference's text is that value written the old way. The test counts what each rule changed and fails when a rule never applied.

| Rule | The reference | The live program |
| --- | --- | --- |
| cpu of one core | a process's or group's `6.2%` (column, details, spoken name, Copy Info) | the unrounded share × the number of cores, `25.0%`. The details say **CPU of one core** and keep the old figure as **CPU of all cores**; names and copies say “of one core” |
| cpu of one core, services | the same in Services | × the number of cores |
| estimated power | `Power` | **Estimated power** in the details, names and copies |
| watts below noise | `~0.0 W` where the value is under 0.1 W | `<0.1 W`; in JSON `powerWatts: null` and `powerWattsBelow: 0.10` |
| uptime | a bare duration in the footer | `Uptime 3d 4h` |
| battery on the strip | `74% · 8.1 W` | `Battery 74% · 8.1 W` |
| charging on the strip | `Power 8.1 W` | `Charging at 8.1 W` when the battery says it is charging, `Battery power 8.1 W` when it gives no status |
| battery row | `74% · Discharging · 2h 05m`, and `Charging at` without a status | `74% charged · Discharging · 2h 05m left`, `to full` while charging, and `Battery power` without a status |
| report processes | the text report's heading and CPU column | the scale in the heading, × cores, `<0.1 W` |
| report battery | `Battery: … 74% \| … \| Remaining …` | `74% charged`, then `Time left` or `Time to full`; `status unknown` and `charge unknown` when not given |
| fan setting | `3,320 RPM · 66%`, and `3320 RPM (66%)` in the spoken summary and the text report | `3,320 RPM · Set to 66%` and `3320 RPM (set to 66%)` |
| graphics time | `amdgpu · 1.2s` in the details | `amdgpu · GPU time 1.2s` |
| json | the report's JSON | the added keys `processUnits`, `cpuCorePercent`, `powerWattsBelow` and `timeRemainingUntil`. The old keys keep their values |

The window's list of apps is newer than the reference. The live program holds each of its groups to the grouped row of the same processes, in every column but the owner and in the spoken name, and prints a line only where they differ.

The threshold and the text of the new keys are written out in `wording.py` and not read from the program, so a change to either fails. When the rules were written, each of these was planted in the program and the test failed: a process's share times one core too many, a threshold of 0.11 W and of 0.09 W, and a service left on the old scale.

The live program asks systemd for its units over D-Bus, so it is built with GIO. Here both programs read the made-up units from `LUMEN_ACTIVITY_SERVICES_FILE`.

## The tree that stands for /proc

`LUMEN_ACTIVITY_PROCESS_ROOT` names a folder that holds what `/proc` would: `stat`, `meminfo`, `loadavg`, `uptime`, `cpuinfo`, a folder for each process, and a file `reading` ([ProcessSource.h](../ProcessSource.h)) with the clock that rates are counted by, the time of day, the clock tick, the page size and the users' names. While it is set, nothing is signaled or changed.

A process's folder may also hold a file `clock`: how long all its threads have run, in nanoseconds. The sampler asks the kernel for that by process number, and in a recording reads it here. Without the file it reads everything of that process every time.

The sensors keep their own switches, `LUMEN_ACTIVITY_SYS_ROOT` and `LUMEN_ACTIVITY_PROC_ROOT`.

## What the player promises

A sampler that keeps files open depends on this.

- A file of a process that still exists is rewritten in place: the same inode, new bytes from offset 0, then cut to their length. A file that did not change is not touched. The system's files are rewritten the same way.
- A process that ended has every file of it emptied first, then removed. An open file of it reads as nothing (0 bytes), which stands for the kernel's `ESRCH`.
- A number used again by another process (another start time) is that: the old one ends as above and the new one gets new files and a new folder.
- A link that points elsewhere is replaced. A file or folder that the account may not read has mode 000.
- Nothing changes while a reading is taken.

It cannot stand for one thing the kernel does: a folder opened before a process ended stays a folder, only empty.

## A recording

One line of JSON to a reading: `facts` is the text of `reading`, `system` the system's files by name, and `processes` maps a number to `start` (field 22 of `stat`), `files` and `links` by path under its folder. Bytes are kept as Latin-1. A file that is `null` cannot be read.

The recorder reads the clock before a process's other files, as the sampler does. In the hand-written cases [corners.py](corners.py) moves it on exactly when the process did something itself.

The recorder keeps only bench-procs and its children. A container's processes have no units, graphics card or swap, so it adds them: apps get a scope and, two in three, an open graphics card with engine time that grows; writers and wakers are filed under services and writers' bytes written grow; a few have memory swapped out.
