# LumenStep Desktop

LumenStep Desktop is an experimental Wayland desktop for Linux. The [repository](https://github.com/NickHirras/lumenstep-desktop) contains a nested desktop and a [Debian 13 login preview](login/README.md). Our first goal is a session where someone can sign in, find their files, open applications and switch between them using the keyboard or pointer. People should be able to use their existing GTK and Qt applications alongside GNUstep apps.

[Using All Apps and customizing the dock](docs/app-launcher.md)

## What we have

- **Lumen** is a GNUstep theme. It changes how standard controls draw.
- **LumenKit** currently supplies shared AppKit drawing functions in [kit/LumenKit.h](kit/LumenKit.h). It has no X11 dependencies of its own. The GNUstep backend handles communication with the display server.
- **App integrations** arrange the controls and connect them to each application's own data and actions. They depend on the versions in the container images. The standalone demos use fixtures. In the personal session, Files opens Documents, Contacts and Calendar use local stores, and Mail opens local folders.
- **The nested shell** uses GTK 3, gtk-layer-shell and Cairo to draw three Wayland surfaces under labwc. It launches apps and uses the foreign toplevel protocol through wlrctl to focus and manage windows. The personal desktop has network access. The demo stays offline. Use `./lumen desktop` for a temporary demo or `./lumen personal` for the [persistent profile](login/README.md).
- **System Settings** runs as a [GNUstep application](desktop/LumenSettings.m). The [shell service](desktop/settings.py) passes JSON state and accepts a fixed set of commands over an inherited Unix socket pair. The application owns navigation, search and editing. The shell owns live appearance, display rollback, audio, networking and the connection to the login seat.
- **Unified headers** combine window controls and app tools in Files, Calendar, Contacts and Mail. The [AppKit header](desktop/LumenHeader.m) loads inside LumenStep. Native Files, Calendar, Contacts, Mail and Store use xdg-shell for interactive moves, maximize, minimize and the window menu. The other backend uses XWayland and the session’s F13 binding. The [window rules](desktop/config/rc.xml) match initial titles so secondary windows keep their own title bars. Check these titles when upgrading the Debian apps.
- **Window decorations** share [Cairo artwork](desktop/decorations.py) and the [labwc theme](desktop/config/themerc). Labwc supplies shadows, invisible resize areas and rounded title bars. A [patch](desktop/rounded.patch) to the private wlroots 0.18.2 build clips Wayland toplevels and XWayland windows during compositing and hit testing. The [corner code](desktop/corners.h) blends edge pixels at the session’s 1× scale. The unified header sets WM_WINDOW_ROLE to `lumen-unified` to request rounded upper corners. Other clients keep their compositor title bar. Maximized and full-screen surfaces skip clipping.
- **Native global menus** follow the compositor’s keyboard focus. A [single-seat extension](desktop/appmenu.h) in the private wlroots build implements [KDE AppMenu v2](https://wayland.app/protocols/kde-appmenu) and the menu requests from [GTK shell v1](https://github.com/GNOME/gtk/blob/3.24.49/gdk/wayland/protocol/gtk-shell.xml). It associates D-Bus addresses with individual surfaces and drops them on release or surface destruction. GTK modal, present, startup and bell requests are ignored. Qt 6 uses Plasma’s platform theme to export DBusMenu. Mousepad exports GMenu and Gio actions directly.
- **Focus handoff** uses an atomically replaced, private `$XDG_RUNTIME_DIR/lumen-active` file. It contains NUL-delimited fields for the surface identity, app ID and optional menu metadata, an X11 marker, or an empty record when focus clears. The [panel](desktop/menus.py) monitors this file and opens an X connection only for X11 focus. This mechanism assumes trusted clients in one disposable container.
- **XWayland menus** use `_NET_ACTIVE_WINDOW` and the session’s [AppMenu registrar](desktop/registrar.py). A [GNUstep bundle](desktop/LumenMenus.m) exports NSMenu through libdbusmenu and dispatches selections through AppKit. The panel also understands GTK’s X11 menu and action properties.
- **Native testing** runs `./lumen desktop-test` with labwc 0.8.3 built using `-Dxwayland=disabled`, the XWayland executable masked and `DISPLAY` unset. The [application tests](desktop/native-apps-test) verify the loaded backend and theme, revise a stored appointment, create a contact, flag and filter local mail, switch folders and check the body of an unsent message. The suite also tests an AppKit menu action, pointer and keyboard input, a UTF-8 clipboard round trip, maximization, saving Markdown and switching Editor tabs, then invokes File → New in Qt and GTK. The mixed `./lumen desktop-mixed-test` also switches from a native Qt window back to GNUstep.
- **The individual launchers** build isolated demos. Interactive demos use the X display, which means XWayland in our Wayland session. Xvfb provides automated test displays. Neither mode installs a login session.

## AppKit shell migration

Try the experimental layers with `LUMEN_SHELL_UI=appkit ./lumen desktop`. Omit the variable for the GTK desktop. The experiment runs only in the disposable native Podman session. Personal, mixed, Preview and installed sessions keep their current shell. The helper is built into the development image and is not shipped in the login packages.

[GNUstep Back](wayland/layers.patch) already supports layer-shell for some AppKit window levels. Those roles use a fixed top-left anchor and a one-pixel reservation. [DesktopLayers](wayland/DesktopLayers.inc) adds an explicit role before a borderless window is ordered front. Only the helper requests version 4 output names. The compositor supplies the logical wallpaper dimensions, including rotation and scaling. The dock reserves its own height and labwc adds the bottom margin. Dodge mode uses the existing `lumenstep-dock` overlay without a reservation. These surfaces never request keyboard focus. The backend still draws at one pixel per logical point, so scaled outputs can look soft.

[The AppKit process](desktop/LumenShell.m) owns wallpaper and dock windows on each output, hover labels, display identification badges and the media key overlay. [The bridge](desktop/native_layers.py) sends settings, icon assets and wallpaper images over an inherited socket pair. The existing artwork and image decoders stay shared with Settings. Each message is a JSON line followed, where specified, by `length` bytes of PNG data. Dock clicks return an application key. The shell resolves it against the current pinned and running applications and handles launch or focus. The helper exits on EOF. If it exits, stalls or cannot use the required protocols, the session restores GTK surfaces without restarting applications.

### Verification

Run these checks from the project root. The native desktop and media tests require the helper to survive. The display test also kills it deliberately and checks GTK recovery.

```sh
LUMEN_SHELL_UI=appkit ./lumen desktop-native-test
LUMEN_SHELL_UI=appkit ./lumen media-keys-test
bash desktop/displays-test
```

The desktop test exercises GNUstep, GTK and Qt clients, including live Editor checkmarks and menu actions. The two-output test checks hotplug, 90° rotation at 1.5×, live wallpaper and dock settings. It saves `build/layers/identify.png`.

### Remaining stages

1. Finish dock interaction and accessibility. Transient right-click menus still require GTK. Integrate the installed launcher, pin reordering, drag and drop and All Apps before enabling the experiment outside the disposable session.
2. Move the panel and global menu views to AppKit. Keep compositor focus tracking and the registrar in the service. Exercise DBusMenu and GMenu action groups, dynamic submenus, shortcuts, disabled items, checkmarks and popup grabs across toolkits and XWayland.
3. Port tray, quick controls, capture, switcher, force-quit and restore views. Keep their service connections and the existing Settings socket separate. Check keyboard navigation and dismissals on monitor removal.
4. Exercise mixed DPI, native buffer scaling, input methods and multi-seat hardware. Package the helper and test crash recovery with the installed supervisor, Preview isolation and both Debian suites before changing the default.

## Native GNUstep

`./lumen desktop` loads the [patched Wayland/Cairo bundle](wayland/backend.patch) for Files, Calendar, Contacts, Mail, Editor, Controls and Store. The mixed session keeps the packaged X11 backend for its six GNUstep apps. The separate Weston smoke test exercises the gallery without LumenStep’s compositor or global menu.

SimpleAgenda, AddressManager and GNUMail map their original windows during startup. The integrations hide those windows while installing the unified header and remap them with the final title and size so labwc can position them correctly. Cursor images can load before a seat has a pointer. The backend defers applying the cursor until a pointer is available and keeps theme-owned buffers separate from custom images.

Each native toplevel sets its app ID and title, requests labwc decorations through xdg-decoration and attaches a KDE AppMenu object to its own surface. The existing [menu exporter](desktop/LumenMenus.m) supplies its session bus address. The backend draws into a private Cairo backing surface and copies completed frames into non-busy SHM buffers on flush, deferring surface commits and resize configuration acknowledgments until AppKit finishes painting the new size. Closing a document releases its menu, decoration and surface.

The native session starts a dedicated [GNUstep pasteboard server](wayland/WaylandPasteboard.m). It uses wlroots data-control v1 on the private seat, requests text when a client pastes and marks its own offers to prevent feedback. Imports are limited to 8 MiB and 1.5 seconds. Only the general plain-text clipboard crosses toolkits. The bridge does not connect to the parent desktop clipboard.

The [drag backend](wayland/WaylandDrag.inc) uses [Wayland data devices](https://wayland.freedesktop.org/docs/html/apa.html#protocol-spec-wl_data_device_manager) version 3 and a separate AppKit drag pasteboard. Views register for `NSFilenamesPboardType` or `NSStringPboardType` and handle ordinary AppKit drag events. File targets can inspect paths during hover. Text transfers begin on release. Incoming transfers have a three-second deadline and an 8 MiB limit, with at most 1,024 local paths. Only copy is negotiated.

`./lumen drag-test` drives a virtual pointer between an [independent GTK client](desktop/drag-peer.py), Controls and Editor. The test sends a URI list with a space and accented characters in a dummy package name, then checks the text inserted in Editor through the clipboard. The GTK fixture is empty. The test also drags a real RTF file from GWorkspace to Controls and a [documentation package](desktop/sample-package) from Assets to Store. It checks the package identity and confirms that it remains uninstalled.

## First desktop milestones

1. **Expand native application support.** Test complex input methods, fractional scaling and keyboard-only workflows across the native applications. Keep the Weston test independent of the desktop.
2. **Harden the nested session.** Test the existing labwc prototype for accessibility, screen sharing, multiple outputs, scaling and keyboard-only navigation. Investigate the transient XWayland property warnings and support multiple documents per application.
3. **Try daily workflows.** Exercise opening a file from Files, choosing a default application, opening a link, switching windows, notifications and searching across apps. Test with third-party GTK, Qt and X11 clients. Test undo, recovery after an interrupted save and profile migration across upgrades.
4. **Harden the login preview.** The QEMU tests cover APT installation, greetd startup, the packaged dock applications, persistence across two logins, logout and package removal. Verify portals, screen locking across multiple displays, suspend, recovery and additional display managers before recommending a daily login.

## Repository planning

Start with one repository so a shared component and its consumers can change in a single review. Keep generated bundles, downloaded upstream source trees, screenshots from private sessions and user documents out of version control. Before distributing builds, audit third-party code, assets, notices and source distribution obligations against the [licensing inventory](LICENSING.md). Track which app versions each integration supports.

Useful upstream references include the [GNUstep backend](https://github.com/gnustep/libs-back), its [Wayland implementation](https://github.com/gnustep/libs-back/tree/master/Source/wayland) and the [Wayland protocol repository](https://gitlab.freedesktop.org/wayland/wayland-protocols).
