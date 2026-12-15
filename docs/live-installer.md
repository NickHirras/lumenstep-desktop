# Proposed Debian live installer

For a first amd64 image, use Debian 13 and keep Debian's kernel, firmware, boot chain and APT repositories. Build an ISO with [Debian live-build](https://live-team.pages.debian.net/live-manual/html/live-manual.en.html). Start from [Debian’s Calamares settings](https://packages.debian.org/trixie/calamares-settings-debian) and maintain a small LumenStep configuration package. This design is separate from the current desktop package release.

## First working image

1. Pin a tested desktop version. Verify its packages against a trusted manifest and include the local Debian packages at image build time. Install the desktop metapackage, a display manager, firmware, networking, a browser and the installer. Include the dependencies needed for an offline installation.
2. Start a disposable live user in the normal LumenStep Wayland session. The isolated Preview session cannot administer disks. Offer a native **Try LumenStep** welcome window and an **Install LumenStep** button. Use a dedicated temporary home and avoid exposing personal account sync on public demo machines.
3. Start [Calamares](https://packages.debian.org/trixie/calamares) with LumenStep branding and Debian's installation modules. Validate its Qt Wayland support and privilege handoff early. Keep desktop applications unprivileged. Include localization, keyboard, time zone, disk selection, encryption, a user account and a final review before writing.
4. Remove live-only users, auto-login, installer entries and live-boot configuration on the target. Generate fresh machine identity and keys. Never copy the live user's home, keyring, browser profile, Wi-Fi secrets or pending sync queue. Boot into a normal user login and test updating through APT.
5. Start with blank virtual disks. Exercise UEFI and legacy BIOS, offline installs, cancel and retry, encrypted installs and first boot without the ISO. Test multi-disk selection, existing partitions, Secure Boot, graphics, Wi-Fi and suspend on spare hardware before recommending it for a primary laptop. Treat dual boot and resizing as separate test milestones.

## Release and maintenance

Keep ISO building in a separate disposable build environment. Gate public images on automated install and reboot checks. Publish checksums, signatures, known hardware limitations and recovery instructions. Provide an authenticated update channel for LumenStep packages, budget for Debian security refreshes and audit redistribution licenses and branding. A native GNUstep installer wizard could follow once this path is reliable. It would require a carefully reviewed privileged backend and substantial additional storage and recovery testing.
