# Lumen Store

Lumen Store is an Objective-C AppKit application built with LumenKit. It reads the current system’s APT indexes, installed packages and available upgrades. The catalog reflects the Debian image used for the session. It has no access to host APT configuration.

Installed app details offer **Open** alongside **Remove**. Store uses GIO to launch an application desktop entry from the installed Debian package, with direct executable fallbacks for GWorkspace, SimpleAgenda, GNUMail, FeatherPad and Mousepad.

## Try it

- Run `./lumen desktop-native` and open Store from the last dock icon. The offline session supports browsing, search and package previews. Drag Fieldwork.deb from Files → Assets onto Store to inspect a documentation package.
- Run `./lumen store -Package gimp` from X11 or XWayland for a live [Debian Screenshots](https://screenshots.debian.net/) gallery. Select an image to enlarge it. `bash store/run live-offline` disables the network.
- Run `./lumen store ./example.deb` to mount one selected package read-only. The standalone container cannot resolve arbitrary file paths dragged from the host.
- Run `./lumen store-sandbox` to apply changes after reviewing the confirmation dialog. This requires rootless Podman. It starts Store as root inside a fresh disposable container. Installed software and repository changes disappear when the window closes. Only use trusted packages and repositories. Maintainer scripts can run with container root privileges, network access and access to the X display.
- For a repository, run `./lumen store-sandbox --keyring ./vendor.asc`, open Repositories and enter the HTTPS URL, suite, components and `/tmp/signing-key.asc`. Binary keyrings use the `.gpg` extension. Verify the key fingerprint independently. Store checks the key format and APT checks the repository signature. Neither establishes the publisher’s identity.

## Implementation and tests

The app uses `apt-get -s` to preview package operations. Changes go through a separate C helper. Repository additions write Deb822 sources with an explicit Signed-By key and roll back the new files on update failure. The included Polkit policy is experimental. The Debian `lumenstep-store` package installs the helper and policy. In the normal login, confirmed transactions use pkexec and affect the actual system. The transaction sandbox and tests invoke the helper directly inside the container.

`./lumen store-test` uses Xvfb, real Debian package indexes, live HTTPS screenshots, a temporary signed repository and two documentation-only packages. It checks rejection of unsigned repositories, adds and removes a source, installs and removes a repository package and confirms a local installation through the GUI. Screenshots and logs go to `build/store/`. `./lumen drag-test` separately exercises the native Wayland drop from GWorkspace without installing the package.
