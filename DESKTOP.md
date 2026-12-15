# LumenStep Desktop

LumenStep Desktop is an experimental Wayland desktop for Linux. The [repository](https://github.com/NickHirras/lumenstep-desktop) contains a nested prototype. Our first goal is a session where someone can sign in, find their files, open applications and switch between them using the keyboard or pointer. People should be able to use their existing GTK and Qt applications alongside GNUstep apps.

## What we have

- **Lumen** is a GNUstep theme. It changes how standard controls draw.
- **LumenKit** currently supplies shared AppKit drawing functions in [kit/LumenKit.h](kit/LumenKit.h). It has no X11 dependencies of its own. The GNUstep backend handles communication with the display server.
- **App integrations** arrange the controls and connect them to each application's own data and actions. They depend on the versions in the container images. Contacts and Files start fresh each run. Calendar keeps a demo profile under the build directory.
- **The nested shell** uses GTK 3, gtk-layer-shell and Cairo to draw three Wayland surfaces under labwc. It launches apps and uses the foreign toplevel protocol through wlrctl to focus and manage windows. The desktop runs without network access and uses a temporary profile.
- **Unified headers** combine window controls and app tools in Files, Calendar, Contacts and Mail. The [AppKit header](desktop/LumenHeader.m) loads only in the nested desktop. Native Files and Store use xdg-shell for interactive moves, maximize, minimize and the window menu. The other backend uses XWayland and the session’s F13 binding. The [window rules](desktop/config/rc.xml) match initial titles so secondary windows keep their own title bars. Check these titles when upgrading the Debian apps.
- **Window decorations** share [Cairo artwork](desktop/decorations.py) and the [labwc theme](desktop/config/themerc). Labwc supplies shadows, invisible resize areas and rounded title bars. A [patch](desktop/rounded.patch) to the private wlroots 0.18.2 build clips Wayland toplevels and XWayland windows during compositing and hit testing. The [corner code](desktop/corners.h) blends edge pixels at the session’s 1× scale. The unified header sets WM_WINDOW_ROLE to `lumen-unified` to request rounded upper corners. Other clients keep their compositor title bar. Maximized and full-screen surfaces skip clipping.
- **Native global menus** follow the compositor’s keyboard focus. A [single-seat extension](desktop/appmenu.h) in the private wlroots build implements [KDE AppMenu v2](https://wayland.app/protocols/kde-appmenu) and the menu requests from [GTK shell v1](https://github.com/GNOME/gtk/blob/3.24.49/gdk/wayland/protocol/gtk-shell.xml). It associates D-Bus addresses with individual surfaces and drops them on release or surface destruction. GTK modal, present, startup and bell requests are ignored. Qt 6 uses Plasma’s platform theme to export DBusMenu. Mousepad exports GMenu and Gio actions directly.
- **Focus handoff** uses an atomically replaced, private `$XDG_RUNTIME_DIR/lumen-active` file. It contains NUL-delimited fields for the surface identity, app ID and optional menu metadata, an X11 marker, or an empty record when focus clears. The [panel](desktop/menus.py) monitors this file and opens an X connection only for X11 focus. This mechanism assumes trusted clients in one disposable container.
- **XWayland menus** use `_NET_ACTIVE_WINDOW` and the session’s [AppMenu registrar](desktop/registrar.py). A [GNUstep bundle](desktop/LumenMenus.m) exports NSMenu through libdbusmenu and dispatches selections through AppKit. The panel also understands GTK’s X11 menu and action properties.
- **Native testing** runs `./lumen desktop-native-test` with labwc 0.8.3 built using `-Dxwayland=disabled`, the XWayland executable masked and `DISPLAY` unset. It tests an AppKit menu action, pointer and keyboard input, a UTF-8 clipboard round trip, maximization, TextEdit RTF saving and switching documents, then invokes File → New in Qt and GTK. The mixed `./lumen desktop-test` also switches from a native Qt window back to GNUstep.
- **The individual launchers** build isolated demos. Interactive demos use the X display, which means XWayland in our Wayland session. Xvfb provides automated test displays. Neither mode installs a login session.

## Native GNUstep

`./lumen desktop-native` loads the [patched Wayland/Cairo bundle](wayland/backend.patch) for Files, Store, TextEdit and Controls. The mixed session keeps the packaged X11 backend for its six GNUstep apps. The separate Weston smoke test exercises the gallery without LumenStep’s compositor or global menu.

Each native toplevel sets its app ID and title, requests labwc decorations through xdg-decoration and attaches a KDE AppMenu object to its own surface. The existing [menu exporter](desktop/LumenMenus.m) supplies its session bus address. The backend acknowledges surface configuration before notifying AppKit about a resize. Closing a document releases its menu, decoration and surface.

The native session starts a dedicated [GNUstep pasteboard server](wayland/WaylandPasteboard.m). It uses wlroots data-control v1 on the private seat, requests text when a client pastes and marks its own offers to prevent feedback. Imports are limited to 8 MiB and 1.5 seconds. Only the general plain-text clipboard crosses toolkits. The bridge does not connect to the parent desktop clipboard.

The [drag backend](wayland/WaylandDrag.inc) uses [Wayland data devices](https://wayland.freedesktop.org/docs/html/apa.html#protocol-spec-wl_data_device_manager) version 3 and a separate AppKit drag pasteboard. Views register for `NSFilenamesPboardType` or `NSStringPboardType` and handle ordinary AppKit drag events. File targets can inspect paths during hover. Text transfers begin on release. Incoming transfers have a three-second deadline and an 8 MiB limit, with at most 1,024 local paths. Only copy is negotiated.

`./lumen drag-test` drives a virtual pointer between an [independent GTK client](desktop/drag-peer.py), Controls and TextEdit. The test sends a URI list with a space and accented characters in a dummy package name, then checks the text inserted in TextEdit through the clipboard. The GTK fixture is empty. The test also drags a real RTF file from GWorkspace to Controls and a [documentation package](desktop/sample-package) from Assets to Store. It checks the package identity and confirms that it remains uninstalled.

## First desktop milestones

1. **Expand native application support.** Bring Calendar, Contacts and Mail onto Wayland, and test input methods, fractional scaling and sessions without a pointer. Keep the Weston test independent of the desktop.
2. **Harden the nested session.** Test the existing labwc prototype for accessibility, screen sharing, multiple outputs, scaling and keyboard-only navigation. Investigate the transient XWayland property warnings. Track application windows independently of process lifetime and support multiple documents per application.
3. **Try daily workflows.** Exercise opening a file from Files, choosing a default application, opening a link, switching windows, notifications and searching across apps. Test with third-party GTK, Qt and X11 clients. Move from fictional profiles to opt-in persistent data only after testing save, undo, recovery and migration.
4. **Test a login session in a VM.** Keep the user's existing desktop available. Verify session startup and shutdown, settings, portals, screen locking, multiple displays, suspend and recovery before offering a host install.

## Repository planning

Start with one repository so a shared component and its consumers can change in a single review. Keep generated bundles, downloaded upstream source trees, screenshots from private sessions and user documents out of version control. Before distributing builds, audit third-party code, assets, notices and source distribution obligations against the [licensing inventory](LICENSING.md). Track which app versions each integration supports.

Useful upstream references include the [GNUstep backend](https://github.com/gnustep/libs-back), its [Wayland implementation](https://github.com/gnustep/libs-back/tree/master/Source/wayland) and the [Wayland protocol repository](https://gitlab.freedesktop.org/wayland/wayland-protocols).
