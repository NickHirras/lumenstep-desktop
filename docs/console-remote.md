# Work with another LumenStep computer

Use `/remote` to switch between saved machines, check their health, or open Lumen on one of them. The machine list stays on this computer. Opening the list makes no connections.

## Save a destination

1. Choose a computer you already administer with OpenSSH. It needs LumenStep with `/usr/bin/lumen` installed. Lumen does not install or start an SSH server.
2. In Terminal, check that you can log in with your usual SSH command, for example `ssh alex@studio.local`. Verify the host key before trusting a new computer. Return to the local shell with `exit`.
3. Open Lumen and enter `/remote add studio alex@studio.local`. Review the name and destination, then press **y** to save. To use an existing SSH alias with a custom port or identity, enter the alias in place of `alex@studio.local`.
4. Enter `/remote`. Press **↑** or **↓** or click a name to select it. Press **a** to start another bookmark.

The label can contain up to 32 letters, numbers, underscores or dashes, starting with a letter or number. Each of the 32 possible bookmarks stores a destination in a private file in `$XDG_CONFIG_HOME/lumenstep/remotes`, normally `~/.config/lumenstep/remotes`. OpenSSH handles credentials and configuration. Lumen never saves keys or passwords. Use `/remote remove studio` to remove the local bookmark. Your SSH configuration stays intact.

## Run a check

**Return** runs the remote machine’s default `doctor` checks. **s** requests a desktop status snapshot. Press **1** for storage, **2** for power, **3** for network or **4** for packages. Press **Page Up** or **Page Down** to read long reports. While a check runs, **Esc** cancels it. Once it finishes, switch machines to compare their most recent reports. **Esc** closes the list and discards those reports.

For a specific check, type `/remote doctor studio storage` or `/remote doctor studio power`. The same queries work in a script.

```sh
lumen remote list
lumen remote doctor studio storage --json
lumen remote status studio --json
```

The JSON response identifies the machine and includes the remote result under `report`. Checks require a trusted host key and noninteractive SSH login, such as a key already loaded in your agent. They time out after 15 seconds. If a check fails, try your regular SSH login in Terminal. The remote desktop must be running and unlocked for desktop commands. Some diagnostics, including storage, work without a desktop session.

## Open the remote console

Select a machine and press **c**, or enter `/remote connect studio`. Read the destination, then press **y** to connect or **Esc** to cancel. OpenSSH may ask you to authenticate. Look for **SSH** and the remote hostname at the command prompt. Until you exit, commands and file paths refer to that computer. The remote computer’s installed Lumen version determines which commands are available.

Press **Ctrl+D** at an empty remote prompt, then **Return** to get back to the local list. Lumen opens a fresh SSH session for each request, disables agent, X11 and port forwarding, and requires a trusted host key. Use only destinations and SSH configurations you trust.

[Back to the console guide](console.md#sign-in-over-ssh)
