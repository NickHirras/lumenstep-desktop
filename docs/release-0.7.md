## LumenStep 0.7

LumenStep 0.7 brings an expressive, unified desktop across every bundled app, shell surface, and developer tool on native Wayland.

### What's new

- **Unified 48-unit window headers and expressive spring motion.** Every native app and shell utility adopts the unified `LumenHeader` with a leading tonal app chip, left-aligned title, and trailing connected **Minimize / Maximize** capsule plus standalone morphing **Close** circle. Analytical spring physics (`LumenMotion.h`) drive squircle press morphing, traveling selection marks (`LMSegments`, `LMPillMark`, `LMVerticalPillMark`, `LMRowList`), velocity-preserving disclosures, calm 300 ms wavy progress indicators, and fluid **Maximize ↔ Restore** / tiling transitions — all respecting **Reduce motion**.
- **Top-bar Date & Clock popover, expressive Dock, and frosted Greeter.** Click the panel clock anywhere on the desktop for a browsable 6×7 month grid, timezone badge, upcoming read-only agenda, and **Open Calendar**. The Dock and shell applets gain spring-driven hover/running indicators and live appearance sync. **Lumen Greeter** and the lock screen gain a frosted 36px status bar, refined sign-in card, and aligned status pills.
- **Eight curated procedural wallpapers.** Choose from **Dusk**, **Dawn**, **Aurora**, **Dunes**, **Fjord**, **Canopy**, **Prism**, and **Obsidian** in **System Settings → Desktop & Dock → Browse**, alongside your own images and folders.
- **Online Accounts across Mail, Calendar, Contacts, and Files.** Connect Google via GNOME Online Accounts or add IMAP, CalDAV, and CardDAV services (`lumenstep-google`). Browse separate Google Drives in Files, read HTML or plain-text mail with remote-image controls and confirmation sheets, search 10,000+ contacts, and overlay calendars across Month, Week, Day, and 21-day Agenda views.
- **Listen, Browser, and Clipboard History.** **Music** is now **Listen**, adding Listen Now, DRM-free audiobooks with chapter bookmarks, podcast subscriptions, live radio, and desktop Now Playing. Optional **`lumenstep-browser`** runs Chromium natively on Wayland with searchable, auto-collapsing vertical tabs. Press **Super+V** for session-only **Clipboard History** with images and text.
- **ProjectCenter & Gorm visual builder (`lumenstep-developer`).** Design GNUstep interfaces visually in Gorm with a miniature LumenStep SSD header preview, live alignment guides, and one-click **Test** / **Run** round trips through ProjectCenter, including the Fieldnotes and Tidewatch sample apps.
- **Resumable Terminal, multi-monitor Displays, Notifications, and Power.** Leave local or SSH commands running across tab closes and crashes with split panes and saved workspaces. Arrange multiple monitors with automatic rollback, bundle alerts into quietable app stacks, inspect per-GPU utilization in **Activity Monitor** (**Ctrl+Shift+Esc**), and control brightness/power from the panel.

### Install or upgrade

With the signed LumenStep repository configured, run:

```bash
sudo apt update && sudo apt full-upgrade
```

Save your work, sign out and back in (or reboot) to load the updated compositor, shell, runtime, theme, and applications.

For a fresh amd64 Debian 13 (Trixie) installation with `curl`, `sqv`, and `ca-certificates` installed, review [install.sh](https://lumenstep.org/install.sh) and run:

```bash
curl -fsSL https://lumenstep.org/install.sh | bash
```

For Debian Sid only, append ` -s -- sid` after `bash`. Reboot after a fresh install and choose **LumenStep** (or **LumenStep (Preview)** for offline sample data) at sign-in.

[Explore the apps](https://lumenstep.org/apps/) · [Watch the updated desktop tour](https://lumenstep.org/video/) · [Human Interface Guidelines v1.10](https://github.com/NickHirras/lumenstep-desktop/blob/v0.7.0-1/docs/hig/README.md) · [Install & recovery guide](https://github.com/NickHirras/lumenstep-desktop/blob/v0.7.0-1/login/README.md)
