# ProjectCenter for LumenStep

GNUstep ProjectCenter 0.7.0 with a LumenStep interface. The application is the
unmodified Debian package. `ProjectCenterLumen.bundle` loads into it through
GNUstep's `GSAppKitUserBundles` setting and replaces the parts that you see.
Upstream still opens and saves `.pcproj` projects, writes the GNUstep makefiles,
edits and highlights files, and runs `make`, the product and `gdb`.

![Editor](screenshots/editor.png)

## Use it

| Part | What it does |
| --- | --- |
| Navigator | Files by category, symbols of the open file, a filter, a context menu |
| Editor | Tabs, line numbers, issue markers, find and replace, symbol menu, comment toggle |
| Toolbar | Run, Stop, Build, status with issue counts, search, lower panel, project settings |
| Lower panel | Issues, build log, program output, project search. Choose a row to open its line |
| New Project | LumenKit form, visual app with Gorm, GNUstep application, tool, library, framework or bundle |

| Shortcut | Action | Shortcut | Action |
| --- | --- | --- | --- |
| Ctrl+R | Build and run | Ctrl+F, Ctrl+G | Find, find next |
| Ctrl+B | Build | Ctrl+Shift+F | Find in project |
| Ctrl+. | Stop | Ctrl+/ | Toggle comment |
| Ctrl+Shift+K | Clean | Ctrl+L | Go to line |
| Ctrl+N | New file | Ctrl+E | Switch header and source |
| Ctrl+Shift+N | New project | Ctrl+0, Ctrl+J | Sidebar, lower panel |
| Ctrl+S, Ctrl+Shift+S | Save, save all | Ctrl+1 to Ctrl+4 | Lower panel tabs |
| Ctrl+[ and Ctrl+] | Previous and next tab | Ctrl+I | Project settings |

## Create an app

Choose **New visual app…** on the welcome screen or in the File menu. Name the project and choose **Create**. Gorm opens the new project's own window. The name field and output label already connect to the [controller](template/Visual/AppController.m).

1. Double-click Sam in Gorm, type Robin and press Return. Drag a control from the Library and use [Gorm’s guides](../gorm/README.md#place-a-control) to align it. Or press Ctrl+F, type a control name and press Return to insert it into free space. Control-drag from a button to the controller to connect an action.
2. Press **Ctrl+S** in Gorm. Switch to ProjectCenter and press **Ctrl+R**. Click **Greet** and check for “Hello, Robin!”
3. Choose **Project → Design in Gorm**, click **Design** or press **Ctrl+Shift+D**. The selected interface takes precedence over the project's main interface. Save in Gorm before running again. ProjectCenter builds the version on disk.
4. For a larger example, choose **Fieldnotes** on the welcome screen. Open **Interfaces → MainMenu.gorm** and choose **Open in Gorm**.

Prefer code for the layout? **New project… → LumenKit form** builds a reading time calculator. Its [controller](template/Application/AppController.m) declares labels, help, validation and the calculation. Read the [LumenKit guide](../kit/README.md) for setup, layout and adoption in existing apps. Only archived controls are editable in Gorm.

**Tidewatch** on the welcome window copies `sample/Tidewatch` to
`~/Documents/Projects` and opens it. Tidewatch is a small LumenKit application
that plots a day of tide levels. It also builds with `make` alone.

Install [Gorm](../gorm/README.md) for visual editing. The form and Tidewatch need only ProjectCenter and the developer headers.

## Build, start and test

Everything runs in rootless Podman containers. Nothing is installed on the host.
The scripts need the `localhost/lumen-desktop` image (`bash desktop/run native-test` builds it).

```sh
projectcenter/run build         # build localhost/lumen-projectcenter
projectcenter/run live          # open it in a window of your Wayland session
projectcenter/run test          # headless session test
projectcenter/run screenshots   # the same test, then update screenshots/
projectcenter/run shell         # a shell in the test container
```

The test uses a virtual pointer and keyboard on a headless native Wayland
session. It edits the sample, breaks it, follows the compiler error back to its
line, fixes it, and runs the edited application. It also creates a project with
a new class, builds and runs it, and checks that Escape in the save panel keeps
unsaved work. It edits the visual starter in Gorm and exercises the saved connections in the built app resource. Logs and images go to `build/projectcenter/`.

## Install

Follow the [Debian installation guide](../login/README.md) and install the optional developer packages. Launch **All Apps → ProjectCenter**. In a source checkout, `./lumen projectcenter` launches a disposable desktop and `./lumen personal` provides persistent projects.

### Manual integration for other desktop builders

1. Install `projectcenter.app` (0.7.0), `make`, `gobjc`, `gnustep-make` and
   `libgnustep-gui-dev`. `gdb` and `gorm.app` are optional.
2. In the build image run `bash kit/install-headers /usr/include/LumenStep`.
   The plug-in and both templates use the public include directory.
3. Run `OUT=/opt projectcenter/build.sh`. It writes
   `/opt/ProjectCenterLumen.bundle`, with the sample and both project templates inside.
4. Start with `projectcenter/start [project folder]`. `LUMEN_THEME` and
   `LUMEN_PROJECTCENTER_BUNDLE` override the theme and bundle paths.
5. Add this rule to the labwc configuration. Without it, windows get a second title bar.

   ```xml
   <windowRule identifier="ProjectCenter" title="* — ProjectCenter">
     <action name="SetDecorations" decorations="border"/>
   </windowRule>
   ```

The plug-in depends on the private layout of ProjectCenter 0.7.0, so
`build.sh` refuses other versions.

## Upstream behavior that changes

- Escape or the close button in the save panel means Cancel. Upstream discards the edits.
- Removing a file keeps it on disk unless you choose **Delete from Disk**.
- ProjectCenter no longer creates `~/PCExample` at launch or deletes it on quit.
- Building saves modified files first. Cleaning does not ask for confirmation.
- Menus and popup buttons draw inside their window. GNUstep's own menu windows
  do not appear with its Wayland backend.

## Limits

- GNUstep Make does not support spaces in project paths.
- Long lines wrap. There is no horizontal scrolling.
- Issue markers stay on their line number until the next build.
- Word completion is off, because its popup window does not appear on Wayland.
- Project settings, preferences, build options and the debugger keep the
  upstream layout with the LumenStep theme. Debugging needs `gdb`, and Gorm
  files open with `lumenstep-gorm` in the desktop session.

## Files

| Path | Contents |
| --- | --- |
| `src/Plugin.m` | Hooks into the upstream classes |
| `src/Workspace.m`, `Navigator.m`, `Editor.m`, `Panel.m` | The project window |
| `src/Welcome.m`, `NewFile.m`, `Commands.m`, `Menu.m` | Other windows, main menu, menu drawing |
| `src/Core.m`, `Core.h` | Icons, compiler message and symbol parsing, colors |
| `sample/`, `template/`, `src/Visual.m` | Tidewatch, starter sources and the Gorm archive writer |
| `run`, `session`, `test.sh`, `window_rules.py` | Container scripts |

## License

The plug-in, scripts, sample and template are GPL-2.0-or-later. ProjectCenter is
GPL-3.0-or-later, so the plug-in and ProjectCenter together are under GPL version 3.
Debian provides the ProjectCenter source (`apt-get source projectcenter.app`).
