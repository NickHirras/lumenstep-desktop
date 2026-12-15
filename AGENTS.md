# Working on LumenStep

Read README.md and login/README.md first. See docs/recovery.md for a fresh Debian workstation, Actions artifacts and releases. Check the current branch, remotes and working tree before editing. A scratch checkout may have a local origin and a separate GitHub remote. Keep concurrent work on separate branches and preserve unrelated edits. Use reviewed changes for main. Never tag, publish or sign as a side effect of a test.

## Architecture

- Build user-facing applications and preferences in Objective-C with GNUstep AppKit. Reuse kit/LumenKit.h and the existing theme, global menu and Wayland conventions. System Settings lives in desktop/LumenSettings.m. The GTK shell launches it and keeps the service bridge in desktop/settings.py. Use the existing private socket pair for new settings. Keep shell integration and service bridges separate from app UI.
- Follow one app from its start script through desktop/Containerfile, desktop/shell.py, login/package and login/dependencies. Check login/dependencies.sid for overrides. Keep login/README.md and the top-level install commands in sync with metapackage dependencies. A changed header must reach every container that compiles it.
- The real installed login uses the user's HOME, session bus and files. Preview runs in Bubblewrap with private sample data. The nested desktop uses Podman. Keep these boundaries intact. Never use a real home, an existing account, or a live service as a test fixture.
- Use isolated containers for builds. Avoid host installs, privileged containers and unrelated configuration changes. Build outputs go in ignored build/. Keep private data outside the checkout and container contexts.

## Verification

The production installer lives in `docs/install.sh`. Pages deploys the latest signed archive with the website. See `docs/recovery.md` for release and rotation details. Use only disposable signing keys for tests.

Run commands from the project root as a normal user. First builds need network access. Use the narrowest test first, then exercise packaging or the native session for cross-cutting changes.

- Theme and example app — `./lumen build`, `./lumen test`
- App tests — `./lumen files-test`, `./lumen contacts-test`, `./lumen calendar-test`, `./lumen mail-test`
- Window layout and compatibility — after packaging, run `bash login/test-layout` for default, compact and maximized captures and `bash login/test-xwayland` for both compositor modes.
- Native desktop — `./lumen desktop-native-test` or `./lumen apps-test`
- Debian — `./lumen packages both` then `bash google/check` and `LUMEN_TEST_IMAGE=localhost/lumen-goa-test bash google/build-test`. Tests use disposable data. See google/AGENTS.md.
- Login or migration — see login/README.md for `./lumen session-test trixie` and Sid VM requirements. Run `bash login/greeter/test` after packaging for mock greetd authentication and `bash desktop/toolkit-test` for GTK and Qt palette changes. A package build alone does not exercise login or hardware.

Inspect git status and run git diff --check before committing. Report which checks ran and any untested behavior. Update relevant docs as part of the same change. Do not commit keys, tokens, personalized logs, profiles or generated bundles.
