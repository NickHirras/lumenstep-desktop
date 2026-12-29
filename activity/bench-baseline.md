# What Activity Monitor cost on 29 December 2026

The first run of `bash activity/bench`, before any of the work it was written for, at commit `b0fd4867`. [bench-baseline.json](bench-baseline.json) holds the same figures and the profiles behind them, and `bash activity/bench compare` puts a later run beside it. Between two whole runs on this computer the sampler’s counts did not move, its processor time and the worker’s moved by a twentieth, files opened by a hundredth, allocations in the window by a twelfth, the pixels redrawn by up to a sixth and the main thread’s processor time by up to 45%. Hold a change to the counts first, and to the main thread’s time only over several runs. See [Measure what it costs](README.md#measure-what-it-costs).

Activity Monitor on AMD Ryzen 9 PRO 6950H with Radeon Graphics, 16 processors, Linux 7.0.0-56-generic. One reading every 2 s, 1920x1200 maximized, each state for 30 s.

**The window, 300 made-up processes**

| State              | CPU a reading |  main | worker | compositor | % of a core | wakeups/s |      PSS |   RSS | private |
| ------------------ | ------------: | ----: | -----: | ---------: | ----------: | --------: | -------: | ----: | ------: |
| overview           |      45.97 ms | 26.08 |  19.88 |       2.66 |       2.298 |      11.1 | 83.5 MiB | 110.8 |    64.7 |
| processes          |      43.97 ms | 23.72 |  20.24 |        2.0 |       2.198 |      11.0 | 90.6 MiB | 118.1 |    71.8 |
| resources          |      38.64 ms |  17.5 |  21.14 |       0.67 |       1.932 |       7.6 | 82.9 MiB | 110.3 |    64.2 |
| services           |      33.97 ms | 13.33 |  20.64 |        2.0 |       1.699 |      10.5 | 82.7 MiB | 109.2 |    64.7 |
| overview minimized |      48.64 ms | 28.15 |  20.49 |       0.67 |       2.432 |      13.3 | 83.7 MiB | 110.9 |    64.9 |
| overview covered   |      49.96 ms | 28.46 |   21.5 |       1.33 |       2.498 |      12.5 | 80.2 MiB | 116.4 |    58.0 |
| overview paused    |      14.66 ms | 14.54 |   0.11 |       2.66 |       0.733 |      10.2 | 80.9 MiB | 108.4 |    61.9 |

Once the Flight Recorder is full: PSS 91.8 MiB, RSS 119.2, private 72.9. By what holds it, MiB of PSS: heap 52.7, buffers 9.0, libraries 28.0, fonts 0.7, files 1.1, stack 0.2. Empty window: heap 16.7, buffers 8.7, libraries 26.0, fonts 0.5, files 1.1, stack 0.2

**The window, 3000 made-up processes**

| State     | CPU a reading |  main | worker | compositor | % of a core | wakeups/s |       PSS |   RSS | private |
| --------- | ------------: | ----: | -----: | ---------: | ----------: | --------: | --------: | ----: | ------: |
| overview  |     169.01 ms | 32.77 | 136.24 |       2.65 |        8.45 |      12.6 | 113.8 MiB | 141.3 |    94.8 |
| processes |     189.55 ms | 51.61 | 137.94 |       3.31 |       9.477 |      12.9 | 120.9 MiB | 148.2 |   101.9 |

Once the Flight Recorder is full: PSS 175.1 MiB, RSS 202.6, private 156.0. By what holds it, MiB of PSS: heap 136.1, buffers 9.0, libraries 28.0, fonts 0.7, files 1.1, stack 0.2. Empty window: heap 16.7, buffers 8.7, libraries 26.0, fonts 0.5, files 1.1, stack 0.2

| Empty window | CPU a reading | compositor | % of a core | wakeups/s |      PSS |  RSS | private |
| ------------ | ------------: | ---------: | ----------: | --------: | -------: | ---: | ------: |
| front        |        8.0 ms |        0.0 |         0.4 |       6.9 | 53.2 MiB | 79.4 |    35.1 |
| minimized    |        4.0 ms |        0.0 |         0.2 |       4.2 | 53.2 MiB | 79.4 |    35.1 |

**Why, 300 processes** (a reading)

| State              | files opened | allocations | MiB asked for | polls/s | pictures sent | megapixels redrawn | longest stall |
| ------------------ | -----------: | ----------: | ------------: | ------: | ------------: | -----------------: | ------------: |
| overview           |       1663.9 |     30538.8 |           5.6 |   462.2 |           5.0 |              1.992 |          0 ms |
| processes          |       1666.1 |     27975.5 |           5.2 |   253.9 |           5.0 |              1.549 |          0 ms |
| resources          |       1665.8 |     21794.0 |           4.7 |   151.1 |           1.0 |              0.148 |          0 ms |
| services           |       1666.4 |      9712.9 |           3.1 |   164.7 |           4.0 |                0.0 |          0 ms |
| overview minimized |       1665.3 |     29060.1 |           5.6 |   265.4 |           4.0 |              1.944 |          0 ms |
| overview covered   |       1673.0 |     29322.9 |           5.6 |   309.2 |           4.0 |              1.974 |          0 ms |
| empty window       |         34.1 |      1194.3 |           0.0 |   177.6 |               |                    |               |

overview: main thread 55% of 611 moments. Run loop: its own turns 31%, Wayland: send the picture 26%, Process list: draw rows 25%, Overview and Resources: draw charts 5%, Header and bar buttons 4%, Theme: other drawing 2%, Menu bar 2%

processes: main thread 49% of 632 moments. Process list: draw rows 34%, Run loop: its own turns 33%, Wayland: send the picture 24%, Menu bar 4%, Process list: selection and accessibility 2%, Theme: other drawing 2%, Process list: sort and filter 1%

resources: main thread 47% of 597 moments. Run loop: its own turns 44%, Theme: other drawing 22%, Wayland: send the picture 20%, Overview and Resources: draw charts 6%, Process list: selection and accessibility 4%, Window layout and status line 2%, Menu bar 1%

services: main thread 30% of 455 moments. Run loop: its own turns 55%, Theme: other drawing 13%, Wayland: send the picture 13%, Process list: selection and accessibility 7%, Menu bar 7%, Services list 4%, Window layout and status line 2%

overview minimized: main thread 54% of 688 moments. Wayland: send the picture 30%, Run loop: its own turns 30%, Process list: draw rows 20%, Theme: other drawing 6%, Overview and Resources: draw charts 4%, Menu bar 3%, Header and bar buttons 3%

overview covered: main thread 58% of 781 moments. Run loop: its own turns 44%, Wayland: send the picture 25%, Process list: draw rows 18%, Overview and Resources: draw charts 3%, Menu bar 3%, Header and bar buttons 2%, Theme: other drawing 2%

empty window: main thread 100% of 130 moments. Run loop: its own turns 99%, Theme: other drawing 1%

**Why, 3000 processes** (a reading)

| State     | files opened | allocations | MiB asked for | polls/s | pictures sent | megapixels redrawn | longest stall |
| --------- | -----------: | ----------: | ------------: | ------: | ------------: | -----------------: | ------------: |
| overview  |      14004.0 |     67251.9 |          18.8 |   403.6 |           5.0 |              1.983 |          0 ms |
| processes |      14004.0 |     66568.4 |          18.5 |   435.9 |           5.0 |              1.807 |          0 ms |

overview: main thread 20% of 2621 moments. Run loop: its own turns 39%, Wayland: send the picture 18%, Process list: draw rows 16%, Menu bar 8%, Process list: selection and accessibility 6%, Process list: sort and filter 4%, Theme: other drawing 3%

processes: main thread 18% of 2559 moments. Run loop: its own turns 27%, Process list: draw rows 24%, Wayland: send the picture 16%, Menu bar 12%, Theme: other drawing 8%, Process list: selection and accessibility 8%, Process list: sort and filter 5%

**The sampler alone, 313 processes**

| A reading            |    value |
| -------------------- | -------: |
| CPU, mean            | 14.39 ms |
| CPU, 95th percentile | 16.34 ms |
| in the kernel        |      74% |
| files opened         |     1621 |
| read calls           |   1109.5 |
| allocations          |     6094 |
| bytes asked for      |  2946538 |
| kept per snapshot    |  198 KiB |
| kept by 60 snapshots | 11.6 MiB |

Kernel floor, microseconds to read one file of every process: list 104, owner 592, stat 2344, status 3567, statm 1696, schedstat 1579, io 1707, cmdline 1587, cgroup 1603, fd 11665, smaps_rollup 14380, stat_kept_open 877

Each part by itself, microseconds: whole_sample 12679, processes_first_sight 26445, cpu 48, memory 24, load 18, gpus 301, telemetry 952, services 31, detail_of_one 1170, list_flat 65, list_power 37, list_tree 233, list_grouped 181, list_search 407, row_identities 140, report_text 129, report_json 804

On this computer's own sensors, microseconds: sensors 3071, graphics cards 250

Where a reading goes: Process list: read every process 84%, Sensors: temperatures, fans, power, disk, network, pressure 10%, Threads of the toolkit 3%, Snapshot: copy and free 1%, CPU, memory and load 1%, GPU cards 1%, Power: battery share 0%

**The sampler alone, 3013 processes**

| A reading            |     value |
| -------------------- | --------: |
| CPU, mean            | 129.58 ms |
| CPU, 95th percentile | 131.61 ms |
| in the kernel        |       75% |
| files opened         |     13956 |
| read calls           |    9882.5 |
| allocations          |     39175 |
| bytes asked for      |  16260068 |
| kept per snapshot    |  1580 KiB |
| kept by 60 snapshots |  92.6 MiB |

Kernel floor, microseconds to read one file of every process: list 1375, owner 6523, stat 28100, status 43161, statm 19909, schedstat 17252, io 20106, cmdline 21979, cgroup 18712, fd 117993, smaps_rollup 123443, stat_kept_open 12388

Each part by itself, microseconds: whole_sample 126236, processes_first_sight 271003, cpu 48, memory 24, load 19, gpus 300, telemetry 951, services 80, detail_of_one 1167, list_flat 787, list_power 440, list_tree 2517, list_grouped 1951, list_search 4113, row_identities 1371, report_text 947, report_json 1692

On this computer's own sensors, microseconds: sensors 2695, graphics cards 253

Where a reading goes: Process list: read every process 94%, Threads of the toolkit 4%, Snapshot: copy and free 2%, Sensors: temperatures, fans, power, disk, network, pressure 1%, CPU, memory and load 0%, GPU cards 0%, Power: battery share 0%

Searching, sorting and walking a list of 3000: longest stall 0 ms, 0 over 100 ms.

**1200 readings in 300 s while processes come and go**: survived, exit 0, 0 complaints in its log, PSS 96.3 → 97.4 MiB, private memory +0.0 MiB over the second half, open files 27 → 27. Sampler alone over 10000 readings: -64176 bytes more kept, 0 files left open.

**Sanitizers, 400 readings**: 0 address errors, 0 undefined behaviours.
