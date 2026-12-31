# LumenStep Desktop Shell & System Settings

The `desktop/` directory contains the Wayland shell (the Python service and its AppKit renderer `LumenShell`), the `labwc` compositor patches and configuration, the unified 48-unit `LumenHeader`, the **System Settings** app (`LumenSettings.m`), **Clipboard History** (`LumenClipboard.m`), **Screen Capture** (`LumenCapture.m`), **Clip** (`desktop/clip/`), and the **Now Playing** overlay (`LumenNowPlaying.m`).

![LumenStep desktop with Files, Settings, dock, and top panel](../docs/screenshots/desktop.png)

## Key Features

- **Unified 48-unit `LumenHeader` (`LumenHeader.m`, `decorations.py`):** Anchors every window with a tonal `26 × 26` leading app chip (`rx = 8 → 5` on press), plain document/app caption, trailing connected `[Minimize | Maximize]` capsule, 12-unit anti-slip safety gap, and isolated `Close` circle (`30 × 30` tightening from `15 → 10 → 6`).
- **Interactive Top Panel (`shell.py`, `native_panel.py`, `NativePanel.inc`):** Follows the focused window's global menu (`DBusMenu` / `GMenu`), hosts the bell notifications center (`Super+N`), tray indicators, Power/Battery gauge, Media Controls, Capture and opt-in Clipboard History indicators, and the **Date & Clock Calendar & Agenda Popover** (`clock_calendar.py`, `NativeCalendar.inc`) — click for the browsable month grid and day's read-only events, or right-click to open Calendar directly.
- **Expressive Dock (`NativeDock.inc`, `launcher.py`, `appearance.py`):** Per-slot analytical spring lift, hover wash, `6%` icon press compression, rounded pill running indicators (`0 ↔ 16 ↔ 24`), multi-window count pills, live drag reordering, **Dodge windows** mode, and a full-height bar at the left or right of the display (`dock_place.py`).
- **System Settings (`LumenSettings.m`, `settings.py`, `system_info.py`, `time_zone.py`, `hardware_report.py`):** Light, Dark, and scheduled Automatic appearance, accent color presets with optional tinted window surfaces, **8 built-in procedural Cairo wallpapers** (`Dusk`, `Dawn`, `Aurora`, `Dunes`, `Fjord`, `Canopy`, `Prism`, `Obsidian` in `art.py` and `backgrounds.py`), Displays arrangement with 15-second rollback, Sound & Media, Power, Network, Notifications, Clipboard, **About** (hardware, GPUs, SMBIOS memory, visual storage gauge, BIOS/UEFI, TPM, model/serial details, Copy System Info, an opt-in [hardware report](../docs/welcome.md#in-system-settings) reviewed before it is sent, and brand-tailored emblems/colors for Lenovo ThinkPad, Dell, HP, Framework, Apple and more), Users, Default Apps, and Reduce Motion.
- **Shell Overlays:** Centered **Window Switcher** (`Alt+Tab`), **Unresponsive Window** overlay (`Wait / Force Quit`), frosted **Media & Brightness OSD**, and **All Apps Launcher** (`Super`).

![Dark System Settings with coral accent and tinted surfaces](../docs/screenshots/settings-dark.png)

## Editable menu shortcuts

The private input profile stores only explicit overrides. Native apps publish the stable `LUMEN_APP_ID` and a unique selector. A target sharing one action across several commands can implement `-lumenShortcutIdentifierForMenuItem:` as in Editor. Return a permanent identifier for a fixed command and nil for temporary or parameterized entries. Keep the identifier when renaming or translating a command. The bridge publishes `x-lumen-app`, `x-lumen-command`, `x-lumen-default` and, when assigned, `x-lumen-alternate` on eligible DBusMenu leaves. An exporter opting in must apply its own entries from `applications` in the private runtime shortcut snapshot, including empty lists, and restore its defaults when entries disappear.

The GTK 3 module publishes original and effective accelerators through the read-only state of `app.lumen-shortcuts`. Only identified applications with named actions and no target parameter are eligible. Ordinary DBusMenu numbers and GMenu positions are scoped to the live menu. Never persist them.

## Touch selection in Wayland Electron clients

The compositor delivers touchscreen contacts to the client. The AppKit backend’s [hold gesture](../wayland/WaylandTouch.inc) applies to GNUstep windows. Chromium owns its selection handles and touch toolbar. An Electron application can also open a separate context menu. The shell’s global menu cannot add commands to either selection surface.

To isolate duplicate menus, use a disposable Electron profile with sample selectable text and an editable field under `--ozone-platform=wayland`. Compare a mouse drag, secondary click and long touch in each. In the application’s `webContents` handler for `context-menu`, inspect `menuSourceType` and whether the selection is empty. Keep selected text out of logs. In Electron 44.13.3, a long touch selected a word, showed Chromium’s toolbar and delivered `longPress`. Calling `Menu.popup()` there added a second menu. Skipping that popup for `longPress` preserved the toolbar and the mouse secondary-click menu in the sample.

If an application’s own selection commands appear only after a mouse drag, check its handling of `selectionchange`, touch release and moving handles. Dismissing a popup does not replay a mouse drag. Use a mouse or trackpad to select for those commands, or copy the selection from the touch toolbar.

## Capture in Notes

Press **Super+Shift+N** for a blank Inbox note, **Super+Shift+S** to select a screen area for annotation, or **Super+Shift+V** to save the current clipboard. For an excerpt, select text in an app such as Editor, press **Super+/** and choose **Save Selection to Notes**. Choose **Add to Notes…** to review a draft first. Search **note** in Actions to see the [commands and their shortcuts](../docs/hig/actions.md#capture-in-notes).

## Running & Testing

```sh
./lumen desktop                  # Disposable Wayland demo (AppKit shell)
PYTHONPATH=desktop /usr/bin/python3 -B -m unittest discover -s desktop -p 'test_*.py'
./lumen desktop-native-test      # Native Wayland shell, menus, and apps
bash desktop/note-capture-test   # After ./lumen build and a desktop image. Tests shortcuts and private handoff with a stand-in for Notes
LUMEN_CAPTURE_NATIVE=1 bash desktop/note-capture-test   # After ./lumen notes-test. Repeat through the native Inbox
bash desktop/profile-shell       # Isolated idle and launcher CPU, memory and pactl counts
bash desktop/shell-budget-test   # Fails when the shell at rest costs more memory, wakeups or time than its budget
bash desktop/about-ui-test       # Branded System Settings → About page across OEMs, themes, and 320px compact layout
bash desktop/computer-name-ui-test  # System Settings → About → Computer name: the row, the sheet and a whole headless session
bash desktop/computer-name-test  # Renaming a disposable container through Ubuntu's real hostnamed, polkit and PAM
bash desktop/toolkit-test        # Live Light/Dark sync for GTK, Qt, and Chrome
./lumen switcher-test            # Alt+Tab Window Switcher overlay
./lumen unresponsive-test        # Not Responding detection and Force Quit overlay
./lumen media-keys-test          # Media, volume, and brightness keys + OSD
```

See the [Human Interface Guidelines](../docs/hig/README.md) and [root README](../README.md) for full architecture and shortcut documentation.
