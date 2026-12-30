# S · Swift development

[Roadmap](README.md) · Language tooling owns two independent paths. Stock Linux Swift is the delivery path. Direct Objective-C interop is a compiler experiment. Either must leave Objective-C development intact.

## S1 · Use standard Swift tools

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| S01 | 0 | todo | - | Select a supported [Linux toolchain](https://docs.swift.org/latest/documentation/swiftlinux/) for each architecture. Inventory runtime and distribution requirements. Define a small portable package and identical input and result fixtures for Mac and Linux. | - |
| S02 | 0 | todo | S01 R02 | In the optional environment, build, test and debug the fixture with SwiftPM and LLDB on both architectures. Replay with pinned dependencies offline. Confirm a missing SDK has no effect on GNUstep Make. | - |
| S03 | 1 | todo | S02 | Pass strings, results, cancellation and errors through a narrow C interface to a native Objective-C host. Test ownership on repeated calls, main-thread delivery and shutdown during work. Keep Swift Foundation objects on the Swift side. | - |
| S04 | 1 | todo | S03 | Drive a LumenKit list and detail window from Swift. Change selection, resize, cancel work and reopen. Reuse the shipped controls and verify menu, focus and accessibility behavior. | - |
| S05 | 2 | todo | S02 | Add optional SwiftPM project discovery, SourceKit-LSP diagnostics and test navigation in ProjectCenter. Break and repair a package, stop a build and open an ordinary Objective-C project with the SDK removed. | - |
| S06 | 2 | todo | S04 S05 P09 | Ship a reproducible sample recipe for a Swift package with native UI. Build from a fresh workspace, run tests, debug a callback and install in a disposable session on both architectures. Document bridge limits. | - |

## S2 · Evaluate direct GNUstep interoperability

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| S07 | 1 | todo | S01 R04 | Reproduce the [OpenSwiftProject example](https://github.com/OpenSwiftProject/toolchain-example) in isolation. Record compiler patches, supported CPU and OS combinations, build cost and obstacles. Set a five-day investigation limit and record a proceed or hold decision. | - |
| S08 | 2 | parked | S07 C03 | If viable, import AppKit directly, subclass a controller in Swift and exercise a weak delegate, selectors, errors and an interface action on both architectures. Compare against the stock bridge. | - |
| S09 | 3 | parked | S08 | Rebase the prototype across one upstream toolchain update. Measure engineering cost and integration failures. Require an update owner and upstream path before offering an experimental SDK. | - |

## S3 · Explore declarative Swift UI

| ID | Wave | State | Needs | Story and acceptance test | Owner / evidence |
| --- | --- | --- | --- | --- | --- |
| S10 | 3 | parked | S04 | Compare [SwiftCrossUI](https://github.com/moreSwift/swift-cross-ui), [OpenSwiftUI](https://github.com/OpenSwiftUIProject/OpenSwiftUI) and a thin Swift LumenKit API on one list, detail and edit flow. Score retained source, native controls, accessibility and maintenance. | - |
| S11 | 4 | parked | S10 | Prototype only the selected approach. Preserve selection and unsaved edits across layout changes and demonstrate a second app reusing it. Publish verified syntax and explicit gaps before any SwiftUI compatibility claim. | - |
