# LumenStep developer platform roadmap

**Goal** · Let a developer keep one Mac application and add a maintainable native LumenStep target. Let new applications use Swift, native controls and optional development agents. Every ordinary desktop release must be able to ship with this program stopped at its current commit.

**Planning baseline** · 30 December 2026. This is a proposed sequence. No implementation, staffing, SDK release, upstream partnership or desktop migration is implied by a row on this board. Run the [tracker](#track-the-work) for current status.

## What to start

Start **R01** (capture the shipping baseline) and **D01** (define the portability report) with two available engineers. With additional capacity, assign **C01** (runtime inventory) and **S01** (stock Swift) independently. Pick up **P01**, **F01**, **C05** and **D05** as capacity frees. Limit each contributor to one active story. Give shared integration points one coordinator at a time.

| Project and accountable role | First useful outcome | Can proceed without |
| --- | --- | --- |
| [R · Release engineering](release.md) | Detect a preview leaking into a desktop build and prove removal | A working port |
| [C · Runtime and AppKit](cocoa.md) | Original Cocoa interface working in a private Wayland process | Swift or AI |
| [S · Swift tooling](swift.md) | Stock Swift package powering a native LumenKit app | A compiler fork or runtime switch |
| [D · Developer tools](studio.md) | Local, read-only project assessment, then reversible visual edits and assisted repair | A cloud account or a new default runtime |
| [F · Platform services](services.md) | Native file handling and cancellable image jobs | Complete Apple framework suites |
| [P · Port maintainers](pilots.md) | One meaningful port, then another developer repeating the process | A promise to distribute any pilot |

## Decision points

Waves express priority and review windows from kickoff. Only **Needs** determines story order. Independent work can advance early. Windows assume parallel contributors, and the first review resets estimates using actual effort. With two engineers, protect desktop delivery and narrow the first trial to isolation and one workflow before adding more capacity.

| Wave | Review window | Demonstration and decision | If the result falls short |
| --- | --- | --- | --- |
| 0 · Baseline | Weeks 1–2 | Review R03–R04, R15, C02, S02 and D02 independently. Show clean separation, a private toolchain and a report with zero imported code executed. | Retain the static reader and fixtures. Hold unsafe execution or packaging. |
| 1 · First useful work | Weeks 3–6 | Review P06, S04 and D09 separately. Drop PNG copies into ImageOptim, change selection in a Swift-powered window, catch a wrong UI result. | At week six demonstrate what works. Reprice unfinished work. Never fund a rewrite as evidence of compatibility. |
| 2 · Repeatability | Weeks 7–12 | P08 tests a second port within ten engineering days. S06 tests Swift reuse. D11 tests a manual, local and cloud-assisted workflow. R08 proves withdrawal. | Record every workaround and hour of platform help. Keep proven pieces and hold only the failing capability. |
| 3 · Developer previews | Months 4–6 | Decide separately on R10, R11 and R12. Rerun R05–R09 with each actual candidate on amd64 and arm64. Require a support owner and published limits. | An absent preview has zero effect on a normal release. Keep experimental outputs out of release staging. |
| 4 · Expansion | Months 7–12 and beyond | Review P10–P11, maintenance across two updates and demand for the parked framework and Swift UI work. | Retire unused experiments. Keeping the stable runtime indefinitely is a valid decision. |

The first-year stretch goal is five useful new ports, including three modern Objective-C apps and one independent reproduction. Count a port only when a named user workflow works in an installed disposable session on both architectures and has an update owner. Exclude controls, library-only reuse and reimplementations. Report hours per port and per upstream update, shared fixes reused, unsupported features and desktop regressions alongside the count.

## How changes land without a transition freeze

1. **Keep main releasable.** Follow [the repository workflow](../AGENTS.md#local-workflow) for every increment. Use a fresh task worktree, short commits, rebase onto current main, rerun affected tests after overlap and push without force. A story can span multiple independently reversible commits. Never land a producer that needs tomorrow’s consumer to restore today’s behavior.
2. **Separate the build and the installed system.** Use distinct opt-in build commands, cache keys, image names and output paths. Keep preview packages outside `build/packages`. [Archive assembly](../login/archive) collects matching files there. No default dependencies, global library paths, environment overrides, app associations, ISO changes or release signing for experiments. The existing [package jobs](../.github/workflows/packages.yml) stay authoritative. Run preview checks separately and require them for the affected preview. Land R15 before wiring any experimental payload into shared packaging.
3. **Keep one Objective-C runtime per process.** Rebuild the private library closure including the backend, theme and injected modules. Launch by explicit target selection. Never load preview code into the stable shell, greeter or apps. Missing or incompatible tools disable only that action and explain why. Keep ordinary app launch unchanged.
4. **Expand before switching.** Add optional versioned fields or commands and test old/new combinations in both directions. Land an opt-in consumer next. Stage edits on private copies, preserve unknown fields and existing projects, and keep old readers working. No irreversible profile conversions or writes to an original Mac project. Remove old support only under a separately approved retirement plan.
5. **Coordinate overlapping work.** Record the owner and shared paths on the active row before editing. Serialize changes to the same package manifest, shared header, IPC contract or editor model. Use fixtures while another contributor owns it. Prefer additive adapters and common upstream fixes over copying the desktop. Ordinary fixes and releases keep priority.
6. **Make a stop cheap.** For a preview failure, disable its entry point and withdraw only that candidate. For a default regression, the landing owner immediately restores the previous behavior with a focused revert or compatible fix on current main, preserving concurrent changes. Retest the affected baseline before further integration. If already shipped, follow [release recovery](../docs/recovery.md) for a forward update. Never move a published tag.

### Evidence required before closing work

- Every story needs its row’s test, the relevant [project checks](../AGENTS.md#verification), revision and a short outcome. For probes, document a negative result and hold dependent work. A successful compile alone cannot establish API support.
- Before landing a shared change, test enabled, disabled and missing-component paths on the rebased tree. Exercise a second stable consumer. A regression in any supported path blocks that change. Check the applicable [HIG](../docs/hig/README.md), keyboard and pointer, focus, accessibility, compact and scaled layouts, appearance, cancellation, reopening and idle cost. Examples include `./lumen kit-test`, `./lumen wayland-test`, `projectcenter/run test`, `./lumen interface-builder-test` and `./lumen apps-test`.
- Before any package promotion, test fresh install, mixed versions, upgrade, interrupted update, rollback and removal in disposable sessions. Run `./lumen packages` and `./lumen session-test` where applicable. Verify login, Files, Editor save/reopen, Assistant disabled, logout, another login and package lists on both CPUs. Measure against the same stable revision and existing budgets.
- Follow [outside contribution rules](../AGENTS.md#outside-contributions). Existing [offscreen verification](../projectcenter/README.md#assistant--desktop-mcp) alone cannot isolate imported code. No real home, credentials, live agents, destructive host tests or automatic upload of source. Check [licensing](../LICENSING.md) before distribution.

## Track the work

The six Markdown project files, with one table per epic, are the source of truth. The read-only tracker uses Python 3.10+ and no installed dependencies.

```sh
python3 -B roadmap/board.py
python3 -B roadmap/board.py ready --wave 0
python3 -B roadmap/board.py active
python3 -B roadmap/board.py all --project S
python3 -B -m unittest roadmap.test_board
```

- Keep IDs stable. A heading such as **S2** denotes an epic. **S07** denotes a story. Use the story ID in commits. List prerequisite story IDs separated by spaces, or a dash. Waves never override dependencies.
- Change `todo` to `doing` when claimed. Enter owner, shared paths, start date and next review. Use `blocked` for an impediment with the reason, owner and next action. Use `parked` for deliberately deferred scope. Activate it explicitly after review. The tracker derives ready and waiting from unfinished prerequisites.
- Close as `done` only after validation on fetched main. Record the owner, implementation SHA and concise evidence or a durable link in the final cell. Use a follow-up board edit for the SHA. For a no-go decision, park dependent work in the same edit. Reopen affected dependents together if evidence changes. Keep private logs and artifacts out of Git.
- Review active work weekly. At two weeks without a shippable increment, split it or park it and remove any temporary hook. At each wave review record date, owner, decision, evidence, next checkpoint and expiry below. Every temporary toggle or carried patch needs a named owner, removal condition and review by the next wave. Retire it or explicitly renew with evidence.
- Run the tracker after edits. It rejects unknown, circular and later-wave dependencies, duplicate stories and premature starts or completions. A ready story is eligible for scheduling. It confers no approval to publish, change defaults or contact third parties.

## Decision log

| Date | Owner | Decision and evidence | Next review |
| --- | --- | --- | --- |
| 2026-12-30 | Planning | Proposed independent previews. The existing [Wayland stack](../wayland/README.md) and [package inputs](../login/dependencies) stay in place. | At kickoff, assign owners and confirm capacity. |
