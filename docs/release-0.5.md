## LumenStep 0.5

This is an experimental desktop for **amd64 Debian 13 (Trixie)** and Sid. Use Trixie for Google Drive support. Keep your existing desktop and a Wayland-capable login manager available. These downloads contain Debian packages and require access to the matching Debian repositories.

### What changed

- Open **System Settings** from the LumenStep menu or dock. Its Objective-C and GNUstep interface includes search, appearance, displays, audio, network and power controls.
- In **Sound**, select input and output devices, adjust their levels and mute the microphone separately.
- In **Input Devices**, set keyboard layouts and repeat, mouse speed, touchpad gestures and separate TrackPoint speed and acceleration. Layout and Compose changes apply at the next login.
- Tap **Super** to find applications. Pin apps to the dock and drag to reorder them.
- Open **Online Accounts** to connect Google through GNOME Online Accounts. Select a calendar and address book, start sync, then reopen Mail, Calendar and Contacts. Choose **Mount in Files** to browse Drive on Trixie.
- Select **LumenStep (Preview)** at login for an offline session with sample data. The standard session works directly with your Debian home directory.

### Installation

Back up your files first. On Debian 13 amd64 with curl and a graphical login manager, [review the installer](https://lumenstep.org/install.sh) and run

```bash
curl -fsSL https://lumenstep.org/install.sh | bash
```

The script verifies and installs the LumenStep archive key and APT source, refreshes APT and asks you to confirm the desktop installation. Updates arrive through APT. For Debian unstable only, append ` -s -- sid` after `bash`. If curl is missing, run `sudo apt install curl ca-certificates` first. Keep a fallback desktop. Log out and select LumenStep.

### Manual alternative

Download the archive matching your suite and SHA256SUMS. Run the following in an empty directory containing the Trixie download.

```bash
sha256sum --ignore-missing -c SHA256SUMS
tar xzf lumenstep-trixie-0.5.0-1-amd64.tar.gz
cd lumenstep-trixie-0.5.0-1-amd64
sha256sum -c SHA256SUMS
sudo apt update
sudo apt install ./lumenstep-{desktop,session,accounts,compositor,shell,runtime,theme,calendar,contacts,controls,files,mail,store,textedit,preview,reader,music,camera,fonts,activity,calculator,dictionary,chess,terminal}_*.deb
```

Review APT's plan, then log out and choose LumenStep. Sid uses the file and directory ending in `sid-0.5.0-1+sid1-amd64`. Checksums detect corrupted downloads. These archives are separate from a signed APT repository.

The account workflow was tested with synthetic data. Live Google sign-in, delivery, remote changes and Drive mounts still need verification. Sid's tested GVfs package lacks the Google backend. Hardware-specific behavior varies.

[Installation and removal](https://github.com/NickHirras/lumenstep-desktop/blob/v0.5.0-1/login/README.md) · [Online Accounts](https://github.com/NickHirras/lumenstep-desktop/blob/v0.5.0-1/google/README.md) · [Development after reinstalling](https://github.com/NickHirras/lumenstep-desktop/blob/v0.5.0-1/docs/recovery.md)
