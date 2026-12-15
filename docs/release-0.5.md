## LumenStep 0.5

This is an experimental desktop for **amd64 Debian 13 (Trixie)** and Sid. Use Trixie for Google Drive support. If you already have a desktop, keep it available during testing. These downloads contain Debian packages and require access to the matching Debian repositories.

### What changed

- Open **System Settings** from the LumenStep menu or dock. Its Objective-C and GNUstep interface includes search, appearance, displays, audio, network and power controls.
- In **Sound**, select input and output devices, adjust their levels and mute the microphone separately.
- In **Input Devices**, set keyboard layouts and repeat, mouse speed, touchpad gestures and separate TrackPoint speed and acceleration. Layout and Compose changes apply at the next login.
- Tap **Super** to find applications. Pin apps to the dock and drag to reorder them.
- Open **Online Accounts** to connect Google through GNOME Online Accounts. Select a calendar and address book, start sync, then reopen Mail, Calendar and Contacts. Choose **Mount in Files** to browse Drive on Trixie.
- Select **LumenStep (Preview)** at login for an offline session with sample data. The standard session works directly with your Debian home directory.

### Installation

Back up your files first. On Debian 13 amd64 with curl, [review the installer](https://lumenstep.org/install.sh) and run

```bash
curl -fsSL https://lumenstep.org/install.sh | bash
```

The script verifies and installs the LumenStep archive key and APT source, refreshes APT and asks you to confirm the desktop installation. Updates arrive through APT. For Debian unstable only, append ` -s -- sid` after `bash`. If curl is missing, run `sudo apt install curl ca-certificates` first.

For a minimal Debian installation, leave desktop environments unchecked in the Debian installer. With default recommendations, APT installs SDDM and the LumenStep login theme when you have no display manager. Debian installs Xorg for the greeter. LumenStep runs on Wayland. Reboot after a fresh install, then select **LumenStep**. If you already have a Wayland-capable login manager, log out and select the session there.

### Manual alternative

Download the archive matching your suite and SHA256SUMS. Run the following in an empty directory containing the Trixie download.

```bash
sha256sum --ignore-missing -c SHA256SUMS
tar xzf lumenstep-trixie-0.5.0-1-amd64.tar.gz
cd lumenstep-trixie-0.5.0-1-amd64
sha256sum -c SHA256SUMS
sudo apt update
# On a minimal Debian system, include ./lumenstep-sddm-theme_*.deb
# in the same command below if you need a graphical login.
sudo apt install ./lumenstep-{desktop,session,accounts,compositor,shell,runtime,theme,calendar,contacts,controls,files,mail,store,textedit,preview,reader,music,camera,fonts,activity,calculator,dictionary,chess,terminal}_*.deb
```

Review APT's plan, then log out and choose LumenStep. Sid uses the file and directory ending in `sid-0.5.0-1+sid1-amd64`. Checksums detect corrupted downloads. These archives are separate from a signed APT repository.

The account workflow was tested with synthetic data. Live Google sign-in, delivery, remote changes and Drive mounts still need verification. Sid's tested GVfs package lacks the Google backend. Hardware-specific behavior varies.

[Installation and removal](https://github.com/NickHirras/lumenstep-desktop/blob/v0.5.0-1/login/README.md) · [Online Accounts](https://github.com/NickHirras/lumenstep-desktop/blob/v0.5.0-1/google/README.md) · [Development after reinstalling](https://github.com/NickHirras/lumenstep-desktop/blob/v0.5.0-1/docs/recovery.md)
