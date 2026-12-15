# Debian login sessions

LumenStep runs as the signed-in seat user on a Wayland compositor with XWayland disabled. **Use a disposable amd64 VM.** Debian 13 is the stable target. Sid support and the desktop itself are experimental. Set a Linux account password before testing lock and unlock. Keep a working alternative desktop available.

## Choose a session

| Login screen | Nested command | Storage |
| --- | --- | --- |
| **LumenStep** | `./lumen personal` | Your persistent profile in `~/LumenStep/` |
| **LumenStep (Preview)** | `./lumen desktop` | Temporary home with example documents, contacts, events and mail |

The personal session creates a directory accessible only to your user. The installed and nested versions share it. Only one personal session can use the profile at a time. A symbolic link, an existing unrelated directory or permissions other than 0700 will stop startup. If you already have a folder called `~/LumenStep`, back it up and rename it before first use.

Inside the session, `/home/lumen` maps to `~/LumenStep` on Linux. Files opens its Documents folder. Use **Ctrl+S** in TextEdit to save the welcome document. If you remove it, the session opens Files instead when available. The welcome document is created only on first use. Calendar and Contacts start without the demo records. Mail has local folders with sending disabled. Personal sessions can reach the network. They do not sign you in to external accounts.

Save changes before logging out. Confirming logout ends open applications, and unsaved edits can be lost. For a backup, close the session and copy the entire `~/LumenStep/` directory, including hidden files, GNUstep settings, Mailboxes and Documents. Preserve permissions. To restore, close the session and restore the complete directory under your account. Package removal leaves the profile in place.

## Terminal access

In a personal login, choose **Applications → Host Terminal** for a full shell as your Linux user. It can access your real files and services. The existing **Terminal** stays in the private profile. Both use `lumenstep-terminal` and require no separate shell helper installation. Host Terminal is unavailable in previews and nested sessions. See the [Terminal guide](../terminal/README.md) for access and input considerations.

## Power

System Settings → Power shows battery charge, AC power, brightness and lid information when the hardware exposes them. A panel indicator appears on systems with a battery. In an installed personal session the brightness slider and confirmed suspend requests go through the logged-in user’s seat service. Suspend requests require the screen locker to succeed first. Preview and nested sessions are read-only. Lid-close behavior stays under the existing logind policy. Physical backlight and sleep behavior still need hardware testing.

## Network, audio and locking

In an installed personal session, open **System Settings → Network → Wi-Fi networks…** to scan and join a visible open or WPA personal network. Use **Saved** to reconnect or forget a profile. New connections request a user-private profile. Use **Manage connections…** for hidden networks and enterprise authentication.

The installed personal session shares the Linux network namespace, including local services and VPN routes. NetworkManager is optional. Its tray applet, Wi-Fi controls and profile editor require NetworkManager to manage the relevant interfaces. Network changes affect the whole machine and follow its existing authorization policy. The connectivity label reports NetworkManager’s assessment. A local route alone does not prove internet access.

APT normally installs the recommended NetworkManager packages, PipeWire’s PulseAudio service and WirePlumber. Review proposed changes before installing, especially if the machine already uses another network or audio stack. If you deliberately omit recommendations, the panel reports unavailable controls. The shell uses a filtered system D-Bus connection for NetworkManager and the per-user PulseAudio socket for sound. Trusted applications in the profile can access the audio server, including recording devices. The Store remains in transaction preview mode.

Both installed sessions run swaylock on the actual login seat with PAM. The personal session remembers the idle interval in `~/LumenStep/.config/lumenstep-idle`. The preview uses ten minutes. swayidle also requests a lock before sleep and on a logind lock signal. Confirm that locking works with your hardware, account and PAM policy before relying on it. Physical suspend and multiple displays are untested.

Nested windows cannot secure the host. Use your host’s screen lock. `./lumen personal` uses slirp4netns for outbound networking with host loopback disabled. It does not expose the host NetworkManager or audio socket. `./lumen desktop` and the installed preview keep applications offline.

## What APT installs

The desktop depends on the session, PAM and systemd login integration, D-Bus user sessions, polkit with a standalone MATE authentication agent, XDG tools, standard user directories, shared MIME data and the GTK desktop portal. Standard directories are initialized inside the personal profile. The minimal session retains its own smaller set of requirements.

With APT’s default settings the [recommendations](recommends) also cover the following groups.

| Group | Packages and services |
| --- | --- |
| Network and authentication | NetworkManager, Wi-Fi support, BlueZ Bluetooth support and Mako notifications |
| Audio | PipeWire audio or PulseAudio, WirePlumber, RTKit, ALSA utilities and volume controls |
| Printing and discovery | CUPS, IPP over USB, printer settings, Avahi and mDNS |
| Storage | UDisks, udiskie, GVfs backends and FUSE |
| Laptop power | UPower and power profiles, with alternatives for existing TLP or laptop-mode-tools setups |
| Appearance and media | Debian desktop artwork, Noto fonts, color emoji, GStreamer base and good plug-ins, PulseAudio output and libav |

