# Lumen in Terminal

Open Terminal and type `lumen`. Press **/** to explore commands. Type part of a name or description, choose with ↑ and ↓, and press Tab to fill it in. A click also fills the prompt. After listing windows, jobs, settings, apps or developer tasks, press Tab at an empty prompt to choose an action for a result. Return runs the command. Use single or double quotes around names containing spaces. Press Escape to leave a list, cancel a review or stop watching. Page Up and Page Down scroll the transcript. Use Ctrl+D on an empty prompt or `/quit` to exit.

In a 256-color terminal the wordmark and prompt light up briefly on launch. The prompt also responds when commands return. Wide windows show a pixel landscape and two columns of clickable shortcuts. For a still display, turn on **Reduce motion** in System Settings or start with `LUMEN_REDUCED_MOTION=1 lumen`. Use `NO_COLOR=1 lumen` for monochrome output. Selection stays visible with either setting.

From a checkout, run `./lumen console`. Its local tools work on a TTY or in another desktop. Live commands need the corresponding LumenStep shell running on this Wayland display. Try `./lumen desktop` for a disposable preview, open Terminal inside it and run `lumen`.

## Try a scene

Arrange one Editor window and one Terminal window on your desk. Run these commands in Lumen.

```text
/windows
/windows tile @Editor left
/windows tile @Terminal right
/scene save Writing
```

Move a window or change appearance. Use `/scene Writing` to review the changes, then **y** to apply. If a target changes while the review is open, preview again. Use `/undo` to reverse the last scene in this session. Later changes to appearance, quiet mode and window placement are preserved.

Scenes remember the current workspace name, eligible window positions and tiles, appearance mode and untimed Do Not Disturb. In the current session Lumen remembers each window separately, even when two Editor windows have the same title. If you close a window, its replacement stays where you put it. Layouts for apps with multiple windows stay in memory. After a new login or shell restart, only layouts saved for unique app IDs can be restored, with a single matching window open. A compositor reconnect invalidates the previous window bindings, reviews and undo. Scenes store no document names, commands or screenshots and never restart programs. Use `/scene show Writing` to inspect the saved layout and `/scene remove Writing` to forget it. The scene library is in `$XDG_CONFIG_HOME/lumenstep/scenes.json` (normally under `~/.config`).

## Reuse a sequence

```text
/record Morning
/quiet 30m
/open Calendar
/open Mail
/record stop
/run Morning
```

Actions happen as you record them. Look for a recorded step number. Lumen keeps up to 32 successful app launches, named workspace switches, output audio, quiet, theme and settings actions. Recording excludes typing, passwords, prompts, file contents, capture, developer commands and transient window IDs. Use `/record cancel` to discard the recording. Completed actions remain in effect. Review the steps before replaying. A failure stops the sequence and reports how far it got. Workflows are JSON lists of arguments in `$XDG_CONFIG_HOME/lumenstep/workflows/`. Use `/workflow list`, `/workflow show Morning` or `/workflow rename Morning Weekday` to manage recordings. Renaming preserves the steps and refuses to replace an existing name. `/workflow remove Weekday` shows the steps before removing the file. Escape keeps the recording. An edited or replaced recording needs a fresh review. From the shell use `lumen workflow remove Weekday --dry-run` first. Omitting `--dry-run` removes it immediately.

## Use your shell

Drop the slash and prefix the command with `lumen`. Use `lumen help` or `lumen help COMMAND` for syntax. Bash completion is included for systems using bash-completion.

```sh
lumen windows --json
lumen workspace create Research
lumen scene apply Writing --dry-run
lumen run Morning --dry-run
lumen events jobs --json
```

The last command prints an initial snapshot and changed snapshots, sampling once per second until Ctrl+C. Short events between samples can be missed. Use `lumen watch TOPIC` or `/watch jobs` to follow activity. A direct CLI invocation of `scene apply` or `run` applies changes without interactive review. Commands return zero on success. Invalid usage, unavailable services and interrupted commands return nonzero. Check the `skipped` list for partial scene results. For audio and power changes a successful request means the service has accepted work. Query again to see the current value.

| Task | Examples |
| --- | --- |
| Open an app, folder or document location | `lumen apps music`, `lumen open Editor Terminal`, `lumen files ./notes.md` |
| Move a particular window | `lumen windows move @12 Research`, using the current ID from `lumen windows` |
| Change preferences | `lumen theme dark`, `lumen settings set dock.size small`, `lumen settings open printers` |
| Inspect devices | `lumen audio`, `lumen bluetooth`, `lumen displays`, `lumen power`, `lumen network` |
| Use existing controls | `lumen audio volume 35`, `lumen audio input mute`, `lumen network open`, `lumen displays open` |
| Check activity and privacy | `lumen jobs`, `lumen jobs show ID`, `lumen privacy`, `lumen notifications open` |
| Capture or inspect | `lumen capture screenshot --window Editor`, `lumen capture inspect --window active` |
| Post a silent history entry | `make build && lumen notify "Build complete"` |
| Open a private text file in Editor | `git diff \| lumen open --stdin --app Editor` |
| Investigate a failed login | `lumen doctor session`, `lumen recover`, `lumen logs --find supervisor`, `lumen packages` |

Piped Editor text must be UTF-8, up to 1 MiB. It remains in a private file under `$XDG_STATE_HOME/lumenstep/drafts` (normally under `~/.local/state`). Recovery is read-only. Logs can contain document names and paths. Review them privately before sharing.

For a short report to review or share, run `lumen recover report` or `lumen recover report --json`. The report contains fixed labels, flags and counts for the saved layout, shell failures, package state and low disk space. It excludes log text, paths, package names and window identifiers. A missing observation is null in JSON. On the desktop, try `lumen recover report | lumen open --stdin --app Editor`.

## Chat in Terminal

Run `lumen chat new` or type `/chat new` in Lumen. This creates a Safe Mode conversation in an isolated scratch folder using your default Assistant provider. Use `/chat` for the active Assistant thread or `/chat ID` for one from `/assistant list`. Type `/chat ` with a trailing space to browse. New terminal conversations leave the focused thread in Assistant alone.

* Type a message and press Return to review the exact text, destination, model, effort, folders and Desktop MCP status. Press **y** to send, or Escape to edit. Text in chat is always a message, including slash commands. The console never sends a prompt from a pipeline, history or workflow.
* Recent replies and tool status appear in place while a turn is running. Page Up pauses following. Return to the bottom to resume. Ctrl+R refreshes an idle conversation. The terminal shows up to 12 recent messages within a size limit. Ctrl+O opens the full thread in Assistant for earlier messages, permissions and access changes.
* Ctrl+X offers to stop the current turn. Escape cancels a review, clears an unsent line or leaves an empty chat. Leaving keeps any running turn in Live Activities. Use Ctrl+D at an empty prompt to exit Lumen.
* Terminal replies require Safe Mode. Finish any unsent native draft or attachments in Assistant first. If the thread, provider settings or folder grants change during review, check the updated conversation before sending again. Sent messages belong to the Assistant thread and its provider. Terminal chat keeps no separate message history.

## Assistant and privacy

`/ask Why might an external display be silent?` opens a new, unsent draft in Assistant. Review the provider, folder grants and prompt there. From a shell, pipe a question to `lumen ask` to keep the text out of command arguments. `/assistant list`, `/assistant read ID` and `/assistant open ID` list threads, show the most recent six messages (up to 2,000 trailing characters each), and resume a thread in the app. Permission decisions and access grants stay in Assistant.

The console uses a private same-user socket scoped to the current display. It does not enable Desktop MCP. Other processes running as your user on that display can also issue commands. Locking blocks live desktop commands. Local diagnostics remain available. The console keeps at most 100 commands in memory and omits prompts, Assistant, notification text, log queries and file paths from recall. `/history TEXT` filters that list. `/clear` clears the transcript. Your ordinary shell and terminal may keep their own history.

## Developer tools

Run `./lumen console` at the source root, or use `LUMEN_SOURCE=/path/to/trusted/checkout lumen` with an installed client. Type `/dev` followed by a space to browse tasks. Lumen shows the checkout and exact command before running its code in the foreground. Only use a checkout you trust.

* `/dev build`, `/dev kit-test` and `/dev console-test` use the existing build and test launcher.
* `/dev local-packages` builds timestamped packages. `/dev local-install` prints the proposed upgrade. The separate `/dev upgrade-local` runs `./lumen local-install --apply` after confirmation and leaves APT in control of installation.
* `lumen dev TASK --json` prints the plan without running it. For unattended builds, use the original `./lumen TASK` entry point.

Run `./lumen console-test` to exercise the checkout’s client and shell in a disposable desktop. The test reuses the local desktop image or builds one when missing. It checks a PTY, both shell renderers, real Terminal input, multi-window scenes, undo, workflow management, recovery, lock rejection, Editor and shared chat with an offline test agent. Screenshots go to `build/console/`.
