# Lumen Terminal

Choose **All Apps → Terminal** in LumenStep or run `./lumen terminal` from the checkout. The desktop and developer metapackages both include `lumenstep-terminal`. Terminal runs a real interactive shell in a pseudo-terminal for each pane.

[![An interactive shell in Terminal on native Wayland](../docs/screenshots/terminal.png)](../docs/screenshots/terminal.png)

## Where commands run

**All Apps → Terminal** uses your normal account shell, home directory, devices and permissions in the installed desktop. New tabs and windows use the same environment. Run `pwd`, `id` and `echo "$HOME"` to check the current context. Normal authorization rules apply, including for `sudo` where configured. Each tab’s status dot is green while a session is running, turns red while a foreground process runs with elevated privileges (such as `sudo`, `su`, `doas`, `pkexec`, or `run0`), and turns gray after the shell exits. Save work before logging out.

Nested development sessions and the optional Preview login use isolated homes. The nested personal directory maps to `~/LumenStep/` on the host.

## Keep a session running

Close a tab, pane or window and choose **Keep Running**. The shell, its working directory, variables and programs stay alive. **Ctrl+Shift+R** brings back the last detached local session. **Sessions → Running Sessions** lists the available sessions, their age, foreground command, folder and a preview. Select a session to rename or resume it. **Bring Here** focuses an open pane or transfers the session from another client. The previous client disconnects when a session moves.

Select **Always keep sessions running when closing** to skip the prompt. Clear the same checkbox in Running Sessions to ask again. Type `exit` at the shell prompt to finish a session, or use **End Session** to stop a background session and discard its output. Detached programs still consume resources and retain access to your files and account. Password changes from Settings use a separate, temporary terminal and cannot be resumed.

If the Terminal app crashes, reopen it. Terminal checks for surviving local shells and restores the windows, tabs, pane sizes and focus from its most recent snapshot. It skips exited shells and sessions already in use elsewhere. A private directory under `$XDG_RUNTIME_DIR` holds the recovery layout. Terminal keeps up to 10,000 lines of session history in memory. Local reattachment restores earlier scrollback as plain text. No shell commands or terminal output are written to layout files.

For local foreground jobs lasting at least ten seconds, Terminal marks a background tab **Finished** when the shell gets control again. It also requests a desktop notification, including for a job left running with **Keep Running**. Delivery depends on the desktop notification service. This detects a return to the prompt and cannot tell whether the command succeeded.

