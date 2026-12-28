# Interface Builder for LumenStep

This is LumenStep's visual interface designer, built on GNUstep's Gorm 1.5.0 with a LumenStep workspace.

Interface Builder uses the unified 48-unit `LumenHeader`, `GormSegments` with asymmetric `LMSegmentMark` spring travel (`Design · Classes · Images · Sounds · File`), tactile `GormPill` `LMControlMotion` controls, and live Light/Dark `LMBarField` synchronization.
It reads and writes standard GNUstep `.gorm` archives (`InterfaceBuilder.app`, with a compatibility symlink from `Gorm.app`). The document, archive,
connection and inspector code is upstream's; the window around it is new.

![Editing an interface](screenshots/design.png)

Each document has one window: objects and library on the left, the interface in
the middle, the inspector on the right. The main menu is edited above the canvas.

## Use

Choose **All Apps → Interface Builder** or run `./lumen gorm` for a blank interface. Install [the optional developer packages](../login/README.md) to use Interface Builder in a Debian login session. LumenStep keeps Interface Builder and its libraries private to the desktop.

```sh
gorm/run build                    # build the image and build/gorm/root
gorm/run live [Interface.gorm]    # run on the current Wayland desktop
gorm/run test                     # headless editing and safe saving tests
gorm/run screenshots              # test, then refresh gorm/screenshots
```

Everything runs in rootless Podman, and nothing is installed on the host. The build
needs the `localhost/lumen-dev` and `localhost/lumen-desktop` images. `live` opens
the sample project when no file is given, and saves to the file you name.

Inside the desktop, open a file with:

```sh
LUMEN_NATIVE=1 gorm/start /path/to/MainMenu.gorm
```

Without a file, `start` opens a new application document. `LUMEN_THEME` and
`LUMEN_INTERFACE_BUILDER` (or `LUMEN_GORM`) override the theme and executable paths.

| To do this | Do this |
| --- | --- |
| Add a control, window or menu | Drag it from the Library |
| Find and insert a control | In Design, press Ctrl+F, type a name, choose with Up or Down and press Return |
| Insert in open space | Double-click a Library control |
| Place freely or cancel | Hold Shift to ignore guides during a Library drag. Press Escape to cancel |
| Edit a title, menu item or pop-up | Double-click it |
| Connect an outlet or action | Control-drag from the sender to the object, choose a name, click Connect |
| Nudge or delete the selection | Arrow keys, Delete |
| Try the interface | Test, then Stop Testing |

## Place a control

Drag **Button** from the Library onto a window. The preview shows the native
control and its size in points. Move close to an edge or center of a nearby
control to align them. For a row of buttons, bring the new button beside an
existing one until the guides show the same center line and an 8-point gap.
The window also offers guides at its center and 24 points inside each edge.
**Overlap** warns when the proposed frame covers another object, including
an empty label. You can still drop there deliberately.
Pause at a scroll edge to reveal more of a large window. Release to insert.

Return in search and double-click look for space from the top left. If there's
no room, enlarge the window or drag to a position you choose. The Size inspector
and arrow keys can refine placement. The guides apply to new controls in a
free-form view. Existing controls keep their sizes and Gorm's own move and
resize behavior. These are ordinary AppKit frames in the archive.

## Desktop bridge

Interface Builder answers `org.lumenstep.MCP` on the session bus as `org.lumenstep.gorm`. The assistant tools `gorm_get_active_window` and `gorm_open_interface` use it, as does the **Open … in Interface Builder** button after an assistant writes an interface.

- `GetContext` returns the open files and whether they have unsaved changes. For the active one it adds the page (`design`, `classes`, `images`, `sounds` or `file`), top-level objects, selection, custom classes and connections.
- `Perform("open_gorm", {"path": "/full/path/MainMenu.gorm"})` opens a file. If it is already open and has changed on disk, the new version replaces it. A file with unsaved changes is never replaced, and the reply says why.

