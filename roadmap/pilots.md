# P · Application ports and adoption

[Roadmap](README.md) · Port maintainers own workflow evidence and integration cost. Candidates are evaluation targets. No distribution decision or external maintainer commitment is implied.

## P1 · Establish a representative sample

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| P01 | 0 | todo | - | Pin the ten candidates below. Record source and asset rights, dependency provenance, active upstream revision, user task, optional features and likely blockers. Reject unreviewed redistribution and choose a fallback if necessary. | - |
| P02 | 0 | todo | P01 R04 | Reproduce the existing [PikoPixel control](../README.md#pikopixel-with-lumen) in an isolated runner. Record draw, undo and failure behavior. Label Xvfb separately from native Wayland and exclude this existing port from new-port counts. | - |
| P03 | 1 | todo | P02 C03 | Repeat the control on native Wayland with the private stack. Compare draw and undo, global menus, focus and close against the baseline. Classify regressions by layer before expanding scope. | - |

## P2 · Keep ImageOptim’s original interface and job queue

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| P04 | 1 | todo | D04 C07 C08 | Build the selected ImageOptim target in isolation. Open its original main interface with the original controller. Verify working bindings, resizing and action delivery. List excluded Mac integrations and every source edit. | - |
| P05 | 1 | todo | P04 C04 F02 F03 | Drop PNG copies into the window. Observe real progress and savings, cancel a batch, retry a failure and verify output pixels and untouched originals. Keep Quick Look, self-update and extra encoders outside this trial. | - |
| P06 | 1 | todo | P05 R14 D09 P03 | Reproduce the workflow from clean inputs on both CPUs. Separate reusable changes from per-app edits, record hours and observed gaps, and decide whether to freeze a candidate SDK. If UI or queue replacement was necessary, pause expansion and reprice. | - |

## P3 · Prove another developer can repeat the port

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| P07 | 2 | todo | P06 C11 | Give a second developer the frozen candidate and documentation. Time a read-only Sloth workflow from sample records to expanding, filtering and refreshing an outline. Count all help and missing framework work, including any C09 work needed after the freeze. | - |
| P08 | 2 | todo | P07 C09 F04 | Identify a disposable process holding a fixture file in a guest, reveal it and preserve selection on refresh. No privileged access or host inspection. Replay an upstream revision change on both CPUs and report against a ten-engineering-day initial port budget. | - |
| P09 | 2 | todo | S03 P01 R04 | Isolate CotEditor’s LineEnding target and its dependencies. Run the upstream range and replacement tests on both CPUs, adapt localization explicitly and exercise the result in a native window. Record retained Swift code separately from the UI. | - |
| P10 | 3 | todo | R10 D12 | Have a willing independent developer reproduce a clean port using only published instructions and permitted inputs. Measure time to first useful action, help required and update time. Record consent before sharing results. | - |
| P11 | 4 | parked | P10 | Select the next two apps by user demand and reusable gaps. Set a named port owner, supported workflow and update budget for each before committing to a public catalog. | - |

## Candidate set

- [ImageOptim](https://github.com/ImageOptim/ImageOptim) and [Sloth](https://github.com/sveinbjornt/Sloth) exercise two unrelated Objective-C apps with bindings.
- [PikoPixel](https://twilightedge.com/mac/pikopixel/) is the control. [MathEdit](https://github.com/jeffreybergier/MathEdit) exercises documents and text attachments.
- [CotEditor](https://github.com/coteditor/CotEditor/tree/c37fd7c3b42719fdeec0b3929293e2aa6b7f1457/Packages/EditorCore) and [NetNewsWire](https://github.com/Ranchero-Software/NetNewsWire) probe Swift package reuse.
- [GrandPerspective](https://sourceforge.net/p/grandperspectiv/source/ci/master/tree/) and [Hex Fiend](https://github.com/HexFiend/HexFiend) stress graphics and large files.
- [Vienna](../vienna/README.md) and [Maccy](https://github.com/p0deje/Maccy) expose web, persistence, permission and mixed-framework limits.

Use [the outside-code rules](../AGENTS.md#outside-contributions) for every candidate. Read source first. Never run an imported project, build phase or fixture against the maintainer’s account.
