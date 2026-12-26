# Fork a running LumenStep desktop

This developer experiment runs entirely inside a disposable computer. It uses the desktop packages, kernel and userspace from the local ISO build. The source desktop and both forks use a made-up account. No host drives or personal profiles are attached.

On amd64, use a normal account with access to nested KVM, rootless Podman, QEMU with GTK, qemu-img and OVMF. Allow 8 GiB of RAM for the outer VM plus host overhead. The first run needs network access to add QEMU and virtiofsd to a temporary container using the ISO build’s Debian package lists.

```sh
# If localhost/lumen-iso-live is missing, build it with ./lumen iso first.
virtual-machines/fork/test --interactive
```

Wait for both Editor windows. Switch between the QEMU windows inside the source desktop and try editing the same document in each. Return to the launching terminal and press Enter to discard both forks and check the original. Closing the outer window ends the experiment early. Everything inside is disposable.

Run `virtual-machines/fork/test` for the automated version. It saves screenshots and diagnostics under `build/fork/`. The cached sparse Btrfs disk holds one installation. Each run starts the outer VM on a fresh QCOW2 overlay. Removing the build directory for this experiment between runs drops the cache.

## What it checks

1. Sign in via greetd to a running system with the installer’s separate `@rootfs` and `@home` subvolumes. Seed a document and a large Dock preference.
2. Take read-only snapshots of both subvolumes. Make two writable snapshot pairs from those same baselines. Each nested QEMU runs as the test user with its own two virtiofsd exports, no virtual disk and no network adapter.
3. Boot the source kernel with a small extra initramfs-tools script to mount the fork root. Each fork has its own mount table, hostname and machine ID. Sign in again and check the copied files, preference and desktop package.
4. Wait for both shells before letting either change anything. Remove Nano in A and install a local test package in B. Write different values in the same system and personal paths. Check the results inside each guest and open the documents in Editor.
5. Stop QEMU and the file servers, delete all six snapshots and check the original files, package state, shell process and remaining subvolumes.

## Limits

This tests filesystem state. Applications start fresh. Root and home are captured in sequence, so a busy database or a package transaction could be inconsistent. The fixture has one account and omits the separate cache, logs, container storage and restore history. The guests see virtiofs and boot a supplied kernel, so bootloader changes and boots into newly installed kernels are outside this test.

Keep this harness confined to its disposable VM. It trusts the fixture, enables automatic sign-in and uses a root test agent there. A real installation needs authorization, a policy for credentials and other users’ data, safe handling of guest-controlled files, disk limits and cleanup after crashes. Offline mode alone cannot protect secrets copied into a guest.