ProjectCenter's [`projectcenter_compose_gorm`](../projectcenter/README.md#compose-an-interface) writes interfaces from a description. They open here like any other.

## ProjectCenter projects

Choose **New visual app…** in [ProjectCenter](../projectcenter/README.md#create-an-app) to start with an editable window and a working Greet button. The controller owns the greeting. The archived LMLabeledField connects to its visible label through the fieldLabel outlet. Double-click Name and change it to Guest to update the accessible name. Edit the field, save in Interface Builder and press **Ctrl+R** in ProjectCenter. **Ctrl+Shift+D** returns to the designer. The [LumenKit guide](../kit/README.md) describes how to combine archived views and code.

`sample/Fieldnotes` is a small application whose window, menu and connections
all come from `Resources/MainMenu.gorm`. It has a `GNUmakefile` and a
ProjectCenter project. Choose **Fieldnotes** on the ProjectCenter welcome screen. Select **Interfaces → MainMenu.gorm** and click **Open in Interface Builder**. Save changes before running the project. Fieldnotes writes observations to `~/Documents/Observations.csv` inside the session. The `./lumen gorm-test` command tests this workflow in a disposable desktop.

### Try the complete edit

1. Open a copy of Fieldnotes and fold **New Observation** in the navigator to reveal **ObservationController(0)**.
2. Drag a button just left of **Needs identification review**. Double-click its title, type **Reset** and press Return.
3. Control-drag from the new button to **ObservationController(0)**. Select **clearForm:** and click **Connect**.
4. Save, then run Fieldnotes in ProjectCenter. Click **Reset** to clear Species and Location. Enter a species and click **Save Observation**.

Run `gorm/run build` followed by `gorm/run test` for the native Wayland check.
It uses a disposable project, checks the saved geometry and connections in
a separate AppKit process and launches Fieldnotes with the edited resource.
Look in `build/gorm/test/shots/` for the preview, saved design and running app.

## Source

| Path | Contents |
| --- | --- |
| `Containerfile` | Toolchain and the checksum-verified Debian source for 1.5.0-1 |
| `gorm.patch` | Changes to upstream files |
| `src/` | Workspace, canvas, navigator, library and in-app dragging |
| `compile` | Uses the [generated HIG header](../kit/LumenTokens.h) at build time and stages `InterfaceBuilder.app` inside the toolchain image |
| `tests/edit` | Drives the editor with a pointer, a keyboard and the desktop bridge |
| `tests/safe` | Opens damaged files, then saves on a full disk, in a locked folder and over another app's change |
| `tests/check.m` | Loads the saved file in a program without Interface Builder and clicks its buttons |

The patch also fixes upstream problems:

- Select All deleted the selection.
- Saving a file from an older version moved the original aside before asking for
  confirmation, so stopping at that question left no file under its own name.
- Parsing a header listed each outlet twice.
- Ending a test raised an exception in the document.

## Limits

- Interface Builder has no undo. Saving keeps no backup of the previous version.
- If you click the main window while an alert is open, the alert can end up behind it.
- A control cannot be dropped on top of a scroll view.
- Text typed into a text view is not stored in a `.gorm` file. Set it in code. The canvas also does not show placeholders and text that a composed interface sets when it loads.
- The Images and Sounds pages use upstream's layout. Adding files there by
  dragging from the file manager is untested.
- The window under test and its Stop Testing panel open in the same place.

## License

Gorm and GormCore are GPL-3.0-or-later, with some files under LGPL terms. The
InterfaceBuilder library is LGPL-2.1-or-later. The patch keeps the terms of the
files it changes. New files here are GPL-2.0-or-later; the built program as a whole
is GPL-3.0-or-later. Debian's copyright file is installed in
`/usr/local/share/doc/lumen-interface-builder` (with a compatibility symlink at `/usr/local/share/doc/lumen-gorm`).
