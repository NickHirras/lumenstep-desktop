# Lumen Terminal

Choose **Applications → Terminal** in LumenStep or run `./lumen terminal` from the checkout. The desktop and developer metapackages both include `lumenstep-terminal`. Terminal runs a real interactive shell in a pseudo-terminal for each tab.

[![An interactive shell in Terminal on native Wayland](../docs/screenshots/terminal.png)](../docs/screenshots/terminal.png)

## Where commands run

**Applications → Terminal** uses your normal account shell, home directory, devices and permissions in the installed desktop. New tabs and windows use the same environment. Run `pwd`, `id` and `echo "$HOME"` to check the current context. Normal authorization rules apply, including for `sudo` where configured. Save work before logging out.

Nested development sessions and the optional Preview login use isolated homes. The nested personal directory maps to `~/LumenStep/` on the host.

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
