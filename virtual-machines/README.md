# Virtual Machines

Try another operating system in a window. Virtual Machines makes a private copy of your image. An installer can format the guest’s virtual disk without being given your computer’s drives.

## Install

On a LumenStep desktop, install `lumenstep-virtual-machines` from the matching build. For a [local build](../login/README.md#install-local-builds-on-debian), run this from the package directory after installing the desktop.

```sh
sudo apt install ./lumenstep-virtual-machines_*.deb
```

APT pulls in QEMU, firmware for this computer’s processor, Bubblewrap and the app runtime. Both the desktop and the Lumen console work without this package. The app runs as you. It uses KVM where your account can access it and falls back to slower software emulation. No system virtualization service needs setting up.

## Try a system

1. Download an image from a source you trust. Pick the version for your processor, usually amd64 (x86-64) on a PC or arm64 on an Arm computer. Extract compressed downloads first.
2. Open **Virtual Machines** and choose **Choose Image…**, or drop the file into the library. An **ISO** is a disc for trying or installing a system. An **IMG**, **RAW** or standalone **QCOW2** is an existing virtual disk. Pick a bootable image that works on standard virtual hardware.
3. Give it a name. Leave **Network** set to **Offline** for a local trial. Some installers download most of the system during setup. For those, use **Share this computer’s connection** if you trust the guest. It can then reach services on your computer and local network as well as the internet.
4. Choose **Create and Start**. Copying a large image can take a while. You can cancel from the window or Activities. If you see an installer, follow its steps inside the guest. An ISO gets a new, empty virtual disk. It uses space on your computer as you fill it, up to the limit in **Customize hardware**.
5. After installing, use **Machine → Eject or Insert Disc** or **Eject Disc** in the library. You can put the same disc back when the machine is off. The original download can be moved or removed after the copy completes.

If the image won’t start, first check its processor type. For older PC images, shut down, open **Settings…** and choose **Legacy BIOS**. Memory, processors and network can also be changed while the machine is off. Keep free space for guest writes. Back up important work before deleting a machine.

## Return to the desktop

Click the screen or **Use Keyboard** to type inside the guest. The pointer always moves back to the host controls. Choose **Release Keyboard** or press **Ctrl+Alt+G**. In full screen, **Leave Full Screen** stays at the top. **F11** also switches between views on LumenStep. Use the **…** menu to send F11 or Ctrl+Alt+Delete to the guest.

**Machines** returns to the library. Closing the window leaves running guests in Activities. Select **Show Screen** to return. **Pause** keeps the machine’s memory in use. Before logging out, save your work and shut down inside each guest. **Shut Down** sends a power button request. Check the screen for prompts. **Force Off…** loses unsaved guest work.

Move a stopped machine to **Trash** from its **…** menu. **Restore** brings back the machine and its disk. Only **Delete Permanently…** frees that space. Your original image stays where you put it.

## Scripts, agents and testing

Use [lumen-vm and its JSON API](cli.md) for the full lifecycle, including creating and configuring machines. Open the library with `lumen-virtual-machines`, review a file with `lumen-virtual-machines /path/to/image.iso` or return to a guest with `lumen-virtual-machines --show ID`. The [Lumen console](../docs/console.md#virtual-machines) offers `/vm` and `lumen vm list`. Desktop MCP exposes `vm_list`, `vm_show` and revision-checked `vm_control`. These tools can start, pause, resume and request shutdown. They have no guest keyboard, disk or screen access.

From a checkout, run `./lumen packages` then `./lumen virtual-machines-test`. The test uses local packages, disposable images and an isolated Wayland session. No ISO download or host guest library is needed.
