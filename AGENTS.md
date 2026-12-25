# Working on LumenStep

Read README.md and login/README.md first. See docs/recovery.md for a fresh Debian workstation, Actions artifacts and releases. Check the current branch, remotes and working tree before editing. A scratch checkout may have a local origin and a separate GitHub remote. Keep concurrent work in separate worktrees and preserve unrelated edits. Never tag, publish or sign as a side effect of a test.

## Local workflow

These rules apply to every agent working on the maintainer's machine, including T3 Code threads. main is the development branch.

- Start each task in a new worktree on a new branch from freshly fetched origin/main. If the thread already started in its own worktree, use that one. Leave the primary checkout and other worktrees alone, since they may hold work in progress.
  `git fetch origin && git worktree add -b <branch> ~/.t3/worktrees/lumenstep-desktop/<name> origin/main`
- When the work is done and validated, commit it, rebase onto the latest origin/main and run `git push origin HEAD:main`. This is standing approval to push finished work to main. Do not open pull requests. Never force-push main. If the rebase brought in overlapping changes, test again before pushing.
- When the user requests a release, follow docs/recovery.md and monitor GitHub Actions through completion. Check the main build before tagging, then track the tag build, signing, publication and Pages deployment for that release. Diagnose failures, fix and retest them, and continue until the release ships. Never move a published tag. Verify the GitHub assets, live website and signed APT repository for both architectures before reporting success. If blocked, report the failed step and run link.
- Validate before calling work complete. Run the relevant checks below and exercise the changed behavior itself, not only the build. If something could not be tested, say so.
- Improve and simplify the code you touch as you go. Keep cleanups related to the task.
- For visual changes, fixes and features, include screenshots in the final summary, with before and after views when useful. Capture them from the preview or test sessions with sample data, and keep them out of the repository unless the docs need them.
- After the push, remove a worktree you created yourself and its branch. Leave worktrees managed by T3 Code in place.

## Human Interface Guidelines

The current [LumenStep HIG](docs/hig/README.md) is the required design standard for all new and changed user-facing behavior, including fixes to existing apps, Settings, the greeter, LumenShell and the compositor.

