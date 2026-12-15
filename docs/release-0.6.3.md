## LumenStep 0.6.3

- **Personalize your account.** Open System Settings → Users to update your full name, email and photo. The greeter shows your picture when you select your account. Change in Terminal opens Debian’s password prompt.
- **Browse wallpapers continuously.** The grid uses the window width and loads previews as you scroll. Window titles now follow dark mode, and Online Accounts opens without highlighting the heading.
- **Work in smaller windows.** Improved layout and scrolling keep controls reachable when windows are tiled or resized.
- **Manage connections from one network icon.** Click for the NetworkManager menu or right-click for Network settings.
- **Restart or shut down from sign-in.** The greeter warns when others are signed in and can request administrator approval under system policy. Other users may lose unsaved work.
- **Launch GNUstep apps on Wayland.** All Apps favors LumenStep entries over duplicates. Try `lumen-settings` or `lumen-textedit` from Terminal.

## Upgrade

With the signed LumenStep repository configured, run

```bash
sudo apt update && sudo apt upgrade
```

Save your work and reboot to load the updated greeter and desktop. For a fresh Debian 13 amd64 installation, see [lumenstep.org](https://lumenstep.org/).

The desktop defaults to native Wayland. If you need X11-only apps, run `sudo apt install lumenstep-xwayland` and sign out and back in. This is optional and applies only to personal sessions.
