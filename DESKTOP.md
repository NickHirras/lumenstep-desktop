# LumenStep Desktop

LumenStep Desktop is an experimental Wayland desktop for Linux. The [repository](https://github.com/NickHirras/lumenstep-desktop) contains a nested desktop and a [Debian 13 login preview](login/README.md). Our first goal is a session where someone can sign in, find their files, open applications and switch between them using the keyboard or pointer. People should be able to use their existing GTK and Qt applications alongside GNUstep apps.

[Using All Apps and customizing the dock](docs/app-launcher.md)

## What we have

- **Lumen** is a GNUstep theme. It changes how standard controls draw.
- **LumenKit** currently supplies shared AppKit drawing functions in [kit/LumenKit.h](kit/LumenKit.h). It has no X11 dependencies of its own. The GNUstep backend handles communication with the display server.
- **First-party applications** (`LumenFiles`, `LumenCalendar`, `LumenContacts`, `LumenMail`, `LumenEditor`, `LumenTerminal`, `LumenStore`, and the utility suite) build directly on GNUstep AppKit and LumenKit without depending on legacy Debian GNUstep `.app` packages. The standalone demos use disposable fixtures. In the personal session, Files opens home/Documents, Contacts and Calendar use local or connected stores, and Mail connects to Online Accounts or opens local mboxes.
- **The nested shell** runs under labwc with AppKit. It launches apps and uses the foreign toplevel protocol through wlrctl to focus and manage windows. The personal desktop has network access. The demo stays offline. Use `./lumen desktop` for a temporary demo or `./lumen personal` for the [persistent profile](login/README.md).
- **System Settings** runs as a [GNUstep application](desktop/LumenSettings.m). The [shell service](desktop/settings.py) passes JSON state and accepts a fixed set of commands over an inherited Unix socket pair. The application owns navigation, search and editing. The shell owns live appearance, display rollback, audio, networking and the connection to the login seat.
- **Unified headers** combine window controls and app tools across built-in LumenStep apps. The [AppKit header](desktop/LumenHeader.m) loads inside LumenStep and uses xdg-shell for interactive moves, maximize, minimize and the window menu. The [window rules](desktop/config/rc.xml) match initial titles so secondary windows keep their own title bars. Run `bash desktop/header-test` after building the desktop image to check LTR and RTL header geometry, disabled controls, document state, close vetoes and GTK assets.
- **Header layout** follows the [HIG window controls](docs/hig/README.md#2-window-controls). Reserve the full top `LMSizeHeader` (48 units) of a surface already attached to a window and call `[LMHeaderClass() attachTo:surface title:name]`. The title uses a represented file’s basename when available. The caption forwards drags and double-clicks to the header. Use the [LumenKit strip API](kit/README.md#window-headers) to replace it with tabs. Secondary-click the background for window commands. Window and the Dock list sibling windows.
- **Window decorations** share [Cairo artwork](desktop/decorations.py) and the [labwc theme](desktop/config/themerc). Labwc supplies shadows, invisible resize areas and rounded title bars. A [patch](desktop/rounded.patch) to the private wlroots 0.18.2 build clips Wayland toplevels and XWayland windows during compositing and hit testing. The [corner code](desktop/corners.h) blends edge pixels at the session’s 1× scale. Border-only unified windows keep rounded corners from their labwc window rules. Other clients keep their compositor title bar. Maximized and full-screen surfaces skip clipping.
- **Native global menus** follow the compositor’s keyboard focus. A [single-seat extension](desktop/appmenu.h) in the private wlroots build implements [KDE AppMenu v2](https://wayland.app/protocols/kde-appmenu) and the menu requests from [GTK shell v1](https://github.com/GNOME/gtk/blob/3.24.49/gdk/wayland/protocol/gtk-shell.xml). It associates D-Bus addresses with individual surfaces and drops them on release or surface destruction. GTK modal, present, startup and bell requests are ignored. Qt 6 uses Plasma’s platform theme to export DBusMenu. Mousepad exports GMenu and Gio actions directly.
- **[Notifications](docs/notifications.md)** use the session bus and the existing panel. Click the bell or press **Super+N** to review alerts, search history and turn on Do Not Disturb.
- **Focus handoff** uses an atomically replaced, private `$XDG_RUNTIME_DIR/lumen-active` file. It contains NUL-delimited fields for the surface identity, app ID and optional menu metadata, an X11 marker, or an empty record when focus clears. The [panel](desktop/menus.py) monitors this file and opens an X connection only for X11 focus. This mechanism assumes trusted clients in one disposable container.
- **XWayland menus** use `_NET_ACTIVE_WINDOW` and the session’s [AppMenu registrar](desktop/registrar.py). A [GNUstep bundle](desktop/LumenMenus.m) exports NSMenu through libdbusmenu and dispatches selections through AppKit. The panel also understands GTK’s X11 menu and action properties.
- **Electron menus** arrive at the same registrar on Wayland, under a number that means nothing outside the app, because Electron does not yet [bind them to a surface](https://github.com/electron/electron/pull/54629). The registrar goes by the process. When an app has several windows, it compares their menus and shows one only if they all offer the same commands: Electron runs a command on the window with the focus, whichever menu it came from. So the panel also waits for that window to have the focus back before it sends the command. An app with a menu that differs from window to window gets none in the panel. Electron tells the panel about a changed checkbox only when something else in the menu changes ([its bug](https://github.com/electron/electron/issues/56070)).
- **Panel keyboard test.** After building the desktop image, run `bash desktop/panel-keys-test` for the keyboard and AT-SPI paths in Editor, FeatherPad and Mousepad. Screenshots go in `build/panel-keys/`.
- **Native testing** runs `./lumen desktop-test` with labwc 0.8.3 built using `-Dxwayland=disabled`, the XWayland executable masked and `DISPLAY` unset. The [application tests](desktop/native-apps-test) verify the loaded backend and theme, revise a stored appointment, create a contact, flag and filter local mail, switch folders and check the body of an unsent message. The suite also tests an AppKit menu action, pointer and keyboard input, a UTF-8 clipboard round trip, maximization, saving Markdown and switching Editor tabs, then invokes File → New in Qt and GTK.
- **The individual launchers** build isolated demos. Interactive demos use the X display, which means XWayland in our Wayland session. Xvfb provides automated test displays. Neither mode installs a login session.

## AppKit shell migration

[Login](login/README.md#shell-recovery), Preview and the disposable desktop all run LumenShell. Saved settings and dock pins need no conversion.

The Python service keeps the session bus, private sockets, hardware state and app lifetimes across AppKit restarts. It tracks display geometry and feeds the panel and dock from service data, including tray menus and Settings indicators. See [shell profiling](docs/shell-performance.md) for measurements and remaining dependencies.

### Who owns each surface

- [LumenShell](desktop/LumenShell.m) creates borderless GNUstep windows and uses LumenKit for drawing. [DesktopLayers](wayland/DesktopLayers.inc) assigns a Wayland layer role before each window is ordered front. The compositor supplies the logical output sizes. The panel reserves 36 points. In fixed mode the dock reserves its height plus the bottom margin, or its width at the left or right. In dodge mode labwc moves the overlay past the edge it is anchored to as windows approach it. [dock_place.py](desktop/dock_place.py) holds the same geometry for drags, tiles and widgets.
- The [panel](desktop/NativePanel.inc) renders menus, submenus, shortcuts, disabled rows and checkmarks. Indicator tooltips preserve line breaks and grow vertically when long device names wrap within the available panel width. Super+M borrows the keyboard for the visible headings and Tab reaches the status controls. The star and Super+F10 open the system menu. With no focused window it reads **LumenStep**. An app with its own menu gets a separate clickable title beside the star. Otherwise the star and app name form one system menu button. [The menu bridge](desktop/native_panel.py) follows compositor focus and the existing registrar, observes DBusMenu and GMenu, and invokes the matching action. A popup can temporarily take keyboard focus. GTK clipboard actions wait for the original window to regain focus and re-enable the action.
- The [dock](desktop/NativeDock.inc) and [All Apps](desktop/NativeLauncher.inc) send application IDs and selections back to the [launcher service](desktop/native_launcher.py). Installed sessions use the existing menu catalog, window groups and atomic pin store. The demo uses its bundled applications and an in-memory order. The [dock guide](docs/app-launcher.md) covers keyboard and pointer controls.
- [Status and quick controls](desktop/NativeControls.inc) draw tray items, device controls and capture selection overlays. [Transient views](desktop/NativeDialogs.inc) handle the application switcher, Force Quit, logout and session restore. The Alt+Tab highlight starts moving with the title change, using the dock’s monotonic clock. It jumps directly to the selected icon when cycling across the ends of the strip or when animations are disabled. Capture, sound, networking, power, settings, notifications from tray applications and session management keep their existing service connections. System Settings and Screenshots & Recording remain separate AppKit processes.
- [The bridge](desktop/native_layers.py) uses an inherited socket pair. Each JSON line can be followed by a length-delimited image. Blocking I/O runs outside both UI loops. The helper exits on EOF. Heartbeat checks count unanswered pings during active use. Sleep signals and timer stalls allow time for displays to return after wake. On startup failure, exit or a sustained stall, the service restarts LumenShell in place. It allows two fast restarts per minute and waits for a retry slot if failures continue. Restarting the service itself remains the installed supervisor's job.

### Verification

Run these checks from the project root. The native desktop tests require the helper to survive. The two-output test also kills it deliberately to exercise recovery.

```sh
./lumen desktop-native-test
./lumen media-keys-test
./lumen switcher-test
./lumen unresponsive-test
./lumen capture-test
bash desktop/displays-test
bash desktop/restore-test
bash desktop/undock-test
./lumen session-test
LUMEN_TEST_FRESH=1 ./lumen session-test
```

The desktop test exercises GNUstep, GTK and Qt actions, live Editor checkmarks and clipboard transfers. Display tests cover hotplug, rotation, mixed scales, exclusive zones, drag cancellation, search, pinning and renderer recovery. The undock test unplugs a display behind the lock screen, both awake and asleep. The VM checks cover a packaged shell on the login seat.

### Hardware and accessibility checks

The [layer backend](wayland/DesktopLayers.inc) uses each output’s integer buffer scale and lets the compositor downsample for fractional scales. It caps extra pixels on large outputs. App windows do the same with the densest screen they are on: see [Drawing](wayland/README.md#drawing) for scale, damage, frame pacing, opaque regions and moving pictures. The AppKit shell uses unrounded font metrics to keep adjacent runs aligned.

* **Screen readers.** Run `bash desktop/accessibility-test` with the current Wayland image. The test activates Sound through AT-SPI, moves focus in All Apps, enters an accented query and activates the matching result. Verify speech, focus order and dismissal on the other layer surfaces with Orca.
* **Text input.** The [Wayland backend](wayland/README.md) supports XKB Compose and dead keys. All Apps and Spatial Overview also accept Wayland text-input-v3. With a compatible input method, check that provisional text is underlined and only the commit changes the results. Cancel a composition, close the overlay and reopen it. Check candidate placement with a long query at each display scale. For Simplified Chinese, search can also use Debian’s `fonts-droid-fallback`. Install fonts for the scripts in use, for example `fonts-noto-cjk` for Chinese, Japanese and Korean.
* **Displays.** Run `bash desktop/displays-test`. On physical displays with different scales, open search on each, move keyboard focus, change one scale and disconnect the display with the overlay open. Check for legible text, correct pointer targets, dismissal and continued operation on the surviving display.
* **Seats.** AppKit selects one Wayland seat per process. On a compositor with multiple seats, start the session with `LUMEN_WAYLAND_SEAT` set to a compositor seat name. Check input, clipboard and drag on the selected seat, then repeat with the other seat. Simultaneous independent focus in one shell and live replacement of the selected seat remain unsupported.

Notification history and its live activity cards have a single GTK implementation. The service also uses GTK for display arrangement guides, icon lookup and clipboard access. GTK application menus, portal integration, themes and Qt compatibility remain supported.

## Native GNUstep

`./lumen desktop` loads the [owned Wayland/Cairo bundle](wayland/src) for all built-in GNUstep applications. The separate Weston smoke test exercises the gallery without LumenStep’s compositor or global menu.

The theme loads [LumenAccessibility](desktop/LumenAccessibility.m) in the desktop and in installed app launchers with a session bus. The runtime supplies ATK and the AT-SPI bridge. Set `NO_AT_BRIDGE=1` before starting an app to opt out. The bridge follows Wayland keyboard focus and AppKit first responders. It walks the view tree when a client requests it, skips hidden controls and represents a field and its temporary field editor as one object. Secure fields have a password role and no readable text, caret or selection.

Use real child views for individually actionable controls. Give each a stable `accessibilityLabel` and implement `accessibilityPerformPress` for custom activation. Ordinary buttons use their existing AppKit command. The bridge reads `accessibilityHelp`, `accessibilitySelected`, `accessibilityExpanded` and `accessibilityRequired` when present. Text ranges use Unicode code points and refer to the displayed text. In Editor that means the loaded page, including the current Markdown presentation. Painted regions without corresponding views and individual table cells still need accessibility support.

After building the desktop image, run `bash desktop/accessibility-test`. It runs a private Wayland session and AT-SPI registry, uses a client to operate Calculator and edit an Editor selection across a supplementary character, operates Find and Replace, checks close sheet and password isolation and verifies Orca’s focus and caret event log. Only Orca gets a private Xvfb display for xkbcomp. Speech and braille output are disabled. Captures go to `build/accessibility/`. Set `LUMEN_TEST_IMAGE` to reuse an image with the dependencies listed in the [test launcher](desktop/accessibility-test).

Cursor images can load before a seat has a pointer. The backend defers applying the cursor until a pointer is available and keeps theme-owned buffers separate from custom images.

Each native toplevel sets its app ID and title, requests labwc decorations through xdg-decoration and attaches a KDE AppMenu object to its own surface. The existing [menu exporter](desktop/LumenMenus.m) supplies its session bus address. The backend draws into a private Cairo backing surface and copies completed frames into non-busy SHM buffers on flush, deferring surface commits and resize configuration acknowledgments until AppKit finishes painting the new size. Closing a document releases its menu, decoration and surface.

The native session starts a dedicated [GNUstep pasteboard server](wayland/WaylandPasteboard.m). Both the server and the Wayland backend [check socket readiness](wayland/WaylandRead.h) without waiting for the next event. This keeps the server available when an app checks Paste while validating its menus. The idle socket regression runs in `./lumen wayland-test`. It uses wlroots data-control v1 on the private seat, requests the contents when a client pastes and marks its own offers to prevent feedback. Imports are limited to 1.5 seconds and 8 MiB, or 64 MiB for images. The general clipboard carries plain text both ways. Local file lists and images are import-only, and images keep their MIME type, such as `image/png`. The bridge does not connect to the parent desktop clipboard.

The [drag backend](wayland/WaylandDrag.inc) uses [Wayland data devices](https://wayland.freedesktop.org/docs/html/apa.html#protocol-spec-wl_data_device_manager) version 3 and a separate AppKit drag pasteboard. Views register for `NSFilenamesPboardType` or `NSStringPboardType` and handle ordinary AppKit drag events. File targets can inspect paths during hover. Text transfers begin on release. Incoming transfers have a three-second deadline and an 8 MiB limit, with at most 1,024 local paths. Only copy is negotiated.

`./lumen drag-test` drives a virtual pointer between an [independent GTK client](desktop/drag-peer.py), Controls and Editor. The test sends a URI list with a space and accented characters in a dummy package name, then checks the text inserted in Editor through the clipboard. The GTK fixture is empty. The test also drags a real RTF file from Files (`LumenFiles`) to Controls and a [documentation package](desktop/sample-package) from Assets to Store. It checks the package identity and confirms that it remains uninstalled.

## First desktop milestones

1. **Expand native application support.** Test complex input methods, fractional scaling and keyboard-only workflows across the native applications. Keep the Weston test independent of the desktop.
2. **Harden the nested session.** Test the existing labwc prototype for accessibility, screen sharing, multiple outputs, scaling and keyboard-only navigation. Investigate the transient XWayland property warnings and support multiple documents per application.
3. **Try daily workflows.** Exercise opening a file from Files, choosing a default application, opening a link, switching windows, notifications and searching across apps. Test with third-party GTK, Qt and X11 clients. Test undo, recovery after an interrupted save and profile migration across upgrades.
4. **Harden the login preview.** The QEMU tests cover APT installation, greetd startup, the packaged dock applications, persistence across two logins, logout and package removal. Verify portals, screen locking across multiple displays, suspend, recovery and additional display managers before recommending a daily login.

## Repository planning

The [developer platform roadmap](roadmap/README.md) tracks Cocoa ports, Swift support, ProjectCenter and Interface Builder, platform services and release safety. Run `python3 -B roadmap/board.py ready` to see which stories can start independently.

Start with one repository so a shared component and its consumers can change in a single review. Keep generated bundles, downloaded upstream source trees, screenshots from private sessions and user documents out of version control. Before distributing builds, audit third-party code, assets, notices and source distribution obligations against the [licensing inventory](LICENSING.md). Track which app versions each integration supports.

Useful upstream references include the [GNUstep backend](https://github.com/gnustep/libs-back), its [Wayland implementation](https://github.com/gnustep/libs-back/tree/master/Source/wayland) and the [Wayland protocol repository](https://gitlab.freedesktop.org/wayland/wayland-protocols).
