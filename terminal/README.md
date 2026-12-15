# Lumen Terminal

Choose **Applications → Terminal** in LumenStep or run `./lumen terminal` from the checkout. The desktop and developer metapackages both include `lumenstep-terminal`. Terminal runs a real interactive shell in a pseudo-terminal for each tab.

[![An interactive shell in Terminal on native Wayland](../docs/screenshots/terminal.png)](../docs/screenshots/terminal.png)

## Choose where commands run

* **Applications → Host Terminal** opens a shell on the installed Linux system. It starts in your real home with your account’s configured shell and normal permissions. Use it for working on existing repositories, running system tools or starting Wayland applications. The window header says **Host Terminal**. Tabs and new windows opened from there stay on the host.
* **Applications → Terminal** starts in the desktop profile. In a personal session, `/home/lumen` maps to `~/LumenStep` on the host. In a preview, the home is temporary and the network is isolated.

Host Terminal is available only after signing in to the installed **LumenStep** personal session. Nested sessions and **LumenStep (Preview)** keep their existing Terminal. Run `pwd`, `id` and `echo "$HOME"` to check the current context. Normal account authorization rules apply, including for `sudo` if installed. Close running jobs before logout.

The seat service handles a fixed request to open the packaged application. It accepts no command, directory or environment from the requester. Both terminals share the desktop's Wayland session. Treat apps in that session as trusted, since they can request windows and interact with desktop input. Host Terminal uses the account’s session bus, separate from the private desktop bus. Use its window controls and keyboard shortcuts for terminal actions.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| Ctrl+Shift+T / Ctrl+Shift+W | Open / close a tab |
| Ctrl+Shift+N | New window |
| Ctrl+Tab / Ctrl+Shift+Tab | Next / previous tab |
| Ctrl+Shift+C / Ctrl+Shift+V | Copy / paste |
| Ctrl+C | Interrupt the foreground job |
| Ctrl+Shift+F | Find in scrollback |
| Ctrl+= / Ctrl+- / Ctrl+0 | Zoom in / out / reset |

The Objective-C window uses GNUstep and LumenKit. Each tab uses `forkpty` and libvterm, with 10,000 lines of scrollback. Search works within individual rows. Inline graphics, bidirectional shaping and clickable OSC 8 links are unsupported.

## Verification

Run `./lumen terminal-test` to build the desktop, start the application on isolated native Wayland, check the theme and global menu, execute shell commands, and verify PTY resizing. Then run the engine and AppKit tests using the built image.

```sh
podman run --rm --init --network none -v "$PWD:/src:ro" localhost/lumen-desktop bash /src/terminal/tests/run_tests.sh
```

The session and view components use LGPL-2.1-or-later. The application UI uses GPL-2.0-or-later. See each source file for its SPDX identifier.
