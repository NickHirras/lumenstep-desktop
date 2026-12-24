# Arrange windows in the Lumen console

Open [Lumen](console.md) and type `/layout`. The map follows the selected window’s display. Its outer border represents that display’s usable work area. Window positions and sizes are in logical units. A heavy border and **›** mark the selection. **●** marks the active desk and the focused window. Selecting a window brings its outline forward in the map without raising it on the desktop.

| To | Keyboard | Mouse |
| --- | --- | --- |
| Select a window | ↑ or ↓, Home or End | Click a frame or list row, or use the wheel |
| Focus it on its desk | Enter | Double-click |
| Find a covered or minimized window | / then type an app name, display or @ID | Click Filter and type |
| Open actions | →, then ↑ or ↓ and Enter | Right-click a frame or row, then double-click an action |
| Browse desks locally | Tab, Shift+Tab or 1–8 | Click a desk |
| Switch the desktop | S | Double-click a desk |
| Create and switch to a new desk | N | Click New desk |
| Cancel a choice or leave the map | ← or Esc | Click Esc on the map |

Use lowercase shortcut letters. **Move to desk** sends the selected window to an existing desk and leaves the current desk active. To arrange a window on a different desk, switch to that desk first. Switching or focusing another app can take you away from Terminal.

On the active desk, **Tile** offers available halves. For example, tile Editor left, select Files and tile it right. An existing split keeps its proportions. **Maximize** fills the work area. **Restore** returns a tiled or maximized window to its floating frame. On a floating window, use **Center** or **Resize**. Wider, Narrower, Taller and Shorter request one tenth of the work area per step. The compositor enforces size and frame limits. Check the refreshed map if the app cannot accept the requested bounds. To adjust a shared divider use **Alt+Space → Resize Divider** on the desktop.

The map refreshes every second. It shows one display at a time and clips off-screen edges. A narrow terminal hides the side list, but ↑ and ↓ still reach windows on other displays and minimized windows. Minimized windows have no frame on the map. At least 24 columns and 12 rows are required.

## Privacy and recovery

The shell sends application labels, workspace names, display connectors and geometry. It omits window titles, thumbnails, process IDs, private windows, transient dialogs and windows visible on all desks. Locking, sharing or a lost connection clears the map and open choices. Lumen retries automatically. Press **Ctrl+R** to retry now.

A pending action is checked against a fresh compositor snapshot. If a target closes, its state changes or the layout becomes stale, select again. Changes use the live shell’s window controls and do not create a saved scene.
