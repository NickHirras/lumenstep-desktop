# Work on a project in Lumen

Open the [console](console.md) and enter `/project ~/Work/lumenstep-desktop`. Quote paths containing spaces. You can also press **Ctrl+O** at the prompt, navigate to a folder, then press **Ctrl+O** again to fill in the command. Press **Return** to open it.

Choose the root of a Git checkout to inspect changes. A LumenStep checkout also offers Build and Test. Use the arrows and **Return**, double-click a row or press its shortcut. **Escape** returns to the prompt. Lumen remembers the selected folder for this console process only. The separate [`/dev` command](console.md#developer-tools) still uses the original source folder.

## Review a change

1. Enter `/git` or press **g** in Project. The two letters beside each file show staged and unstaged changes. `??` marks an untracked file. Press **r** to refresh or **b** to see local branches.
2. Select a changed, tracked file and press **Return**. Lumen shows the combined change since the last commit. Before the first commit, it shows the staged change. Use **Page Up** and **Page Down** to scroll. **Escape** returns to the list. To open a file directly use `/git diff desktop/console_cli.py` or `/review desktop/console_cli.py`.
3. From the diff, press **r** for a chat draft or **m** for a [team review](console-teams.md). Read the quoted patch. Check for secrets in the code, comments and surrounding lines. Press **y** to prepare the draft or **Escape** to cancel. If the patch changed, open it again.
4. Choose your model or team and review what will be sent. Sending needs a separate confirmation. Opening a project never grants an agent access to that folder.

Drafts include the displayed text, with tabs expanded and terminal control characters removed, up to 4,096 characters including the instructions. Hidden paths, common credential files, links and binary patches are excluded from drafts. Inspect longer changes locally.

Git queries require `/usr/bin/git`. They leave the index alone and exclude submodules. User and system Git settings are ignored. For custom filters, config includes, partial clones or large results, use Git from Terminal.

## Build and test LumenStep

Use a **trusted** checkout. The launcher and its build scripts run as your user and can download dependencies or modify files.

| Command | Task |
| --- | --- |
| `/build` | Build the theme and example |
| `/build packages` | Build Debian packages |
| `/build local-packages` | Build timestamped packages and preview the upgrade |
| `/test` | Run the theme tests |
| `/test kit-test` | Check LumenKit and design tokens |
| `/test console-test` | Run the full console walkthrough |

Press **Tab** after `/test ` to explore other tasks. Review the checkout and exact command. **y** starts the job. While it runs, use **n** and **p** to jump between possible failures in the output. **End** follows new lines. The viewer retains the last 500 lines, up to 1,024 characters per line. The final exit code determines success.

**Escape** stops a running job. Check for partial output before retrying. Once the job ends, **Escape** closes the log. Interactive upgrades remain in `/dev`.

## Check a release

Enter `/release` to inspect the local branch, current commit, changes and conflicts. This view does not fetch, tag or publish anything.

For GitHub Actions, press **c**. Check the github.com repository and commit. Press **y** to query that commit through an authenticated GitHub CLI (`/usr/bin/gh`). Lumen shows up to ten recent workflow runs. The request needs a GitHub HTTPS or SSH origin. Uncommitted changes are outside the CI result.

## Run read-only queries from the shell

Run from the project root or set `LUMEN_SOURCE` to its path. Shell commands do not change the active console project, run builds, send drafts or contact GitHub.

```sh
lumen project ~/Work/lumenstep-desktop
lumen git status --json
lumen git branches
lumen review desktop/console_cli.py
lumen build packages --json
lumen test kit-test
lumen release --json
```
