# C · Modern Cocoa

[Roadmap](README.md) · Runtime and AppKit engineering owns the private build and portable behavior. Keep generic fixes suitable for GNUstep. Track local patches, upstream revisions and removal tests.

## C1 · Run modern Objective-C beside the stable runtime

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| C01 | 0 | todo | - | Inventory the current [backend](../wayland/README.md), theme, injected modules, pasteboard and AppKit dependencies. Pin candidate sources and checksums for Clang, libobjc2, dispatch, Base, GUI and Back. Record licenses and which components must be rebuilt together. | - |
| C02 | 0 | todo | C01 R02 | Rebuild the private stack from pinned inputs. A tiny executable demonstrates ARC, weak references, blocks, exceptions and dispatch back to the main loop on amd64 and arm64. Test that a missing library fails locally. | - |
| C03 | 1 | todo | C02 | Rebuild the Wayland backend, theme and required in-process bridges for this stack. Open, resize, scale, close and reopen a gallery window. Fail explicitly if a stable bundle is selected. | - |
| C04 | 1 | todo | C03 | Exercise a background operation, progress on the UI thread, cancellation, an open modal dialog and a second job. Assert no stale callback, leak across repeats or idle polling. | - |

## C2 · Preserve original interfaces

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| C05 | 0 | todo | - | Define small app-owned reference fixtures for layout, action delivery, bindings and table selection. Capture expected values on macOS where available and mark unobserved behavior explicitly. | - |
| C06 | 1 | todo | C03 C05 | Feed a minimal XIB through GNUstep’s decoder. Resolve custom classes and connections, invoke the original action and report an unsupported object with its source location. Preserve the input. | - |
| C07 | 1 | todo | C06 | Resize a constrained window at normal and large text sizes. Check priorities, intrinsic sizes and hidden views against the fixture. Unsupported constraints produce a diagnostic. | - |
| C08 | 1 | todo | C06 | Change a bound collection while a row is selected. Check values, busy state, button availability and focus after insertion and removal. Add a regression for any silent no-op. | - |
| C09 | 2 | todo | C08 | Expand, filter, sort and refresh a view-based outline. Verify stable selection, disclosure state, keyboard navigation and accessible row names across reloads. | - |

## C3 · Qualify more families of apps

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| C10 | 2 | todo | C03 C05 | Round-trip a document with edits, attachments and undo. Cancel a save, simulate a write failure and reopen the previous file intact. Record unsupported text and document behaviors. | - |
| C11 | 2 | todo | C07 C08 C04 | Publish a versioned compatibility matrix for the tested subset. Separate declared, compiling and behavior-tested APIs. Reproduce each carried fix on its pinned upstream base and verify the test fails without it. | - |
| C12 | 4 | parked | C10 | Compare complex scripts, marked text, bidirectional selections and layout at 200% in two text consumers. Use measured mismatches to scope Core Text and TextKit work. | - |
