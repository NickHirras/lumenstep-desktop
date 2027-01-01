# Apple Silicon development

The first target is the 16-inch M1 Pro MacBook Pro (MacBookPro18,1,
apple,j316s) and an external PNY RP60 2 TB over USB. Native installation
is experimental and has not been qualified. The regular ARM64 ISO is for
UEFI machines and VMs. Its installer refuses Apple device trees before
probing drives. Never use its erase or alongside path to prepare a Mac.

Run the [read-only Mac check](preflight/README.md) in internal macOS before
connecting a second drive. Keep a verified backup of both drives.

## Startup check

On native ARM64 Linux with rootless Podman, curl and GnuPG, run
`bash mac/build` from the repository root. Alternatively dispatch **Mac
developer images** on main. It builds a diagnostic EFI application in
`build/mac/probe/EFI/BOOT/BOOTAA64.EFI`, with a package manifest and
checksums. The workflow only uploads test artifacts. Verify with
`shasum -a 256 -c SHA256SUMS` in the extracted folder on macOS. These
checksums detect corruption. Use only a trusted build.

The builder verifies the Ubuntu Asahi PPA key against the reviewed key
fingerprint F5BFDB467341BF02DBC113AB39CC27E17A201624 and pinned key bytes.
The [Ubuntu Asahi archive](https://launchpad.net/~ubuntu-asahi/+archive/ubuntu/ubuntu-asahi)
supplies the kernel. Review the firmware scripts and read-only mount changes
again if the initramfs hook refuses an updated package. Run
`sh mac/probe/test` for synthetic disk detection.

The EFI program contains GRUB, the 16 KiB Asahi kernel and its own
initramfs. It requires an existing [Asahi UEFI environment](https://asahilinux.org/docs/alt/policy/)
with compatible device trees and locally extracted firmware. Apple's startup
picker cannot boot this file directly. Setting up that environment changes
internal storage and boot policy. Keep that step separate from testing or
preparing removable media. Do not manually delete or resize Apple partitions.

In a qualified UEFI environment the EFI directory belongs on a separate FAT
USB stick, never on the PNY or the macOS ESP. The check reads vendor firmware
from the system ESP, waits for USB and displays model, firmware and disk status.
It lists USB IDs, link speeds, storage drivers and whole disk sizes. The
report refreshes every five seconds on changes. If the PNY is missing,
try another direct port and photograph both reports. Leave the startup
stick in place. The check never starts the desktop or installer.
Require the expected board, firmware manifest and one matching UAS drive at
the expected capacity before proceeding. A successful probe still leaves
root mounting, updates, suspend and recovery unverified.

### Cold boot check

On the first j316s test, reconnecting the RP60 after startup brought it
online at 10 Gb/s with UAS. It stayed absent through a cold boot with
the same cable attached. U-Boot counted two USB storage devices. Delaying
the CD321x driver left Linux with neither drive, even after reconnecting.
The diagnostic uses automatic driver loading again and records CD321x
events in memory. Photograph the controller bindings, partner states,
buses, warnings and disks before and after reconnecting the PNY. Require
repeatable detection without reconnecting before relying on an external
root. Never disconnect a mounted root drive.

The v4 diagnostic detected the RP60 without reconnecting on four successive
cold boots on one j316s. It preloads tps6598x-core and traces events before
udev. These observations do not establish which change mattered. The desktop
initramfs follows the same order and disables the events before handoff.

## Desktop payload

Dispatch **Mac developer images** on main after **Ubuntu packages** passes
for that commit. The build checks the ARM64 bundle with `iso/packages-from`
and uses it as the only LumenStep package source during desktop installation.
Before indexing it, `mac/dev_packages.py` gives the packages, their exact
dependencies and the session version marker the same local suffix with a
UTC timestamp and the short commit ID. This keeps APT from replacing a
development build with older files carrying the same release number.
The next higher release revision upgrades it through the signed archive.
The original CI bundle stays unchanged.
Check `source-commit` in the artifact and `/usr/share/lumenstep/mac-source-commit`
in the image. Select `probe_only` for independent diagnostic builds.

Extract a trusted mac-rootfs artifact into `build/mac/rootfs`. On Linux with
rootless Podman, GNU tar, zstd, grub-common, util-linux, dosfstools, mtools
and e2fsprogs, run `bash mac/image` as a normal user. An optional argument
selects another artifact directory. The command verifies checksums, builds
a new sparse regular file in a private directory under `build/mac` and
checks the partition table, EFI executable and root UUID. No disk device
or loop mount is used. The tarball itself is not a disk image.

The prototype has a 511 MiB FAT ESP and a 16 GiB unencrypted ext4 root.
It lacks the usual Btrfs snapshots. GRUB finds the external root by UUID
and reads the kernel and initramfs from it. Neither ESP is in fstab.
The first-start account helper is armed. Test the image as a USB disk in
a disposable ARM64 VM with 16 KiB page support and Secure Boot disabled.
A larger target needs its backup GPT relocated and the partition and
filesystem expanded. Do not copy the staged `/boot/lumenstep/boot.bin`
onto the Mac's internal EFI partition.

## Bluetooth across sleep

On the 16-inch M1 Pro (j316s), the Broadcom Bluetooth controller can stop
answering HCI commands on wake. The Mac image enables
`lumen-mac-bluetooth.service` for system sleep. It detaches only the powered
14e4:5f71 Bluetooth function before suspend and binds it again on resume.
Bluetooth devices cannot wake the Mac while detached. Use the lid or built-in
keyboard. Closing the lid while docked without suspending leaves Bluetooth alone.

Only paired, trusted HID devices connected before sleep are candidates for
explicit reconnect. BlueZ retains the bonds. Check `journalctl -b -u
lumen-mac-bluetooth` and `bluetoothctl devices Connected` after wake.
To disable the workaround while awake, run
`sudo systemctl disable lumen-mac-bluetooth.service`.

## Bluetooth at sign-in

On j316s, `lumen-mac-inputs.service` runs when BlueZ starts, independently
of the greeter. It waits briefly for the built-in adapter and its saved
devices, then requests connections for bonded, paired, trusted keyboards,
mice and touch surfaces advertising a Bluetooth HID service. It leaves
blocked devices and powered-off Bluetooth alone. No user session is needed.
To opt out, run `sudo systemctl disable lumen-mac-inputs.service`.

For a cold-boot check, pair both inputs first, then reboot with the lid open.
Wait at the greeter and try both before signing in. Compare the kernel input
registration times with the login time in `journalctl -b -o short-monotonic`.
Test a closed-lid restart separately with AC and HDMI attached. Bluetooth
starts in Linux and cannot control the earlier Apple or U-Boot menus.
