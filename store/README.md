# Lumen Store

Store browses Debian’s cached APT indexes. The installed desktop uses the actual system catalog. Preview and the nested desktop show simulations. The standalone Podman launcher uses the container’s catalog.

![Lumen Store discovery view and package details](../docs/screenshots/tour/store.webp)

Store uses the unified 48-unit header (`width - 164` trailing reservation), an icon-backed category `LMRowList` with Updates and Firmware pill badges, raised dark-safe package and firmware device cards (`12 → 8` squircle morphing), `StoreSegments` (`All · Installed · Available`), `LMBarButton` icon/outlined/primary/destructive controls, `LMTransition` detail/deb settles, shape-morphing `LMLoadingIndicator` feedback for Debian Screenshots, lightbox previews, `.deb` header inspection and `fwupd` device checks, and delayed wavy `LMProgress` catalog/APT/firmware job feedback.

## Browse and review

- Select **Discover**, a category, **Installed** (Ctrl+9), **Updates** (Ctrl+0) or **Firmware** (Ctrl+U). At compact widths choose **Browse** to reach the sidebar. Use the arrow keys to move through packages and Return to open one. Ctrl+F searches all packages. Use **All**, **Installed** or **Available** to narrow the results. Back or Escape returns to the results. Clearing the query restores the previous selection, filter and scroll position.
- **Firmware** (Ctrl+U) integrates optionally with Debian’s `fwupd` / `fwupdmgr` (LVFS) stack without making `fwupd` a hard dependency of `lumenstep-store`. When `fwupd` is not installed, Store shows a calm empty state with **Review Install fwupd…**, routing through Store’s standard read-only APT simulation and `LMReview` confirmation sheet before transitioning directly to active firmware management. When `fwupd` is installed, Store lists detected firmware-capable devices, current and proposed versions, AC power and reboot requirements, release notes, **Check for Firmware Updates…**, per-device **Review Firmware Update…**, and **Update All Firmware…** when multiple updates exist. Clean empty, offline and VM/container states are handled without errors.
- **Reload** (Ctrl+R) rereads local indexes and local firmware status without contacting repositories or prompting for privileges. Updates reflect the last successful APT or LVFS refresh. Check the installed and proposed versions before choosing **Review Update…**. Installed applications with desktop entries have **Open**. Store uses GIO with direct executable fallbacks for GWorkspace, SimpleAgenda, GNUMail, FeatherPad and Mousepad.
- **Open Local Package…** (Ctrl+O) or drop one .deb from Files. Inspection reads metadata, the first 30 archive entries and an APT simulation. The checksum identifies the reviewed bytes. It cannot tell you who made the file.
- **Repositories** (Ctrl+K) lists configured sources. Check the URL, suite, components and signing key before adding one. Verify the fingerprint through a separate trusted channel. A valid signature alone cannot establish publisher identity. Store can remove only its own sources. Removing a source leaves installed packages in place and may stop updates.
- In Preview, **Done** closes the simulation without making changes. For real transactions the review lists the scope and proposed changes, including dependency removals. Return, Escape and closing the owner cancel the decision. Tab to the intended action and press Space to confirm. **On the installed desktop, administrator authorization applies changes for everyone.** Package scripts can run as root. Adding or removing a repository refreshes APT.

**Window → Activity** shows the current operation or last result. Cancel during inspection, simulation or rechecking prevents dispatch. The read finishes before cancellation is acknowledged. During authorization, use the system prompt to decline. After dispatch Store cannot safely stop APT. Closing the main window keeps Activity available. **Show Store** returns to the same job. Quit waits for a canceled check or declines while APT may still be running.

If a change is interrupted, check Installed, Repositories and the available log. Ask an administrator to verify APT state if needed. Choose **Reload Catalog** in Activity before requesting another review. Reload never resubmits a transaction. A private, unencrypted record in `$XDG_STATE_HOME/lumenstep/store/result.plist` (default `~/.local/state`) retains the operation title and unresolved status across restarts. Logs, key contents, package files and authorization data stay out of this record.

## Try it

- Run `./lumen desktop-native`, open Store and drag Fieldwork.deb from Files → Assets. The demo is offline.
- Run `./lumen store -Package gimp` from X11 or XWayland for the live [Debian Screenshots](https://screenshots.debian.net/) gallery. Select an image to enlarge it. `bash store/run live-offline` disables the network.
- Run `./lumen store ./example.deb` to mount one selected package read-only. The standalone container cannot resolve arbitrary file paths dragged from the host.
- `./lumen store-sandbox` starts Store as root in a disposable rootless Podman container. Use only trusted sources. Maintainer scripts can access the network and X display. Container changes disappear when the session ends. To try a repository, pass `--keyring ./vendor.asc` and choose `/tmp/signing-key.asc` in the form. Binary keyrings use .gpg.

## Transaction boundary

The app runs read-only checks as the session user and compares APT action records again before dispatch. The installed package supplies a scoped C helper and polkit policy. Store uses pkexec on the desktop. Only the already-root container path runs the helper directly. Preview blocks dispatch in both the UI and backend.

The helper re-simulates with a fixed environment after authorization and compares every installation, removal, purge and configuration record. It pins the requested catalog install or upgrade version and passes `--no-remove` when review contained no removals. It checks selected .deb and keyring files against their reviewed SHA-256 hashes on private copies before use. Source removal checks the reviewed Deb822 file. Additions use Signed-By and attempt rollback if APT refresh fails. For firmware operations (`fwupd-refresh`, `fwupd-update`, `fwupd-update-all`), the helper strictly validates device IDs and versions, re-verifies the live `fwupdmgr get-updates --json` plan against the reviewed target before dispatch, invokes `/usr/bin/fwupdmgr` directly via `execve` without a shell, and passes `--no-reboot-check` so staged updates never trigger an unexpected restart. Deploy Store and its matching helper together.

**Concurrency limit.** The final simulation and apply are separate APT invocations. Another writer can change dependencies or source state in the gap before APT acquires its locks. The version pin and removal guard reduce this risk. Avoid concurrent package operations. Store does not claim atomic execution or automatic rollback of package scripts.

## Tests

Run `bash store/offline-test` from /work inside an isolated, network-disabled rootless Podman development container with a private Xvfb display, the built Lumen theme, Store and kit sources, cached Debian indexes and writable build/store. The test builds the production app and helper, a read-only plan comparison probe and a separate AppKit probe that intercepts dispatch. It checks stale files, version pins, removal constraints, cancellation, activity lifetime, duplicate completion, private recovery, keyboard and pointer navigation, compact layout, dark mode with 200% text and reduced motion, and deterministic mock `fwupdmgr` flows (missing `fwupd` enablement, device inventory, `LMReview`, cancellation, apply and error recovery) without touching real host hardware. Screenshots and logs go to build/store.

`./lumen store-test` is a separate integration suite with live HTTPS screenshots, a temporary signed repository, mock `fwupdmgr` helper security and stale-plan checks, and real container package changes. `./lumen drag-test` exercises the native Wayland drop from Files without installation.
