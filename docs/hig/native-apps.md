# Native app architecture and quality

Part of the [LumenStep HIG](README.md). **Design the toolkit and development environment to satisfy these requirements.** Existing class names, project formats, templates and component boundaries can change. Judge a replacement by what an app author has to implement and what a person using the result experiences.

## The native platform

Keep **Objective-C and GNUstep AppKit** as the native UI platform. Build shared declarative components in LumenKit. Retain the responder chain, target/action validation, accessibility, window integration and direct access to AppKit for specialized work. Let a designer change the layout without rewriting the document model or duplicating keyboard and pointer behavior.

Borrow [Compose's separation of state and events](https://developer.android.com/develop/ui/compose/architecture). An app describes its current content, relationships, capabilities and commands. The framework reconciles that description with live views. A user action returns to one owner, which validates it and updates the state. All presentations observe that result.

**Rejected** — Adopting Kotlin with Compose Multiplatform for desktop would introduce another UI stack and a [Java runtime for desktop distributions](https://kotlinlang.org/docs/multiplatform/compose-native-distribution.html). That cost buys little reuse for our existing native apps. Third-party Compose apps remain welcome under the [toolkit integration rules](README.md#making-other-apps-feel-at-home). Judge performance by measurements on equivalent tasks. Language choice alone establishes no speed advantage.

## What LumenKit must provide

A developer building Mail should declare three related regions, the selection they share, how to fetch messages and which commands are available. The same declaration should work in a narrow window, on an ultrawide display and with a screen reader.

| Responsibility | App supplies | Shared implementation supplies |
| --- | --- | --- |
| Content and layout | Stable keys, relationships, priorities, measured content needs and current destination | Adaptive layout, collapse and return paths, RTL, dividers, overflow, type scaling and appearance |
| Interaction | Item identity, allowed selection modes, edit capabilities and domain rules | Focus, selection anchors, keyboard traversal, context menus, scrolling, drag negotiation and equivalent accessible actions |
| Commands | Stable ID, label, target, availability, shortcut and effect | One dispatch path across the global menu, toolbar, keyboard, [Actions](actions.md) and assistive technology |
| Editing and feedback | Values, formatters, validation, operation state and remedies | Fields, compound controls, validation placement, progress, sheets, undo grouping and motion that respects user preferences |
| [Purposeful Lifetime](README.md#purposeful-lifetime) | [Live work](workflows.md#jobs-and-partial-completion), progress, safe stop and return commands | Independent window tracking, activity registration, shell reconnection, Close and Quit coordination |
| [Recovery](safety.md) | Reversible changes, stable IDs, retention constraints and provider guarantees | Shared Undo commands, Trash and version comparison views in LumenKit. Account services own durable sync queues, revision checks and retry budgets |
| Continuity | Document identity, revision, serialization, privacy policy and conflict handling | View identity, independent positions, checkpoint scheduling, restoration hooks and stale-result rejection |

**Last window.** Serialize close, activity completion and activation in LumenKit. Recheck both the window set and live operations after asynchronous saves and before exit. A new window cancels pending automatic exit. Once exit is committed, route a new open request exactly once to a fresh instance. Never require each app to implement this race in its window delegate.

**Keyboard entry.** Choose [initial focus](controls.md#initial-keyboard-focus) for each new window and page. Exercise its first meaningful keystroke in the app walkthrough.

**State ownership.** Give every mutable value one owner. A document owns its edits. Each view owns its navigation and transient state. The shell owns placement. Update only affected views. Preserve the first responder, IME composition, accessibility identity, selection direction and scroll anchor through reflow. When a pane disappears, transfer focus to the surviving control for that task. Return it when the user returns to that pane.

**A practical test for a declarative toolkit.** Change the shared breakpoint policy once. Mail, Contacts and a newly generated collection app should all adopt it on rebuild without edits to their controllers. Add a new presentation of an existing command. It must follow the original validation and undo behavior without a second handler. Keep the API small enough that an ordinary reader never needs custom drawing to achieve the standard appearance.

Keep drawing and layout free of service calls. Fetch asynchronously. Bind each response to the requesting object, revision and view. For example, if the user selects message B before A arrives, A may populate its own cache but must never take over B's reader. Rebuilding a view cannot send a message, restart a job or grant access.

Specialized canvases may draw and hit-test their own content. They still expose the standard commands, navigation, accessibility and feedback. Provide reusable interactions in the kit from the first consumer. Remove parallel app-specific versions as each consumer migrates.

**Frames.** Draw when something changes and never to keep time. Step every motion with LumenKit's `LMRequestFrame`, which follows the display's refresh rate and rests while nobody can see the window. A view that is handed new content many times a second, such as a level meter, redraws with `LMRedrawAtFrame`, which draws it once for each frame shown. Show a film, a channel or a camera's live picture with `LMPictureShow` ([LumenPicture.h](../../kit/LumenPicture.h)): the compositor scales each frame under the window, and the view is redrawn for its captions, controls and state, never for a frame. Keep drawing the frame as the fallback, paced by `LMRedrawAtFrame`. Acceptance: play a film for ten seconds in a window whose picture reaches no corner. The picture keeps the film's rate, a caption and the controls show over it, the window's own surface commits no more often than its words and clock change, and with the window minimized or covered no picture is sent more than a few times a second.

## What ProjectCenter must make easy

**The first app someone creates should already behave like a LumenStep app.** Generate a runnable native project with a real task, useful empty and failure states, standard menus, an accessible keyboard path, semantic styling and a repeatable test with sample data. New projects inherit common behavior through the toolkit. Copying the current implementation of a control into every new project would freeze defects into the templates.

* Every starter inherits last-window exit and the standard Close, Close Window and Quit commands. Verify that closing an idle starter exits even with hidden framework windows. Building or debugging in ProjectCenter belongs to ProjectCenter and never keeps the generated app alive.
* A developer can declare a form, a collection with a detail view and a document editor without writing custom event loops, focus traversal, breakpoint arithmetic or menu export code. Expose the shared commands and available controls in the development environment.
* Visual editing and code must produce the same runtime behavior for equivalent declarations. Give each object and connection one editable source. Preserve developer-owned code when saving a design. Clearly distinguish custom content from editable controls. Never rebuild an archived control a second time on launch.
* Preview representative data at 320, 680 and 872 logical units, then resize continuously. Provide light, dark, high contrast, 200% text, RTL and reduced motion previews. Preview must never connect real accounts, publish data or mutate the user's work.
* Run the project and verify the same control identities, commands, validation, compact navigation and accessibility as in the preview. Show the relevant HIG pattern and its acceptance case from the component documentation.

**Acceptance.** Create a collection with a reader. Select the third item, narrow the window, change appearance and return. The same item, caret and scroll position survive. Add a command once and reach it by menu, shortcut and Actions. Change a label in the designer and rerun. The command fires once, the accessible name updates and unrelated source remains unchanged. Repeat the shared behavior in a second app.

## Quality tiers

Assess each primary workflow against the highest consecutive tier it passes. Use the lowest result among primary workflows for an app-wide claim. Record the build, evidence, failures and any genuinely inapplicable cases. Untested requirements remain unverified. These tiers describe adoption progress. Every applicable HIG rule remains the design target.

| Tier | Required outcome | Evidence |
| --- | --- | --- |
| 1 · Usable | Complete the task, [reverse a mistake](safety.md#a-way-back), cancel and recover without data loss | Keyboard and pointer walkthrough, accessible focus and names, compact layout, scaling, both appearances, failure and restart |
| 2 · Integrated | Meet Tier 1 and behave consistently across the desktop | Discover commands in Actions, test window ownership, compare views, exchange supported content with another app and pass the performance checks below |
| 3 · Resilient | Meet Tier 2 and retain intent under simultaneous changes | Repeat at scale with [stale replies and offline services](safety.md#acceptance), interrupted work, monitor changes and assistive technology. Verify safe degradation with every optional provider unavailable |

For shared controls, exercise both a native app and a second consumer. Use comparable tasks for focused utilities. A calculator can exchange a result with Editor. It needs neither a second document view nor a background queue. Optional intelligence and device pairing are never prerequisites for a tier. When offered, test their consent, cancellation and failure paths.

## Performance checks

Treat these **initial design budgets** as targets. Publish actual measurements separately. Record the reference machine, build, display scale, refresh rate, power mode, fixture and network conditions. Measure on native Wayland with disposable data. Compare the same workload with the last release on the same machine. Keep cold and warm results separate. Report the median and 95th percentile across at least 20 trials per timed case, using the nearest rank. Include work delegated to app-owned helper processes.

| Measure | Start and end | Target |
| --- | --- | --- |
| Process launch | From activation with no app process to the first usable window that accepts input. An inert splash does not count | 95th percentile at most 1,500 ms for the standard local fixture |
| Input | From a key or pointer event to the first visible acknowledgement. Keep the [next-frame rule](README.md#motion-has-a-destination) | 95th percentile at most 100 ms, including while a service takes 10 seconds |
| Cached navigation | From selecting a local or cached item to useful content for that exact item | 95th percentile at most 500 ms. Report remote completion separately |
| Retained memory | Sum proportional set size after five warm-up cycles. Repeat the same open, edit and close sequence 20 more times and compare at the same idle state | Growth at most the greater of 8 MiB or 10% of the warmed baseline. Investigate steady growth even below that limit |
| Rest | Wakeups of the app and what it started, over 30 seconds in which nothing happens, in front and minimized | At most 20 a second in front and 12 minimized. Wait for an event instead of asking. Stop what only shows when the keyboard is in another app |

Use the [app walkthroughs](README.md#app-walkthroughs) and [connected app fixtures](../connected-apps.md). Include a small local document for launch and a 10× increase in collection size for scrolling. Record peak memory and frame times. Verify that offscreen content does not allocate one view per item. Test with a slow provider while typing and switching windows. A fast empty shell with unusable content fails the navigation check. `bash desktop/profile-apps` measures launch and rest for [every app](../app-performance.md).

**Rejected** — A screenshot and a successful build cannot establish whether an app preserves work or handles a busy desktop. A tier requires reproducible behavior.

## Adoption order

First establish shared components and state ownership. Then expose commands through Actions. Use those foundations for [wide layouts and independent windows](README.md#wide-windows), then measure complete workflows across apps. Add [optional intelligence](actions.md#optional-intelligence) and [paired devices](workflows.md#continue-on-another-device) only through the same scoped commands and recovery rules. Verify each increment as it lands.

**Implementation references.** The [current toolkit map](../../kit/README.md), [ProjectCenter guide](../../projectcenter/README.md) and [visual editor](../../gorm/README.md) document today's starting points. They do not prescribe the future API, authoring model or architecture.
