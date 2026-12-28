# Virtual Machines

Try another operating system in a window. Virtual Machines can download a verified installer or make a private copy of your image. An installer can format the guest’s virtual disk without being given your computer’s drives.

## Install

On a LumenStep desktop, install `lumenstep-virtual-machines` from the matching build. For a [local build](../login/README.md#install-local-builds-on-debian), run this from the package directory after installing the desktop.

```sh
sudo apt install ./lumenstep-virtual-machines_*.deb
```

APT pulls in QEMU and UEFI firmware for both **amd64** and **arm64**, Bubblewrap, trusted certificates for HTTPS, the PulseAudio client library and the app runtime. Both the desktop and the Lumen console work without this package. The app runs as you. It uses KVM where your account can access it for your computer’s own architecture and software emulation (TCG) for the other architecture or when KVM is unavailable. No system virtualization service needs setting up.

## Try a system

1. Open **Virtual Machines**. Choose **Download a System…** (Ctrl+D) to browse verified installers. The selector starts on **This computer** and lets you switch to systems made for the other kind of processor, **Arm** (arm64) or **Intel or AMD** (amd64); the catalog includes LumenStep on amd64 and Ubuntu, Debian and Alpine on both amd64 and arm64. A system made for the other kind runs with software emulation, which is slower. Browsing works offline. Select a system and choose **Continue** to review the source, size and suggested settings.
2. Already have a file? Choose **Choose File…** (Ctrl+O) or drop it into the library. An **ISO** is a disc for trying or installing a system. An **IMG**, **RAW** or standalone **QCOW2** is an existing virtual disk. Extract compressed files first. The app looks for a system name and processor type without mounting the image. A filename is only a hint. Confirmed AMD64 and ARM64 images automatically pick the matching architecture (running the other with software emulation); if an image doesn’t lock the architecture, you can pick it as **Made for** under **Customize hardware**. Unsupported bootloaders such as 32-bit-only UEFI images are rejected before copying.
3. Review the name. **Customize hardware** lets you change the architecture (when the image allows either), suggested memory, processors, startup firmware on AMD64 machines and disk limit for an installer. A new virtual disk uses space as you fill it.
4. Leave **Network** set to **Offline** for a local trial. This computer can download an installer while the guest stays offline. Debian’s network installer needs internet access to install a desktop. Choose **Use this computer’s connection** only if you trust the guest. It can then reach services on your computer and local network as well as the internet.
5. Choose **Download and Start** or **Create and Start**. The app checks the size and checksum of a catalog download before using it. You can cancel from the window or Activities. Once a local copy finishes, you can move or remove your original file.

Follow the installer inside the guest. If it asks you to remove the disc, choose **Installation Finished… → Eject Disc** and follow its restart instructions. If you already shut down the guest, choose **Installation Finished… → Eject and Start** in the library to boot from its virtual disk. **Insert Disc** puts the installer back while the guest is off.

If a machine won’t start, open **Startup Help** in its details or the screen’s **…** menu. It checks the attached disc, free space and settings. For an older PC image, shut down, open **Settings…** and set **Start as** to **Older systems (BIOS)**. Memory, processors and network can also be changed while the machine is off.

## Return to the desktop

Click the screen or **Use Keyboard** to type inside the guest. While captured, desktop shortcuts such as **Alt+Tab** and **Super** go to the guest; the pointer always moves back to the host controls. Choose **Release Keyboard** or tap **Left Ctrl+Alt** (with no other key pressed) to return to LumenStep. In full screen, **Leave Full Screen** stays at the top. **F11** also switches between views on LumenStep. Use the **…** menu to send F11 or Ctrl+Alt+Delete to the guest.

**Machines** brings the library forward. Each guest has a separate window. The selected machine shows a silent live preview. Closing a screen or the library leaves running guests in Activities. Select **Show Screen** to return. **Pause** keeps the machine’s memory in use. Before logging out, save your work and shut down inside each guest. **Shut Down** sends a power button request. Check the screen for prompts. **Force Off…** loses unsaved guest work. A machine shown as **Not responding** is on and doesn’t answer: wait a moment and refresh, or choose **Force Off…** in More Actions. **Being copied** means that a restore point or a duplicate is being made from it.

## Sound, display and screenshots

**Mute** silences this window. **… → Match Window Size** asks a compatible guest to adjust its resolution. Other guests, including most startup screens, scale to fit. To change either default, shut down the machine and open **Settings…**. Guests have a playback device only. They cannot record your microphone through it.

Choose **View → Save Picture of Screen** or the picture button. With the keyboard released you can also use **Ctrl+S**. The PNG contains the guest’s screen at its original resolution, without window controls or anything else on the desktop. It goes into the screenshot folder you chose in LumenStep, normally Pictures. It leaves the clipboard alone.

## Share one item at a time

While the machine is shut down, open **Settings…**. Turn on **Share text**, **Send files**, or both. Each is off by default. Start the machine and sign into a desktop that runs **spice-vdagent**. On Debian guests the package has the same name. Some guest desktops or installation screens do not support these actions.

Use **…** in the guest window or the **Share** menu. Each transfer has its own review.

* **Send Copied Text…** offers the text you just copied on this computer. Confirm, then paste inside the guest within 30 seconds. Any application in that guest could read the text.
* **Get Text…** waits for you to copy text inside the guest. Copy it again if it was already selected. Review the result before replacing this computer’s clipboard. Both directions accept plain text up to 64 KiB.
* **Send File…** gives the guest a copy of one regular file up to 512 MiB. Look in the guest’s Downloads folder. The guest chooses the destination. No host folder is mounted and there is no automatic return path.

## Clone this computer

Choose **Machine → Clone This Computer…** (Ctrl+K). Give the copy a name, choose what happens after shutdown and select **Clone and Start**. Approve the system copy as an administrator. Apps start fresh. The computer you’re using keeps running.

* **Keep in Library** saves the clone between boots. It starts as an offline sandbox. You can make restore points, create other sandboxes from it and move it to Trash. **Keep Sandbox…** turns it into a regular virtual machine.
* **Delete Permanently** discards the entire clone when it powers off, including after a crash. Closing the window leaves it running. A restart within the guest keeps the same disk until QEMU exits.

### What comes with you

Select **Include my files and app settings** to bring your saved work into the clone. Save open documents and close apps with active databases first. The system and home snapshots are taken in sequence. Running processes and unsaved changes don’t transfer. The clone keeps your username and home path so that saved links, project paths and preferences still work. Your documents, projects, hidden files and app data such as `.config`, `.local/share` and `GNUstep/Defaults` are independent copies. Editing a file or changing a setting in either place leaves the other alone.

**Treat a personal clone like a backup of private data.** The guest signs in automatically and has passwordless sudo. Anyone with the virtual disk can read its contents. Apps and copied startup scripts can access the copied files. App profiles, shell history and projects may still contain tokens, private keys and saved sign-ins, even offline. Consider this before enabling guest commands or networking. To set a guest password for unlocking, run `sudo passwd "$USER"` inside the clone.

* Only files owned by the requesting account in its standard `/home/username` folder on `@home` are eligible. Links are copied as links. Other accounts, mounted drives, nested subvolumes, sockets and devices stay behind.
* The copy skips the Virtual Machines library, standard caches, Trash, container storage and common credential locations including `.ssh`, `.gnupg`, desktop keyrings and selected browser cookies and password stores. See the [exclusion list](clone/personal.py). Some apps may ask you to sign in again.
* Leave the box unchecked for a fresh account named `clone` with only your Dock size and hiding preference. This is the default for both lifetimes.

Both modes copy the running kernel, public files of system packages under `/usr`, package records and selected system configuration. The host login password, local software in `/usr/local` and repository configuration stay behind. Software can include private information in its installed files. Apps that need custom services or extra data may need setup again. The clone has no configured package sources.

Cloning requires KVM on an amd64 installation with the LumenStep Btrfs layout, an installed running kernel and no package changes in progress. Short-lived read-only snapshots supply a standalone UEFI disk. Allow space for two copies of the included data during creation. A system-only disk is 32 GiB. A personal disk is sized at creation from the included files, with a minimum of 32 GiB, extra space for changes and a limit of 420 GiB of input. Both modes support up to 26 GiB of system package files. The sparse disk uses ext4, so it can survive a restore of the original computer and cannot itself be the source of another Btrfs system clone.

## Try changes in a sandbox

Select a shut-down machine or one of its restore points. Choose **Machine → Create Sandbox…** (Ctrl+B). The sandbox gets an independent copy of the guest disk, including its accounts, credentials and files. Use a clean base image when granting tools access. Changes in the sandbox stay separate from the original.

The sandbox is offline, with clipboard and file sharing disabled. You can use it normally without giving any tool access. For automation, install **qemu-guest-agent** inside the base system before making the copy. Shut down the sandbox, open **Settings…**, turn on **Let tools run programs** and start it. Programs can run as administrator inside the sandbox and return their output. See the [command API](cli.md#disposable-environments) for examples.

A sandbox stays in the library across restarts. Shut it down and choose **… → Keep Sandbox…** to turn it into a regular machine in which tools can’t run programs. **Discard Sandbox to Trash** moves the whole copy to the system Trash, where Files can restore it. Neither choice modifies the original.

## Save a place to come back to

Shut down the guest. Choose **Restore Points → Create Restore Point…** and give it a name such as *Fresh install*. The timeline lists the newest points first, including when you made each one and how much space it uses.

* **Restore…** returns the disk, firmware, attached disc, memory and processor settings to that moment. The machine keeps its current name and network setting. Virtual Machines first keeps your current state as **Before restore**. Select that point to go back again.
* **New Machine from Point…** makes an independent copy and leaves the original alone. For a copy of the current state, choose **Machine → Duplicate…** instead. Copies start shut down, offline, with no restore points. Files and accounts inside the guest are copied too.
* **Delete Point…** permanently removes just that point after review. It works on a full disk too, and frees the point’s space at once. A machine can hold up to 64 points. When it is full, choose which point to remove before saving or restoring another one.

**Disk size** is the disk size the guest sees. **Space it uses here** includes the space allocated to the disk, installer copy, settings and all restore points. A nearly empty 64 GiB disk can use very little space. This measurement cannot tell how much free space the guest sees inside its own filesystem.

Saving and restoring copy disk data and can take time. Cancel from the window or Activities. Keep separate backups of important files. A restore point lives on the same drive as its machine.

## Trash

Choose **… → Move to Trash** on a stopped machine. Its settings, private disk, restore points and installer copy move together to your computer’s Trash. The image you started with stays where you put it. When the disk is too full for that, the machine stays where it is and Virtual Machines says so. It then also offers **Delete Permanently**, which needs no free space.

To get the machine back, open **Files → Trash**, right-click **Name (Virtual Machine)** and choose **Restore from Trash**. It reappears in Virtual Machines, ready to start. You can also choose **View → Trash** in Virtual Machines and click **Restore**. Both apps show the same machines.

A machine in Trash still uses disk space. **Delete Permanently…** removes that machine, its disk and all its restore points. **Empty Trash…** in Files also deletes the other items in the review. You can’t recover a machine after permanent deletion.

## Scripts, agents and testing

Use [lumen-vm and its JSON API](cli.md) for the full lifecycle, including creating and configuring machines. Open the library with `lumen-virtual-machines`, review a file with `lumen-virtual-machines /path/to/image.iso` or return to a guest with `lumen-virtual-machines --show ID`. The [Lumen console](../docs/console.md#virtual-machines) offers `/vm` and `lumen vm list`. Desktop MCP can inspect resources, list the catalog, download a reviewed installer, create an offline machine from a reviewed image, finish installation on a stopped guest, duplicate a machine, save or restore a point and control power. In a Safe Mode Assistant thread, you can approve a command in an opted-in sandbox. Its output can include guest files. The VM tools cannot switch on access, send keystrokes, read the screen or clipboard, or permanently delete machines or points.

From a checkout, run `./lumen packages` then `./lumen virtual-machines-test`. The test uses local packages, disposable images and an isolated Wayland session. No ISO download or host guest library is needed.

Run `virtual-machines/fork/test --clone` after `./lumen packages` with a matching local ISO build image, nested KVM and the [fixture prerequisites](fork/README.md). It exercises authorization, data exclusions, two concurrent desktops, reopening and automatic deletion inside a disposable computer. Only that outer VM receives a test polkit rule.

### Fork a running desktop (experiment)

For an earlier approach, the [fork proof of concept](fork/README.md) boots two writable copies of a running LumenStep desktop in separate KVM windows. Run `virtual-machines/fork/test --interactive` to try it on a disposable computer made from the ISO build. It runs separately from the installed app.
