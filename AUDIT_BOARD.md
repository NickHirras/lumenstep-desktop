# Audit board

The hardening and polish sprint that began on 27 December 2026. LumenStep is for everyday people, so each screen has to be friendly, calm, fast and dependable. This board says what is being looked at, what was fixed and what was redesigned.

A lead from a scan becomes a finding only when it is confirmed in the code. A fix counts when it compiles, passes the tests for its area and, where one is feasible, has a test that fails without it. Security problems appear here once they are fixed.

## Slices

| Wave | Slice | Covers | Status |
| --- | --- | --- | --- |
| 1A | Foundation | `kit`, `theme`, `wayland`, `gallery` | In progress |
| 1B | Settings and hardware state | System Settings, Quick Settings, power, sound, network, displays, media keys | In progress |
| 2A | Shell | Dock, launcher, panel, notifications, switcher, widgets, capture, clipboard, session, greeter | Waiting for wave 1 |
| 2B | Assistant and automation | Assistant, actions, MCP, console, dictation, captions | Waiting for wave 1 |
| 2C | Files and Preview | `files`, `open`, `preview`, `restore` | Waiting for wave 1 |
| 2D | People and accounts | `mail`, `contacts`, `calendar`, `google` | Waiting for wave 1 |
| 2E | Media | `music`, `tv`, `camera`, `recorder`, casting | Waiting for wave 1 |
| 2F | Store and system | `store`, `virtual-machines`, `activity`, `installer`, `first-start`, `welcome`, `protection` | Waiting for wave 1 |
| 2G | Editor, Terminal, Reader and small apps | `editor`, `terminal`, `reader`, `dictionary`, `calculator`, `chess`, `fonts`, `projectcenter`, `gorm` | Waiting for wave 1 |

## First scan

- No application code runs a command through a shell string.
- Worker threads that were opened have an autorelease pool. No leak was confirmed in the C allocations that were sampled.
- Most of the weight is in words: raw system errors, package names and protocol names reach people in Watch, Store, Virtual Machines, Camera, Reader and Terminal, often with no next step.
- State that jumps: the display brightness slider goes to the new value, back to the old one, then forward again.

## Fixed

Nothing merged yet.

## Redesigned

Nothing merged yet.

## Open

Nothing recorded yet.