Use `apt -s install` with the file list below to inspect the plan. Add `--no-install-recommends` to skip optional packages. Installing daemons can enable machine-wide services. The private session currently forwards NetworkManager and audio. Automatic mounting, local printer access, Bluetooth controls, power profiles and graphical privilege prompts still need session integration. Installing artwork does not change the LumenStep wallpaper. The packages leave your choice of display manager alone.

## Build and test

| Target | Build | Packages | VM test |
| --- | --- | --- | --- |
| Debian 13 | `./lumen packages trixie` | `build/packages/` | `./lumen session-test trixie` |
| Sid | `./lumen packages sid` | `build/packages-sid/` | `./lumen session-test sid` |

Both commands accept `both` and default to Trixie. Keep the archives separate. The two builds use the same amd64 binaries compiled on Trixie. Sid packages carry a `+sid1` version suffix and [suite-specific dependencies](dependencies.sid). They include a private copy of libdisplay-info.so.2 for the patched wlroots 0.18 compositor. The Sid ProjectCenter integration targets Debian’s 0.7.0-3 package. Recheck the VM tests when Sid changes. Never add a Trixie APT source to Sid to satisfy LumenStep dependencies.

Each build also writes a portable package bundle named `build/lumenstep-<suite>-<version>-amd64.tar.gz`. Extract only the matching bundle, enter its directory and run `sha256sum -c SHA256SUMS` before following the local install steps. Those checksums detect corruption. They do not authenticate the publisher. APT still needs access to the target suite’s Debian repositories.

To test the full recommended package set in a clean disposable container after building, run `bash login/test-defaults` or `LUMEN_SUITE=sid bash login/test-defaults`. This downloads and installs Debian dependencies inside the container and checks for unwanted desktop and login manager packages.

Run these from the checkout on an amd64 Linux machine with rootless Podman and Python 3.

```sh
./lumen packages
./lumen session-test
```

The first command writes local packages under `build/packages/` without installing anything. The second rebuilds them and requires QEMU for x86-64, e2fsprogs, GnuPG, dpkg-dev and gzip. KVM is recommended. The Debian image build needs internet access. The guests use a restricted QEMU network for DHCP and a virtual audio sink. They cannot reach the public internet and use cached Debian packages. Allow several GB for images and the sparse disk in `build/login/`.

The minimal guest also creates two simulated Wi-Fi radios with the kernel’s `mac80211_hwsim` module. One runs a private WPA2 access point. The other joins through the session’s filtered NetworkManager bus as the test account, checks its DHCP address and verifies that the saved profile belongs to that user. The test uses only guest devices and a disposable password.

The full desktop test checks APT’s default installation plan, installs with recommendations disabled, and saves an RTF edit, adds a contact and changes the wallpaper. It signs in again to verify those changes. The test makes a temporary signing key and an additional package, `lumenstep-archive`, for a read-only local repository. Two fresh snapshots install it, reject a modified index, refresh the signed repository and ask APT for one profile with recommendations disabled. The test invokes the session entry through greetd on tty7, checks for XWayland, captures the desktop, launches each available dock app in the full profile, selects **LumenStep → Log out**, checks the original GTK settings and purges the LumenStep packages. Logs and screenshots are under `build/login/` or `build/login-sid/`. The full-session capture in `build/login/login-desktop.png` supplies the README image at `docs/screenshots/login.png`. The temporary key is discarded. Never publish the test repository.

## Install local builds in a VM

Copy the contents of the matching package directory into an empty directory on a VM with a Wayland-capable display manager, systemd-logind, working graphics and unprivileged user namespaces. From that directory, run `sudo apt update` and choose one command in Bash.

```bash
# Minimal session
sudo apt install ./lumenstep-{session,compositor,shell,runtime,theme}_*.deb

# Desktop with standard applications
sudo apt install ./lumenstep-{desktop,session,compositor,shell,runtime,theme,calendar,contacts,controls,files,mail,store,textedit,preview,reader,music,camera,fonts,activity,calculator,dictionary,chess,terminal}_*.deb

# Optional tools after installing the desktop
sudo apt install ./lumenstep-{developer,projectcenter,gorm,kit-dev}_*.deb
```

Select **LumenStep** for a personal login or **LumenStep (Preview)** to explore fictional data. The packages leave the default session unchanged. Log out before removing the desktop. Run `sudo apt purge '?name(^lumenstep-)'` to remove all LumenStep packages, including the optional repository configuration. Review the proposed changes first.

