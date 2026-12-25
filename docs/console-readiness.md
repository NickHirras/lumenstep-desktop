# Check release readiness

Open [Lumen](console.md#developer-tools) and enter `/dev release`. It uses the [selected project](console-project.md), then `LUMEN_SOURCE` or the launch folder. Choose a LumenStep source root. Opening or refreshing the dashboard stays offline. It runs no checkout scripts and never installs, tags, signs or publishes anything.

Use **↑** and **↓** or the wheel to select a check. Type to filter. **Return** or a double-click opens details. **→** or a right-click shows actions. **Escape** backs out one level or clears a filter. **Ctrl+R** in either list rereads local evidence and clears the previous GitHub result.

## Read the local checks

* **Release target** reads `login/version`. Compare it with the latest published release before deciding whether to bump the version. Follow the [release guide](recovery.md) for the full procedure.
* **Checkout** shows the branch, commit, changes and conflicts. Submodules are excluded. Choose **Open Git** to inspect changes. Uncommitted work falls outside CI.
* **Builds and tests** shows the latest retained job per task for this checkout in the current console. A completed job may predate source edits. Choose **Open queue** for the logs, or **Review build** or **Review tests** to go to the [queue review](console-queue.md). Only approve jobs in trusted checkouts.
* **Packages** compares versions in `build/packages` with the target and with installed packages on this computer. It flags local suffixes, mixed versions and mixed architectures. A version match alone cannot prove the build came from this commit or that the bundle is complete.
* **Dependencies** compares each build’s Debian `Depends` field with its installed counterpart. New packages show all requirements as additions. A changed version pin appears as a removal and an addition. Lumen checks simple LumenStep requirements against local builds and flags missing packages, incompatible versions and architecture conflicts. Review alternatives manually. APT resolves external dependencies separately.

In **Packages** or **Dependencies**, press **Return** to browse packages, filter by package or dependency name, then press **Return** again for both versions and the added, removed and unchanged requirements. On a small screen, choose **Summary** from the dashboard’s actions menu for totals. **Review package build** opens a separate job review if builds are missing. Refresh after a build completes. Duplicate files, symbolic links, changed files or control fields that disagree with filenames stop comparison. Resolve the issue and retry.

## Review a GitHub lookup

Choose **GitHub Actions** to review the [public request](console-delivery.md#check-github-actions-and-the-latest-release). Read to the end and type **y** to send it. **Escape** cancels. The dashboard shows the first matching push run for the package workflow on `main` at the displayed commit among ten recent runs. A missing match leaves the build unconfirmed. Review the full run list and latest release asset names for context. Lumen does not check signatures or deployment.

Return to the dashboard with **Escape**. Reopen **Last result** without making another request. To request fresh results, open the actions menu and choose **Review**.

## Inspect from a shell

From the source root, run `lumen dev release` or `lumen dev release --json`. The report includes local checks and per-package comparisons. The queue belongs to the running console and GitHub stays unchecked.
