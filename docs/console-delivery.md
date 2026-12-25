# Inspect Debian builds and check releases

Open [Lumen](console.md#developer-tools) from a trusted LumenStep checkout with `./lumen console`. You can also set `LUMEN_SOURCE` to the checkout root.

If you select a different project with `/project PATH`, **/dev debs** and **/dev ci** inspect that project. An upgrade reviewed inside **/dev debs** uses the checkout shown in the review. Direct foreground commands such as `/dev local-packages`, `/dev local-install` and `/dev upgrade-local` still use the original trusted checkout from `LUMEN_SOURCE` or the launch directory.

## Inspect a local build

Enter `/dev debs` to browse `build/packages`. The list reads file names and sizes. It leaves the build and installed packages untouched. If the directory is empty, `/dev local-packages` offers a separate build with a timestamped version.

* Type part of a name, architecture or version to filter. Use **↑** and **↓** or the wheel to select a package. **Return** or a double-click checks the package name, version and architecture against the Debian control fields and shows the path and size. This check cannot verify who built a package.
* Press **→** or right-click for actions. Choose **Refresh builds** or press **Ctrl+R** to reread the directory. If a file was replaced, select it again.
* **Escape** backs out of a detail view or menu, clears a filter, then returns to the prompt.

## Review an upgrade of this computer

Choose **Review upgrade**. This reviews the entire local upgrade, even when you opened it from one package. The console uses the [local installer’s selection rules](../login/README.md#local-developer-upgrades) to show installed and local versions, newly required LumenStep packages, retired packages to remove, and skipped builds. The signed archive configuration stays separate. A missing build, inconsistent versions among the selected packages, a foreign architecture or mismatched package metadata stops the review.

Read the checkout path and proposed changes. Use **Page Down** to reach the end. **Escape** cancels. Only a typed **y** at the end hands control to `./lumen local-install --apply`. Lumen checks the launcher, installer, package files, installed versions and selection again before starting the command. Reopen the review if they changed.

The command runs code from the checkout and invokes `sudo apt install`. Check APT’s final plan, including Debian dependencies, removals and any downgrades, before accepting. After shell or runtime changes, sign out and back in. See the [package guide](../login/README.md#install-local-builds-on-debian) for an initial installation.

## Check GitHub Actions and the latest release

Enter `/dev ci`. The review shows the public LumenStep repository and your local commit. It requires Git and a GitHub HTTPS or SSH origin for `NickHirras/lumenstep-desktop`. Press **y** to request a snapshot. **Escape** cancels a running request and keeps results already received. **r** opens a new request for review.

Lumen reads the ten most recent workflow runs and the latest public release from `api.github.com`. It compares commit IDs locally. A run marked **HEAD** covers that commit. Uncommitted changes are outside the check, and an older run might fall outside the ten shown. The release section checks for uploaded amd64 and arm64 bundles, the APT archive and checksums by name. See [release verification](recovery.md) for signature and deployment checks.

Requests use anonymous HTTPS without a GitHub account or tokens. No files, commit IDs or branch names leave the checkout. If GitHub is unreachable or limits access, try again later. Lumen never retries automatically, starts a workflow, tags a commit or publishes a release.

## Inspect from a shell

`lumen dev debs --json` lists local builds. `lumen dev ci --json` shows the proposed GitHub destination and local commit. Both commands stay offline and run no checkout tasks.
