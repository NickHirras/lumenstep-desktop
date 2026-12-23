# Applications and the dock

Tap either **Super** key to toggle All Apps on the active screen.
The shortcut fires on release, so you can still use Super with another key.
The grid at the left of the dock opens the same view.

- Type a name, keyword or description. Use the arrow keys to select an app in the grid, Enter to open it and Esc to close the launcher. With no matches, press Enter or choose **Show all apps** to clear the search and category.
- Click the category control or cycle through categories with Ctrl+← and Ctrl+→.
- Click **Pin to Dock** or press Ctrl+P to toggle the selected app. Right-click a pinned icon to select a window, start another when the app supports it, close windows or remove the pin. Removing a pin leaves the application installed.
- With **Dodge windows** enabled, move the pointer to the bottom edge to reveal the dock. It stays visible while you use a dock menu. Choose an item, press Esc or click outside to close the menu and resume normal hiding.
- Drag a pinned icon along the dock. Neighbors slide aside as the icon crosses each slot. Reverse direction midway and they glide back from their current positions. Turning off GTK animations also disables this motion in the AppKit shell. Release to save the new order or press Esc to cancel. All Apps and System Settings stay fixed. For keyboard reordering, select a pinned app in All Apps and press Ctrl+Shift+← or Ctrl+Shift+→.
- Press **Super+F9** to focus the Dock. Left and Right move between apps. Home and End reach All Apps and System Settings. Press Enter to open, Up or Shift+F10 for actions, and Esc to cancel. The keyboard also reveals a hidden Dock.
- A line under an app means it has open windows. The active app has a longer line. The number counts multiple windows, including minimized ones. Selecting the app opens a list in creation order. A check marks the active window. Pick a name to restore that window alone. For native apps with several windows, look in the app’s Window menu for the same names.
- Running apps without a pin appear after the divider. On narrow screens, **More Apps** lists the remaining apps and windows before System Settings. The default Dock reserves 72 logical units. Dodge reserves none.
- **Pinned Folder Stacks.** Pin any local folder from **Files** (**Pin to Dock** / **Remove from Dock** on a folder or via the **File** menu) or by dragging a folder onto the Dock's trailing stack zone before **System Settings**. Click or press `Return` on a stack to open its `320`-unit **Folder Stack Popover** (up to 12 items, **Recent / Name** sort, **`Space`** Quick Look preview, `Return`/click to open, drag-out into apps, and **Open in Files**). Drop files onto a stack to copy or move them using safe **`Keep Both`** numbering with zero silent overwrite. Secondary-click a stack for **Open in Files**, **Sort by Recent / Name**, and **Remove from Dock**.
- **Drag-to-Tile & Saved Tile Pairs ("App Pairs").** Drag any app vertically out of the Dock or out of **All Apps** toward a screen edge, `32 × 32` corner, or vacant half beside an open tiled window to preview and snap directly into a tile cell (`Escape` or returning to the Dock cancels without launching). Every Dock/All Apps context menu (plus **Alt+Left / Alt+Right** in **All Apps**) also exposes **Open Tiled · Left Half**, **Open Tiled · Right Half**, and **Pair Beside Active Window**. When 2 or 3 windows form an active tile group, save it via **Pin Tile Pair to Dock: `<A> + <B>`** in the Dock menu or **Pin Pair** (`Ctrl+P`) in **Spatial Overview** (`Super+Tab`). Pinned pairs render with a split-cell composite icon reflecting the saved divider ratio, support **Rename Tile Pair…**, **Move Left / Move Right**, and **Remove Tile Pair from Dock**, and relaunch/snap both apps into their saved group on click or `Return` (raising the live group if already open).
- **Quick Actions & Recent Files.** Secondary-clicking any app in the Dock displays its parsed `.desktop` `[Desktop Action ...]` verbs (localized, `Exec` field-code sanitized, `OnlyShowIn`/`NotShowIn` respected, deduplicated against built-in actions) and up to **5 verified local Recent Files** from [shared LumenStep history](../files/README.md#recents) and eligible Freedesktop bookmarks. **Clear Recent** clears only the selected app’s activity in LumenStep and leaves other apps’ bookmark files intact.

The first layout uses installed favorites. Changes are saved as an ordered list of desktop file IDs (or `{"apps": [...], "folders": [{"path": "...", "sort": "recent"|"name"}], "pairs": [{"id": "...", "name": "Editor + Terminal", "layout": 0, "cuts": [...], "members": [{"app": "org.lumenstep.editor.desktop", "cell": 0}, {"app": "org.lumenstep.terminal.desktop", "cell": 1}]}]}` when folders or tile pairs are pinned; legacy `"folder:///abs/path"` entries in a list are migrated automatically) in
`$XDG_CONFIG_HOME/lumenstep/dock.json` (normally `~/.config/lumenstep/dock.json`).
An empty list is valid. Missing apps stay out of view and regain their positions when reinstalled. The running shell watches `dock.json` live so pins toggled in **Files** appear immediately.
To restore defaults, move that file aside while logged out. Nested and disposable previews use a sample catalog. Their app pin changes last only for the session unless `LUMEN_PERSONAL=1` is set.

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

The compositor publishes live IDs, parent IDs and output names over the existing private switcher socket.
The shell groups these by desktop ID, attaches dialogs to their owner and resolves duplicate titles by output or by a session ordinal.
Selection sends the live ID back to the compositor. Closing a window cannot redirect its action to a sibling.
The shell adds the same named rows to the displayed native Window menu.
Clients never receive the list. Drag the title to move. Use Alt+Space for the compositor menu.

Each app package installs its own `org.lumenstep.*.desktop` under `/usr/share/applications`, an SVG
in the hicolor icon theme, and an executable in `/usr/lib/lumenstep/launch`. The entries also appear
in GNOME and KDE Plasma. The wrapper selects Wayland when a Wayland display is available, otherwise
the GNUstep Cairo backend on X11. It uses the packaged GNUstep configuration and the account's home.
Editor, Preview, Listen and Fonts advertise supported local file types. Installation does not set
a preferred application. Use **System Settings → Default Apps** for the types offered there.

To add a packaged application, update `login/app-entries.py` and `login/app_icons.py` alongside its
package definition. Run `/usr/bin/python3 -B desktop/test_launcher.py` with Python GI, GMenu 3 and
desktop-file-utils installed, `bash desktop/dock-stacks-test` to verify pinned folder stacks,
Desktop Actions and recent files, and `bash desktop/tile-pairs-test` to verify drag-to-tile and
saved tile pairs across both GTK and AppKit shells. The tests use temporary XDG locations and package roots.
