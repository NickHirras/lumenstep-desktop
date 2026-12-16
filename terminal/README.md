# Lumen Terminal

Choose **All Apps → Terminal** in LumenStep or run `./lumen terminal` from the checkout. The desktop and developer metapackages both include `lumenstep-terminal`. Terminal runs a real interactive shell in a pseudo-terminal for each tab.

[![An interactive shell in Terminal on native Wayland](../docs/screenshots/terminal.png)](../docs/screenshots/terminal.png)

## Where commands run

**All Apps → Terminal** uses your normal account shell, home directory, devices and permissions in the installed desktop. New tabs and windows use the same environment. Run `pwd`, `id` and `echo "$HOME"` to check the current context. Normal authorization rules apply, including for `sudo` where configured. Each tab’s status dot is green while a session is running, turns red while a foreground process runs with elevated privileges (such as `sudo`, `su`, `doas`, `pkexec`, or `run0`), and turns gray after the shell exits. Save work before logging out.

Nested development sessions and the optional Preview login use isolated homes. The nested personal directory maps to `~/LumenStep/` on the host.

## Font and zoom

The Terminal package includes JetBrainsMono Nerd Font Mono in regular, bold, italic and bold italic. Choose a monospace font and a base size in **System Settings → Typography**, then restart Terminal. Ctrl+0 restores that size. The preview and installed sessions have separate preferences. The isolated standalone build can fall back to a system monospace font. Nerd Font icons need a matching application configuration. Terminal draws a fixed grid and does not shape programming ligatures.

Hold a key to repeat it. Adjust the delay and rate in **System Settings → Input Devices → Keyboard** in the installed session.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| Ctrl+Shift+T / Ctrl+Shift+W | Open / close a tab |
| Ctrl+Shift+N | New window |
| Ctrl+Tab / Ctrl+Shift+Tab | Next / previous tab |
| Shift+Click | Move the nearest edge of a selection to the clicked character |
| Shift+Left / Right | Extend or shrink selection by character |
| Shift+Up / Down | Extend or shrink selection by row into scrollback |
| Escape | Dismiss selection |
| Ctrl+Shift+C / Ctrl+Shift+V | Copy / paste (also Ctrl+Insert / Shift+Insert, middle-click, or right-click) |
| Ctrl+C | Interrupt the foreground job |
| Ctrl+Click | Open a visible HTTP or HTTPS URL in your default browser, including wrapped links in scrollback |
| Ctrl+Shift+F | Find in scrollback |
| Ctrl+= / Ctrl+- / Ctrl+0 | Zoom in / out / reset |

After a mouse drag or Shift+Click, Shift+Arrow adjusts the edge you just moved. With no selection, keyboard selection starts at the shell cursor, or at the same column on the bottom visible row when scrolled back. It copies displayed text without moving the shell cursor. Copying briefly flashes the highlight and keeps the selection. Typing or pasting dismisses a mouse or keyboard selection and goes to the running program. Escape only dismisses the selection. Scrolling keeps it. Applications using the alternate screen, such as Neovim, receive Shift+Arrow directly.

The Objective-C window uses GNUstep and LumenKit. Each tab uses `forkpty` and libvterm, with 10,000 lines of scrollback. Search works within individual rows. The Find bar shows the current match and total across the screen and scrollback, or “No matches”. Inline graphics, bidirectional shaping and clickable OSC 8 links are unsupported.

## Verification

Run `./lumen terminal-test` to build the desktop, start the application on isolated native Wayland, check the theme and global menu, execute shell commands, and verify PTY resizing. The test registers a temporary HTTPS handler to verify that only Ctrl+Click opens a sample link. Then run the engine and AppKit tests using the built image.

```sh
podman run --rm --init --network none -v "$PWD:/src:ro" localhost/lumen-desktop bash /src/terminal/tests/run_tests.sh
```

The session and view components use LGPL-2.1-or-later. The application UI uses GPL-2.0-or-later. See each source file for its SPDX identifier.
