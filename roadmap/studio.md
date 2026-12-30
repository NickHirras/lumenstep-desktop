# D · ProjectCenter, Interface Builder and development agents

[Roadmap](README.md) · Developer tools owns one workflow usable by a person, a local model or an approved cloud agent. Extend [ProjectCenter](../projectcenter/README.md#assistant--desktop-mcp), [Interface Builder](../gorm/README.md#desktop-bridge) and [Desktop MCP](../docs/local-models.md). Reuse App Builder patterns without changing its project format.

## D1 · Assess a project without running it

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| D01 | 0 | todo | - | Specify a versioned portability report using a hand-written Xcode fixture. Include target, language, dependencies, interfaces, permissions, scripts, binary-only inputs, source locations, unknowns and proposed tests. Render the same results as text and JSON. | - |
| D02 | 0 | todo | D01 | Evaluate [libs-xcode](https://github.com/gnustep/libs-xcode) against a static reader. Parse a target and XIB without executing scripts, package manifests, macros or plugins. Reject escaping paths and bound malformed input. | - |
| D03 | 1 | todo | D02 P01 | Scan the candidate inventory offline. Distinguish verified support, substitutions, unknowns and hard blockers. Include Swift packages, assets, localization and entitlements. Repeated scans of the same inputs produce the same report. | - |
| D04 | 1 | todo | D03 R04 | Generate a reviewable Linux target beside the original in a disposable workspace. Reapply twice without churn. An unsupported script is reported and never silently run. The original Mac project remains unchanged. | - |

## D2 · Make visual edits safe

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| D05 | 0 | todo | - | Specify stable object identities and one reversible change format for the live designer and a proposed edit. Cover unsaved edits, stale revisions and unknown archived objects with small fixtures. | - |
| D06 | 1 | todo | D05 | Implement undo and redo for a control edit and connection edit in Interface Builder. Restore the original working document after failed save or cancellation. Preserve unrelated and unsaved changes. | - |
| D07 | 2 | todo | D06 D02 | Import one supported XIB into a separate editable interface. Show lost features before conversion. Change a constraint, reconnect an action and verify save, reopen and runtime delivery. Unsupported storyboards stay untouched. | - |
| D08 | 2 | todo | D06 D03 | Expose selection-scoped proposals through Desktop MCP. Preview source and interface differences, reject stale proposals and revert a single accepted turn. Reuse the same command path for manual edits. | - |

## D3 · Give agents a bounded build and repair workflow

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| D09 | 1 | todo | D01 R04 | Extend the existing offscreen verifier with an isolated headless Wayland scenario. Drive one command by pointer and keyboard, inspect accessibility state, capture light, dark and compact views and catch a wrong result in a still-running app. | - |
| D10 | 2 | todo | D04 D08 D09 | From ProjectCenter, ask a scripted local provider to fix a failing fixture, review the proposed changes and rerun its test. Stop after a configured attempt limit. Denial, cancellation and provider failure leave the original recoverable. | - |
| D11 | 2 | todo | D10 D07 | Repeat with a simulated subscription provider. Preview the exact authorized project scope, reject private files and embedded instructions, and prove offline mode makes no network call or cloud fallback. With AI off, complete the workflow manually. | - |
| D12 | 3 | todo | D11 C11 | Turn a repeated compatibility failure into one shared tested rule. Explain the version range and evidence in both the IDE and CLI. Confirm a new SDK stops suggesting an obsolete workaround. | - |
| D13 | 4 | parked | D09 | Evaluate an optional Mac reference runner using authorized sample projects only. Compare state and outputs across systems, redact private data and allow review before any transfer. | - |
