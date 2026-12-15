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
| New Project | A LumenKit application, or the upstream application, tool, library, framework and bundle |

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

**Explore the Sample** on the welcome window copies `sample/Tidewatch` to
`~/Documents/Projects` and opens it. Tidewatch is a small LumenKit application
that plots a day of tide levels. It also builds with `make` alone.

With [Gorm](../gorm/README.md) installed, **Design an Interface** opens a personal copy of Fieldnotes. Select **Interfaces → MainMenu.gorm** and click **Open in Gorm**. Save the interface, then return to ProjectCenter and click **Run**.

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
unsaved work. Logs and images go to `build/projectcenter/`.

## Install

Follow the [Debian installation guide](../login/README.md) and install the optional developer packages. Launch **Applications → ProjectCenter**. In a source checkout, `./lumen projectcenter` launches a disposable desktop and `./lumen personal` provides persistent projects.

### Manual integration for other desktop builders

1. Install `projectcenter.app` (0.7.0), `make`, `gobjc`, `gnustep-make` and
   `libgnustep-gui-dev`. `gdb` and `gorm.app` are optional.
2. Put `kit/LumenKit.h` at `/usr/include/LumenStep/LumenKit.h`. The plug-in,
   the sample and new LumenKit projects include it from there.
3. Run `OUT=/opt projectcenter/build.sh`. It writes
   `/opt/ProjectCenterLumen.bundle`, with the sample and the project template inside.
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
| `sample/`, `template/` | Tidewatch and the LumenKit project template |
| `run`, `session`, `test.sh`, `window_rules.py` | Container scripts |

## License

The plug-in, scripts, sample and template are GPL-2.0-or-later. ProjectCenter is
GPL-3.0-or-later, so the plug-in and ProjectCenter together are under GPL version 3.
Debian provides the ProjectCenter source (`apt-get source projectcenter.app`).
