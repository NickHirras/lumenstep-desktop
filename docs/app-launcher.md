# Applications and the dock

Tap either **Super** key to toggle All Apps on the active screen.
The shortcut fires on release, so you can still use Super with another key.
The grid at the left of the dock opens the same view. In a dock at the side of the screen it is at the lower end.

- Type a name, keyword or description. Use the arrow keys to select an app in the grid, Enter to open it and Esc to close the launcher. With no matching app, choose **Show all apps** to clear the search and category.
- Scroll through the apps with a mouse wheel, two fingers on a touchpad, one finger on a touchscreen or the scroll bar. Scrolling never changes the selected app. Click or tap an app to open it. The next arrow key goes on from the selected app and brings it back into view.
- A search can also bring [answers, your own content and Ask Assistant](#answers-and-recall) as full-width rows. Press Down from the last line of apps to reach them and Up to return. Enter opens the selected row.
- Click the category control or cycle through categories with Ctrl+← and Ctrl+→.
- Click **Pin to Dock** or press Ctrl+P to toggle the selected app. Right-click a pinned icon to select a window, start another when the app supports it, close windows or choose **Unpin from Dock**. Unpinning leaves the application installed, and a running app stays in the Dock, after the divider.
- Choose **System Settings → Desktop & Dock → Dock position** to put the dock at the **Bottom**, **Left** or **Right**. At a side it fills the edge from the menu bar to the bottom of the screen. `/settings set dock.position left` in Console does the same.
- With **Dodge windows** enabled, move the pointer to the dock's edge of the screen to reveal it. It stays visible while you use a dock menu. Choose an item, press Esc or click outside to close the menu and resume normal hiding.
- Drag a running app from the right of the divider to the left to pin it. The pins move aside to show where it will land. Drop it between two of them, or first or last. Press Esc or drag it back to leave it unpinned. **Pin to Dock** in its right-click menu does the same and puts it last.
- Drag a pinned icon along the dock. Neighbors slide aside as the icon crosses each slot. Reverse direction midway and they glide back from their current positions. Turning off GTK animations also disables this motion in the AppKit shell. Release to save the new order or press Esc to cancel. All Apps and System Settings stay fixed. For keyboard reordering, select a pinned app in All Apps and press Ctrl+Shift+← or Ctrl+Shift+→.
- Press **Super+F9** to focus the Dock. Left and Right move between apps. Home and End reach the first and last slot. Press Enter to open, Up or Shift+F10 for actions, and Esc to cancel. In a dock at the side, Up and Down move between apps and the arrow pointing into the screen opens the actions. The keyboard also reveals a hidden Dock.
- A line under an app means it has open windows. The active app has a longer line. The number counts multiple windows, including minimized ones. Selecting the app opens a list in creation order. A check marks the active window. Pick a name to restore that window alone. For native apps with several windows, look in the app’s Window menu for the same names.
- Running apps without a pin appear after the divider. On narrow screens, **More Apps** lists the remaining apps and windows before System Settings. The default Dock reserves 72 logical units at the bottom, or 64 at a side. Dodge reserves none.
- **Pinned Folder Stacks.** Pin any local folder from **Files** (**Pin to Dock** / **Unpin from Dock** on a folder or via the **File** menu) or by dragging a folder onto the Dock's trailing stack zone before **System Settings**. Click or press `Return` on a stack to open its `320`-unit **Folder Stack Popover** (up to 12 items, **Recent / Name** sort, **`Space`** Quick Look preview, `Return`/click to open, drag-out into apps, and **Open in Files**). Drop files onto a stack to copy or move them using safe **`Keep Both`** numbering with zero silent overwrite. Secondary-click a stack for **Open in Files**, **Sort by Recent / Name**, and **Unpin from Dock**.
- **Drag-to-Tile & Saved Tile Pairs ("App Pairs").** Drag any app out of the Dock, away from the screen's edge, or out of **All Apps** toward a screen edge, `32 × 32` corner, or vacant half beside an open tiled window to preview and snap directly into a tile cell (`Escape`, or dropping it back in the Dock, cancels without launching). Every Dock/All Apps context menu (plus **Alt+Left / Alt+Right** in **All Apps**) also exposes **Open on the Left Half**, **Open on the Right Half**, and **Open Beside (app)**. When 2 or 3 windows form an active tile group, save it via **Pin Tile Pair to Dock: `<A> + <B>`** in the Dock menu or **Pin Pair** (`Ctrl+P`) in **Spatial Overview** (`Super+Tab`). Pinned pairs render with a split-cell composite icon reflecting the saved divider ratio, support **Rename Tile Pair…**, **Move Left / Move Right**, and **Remove Tile Pair from Dock**, and relaunch/snap both apps into their saved group on click or `Return` (raising the live group if already open).
- **Quick Actions & Recent Files.** Secondary-clicking any app in the Dock displays its parsed `.desktop` `[Desktop Action ...]` verbs (localized, `Exec` field-code sanitized, `OnlyShowIn`/`NotShowIn` respected, deduplicated against built-in actions) and up to **5 verified local Recent Files** from [shared LumenStep history](../files/README.md#recents) and eligible Freedesktop bookmarks. **Clear Recent** clears only the selected app’s activity in LumenStep and leaves other apps’ bookmark files intact.

The first layout uses installed favorites. Changes are saved as an ordered list of desktop file IDs (or `{"apps": [...], "folders": [{"path": "...", "sort": "recent"|"name"}], "pairs": [{"id": "...", "name": "Editor + Terminal", "layout": 0, "cuts": [...], "members": [{"app": "org.lumenstep.editor.desktop", "cell": 0}, {"app": "org.lumenstep.terminal.desktop", "cell": 1}]}]}` when folders or tile pairs are pinned; legacy `"folder:///abs/path"` entries in a list are migrated automatically) in
`$XDG_CONFIG_HOME/lumenstep/dock.json` (normally `~/.config/lumenstep/dock.json`).
An empty list is valid. Missing apps stay out of view and regain their positions when reinstalled. The running shell watches `dock.json` live so pins toggled in **Files** appear immediately.
To restore defaults, move that file aside while logged out. Nested and disposable previews use a sample catalog. Their app pin changes last only for the session unless `LUMEN_PERSONAL=1` is set.

## Answers and Recall

Everything here is worked out on this computer. Nothing you type leaves it unless you send it from Assistant yourself.

| Type | Row | Enter |
| --- | --- | --- |
| `128 * 1.0825`, `sqrt(144) + 2^5`, `15% of 240` | The result | Copies the result |
| `255 to hex`, `42 in bin`, `0b101010 to dec`, `0xFF` | The number in the other base | Copies the result |
| `72 f to c`, `-40 °C in F`, `5.5 km in mi`, `1536 MiB to GiB` | The converted quantity | Copies the result with its unit |
| `define harbor` | Part of speech and first meaning | Opens the word in **Dictionary** |
| Three or more characters from your own content | Up to three matches | Opens the exact item |
| Anything | **Ask Assistant** | Leaves the text in **Assistant** as an unsent draft |

- **Math.** Use `+ - * / // %`, `^` or `**` for powers, parentheses, `pi`, `e`, `tau` and `phi`. The functions are `sqrt`, `cbrt`, `abs`, `exp`, `sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `sind`, `cosd`, `tand`, `ln`, `log` (base 10), `log2`, `round`, `floor`, `ceil`, `pow`, `min` and `max`. Angles are in radians except in `sind`, `cosd` and `tand`. `200 + 10%` is 220. A plain number or an app name is never treated as a calculation. Quick Insert (`Super+.`) reads `^` and `log` the same way.
- **Units.** Write `to`, `in` or `as` between units of temperature, length, mass, data, volume, time, speed or angle. `KB` is 1000 bytes and `KiB` is 1024. `Mb` with a lowercase b is megabits.
- **Definitions.** Words come from the installed WordNet and GCIDE dictionaries. Plurals and verb forms find their base word. An unknown word adds no row.
- **Recall.** Personal sessions search the same private index as **Super+/**: notes, PDF pages, recordings, articles, events, contacts and mail. A PDF opens at the matching page and a recording at the matching moment. Previews never search it. The first searches can be incomplete while the index is built. See [Local Recall](hig/actions.md#local-recall) for what is indexed and how it is protected.
- **Ask Assistant.** Press **Shift+Enter** with anything selected to hand over the search text. Only you can send it.

A result or definition appears above the apps and is selected first. Otherwise the best matching app stays selected and the other rows follow. Pinning, tiling and pin reordering apply only to apps. While the session is locked, only calculations work.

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
desktop-file-utils installed, `/usr/bin/python3 -B desktop/test_native_launcher.py` for answers, Recall
and Ask Assistant, `bash desktop/dock-stacks-test` to verify pinned folder stacks,
Desktop Actions and recent files, and `bash desktop/tile-pairs-test` to verify drag-to-tile and
saved tile pairs. The tests use temporary XDG locations and package roots.
