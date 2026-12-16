## LumenStep 0.6.3

- **Take screenshots and record your screen.** Press **Print Screen** or click the camera indicator next to the clock to capture a selection, window or full screen as a PNG screenshot or crash-recoverable Hybrid MP4 recording, with optional pointer capture, countdown delay, device and microphone audio, and webcam picture-in-picture.
- **Switch windows with Alt+Tab.** Press **Alt+Tab** (or **Alt+Shift+Tab**) for a translucent Wayland window switcher matching the active Light, Dark, accent and tinted-surface theme. Navigate with Tab, arrow keys, the scroll wheel or clicks, press **M** or **H** to toggle minimize, and **Q** to close the highlighted window.
- **Personalize your account.** Open System Settings → Users to update your full name, email and photo. The greeter shows your picture when you select your account. Change in Terminal opens Debian’s password prompt.
- **Improved Terminal controls and elevation cue.** Each tab’s status dot turns red while a foreground process runs with elevated privileges (such as `sudo` or `su`). Control shortcuts such as **Ctrl+C**, **Ctrl+X** and **Ctrl+O** reach foreground programs reliably, alongside **Ctrl+Insert** / **Shift+Insert** and a right-click copy/paste menu.
- **Browse wallpapers continuously.** The grid uses the window width and loads previews as you scroll. Window titles now follow dark mode, and Online Accounts opens without highlighting the heading.
- **Work in smaller windows.** Improved layout and scrolling keep controls reachable when windows are tiled or resized.
- **Manage connections from one network icon.** Click for the NetworkManager menu or right-click for Network settings.
- **Restart or shut down from sign-in.** The greeter warns when others are signed in and can request administrator approval under system policy. Other users may lose unsaved work.
- **Launch GNUstep apps and URI handlers on Wayland.** All Apps favors LumenStep entries over duplicates, and `lumen-settings` or `lumen-textedit` can be launched from Terminal. A `gio open`-backed `xdg-open` wrapper fixes URI handlers with quoted `Exec=` paths, Wayland clipboard syncing handles disconnects cleanly, and Debian Sid display settings work with `wlr-randr` 0.5.0+.

## Upgrade

With the signed LumenStep repository configured, run

```bash
sudo apt update && sudo apt upgrade
```

Save your work and reboot to load the updated greeter and desktop. For a fresh Debian 13 amd64 installation, see [lumenstep.org](https://lumenstep.org/).

The desktop defaults to native Wayland. If you need X11-only apps, run `sudo apt install lumenstep-xwayland` and sign out and back in. This is optional and applies only to personal sessions.
