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

## Desktop payload

The second build layers the signed Resolute desktop packages on the same
base and exports a filesystem tarball. It is **not a flashable image**.
It has no target UUID, fstab or configured boot volume. The first-start
account helper is armed. The kernel and matching device-tree payload in
`/boot/lumenstep/boot.bin` are for staging only. A Mac-specific installation
and rollback procedure must pair them with the external root. Do not
overwrite the working UEFI environment with an untested payload.
