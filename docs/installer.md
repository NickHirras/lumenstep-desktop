# The live ISO, installer and saved copies

One ISO starts LumenStep from a USB drive. The desktop is usable at once, and **Install LumenStep** in its dock puts the same system on the computer's own drive. The installed system keeps saved copies of itself and can go back to one, also when the desktop won't start.

This page is for people working on it. It covers the build, the design, the drive layout and the tests. [Setup flows](hig/workflows.md#setup-flows) in the HIG is the standard the screens follow.

## Build and test

```bash
./lumen iso                 # build/iso/lumenstep-<version>-amd64.iso, with .sha256 and .buildinfo
./lumen iso-test            # every scenario below, in QEMU with Secure Boot on
./lumen iso-test restore    # one scenario
./lumen installer-test      # the installer app alone, against stand-in helpers, no VM
```

`./lumen iso` needs Podman and network access. `./lumen iso-test` also needs `qemu-system-x86`, `qemu-utils`, `ovmf` and `tesseract-ocr` on the host. Set `LUMEN_ISO_LEVEL=6` for a faster, larger image while working on it. The default is zstd level 19.

The build is one command and its inputs are pinned:

- Debian packages come from `snapshot.debian.org` at the date in `iso/snapshot`, and the base image is named by digest in `iso/Containerfile.live`.
- LumenStep packages are built from the checkout by the usual package build, with `LUMEN_INSTALLER=1` adding `lumenstep-installer`.
- File times and the ISO's identifiers come from the snapshot date. `squashfs` and `xorriso` run with fixed orders and times.
- `build/iso/<name>.iso.buildinfo` records the commit, the snapshot date and the hash of every LumenStep package that went in.

The ISO is amd64 and UEFI only. It is not built in CI and is not part of a release yet.

## What is on the ISO

| Part | Source | Notes |
| --- | --- | --- |
| Startup | Debian's signed shim, GRUB and kernel, unmodified | Secure Boot works with the keys every PC ships with. Nothing is enrolled. |
| Live system | `live-boot`, one squashfs | Runs from memory and the USB drive. Uses no swap and mounts no internal drive. |
| Desktop | The same `lumenstep-*` packages as the APT archive | Signed in as a temporary `live` account with no password. |
| Browser | Firefox ESR from Debian | Pinned beside Files in the dock. |
| Installer | `lumenstep-installer`, on the ISO only | The app, its helpers and the engine configuration. Removed from the installed system. |
| Saved copies | `lumenstep-restore` | See [restore/README.md](../restore/README.md). |
| Updates | Debian's archive and `lumenstep-archive` | An installed system updates from `deb.debian.org` and from LumenStep's signed archive. The build checks the archive key against the one `docs/install.sh` pins. |

## Design

The installer is a native LumenKit app over a proven engine. It never arranges a drive or installs a boot loader itself.

```
Install LumenStep (installer/app, GNUstep)       asks one question per page, runs as the live user
   │  JSON lines over a pipe, password on stdin only
engine (installer/engine/engine, Python, root)   checks the request, holds one lock, keeps the log
   │  starts, out of sight
Calamares 3.3.14 from Debian                     does all the work with its stock modules
   └ lumenpilot (installer/engine/Pilot.cpp)     stands in for Calamares' pages: hands it the answers,
                                                 reports progress and the outcome
```

Calamares was evaluated first, as asked, and chosen: it is in Debian 13, its partition module is the KDE Partition Manager core that Debian and many other systems ship, and its job list covers everything from the layout to the signed boot chain. Its own pages do not meet the brief (they speak of partitions and mount points), so it runs with `QT_QPA_PLATFORM=offscreen` and LumenStep draws every screen. `lumenpilot` is the one piece of C++: a Calamares view module, built against Debian's Calamares in `installer/Containerfile.engine`, that takes the place of the stock `partition` pages. It calls the same core functions the stock pages call. The ISO build fails if the Calamares on the image is not the version the module was built against.

The engine's reports are `probe`, `started`, `progress`, `failed` and `done`. A `failed` report says what is known about the drive: `untouched`, `changed` or `unknown`. The app only ever says "nothing on your drive was changed" for `untouched`.

### The flow

| Page | Decision | Default |
| --- | --- | --- |
| Welcome | Install, or keep exploring | Install |
| Language | Shown when the app has more than one translation. English only today. | |
| Keyboard | Layout, with a field to try it | The live session's layout |
| Internet | A Wi-Fi network. Skipped when already online. With no network it says so and goes on. | |
| Name | Full name. The sign-in name is proposed and can be changed. | |
| Password | Twice | |
| Where are you? | Sets the clock | Guessed when online |
| Drive | Which drive, described by brand, size and what is on it | The only usable drive |
| Confirm | Names the drive and exactly what will be erased. **Erase and Install** is the page's one red button and answers a second after the page appears. | **Go Back**, which holds focus, Return and Escape |
| Installing | Nothing to decide. The desktop stays usable. | |
| Done | Restart now, or later | Restart Now |

Every way the flow can stop has its own page with what happened, what to do next and **Save Details…**. The saved report holds the engine's log and what the engine found, with serial numbers and password hashes removed.

### Safety rules and where they are enforced

| Rule | Enforced by |
| --- | --- |
| Nothing is written before the confirmation | The app starts the engine's `install` only from the confirmation page's **Erase and Install**. `probe` opens drives read-only. The VM tests count write requests on the virtual drive and require zero up to that moment, and on every stop page. |
| The USB drive is never a target | The engine finds the drive the live system runs from (and any drive holding part of it) and leaves it out of the list. A request that names it is refused. |
| The drive is still the one that was shown | The request carries the drive's path, size and model. The engine compares them with what is there now and refuses a mismatch. |
| Stop when it isn't safe | Too small, no UEFI, not started from the USB drive, a drive in use: each is a stop page. The engine never picks a fallback. |
| One install at a time | A lock in `/run/lumenstep-installer`. The app keeps its window and refuses to quit while installing, and holds a sleep inhibitor. |
| Secrets | The password goes to the engine on standard input, never in arguments or the environment, and is left out of both logs. |

## Drive layout

The layout matches the maintainer's own Debian 13 machine, so the installed system and the system it is developed on behave alike.

### What that machine has

Installed with the Debian installer on an NVMe drive, GPT:

| Partition | Use |
| --- | --- |
| `nvme0n1p1`, 976 MB FAT32 | EFI system partition at `/boot/efi` |
| `nvme0n1p2`, Btrfs | Everything else |
| `nvme0n1p3`, 31.3 GB | Swap, the size of memory |

The Btrfs file system holds six subvolumes at its top level (IDs 256 to 261), each mounted with `defaults,noatime,compress=zstd:1,subvol=<name>`:

| Subvolume | Mounted at | Why it is separate |
| --- | --- | --- |
| `@rootfs` | `/` | The system. This is what a saved copy holds. |
| `@home` | `/home` | People's files. Never part of a copy, never restored. |
| `@snapshots` | `/.snapshots` | The copies themselves, so they survive a restore. |
| `@log` | `/var/log` | Logs from before a restore stay readable after it. |
| `@cache` | `/var/cache` | Downloaded packages and caches are not worth copying. |
| `@containers` | `/var/lib/containers` | Container images are large and rebuilt on demand. |

The kernel starts with `rootflags=subvol=@rootfs`. Nothing is encrypted. Secure Boot is off on that laptop for unrelated reasons.

Snapshot tooling: snapper 0.10.6 with one configuration, `root`, for `/`. Debian's package provides `/etc/apt/apt.conf.d/80snapper`, which takes a `pre` and a `post` snapshot described `apt` around every APT run, and the `snapper-timeline`, `snapper-cleanup` and `snapper-boot` timers. The configuration keeps 5 hourly and 7 daily timeline snapshots, 15 numbered ones (10 marked important), stops at half the drive (`SPACE_LIMIT="0.5"`) and keeps a fifth free (`FREE_LIMIT="0.2"`). Btrfs Assistant 2.1.1 is installed for browsing and restoring (`btrfs-assistant -l`, `-r <index>`), and `btrfsmaintenance` for scrub and balance. `grub-btrfs` is not in Debian 13, so that machine has no boot-menu entries for snapshots.

### What the installer makes

The same, on whichever drive is chosen:

| Partition | Size | Use |
| --- | --- | --- |
| 1, FAT32, labeled `EFI` | 1 GiB | `/boot/efi`, mounted with `umask=0077` |
| 2, Btrfs, labeled `LumenStep` | The rest | The six subvolumes above, same options |
| 3, swap | See below | |

Swap is the size of memory where the computer can hibernate, so that hibernation has room. Where it cannot, which includes every computer with Secure Boot on because the kernel then refuses to hibernate, it is Calamares' modest size of at most 8 GiB.

The firmware entry is `debian` and the files are Debian's signed `shimx64.efi` and `grubx64.efi`, so Debian's own updates keep maintaining them. A whole-drive install also writes the same files to `EFI/BOOT`, the path every UEFI computer falls back to. `os-prober` is enabled so another system on the computer stays in the startup menu.

Saved copies are turned on as the last step of the installation, with the snapper settings listed above, and the first copy is the system exactly as installed. `lumenstep-restore` adds what that machine lacks: a pinned `grub-btrfs` for the startup menu, and a restore screen.

## Tests

`./lumen iso-test` runs these in QEMU with OVMF. Secure Boot is enforcing in every one, with Microsoft's standard keys and nothing enrolled. Keys go in through an emulated USB keyboard, and every screen is saved under `build/iso/test/<scenario>/shots`. A test agent is handed to the guest's systemd through firmware credentials, so nothing in the ISO exists for the tests.

| Scenario | What it proves |
| --- | --- |
| `live` | The ISO starts a working desktop under Secure Boot, with the installer open and no swap in use. No write reaches the internal drive. |
| `install` | With no network: every page by keyboard, zero writes before the confirmation, installation, restart without the USB drive, sign-in, and the installed system's layout, accounts, time zone, Secure Boot state and first saved copy. |
| `restore` | APT removes an app, saving a copy before and after on its own, and the change is undone from the desktop with an administrator's password. Then the desktop is broken so it cannot start. A copy of the broken desktop, chosen from the startup menu, asks in plain text and is left alone. The copy from before is restored from the startup menu. After each restore the system starts and is checked again. |
| `small` | A drive too small to install on stops the flow with a next step, a saved report and zero writes. |
| `failure` | The drive disappears while the system is being copied. The app stops with what happened, says the drive may have changed, saves a report without the password, and the live desktop keeps working. |

Only image files below `build/` are ever attached to a machine. `iso/vm.py` refuses any other path, and anything that is not a regular file, before QEMU starts.

`./lumen installer-test` covers what a VM cannot do cheaply: every page in light, dark, compact and Reduce Motion, Wi-Fi with a wrong and a right password, a second language, and each stop page, against stand-in helpers. `restore/app/ui-test` does the same for Restore LumenStep.

## Not done yet

- **Install beside another system** (milestone 2): keeping Windows or another Linux, with the checks for BitLocker, hibernation and Fast Startup, and low space. Today the installer only uses a whole drive, and says what is on the drive before erasing it.
- **Encryption**, including TPM-backed unlocking.
- **Translations.** The app picks up any `.lproj` it is given and shows the language page when there is more than one.
- **arm64**, legacy BIOS, and building the ISO in CI.
