## LumenStep 0.6

This experimental desktop supports amd64 Debian 13 (Trixie) and Sid. Try it in a VM before replacing a working desktop.

### What's new

- Fresh minimal installs with default recommendations now use Lumen Greeter on Wayland with greetd. Existing display managers stay in place. The greeter offers LumenStep and the offline Preview session.
- Browse system and personal wallpapers in **System Settings → Desktop & Dock**. Add individual images or folders. Keep the originals available. Choose **Dodge windows** to hide an obstructed dock and move the pointer to the bottom edge to reveal it.
- Switch light and dark modes from the LumenStep menu. Choose **Auto** in Appearance to resume scheduled changes. **Never** in Lock Screen disables automatic idle locking. Lock manually with Super+L.
- Terminal defaults to JetBrains Mono Nerd Font Mono. Adjust it in Typography and configure key repeat in Input Devices.
- Open, Save, Fonts, Colors, alerts, About and print dialogs have updated GNUstep styling. Colors also accepts six-digit hex values.
- Settings and several apps now handle shorter windows better. This release also fixes floating window corners, volume popup placement and the Files search placeholder.

### Install or upgrade

For an existing signed LumenStep APT installation, run `sudo apt update && sudo apt install lumenstep-desktop`, review the proposed changes, then sign out and back in. A previous SDDM installation can remain in use.

For a new Debian 13 installation with curl, sqv and CA certificates installed, run

```bash
curl -fsSL https://lumenstep.org/install.sh | bash
```

For Debian Sid only, append ` -s -- sid` after `bash`. Reboot after a fresh install. See the [login guide](https://github.com/NickHirras/lumenstep-desktop/blob/v0.6.0-1/login/README.md) for session permissions and recovery.
