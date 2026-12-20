# LumenStep Desktop

LumenStep Desktop is an experimental Wayland desktop for Linux. The [repository](https://github.com/NickHirras/lumenstep-desktop) contains a nested desktop and a [Debian 13 login preview](login/README.md). Our first goal is a session where someone can sign in, find their files, open applications and switch between them using the keyboard or pointer. People should be able to use their existing GTK and Qt applications alongside GNUstep apps.

[Using All Apps and customizing the dock](docs/app-launcher.md)

## What we have

- **Lumen** is a GNUstep theme. It changes how standard controls draw.
- **LumenKit** currently supplies shared AppKit drawing functions in [kit/LumenKit.h](kit/LumenKit.h). It has no X11 dependencies of its own. The GNUstep backend handles communication with the display server.
- **First-party applications** (`LumenFiles`, `LumenCalendar`, `LumenContacts`, `LumenMail`, `LumenEditor`, `LumenTerminal`, `LumenStore`, and the utility suite) build directly on GNUstep AppKit and LumenKit without depending on legacy Debian GNUstep `.app` packages. The standalone demos use disposable fixtures. In the personal session, Files opens home/Documents, Contacts and Calendar use local or connected stores, and Mail connects to Online Accounts or opens local mboxes.
- **The nested shell** runs under labwc with either GTK 3 or the opt-in AppKit shell. It launches apps and uses the foreign toplevel protocol through wlrctl to focus and manage windows. The personal desktop has network access. The demo stays offline. Use `./lumen desktop` for a temporary demo or `./lumen personal` for the [persistent profile](login/README.md).
- **System Settings** runs as a [GNUstep application](desktop/LumenSettings.m). The [shell service](desktop/settings.py) passes JSON state and accepts a fixed set of commands over an inherited Unix socket pair. The application owns navigation, search and editing. The shell owns live appearance, display rollback, audio, networking and the connection to the login seat.
- **Unified headers** combine window controls and app tools in Files, Calendar, Contacts and Mail. The [AppKit header](desktop/LumenHeader.m) loads inside LumenStep. Native Files, Calendar, Contacts, Mail and Store use xdg-shell for interactive moves, maximize, minimize and the window menu. The other backend uses XWayland and the session’s F13 binding. The [window rules](desktop/config/rc.xml) match initial titles so secondary windows keep their own title bars. Check these titles when upgrading the Debian apps. Run `bash desktop/header-test` after building the desktop image to check both layouts, RTL, disabled controls, document state, close vetoes and GTK assets.
- **Header layout** follows the [HIG window controls](docs/hig/README.md#2-window-controls). Reserve the full top `LMSizeHeader` (48 units) of a surface already attached to a window and call `[LMHeaderClass() attachTo:surface title:name]`. The title uses a represented file’s basename when available. The caption forwards drags and double-clicks to the header. Use the [LumenKit strip API](kit/README.md#window-headers) to replace it with tabs. Secondary-click the background for window commands. Window and the Dock list sibling windows. Use **F10** for the local AppKit menu in the mixed session.
- **Legacy toolbars** keep their 59-unit row and call `attachTo:title:menuX:`. Close takes the last 32 units of the old leading area ending at `menuX + 12`. The label uses the space between the size commands and Close with an 8-unit gap, leaving the app's trailing tools alone. The header passes through hits for sibling controls and custom regions declared by `ownsHeaderPoint:`. Migrate a window to the full row when its tools have their own space.
- **Window decorations** share [Cairo artwork](desktop/decorations.py) and the [labwc theme](desktop/config/themerc). Labwc supplies shadows, invisible resize areas and rounded title bars. A [patch](desktop/rounded.patch) to the private wlroots 0.18.2 build clips Wayland toplevels and XWayland windows during compositing and hit testing. The [corner code](desktop/corners.h) blends edge pixels at the session’s 1× scale. The unified header sets WM_WINDOW_ROLE to `lumen-unified` to request rounded upper corners. Other clients keep their compositor title bar. Maximized and full-screen surfaces skip clipping.
- **Native global menus** follow the compositor’s keyboard focus. A [single-seat extension](desktop/appmenu.h) in the private wlroots build implements [KDE AppMenu v2](https://wayland.app/protocols/kde-appmenu) and the menu requests from [GTK shell v1](https://github.com/GNOME/gtk/blob/3.24.49/gdk/wayland/protocol/gtk-shell.xml). It associates D-Bus addresses with individual surfaces and drops them on release or surface destruction. GTK modal, present, startup and bell requests are ignored. Qt 6 uses Plasma’s platform theme to export DBusMenu. Mousepad exports GMenu and Gio actions directly.
- **[Notifications](docs/notifications.md)** use the session bus and the existing panel. Click the bell or press **Super+N** to review alerts, search history and turn on Do Not Disturb.
- **Focus handoff** uses an atomically replaced, private `$XDG_RUNTIME_DIR/lumen-active` file. It contains NUL-delimited fields for the surface identity, app ID and optional menu metadata, an X11 marker, or an empty record when focus clears. The [panel](desktop/menus.py) monitors this file and opens an X connection only for X11 focus. This mechanism assumes trusted clients in one disposable container.
- **XWayland menus** use `_NET_ACTIVE_WINDOW` and the session’s [AppMenu registrar](desktop/registrar.py). A [GNUstep bundle](desktop/LumenMenus.m) exports NSMenu through libdbusmenu and dispatches selections through AppKit. The panel also understands GTK’s X11 menu and action properties.
- **Native testing** runs `./lumen desktop-test` with labwc 0.8.3 built using `-Dxwayland=disabled`, the XWayland executable masked and `DISPLAY` unset. The [application tests](desktop/native-apps-test) verify the loaded backend and theme, revise a stored appointment, create a contact, flag and filter local mail, switch folders and check the body of an unsent message. The suite also tests an AppKit menu action, pointer and keyboard input, a UTF-8 clipboard round trip, maximization, saving Markdown and switching Editor tabs, then invokes File → New in Qt and GTK. The mixed `./lumen desktop-mixed-test` also switches from a native Qt window back to GNUstep.
- **The individual launchers** build isolated demos. Interactive demos use the X display, which means XWayland in our Wayland session. Xvfb provides automated test displays. Neither mode installs a login session.

## AppKit shell migration

Try the native shell in the disposable desktop with `LUMEN_SHELL_UI=appkit ./lumen desktop`. The [installed session](login/README.md#choosing-the-shell) also has an opt-in switch. GTK remains the default and the recovery path. You can change shells without converting your saved settings or pins.

### Who owns each surface

- [LumenShell](desktop/LumenShell.m) creates borderless GNUstep windows and uses LumenKit for drawing. [DesktopLayers](wayland/DesktopLayers.inc) assigns a Wayland layer role before each window is ordered front. The compositor supplies the logical output sizes. The panel reserves 36 points. In fixed mode the dock reserves its height plus the bottom margin. In dodge mode labwc moves the overlay as windows approach the bottom edge.
- The [panel](desktop/NativePanel.inc) renders menus, submenus, shortcuts, disabled rows and checkmarks. The star always opens the system menu. With no focused window it reads **LumenStep**. An app with its own menu gets a separate clickable title beside the star. Otherwise the star and app name form one system menu button. [The menu bridge](desktop/native_panel.py) follows compositor focus and the existing registrar, observes DBusMenu and GMenu, and invokes the matching action. A popup can temporarily take keyboard focus. GTK clipboard actions wait for the original window to regain focus and re-enable the action.
- The [dock](desktop/NativeDock.inc) and [All Apps](desktop/NativeLauncher.inc) send application IDs and selections back to the [launcher service](desktop/native_launcher.py). Installed sessions use the existing menu catalog, window groups and atomic pin store. The demo uses its bundled applications and an in-memory order. The [dock guide](docs/app-launcher.md) covers keyboard and pointer controls.
- [Status and quick controls](desktop/NativeControls.inc) draw tray items, device controls and capture selection overlays. [Transient views](desktop/NativeDialogs.inc) handle the application switcher, Force Quit, logout and session restore. The Alt+Tab highlight starts moving with the title change, using the dock’s monotonic clock. It jumps directly to the selected icon when cycling across the ends of the strip or when animations are disabled. Capture, sound, networking, power, settings, notifications from tray applications and session management keep their existing service connections. System Settings and Screenshot & Recording remain separate AppKit processes.
- [The bridge](desktop/native_layers.py) uses an inherited socket pair. Each JSON line can be followed by a length-delimited image. Blocking I/O runs outside both UI loops. The helper exits on EOF. Heartbeat checks count active unanswered pings rather than raw monotonic elapsed time across system suspend or cgroup freezes, grant a post-wake grace window (via `PrepareForSleep` and timer-stall detection) with bounded in-place helper recovery during resume, and restore GTK in place if the helper dies, stalls while active or lacks a required protocol. Restarting the service itself remains the installed supervisor's job.

### Verification

Run these checks from the project root. The native desktop tests require the helper to survive. The two-output test also kills it deliberately to exercise recovery.

```sh
export LUMEN_SHELL_UI=appkit
./lumen desktop-native-test
./lumen media-keys-test
./lumen switcher-test
./lumen unresponsive-test
./lumen capture-test
bash desktop/displays-test
bash desktop/restore-test
./lumen session-test trixie
./lumen session-test sid
LUMEN_TEST_FRESH=1 ./lumen session-test trixie
```

The desktop test exercises GNUstep, GTK and Qt actions, live Editor checkmarks and clipboard transfers. Display tests cover hotplug, rotation, mixed scales, exclusive zones, drag cancellation, search, pinning and the fallback. The VM checks cover a packaged shell on the login seat. Unset `LUMEN_SHELL_UI` to run the GTK path.

### Before changing the default

The [scaled backing store](wayland/layer-scale.patch) uses the output's integer buffer scale and lets the compositor downsample for fractional scales. It caps extra pixels on large outputs. The AppKit shell uses unrounded font metrics so text drawn in multiple glyph runs keeps its spacing across scales. Test physical mixed-DPI displays, multiple seats and input methods before switching the default. The custom AppKit views have keyboard controls, but screen-reader support and composed input need further work. The service still uses GObject, GTK models, icon resolution, Cairo artwork and unmapped fallback views.

## Native GNUstep

`./lumen desktop` loads the [owned Wayland/Cairo bundle](wayland/src) for Files, Calendar, Contacts, Mail, Editor, Controls and Store. The mixed session keeps the packaged X11 backend for its six GNUstep apps. The separate Weston smoke test exercises the gallery without LumenStep’s compositor or global menu.

The theme loads [LumenAccessibility](desktop/LumenAccessibility.m) in the desktop and in installed app launchers with a session bus. The runtime supplies ATK and the AT-SPI bridge. Set `NO_AT_BRIDGE=1` before starting an app to opt out. The bridge follows Wayland keyboard focus and AppKit first responders. It walks the view tree when a client requests it, skips hidden controls and represents a field and its temporary field editor as one object. Secure fields have a password role and no readable text, caret or selection.

Use real child views for individually actionable controls. Give each a stable `accessibilityLabel` and implement `accessibilityPerformPress` for custom activation. Ordinary buttons use their existing AppKit command. The bridge reads `accessibilityHelp`, `accessibilitySelected`, `accessibilityExpanded` and `accessibilityRequired` when present. Text ranges use Unicode code points and refer to the displayed text. In Editor that means the loaded page, including the current Markdown presentation. Painted regions without corresponding views and individual table cells still need accessibility support.

After building the desktop image, run `bash desktop/accessibility-test`. It runs a private Wayland session and AT-SPI registry, uses a client to operate Calculator and edit an Editor selection across a supplementary character, operates Find and Replace, checks close sheet and password isolation and verifies Orca’s focus and caret event log. Only Orca gets a private Xvfb display for xkbcomp. Speech and braille output are disabled. Captures go to `build/accessibility/`. Set `LUMEN_TEST_IMAGE` to reuse an image with the dependencies listed in the [test launcher](desktop/accessibility-test).

Cursor images can load before a seat has a pointer. The backend defers applying the cursor until a pointer is available and keeps theme-owned buffers separate from custom images.

Each native toplevel sets its app ID and title, requests labwc decorations through xdg-decoration and attaches a KDE AppMenu object to its own surface. The existing [menu exporter](desktop/LumenMenus.m) supplies its session bus address. The backend draws into a private Cairo backing surface and copies completed frames into non-busy SHM buffers on flush, deferring surface commits and resize configuration acknowledgments until AppKit finishes painting the new size. Closing a document releases its menu, decoration and surface.

The native session starts a dedicated [GNUstep pasteboard server](wayland/WaylandPasteboard.m). Both the server and the Wayland backend [check socket readiness](wayland/WaylandRead.h) without waiting for the next event. This keeps the server available when an app checks Paste while validating its menus. The idle socket regression runs in `./lumen wayland-test`. It uses wlroots data-control v1 on the private seat, requests text when a client pastes and marks its own offers to prevent feedback. Imports are limited to 8 MiB and 1.5 seconds. Only the general plain-text clipboard crosses toolkits. The bridge does not connect to the parent desktop clipboard.

The [drag backend](wayland/WaylandDrag.inc) uses [Wayland data devices](https://wayland.freedesktop.org/docs/html/apa.html#protocol-spec-wl_data_device_manager) version 3 and a separate AppKit drag pasteboard. Views register for `NSFilenamesPboardType` or `NSStringPboardType` and handle ordinary AppKit drag events. File targets can inspect paths during hover. Text transfers begin on release. Incoming transfers have a three-second deadline and an 8 MiB limit, with at most 1,024 local paths. Only copy is negotiated.

`./lumen drag-test` drives a virtual pointer between an [independent GTK client](desktop/drag-peer.py), Controls and Editor. The test sends a URI list with a space and accented characters in a dummy package name, then checks the text inserted in Editor through the clipboard. The GTK fixture is empty. The test also drags a real RTF file from Files (`LumenFiles`) to Controls and a [documentation package](desktop/sample-package) from Assets to Store. It checks the package identity and confirms that it remains uninstalled.

## First desktop milestones

1. **Expand native application support.** Test complex input methods, fractional scaling and keyboard-only workflows across the native applications. Keep the Weston test independent of the desktop.
2. **Harden the nested session.** Test the existing labwc prototype for accessibility, screen sharing, multiple outputs, scaling and keyboard-only navigation. Investigate the transient XWayland property warnings and support multiple documents per application.
3. **Try daily workflows.** Exercise opening a file from Files, choosing a default application, opening a link, switching windows, notifications and searching across apps. Test with third-party GTK, Qt and X11 clients. Test undo, recovery after an interrupted save and profile migration across upgrades.
4. **Harden the login preview.** The QEMU tests cover APT installation, greetd startup, the packaged dock applications, persistence across two logins, logout and package removal. Verify portals, screen locking across multiple displays, suspend, recovery and additional display managers before recommending a daily login.

## Repository planning

Start with one repository so a shared component and its consumers can change in a single review. Keep generated bundles, downloaded upstream source trees, screenshots from private sessions and user documents out of version control. Before distributing builds, audit third-party code, assets, notices and source distribution obligations against the [licensing inventory](LICENSING.md). Track which app versions each integration supports.

Useful upstream references include the [GNUstep backend](https://github.com/gnustep/libs-back), its [Wayland implementation](https://github.com/gnustep/libs-back/tree/master/Source/wayland) and the [Wayland protocol repository](https://gitlab.freedesktop.org/wayland/wayland-protocols).
