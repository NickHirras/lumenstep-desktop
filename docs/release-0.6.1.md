## LumenStep 0.6.1

- Lumen Greeter keeps the account, session and keyboard layout visible during sign-in. You can go back to change them. Longer authentication prompts wrap above the field.
- Press **Super+L** to see the new Dusk lock screen. The password field uses a fixed number of dots and shows when Caps Lock is on. **Esc** clears the entry and **Enter** unlocks.
- In Terminal, hold **Shift** and use the arrows to select text, including scrollback. **Ctrl+Shift+C** copies and **Ctrl+Shift+V** pastes. Alternate-screen programs such as Neovim keep their own Shift+Arrow shortcuts.
- System Settings, Files and the launcher make it easier to recover from searches with no matches.

## Install or upgrade

On a new Debian 13 amd64 installation with curl and sudo, run

```bash
curl -fsSL https://lumenstep.org/install.sh | bash
```

If you already use the signed LumenStep repository, run

```bash
sudo apt update && sudo apt upgrade
```

Save your work and reboot to load the new desktop and greeter. Existing display managers stay in place. Check locking and unlocking on your own hardware before relying on suspend. The compositor package ships a private build of swaylock with a custom indicator. Keep LumenStep packages updated for fixes to that build.