| Package | Contents |
| --- | --- |
| `lumenstep-session` | Login entries, seat launcher and private application environment |
| `lumenstep-compositor` | Private labwc and patched wlroots |
| `lumenstep-shell` | Panel, application menus, dock, wallpaper, decorations and sample data |
| `lumenstep-runtime`, `lumenstep-theme` | GNUstep Wayland backend, pasteboard, unified headers, menu bridge and Lumen |
| `lumenstep-files`, `-calendar`, `-contacts`, `-mail` | Integrations with Debian's GWorkspace, SimpleAgenda, AddressManager and GNUMail |
| `lumenstep-textedit`, `-controls`, `-store` | TextEdit, controls gallery and Store preview |
| `lumenstep-desktop` | Metapackage for the session, GNUstep applications, Debian FeatherPad and Mousepad, and Qt/GTK integration |
| `lumenstep-terminal` | Profile Terminal and personal-login Host Terminal, included in both metapackages |
| `lumenstep-developer` | Developer metapackage for the session, Terminal, ProjectCenter, Gorm, build tools and headers |
| `lumenstep-projectcenter` | LumenStep interface for Debian ProjectCenter 0.7.0, sample and template |
| `lumenstep-gorm` | Gorm 1.5.0 visual interface builder and Fieldnotes sample |
| `lumenstep-kit-dev` | Optional LumenKit header |
| `lumenstep-archive` | Optional APT source and dedicated public key |

The minimal session lists installed launchers only. It can start with no dock applications. Application packages extend the session and do not add global launchers for other desktops. The Store has no privileged installer in this preview. The patched libraries live under `/usr/lib/lumenstep`. The compositor uses a private runtime directory and the application environment uses Bubblewrap and a private D-Bus session. Treat the entire suite as trusted code.

## Application appearance

The session uses its own D-Bus bus and dconf database in the private profile. LumenStep writes the GTK theme and light/dark preference there. Starting with 0.3.5 the personal session uses dconf for live updates. Older GTK preferences stored with the keyfile backend remain on disk and may need to be selected again. The full desktop includes the Qt 6 KDE platform plugin and Breeze palettes. The active palette lives in the session runtime directory so a personal KDE configuration can still take precedence.

The GTK portal backend provides the color preference over the standard Settings interface. Browser tests use independent temporary profiles. The packages do not install a browser or expose host browser profiles.

## Signing keys

Generate a release key locally with [GnuPG](https://www.gnupg.org/documentation/manuals/gnupg/OpenPGP-Key-Management.html). [APT authenticates repository metadata](https://manpages.debian.org/trixie/apt/apt-secure.8.en.html) using OpenPGP. [Let’s Encrypt](https://letsencrypt.org/getting-started/) issues certificates for HTTPS. The two serve different purposes.

For a first manual release on a trusted signing machine, use an encrypted signing key, keep an offline backup of the private key and revocation certificate, and plan rotation before expiry. These example commands generate a key and display its fingerprint.

```sh
gpg --quick-generate-key 'LumenStep Archive Signing' ed25519 sign 1y
gpg --fingerprint 'LumenStep Archive Signing'
```

Use a strong passphrase when prompted. The archive script exports the public key into the installer. Publish its full fingerprint independently so users can verify the first download. Never commit the private key, passphrase or revocation certificate. Keep the release key out of CI while releases are manual.

## Signed archive preparation

**No public repository or release key is configured yet.** The planned first download from GitHub Releases is the versioned `lumenstep-archive` package. After verifying the installer against an independently trusted release signature, install it and refresh APT before selecting the desktop.

```sh
sudo apt install ./lumenstep-archive_*_all.deb
sudo apt update
sudo apt install lumenstep-desktop
```

The installer contains a Deb822 source in `/etc/apt/sources.list.d/lumenstep.sources` with `Signed-By` pointing at `/usr/share/keyrings/lumenstep-archive.gpg`. It runs no maintainer scripts. Local desktop packages leave APT configuration alone. Purge the archive package to remove the source and key.

For maintainers, increment [version](version) for each new build. After building and testing, run `bash login/archive FULL_UPPERCASE_SIGNING_KEY_FINGERPRINT` on a trusted signing machine with GnuPG, dpkg-dev and gzip. It stages packages, a signed SHA256 manifest, Packages indexes, Release, Release.gpg and InRelease under `build/archive/`. For Sid, run `LUMEN_SUITE=sid bash login/archive FULL_UPPERCASE_SIGNING_KEY_FINGERPRINT` and use `build/archive-sid/` at `https://lumenstep.org/apt/sid/`. Keep private keys outside the checkout and container build context. The script performs no upload.

Before publication, audit [upstream licenses and corresponding sources](../LICENSING.md), verify the public key fingerprint through an independent channel, and confirm the Pages URL in [archive](archive). The intended layout uses GitHub Releases for versioned files and GitHub Pages at `https://lumenstep.org/apt/trixie/` for the flat signed archive including the packages. Preserve older package files while updating indexes and publish each version only once.
