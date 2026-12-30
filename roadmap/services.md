# F · Frameworks and desktop services

[Roadmap](README.md) · Platform services owns shared adapters. Prioritize real application workflows. A research story ends with a measured decision. Expand a framework into implementation stories only when the evidence warrants it.

## F1 · Reuse Linux and LumenStep services

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| F01 | 0 | todo | - | Classify recurring APIs as portable, native substitute, app-specific change or unsupported. Map the owner and permission boundary for file types, clipboard, app launch, credentials, notifications, helpers and updates. Identify unsafe silent fallbacks. | - |
| F02 | 1 | todo | F01 | Map PNG file types, file URLs and a multi-file drop to existing desktop services. Handle Unicode names, inaccessible files and unsupported formats. Test native open and drop with the same fixtures. | - |
| F03 | 1 | todo | F01 R04 | Run one vetted Linux encoder on private copies under a bounded job. Check decoded pixels and metadata policy, stop a hung helper and report failure without overwriting an original. | - |
| F04 | 2 | todo | F02 D03 | Map a second app’s open and reveal operations to Files. Test missing targets, refusal and a delayed reply. Keep app-specific choices local and share only the demonstrated common behavior. | - |

## F2 · Data, permissions and background work

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| F05 | 2 | todo | F01 D03 | Rank missing Core Foundation, Combine, Observation, networking and persistence behaviors by blocked workflow. Separate portable Swift code from platform calls. Name two consumers or defer each proposal. | - |
| F06 | 3 | parked | F05 | For a selected Core Data or SwiftData model, export sample data and test edits, relationships, migration failure and rollback against a portable store. Document unsupported sync and preserve the original store. | - |
| F07 | 3 | parked | F05 | Demonstrate one scoped service replacing an XPC helper or app group. Verify caller identity, denial, revocation, disconnect and old-client behavior. Review sandbox, keyring and durable file access separately. | - |
| F08 | 3 | parked | F05 | Expose an existing validated app command through Actions and an agent. Demonstrate identical permission and undo behavior with voice, keyboard and Assistant, including when Assistant is disabled. | - |

## F3 · Price specialist frameworks separately

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| F09 | 3 | parked | F05 C11 | Scope WebKitGTK against [Vienna](../vienna/README.md) and a second reader. Test local HTML, keyboard focus, accessible text, navigation policy, crash recovery and update ownership. Keep scripts and remote content isolated. | - |
| F10 | 3 | parked | F05 C11 | Test a drawing fixture from a treemap or hex viewer. Compare native Cairo with Opal and QuartzCore options for fidelity, scaling, idle cost and input. Record which Core Graphics, Image I/O and layer behaviors remain missing. | - |
| F11 | 4 | parked | F05 | Choose a requested media or PDF workflow. Test a narrow GStreamer or Poppler adapter against two consumers, including cancellation and malformed input. Budget codec and licensing work before expanding. | - |
| F12 | 4 | parked | F08 S04 | Evaluate a native intelligence API for Objective-C and Swift using the existing inference broker. Exercise structured output, consent, cancellation, unavailable models and offline operation with test doubles. | - |

Treat Metal, specialist compute, maps, cloud accounts, purchases and proprietary services as separate product decisions. Identify the affected feature and a replacement or honest omission in the report. Do not assume a compatible API grants access to a provider’s servers.
