# Audit board

The hardening and polish sprint that began on 27 December 2026. LumenStep is for everyday people, so each screen has to be friendly, calm, fast and dependable. This board says what is being looked at, what was fixed and what was redesigned.

A lead from a scan becomes a finding only when it is confirmed in the code. A fix counts when it compiles, passes the tests for its area and, where one is feasible, has a test that fails without it. Security problems appear here once they are fixed.

## Slices

| Wave | Slice | Covers | Status |
| --- | --- | --- | --- |
| 1A | Foundation | `kit`, `theme`, `wayland`, `gallery` | Merged |
| 1B | Settings and hardware state | System Settings, Quick Settings, power, sound, network, displays, media keys | In progress |
| 2A | Shell | Dock, launcher, panel, notifications, switcher, widgets, capture, clipboard, session, greeter | Waiting for 1B |
| 2B | Assistant and automation | Assistant, actions, MCP, console, dictation, captions | In progress |
| 2C | Files and Preview | `files`, `open`, `preview`, `restore` | In progress |
| 2D | People and accounts | `mail`, `contacts`, `calendar`, `google` | In progress |
| 2E | Media | `music`, `tv`, `camera`, `recorder`, casting | In progress |
| 2F | Store and system | `store`, `virtual-machines`, `activity`, `installer`, `first-start`, `welcome`, `protection` | In progress |
| 2G | Editor, Terminal, Reader and small apps | `editor`, `terminal`, `reader`, `dictionary`, `calculator`, `chess`, `fonts`, `projectcenter`, `gorm` | In progress |

## First scan

- No application code runs a command through a shell string.
- Worker threads that were opened have an autorelease pool. No leak was confirmed in the C allocations that were sampled.
- Most of the weight is in words: raw system errors, package names and protocol names reach people in Watch, Store, Virtual Machines, Camera, Reader and Terminal, often with no next step.
- State that jumps: the display brightness slider goes to the new value, back to the old one, then forward again.

## Fixed

### Foundation (1A)

- **Sliders that jump back.** A late reading replaced the value a person had just set. Kit sliders now hold the new value until the computer agrees, or for a second, and then make one move to the true value. `LMChosenValue` offers the same rule to switches and other controls. Covered by `kit/transport-test.m`.
- **Big and damaged archives.** A zip with a hundred thousand files took minutes to open, and two links that named each other crashed the app. Covered by `kit/archive-test.m`.
- **Canceling Print while it looks for printers** could crash the app. Covered by `kit/print-test.m`.
- **Dragging, copying or dropping more than 1,024 files** did nothing, without a word. Covered by `wayland/test-pasteboard.m`.
- **Menus** left a surface behind each time they opened, and one that the desktop dismissed could take the app down. Covered by `wayland/popup-test.m`.
- **Choosing a large photo in an Open panel** stopped the app for a third of a second, and the panel kept every photo it had shown in memory. Covered by `theme/tests/panel.sh` and `kit/disk-test.m`.

## Redesigned

Nothing merged yet.

## Open

- Files keeps the contents and full-size pictures of what it has shown in memory (2C has it).
- The theme checks a few files four times a second in every app. It is cheap, but could wait for a change instead.
- The print notice redraws ten times a second even when its window is behind others.
