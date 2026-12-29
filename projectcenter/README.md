# ProjectCenter for LumenStep

GNUstep ProjectCenter 0.7.0 built from checksum-verified source with a LumenStep
interface. `ProjectCenterLumen.bundle` loads into it through
GNUstep's `GSAppKitUserBundles` setting and replaces the parts that you see.
ProjectCenter uses the unified 48-unit `LumenHeader`, vector-icon `LMBarButton`
controls (`LMIconPlay`, `LMIconStop`, `LMIconInfo`), hover/selection springs,
and wavy `LMProgress` build/run feedback.
Upstream still opens and saves `.pcproj` projects, writes the GNUstep makefiles,
edits and highlights files, and runs `make`, the product and `gdb`.

![Editor](screenshots/editor.png)

## Use it

| Part | What it does |
| --- | --- |
| Navigator | Files by category, symbols of the open file, a filter, a context menu |
| Editor | Scrollable horizontal file tabs (`LMTabScrollView` + **All Tabs** overflow pill), line numbers, issue markers, find and replace, symbol menu, comment toggle |
| Toolbar | Run, Stop, Build, status with issue counts, search, lower panel, project settings |
| Lower panel | Issues, build log, program output, project search. Choose a row to open its line |
| New Project | LumenKit form, collection with reader, desktop widget, visual app with Interface Builder, GNUstep application, tool, library, framework or bundle |

| Shortcut | Action | Shortcut | Action |
| --- | --- | --- | --- |
| Ctrl+R | Build and run | Ctrl+F, Ctrl+G | Find, find next |
| Ctrl+B | Build | Ctrl+Shift+F | Find in project |
| Ctrl+. | Stop | Ctrl+/ | Toggle comment |
| Ctrl+Shift+K | Clean | Ctrl+L | Go to line |
| Ctrl+N | New file | Ctrl+E | Switch header and source |
| Ctrl+Shift+N | New project | Ctrl+0, Ctrl+J | Reset editor zoom or toggle sidebar, lower panel |
| Ctrl+S, Ctrl+Shift+S | Save, save all | Ctrl+1 to Ctrl+4 | Lower panel tabs |
| Ctrl+[ and Ctrl+] | Previous and next tab | Ctrl+I | Project settings |
| Ctrl+W | Close the current tab or window | Ctrl+Shift+W | Close the current window |
| Ctrl+Q | Quit ProjectCenter | Ctrl+Shift+D | Design in Interface Builder |

Drag the navigator divider to change its width, drag toward the edge to fold it, or pull the edge handle to reopen it. The toolbar button toggles the navigator. **Ctrl+0** also toggles it when focus is outside the source editor. **Ctrl+P** brings it back and focuses Filter files. In a narrow or portrait window the editor takes priority. You can still open the navigator temporarily without changing the layout that returns when you widen the window. Choose **View → Reset Sidebar** to restore the default layout.

Pinch or hold **Ctrl** while scrolling over source text to zoom around the line under the pointer. With source text focused, use **Ctrl++** or **Ctrl+=** to zoom in, **Ctrl+-** to zoom out and **Ctrl+0** to return to actual size. You can also choose **Zoom In**, **Zoom Out** or **Actual Size** from **View**. Each open editor tab keeps its own zoom from 50% to 400%. The editor status row shows the percentage when it differs from 100%.

## Create an app

Choose **New visual app…** on the welcome screen or in the File menu. Name the project and choose **Create**. Interface Builder opens the new project's own window. The name field and output label already connect to the [controller](template/Visual/AppController.m).

