# Lumen Terminal

Choose **All Apps → Terminal** in LumenStep or run `./lumen terminal` from the checkout. The desktop and developer metapackages both include `lumenstep-terminal`. Terminal runs a real interactive shell in a pseudo-terminal for each pane.

[![An interactive shell in Terminal on native Wayland](../docs/screenshots/terminal.png)](../docs/screenshots/terminal.png)

Terminal features the unified 48-unit header with stationary width-responsive window tools (**Split Right**, **Find**, **More Actions `⋯`**, and a conditional zoom badge shown only away from 100%), an adaptive horizontal tab strip powered by `LMTabScrollView`, `LMTabCloseButton`, and `LMPillMark` that promotes to a dedicated full-width row when tabs outgrow the header, semantic `LTTool` tint/compression, drag-to-reorder and drag-to-detach tabs, a velocity-preserving `LMDisclosure` Find bar, `Alt+Arrow` split-pane focus springs, and an `LTManager` utility window with `LMLoadingIndicator` and `LMReview`.

## Where commands run

**All Apps → Terminal** uses your normal account shell, home directory, devices and permissions in the installed desktop. New tabs and windows use the same environment. Run `pwd`, `id` and `echo "$HOME"` to check the current context. Normal authorization rules apply, including for `sudo` where configured. A green dot marks a running local shell. An accent globe and hostname (or `user@host` when the login user differs from your local account) mark an interactive SSH or managed remote session. A red square and **Elevated** identify a foreground process with elevated privileges (such as `sudo`, `su`, `doas`, `pkexec`, or `run0`). A box and a name mark a program in a [container](#containers). An open circle and **Exited** mark a finished shell. Save work before logging out.

Nested development sessions and the optional Preview login use isolated homes. The nested personal directory maps to `~/LumenStep/` on the host.

Console desktop entries (`Terminal=true`, such as `btop++`) launch in Lumen Terminal out of the box through `xdg-terminal-exec` and `lumenstep-xdg-terminals.list` (configurable under **System Settings → Default Apps → Terminal**). From the command line, run `lumen-terminal [--working-directory=<dir>] [-T <title>] [--hold] -e <command> [<arg>...]` (or `-- <command> [<arg>...]`) to open a dedicated direct-PTY command window without altering your saved session workspace; a command exiting with status `0` closes its tab automatically unless `--hold` is passed, while non-zero exits stay open so errors remain readable. `lumen-terminal --show-tty /dev/pts/N` starts Terminal as usual and then shows the pane that has that terminal, if there is one.

## Keep a session running

Closing a tab, pane or window—or quitting Terminal—keeps resumable local and remote sessions running quietly in the background by default, without a blocking prompt. The shell, its working directory, variables and programs stay alive. Closing the Terminal window or quitting parks your open tabs, split panes and zoom level and reattaches surviving local shells automatically when you reopen Terminal. Explicitly closing an individual tab (**Ctrl+Shift+W** or tab `×`) or pane (**Ctrl+Shift+X**) retires it from the window while keeping its shell alive in the background; **Ctrl+Shift+R** brings back the last detached local session. **Sessions → Running Sessions** lists the available sessions, their age, foreground command, folder and a preview. Select a session to rename or resume it. **Bring Here** focuses an open pane or transfers the session from another client. The previous client disconnects when a session moves.

In **Running Sessions**, **Always keep sessions running when closing** is enabled by default. Uncheck it if you prefer a confirmation prompt (**Keep Running** or **End Session**) whenever closing a running shell. Type `exit` at the shell prompt to finish a session, or use **End Session** in Running Sessions to stop a background session and discard its output. Detached programs still consume resources and retain access to your files and account. Non-resumable shells—such as password changes from Settings or a fallback shell without a session server—still ask before closing because closing ends their running programs.

**Show in Terminal** in Activity Monitor goes from a process to the tab and pane it runs in. If that session is detached, it opens in a new tab, and Terminal starts first when it is closed. This reaches local panes. For a pane that shows another computer, it reaches the connection but not the programs over there. A process inside your own tmux or screen, in another terminal app or without a terminal has no tab to show. When several Terminal processes run, only the panes of the one that [answers for the app](#ask-assistant) can come forward, and a session that another one shows stays there. Showing a tab reads no output and types nothing.

If the Terminal app crashes, reopen it. Terminal checks for surviving local shells and restores the windows, tabs, pane sizes and focus from its most recent snapshot. It skips exited shells and sessions already in use elsewhere. A private directory under `$XDG_RUNTIME_DIR` holds the recovery layout. Terminal keeps up to 10,000 lines of session history in memory. Local reattachment restores earlier scrollback as plain text. No shell commands or terminal output are written to layout files.

For local foreground jobs lasting at least ten seconds, Terminal marks a background tab **Finished** when the shell gets control again. It also requests a desktop notification, including for a job left running in the background after closing a tab or window. Delivery depends on the desktop notification service. This detects a return to the prompt and cannot tell whether the command succeeded.

When you [reopen apps at login](../login/README.md#reopen-apps-at-login), Terminal checks for detached local sessions and reconnects to those that survived. Other panes open fresh local shells in their last available folders. Remote panes start locally at home. Terminal does not replay commands or enable lingering for you.

Logging out, restarting or shutting down never pauses for running commands in Terminal. By default, when a local Terminal pane is running a foreground command, the Restart, Shut Down or Log Out confirmation lists it inline with a **Show** button that cancels and jumps straight to that tab while keeping the primary action one click away; turn off **Show running Terminal commands when leaving** in **System Settings → Sign-In & Lock Screen** to omit it. Terminal saves only its private layout so your tabs, splits and local folders can reopen if session restore is enabled; restarting or shutting down ends running processes, and detached jobs can still end at logout under the host’s policy.

### Tabs, panes and saved workspaces

New tabs open after the current tab. The number in a tab stays with it when you drag it into a new position. When 1–4 tabs fit comfortably at default width, tabs share the 48-unit window header with the trailing **Split Right**, **Find** and **⋯** controls; those tools stay stationary across tab counts and progressively fold into **⋯** only as the window itself narrows. Opening more tabs (or narrowing the window) animates the tab strip smoothly onto its own full-width row below the header while restoring the **Terminal** title. Tabs shrink down to 108 units with middle-truncated labels that keep both tab numbers and trailing folders visible, then scroll horizontally via mouse wheel, touchpad pan or drag-edge auto-scrolling with soft edge fades. Each tab uses a subordinate muted close `×` separated by 12 units from the tonal **New Tab (`+`)** and **All Tabs** actions; **All Tabs** morphs into a count pill (such as **12 ▾**) when overflowing so every tab stays reachable. **Zoom** shows as a clickable percentage pill only when away from 100%; zoom and split actions also live in the **⋯** menu and **Sessions**. **Tabs → Search Tabs…** filters by number or title. Use the arrow keys to step through matches, Return to switch or Escape to go back. Drag a tab vertically outside the strip (or use **Move Tab to New Window** from the tab context menu or **Tabs** menu) to detach it with its running shells and splits when the window has at least two tabs.

Use **Sessions → Split Right** or **Split Below** to divide the focused pane. Drag a divider to resize, click a pane to focus it, or use **Next Pane**. At compact sizes, a split that no longer fits shows its focused branch. **Next Pane** still reaches every shell. Widen the window to see both branches again. Each new local tab or split starts in the active local shell’s folder when available.

**Save Workspace** remembers a named layout of all windows, tabs, splits, zoom levels and local folders. **Open Workspace** creates new windows with fresh shells. It never replays commands or connects to a remote computer. Remote panes open locally in your home folder. Remove a layout from the same dialog without affecting running shells.

### Another computer

In **Running Sessions**, enter a trusted SSH alias or `user@host` and choose **Connect**. To use a nonstandard port, define an alias in your SSH configuration. Session discovery and management need a known host key, noninteractive SSH authentication and a compatible tmux on the host. **New SSH Session** starts a persistent shell there. Closing its tab or window disconnects quietly and leaves the remote session running (or prompts to **Disconnect** if **Always keep sessions running when closing** is unchecked). To resume from another computer, connect to that same account and select the session. The host must stay online. Use **This Computer** to switch back.

Terminal uses a dedicated tmux server named `lumenstep-terminal` and skips personal tmux configuration. The tab bar, shortcuts and split panes belong to Terminal. An ordinary `ssh` command inside a local tab still runs on that tab’s host; Terminal detects interactive foreground `ssh` destinations, replaces the running dot with the globe mark, suppresses the misleading local `ssh — <folder>` fallback, and shows `host` (or `user@host` when `user` differs from the local account). When the remote shell reports its folder with `OSC 7`—as LumenStep hosts do automatically over interactive SSH Bash logins—or emits an explicit title, the tab and window title show that remote location (stripping redundant `[user@]host:` prefixes when they match the tab label) and revert when `ssh` exits or is suspended. **Tabs → Search Tabs…** (**Ctrl+Shift+L**) filters the tab strip by remote host as well as number and title. Use **New SSH Session** to put the persistent shell on the remote machine itself; its tab shows the same globe mark alongside the remote tmux title. Terminal never starts an SSH server or opens a listening network port.

Terminal disables timing-based paste detection on its dedicated tmux server when creating or attaching a session. Rapid arrow presses follow the active pane’s cursor mode. Explicit bracketed paste still works.

### Containers

When the program in front in a tab runs in a Podman container, the tab shows a box in place of the green dot and the container’s name after the tab’s number, as in `2 web · bash — ~/project`. A screen reader says “in container web”. It does not matter how you got there: `podman run -it`, `podman exec -it` or a tool that uses them, such as Toolbox. The name goes away when the program ends or you put it in the background. A program with elevated privileges keeps the red square, and the tab names both. Terminal looks when the program in front changes. While a program stays, it looks again at most once a second, and only if it prints something or Podman has yet to connect. It starts nothing for this.

**Terminal → New Tab in Container** lists your running containers. The same list is in the menu of a tab and of the **+** button, by right-click or Shift+F10. Choose one to open a shell in it, in a tab named after it. The container keeps running when that shell ends. The session is a persistent one like any other: closing the tab leaves it in **Running Sessions**, and **Restart Shell** opens the same container again. Once Terminal itself has been restarted, that button and saved workspaces open an ordinary shell instead. If the container has stopped in the meantime, the tab says so.

Terminal asks Podman for the list when you look at the menu, waits a few seconds at most and says when there is no answer. Without Podman the command is not there.

Terminal does not recognize Docker, the containers of another account such as those started with `sudo podman`, or containers on another computer. A container started in the background has no tab until you open one.

### Logout and restart

In an installed session, **Sessions → Keep Sessions After Logout** offers to keep them, which turns on systemd user lingering. This affects the entire account. User services may start at boot and remain active after logout. The option launches the next local session server in a systemd user scope. End existing sessions first for a new server to take effect. Turning off the preference leaves the account setting intact so other services can continue. Use `loginctl disable-linger` only if you also want to disable lingering for the account.

Session survival depends on the host’s login policy. Graphical apps can lose their display and older shells may retain stale desktop environment variables after sign-in. Preview and nested test sessions end when their sandbox is destroyed. Restarting the host ends running processes. Save a workspace to reopen its layout after a restart.

## Font and zoom

Terminal draws solid light and heavy box borders, intersections and rounded corners to the edges of each cell so adjacent lines meet even with extra line spacing. Block elements, such as halves, eighths, quadrants and shades, fill their exact part of the cell, so pictures and charts have no seams. Copying a border or a picture preserves the original Unicode text.

The Terminal package includes GeistMono Nerd Font Mono in regular, bold, italic and bold italic. Choose a monospace font and a base size in **System Settings → Fonts & Text Size**, then restart Terminal. Ctrl+0 restores that size. Ctrl+scroll and pinch on a terminal pane change the font size for all panes in the window; Ctrl+scroll is used for zoom even when a running program requests mouse events. The preview and installed sessions have separate preferences. The isolated standalone build can fall back to a system monospace font. Nerd Font icons need a matching application configuration. Terminal draws a fixed grid and does not shape programming ligatures.

Hold a key to repeat it. Adjust the delay and rate in **System Settings → Input Devices → Keyboard** in the installed session.

## Find, copy and paste

Drop a single local file into a local pane to paste its quoted path into the running program. Terminal does not append Return or read the file. In [Lumen chat](../docs/console.md#attach-a-document-or-screenshot), dropping a supported file opens the path prompt for local review. Remote panes reject file drops.

**Ctrl+Shift+F** searches the focused pane. Return and Shift+Return step through matches. Clear the search or press Escape to return to the old scroll position. Search works within individual rows.

Drag across a soft wrap and use Shift+arrows to adjust the moving edge. Shift+click keeps the original anchor. Copy preserves the range and pulses it once. Reduced motion shows a stationary check. A right-click offers commands for the selection. Middle-click never substitutes the clipboard for PRIMARY, which the native Wayland pasteboard does not yet provide.

**Ctrl+Shift+V** sends pasted text—including tabs and multiple lines—directly to the running program with bracketed paste, never adding Return, while rejecting embedded escape and other unsafe control bytes. Enable **Edit → Confirm Multiline Paste** (also available in the **⋯** actions menu) if you want a review sheet before pasting line breaks. In that sheet, **Paste** (**Return**) sends the frozen text to the original live pane, **Always Paste** turns the prompt back off, and **Cancel** (**Escape**) aborts; split tabs keep the destination pane highlighted while sibling panes dim. Pasted line breaks can run commands immediately in programs that do not enable bracketed paste.

Paste keeps the spaces at the start of the text. Ubuntu’s default Bash settings (`HISTCONTROL=ignoreboth` in `~/.bashrc`) leave a command that starts with a space out of the history, so an indented command copied from a page runs but does not return with **Up**. Remove the spaces before pressing Return, or set `HISTCONTROL=ignoredups` to record such commands too.

To paste a copied image into Claude Code, Antigravity or another program that reads images from the clipboard, use the same **Paste** command. A terminal can only carry text, so Terminal sends the program **Ctrl+V** and the program reads the image itself. Pressing **Ctrl+V** directly does the same. Text takes priority when the clipboard holds both. At a shell prompt, and in a remote session that cannot reach this clipboard, Terminal explains why nothing was pasted.

## Ask Assistant

**Sessions → Ask Assistant About Recent Output…** (**Ctrl+Shift+A**) opens a new Assistant conversation with the last 60 lines of the focused pane in the message box. Nothing is sent until you choose **Send**, so read and edit the text first. Terminal removes common credentials, including bearer tokens, API keys, `PASSWORD=` values, logins in URLs and private keys. It cannot recognize every secret. The command is unavailable while the pane hides what you type.

With Desktop MCP enabled, an assistant can also list your panes, read their recent output and type a command at an idle prompt. The [bridge](LTBridge.h) follows these rules:

- **A staged command never runs by itself.** Terminal accepts one printable line of up to 1,024 bytes and adds no Return. Line breaks, control characters and invisible characters are refused. The pane comes forward and ignores Return for 0.7 seconds, in case you were typing elsewhere. Press Return to run the command, edit it, or press **Ctrl+C** to discard it.
- **Commands are staged only at a shell prompt that shows what you type.** Terminal refuses while another program is running, because a single key could answer its question. It types the first character and continues only if that character appears. This catches `stty -echo` and vi command mode, which look like a normal prompt from outside.
- **Hidden input closes the pane to the assistant.** At a password prompt, reading and staging are both refused. The same applies to any program that turns echo off, including full-screen programs and `ssh`, and to remote sessions, whose terminals cannot be checked from here.
- **Voice Dictation stops at a password prompt.** Terminal answers for the pane that has the keyboard: echo is off and nothing on this side draws the text, or a line that came over SSH or tmux asks for a password at the cursor. Shells, editors and other full-screen programs can still be dictated into.
- **A locked screen closes everything.** Credential folders stay blocked, and in Safe Mode the pane's folder must be attached to the conversation.

Terminal answers on the session bus as `org.lumenstep.terminal`. In an installed session `LumenMenus.bundle` exports it. Elsewhere Terminal does so itself. When several Terminal processes run, such as one started with `-e`, only the one that owns the name answers. The exit status of a command inside a running shell is unknown. `last_exit_code` is set only after a command window has finished.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| Ctrl+Shift+T / Ctrl+Shift+W | Open / close a tab |
| Ctrl+Shift+N | New window |
| Ctrl+Shift+M / Ctrl+Shift+R | Running Sessions / resume last detached local session |
| Ctrl+Shift+D / Ctrl+Shift+E | Split right / below |
| Alt+Arrow / Ctrl+Shift+P / Ctrl+Shift+X | Focus adjacent pane / next pane / close pane |
| Ctrl+Shift+S / Ctrl+Shift+O | Save / open workspace |
| Ctrl+Shift+A | Ask Assistant about the recent output |
| Ctrl+Tab / Ctrl+Shift+Tab | Next / previous tab |
| Ctrl+Shift+L | Search tabs |
| Ctrl+Shift+Page Up / Page Down | Move tab left / right |
| Alt+1…9 | Switch by position, with 9 selecting the last tab when there are more than nine |
| Shift+Click | Move the active end to the clicked character |
| Shift+Return | Insert a new line in the [Lumen console](../docs/console.md) in local persistent tabs. Applications that do not request extended keys receive ordinary Return. |
| Ctrl+Shift+Left / Right | Extend an active local selection by word |
| Shift+Left / Right | Extend or shrink an active selection by character |
| Shift+Up / Down | Extend or shrink an active selection by row into scrollback |
| Shift+PgUp / PgDn | Scroll scrollback by page (Shift+Home / End jumps to top / bottom) |
| Escape | Dismiss selection |
| Ctrl+Shift+C / Ctrl+Shift+V | Copy / paste (also Ctrl+Insert / Shift+Insert or the context menu) |
| Ctrl+C | Interrupt the foreground job |
| Ctrl+Click | Open a visible HTTP or HTTPS URL in your default browser, including links that continue over several full rows, on the screen and in scrollback |
| Ctrl+Shift+F | Find in scrollback |
| Ctrl+= / Ctrl+- / Ctrl+0 | Zoom in / out / reset |

After a mouse drag or Shift+Click, Shift+Arrow adjusts the edge you just moved. With no selection, Shift+Arrow is forwarded directly to the running program (including primary-screen TUI apps). Typing or pasting dismisses a selection and goes to the running program. Escape only dismisses the selection. Scrolling keeps it. When a TUI app enables mouse reporting, clicks and wheel scrolling go to the app; hold Shift to bypass back to native selection and scrollback.

The Objective-C window uses GNUstep and LumenKit. Each pane uses `forkpty` and libvterm, with 10,000 lines of scrollback. The Find bar shows the current match and total across the screen and scrollback, or “No matches”. Inline graphics, bidirectional shaping and clickable OSC 8 links are unsupported.

**System Settings → Appearance → Terminal colors** lets you follow your Folio, always use its light or dark variant, or choose **Classic Terminal**. Classic also applies when there is no active Folio. Changes apply to open panes and scrollback while commands continue running. Applications can still set explicit RGB colors.

## Verification

Run `./lumen terminal-test` to build the desktop, start the application on isolated native Wayland, check the theme and global menu, execute shell commands, and verify PTY resizing. The test registers a temporary HTTPS handler to verify that only Ctrl+Click opens a sample link. It kills the GUI with two tabs and nested panes, checks that the same shell processes and variables return, closes and resumes an individual tab, cleanly closes and reopens the Terminal window to verify open tabs and splits return automatically, and opens a saved layout with fresh shells. Run the engine, AppKit and session tests using the built image. They also cover fractional scroll input, directional selection, compact pane cycling, tab moves, review cancellation, stale targets and the exact bracketed bytes a program receives through tmux.

```sh
podman run --rm --init --network none -v "$PWD:/src:ro" localhost/lumen-desktop bash /src/terminal/tests/run_tests.sh
```

Run `python3 -B -m unittest desktop/test_terminal_mcp.py` for the assistant's redaction, command and folder rules. After building `build/terminal/LumenTerminal.app` and `build/Lumen.theme`, run `bash terminal/tests/run_wayland_test.sh`. It drives the bridge over a private session bus in headless Wayland. It checks that a staged command waits for Return and that a password prompt and a locked session refuse access, then hands output to a mock Assistant socket. `terminal/tests/test_show_tty.py` runs beside it for **Show in Terminal**: open, split and detached panes, other programs' terminals, malformed requests, `--show-tty` at launch, and which pane then has the keyboard. `terminal/tests/test_containers.py` covers [containers](#containers) with stand-ins for Podman (`kit/container-link-stand-in.c`, and a script that `LUMEN_TERMINAL_PODMAN` names in place of `/usr/bin/podman`): what a tab says and when it stops, the list with containers, without, with hostile names, late, failing and never answering, that nothing is asked while someone types, and a container that does not open. `terminal/tests/test_remote.py` covers remote SSH tab context with a compiled stand-in `ssh` binary: `host` vs. `user@host` labels, `OSC 7` remote folder updates, redundant `OSC 0` prefix deduplication, suspend/resume/exit revert, stale `OSC 7` isolation across hosts, non-TTY and `-N` suppression, and Light/Dark/Search Tabs captures. The engine and session tests above run all three too, without the keyboard. `LUMEN_TEST_PARTS=containers` or `LUMEN_TEST_PARTS=remote` runs one of them. Never point them at the host’s Podman or SSH. Captures go to `build/terminal-bridge-test/`.

To include the SSH reconnect check, add `openssh-server` to a disposable test image and pass `-e LUMEN_TEST_STORE_SSH=1` with `--network none`. The test uses loopback, an ephemeral account and throwaway keys.

`LUMEN_TEST_PARTS=folio bash terminal/tests/run_wayland_test.sh` opens Terminal with a sample light palette, splits the pane, selects by pointer, switches to a dark palette while both shells run, copies the same selection by keyboard, searches the output, and restores Classic. It also changes the palette while reading scrollback and saves captures in `build/terminal-bridge-test/folio-app/`.

The session and view components use LGPL-2.1-or-later. The application UI uses GPL-2.0-or-later. See each source file for its SPDX identifier.
