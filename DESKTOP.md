# LumenStep Desktop

LumenStep Desktop is an experimental Wayland desktop for Linux. The [repository](https://github.com/NickHirras/lumenstep-desktop) contains a nested prototype. Our first goal is a session where someone can sign in, find their files, open applications and switch between them using the keyboard or pointer. People should be able to use their existing GTK and Qt applications alongside GNUstep apps.

## What we have

- **Lumen** is a GNUstep theme. It changes how standard controls draw.
- **LumenKit** currently supplies shared AppKit drawing functions in [kit/LumenKit.h](kit/LumenKit.h). It has no X11 dependencies of its own. The GNUstep backend handles communication with the display server.
- **App integrations** arrange the controls and connect them to each application's own data and actions. They depend on the versions in the container images. Contacts and Files start fresh each run. Calendar keeps a demo profile under the build directory.
- **The nested shell** uses GTK 3, gtk-layer-shell and Cairo to draw three Wayland surfaces under labwc. It launches apps and uses the foreign toplevel protocol through wlrctl to focus and manage windows. The desktop runs without network access and uses a temporary profile.
- **Unified headers** combine window controls and app tools in Files, Calendar, Contacts and Mail. The [AppKit header](desktop/LumenHeader.m) loads only in the nested desktop. It sends move and maximize requests through XWayland. The ellipsis uses the session’s F13 binding to open labwc’s window menu. The [window rules](desktop/config/rc.xml) select the initial titles of the four main windows before their integrations rename them. Check these titles when upgrading the Debian apps.
- **Window decorations** share [Cairo artwork](desktop/decorations.py) and the [labwc theme](desktop/config/themerc). Labwc supplies shadows, invisible resize areas and rounded title bars. A [patch](desktop/rounded.patch) to the private wlroots 0.18.2 build clips XWayland windows during compositing and hit testing. The [corner code](desktop/corners.h) blends edge pixels at the session’s 1× scale. The unified header sets WM_WINDOW_ROLE to `lumen-unified` to request rounded upper corners. Other clients keep their compositor title bar. Maximized and full-screen surfaces skip clipping.
- **The global menu** tracks `_NET_ACTIVE_WINDOW` on the private X server. The shell [owns the AppMenu registrar](desktop/registrar.py) for the session. A [GNUstep bundle](desktop/LumenMenus.m) exports NSMenu through libdbusmenu and dispatches selections back through AppKit. Qt’s XCB platform integration registers directly. The [panel](desktop/menus.py) also reads GTK’s `_GTK_UNIQUE_BUS_NAME`, menu and action paths using Gio. Clients must publish a menu. The GTK 3 exporter is enabled for Mousepad. These discovery paths depend on X window IDs. Native Wayland clients will need compositor support for associating exported menus with surfaces.
- **The individual launchers** build isolated demos. Interactive demos use the X display, which means XWayland in our Wayland session. Xvfb provides automated test displays. Neither mode installs a login session.

The native gallery smoke test (`./lumen wayland-test`) has passed under nested Weston. The Wayland client receives keyboard and pointer events and submits a window buffer. This is early evidence for the client path. The nested shell runs on Wayland and uses XWayland for its GNUstep apps. Native GNUstep app migration and a login session remain future work.

## First desktop milestones

1. **Prove the native client path.** Run the control gallery on a private Wayland socket with DISPLAY unset. Verify the compositor receives a rendered window. Check resizing, menus, text input, keyboard focus, clipboard, drag and drop and fractional scaling separately. Record backend problems in small test programs that can be shared upstream.
2. **Harden the nested session.** Test the existing labwc prototype for accessibility, screen sharing, multiple outputs, scaling and keyboard-only navigation. Investigate the transient XWayland property warnings. Track application windows independently of process lifetime and support multiple documents per application.
3. **Try daily workflows.** Exercise opening a file from Files, choosing a default application, opening a link, switching windows, notifications and searching across apps. Test with third-party GTK, Qt and X11 clients. Move from fictional profiles to opt-in persistent data only after testing save, undo, recovery and migration.
4. **Test a login session in a VM.** Keep the user's existing desktop available. Verify session startup and shutdown, settings, portals, screen locking, multiple displays, suspend and recovery before offering a host install.

## Repository planning

Start with one repository so a shared component and its consumers can change in a single review. Keep generated bundles, downloaded upstream source trees, screenshots from private sessions and user documents out of version control. Before distributing builds, audit third-party code, assets, notices and source distribution obligations against the [licensing inventory](LICENSING.md). Track which app versions each integration supports.

Useful upstream references include the [GNUstep backend](https://github.com/gnustep/libs-back), its [Wayland implementation](https://github.com/gnustep/libs-back/tree/master/Source/wayland) and the [Wayland protocol repository](https://gitlab.freedesktop.org/wayland/wayland-protocols).
