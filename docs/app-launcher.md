# Applications and the dock

In an installed LumenStep session, tap either **Super** key to toggle All Apps.
The shortcut fires on release, so you can still use Super with another key.
The grid at the left of the dock opens the same view.

- Type a name, keyword or description. Use ↑ and ↓ to select a result, Enter to open it and Esc to close the launcher.
- Click the category control or cycle through categories with Ctrl+← and Ctrl+→.
- Click **Pin to Dock** or press Ctrl+P to toggle the selected app. Right-click a pinned icon to open, focus, start a new window, close, or remove it from the dock. Removing a pin leaves the application installed.
- With **Dodge windows** enabled, move the pointer to the bottom edge to reveal the dock. It stays visible while you use a dock menu. Choose an item, press Esc or click outside to close the menu and resume normal hiding.
- Drag a pinned icon along the dock. Neighbors slide aside as the icon crosses each slot. Reverse direction midway and they glide back from their current positions. Turning off GTK animations also disables this motion in the AppKit shell. Release to save the new order or press Esc to cancel. All Apps and System Settings stay fixed. For keyboard reordering, select a pinned app in All Apps and press Ctrl+Shift+← or Ctrl+Shift+→.
- Running applications appear in the dock automatically. Pinned apps display a white running dot underneath when open; unpinned running apps (including additional LumenStep apps like Calculator and Terminal, third-party apps, and Chromium/Chrome installed web apps) appear in a transient section separated by a divider until their last window closes. Click any running icon to focus, unminimize, or cycle through its windows, or right-click a transient icon to pin or close it.

The first layout uses installed favorites. Changes are saved as an ordered list of desktop file IDs in
`$XDG_CONFIG_HOME/lumenstep/dock.json` (normally `~/.config/lumenstep/dock.json`).
An empty list is valid. Missing apps stay out of view and regain their positions when reinstalled.
To restore defaults, move that file aside while logged out. Nested and disposable previews retain their fixture menus and dock.

## Integration

The shell uses libgnome-menu through GMenu for desktop menu rules and GIO for desktop entries.
The default menu is `/etc/xdg/menus/lumenstep-applications.menu`. A user menu with the same name under
`$XDG_CONFIG_HOME/menus` takes precedence. The shell honors `XDG_MENU_PREFIX` when set.
Use standard menu merges to add categories. All Apps combines visible entries by desktop ID, flattens
submenus into their top-level category and lists apps alphabetically until you type.
Exact names and names starting with the query come first. Then the launcher favors names
containing more search terms, especially at the start of a word. For example, typing
`chr` selects Google Chrome ahead of Gemini even when both use Chrome.
Ties are alphabetical.
It does not reproduce separators or the visual layout of a traditional nested menu.
If the menu cannot load, visible GIO applications are still searchable.

User entries belong in `~/.local/share/applications` or the corresponding XDG data directory.
GIO handles launching third-party and overridden entries, including field codes and D-Bus activation.
For the original packaged Lumen entries the shell retains its native startup, logging and window focus behavior.
Running indicators and transient dock icons track live compositor windows independently of how each application was launched, matching Wayland `app_id`, XWayland `WM_CLASS`, `StartupWMClass`, and Chromium/Chrome web app IDs to installed `.desktop` entries.

Each app package installs its own `org.lumenstep.*.desktop` under `/usr/share/applications`, an SVG
in the hicolor icon theme, and an executable in `/usr/lib/lumenstep/launch`. The entries also appear
in GNOME and KDE Plasma. The wrapper selects Wayland when a Wayland display is available, otherwise
the GNUstep Cairo backend on X11. It uses the packaged GNUstep configuration and the account's home.
Editor, Preview, Music and Fonts advertise supported local file types. Installation does not set
a preferred application. Use **System Settings → Default Apps** for the types offered there.

To add a packaged application, update `login/app-entries.py` and `login/app_icons.py` alongside its
package definition. Run `/usr/bin/python3 -B desktop/test_launcher.py` with Python GI, GMenu 3 and
desktop-file-utils installed. The tests use temporary XDG locations and package roots.
