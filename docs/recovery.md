# Resume work after reinstalling Ubuntu 26.04 LTS

## Before wiping a workstation

1. Verify each checkout separately. Run `git status --short --branch`, `git remote -v` and `git branch -vv`. Compare `git rev-parse HEAD` with the branch on GitHub using `git ls-remote https://github.com/NickHirras/lumenstep-desktop.git refs/heads/main`. A local filesystem remote disappears with the laptop. Check other branches and uncommitted work too.
2. Back up personal files, unpushed changes, SSH and signing keys, account recovery codes, keyrings and local-only data to encrypted storage off this laptop. Test restoring it. A Git bundle made with `git bundle create /path/on/backup/lumenstep.bundle --all` saves committed refs only. Keep any APT signing key and its revocation material separate from build artifacts.
3. Check pending changes in Online Accounts. Resolve uncertain sends against Sent before retrying. Keep a private backup of ~/.local/share/lumenstep/online-accounts/ if needed. Reconnect through GOA after the reinstall. Never copy a live socket or assume queued changes reached Google.
4. Save the matching release or Actions artifact off the machine if installing offline. Ubuntu dependencies still need APT access or a local mirror. Actions artifacts expire. The repository holds the source and build instructions. It cannot restore local chat history, container caches or uncommitted work.

## Fresh Ubuntu 26.04 LTS

Keep any existing desktop available as a fallback. On a fresh development machine install the prerequisites as an administrator, then use a regular account for builds.

```sh
sudo apt update
sudo apt install git gh podman uidmap slirp4netns fuse-overlayfs python3 dpkg-dev
git clone --branch main https://github.com/NickHirras/lumenstep-desktop.git
cd lumenstep-desktop
podman unshare true
./lumen packages
bash google/check
LUMEN_TEST_IMAGE=localhost/lumen-goa-test bash google/build-test
```

If rootless Podman fails, check the user's subordinate UID and GID ranges and start a fresh login. Build images and the theme are recreated from source. Read [AGENTS.md](../AGENTS.md) for the code map and tests. Sign in with `gh auth login` when you need authenticated GitHub access.

## Use a hosted build