1. Double-click Name in Interface Builder, type Guest and press Return. Repeat with Sam and change it to Robin. The field’s accessible name follows the visible label through its `fieldLabel` outlet. Drag a control from the Library and use [Interface Builder’s guides](../gorm/README.md#place-a-control) to align it. Or press Ctrl+F, type a control name and press Return to insert it into free space. Control-drag from a button to the controller to connect an action.
2. Press **Ctrl+S** in Interface Builder. Switch to ProjectCenter and press **Ctrl+R**. Click **Greet** and check for “Hello, Robin!”
3. Choose **Project → Design in Interface Builder**, click **Design** or press **Ctrl+Shift+D**. The selected interface takes precedence over the project's main interface. Save in Interface Builder before running again. ProjectCenter builds the version on disk.
4. For a larger example, choose **Fieldnotes** on the welcome screen. Open **Interfaces → MainMenu.gorm** and choose **Open in Interface Builder**.

Prefer code for the layout? **New project… → LumenKit form** builds a reading time calculator. Its [controller](template/Application/AppController.m) declares labels, help, validation and the calculation. Read the [LumenKit guide](../kit/README.md) for setup, layout and adoption in existing apps. Only archived controls are editable in Interface Builder.

**New project… → Collection with reader** builds a local shorebird guide. Choose Sanderling with two Down presses. Press Return or Ctrl+R in the guide to read it. Narrow the window, change appearance, then choose Back to Shorebirds or press Escape. The [controller](template/Reader/AppController.m) declares the articles and connects the menu to [LMReader](../kit/LumenReader.h). LumenKit handles the list, selection, compact navigation and reading width.

**New project… → Desktop widget** opens `Resources/widget.json`, a tide and daylight card, with its data in `Resources/source.py`. **Ctrl+B** checks syntax, schema, data isolation, contrast and 12 layout cells with the desktop's [validator](../desktop/widgets.py). Problems appear in Issues. Choose one to open its line. A passing build writes `build/contact-sheet.png` and `build/NAME.lumenwidget`, a shareable bundle without local paths or approvals. **Ctrl+R** opens a preview of the contact sheet and sends the bundle to **Create My Widget** when Desktop Widgets is running. Use **Send to Desktop Widgets** to send it again or **Export .lumenwidget…** to save a copy. Without the desktop's validator, the build checks only syntax and structure and says so. The preview shows the sample values. It does not run `source.py`.

**Tidewatch** on the welcome window copies `sample/Tidewatch` to
`~/Documents/Projects` and opens it. Tidewatch is a small LumenKit application
that plots a day of tide levels. It also builds with `make` alone.

Install [Interface Builder](../gorm/README.md) for visual editing. The form, reader, widget and Tidewatch need only ProjectCenter and the developer headers.

## Assistant & Desktop MCP

`ProjectCenterLumen.bundle` exports `org.lumenstep.MCP` (`GetContext` and `Perform`) on the session bus under `org.lumenstep.projectcenter` while ProjectCenter is running, and `lumen-mcp` exposes `projectcenter_*` tools (`desktop/project_studio.py`) so coding agents in **Assistant** (`Super+A`) and external MCP clients can scaffold, compile, inspect and launch native Objective-C / LumenKit applications:

- `projectcenter_list_templates` and `projectcenter_get_active_window` (Tier 1 · Read) list first-party starters (`form`, `reader`, `visual`, `tidewatch`) and user projects, and query live workspace paths, `.gorm` interfaces (`gorm_files`), active tab, dirty buffers, build/run phase and parsed `LPCIssue` diagnostics (`path`, `line`, `column`, `level`, `message`).
- `projectcenter_open_project` (Tier 2 · Draft & Window Control) opens a project in ProjectCenter at an optional file and 1-based line (`open_project` / `open_file_line`), or runs the built `.app` on native Wayland (`action: "run_app"`). Running asks first unless a `projectcenter_build_project` approved in the same conversation made that program and it has not changed since.
- `projectcenter_create_project` and `projectcenter_build_project` (Tier 3 · Write, inline approval in Safe Mode) scaffold validated PascalCase `.pcproj` + `GNUmakefile` + LumenKit sources (with optional `app_controller_h` / `app_controller_m` overrides) and run `nice -n 15 make -j2` with structured GCC / linker line-and-column diagnostics, attaching **Open \<Name\> in ProjectCenter** and **Launch \<Name\>.app** outcome chips in Assistant.

- `projectcenter_inspect_gorm` (Tier 1 · Read) reads a `.gorm` interface's custom classes, outlets, actions and archived strings, then compares them with the project's `.h` and `.m` files. `mismatches` names each `missing_outlet`, `missing_action` and `missing_class` before it fails at launch. LumenKit and GNUstep classes are not checked.
- `projectcenter_verify_app` (Tier 2 · Draft & Window Control) runs a built `.app` offscreen and returns three captures, a contact sheet and any runtime errors. It asks first under the same rule as `run_app`.

- `projectcenter_compose_gorm` (Tier 3 · Write) writes a `.gorm` interface from a description. See below.
- `gorm_open_interface` (Tier 2 · Draft & Window Control) and `gorm_get_active_window` (Tier 1 · Read) open an interface in [Interface Builder](../gorm/README.md#desktop-bridge) and report what it shows.

### Compose an interface

`projectcenter_compose_gorm` turns a JSON description into `Resources/MainMenu.gorm`. The result is an ordinary archive: the app loads it with `NSBundle`, and Interface Builder can open, edit and save it.

```json
{
  "controller": {"class": "AppController"},
  "menu": ["app", "edit", {"title": "Convert", "items": [
    {"title": "Convert Now", "action": "convert:", "key_equivalent": "k"}]}, "window"],
  "windows": [{
    "title": "TempConverter", "width": 480, "height": 180, "min_width": 320, "outlet": "window",
    "controls": [
      {"id": "celsiusLabel", "type": "label", "title": "Celsius", "frame": [24, 136, 432, 20]},
      {"type": "text_field", "frame": [24, 100, 432, 32], "labeled_by": "celsiusLabel", "outlet": "celsiusField"},
      {"type": "label", "title": "No result yet", "frame": [24, 68, 432, 20], "outlet": "resultField"},
      {"type": "button", "title": "Convert", "frame": [24, 24, 120, 32], "key_equivalent": "return", "action": "convert:"}
    ]
  }]
}
```

- Frames are `[x, y, width, height]` in points. As everywhere in AppKit, `y` is measured up from the bottom of the window content, or of the box that holds the control.
- Control types are `label`, `text_field`, `secure_text_field`, `search_field`, `button`, `checkbox`, `popup_button`, `slider`, `progress_indicator`, `box`, `scroll_text_view` and `table_view`.
- `outlet` connects the controller to a control or window. `action` connects a control or menu item to `target`: the controller unless you name `first_responder`, `owner` or another `id`.
- `menu` lists standard menus (`app`, `file`, `edit`, `window`, `help`) and your own, in order. The default is `app`, `edit`, `window`.
- Tab moves through the controls in reading order. A control stays at the top left of its window, and widens with it when it spans the window between equal margins. `autoresizing` changes that.
- `labeled_by` makes a text field an `LMLabeledField` that takes its accessible name from the label. Import `LumenField.inc` in one `.m` file. The window class `LMUtilityWindow` needs `LumenUtility.inc`.

The interface is written even when the layout needs work, and `layout_warnings` says where: `overlap`, `out_of_bounds`, `margin` (24 points), `spacing` (8 points, or 4 below a label), `clipped` text, `compact` problems at the minimum window size, and inputs without an `accessibility` name. `missing_in_source` lists the outlets, actions and classes to add to the project's code. `unconnected_outlets` lists those that nothing in the interface fills. The previous interface stays beside the new one as `MainMenu.gorm~`. An interface with unsaved changes in Interface Builder is not replaced.

The writer is a small AppKit program, `lumen-gorm-compose`, built by `projectcenter/build-gorm-compose`. The tool uses an installed copy, or compiles one into `~/.cache/lumenstep/gorm-compose`. It runs on a private `Xvfb` display with a temporary home.

GNUstep archives have no place for a field's placeholder, a slider's value or a text view's text. The writer stores each as a string connected to the control, which is set when the app loads the interface. Interface Builder keeps these connections and lists them in the Connections inspector, but its canvas shows the control without them.

Table columns without a `width` share the table equally at every window size. After you save the file in Interface Builder, they do so only from the second time the window changes width.

### Verify an app offscreen

`projectcenter_verify_app` runs the app on a private `Xvfb` display, so nothing appears on the desktop or takes focus. It captures three cells in one run:

| Cell | Checks |
| --- | --- |
| `light_default` | Light appearance at the window's own size |
| `dark_default` | A live switch to dark. The window must get darker |
| `light_compact` | A live switch back to light at 320 × 480, or the window's minimum size if larger |

Each cell must show content. The app must keep running and log no Objective-C exceptions. `ok` is true only when everything passes. The result attaches an **Open Verification Sheet in Preview** chip, also after a failed run that captured a window. Captures are private (`0600`) in `$XDG_RUNTIME_DIR/lumen-studio-verify/` and disappear at logout.

The app gets a temporary home, runtime folder, clipboard and notification server. This keeps test runs out of your session, but it is not a sandbox: the app runs with your account's permissions, as it does with **Run**. The tool never builds, because building needs its own approval. The checks do not judge layout or wording, so look at the contact sheet too.

The verifier needs the `xvfb` package. From Python, `verify_lumenkit_app(path, display='wayland')` uses the current LumenStep compositor instead, and only when all its outputs are headless.

## Closing a project

Ctrl+W closes a tab when several are open. With a single tab it requests window close. Ctrl+Shift+W addresses the whole window. After save checks, closing the last idle project exits ProjectCenter. Minimized projects still count. Use ProjectCenter → Welcome to open the launcher explicitly.

During a build, clean, run or debug session, closing a clean project leaves a modeless Activity window with **Open Project** and **Stop**. Closing the Activity window returns to the project so controls remain reachable. Reopening the project preserves the running job. Finishing the last job closes the fallback window unless you reopened the project. Save outstanding changes before closing a busy project.

Ctrl+Q asks to stop live work across projects. Cancel leaves it running. Stop and Quit waits for completion before the normal file review. The separate app you build owns its own window lifetime. See [Purposeful Lifetime](../docs/hig/README.md#purposeful-lifetime) and the [kit guide](../kit/README.md#close-and-quit). The Activity window is local to ProjectCenter. Desktop Activities and shell reconnection remain separate work.

## Build, start and test

Everything runs in rootless Podman containers. Nothing is installed on the host.
The scripts need the `localhost/lumen-desktop` image (`bash desktop/run native-test` builds it).

```sh
projectcenter/run build         # build localhost/lumen-projectcenter
projectcenter/run live          # open it in a window of your Wayland session
projectcenter/run test          # headless session and safe saving tests
projectcenter/run screenshots   # the same test, then update screenshots/
projectcenter/run shell         # a shell in the test container
```

The test uses a virtual pointer and keyboard on a headless native Wayland
session. It edits the sample, breaks it, follows the compiler error back to its
line, fixes it, and runs the edited application. It also creates a project with
a new class, builds and runs it, and checks that Escape in the save panel keeps
unsaved work. It edits the label and value in Interface Builder, checks that the controller source is unchanged, then verifies the accessible name and a single Greet dispatch in the built resource. It also creates the collection starter, closes all three starters by keyboard and checks ProjectCenter exit status. A delayed sample build exercises Cancel, reopening, automatic exit and Stop and Quit. A second session
beside it opens a source file with older text, saves on a full disk and saves
over a file that another app changed or deleted. Logs and images go to
`build/projectcenter/`, with those of the second session in `safe/`.

## Install

Follow the [Debian installation guide](../login/README.md) and install the optional developer packages. Launch **All Apps → ProjectCenter**. In a source checkout, `./lumen projectcenter` launches a disposable desktop and `./lumen personal` provides persistent projects.

### Manual integration for other desktop builders

1. Build and stage ProjectCenter 0.7.0 from `projectcenter/Containerfile.build` and `projectcenter/compile` (with `make`, `gobjc`, `gnustep-make`, and `libgnustep-gui-dev`). `gdb` and Interface Builder are optional.
2. In the build image run `bash kit/install-headers /usr/include/LumenStep`.
   The plug-in and the templates use the public include directory.
3. Run `OUT=/opt projectcenter/build.sh`. It writes
   `/opt/ProjectCenterLumen.bundle`, with the sample and all four project templates inside.
4. Start with `projectcenter/start [project folder]`. `LUMEN_THEME`,
   `LUMEN_PROJECTCENTER`, and `LUMEN_PROJECTCENTER_BUNDLE` override the theme, binary, and bundle paths.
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
- A project or source file is written whole before it takes the place of the one
  that is there, so a full disk costs nothing. Upstream emptied the project first.
- If another app changed a file that has unsaved changes here, **Save** keeps the
  other version beside it as “Name (2).m”. **Use the Other Version** drops the
  changes made here. A file that was moved or deleted is only put back if you save it.
- A source file that is not UTF-8 opens for reading only. Upstream showed it empty,
  and saving then emptied it.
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
  upstream layout with the LumenStep theme. Debugging needs `gdb`, and `.gorm`
  files open with `lumenstep-interface-builder` in the desktop session.

## Files

| Path | Contents |
| --- | --- |
| `src/Plugin.m` | Hooks into the upstream classes |
| `src/Workspace.m`, `Navigator.m`, `Editor.m`, `Panel.m` | The project window |
| `src/Safe.m` | Writing project and source files safely, older text, changes made by other apps |
| `src/Welcome.m`, `NewFile.m`, `Commands.m`, `Menu.m` | Other windows, main menu, menu drawing |
| `src/Core.m`, `Core.h` | Icons, compiler message and symbol parsing, colors |
| `gorm_compose.m`, `build-gorm-compose` | Writes a `.gorm` interface from a JSON description |
| `src/MCP.m` | Session D-Bus `org.lumenstep.MCP` (`org.lumenstep.projectcenter`) live workspace and build bridge |
| `sample/`, `template/`, `src/Visual.m` | Tidewatch, starter sources and the Gorm archive writer |
| `run`, `session`, `test.sh`, `test-safe.sh`, `test-session.sh`, `window_rules.py` | Container scripts |

## License

The plug-in, scripts, sample and template are GPL-2.0-or-later. ProjectCenter is
GPL-3.0-or-later, so the plug-in and ProjectCenter together are under GPL version 3.
Debian provides the ProjectCenter source (`projectcenter.app` 0.7.0-3) and its copyright file is installed in `/usr/local/share/doc/lumen-projectcenter`.
