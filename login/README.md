# Debian 13 login preview

LumenStep runs as the signed-in seat user on a Wayland compositor with XWayland disabled. **Use a disposable Debian 13 amd64 VM.** The preview has no screen lock or persistent user profile. It uses a private home, sample documents and an offline Store. Everything saved inside the preview disappears at logout.

## Build and test

Run these from the checkout on an amd64 Linux machine with rootless Podman and Python 3.

```sh
./lumen packages
./lumen session-test
```

The first command writes 14 local packages under `build/packages/` without installing anything. The second rebuilds them and requires QEMU for x86-64, e2fsprogs, GnuPG, dpkg-dev and gzip. KVM is recommended. The Debian image build needs internet access. The test guests run without a network and use cached Debian packages. Allow several GB for images and the sparse disk in `build/login/`.

The test makes a temporary signing key and a fifteenth package, `lumenstep-archive`, for a read-only local repository. Two fresh snapshots install it, reject a modified index, refresh the signed repository and ask APT for one profile with recommendations disabled. The test invokes the session entry through greetd on tty7, checks for XWayland, captures the desktop, launches each available dock app in the full profile, selects **LumenStep → Log out**, checks the original GTK settings and purges the LumenStep packages. Logs and screenshots are under `build/login/`. The full-session capture in `build/login/login-desktop.png` supplies the README image at `docs/screenshots/login.png`. The temporary key is discarded. Never publish the test repository.

## Install local builds in a VM

Copy the contents of `build/packages/` into an empty directory on a Debian 13 VM with a Wayland-capable display manager, systemd-logind, working graphics and unprivileged user namespaces. From that directory, choose one command.

```sh
# Minimal session
sudo apt install ./lumenstep-{session,compositor,shell,runtime,theme}_*.deb

# Full desktop with all applications
sudo apt install ./lumenstep-{desktop,session,compositor,shell,runtime,theme,calendar,contacts,controls,files,mail,store,textedit}_*.deb
```

Select **LumenStep (Preview)** in the session chooser. The packages leave the default session unchanged. Log out before removing the preview. Run `sudo apt purge '?name(^lumenstep-)'` to remove all LumenStep packages, including the optional repository configuration. Review the proposed changes first.

| Package | Contents |
| --- | --- |
| `lumenstep-session` | Login entry, seat launcher and temporary application environment |
| `lumenstep-compositor` | Private labwc and patched wlroots |
| `lumenstep-shell` | Panel, application menus, dock, wallpaper, decorations and sample data |
| `lumenstep-runtime`, `lumenstep-theme` | GNUstep Wayland backend, pasteboard, unified headers, menu bridge and Lumen |
| `lumenstep-files`, `-calendar`, `-contacts`, `-mail` | Integrations with Debian's GWorkspace, SimpleAgenda, AddressManager and GNUMail |
| `lumenstep-textedit`, `-controls`, `-store` | TextEdit, controls gallery and Store preview |
| `lumenstep-desktop` | Metapackage for the session, seven GNUstep apps, Debian FeatherPad and Mousepad, and Qt/GTK integration |
| `lumenstep-kit-dev` | Optional LumenKit header |
| `lumenstep-archive` | Optional APT source and dedicated public key |

The minimal session lists installed launchers only. It can start with no dock applications. Application packages extend the session and do not add global launchers for other desktops. The Store has no privileged installer in this preview. The patched libraries live under `/usr/lib/lumenstep`. The compositor uses a private runtime directory and the application environment uses Bubblewrap and a private D-Bus session. Treat the entire suite as trusted code.

## Signed archive preparation

**No public repository or release key is configured yet.** The planned first download from GitHub Releases is the versioned `lumenstep-archive` package. After verifying the installer against an independently trusted release signature, install it and refresh APT before selecting the desktop.

```sh
sudo apt install ./lumenstep-archive_*_all.deb
sudo apt update
sudo apt install lumenstep-desktop
```

The installer contains a Deb822 source in `/etc/apt/sources.list.d/lumenstep.sources` with `Signed-By` pointing at `/usr/share/keyrings/lumenstep-archive.gpg`. It runs no maintainer scripts. Local desktop packages leave APT configuration alone. Purge the archive package to remove the source and key.

For maintainers, increment [version](version) for each new build. After building and testing, run `bash login/archive FULL_UPPERCASE_SIGNING_KEY_FINGERPRINT` on a trusted signing machine with GnuPG, dpkg-dev and gzip. It stages packages, a signed SHA256 manifest, Packages indexes, Release, Release.gpg and InRelease under `build/archive/`. Keep private keys outside the checkout and container build context. The script performs no upload.

Before publication, audit [upstream licenses and corresponding sources](../LICENSING.md), verify the public key fingerprint through an independent channel, and confirm the Pages URL in [archive](archive). The intended layout uses GitHub Releases for versioned files and GitHub Pages at `https://nickhirras.github.io/lumenstep-desktop/apt/trixie/` for the flat signed archive including the packages. Preserve older package files while updating indexes and publish each version only once.