Download from [Releases](https://github.com/NickHirras/lumenstep-desktop/releases) or the successful **Ubuntu packages** run for your commit in [Actions](https://github.com/NickHirras/lumenstep-desktop/actions/workflows/packages.yml). For a branch build use the run's **ubuntu-amd64** or **ubuntu-arm64** artifact. From the clone you can also use the following commands.

```bash
gh run list --workflow packages.yml --branch main --status success
# Choose the run whose head SHA matches your intended commit. On arm64, replace amd64 below.
gh run download RUN_ID -n ubuntu-amd64 -D build/download
cd build/download
sha256sum -c SHA256SUMS
tar xzf lumenstep-resolute-*-amd64.tar.gz
cd lumenstep-resolute-*-amd64
sha256sum -c SHA256SUMS
```

Follow **Install from a local build** in the extracted README.md. Install via APT, then select **LumenStep** at login. Choose **LumenStep (Preview)** for offline sample data. Keep only one version in the installation directory.

### When a package run is slow

On both architectures, **checks** runs the cache and ISO decision tests and `./lumen test` independently of **build**, which tests the Wayland backend and makes and exercises the packages. A new push to a pull request cancels its previous run. On main each job and architecture finishes its current work and keeps only the newest waiting push. Fast checks can therefore finish while an older commit is still packaging. Use the result of the whole workflow when choosing a build to release.

The package jobs check compiler warnings when they build the Wayland backend, compositor, screen capture helpers, apps and shell. They also check the Wayland tests and Gallery build. To run the same checks locally, use `LUMEN_CHECK_WARNINGS=1 ./lumen packages` and `LUMEN_CHECK_WARNINGS=1 bash .github/check-compiler ./lumen wayland-test`. Cached layers produce no compiler output. The check looks for compiler diagnostics so that package manager notices can still appear. Upstream toolchains and inference engines build separately.

The [image action](../.github/actions/images/action.yml) saves each archive as soon as its images are ready. The base archive can reuse unchanged images from an earlier key. Capture, Whisper and inference each cache only their installed files, keyed by source, recipe and restored parent image. A change to one leaves the other two alone. The first run after a cache eviction can take longer. Look for `Built localhost/…` in the preparation steps to see which images needed rebuilding.

On both architectures, `bash installer/build-engine --key` prints the key for the Calamares module. It covers the snapshot, build script, Containerfile and compiled inputs. The build checks the output files before reusing them. To force a local rebuild, remove `build/installer-engine/` first.

## Release procedure

The [workflow](../.github/workflows/packages.yml) builds the Ubuntu 26.04 LTS packages for main, pull requests to main and manual runs. amd64 and arm64 build and run the same checks in parallel on native runners, so a release waits only for the slower one. Only a pushed tag matching `v` followed by the exact login/version string publishes a GitHub Release. Its commit must be on main. Versions follow Ubuntu-aligned `YY.MM.PATCH-REV` numbering starting at `26.04.1-1`. Bump `login/version` in a reviewed commit before publishing changed binaries. Test the resulting main build and check the repository's tag rules first.

Both the amd64 and arm64 builds also make `lumenstep-installer`, the live session and installer of the USB drive, and the release's archive carries both: an installer on a USB drive looks there for a newer one and offers to [update itself](installer.md#updating-the-installer). `.github/check-bundles` and `login/sign-release` stop a release whose bundle lacks it for either architecture. Like every package it is only seen as newer under a new version, so a fix to the installer reaches USB drives with the release that follows it.

A released installer has to work on USB drives made from earlier releases, back to the version in `installer/base`. Before tagging, with an ISO of that earlier release in `build/iso/` and this release's packages in `build/packages` (`LUMEN_INSTALLER=1 ./lumen packages`), run `./lumen iso-test update`: it updates the older USB drive to the new installer from an archive made for the test and installs with it. If the new installer needs something the older live system lacks, set `installer/base` to this release's version in a reviewed commit instead. Older USB drives are then not offered it.

A release carries LumenStep's registration with Google, so that it offers Drive. The build takes it from the `google-release` environment for main and for the tag, and `.github/check-bundles` stops a release tag whose `lumenstep-accounts` has none. See [How a release gets it](../google/RELEASE.md#how-a-release-gets-it).

Before tagging, run `./lumen iso-due` too. If it says an ISO is due, tell the maintainer and follow [Publish an ISO](#publish-an-iso): a newer `iso/snapshot` has to be in the commit that is tagged.

Only the release maintainer should run these commands, from a clean checkout of the approved main commit with origin pointing to GitHub.

```bash
git fetch origin main --tags
test -z "$(git status --porcelain)" && test "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" || exit 1
tag="v$(cat login/version)"
git tag -a "$tag" -m "LumenStep $tag" && git push origin "refs/tags/$tag"
```

The publish job reuses the verified `ubuntu-amd64` and `ubuntu-arm64` build artifacts from the matching `main` commit run when available (falling back to a full build of both otherwise), signs each APT repository and attaches the combined archive to the release, automatically selecting matching release notes from `docs/release-<version>.md` (or `docs/release-<major.minor>.md` for `.0` releases). It needs only GitHub's workflow token and the `LUMEN_APT_SIGNING_SUBKEY` secret in the tag-restricted `apt-signing` environment. Never move published tags or reuse versions. After `publish` succeeds, a separate read-only `sentry-release` job runs `.github/sentry_release.py` outside `apt-signing` to register the release version (`login/version`), commits since the previous `v*` tag and an `installed` deploy in Sentry (`lumenstep-shell` and `lumenstep-native`) when `SENTRY_AUTH_TOKEN` is configured, continuing without blocking the release or website deployment if unset or unreachable. The Website workflow runs directly on `docs/` updates to `main` and after successful release tag builds, deploying docs plus verified repositories from the latest release. After signature checks, `.github/stamp-homepage` reads the desktop metapackage, adds the upstream version to the Download button and links to the matching release tag, and `.github/stamp-iso-page` stamps `docs/iso/index.html` with the latest R2-hosted ISO URL and SHA-256 receipt. Keep the `release-version` and `data-iso*` markers when editing those pages. If needed, rerun it manually. Keep Pages in GitHub Actions mode.

The [Virtual Machines page](apps/virtual-machines/index.html) shows local build instructions until the signed repository includes the optional package. The same script switches to the APT command and names the available architectures. After editing the `vm-availability` paragraph or install command, run `bash .github/test-stamp-homepage build/packages/lumenstep-desktop_*_all.deb` to check both versions of the page.

The signed APT metadata expires 90 days after signing. Plan a release before that deadline, even when no ISO is due. Check the `Valid-Until` field in the published `InRelease` when scheduling the next release. If the archive expires, publish a newly signed release through the normal procedure. A Pages redeploy serves the existing metadata and keeps its original expiry.

## Publish an ISO

Most releases need no ISO of their own: an installer on a USB drive updates itself and installed systems update daily. Ask before tagging, and move `iso/snapshot` forward first if it says so:

```bash
./lumen iso-due
```

It names the rules that call for one: the last ISO's installer cannot update itself or is older than `installer/base`, its Ubuntu packages are more than 60 days old, or Ubuntu has had a point release since. It also lists changes to the live system, Welcome and first start, which reach new installations only with an ISO. Weigh those yourself, and any serious fix to a fresh or offline installation. The release's own workflow run repeats the answer in its summary.

1. **Rehearse** when the ISO or its tests changed. Once the main build of the commit is green, run `gh workflow run iso.yml`. It builds both amd64 and arm64 ISOs from main's packages, runs the full amd64 KVM scenarios plus the arm64 UEFI Secure Boot menu check, and publishes nothing.
2. **Build** after the release is out: `gh workflow run iso.yml -f release=v26.04.1-3`. It takes the packages from that release's signed archive and everything else from its tag, and runs the [virtual machine tests](installer.md#build-and-test) except those beside another system. Run `./lumen iso-test beside` locally when that part changed.
3. **Try it.** Download the `iso-amd64` and `iso-arm64` artifacts from the run, test them on real or virtual hardware, and approve.
4. **Approve** the waiting `publish` job, within 30 days. It uploads both ISOs, their `.buildinfo` files and their `.sha256` receipts to Cloudflare R2 (`iso/<tag>/`), verifies each public HTTPS URL (`R2_PUBLIC_URL`), attaches the receipts to the GitHub Release (arm64 first, amd64 last), and deploys the website, whose [/iso/](https://lumenstep.org/iso/) page serves both directly from R2.

Never replace a published ISO. A fix or a newer snapshot goes into the next version. Never make a separate release for an ISO either: the website takes the APT archive from the latest release.

The wait for approval is a rule of the repository's `iso-release` environment, not of the workflow file. It must name the maintainer as required reviewer and allow only `main`, and it holds the Cloudflare R2 upload credentials (`R2_ACCESS_KEY_ID` and `R2_SECRET_ACCESS_KEY` secrets; `R2_ACCOUNT_ID`, `R2_BUCKET` and `R2_PUBLIC_URL` variables). The repository also sets `R2_PUBLIC_URL` as a repository variable for `site.yml`. Without the environment GitHub makes an open one, and the ISO is published as soon as the tests pass.

If GitHub cannot do it, the same steps work here, from a clean checkout of the tag:

```bash
bash iso/packages-from v0.12.0-1
LUMEN_ISO_PACKAGES=keep ./lumen iso && ./lumen iso-test
python3 -B iso/upload_r2.py --release v26.04.1-3 --arch amd64 --dir build/iso
python3 -B iso/upload_r2.py --release v26.04.1-3 --arch arm64 --dir build/iso
```

Try that ISO on a real computer, upload the three files to R2, attach the `.buildinfo` and `.sha256` receipts (`.sha256` last) with `gh release upload`, and run the Website workflow.

## Repository protections

These live in GitHub's settings, not in the repository. Check them after a transfer or a change of account.

- **Rulesets.** Only the maintainer can create, change or delete branches and tags. `dependabot/**` branches are excluded so Dependabot can open pull requests. Two more rulesets have no exceptions: nobody can force-push or delete `main`, or move or delete a `v*` tag.
- **Actions.** Only actions by GitHub, pinned to a full commit SHA. The workflow token is read-only by default. Every pull request from an outside contributor waits for approval before it runs. Never add a `pull_request_target` workflow that checks out a contributor's code.
- **Environments.** `apt-signing` holds the signing subkey and allows only `v*` tags. `iso-release` is described above. `google-release` holds Drive's registration with Google for builds of `main` and of `v*` tags, with no required reviewer ([google/RELEASE.md](../google/RELEASE.md#how-a-release-gets-it)). `sentry-release` (optional, restricted to `v*` tags with no required reviewer) holds `SENTRY_AUTH_TOKEN` (`project:releases` scope; a repository secret of the same name also works) and optional `SENTRY_ORG`, `SENTRY_PROJECTS` and `SENTRY_API_URL` variables so tag builds register releases and commits in Sentry without access to `apt-signing`.
- **Scanning.** Secret scanning with push protection, Dependabot alerts and security updates, private vulnerability reports, and CodeQL for Python, C, C++ and workflows. CodeQL does not read Objective-C.
- **Leave immutable releases off.** The ISO is attached after its release is published, which that setting would block.

## Recover the archive identity

The primary key fingerprint is `A4D07B46EB6B3BF759ED07DCA01465808DB39D93`. The first signing subkey expires **2028-12-14**. Rotate well ahead of expiry. Keep the encrypted backup and passphrase separately off-device. GitHub cannot export a stored secret. Do not put the backup in Git or in a build context.

On a trusted offline system, decrypt the backup with GnuPG into a private temporary filesystem. The tar contains `archive.asc` and the primary revocation certificate. Import the secret key into a fresh isolated GnuPG home, check its fingerprint, and protect it before longer-term storage. The inner export itself is unencrypted. Keep the primary key offline. Only export signing subkeys for CI. For rotation, distribute an updated public key in the archive package signed by the still-trusted old key before switching. Update the public key, installer hash, signing configuration and encrypted backup together. If compromised, disable publishing and distribute revocation and replacement keys over an independently trusted channel.