- Before designing, implementing or reviewing a change, read the applicable HIG sections, [Controls and navigation](docs/hig/controls.md) and [Shared workflows](docs/hig/workflows.md). Where shipped behavior differs, follow the HIG for the affected interaction. Keep unrelated migration work out of scope.
- Read [Native app architecture and quality](docs/hig/native-apps.md) and the [LumenKit component map and examples](kit/README.md) before building or refactoring native UI. Start with the ProjectCenter form, collection or visual template where applicable. Use LMForm for single-column text forms, LMReader for a plain-text collection, LMColumns for pane geometry and LumenTokens.h for generated HIG values. Keep model identity, command state and persistence in the app. Interface Builder (`.gorm`) owns archived views and connections. Avoid duplicating them in code. Follow [Purposeful Lifetime](docs/hig/README.md#purposeful-lifetime). Use LMUtilityWindow for single-purpose apps. Register other independent windows and live work with LMLifetime. Test clean process exit, cancellation and reopening during a job.
- Reuse or extend [LumenKit](kit/LumenKit.h), the theme and the appropriate shared shell or backend component. Implement common controls and interactions once. Use [design tokens](docs/hig/tokens.json) through shared styles. Avoid app-local copies of colors, dimensions, timings and input behavior.
- For GTK, Qt, browser and XWayland integration, follow the [frame and menu ownership](docs/hig/README.md#frame-and-menu-ownership) and [toolkit compatibility](docs/hig/README.md#making-other-apps-feel-at-home) rules. Respect client-owned UI and user overrides.
- If a reusable pattern is missing, define it in the HIG with an acceptance case and any new tokens in the same change. Keep app-specific details in the app. Flag conflicts and explain any unavoidable deviation in the final summary.

## Architecture

- Build user-facing applications and preferences in Objective-C with GNUstep AppKit. Reuse kit/LumenKit.h and the existing theme, global menu and Wayland conventions. System Settings lives in desktop/LumenSettings.m. The Python shell service launches it and keeps the service bridge in desktop/settings.py. Use the existing private socket pair for new settings. Keep shell integration and service bridges separate from app UI.
- Follow one app from its start script through desktop/Containerfile, desktop/shell.py, login/package and login/dependencies. Keep login/README.md and the top-level install commands in sync with metapackage dependencies. A changed header must reach every container that compiles it.
- The real installed login uses the user's HOME, session bus and files. Preview runs in Bubblewrap with private sample data. The nested desktop uses Podman. Keep these boundaries intact. Never use a real home, an existing account, or a live service as a test fixture.
- Use isolated containers for builds. Avoid host installs, privileged containers and unrelated configuration changes. Build outputs go in ignored build/. Keep private data outside the checkout and container contexts.

## Verification

The production installer lives in `docs/install.sh`. Pages deploys the latest signed archive with the website. See `docs/recovery.md` for release and rotation details. Use only disposable signing keys for tests.

A test run from an installed session inherits its runtime directory and session bus. Every `desktop/test_*.py` calls `testenv.isolate()` before it imports `gi` or desktop code, which gives the process a private runtime directory. Modes that drive a running session pass `integration=True` and refuse a real login; run them through their `desktop/*-test` script. `test_runtime_isolation.py` checks both.

Run commands from the project root as a normal user. First builds need network access. Use the narrowest test first, then exercise packaging or the native session for cross-cutting changes.

For user-facing changes, run the relevant [HIG acceptance tests](docs/hig/README.md#acceptance-tests) and [app walkthroughs](docs/hig/README.md#app-walkthroughs) with disposable data. Check pointer and keyboard paths, focus and accessibility, compact layouts, scaling, light and dark appearance, reduced motion and failure recovery as applicable. Exercise shared changes in a second consumer where available. Add or update regression coverage for changed behavior. Report the scenarios exercised and any gaps.

- LumenKit and templates — edit docs/hig/tokens.json first and run `python3 kit/tokens.py` to refresh the public header. Keep kit/install-headers in sync. Run `./lumen kit-test` for form, reader, layout, lifetime and token checks and `projectcenter/run test` for the native create, design, save and run cycle.
- Theme and example app — `./lumen build`, `./lumen test`
- App tests — `./lumen files-test`, `./lumen contacts-test`, `./lumen calendar-test`, `./lumen mail-test`
- Window layout and compatibility — after packaging, run `bash login/test-layout` for default, compact and maximized captures and `bash login/test-xwayland` for both compositor modes.
- Native desktop — `./lumen desktop-native-test` or `./lumen apps-test`
- Opening files — `bash open/ui-test` drives the “no app opens this file” moment with sample files and made-up apps, including the hidden entry that programs asking the system are sent to (`claims`), and `bash open/running-test` hands a kind of file to a Store that is already open. After packaging, `bash open/firefox-test` clicks a downloaded document in the real Firefox in a disposable session, then installs and removes the real LibreOffice Writer there. See open/README.md. Never change the host's file associations or install an app on the host to test it.
- Disk images — `./lumen files-test` runs the jobs against a stand-in for UDisks. `bash files/disk-ui-test` drives the sheets by keyboard and `bash files/disk-vm-test` uses the real UDisks in a virtual machine with a virtual USB stick and CD. Never write to a drive of the host in a test.
- Printers — `bash desktop/printers-test` builds a disposable CUPS with a simulated IPP Everywhere printer and exercises the service. `bash desktop/printers-ui-test` drives the Settings page with sample data, then runs the shell, the service, Activities, notifications and Settings together in a headless session. Never point either at the host's print service.
- Camera — `./lumen kit-test` covers the kit's camera with drawn pictures. `bash welcome/app/ui-test photo` and `bash desktop/users-photo-ui-test` drive taking a photo in Welcome and in Settings → Users the same way. Never open a real camera in a test.
- Updates — `python3 -B -m unittest desktop/test_update_notice.py` covers when the notice is said, and `bash desktop/update-notice-test` plants a pending restart for a headless session and follows **Restart…** to the confirmation. After packaging, `bash protection/test build/packages/lumenstep-protection_*.deb` runs the real unattended-upgrades against archives made on the spot with disposable keys. Never point a test at LumenStep's own archive or key, at the host's APT or at the host's `/run/reboot-required`.
- Time zone — `bash desktop/time-zone-ui-test` drives the Settings row and sheet by keyboard with sample data, then runs the shell, the panel clock, the bridge and Settings in a headless session against a stand-in for systemd-timedated. `kit/time-zone-test.m` covers running apps. Never ask the host's time service or move a real `/etc/localtime` in a test.
- Formats — `python3 -B -m unittest desktop/test_region_formats.py desktop/test_clock_format.py` for the table, the country of a zone and what is written, then `bash desktop/formats-test`, which applies countries with Debian's real locale tools in a disposable container with no network. After changing `desktop/formats.py`, run it to refresh `desktop/formats.tsv`. Never change the host's locale in a test.
- Debian — `./lumen packages` then `bash google/check` and `LUMEN_TEST_IMAGE=localhost/lumen-goa-test bash google/build-test`. Tests use disposable data. See google/AGENTS.md.
- Store authorization and catalog — `./lumen store-auth-test` gives made-up accounts the real sudo and polkit in a container without a network and checks who is asked for a password, how often, and what Store shows with no package lists. `/usr/bin/python3 -B store/vm-test.py` repeats it at the real password dialog of an installed system in a virtual machine. See [When a password is asked](store/README.md#when-a-password-is-asked). Never change the host's polkit or sudo rules, or refresh its package lists, to test it.
- Keyring — `bash login/test-keyring` signs a disposable account in on a bare Debian with only the keyring packages the shell depends on, then saves a widget key. Needs network, no packages.
- Protection — after packaging, `bash protection/test build/packages/lumenstep-protection_*.deb` gives a made-up account wrong passwords through the real PAM on a bare Debian in a container, and checks that security updates are on. `./lumen iso-test protection` does it at the sign-in and lock screens of an installed system in a virtual machine. See protection/README.md. Never change the host's PAM rules or lock a real account to test it.
- Welcome — `./lumen welcome-test` checks the first sign-in rule, the hardware report against a made-up computer and the helper and report sender against stand-in services, then drives every page by keyboard. `bash desktop/about-ui-test` drives the report's row and sheet in System Settings with a made-up report. After packaging, `bash welcome/session-test` signs a made-up account in to the packaged session and checks that Welcome opens once and that System Settings sends the report through the packaged helper. See docs/welcome.md. Never point it at a real account or accounts service, and never post to the real report form from a test.
- SSH greeting — after packaging, `bash login/welcome/test PATH/lumenstep-shell_*.deb` installs it before and after OpenSSH in disposable containers, signs in and removes it.
- Login or migration — see login/README.md for `./lumen session-test` and its VM requirements. Run `bash login/greeter/test` after packaging for mock greetd authentication and `bash desktop/toolkit-test` for GTK and Qt palette changes. A package build alone does not exercise login or hardware.

For a crash or misbehavior in the installed session, start with `~/.local/state/lumenstep/logs/latest` and `coredumpctl list`. See Logs and crashes in login/README.md.

Inspect git status and run git diff --check before committing. Report which checks ran and any untested behavior. Update relevant docs as part of the same change. Do not commit keys, tokens, personalized logs, profiles or generated bundles.
