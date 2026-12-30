# R · Release safety and delivery

[Roadmap](README.md) · Release engineering owns isolation, compatibility checks and recovery. An ordinary release must still work with every experimental job, package and network endpoint unavailable.

## R1 · Protect the desktop that ships today

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| R01 | 0 | todo | - | Record a known-good main revision, package names, dependencies, installed paths, runtime libraries and existing session test results for both architectures. Distinguish pre-existing failures from regressions. | - |
| R02 | 0 | todo | R01 | Create a separate opt-in build in a disposable environment. With the experiment absent and with a failing experimental build, the default package graph, release inputs and ISO contents stay unchanged. | - |
| R03 | 0 | todo | R02 | Test the boundary with a dummy package. Fail on overlapping installed paths, an unexpected default dependency, a global environment change or a preview package in the release staging area. Prove each by injecting a fault. | - |
| R04 | 0 | todo | R02 | Run untrusted imports and build scripts only in a disposable guest or isolated hosted runner without credentials, real home, session bus or publishing access. Canary files stay unreadable, outbound access defaults off and cancellation destroys the workspace. | - |
| R15 | 0 | todo | R03 | Wire the boundary check into normal package validation without fetching preview dependencies. Run opt-in CI separately on the same main SHA. Induce a preview-only failure, then a real default leak. Only the leak must fail the stable check. | - |

## R2 · Coexist, upgrade and remove

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| R05 | 1 | todo | R15 | Build a reusable coexistence test with a disposable preview window alongside stable Files. Inspect each process after theme and menu modules load. Verify one runtime per process, clipboard both ways, focus, menus and a clean second launch on amd64 and arm64. | - |
| R06 | 1 | todo | R05 | In a disposable installed session, interrupt a preview upgrade, recover, remove the preview and log in again. Both old and new documents reopen in the stable app and the original package inventory is restored. | - |
| R07 | 2 | todo | R06 | Rehearse a normal desktop update with the preview installed, absent and one revision behind. Old and new clients negotiate optional messages or decline them cleanly. Repeat login, launch, save and logout on both architectures. | - |
| R08 | 2 | todo | R07 | Simulate withdrawal of a broken preview. Disable its launcher, restore a known-good optional version or remove it, and keep installing stable updates. Record the exact recovery steps and elapsed time. | - |
| R14 | 1 | todo | R06 C03 | Run the coexistence and recovery suite against the real alternate runtime on both CPUs. Reject mixed library loads and cross-version plugin discovery. Verify the stable shell never loads a preview module. | - |

## R3 · Admit one optional component at a time

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| R09 | 3 | todo | R08 | Produce an opt-in packaging checklist and dry run with disposable keys. Verify clean install, update, downgrade or removal, source and license inventory, supported version range, named update owner and expiry. No default metapackage change. | - |
| R10 | 3 | todo | R09 P08 | Decide on a Cocoa SDK developer preview. Attach both architecture receipts, outstanding limits, patch maintenance cost and support owner. A hold leaves only the working development target available. | - |
| R11 | 3 | todo | R09 S06 | Decide on a stock Swift SDK preview independently. Install a built app on a clean runtime-only guest. On a developer guest rebuild an existing Objective-C project before and after removing the Swift SDK. | - |
| R12 | 3 | todo | R09 D11 | Decide on the porting tools preview. Exercise the ordinary IDE with every optional tool missing, then disable the preview mid-session and recover unsaved work. | - |
| R13 | 4 | parked | R10 | Consider changing a default only by a separate maintainer decision after two supported update cycles. Require full app and session regression results, cost comparison and tested rollback. Record a decision to retain the current default as a valid outcome. | - |
