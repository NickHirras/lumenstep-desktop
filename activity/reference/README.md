# The sampler as it was

A frozen copy of Activity Monitor's sampler and of the words it shows, which `bash activity/same-test` compares the live ones with. **Never edit a file here.** A change to the sampler, the sensors or `Figures.m` goes into `activity/`. If it is meant to change a figure, that needs the owner's approval, and the test says so where it differs.

| Files | Frozen at |
| --- | --- |
| `ProcSampler.{h,m}`, `SystemSensors.{h,m}`, `ProcessSource.h` | commit `c9154888` |
| `Figures.{h,m}` | commit `cde7548c` |
| `SameFigures.m`, `LumenChart.h` (the one part of `kit/LumenChart.h` the figures need) | the commit that added this folder |

The sampler is the one that shipped in commit `c9f2a71b`, plus the switch that lets it read a made-up process tree and the refusal to signal or change a process while it does.