When you [reopen apps at login](../login/README.md#reopen-apps-at-login), Terminal checks for detached local sessions and reconnects to those that survived. Other panes open fresh local shells in their last available folders. Remote panes start locally at home. Terminal does not replay commands or enable lingering for you.

### Panes and saved workspaces

Use **Sessions → Split Right** or **Split Below** to divide the focused pane. Drag a divider to resize, click a pane to focus it, or use **Next Pane**. Each new local tab or split starts in the active local shell’s folder when available.

**Save Workspace** remembers a named layout of all windows, tabs, splits, zoom levels and local folders. **Open Workspace** creates new windows with fresh shells. It never replays commands or connects to a remote computer. Remote panes open locally in your home folder. Remove a layout from the same dialog without affecting running shells.

### Another computer

In **Running Sessions**, enter a trusted SSH alias or `user@host` and choose **Connect**. To use a nonstandard port, define an alias in your SSH configuration. Session discovery and management need a known host key, noninteractive SSH authentication and a compatible tmux on the host. **New SSH Session** starts a persistent shell there. Choose **Disconnect** to leave it running. To resume from another computer, connect to that same account and select the session. The host must stay online. Use **This Computer** to switch back.

Terminal uses a dedicated tmux server named `lumenstep-terminal` and skips personal tmux configuration. The tab bar, shortcuts and split panes belong to Terminal. An ordinary `ssh` command inside a local tab still runs on that tab’s host. Use **New SSH Session** to put the persistent shell on the remote machine itself. Terminal never starts an SSH server or opens a listening network port.

### Logout and restart

In an installed session, **Sessions → Keep Sessions After Logout** offers to enable systemd user lingering. This affects the entire account. User services may start at boot and remain active after logout. The option launches the next local session server in a systemd user scope. End existing sessions first for a new server to take effect. Turning off the preference leaves the account setting intact so other services can continue. Use `loginctl disable-linger` only if you also want to disable lingering for the account.

Session survival depends on the host’s login policy. Graphical apps can lose their display and older shells may retain stale desktop environment variables after sign-in. Preview and nested test sessions end when their sandbox is destroyed. Restarting the host ends running processes. Save a workspace to reopen its layout after a restart.

## Font and zoom

The Terminal package includes JetBrainsMono Nerd Font Mono in regular, bold, italic and bold italic. Choose a monospace font and a base size in **System Settings → Fonts & Text Size**, then restart Terminal. Ctrl+0 restores that size. The preview and installed sessions have separate preferences. The isolated standalone build can fall back to a system monospace font. Nerd Font icons need a matching application configuration. Terminal draws a fixed grid and does not shape programming ligatures.

Hold a key to repeat it. Adjust the delay and rate in **System Settings → Input Devices → Keyboard** in the installed session.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| Ctrl+Shift+T / Ctrl+Shift+W | Open / close a tab |
| Ctrl+Shift+N | New window |
| Ctrl+Shift+M / Ctrl+Shift+R | Running Sessions / resume last detached local session |
| Ctrl+Shift+D / Ctrl+Shift+E | Split right / below |
| Ctrl+Shift+P / Ctrl+Shift+X | Next pane / close pane |
| Ctrl+Shift+S / Ctrl+Shift+O | Save / open workspace |
| Ctrl+Tab / Ctrl+Shift+Tab | Next / previous tab |
| Shift+Click | Move the nearest edge of a selection to the clicked character |
| Shift+Left / Right | Extend or shrink an active selection by character |
| Shift+Up / Down | Extend or shrink an active selection by row into scrollback |
| Shift+PgUp / PgDn | Scroll scrollback by page (Shift+Home / End jumps to top / bottom) |
| Escape | Dismiss selection |
| Ctrl+Shift+C / Ctrl+Shift+V | Copy / paste (also Ctrl+Insert / Shift+Insert, middle-click, or right-click) |
| Ctrl+C | Interrupt the foreground job |
| Ctrl+Click | Open a visible HTTP or HTTPS URL in your default browser, including wrapped links in scrollback |
| Ctrl+Shift+F | Find in scrollback |
| Ctrl+= / Ctrl+- / Ctrl+0 | Zoom in / out / reset |

After a mouse drag or Shift+Click, Shift+Arrow adjusts the edge you just moved. With no selection, Shift+Arrow is forwarded directly to the running program (including primary-screen TUI apps). Copying briefly flashes the highlight and keeps the selection. Typing or pasting dismisses a selection and goes to the running program. Escape only dismisses the selection. Scrolling keeps it. When a TUI app enables mouse reporting, clicks and wheel scrolling go to the app; hold Shift to bypass back to native selection and scrollback.

The Objective-C window uses GNUstep and LumenKit. Each pane uses `forkpty` and libvterm, with 10,000 lines of scrollback. Search works within individual rows. The Find bar shows the current match and total across the screen and scrollback, or “No matches”. Inline graphics, bidirectional shaping and clickable OSC 8 links are unsupported.

## Verification

Run `./lumen terminal-test` to build the desktop, start the application on isolated native Wayland, check the theme and global menu, execute shell commands, and verify PTY resizing. The test registers a temporary HTTPS handler to verify that only Ctrl+Click opens a sample link. It kills the GUI with two tabs and nested panes, checks that the same shell processes and variables return, then closes and resumes a tab and opens a saved layout with fresh shells. Run the engine, AppKit and session tests using the built image.

```sh
podman run --rm --init --network none -v "$PWD:/src:ro" localhost/lumen-desktop bash /src/terminal/tests/run_tests.sh
```

To include the SSH reconnect check, add `openssh-server` to a disposable test image and pass `-e LUMEN_TEST_STORE_SSH=1` with `--network none`. The test uses loopback, an ephemeral account and throwaway keys.

The session and view components use LGPL-2.1-or-later. The application UI uses GPL-2.0-or-later. See each source file for its SPDX identifier.
