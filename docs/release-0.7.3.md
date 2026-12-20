## LumenStep 0.7.3

- **Proactive Battery Saver and power modes.** With **Automatic Battery Saver** (on by default in **System Settings → Power**), dropping to 20% while discharging dims the display (never below a readable floor), turns off the keyboard backlight, switches to **Power Saver** via `power-profiles-daemon`, and posts a **Needs attention** alert with a gentle low-battery tone; 10% adds a critical tone and brightness cap. Manual changes are respected, and reconnecting power restores everything. A **Power mode** selector (Saver, Balanced, Performance) appears in the panel Power popover and in Settings.
- **Watch public channel directory, faster search, and background playback.** **Watch** adds a one-click public channel directory with empty-state starter packs, faster live search, a separate **Program Guide**, source management, and a background tray so playback continues after the window closes.
- **Spline flick physics and universal touchpad scrolling.** Touchpad flicks now coast with closed-form spline physics, identical across refresh rates, and accelerate on rapid repeated flicks. Every standard scroll view and custom canvas, including unfocused windows under the pointer, shares 1:1 touchpad deltas while notched mouse wheels stay deterministic.
- **Terminal, Files, and shell refinements.** **Terminal** pastes multiline text directly by default, **Files** gains themed scrollbars in sidebar, list, grid, and columns views, AppKit shell layers survive system sleep and resume, the launcher grid keeps full-height rows when sparse, and screenshots play a recorded mechanical shutter.

[Explore the apps](https://lumenstep.org/apps/) · [Watch the desktop tour](https://lumenstep.org/video/)

With the signed repository configured, run `sudo apt update && sudo apt full-upgrade`, then sign out and back in. For a new installation, see [lumenstep.org](https://lumenstep.org/).
